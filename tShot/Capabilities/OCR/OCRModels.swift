import CoreGraphics
import Foundation

// OCR 能力层的数据模型：纯 Swift / CoreGraphics，不出现任何 Vision、AppKit 类型。
// UI 和测试只跟这里的数据打交道，换引擎（Vision / 在线 API / mock）时它们不用改。

/// OCR 识别出的一行文字
struct OCRTextLine: Equatable, Sendable {
    /// 识别出的文字（已按选项做语言校正）
    var text: String
    /// 置信度 0...1
    var confidence: Float
    /// 归一化坐标（0...1），左下原点，相对「传给识别器的那张图」
    /// 与 Vision 的 boundingBox 约定一致，所以转换在纯几何层做（OCRGeometry）
    var boundingBox: CGRect
}

/// 二维码 / 条形码识别结果
struct OCRBarcode: Equatable, Sendable {
    /// 条码里的文本内容（网址 / Wi-Fi 配置 / 编号等）
    var payload: String
    /// 码制（如 QR、EAN13；Vision 的 symbology rawValue）
    var symbology: String
    /// 归一化坐标（0...1），左下原点
    var boundingBox: CGRect

    /// payload 是可打开的 http/https 链接时返回 URL
    var url: URL? {
        guard let url = URL(string: payload),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// 一次 OCR 的完整结果
struct OCRResult: Equatable, Sendable {
    var lines: [OCRTextLine]
    /// 产出这个结果的引擎名（便于调试 / 以后多引擎切换时区分）
    var engine: String
    /// 顺带识别出的二维码 / 条形码（没有就是空数组）
    var barcodes: [OCRBarcode] = []

    /// 按阅读顺序（上→下，同一行内左→右）排好的行
    var linesInReadingOrder: [OCRTextLine] {
        OCRGeometry.readingOrder(lines)
    }

    /// 拼成纯文本：按阅读顺序，行间换行；没识别到文字时为空串
    var text: String {
        linesInReadingOrder.map(\.text).joined(separator: "\n")
    }

    /// 展示用文本：有二维码/条码时把条码内容放前面，文字接在后面（没有条码就是纯文字）
    var displayText: String {
        let barcodeText = barcodes.map(\.payload).joined(separator: "\n")
        if barcodeText.isEmpty { return text }
        if text.isEmpty { return barcodeText }
        return barcodeText + "\n\n" + text
    }

    /// 第一个可打开的链接（来自二维码/条码）
    var openableURL: URL? {
        barcodes.compactMap(\.url).first
    }

    /// 结果浮窗顶部的条码提示行（纯逻辑）：nil = 没识别到码；否则像「识别到二维码（QR）」
    /// /「识别到条形码（EAN13）」/「识别到二维码 / 条形码（QR、EAN13）」——让用户知道这次顺带认出了码。
    var barcodeNotice: String? {
        guard !barcodes.isEmpty else { return nil }
        let isQR: (OCRBarcode) -> Bool = { $0.symbology.uppercased().contains("QR") }
        let qrCount = barcodes.filter(isQR).count
        let kind: String
        if qrCount == barcodes.count {
            kind = L10n.t("二维码", "QR code")
        } else if qrCount == 0 {
            kind = L10n.t("条形码", "barcode")
        } else {
            kind = L10n.t("二维码 / 条形码", "QR code / barcode")
        }
        var symbols: [String] = []
        for code in barcodes {
            let short = Self.shortSymbology(code.symbology)
            if !short.isEmpty, !symbols.contains(short) { symbols.append(short) }
        }
        guard !symbols.isEmpty else { return L10n.t("识别到%@", "%@ found", kind) }
        return L10n.t("识别到%@（%@）", "%@ found (%@)", kind, symbols.joined(separator: " / "))
    }

    /// 码制短名：Vision 的 rawValue 常带 `VNBarcodeSymbology` 前缀，去掉只留 `QR` / `EAN13` 这类短名
    private static func shortSymbology(_ raw: String) -> String {
        raw.hasPrefix("VNBarcodeSymbology") ? String(raw.dropFirst("VNBarcodeSymbology".count)) : raw
    }
}

/// OCR 精度档位（不暴露底层引擎的枚举）
enum OCRRecognitionLevel: Equatable, Sendable {
    case accurate   // 准，慢一点
    case fast       // 快，准度低一点
}

/// OCR 选项
struct OCROptions: Equatable, Sendable {
    /// 识别语言（BCP-47 风格，如 "zh-Hans"、"en-US"）；默认全部主流语言，空数组 = 交给自动检测
    var languages: [String] = OCRLanguage.defaultIdentifiers
    /// 精度档位
    var level: OCRRecognitionLevel = .accurate
    /// 语言校正（按词典修正常见错字/断词）
    var usesLanguageCorrection: Bool = true
    /// 自动检测语言（开着时 languages 只作为提示）
    var automaticallyDetectsLanguage: Bool = true
    /// 文字最小高度占整图高度的比例（0 = 不限制）
    var minimumTextHeight: Float = 0

    static let `default` = OCROptions()
}

/// OCR 运行依赖（设置页展示 + 调用前校验）。
/// 当前本地引擎依赖系统自带的 Vision.framework；最低系统版本与工程部署目标一致（macOS 14.0）。
/// 低于最低版本时调用 OCR 会返回明确的升级提示，不做静默降级。
enum OCRDependency {
    /// 依赖库名（设置页展示用）
    static let libraryName = "Vision.framework"
    /// 最低系统版本
    static let minimumOSVersion = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
    /// 最低版本显示串
    static var minimumOSVersionText: String { versionText(minimumOSVersion) }

    /// 版本显示：有修订号才带第三段（14.0 / 14.2.1）
    static func versionText(_ version: OperatingSystemVersion) -> String {
        if version.patchVersion > 0 {
            return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        }
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    /// 系统版本是否达到最低要求（逐段比较）
    static func meetsMinimum(_ version: OperatingSystemVersion,
                             minimum: OperatingSystemVersion = OCRDependency.minimumOSVersion) -> Bool {
        if version.majorVersion != minimum.majorVersion { return version.majorVersion > minimum.majorVersion }
        if version.minorVersion != minimum.minorVersion { return version.minorVersion > minimum.minorVersion }
        return version.patchVersion >= minimum.patchVersion
    }

    /// 当前系统版本是否满足 OCR 依赖
    static func isSupported(current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        meetsMinimum(current)
    }

    /// 调用 OCR 前的依赖检查：满足返回 nil；不满足返回给用户看的提示文案（含依赖库、最低版本、当前版本）
    static func unsupportedMessage(current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        guard !meetsMinimum(current) else { return nil }
        return L10n.t("文字识别依赖 %@ 需要 macOS %@ 或更高版本，当前系统为 macOS %@。请升级 macOS 后再使用。", "Text recognition depends on %@, which requires macOS %@ or later (current: macOS %@). Please upgrade macOS and try again.", String(describing: (libraryName)), String(describing: (minimumOSVersionText)), String(describing: (versionText(current))))
    }
}

/// OCR 能力层错误（面向用户的中文描述）
enum OCRError: LocalizedError, Equatable {
    /// 当前引擎在这台机器/系统上不可用
    case engineUnavailable(String)
    /// 系统依赖（OCR 库 / 最低系统版本）不满足：关联值为面向用户的提示文案
    case dependencyRequirementUnmet(String)
    /// 传进来的图不合法（宽或高为 0）
    case invalidImage
    /// 引擎识别过程报错
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .engineUnavailable(let engine):
            return L10n.t("当前系统上文字识别引擎（%@）不可用。", "Text recognition engine (%@) is unavailable on this system.", String(describing: (engine)))
        case .dependencyRequirementUnmet(let message):
            return message
        case .invalidImage:
            return L10n.t("没有可识别的图像。", "No image to recognize.")
        case .recognitionFailed(let message):
            return L10n.t("文字识别失败：%@", "Text recognition failed: %@", String(describing: (message)))
        }
    }
}

/// 两段式识别的一个阶段结果（先 `.fast` 后 `.accurate` 各一条）：
/// `result` 有值 = 这一阶段成功；`result == nil` = 失败，原因在 `failureMessage`。
struct OCRStageUpdate: Equatable, Sendable {
    /// 阶段（用精度档位表示：`.fast` = 第一段快速档，`.accurate` = 第二段精确档）
    var stage: OCRRecognitionLevel
    /// 这一阶段的结果（失败为 nil）
    var result: OCRResult?
    /// 失败原因（成功为 nil）
    var failureMessage: String?

    var isFailure: Bool { result == nil }
}
