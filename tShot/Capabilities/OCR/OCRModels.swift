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

/// 一次 OCR 的完整结果
struct OCRResult: Equatable, Sendable {
    var lines: [OCRTextLine]
    /// 产出这个结果的引擎名（便于调试 / 以后多引擎切换时区分）
    var engine: String

    /// 按阅读顺序（上→下，同一行内左→右）排好的行
    var linesInReadingOrder: [OCRTextLine] {
        OCRGeometry.readingOrder(lines)
    }

    /// 拼成纯文本：按阅读顺序，行间换行；没识别到文字时为空串
    var text: String {
        linesInReadingOrder.map(\.text).joined(separator: "\n")
    }
}

/// OCR 精度档位（不暴露底层引擎的枚举）
enum OCRRecognitionLevel: Equatable, Sendable {
    case accurate   // 准，慢一点
    case fast       // 快，准度低一点
}

/// OCR 选项
struct OCROptions: Equatable, Sendable {
    /// 识别语言（BCP-47 风格，如 "zh-Hans"、"en-US"）；空数组 = 交给自动检测
    var languages: [String] = ["zh-Hans", "en-US"]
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

/// OCR 能力层错误（面向用户的中文描述）
enum OCRError: LocalizedError, Equatable {
    /// 当前引擎在这台机器/系统上不可用
    case engineUnavailable(String)
    /// 传进来的图不合法（宽或高为 0）
    case invalidImage
    /// 引擎识别过程报错
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .engineUnavailable(let engine):
            return L10n.t("当前系统上文字识别引擎（\(engine)）不可用。", "Text recognition engine (\(engine)) is unavailable on this system.")
        case .invalidImage:
            return L10n.t("没有可识别的图像。", "No image to recognize.")
        case .recognitionFailed(let message):
            return L10n.t("文字识别失败：\(message)", "Text recognition failed: \(message)")
        }
    }
}
