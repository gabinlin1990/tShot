import CoreGraphics
import Foundation

/// 贴图 helper 的入口约定（纯逻辑，可单测；`PinHelper` 与主进程客户端共用同一份常量）。
enum PinHelperProtocol {
    /// 隐藏子进程入口参数
    static let flag = "--pin-helper"
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --pin-helper` 误触（那会开出一个抢不到也关不掉的空窗口进程）
    static let envKey = "TSHOT_PIN_HELPER"

    /// 是否应作为贴图 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }
}

/// 贴图 helper 的 IPC 消息（主进程 ↔ 子进程共用，纯 Codable）。
///
/// 贴图窗口（`PinWindowController`）跑在子进程里（见 `PinHelper`），主进程只保留一份镜像状态：
/// - 主进程 → 子进程：`command`（create / close / closeAll / setClickThrough / clearClickThrough / clampToScreens）
/// - 子进程 → 主进程：`event`（created / closed / frame / opacity / clickThrough / loadFailed）
///
/// 同一条消息里只填 `command` 或 `event` 之一，其余字段按需填。
struct PinHelperMessage: Codable, Equatable {
    enum Command: String, Codable {
        case create, close, closeAll, setClickThrough, clearClickThrough, clampToScreens, appearanceChanged
    }

    enum Event: String, Codable {
        case created, closed, frame, opacity, clickThrough, loadFailed
    }

    var command: Command? = nil
    var event: Event? = nil
    var id: Int? = nil
    /// create：图片文件路径（主进程把字节 / 暂存成品写成文件，helper 自己去解码）
    var path: String? = nil
    /// create：图像像素尺寸（状态栏菜单显示用；helper 以文件实际解码结果为准）
    var pixelWidth: Int? = nil
    var pixelHeight: Int? = nil
    /// create：100% 时的显示尺寸（点）；<= 0 时 helper 按像素 / 2 兜底
    var pointWidth: Double? = nil
    var pointHeight: Double? = nil
    /// create / created / frame：窗口 frame = `[x, y, w, h]`（Cocoa 全局屏幕坐标，点）
    var frame: [Double]? = nil
    /// create 的初值 / opacity 事件的 value
    var opacity: Double? = nil
    /// create 初值 / setClickThrough 的开关 / clickThrough 事件
    var clickThrough: Bool? = nil
    /// created 事件回传：贴图窗口的 CGWindowID（主进程拿它把贴图算进截图画面）
    var windowNumber: Int? = nil

    /// `[x, y, w, h]` → `CGRect`（个数不对 / 含非有限值 → nil）
    static func rect(from array: [Double]?) -> CGRect? {
        guard let array, array.count == 4, array.allSatisfy({ $0.isFinite }) else { return nil }
        return CGRect(x: array[0], y: array[1], width: array[2], height: array[3])
    }

    /// `CGRect` → `[x, y, w, h]`
    static func array(from rect: CGRect) -> [Double] {
        [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
    }
}

/// JSON Lines 线协议：一条消息一行（UTF-8 JSON + `\n`），两边共用同一套编解码。
enum PinHelperWire {
    /// 编码成一行（JSON + `\n`）；编码失败时退化成空行（对端解码得到 nil，直接丢掉）
    static func encode(_ message: PinHelperMessage) -> Data {
        var out = (try? JSONEncoder().encode(message)) ?? Data()
        out.append(0x0A)
        return out
    }

    /// 解码一行（空行 / 坏 JSON → nil）
    static func decode(line: Data) -> PinHelperMessage? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(PinHelperMessage.self, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到的数据任意切分（半行、多行、一行拆两次），
/// `append` 喂进去，`nextMessage` 每次吐出一条完整消息。
struct PinHelperLineBuffer {
    private var buffer = Data()

    /// 喂进一段新读到的字节
    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// 取出下一条完整消息；还没凑够一行 / 这一行解不出来（直接丢掉）→ nil
    mutating func nextMessage() -> PinHelperMessage? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let message = PinHelperWire.decode(line: line) {
                return message
            }
        }
        return nil
    }
}
