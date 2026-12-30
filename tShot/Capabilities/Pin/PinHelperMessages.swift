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
/// - 主进程 → 子进程：`command`（create / close / closeAll / setClickThrough / clearClickThrough /
///   clampToScreens / appearanceChanged / hideAll / showAll / replaceImage / setInShelf）
/// - 子进程 → 主进程：`event`（created / closed / frame / opacity / clickThrough / loadFailed /
///   shadow / border / visibility / requestEdit / requestOCR / requestOpenFile / requestSaveToShelf / replaceFailed）
///
/// 同一条消息里只填 `command` 或 `event` 之一，其余字段按需填。
struct PinHelperMessage: Codable, Equatable {
    enum Command: String, Codable {
        case create, close, closeAll, setClickThrough, clearClickThrough, clampToScreens, appearanceChanged
        /// 全局隐藏 / 显示全部贴图（保留窗口状态与位置）
        case hideAll, showAll
        /// 替换某张贴图的内容（从文件打开 / 标注回写）：`path` 是临时 PNG，
        /// `pointWidth`/`pointHeight` 是新内容 100% 基准尺寸，`frame` 是新窗口 frame
        case replaceImage
        /// 更新某张贴图是否已入暂存库（决定右键「保存至暂存库」是否显示）
        case setInShelf
    }

    enum Event: String, Codable {
        case created, closed, frame, opacity, clickThrough, loadFailed
        /// 用户切换了阴影（主进程持久化）
        case shadow
        /// 用户切换了 1px 细边框（主进程持久化）
        case border
        /// 全局隐藏 / 显示状态变了（主进程更新镜像与菜单）
        case visibility
        /// 用户点了「标注 / 识别文字 / 从文件打开 / 保存至暂存库」：helper 写好临时 PNG，主进程执行
        case requestEdit, requestOCR, requestOpenFile, requestSaveToShelf
        /// replaceImage 在 helper 里解码失败（保留旧图）
        case replaceFailed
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
    /// create：是否已经在暂存库（截图 / 暂存来源 = true；剪贴板 / 文件 = false）
    var inShelf: Bool? = nil
    /// setInShelf 命令：新的入库状态
    var inShelfState: Bool? = nil
    /// visibility 事件：当前是否全部隐藏
    var hidden: Bool? = nil
    /// shadow 事件：当前是否显示阴影
    var shadow: Bool? = nil
    /// border 事件：当前是否显示 1px 细边框
    var border: Bool? = nil
    /// requestOpenFile：菜单弹出 / 点击时是否按住 Option（true = 新建贴图）
    var optionHeld: Bool? = nil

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

/// 贴图 helper 侧的命令闸门（纯逻辑）：只接受「真的会改变状态」的命令，
/// 重复 / 已一致 / 不认识的 id 一律挡掉、不回事件 —— 防止主进程 ↔ helper 因为状态回传再来回发命令（回环）。
struct PinCommandGate: Equatable {
    private(set) var visibility = PinVisibilityState()
    private(set) var knownIDs: Set<Int> = []
    /// 每张贴图的入库状态（setInShelf 重复值挡掉）
    private(set) var inShelfByID: [Int: Bool] = [:]

    /// 新建贴图后登记 id；返回是否为新 id
    @discardableResult
    mutating func register(id: Int) -> Bool {
        knownIDs.insert(id).inserted
    }

    /// 贴图关闭 / 清理后移除
    mutating func unregister(id: Int) {
        knownIDs.remove(id)
        inShelfByID.removeValue(forKey: id)
    }

    /// helper 自己（右键菜单 / 快捷键）切了隐藏状态：先记账，主进程之后补发的同一命令会被挡掉
    mutating func noteLocalVisibility(hidden: Bool) {
        visibility.apply(hidden: hidden)
    }

    /// 新贴图在全部隐藏状态下贴出 → 取消隐藏（返回是否变化）
    mutating func revealOnCreate() -> Bool {
        visibility.apply(hidden: false)
    }

    /// 这条命令是否应该执行（false = 重复 / 过期 / 未知 id，直接忽略，不回事件）
    mutating func shouldApply(_ message: PinHelperMessage) -> Bool {
        guard let command = message.command else { return false }
        switch command {
        case .hideAll:
            guard !knownIDs.isEmpty else { return false }
            return visibility.apply(hidden: true)
        case .showAll:
            guard !knownIDs.isEmpty else { return false }
            return visibility.apply(hidden: false)
        case .replaceImage:
            guard let id = message.id, knownIDs.contains(id) else { return false }
            return true
        case .setInShelf:
            guard let id = message.id, knownIDs.contains(id), let state = message.inShelfState else { return false }
            if inShelfByID[id] == state { return false }
            inShelfByID[id] = state
            return true
        case .create:
            if let id = message.id { knownIDs.insert(id) }
            return true
        case .close, .closeAll, .setClickThrough, .clearClickThrough, .clampToScreens, .appearanceChanged:
            return true
        }
    }

    /// 收到主进程 hideAll / showAll 并执行后，同步本端镜像（不重复触发事件）
    mutating func noteAppliedVisibility(_ hidden: Bool) {
        visibility.apply(hidden: hidden)
    }
}
