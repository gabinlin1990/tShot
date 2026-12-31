import CoreGraphics
import Foundation

/// ui-helper 的入口约定（纯逻辑，可单测；`UIHelper` 与主进程客户端共用同一份常量）。
///
/// 设置窗 / 历史窗 / 首次引导 / OCR 结果面板这四个「标准 AppKit 控件窗口」搬进一个按需拉起的
/// `--ui-helper` 子进程：主进程不再开这些窗口，也就不付 AppKit / CoreText 的首次窗口缓存
/// （实测首窗后地板 ~35–40MB → 冷启 14–18MB）。
enum UIHelperProtocol {
    /// 隐藏子进程入口参数
    static let flag = "--ui-helper"
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --ui-helper` 误触
    static let envKey = "TSHOT_UI_HELPER"
    /// 最后一个窗口关闭后 helper 再等这么久（给「关掉设置马上又开历史」这类连开留窗口），
    /// 期间没有新窗口就退出、内存全还给系统
    static let idleExitDelay: TimeInterval = 3.0
    /// 同步请求（helper 等主进程回 `response`）最多等这么久，超时按失败处理、绝不把 helper 主线程挂死
    static let requestTimeout: TimeInterval = 3.0

    /// 是否应作为 ui-helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }
}

/// 由 ui-helper 承载的四个窗口
enum UIHelperWindow: String, Codable, CaseIterable, Hashable {
    case settings, history, guide, ocr
}

/// OCR 精确识别（refine）的进度状态：helper 把点击转给主进程，主进程分步回结果
enum UIHelperRefineState: String, Codable {
    /// 开始精确识别：按钮禁用 + 转圈
    case begin
    /// 精确结果已上屏
    case done
    /// 精确识别失败 / 没有文字 / 已不可用
    case failed
}

/// 开机自启开关的状态（`LaunchAtLoginStore.State` 的线上形态，JSON 友好）
enum UIHelperLaunchState: String, Codable {
    case unsupported, disabled, enabled, requiresApproval

    init(_ state: LaunchAtLoginStore.State) {
        switch state {
        case .unsupported: self = .unsupported
        case .disabled: self = .disabled
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        }
    }

    var state: LaunchAtLoginStore.State {
        switch self {
        case .unsupported: return .unsupported
        case .disabled: return .disabled
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        }
    }
}

/// ui-helper 的 IPC 消息（主进程 ↔ 子进程共用，纯 Codable，JSON Lines）。
///
/// 主进程是状态 owner：helper 只负责建窗口 / 展示，凡是会改主进程状态或需要主进程副作用的动作
/// （应用热键、删暂存、贴图、打开编辑器、检查更新、开机自启…）都以 `event` 发回主进程；
/// 需要结果的再带上 `requestID`，主进程回 `event: response`。
///
/// - 主进程 → 子进程 `command`：`openSettings` / `openHistory` / `openGuide` /
///   `showOCRResult` / `ocrRefineState` / `ocrError` / `ocrFixedRegionLost` / `ocrDismissPanel` / `shelfDidChange`
/// - 子进程 → 主进程 `event`：`windowOpened` / `windowClosed` 以及各种动作回传（见 `Event`）
struct UIHelperMessage: Codable, Equatable {
    enum Command: String, Codable {
        case openSettings, openHistory, openGuide
        case showOCRResult, ocrRefineState, ocrError
        /// 连续识别（结果追加）：面板开着时推送整份文档的最新文本 / 两段式状态
        case ocrDocumentUpdate
        /// 固定区域已失效（屏幕断开 / 区域不在屏内）：helper 收起面板、提示重选，之后回 `ocrReselect`
        case ocrFixedRegionLost
        /// 「重识上次区域」首次没有记录：helper 收起结果面板（不弹窗、不回事件），主进程直接回选区
        case ocrDismissPanel
        case shelfDidChange
    }

    enum Event: String, Codable {
        /// 窗口开 / 关（边沿事件）
        case windowOpened, windowClosed
        /// 应用某槽位的新热键（带 requestID；`response.ok == false` + `message` = 注册失败提示）
        case applyHotKey
        /// 设置窗正在 / 停止录制热键：主进程暂停 / 恢复全部全局热键（`stateOn` = 是否暂停）
        case setHotKeysSuspended
        /// 「恢复默认工具样式」：主进程清持久化 + 让当前遮罩用回默认样式
        case resetToolStyles
#if !TSHOT_STORE
        /// 设置里点「检查更新…」：主进程走自己的更新器
        case checkForUpdates
#endif
        /// 设置窗 / 引导窗改了状态栏图标开关：主进程更新状态栏
        case statusBarVisibilityChanged
        /// 设置窗改了界面语言：主进程重建菜单文案
        case languageChanged
        /// 设置窗改了外观（跟随系统 / 浅色 / 深色）：主进程应用深浅、重画浮层并转告贴图 / 录屏 helper
        case appearanceChanged
        /// 设置里调了暂存源图容量上限：主进程立刻按预算清理
        case enforceSourceBudget
        /// 设置里关掉「授权后自动继续」：主进程取消等待中的恢复
        case cancelPermissionResume
        /// 历史窗：删除一条暂存（带 requestID；`response.ok == false` 时 history 弹「操作失败」）
        case deleteShelfEntry
        /// 历史窗：打开文档编辑器（编辑器窗口留在主进程）
        case editShelfEntry
        /// 历史窗：「文字 / 二维码识别」：主进程跑 OCR（结果浮窗回 helper 显示）
        case ocrShelfEntry
        /// 历史窗：贴到屏幕（主进程 PinManager）
        case pinShelfEntry
        /// 历史窗：在 Finder 中显示
        case revealShelfEntry
        /// 结果面板：点了「精确识别」（`session` 配对）
        case ocrRefine
        /// 结果面板：点了「取消」（`session` 配对）——主进程停止精确档并尽快结束 OCR helper
        case ocrCancel
        /// 结果面板：用户动了界面（选中 / 复制 / 翻译）——草稿保护按段处理（`engagement` = selection / copied / translation）
        case ocrEngage
        /// 结果面板：连续识别——确认当前结果（复制 / 关闭）后回到选区继续识别或重抓固定区域（`session` 配对）
        case ocrContinue
        /// 结果面板：「重选区域」/ 固定区域失效提示后重新框选（`session` 配对）
        case ocrReselect
        /// 结果面板：「重新识别」——对上次的固定区域重新抓屏 + OCR（`session` 配对，面板不关）
        case ocrRecapture
        /// 结果面板：已关闭（`session` 配对）
        case ocrPanelClosed
        /// helper 窗口里按了「退出 tShot ⌘Q」：主进程走正常的退出确认 / 清理
        case requestQuit
        /// 开机自启开关：`stateOn == nil` = 只查状态；带值 = 设置后再回状态（带 requestID）
        case setLaunchAtLogin
        /// 对带 `requestID` 的 event 的回应
        case response
    }

    var command: Command? = nil
    var event: Event? = nil

    /// windowOpened / windowClosed 的窗口
    var window: UIHelperWindow? = nil
    /// openSettings 要定位到的页（`SettingsPage.rawValue`）
    var page: String? = nil

    /// 请求编号（带回应的 event 与 `response` 配对）
    var requestID: Int? = nil

    /// applyHotKey：槽位（`HotKeySlot.rawValue`）+ 新配置
    var slot: String? = nil
    var hotKey: HotKeyConfig? = nil
    /// 历史窗动作（deleteShelfEntry / editShelfEntry / ocrShelfEntry / pinShelfEntry / revealShelfEntry）：条目 id
    var entryID: String? = nil

    /// setHotKeysSuspended：是否暂停；setLaunchAtLogin：目标开关状态（nil = 只查状态）
    var stateOn: Bool? = nil
    /// setLaunchAtLogin 回应：当前系统登录项状态
    var launchState: String? = nil

    /// OCR 会话编号（showOCRResult / ocrRefineState / ocrRefine / ocrCancel / ocrPanelClosed 配对）
    var session: Int? = nil
    /// showOCRResult / ocrDocumentUpdate：结果全文（原始逐行文本）/ `ocrRefineState(done)`：精确结果全文
    var text: String? = nil
    /// showOCRResult / ocrDocumentUpdate：智能合段后的文本（按行框几何算出的段落；nil = 退回 text）
    var mergedText: String? = nil
    /// showOCRResult：true = 连续识别文档模式（文本 = 已追加的多段合并结果，后续更新走 ocrDocumentUpdate）
    var documentMode: Bool? = nil
    /// 识别档位 "fast" / "accurate"
    var level: String? = nil
    /// showOCRResult：两段式——快速结果先上屏、精确结果稍后经 `ocrRefineState(done)` 送来；
    /// 面板显示「正在精确识别…」+「取消」按钮
    var accuratePending: Bool? = nil
    /// 文档模式：是否还有段在等精确档 / 是否有压着的精确结果（面板据此显示转圈 / 精确识别按钮 / 提示）
    var hasHeldAccurate: Bool? = nil
    /// 草稿保护（ocrEngage）：用户做了什么交互 "selection" / "copied" / "translation"
    var engagement: String? = nil
    /// 二维码 / 条码里可打开的链接
    var linkURL: String? = nil
    /// 是否识别到二维码 / 条码（决定标题）
    var isBarcode: Bool? = nil
    var barcodeNotice: String? = nil
    /// showOCRResult：主进程当时那块屏的 displayID（helper 用它挑 NSScreen 居中）
    var displayID: UInt32? = nil
    /// `[x, y, w, h]` 全局屏幕坐标（Cocoa 点）：ocrShelfEntry 时是历史窗 frame（OCR 进度提示定位）
    var frame: [Double]? = nil
    /// ocrRefineState：begin / done / failed
    var refineState: UIHelperRefineState? = nil
    /// ocrError / ocrRefineState(failed) / response 失败文案
    var message: String? = nil

    /// response：是否成功
    var ok: Bool? = nil
    /// response（applyHotKey）：失败时原快捷键的回滚注册也失败了（该槽位当前没有热键生效）
    var rollbackFailed: Bool? = nil

    /// `[x, y, w, h]` → `CGRect`（个数不对 / 含非有限值 → nil）
    static func rect(from array: [Double]?) -> CGRect? {
        guard let array, array.count == 4, array.allSatisfy({ $0.isFinite }) else { return nil }
        return CGRect(x: array[0], y: array[1], width: array[2], height: array[3])
    }

    /// `CGRect` → `[x, y, w, h]`
    static func array(from rect: CGRect) -> [Double] {
        [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
    }

    /// 把主进程给出的回应装配成 `response` 消息（requestID 照抄请求；请求没带编号 → nil）
    static func response(to request: UIHelperMessage, reply: UIHelperReply) -> UIHelperMessage? {
        guard let requestID = request.requestID else { return nil }
        return UIHelperMessage(event: .response, requestID: requestID, launchState: reply.launchState,
                               message: reply.message, ok: reply.ok, rollbackFailed: reply.rollbackFailed)
    }
}

/// 主进程对一条 helper `event` 的回应（`response` 消息的纯数据部分）
struct UIHelperReply: Equatable {
    var ok: Bool = true
    /// 失败文案（applyHotKey：给录制框的红字提示；deleteShelfEntry：「操作失败」的详情）
    var message: String? = nil
    /// setLaunchAtLogin 的回应：`UIHelperLaunchState` 原始值
    var launchState: String? = nil
    /// applyHotKey 失败时：回滚注册原快捷键也失败了（设置页要原样显示回滚失败提示，不能谎称已恢复）
    var rollbackFailed: Bool? = nil

    static let success = UIHelperReply(ok: true)
}

/// OCR 档位与线上字符串互转（`OCRRecognitionLevel` 没有原始值）
enum UIHelperOCRLevel {
    static let fast = "fast"
    static let accurate = "accurate"

    static func wire(_ level: OCRRecognitionLevel) -> String {
        switch level {
        case .fast: return fast
        case .accurate: return accurate
        }
    }

    static func parse(_ raw: String?) -> OCRRecognitionLevel? {
        switch raw {
        case fast: return .fast
        case accurate: return .accurate
        default: return nil
        }
    }
}

/// JSON Lines 线协议：一条消息一行（UTF-8 JSON + `\n`），两边共用同一套编解码。
enum UIHelperWire {
    /// 编码成一行（JSON + `\n`）；编码失败时退化成空行（对端解码得到 nil，直接丢掉）
    static func encode(_ message: UIHelperMessage) -> Data {
        var out = (try? JSONEncoder().encode(message)) ?? Data()
        out.append(0x0A)
        return out
    }

    /// 解码一行（空行 / 坏 JSON / 未知 command/event → nil）
    static func decode(line: Data) -> UIHelperMessage? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(UIHelperMessage.self, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到的数据任意切分（半行、多行、一行拆两次），
/// `append` 喂进去，`nextMessage` 每次吐出一条完整消息。
struct UIHelperLineBuffer {
    private var buffer = Data()

    /// 喂进一段新读到的字节
    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// 取出下一条完整消息；还没凑够一行 / 这一行解不出来（直接丢掉）→ nil
    mutating func nextMessage() -> UIHelperMessage? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let message = UIHelperWire.decode(line: line) {
                return message
            }
        }
        return nil
    }
}

/// 这轮 helper 进程里哪些窗口正开着（纯状态；helper 侧用它决定何时空退出，主进程侧也留一份镜像）
struct UIHelperWindowState: Equatable {
    private(set) var open: Set<UIHelperWindow> = []

    var isEmpty: Bool { open.isEmpty }
    func isOpen(_ window: UIHelperWindow) -> Bool { open.contains(window) }

    /// 记一个窗口已打开（重复记无副作用）
    mutating func markOpened(_ window: UIHelperWindow) {
        open.insert(window)
    }

    /// 记一个窗口已关闭（没记过也无副作用）
    mutating func markClosed(_ window: UIHelperWindow) {
        open.remove(window)
    }

    mutating func reset() {
        open.removeAll()
    }
}

/// helper 侧同步请求的回应等待盒（线程安全）：`register` → 发请求 → `wait` 拿回应。
///
/// 必须**先 `register` 再发**：主进程回得比 `wait` 调用早时回应也不能丢。
/// 回应从读队列（后台线程）`deliver`，`wait` 在主线程等；超时返回 nil 并清掉登记，
/// 迟到 / 没登记的回应一律丢弃。
final class UIHelperReplyWaiter: @unchecked Sendable {
    private let condition = NSCondition()
    private var pending: Set<Int> = []
    private var replies: [Int: UIHelperReply] = [:]

    /// 发送请求前登记编号（否则早到的回应会被丢）
    func register(requestID: Int) {
        condition.lock()
        pending.insert(requestID)
        condition.unlock()
    }

    /// 放弃一次等待（发送失败时清登记）
    func cancel(requestID: Int) {
        condition.lock()
        pending.remove(requestID)
        replies.removeValue(forKey: requestID)
        condition.unlock()
    }

    /// 收到 `response` 消息时调用（任意线程）
    func deliver(requestID: Int, reply: UIHelperReply) {
        condition.lock()
        if pending.contains(requestID) {
            replies[requestID] = reply
            condition.broadcast()
        }
        condition.unlock()
    }

    /// 等 `requestID` 的回应；超时返回 nil
    func wait(requestID: Int, timeout: TimeInterval) -> UIHelperReply? {
        condition.lock()
        let deadline = Date(timeIntervalSinceNow: timeout)
        var result = replies.removeValue(forKey: requestID)
        while result == nil {
            if !condition.wait(until: deadline) { break }
            result = replies.removeValue(forKey: requestID)
        }
        pending.remove(requestID)
        replies.removeValue(forKey: requestID)
        condition.unlock()
        return result
    }
}

