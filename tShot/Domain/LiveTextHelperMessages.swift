import CoreGraphics
import Darwin
import Foundation

/// 截图选字（系统 Live Text）子进程的入口约定 + 线协议（纯逻辑，可单测）。
///
/// 背景：#85 实测 VisionKit 的 `ImageAnalysisOverlayView` + `ImageAnalyzer` 会把约 10–14 MB 的
/// 识别缓存留在当前进程里，`analysis = nil` + 移出视图也不回落，只能等进程退出回收。
/// 所以「选区遮罩里选中一块 → 直接拖选屏幕上的文字」这一步放到一个短命的 helper 子进程里做：
/// 同一个可执行文件 + 隐藏参数 `--livetext-helper <requestPath>` + 环境标记 `TSHOT_LIVETEXT_HELPER=1`，
/// 用户复制 / 按 Esc / 点外面 / 空闲超时后进程退出，VisionKit 的整块内存随之还给系统。
///
/// 与 `--ocr-helper` 同一套做法（启动参数 + 私有工作目录里的请求 JSON + 原始 RGBA 输入文件），
/// 但 helper 要自己起一个 accessory 的 `NSApplication` 显示选字面板，并在 stdout 上按 JSON Lines
/// 回报事件（analyzing / ready / copied / closed / failed）。
enum LiveTextHelperProtocol {
    /// 隐藏子进程入口参数
    static let flag = "--livetext-helper"
    /// 子进程环境标记（只有主进程用 `Process` 拉起时才带；防手动从命令行误触）
    static let envKey = "TSHOT_LIVETEXT_HELPER"
    /// 工作目录里的请求文件名
    static let requestFileName = "request.json"

    /// 是否应作为选字 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }

    /// 父进程可执行文件是否就是 helper 自身（`Process` 拉起同一个二进制）。
    /// 比较文件身份（st_dev/st_ino）；stat 失败时退回标准化路径比较。与 `OCRHelper.isTrustedParent` 同口径。
    static func isTrustedParent(parentPath: String?, ownPath: String?) -> Bool {
        guard let parentPath, let ownPath, !parentPath.isEmpty, !ownPath.isEmpty else { return false }
        var parentInfo = stat()
        var ownInfo = stat()
        if stat(parentPath, &parentInfo) == 0, stat(ownPath, &ownInfo) == 0 {
            return parentInfo.st_dev == ownInfo.st_dev && parentInfo.st_ino == ownInfo.st_ino
        }
        return URL(fileURLWithPath: parentPath).standardizedFileURL.path
            == URL(fileURLWithPath: ownPath).standardizedFileURL.path
    }
}

/// 主进程 → 选字 helper 的启动请求（写进 0700 工作目录的 request.json，输入图同目录）。
struct LiveTextHelperRequest: Codable, Equatable {
    /// 输入图路径（必须在请求同一 0700 工作目录内）
    var inputPath: String
    /// "rgba" = 原始 RGBA 预乘字节（主进程省掉 PNG 编解码）；"png" = 兼容小图 / 回退路径
    var inputFormat: String
    var imageWidth: Int
    var imageHeight: Int
    var bytesPerRow: Int?
    var bitmapInfo: UInt32?
    /// 选区屏幕矩形 `[x, y, w, h]`（Cocoa 全局屏幕坐标，点，左下原点）
    var screenRect: [Double]
    /// 选区所在屏幕 frame `[x, y, w, h]`（Cocoa 全局坐标，点；提示浮窗定位与夹取用）
    var screenFrame: [Double]

    /// 原始 RGBA 位图格式（与 `VisionOCRRecognizer` 写入一致：sRGB、预乘 last、大端字节序）
    static let rawBitmapInfoValue: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue

    static func array(from rect: CGRect) -> [Double] {
        [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
    }

    /// `[x, y, w, h]` → 矩形：个数不对 / 非有限 / 宽高非正 → nil
    static func rect(from array: [Double]) -> CGRect? {
        guard array.count == 4, array.allSatisfy({ $0.isFinite }),
              array[2] > 0, array[3] > 0 else { return nil }
        return CGRect(x: array[0], y: array[1], width: array[2], height: array[3])
    }

    var screenRectValue: CGRect? { Self.rect(from: screenRect) }
    var screenFrameValue: CGRect? { Self.rect(from: screenFrame) }

    /// 原始 RGBA 布局校验（防超大尺寸触发乘法溢出 / 超大分配）：合法返回总字节数，非法返回 nil
    static let maxRawDimension = 32_768
    static let maxRawByteCount = 512 * 1024 * 1024

    static func validatedRawLayout(width: Int, height: Int, rowBytes: Int) -> (rowBytes: Int, byteCount: Int)? {
        guard width > 0, height > 0,
              width <= maxRawDimension, height <= maxRawDimension else { return nil }
        let (minRowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, rowBytes >= minRowBytes, rowBytes <= maxRawByteCount else { return nil }
        let (byteCount, byteOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !byteOverflow, byteCount > 0, byteCount <= maxRawByteCount else { return nil }
        return (rowBytes, byteCount)
    }

    /// 原始 RGBA 请求
    static func makeRaw(inputPath: String, imageWidth: Int, imageHeight: Int, bytesPerRow: Int,
                        bitmapInfo: UInt32 = rawBitmapInfoValue,
                        screenRect: CGRect, screenFrame: CGRect) -> LiveTextHelperRequest {
        LiveTextHelperRequest(inputPath: inputPath, inputFormat: "rgba",
                              imageWidth: imageWidth, imageHeight: imageHeight,
                              bytesPerRow: bytesPerRow, bitmapInfo: bitmapInfo,
                              screenRect: array(from: screenRect), screenFrame: array(from: screenFrame))
    }

    /// PNG 请求（回退路径；位图上下文创建失败时用）
    static func makePNG(inputPath: String, imageWidth: Int, imageHeight: Int,
                        screenRect: CGRect, screenFrame: CGRect) -> LiveTextHelperRequest {
        LiveTextHelperRequest(inputPath: inputPath, inputFormat: "png",
                              imageWidth: imageWidth, imageHeight: imageHeight,
                              bytesPerRow: nil, bitmapInfo: nil,
                              screenRect: array(from: screenRect), screenFrame: array(from: screenFrame))
    }

    /// 原始 RGBA 字节数（`inputFormat == "rgba"` 时合法才返回）
    var validatedRawByteCount: Int? {
        guard inputFormat == "rgba", let rowBytes = bytesPerRow,
              let layout = Self.validatedRawLayout(width: imageWidth, height: imageHeight, rowBytes: rowBytes) else {
            return nil
        }
        return layout.byteCount
    }
}

/// 选字 helper → 主进程的事件（stdout JSON Lines，一行一条）
struct LiveTextHelperEvent: Codable, Equatable {
    enum Kind: String, Codable {
        case analyzing   // 已显示面板，正在做 Live Text 分析
        case ready       // 分析完成，可以拖选了
        case copied      // 已把选中文字写进剪贴板（随后 0.3s 自动退出）
        case closed      // 面板退出（message = 退出原因）
        case failed      // 识别失败 / 无法启动（message = 原因）
    }

    var event: Kind
    var message: String? = nil

    static func analyzing() -> LiveTextHelperEvent { LiveTextHelperEvent(event: .analyzing) }
    static func ready() -> LiveTextHelperEvent { LiveTextHelperEvent(event: .ready) }
    static func copied() -> LiveTextHelperEvent { LiveTextHelperEvent(event: .copied) }
    static func closed(_ reason: String) -> LiveTextHelperEvent { LiveTextHelperEvent(event: .closed, message: reason) }
    static func failed(_ message: String) -> LiveTextHelperEvent { LiveTextHelperEvent(event: .failed, message: message) }
}

/// JSON Lines 线协议（与 `PinHelperWire` 同一套写法）：UTF-8 JSON + `\n`
enum LiveTextHelperWire {
    static func encode(_ event: LiveTextHelperEvent) -> Data {
        var out = (try? JSONEncoder().encode(event)) ?? Data()
        out.append(0x0A)
        return out
    }

    static func decode(line: Data) -> LiveTextHelperEvent? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(LiveTextHelperEvent.self, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到的数据任意切分（半行 / 多行 / 一行拆两次）
struct LiveTextHelperLineBuffer {
    private var buffer = Data()

    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// 取下一条完整事件；还没凑够一行 / 坏行（直接丢掉）→ nil
    mutating func nextEvent() -> LiveTextHelperEvent? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let event = LiveTextHelperWire.decode(line: line) { return event }
        }
        return nil
    }

    /// EOF 后收尾：没有换行结尾的残留也当最后一行解一次
    mutating func flush() -> LiveTextHelperEvent? {
        guard !buffer.isEmpty else { return nil }
        let line = buffer
        buffer = Data()
        return LiveTextHelperWire.decode(line: line)
    }
}

/// 选字 helper 退出时是否按「启动失败」给用户报错的纯决策（可单测）：
/// - 收到过任何事件（正常运行后用户 Esc / 复制后退出）→ 不报；
/// - 主进程主动 `stop()` 关 stdin（换选区 / 退出 App）→ 不报；
/// - 本次启动已经报过 / 超过启动期限 → 不报；
/// - 其余（没吐出任何事件就退出：崩溃、启动失败）→ 报「选字进程意外退出」。
enum LiveTextLaunchFailurePolicy {
    static func shouldReport(sawAnyEvent: Bool, alreadyReported: Bool,
                             stoppedByUs: Bool, withinLaunchDeadline: Bool) -> Bool {
        guard !sawAnyEvent, !alreadyReported, !stoppedByUs, withinLaunchDeadline else { return false }
        return true
    }
}
