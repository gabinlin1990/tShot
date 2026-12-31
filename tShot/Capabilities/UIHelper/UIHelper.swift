import Cocoa
import Darwin
import Foundation
import os

private let uiHelperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "UIHelper")

/// 四个「标准 AppKit 控件窗口」的子进程宿主：设置窗（`SettingsWindowController`）、历史窗
/// （`HistoryWindowController`）、首次引导（`FirstLaunchGuideWindowController`）、OCR 结果面板
/// （`OCRResultPanelController`）。
///
/// 背景：主进程第一次开任何标准 AppKit 控件窗口之后，AppKit / CoreText 的首次窗口缓存就留在
/// 进程里、不可释放（首窗后地板 ~35–40MB）。把这四个窗口整体搬到按需拉起的 `--ui-helper`
/// 子进程（同一个可执行文件 + 隐藏参数 + `TSHOT_UI_HELPER=1`），主进程冷启到底只有 14–18MB，
/// 关掉窗口 3 秒后 helper 退出、内存整块还给系统。
///
/// 主进程是状态 owner：helper 只建窗口 / 展示，改主进程状态或要主进程副作用的动作
/// （应用热键、删暂存、贴图、打开编辑器、检查更新、开机自启…）都发回主进程执行；
/// 需要结果的带 `requestID` 同步等 `response`（`UIHelperReplyWaiter`，超时 3 秒兜底）。
enum UIHelper {
    /// 隐藏子进程入口参数
    static let flag = UIHelperProtocol.flag
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --ui-helper` 误触
    static let envKey = UIHelperProtocol.envKey

    /// 是否应作为 ui-helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        UIHelperProtocol.shouldRun(arguments: arguments, environment: environment)
    }

    /// 子进程入口：起一个只跑这四个窗口的 NSApplication（不返回）
    static func runAsHelperAndExit() -> Never {
        let app = NSApplication.shared
        // 不留 Dock 图标 / 菜单栏，只当窗口宿主（与其它 helper 一致）
        app.setActivationPolicy(.accessory)
        AppearanceSync.start()
        let server = UIHelperServer()
        // 强引用保活到 app.run() 返回（ARC 可能提前放掉只用过一次的局部变量）
        withExtendedLifetime(server) {
            app.run()
        }
        exit(0)
    }
}

/// helper 侧服务端：收主进程命令（stdin）→ 开 / 关窗口、回事件（stdout）。
final class UIHelperServer: NSObject {
    /// 当前进程这份服务端（窗口控制器里的动作经它回传主进程）
    static weak var shared: UIHelperServer?

    // MARK: - 窗口

    private var settingsController: SettingsWindowController?
    private var historyController: HistoryWindowController?
    private var guideController: FirstLaunchGuideWindowController?
    private var ocrController: OCRResultPanelController?
    /// 当前结果面板的会话编号（与主进程 `showOCRResult` 的 `session` 配对）
    private var ocrSession: Int?
    /// 结果面板弹出前 helper 里哪个窗口拿着键盘（面板关掉后还给它）
    private weak var ocrReturnWindow: NSWindow?
    private weak var ocrReturnResponder: NSView?
    /// 这轮 helper 里开着哪些窗口（空 → 安排空闲退出）
    private var windowState = UIHelperWindowState()
    private var idleExitWork: DispatchWorkItem?

    // MARK: - 进程 / 管道

    private let output = FileHandle.standardOutput
    /// 串行写 stdout（命令处理在主线程、事件从主线程发，统一排队写整行）
    private let writeQueue = DispatchQueue(label: "tShot.UIHelper.write")
    /// 串行读 stdin（增量切行的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.UIHelper.read")
    private var lineBuffer = UIHelperLineBuffer()
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readSource: DispatchSourceRead?

    // MARK: - 同步请求

    private let replies = UIHelperReplyWaiter()
    /// 同步请求编号（只在主线程递增）
    private var nextRequestID = 1
    /// 本进程里观察的通知（语言 / 状态栏图标变化 → 回传给主进程）
    private var observers: [NSObjectProtocol] = []

    /// 「退出 tShot ⌘Q」菜单项（语言切换时改标题）
    private var quitMenuItem: NSMenuItem?

    override init() {
        super.init()
        UIHelperServer.shared = self
        setupMainMenu()
        observeLocalNotifications()
        startReadingStdin()
    }

    /// 窗口能 key / 能接键盘的最小主菜单：只有「退出 tShot ⌘Q」
    /// （accessory App 没有菜单栏，但窗口激活时 ⌘Q 要靠 NSApp.mainMenu 才生效；原进程内由 AppDelegate 建）
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "tShot")
        let quit = NSMenuItem(title: L10n.t("退出 tShot", "Quit tShot"),
                              action: #selector(quitApplication(_:)), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
        quitMenuItem = quit
    }

    /// helper 窗口里按 ⌘Q：转给主进程走正常退出确认 / 收尾（helper 自己随主进程关 stdin 读到 EOF 退出）
    @objc private func quitApplication(_ sender: Any?) {
        send(UIHelperMessage(event: .requestQuit))
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - stdin（主进程命令）

    /// 从 stdin 读命令；**读到 EOF（主进程退出 / 主动关管道）直接 exit(0)**，绝不留孤儿进程
    private func startReadingStdin() {
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: readQueue)
        source.setEventHandler { [weak self] in
            guard let self else { exit(0) }
            let count = self.readBuffer.withUnsafeMutableBytes { raw in
                read(STDIN_FILENO, raw.baseAddress, raw.count)
            }
            if count > 0 {
                self.consume(Data(self.readBuffer[0..<count]))
            } else if count == 0 {
                uiHelperLogger.info("stdin EOF，ui-helper 退出")
                exit(0)
            } else if errno != EINTR {
                uiHelperLogger.error("读 stdin 失败（errno \(errno)），ui-helper 退出")
                exit(0)
            }
        }
        source.resume()
        readSource = source
    }

    /// 切行（在 `readQueue` 上）：`response` 直接交给等待盒（主线程可能正阻塞在等它），其余送主线程按顺序处理
    private func consume(_ data: Data) {
        lineBuffer.append(data)
        var messages: [UIHelperMessage] = []
        while let message = lineBuffer.nextMessage() {
            messages.append(message)
        }
        guard !messages.isEmpty else { return }
        var commands: [UIHelperMessage] = []
        for message in messages {
            if message.event == .response, let requestID = message.requestID {
                replies.deliver(requestID: requestID,
                                reply: UIHelperReply(ok: message.ok ?? true,
                                                     message: message.message,
                                                     launchState: message.launchState))
            } else {
                commands.append(message)
            }
        }
        guard !commands.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            for message in commands {
                self?.handle(message)
            }
        }
    }

    // MARK: - stdout（往主进程回事件）

    private func send(_ message: UIHelperMessage) {
        let data = UIHelperWire.encode(message)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.output.write(contentsOf: data)
            } catch {
                // 主进程已经不读了（正在退出）：等它关掉 stdin 我们自然退出
                uiHelperLogger.error("写 stdout 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - 同步请求（等主进程回 response）

    /// 登记 → 发请求 → 等回应（超时 nil）
    private func request(_ message: UIHelperMessage) -> UIHelperReply? {
        let requestID = nextRequestID
        nextRequestID += 1
        replies.register(requestID: requestID)
        var outgoing = message
        outgoing.requestID = requestID
        send(outgoing)
        let reply = replies.wait(requestID: requestID, timeout: UIHelperProtocol.requestTimeout)
        if reply == nil {
            replies.cancel(requestID: requestID)
        }
        return reply
    }

    /// 请主进程应用某槽位新热键：nil = 成功；非 nil = 注册失败（带「回滚旧键是否也失败」）
    private func applyHotKey(slot: HotKeySlot, config: HotKeyConfig) -> HotKeyApplyFailure? {
        guard let reply = request(UIHelperMessage(event: .applyHotKey, slot: slot.rawValue, hotKey: config)) else {
            // 主进程没回（超时）：按注册失败提示，别让录制框停在「已应用」
            return HotKeyApplyFailure(message: HotKeyApply.failureMessage(for: config), rollbackFailed: false)
        }
        if reply.ok { return nil }
        return HotKeyApplyFailure(message: reply.message ?? HotKeyApply.failureMessage(for: config),
                                  rollbackFailed: reply.rollbackFailed ?? false)
    }

    /// 开机自启：`desired == nil` 只查状态；带值先设置再回状态
    private func requestLaunchAtLogin(_ desired: Bool?) -> UIHelperReply? {
        request(UIHelperMessage(event: .setLaunchAtLogin, stateOn: desired))
    }

    private func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        guard let reply = requestLaunchAtLogin(enabled) else { return false }
        return reply.ok
    }

    private func launchAtLoginState() -> LaunchAtLoginStore.State {
        guard let reply = requestLaunchAtLogin(nil),
              let raw = reply.launchState,
              let state = UIHelperLaunchState(rawValue: raw) else {
            // 主进程没回：退回本进程读系统状态（同 bundle，读数与主进程一致）
            return LaunchAtLoginService.state
        }
        return state.state
    }

    // MARK: - 命令处理（全部主线程）

    private func handle(_ message: UIHelperMessage) {
        guard let command = message.command else {
            uiHelperLogger.error("收到没有 command 的消息，忽略")
            return
        }
        switch command {
        case .openSettings: handleOpenSettings(page: message.page)
        case .openHistory: handleOpenHistory()
        case .openGuide: handleOpenGuide()
        case .showOCRResult: handleShowOCRResult(message)
        case .ocrRefineState: handleOCRRefineState(message)
        case .ocrDocumentUpdate: handleOCRDocumentUpdate(message)
        case .ocrError: handleOCRError(message)
        case .ocrFixedRegionLost: handleOCRFixedRegionLost(message)
        case .ocrDismissPanel: handleOCRDismissPanel(message)
        case .shelfDidChange: handleShelfDidChange()
        }
        scheduleIdleExitIfNeeded()
    }

    // MARK: - 设置窗

    private func handleOpenSettings(page: String?) {
        cancelIdleExit()
        let alreadyOpen = settingsController != nil
        let controller = settingsController ?? makeSettingsController()
        if let page, let target = SettingsPage(rawValue: page), target != controller.selectedPage {
            controller.switchPage(to: target)
        }
        if !alreadyOpen {
            settingsController = controller
            windowState.markOpened(.settings)
            send(UIHelperMessage(event: .windowOpened, window: .settings))
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// 设置窗的接线：与原先 `AppDelegate.openSettings` 同口径，只是副作用全线过一条消息回主进程
    private func makeSettingsController() -> SettingsWindowController {
        let controller = SettingsWindowController(
            currentCaptureConfig: { HotKeyConfig.load(slot: .capture) },
            currentFullScreenConfig: { HotKeyConfig.load(slot: .fullScreen) },
            currentWindowConfig: { HotKeyConfig.load(slot: .window) },
            currentRecordingConfig: { HotKeyConfig.load(slot: .recording) },
            currentFullScreenRecordingConfig: { HotKeyConfig.load(slot: .fullScreenRecording) },
            currentWindowRecordingConfig: { HotKeyConfig.load(slot: .windowRecording) },
            currentPinConfig: { HotKeyConfig.load(slot: .pin) },
            currentHistoryConfig: { HotKeyConfig.load(slot: .history) },
            currentOCRConfig: { HotKeyConfig.load(slot: .ocr) },
            currentColorPickerConfig: { HotKeyConfig.load(slot: .colorPicker) },
            onRecordingStateChange: { [weak self] recording in
                // 录新快捷键时主进程暂停全部全局热键（避免按到旧组合直接触发功能），录完恢复
                self?.send(UIHelperMessage(event: .setHotKeysSuspended, stateOn: recording))
            },
            onCaptureConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .capture, config: config)
            },
            onFullScreenConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .fullScreen, config: config)
            },
            onWindowConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .window, config: config)
            },
            onRecordingConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .recording, config: config)
            },
            onFullScreenRecordingConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .fullScreenRecording, config: config)
            },
            onWindowRecordingConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .windowRecording, config: config)
            },
            onPinConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .pin, config: config)
            },
            onHistoryConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .history, config: config)
            },
            onOCRConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .ocr, config: config)
            },
            onColorPickerConfigChange: { [weak self] config in
                self?.applyHotKey(slot: .colorPicker, config: config)
            },
            onResetToolStyles: { [weak self] in
                self?.send(UIHelperMessage(event: .resetToolStyles))
            },
            // 开机自启：SMAppService 归主进程操作（同 bundle，但只有主实例是「登录项 App」）。
            // 经 init 传入：建首屏（「通用」页）就要读登录项状态，晚一步设就会退回本进程读数
            launchAtLoginActions: LaunchAtLoginActions(
                setEnabled: { [weak self] enabled in self?.setLaunchAtLogin(enabled) ?? false },
                state: { [weak self] in self?.launchAtLoginState() ?? LaunchAtLoginService.state }
            )
        )
#if !TSHOT_STORE
        // 「检查更新…」由主进程的 UpdateSupport（AppUpdater 更新器）跑（更新进度 / 重启用主进程那条链路）
        controller.onCheckForUpdates = { [weak self] in
            self?.send(UIHelperMessage(event: .checkForUpdates))
        }
#endif
        // 关掉「授权后自动继续」：取消主进程里等待中的恢复
        controller.onCancelPermissionResume = { [weak self] in
            self?.send(UIHelperMessage(event: .cancelPermissionResume))
        }
        // 调低源图容量上限：让主进程立刻按预算清理（暂存写入只归主进程）
        controller.onEnforceSourceBudget = { [weak self] in
            self?.send(UIHelperMessage(event: .enforceSourceBudget))
        }
        controller.onClose = { [weak self] in
            guard let self else { return }
            self.settingsController = nil
            self.windowState.markClosed(.settings)
            self.send(UIHelperMessage(event: .windowClosed, window: .settings))
            self.scheduleIdleExitIfNeeded()
        }
        return controller
    }

    // MARK: - 历史窗

    private func handleOpenHistory() {
        cancelIdleExit()
        if historyController == nil {
            let controller = HistoryWindowController()
            controller.onClose = { [weak self] in
                guard let self else { return }
                self.historyController = nil
                self.windowState.markClosed(.history)
                self.send(UIHelperMessage(event: .windowClosed, window: .history))
                self.scheduleIdleExitIfNeeded()
            }
            historyController = controller
            windowState.markOpened(.history)
            send(UIHelperMessage(event: .windowOpened, window: .history))
        }
        historyController?.present()
    }

    // MARK: - 历史窗动作回主进程（主进程是暂存 / 贴图 / 编辑器 / OCR 的 owner）

    /// 历史窗：打开文档编辑器（编辑器窗口留在主进程）
    func requestEdit(entryID: String) {
        send(UIHelperMessage(event: .editShelfEntry, entryID: entryID))
    }

    /// 历史窗：「文字 / 二维码识别」：主进程跑 OCR（进度提示 / 结果面板各归各进程）
    func requestOCR(entryID: String, windowFrame: CGRect?) {
        let frame = windowFrame.map { UIHelperMessage.array(from: $0) }
        send(UIHelperMessage(event: .ocrShelfEntry, entryID: entryID, frame: frame))
    }

    /// 历史窗：贴到屏幕（主进程 PinManager 交给贴图 helper 解码）
    func requestPin(entryID: String) {
        send(UIHelperMessage(event: .pinShelfEntry, entryID: entryID))
    }

    /// 历史窗：在 Finder 中显示暂存文件
    func requestReveal(entryID: String) {
        send(UIHelperMessage(event: .revealShelfEntry, entryID: entryID))
    }

    /// 历史窗：删除一条暂存（暂存写入只归主进程；同步等结果，false = 删失败）
    func requestDelete(entryID: String) -> Bool {
        guard let reply = request(UIHelperMessage(event: .deleteShelfEntry, entryID: entryID)) else {
            return false
        }
        return reply.ok
    }

    // MARK: - 首次引导

    private func handleOpenGuide() {
        cancelIdleExit()
        if guideController == nil {
            let controller = FirstLaunchGuideWindowController(
                capture: HotKeyConfig.load(slot: .capture),
                fullScreen: HotKeyConfig.load(slot: .fullScreen),
                window: HotKeyConfig.load(slot: .window),
                recording: HotKeyConfig.load(slot: .recording),
                fullScreenRecording: HotKeyConfig.load(slot: .fullScreenRecording),
                windowRecording: HotKeyConfig.load(slot: .windowRecording),
                pin: HotKeyConfig.load(slot: .pin),
                history: HotKeyConfig.load(slot: .history),
                ocr: HotKeyConfig.load(slot: .ocr),
                colorPicker: HotKeyConfig.load(slot: .colorPicker),
                onOpenSettings: { [weak self] in self?.openSettingsFromGuide() },
                onClose: { [weak self] in
                    guard let self else { return }
                    self.guideController = nil
                    self.windowState.markClosed(.guide)
                    self.send(UIHelperMessage(event: .windowClosed, window: .guide))
                    self.scheduleIdleExitIfNeeded()
                }
            )
            guideController = controller
            windowState.markOpened(.guide)
            send(UIHelperMessage(event: .windowOpened, window: .guide))
        }
        guideController?.present()
    }

    /// 引导里的「打开设置…」：设置窗本来就在这个进程里 → 本地直接开并定位到「通用」
    private func openSettingsFromGuide() {
        handleOpenSettings(page: SettingsPage.general.rawValue)
        scheduleIdleExitIfNeeded()
    }

    // MARK: - OCR 结果面板

    private func handleShowOCRResult(_ message: UIHelperMessage) {
        cancelIdleExit()
        let session = message.session ?? 0
        // 记下弹出前的键盘焦点（历史窗 / 设置窗 / 引导窗），面板关掉后还给它
        if ocrController == nil, let key = NSApp.keyWindow {
            ocrReturnWindow = key
            ocrReturnResponder = key.firstResponder as? NSView
        }
        // 又一个结果来了（上一条没关）：摘掉回调直接收掉旧面板，状态由新会话接管
        if let previous = ocrController {
            previous.onRefine = nil
            previous.onCancel = nil
            previous.onRecapture = nil
            previous.onEngage = nil
            previous.onClose = nil
            previous.close()
            ocrController = nil
            ocrSession = nil
        }
        // 翻译器工厂是 @MainActor；这里本来就在主线程处理命令，按主线程隔离断言进入
        let translator = MainActor.assumeIsolated { TranslationService.makeTranslator() }
        let controller = OCRResultPanelController(
            text: message.text ?? "",
            mergedText: message.mergedText,
            documentMode: message.documentMode ?? false,
            screen: Self.screen(displayID: message.displayID, frame: UIHelperMessage.rect(from: message.frame)),
            level: UIHelperOCRLevel.parse(message.level),
            accuratePending: message.accuratePending ?? false,
            hasHeldAccurate: message.hasHeldAccurate ?? false,
            documentNotice: message.message,
            linkURL: message.linkURL.flatMap { URL(string: $0) },
            isBarcode: message.isBarcode ?? false,
            barcodeNotice: message.barcodeNotice,
            translator: translator
        )
        controller.onRefine = { [weak self] in
            self?.send(UIHelperMessage(event: .ocrRefine, session: session))
        }
        controller.onCancel = { [weak self] in
            self?.send(UIHelperMessage(event: .ocrCancel, session: session))
        }
        controller.onRecapture = { [weak self] in
            self?.send(UIHelperMessage(event: .ocrRecapture, session: session))
        }
        controller.onEngage = { [weak self] engagement in
            self?.send(UIHelperMessage(event: .ocrEngage, session: session, engagement: engagement))
        }
        controller.onClose = { [weak self] in
            guard let self, self.ocrController === controller else { return }
            // 关闭请求在置空 / 收窗前取走：普通关闭 → ocrPanelClosed；连续识别 → ocrContinue；重选 → ocrReselect
            let request = controller.consumeCloseRequest()
            self.ocrController = nil
            self.ocrSession = nil
            self.windowState.markClosed(.ocr)
            switch request {
            case .continueSession:
                self.send(UIHelperMessage(event: .ocrContinue, session: session))
            case .reselect:
                self.send(UIHelperMessage(event: .ocrReselect, session: session))
            case .exit:
                self.send(UIHelperMessage(event: .ocrPanelClosed, session: session))
                self.restoreOCRReturnWindow()
            }
            self.scheduleIdleExitIfNeeded()
        }
        ocrController = controller
        ocrSession = session
        if !windowState.isOpen(.ocr) {
            windowState.markOpened(.ocr)
            send(UIHelperMessage(event: .windowOpened, window: .ocr))
        }
        controller.present()
    }

    private func handleOCRRefineState(_ message: UIHelperMessage) {
        guard let session = message.session, session == ocrSession, let controller = ocrController else { return }
        switch message.refineState {
        case .begin?:
            controller.beginRefining()
        case .done?:
            controller.applyAccurateResult(message.text ?? "",
                                           mergedText: message.mergedText,
                                           linkURL: message.linkURL.flatMap { URL(string: $0) },
                                           isBarcode: message.isBarcode ?? false,
                                           barcodeNotice: message.barcodeNotice)
        case .failed?:
            controller.failRefining(message: message.message ?? "")
        case nil:
            break
        }
    }

    /// 连续识别文档更新（主进程 `ocrDocumentUpdate`）：只作用于当前显示的会话
    private func handleOCRDocumentUpdate(_ message: UIHelperMessage) {
        guard let session = message.session, session == ocrSession, let controller = ocrController else { return }
        controller.applyDocumentUpdate(rawText: message.text ?? "",
                                       mergedText: message.mergedText,
                                       accuratePending: message.accuratePending ?? false,
                                       hasHeldAccurate: message.hasHeldAccurate ?? false,
                                       notice: message.message,
                                       linkURL: message.linkURL.flatMap { URL(string: $0) },
                                       isBarcode: message.isBarcode ?? false,
                                       barcodeNotice: message.barcodeNotice)
    }

    /// 「重识上次区域」首次没有记录：收起结果面板（不弹窗、不回事件），主进程直接回选区重新框选并记住
    private func handleOCRDismissPanel(_ message: UIHelperMessage) {
        guard let controller = ocrController else { return }
        if let session = message.session, let current = ocrSession, session != current { return }
        controller.onRefine = nil
        controller.onCancel = nil
        controller.onRecapture = nil
        controller.onEngage = nil
        controller.onClose = nil
        controller.close()
        ocrController = nil
        ocrSession = nil
        windowState.markClosed(.ocr)
        restoreOCRReturnWindow()
    }

    /// 固定区域已失效（屏幕断开 / 区域不在屏内）：收起结果面板、提示重选，然后请主进程重开 OCR 选区
    private func handleOCRFixedRegionLost(_ message: UIHelperMessage) {
        cancelIdleExit()
        if let controller = ocrController {
            controller.onRefine = nil
            controller.onCancel = nil
            controller.onRecapture = nil
            controller.onEngage = nil
            controller.onClose = nil
            controller.close()
            ocrController = nil
            ocrSession = nil
            windowState.markClosed(.ocr)
        }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = AccessibilityLabels.ocrFixedRegionLostTitle()
        alert.informativeText = message.message ?? AccessibilityLabels.ocrFixedRegionLostMessage()
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        alert.runModal()
        send(UIHelperMessage(event: .ocrReselect, session: message.session))
        scheduleIdleExitIfNeeded()
    }

    private func handleOCRError(_ message: UIHelperMessage) {
        cancelIdleExit()
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message.message ?? ""
        alert.runModal()
    }

    private func restoreOCRReturnWindow() {
        defer {
            ocrReturnWindow = nil
            ocrReturnResponder = nil
        }
        guard let window = ocrReturnWindow, window.isVisible else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        if let responder = ocrReturnResponder, responder.window === window {
            window.makeFirstResponder(responder)
        } else if let view = window.contentView {
            window.makeFirstResponder(view)
        }
    }

    /// 结果面板该居中到哪块屏：优先主进程点名的 displayID，其次给出的 frame 命中的屏，最后主屏
    private static func screen(displayID: UInt32?, frame: CGRect?) -> NSScreen? {
        if let displayID, let match = NSScreen.screens.first(where: { $0.displayID == displayID }) {
            return match
        }
        if let frame, let probe = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) {
            return probe
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    // MARK: - 暂存变化（主进程转发的）

    private func handleShelfDidChange() {
        // 暂存写入只归主进程；helper 里转发成本地通知，让开着的历史窗按原逻辑刷新
        NotificationCenter.default.post(name: ShelfStore.didChangeNotification, object: nil)
    }

    // MARK: - 本地通知 → 主进程 + 自己的窗口

    private func observeLocalNotifications() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: L10n.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            // 主进程菜单 / 首次引导文案跟着换（helper 自己这边把开着的窗口重建文案）
            self.send(UIHelperMessage(event: .languageChanged))
            self.historyController?.refreshForLanguage()
            self.guideController?.refreshForLanguage()
            self.quitMenuItem?.title = L10n.t("退出 tShot", "Quit tShot")
        })
        observers.append(center.addObserver(forName: StatusBarVisibility.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // 状态栏图标归主进程管
            self?.send(UIHelperMessage(event: .statusBarVisibilityChanged))
        })
        observers.append(center.addObserver(forName: AppearanceSetting.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // 设置窗改了外观：helper 自己先应用深浅并重画，再让主进程同步浮层、转告贴图 / 录屏 helper
            AppearanceSync.applyAndRedraw()
            self?.send(UIHelperMessage(event: .appearanceChanged))
        })
    }

    // MARK: - 空闲退出（最后一个窗口关掉后 3 秒退，内存全还给系统）

    private func scheduleIdleExitIfNeeded() {
        guard windowState.isEmpty else {
            cancelIdleExit()
            return
        }
        guard idleExitWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleExitWork = nil
            guard self.windowState.isEmpty else { return }
            uiHelperLogger.info("窗口全部关闭，ui-helper 退出")
            exit(0)
        }
        idleExitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + UIHelperProtocol.idleExitDelay, execute: work)
    }

    private func cancelIdleExit() {
        idleExitWork?.cancel()
        idleExitWork = nil
    }
}
