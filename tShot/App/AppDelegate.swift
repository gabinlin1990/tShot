import Cocoa
import ImageIO
import UniformTypeIdentifiers
import os

private let appLifecycleLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "App")

/// 只负责状态栏菜单、全局热键接线、设置窗口；截图流程交给 `CaptureFlowController`。
///
/// 按职责分文件：
/// - `AppDelegate.swift`（本文件）：状态、启动接线、主菜单
/// - `AppDelegate+Menu.swift`：状态栏菜单文案 / 快捷键显示 / 最近截图（暂存）子菜单
/// - `AppDelegate+Pins.swift`：贴图（贴到屏幕）子菜单与贴图入口
/// - `AppDelegate+Settings.swift`：设置窗口、首次引导、诊断信息、热键应用、工具样式重置
/// - `AppDelegate+Capture.swift`：截图 / 录屏入口与录制中的状态栏停止按钮
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// 状态栏主图标：首次访问（applicationDidFinishLaunching）时创建，不再隐式解包
    private lazy var statusItem: NSStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let hotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .capture))
    /// 全屏截图热键（默认 ⌃F）：截鼠标所在屏幕整屏（不进遮罩）
    let fullScreenHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .fullScreen), id: 6)
    /// 窗口截图热键（默认 ⌃N）：截鼠标下最前面的窗口（不进遮罩）
    let windowHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .window), id: 7)
    /// 录屏热键（默认 ⌃W，可在设置里改）：独立于截图热键
    let recordingHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .recording), id: 2)
    /// 全屏录屏热键（默认 ⌃V）：直达录鼠标所在屏整屏
    let fullScreenRecordingHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .fullScreenRecording), id: 9)
    /// 窗口录屏热键（默认 ⌃Y）：直达录鼠标下最前面的可见窗口
    let windowRecordingHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .windowRecording), id: 10)
    /// 贴图热键（默认 ⌃P）：把最近一张暂存截图贴到屏幕上
    let pinHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .pin), id: 3)
    /// 历史截图热键（默认 ⌃H）：打开历史截图选择窗口
    let historyHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .history), id: 4)
    /// 文字识别热键（默认 ⌃O）：进入截图选区并自动识别
    let ocrHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .ocr), id: 5)
    /// 取色热键（默认 ⌃L）：冻结鼠标所在屏，单击复制颜色（不进截图选区）
    let colorPickerHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .colorPicker), id: 8)
    let captureFlow = CaptureFlowController()
    let recordingFlow = RecordingFlowController()
    let colorPickerFlow = ColorPickerFlowController()
    /// 系统级自动化入口：启动完成前先缓存（冷启动 `tshot://...` / 快捷指令），didFinish 后补发
    var automationReady = false
    var captureItem = NSMenuItem()
    /// 全屏截图 / 窗口截图直达入口（不进选区遮罩）
    var fullScreenItem = NSMenuItem()
    var windowItem = NSMenuItem()
    /// 「延时截图」子菜单（关闭 / 3 / 5 / 10 秒）
    var delayItem = NSMenuItem()
    let delayMenu = NSMenu()
    /// 重复上次选区截图
    var repeatLastItem = NSMenuItem()
    var recordingItem = NSMenuItem()
    /// 全屏录屏 / 窗口录屏直达入口（不进选区遮罩）
    var fullScreenRecordingItem = NSMenuItem()
    var windowRecordingItem = NSMenuItem()
    /// 录制中的「暂停 / 继续录制」（录制时才启用，标题跟着状态变）
    var pauseRecordingItem = NSMenuItem()
    var ocrItem = NSMenuItem()
    /// 「重识上次区域」菜单项（直接用上次选区抓屏识别；首次没有记录时走正常选区）
    var ocrRecaptureItem = NSMenuItem()
    /// 「取色」菜单项（热键 / 菜单都走 `startColorPicker`）
    var colorPickerItem = NSMenuItem()
    var pinItem = NSMenuItem()
    var historyItem = NSMenuItem()
    var recentItem = NSMenuItem()
    let recentMenu = NSMenu()
    /// 状态栏主菜单（打开时刷新「贴图」子菜单的显示/隐藏）
    var statusMenu = NSMenu()
    /// 「贴图」子菜单：列出所有贴图（尺寸 + 位置），可单独关闭 / 取消穿透 / 全部关闭
    var pinsItem = NSMenuItem()
    let pinsMenu = NSMenu()
    var settingsItem = NSMenuItem()
    var guideItem = NSMenuItem()
#if !TSHOT_STORE
    var updateItem = NSMenuItem()
#endif
    var quitItem = NSMenuItem()
    /// 主菜单（App 菜单）里的「退出 tShot ⌘Q」：accessory App 必须靠 NSApp.mainMenu 才能让 ⌘Q 在窗口激活时生效
    var mainMenuQuitItem: NSMenuItem?
    /// 设置窗 / 历史窗 / 首次引导 / OCR 结果面板跑在 `--ui-helper` 子进程里（见 `AppDelegate+UIHelper`）；
    /// 这里只留一份「哪些窗口开着」的镜像（helper 的 windowOpened / windowClosed 事件维护）
    var uiHelperWindowState = UIHelperWindowState()
    /// 录制中的红色停止按钮：独立状态栏项（不挂在主状态栏图标上）
    let recordingStatusItem = RecordingStatusItemController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateOtherInstances()
        // 外观（跟随系统 / 浅色 / 深色）：把持久化模式应用到 NSApp 并开始监听系统深浅色切换
        AppearanceSync.start()
        setupMainMenu()
        setupUIHelper()
        setupPinRequests()

        if let button = statusItem.button {
            button.image = StatusBarIcon.image   // logo 的单色（灰色）版：取景角 + 圆点，template 自适应菜单栏深浅色
            button.toolTip = "tShot"
        }
        // 主状态栏图标默认隐藏（设置 → 状态栏 可打开）；录制时的红色停止按钮独立显示，不受影响
        statusItem.isVisible = StatusBarVisibility.showsIcon

        let menu = NSMenu()
        // 分组顺序与设置侧栏一致：截图 → 录屏 → 辅助工具（OCR / 取色）→ 贴图与历史 → 设置 / 应用 → 退出
        captureItem = NSMenuItem(title: "", action: #selector(menuCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        fullScreenItem = NSMenuItem(title: "", action: #selector(menuFullScreenCapture), keyEquivalent: "")
        fullScreenItem.target = self
        menu.addItem(fullScreenItem)

        windowItem = NSMenuItem(title: "", action: #selector(menuWindowCapture), keyEquivalent: "")
        windowItem.target = self
        menu.addItem(windowItem)

        delayItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        delayItem.submenu = delayMenu
        menu.addItem(delayItem)

        repeatLastItem = NSMenuItem(title: "", action: #selector(menuRepeatLastCapture), keyEquivalent: "")
        repeatLastItem.target = self
        menu.addItem(repeatLastItem)

        menu.addItem(.separator())

        recordingItem = NSMenuItem(title: "", action: #selector(menuRecording), keyEquivalent: "")
        recordingItem.target = self
        menu.addItem(recordingItem)

        fullScreenRecordingItem = NSMenuItem(title: "", action: #selector(menuFullScreenRecording), keyEquivalent: "")
        fullScreenRecordingItem.target = self
        menu.addItem(fullScreenRecordingItem)

        windowRecordingItem = NSMenuItem(title: "", action: #selector(menuWindowRecording), keyEquivalent: "")
        windowRecordingItem.target = self
        menu.addItem(windowRecordingItem)

        // 录制中才有用：暂停 / 继续（停止在独立的红色状态项上，这里也留一份入口）
        pauseRecordingItem = NSMenuItem(title: "", action: #selector(menuToggleRecordingPause), keyEquivalent: "")
        pauseRecordingItem.target = self
        pauseRecordingItem.isEnabled = false
        menu.addItem(pauseRecordingItem)

        menu.addItem(.separator())

        ocrItem = NSMenuItem(title: "", action: #selector(menuOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        ocrRecaptureItem = NSMenuItem(title: "", action: #selector(menuOCRRecaptureLastRegion), keyEquivalent: "")
        ocrRecaptureItem.target = self
        menu.addItem(ocrRecaptureItem)

        colorPickerItem = NSMenuItem(title: "", action: #selector(menuColorPicker), keyEquivalent: "")
        colorPickerItem.target = self
        menu.addItem(colorPickerItem)

        menu.addItem(.separator())

        pinItem = NSMenuItem(title: "", action: #selector(menuPinLatest), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        // 「历史截图…」不占状态栏主菜单的一行，由 rebuildRecentMenu 挂到「最近截图」子菜单底部（清空暂存后面）
        historyItem = NSMenuItem(title: "", action: #selector(menuHistory), keyEquivalent: "")
        historyItem.target = self

        recentMenu.delegate = self
        recentItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        // 「贴图」子菜单：有贴图时才显示（状态栏菜单每次打开时重建）
        pinsMenu.delegate = self
        pinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        pinsItem.submenu = pinsMenu
        menu.addItem(pinsItem)

        menu.addItem(.separator())

        settingsItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        guideItem = NSMenuItem(title: "", action: #selector(menuShowGuide), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)

#if !TSHOT_STORE
        updateItem = NSMenuItem(title: "", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
#endif

        menu.addItem(.separator())
        quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
        localizeMenu()
        statusItem.menu = menu
        statusMenu = menu
        menu.delegate = self

        // 语言切换（设置窗口里改）：菜单标题跟着刷新
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange),
                                               name: L10n.didChangeNotification, object: nil)
        // 设置 → 状态栏：显示/隐藏主状态栏图标
        NotificationCenter.default.addObserver(self, selector: #selector(statusBarVisibilityDidChange),
                                               name: StatusBarVisibility.didChangeNotification, object: nil)
        // Increase Contrast / Reduce Transparency 等辅助功能显示选项变化：重画所有浮层面板
        NotificationCenter.default.addObserver(self, selector: #selector(accessibilityDisplayOptionsDidChange),
                                               name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                               object: nil)
        // 屏幕配置变化（插拔显示器 / 改分辨率 / 改缩放）：把贴图重新夹回现有屏幕的可见范围
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersDidChange),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)

        // 全局热键：别的 App 在前台时也能唤起截图（默认 ⌃A，可在设置里改）
        hotKeyCenter.onPressed = { [weak self] in
            self?.startCapture()
        }
        hotKeyCenter.register()
        updateCaptureMenuShortcut()

        // 全屏截图热键（默认 ⌃F）：截鼠标所在屏幕整屏
        fullScreenHotKeyCenter.onPressed = { [weak self] in
            self?.startFullScreenCapture()
        }
        fullScreenHotKeyCenter.register()
        updateFullScreenMenuShortcut()

        // 窗口截图热键（默认 ⌃N）：截鼠标下最前面的窗口
        windowHotKeyCenter.onPressed = { [weak self] in
            self?.startWindowCapture()
        }
        windowHotKeyCenter.register()
        updateWindowMenuShortcut()

        // 录屏热键：唤起选区录屏（默认 ⌃W，可在设置里改）
        recordingHotKeyCenter.onPressed = { [weak self] in
            self?.startRecording()
        }
        recordingHotKeyCenter.register()
        updateRecordingMenuShortcut()

        // 全屏录屏热键：直达录鼠标所在屏整屏（默认 ⌃V，可在设置里改）
        fullScreenRecordingHotKeyCenter.onPressed = { [weak self] in
            self?.startFullScreenRecording()
        }
        fullScreenRecordingHotKeyCenter.register()
        updateFullScreenRecordingMenuShortcut()

        // 窗口录屏热键：直达录鼠标下最前面的可见窗口（默认 ⌃Y，可在设置里改）
        windowRecordingHotKeyCenter.onPressed = { [weak self] in
            self?.startWindowRecording()
        }
        windowRecordingHotKeyCenter.register()
        updateWindowRecordingMenuShortcut()

        // 贴图热键：把最近一张暂存截图贴到屏幕上（默认 ⌃P，可在设置里改）
        pinHotKeyCenter.onPressed = { [weak self] in
            self?.pinLatestScreenshot()
        }
        pinHotKeyCenter.register()
        updatePinMenuShortcut()

        // 历史截图热键：打开历史截图选择窗口（默认 ⌃H，可在设置里改）
        historyHotKeyCenter.onPressed = { [weak self] in
            self?.openHistoryWindow()
        }
        historyHotKeyCenter.register()
        updateHistoryMenuShortcut()

        // OCR 热键：进入截图选区并自动识别（默认 ⌃O，可在设置里改）
        ocrHotKeyCenter.onPressed = { [weak self] in
            self?.startOCR()
        }
        ocrHotKeyCenter.register()
        updateOCRMenuShortcut()

        // 取色热键：冻结鼠标所在屏、单击复制颜色（默认 ⌃L，可在设置里改）
        colorPickerHotKeyCenter.onPressed = { [weak self] in
            self?.startColorPicker()
        }
        colorPickerHotKeyCenter.register()
        updateColorPickerMenuShortcut()

        // 录制开始 / 结束：独立的红色停止按钮出现 / 收起（主状态栏图标不动）
        recordingStatusItem.onStop = { [weak self] in
            self?.menuStopRecording()
        }
        recordingStatusItem.onTogglePause = { [weak self] in
            self?.menuToggleRecordingPause()
        }
        recordingFlow.onRecordingDidStart = { [weak self] startedAt in
            self?.enterRecordingStatus(startedAt: startedAt)
        }
        recordingFlow.onRecordingDidEnd = { [weak self] in
            self?.leaveRecordingStatus()
        }
        recordingFlow.onRecordingPauseDidChange = { [weak self] paused in
            self?.updateRecordingPause(paused)
        }

        // 授权后自动继续：权限被挡下的操作在系统设置授权生效后自动重新触发一次
        PermissionResumeCenter.shared.onResume = { [weak self] action in
            self?.resumeAfterPermission(action)
        }

        // 首次启动（还没有标记）→ 弹一次欢迎引导；之后不再自动弹（菜单「显示引导」可再看）
        if FirstLaunchGuide.shouldShow() {
            DispatchQueue.main.async { [weak self] in
                self?.showFirstLaunchGuide()
            }
        }

#if !TSHOT_STORE
        // 启动后延迟 1.5 秒检查更新（24h 内只自动查一次，失败静默、不阻塞启动）
        UpdateSupport.scheduleAutoCheckAfterLaunch()
#endif

        // 系统级自动化入口：启动期间缓存的 URL / 快捷指令命令补发
        flushPendingAutomationCommands()

        // 启动清理：上次异常退出遗留的录屏 / 裁剪临时文件与暂存孤儿文件（仅清旧文件，避免误删正在写入的）
        cleanupStaleTemporaryFiles()
    }

    /// 启动清理：临时目录里超过 24 小时的录屏 / 裁剪遗留文件、写入暂存 / 覆盖备份（`tshot-write-*` /
    /// `tshot-backup-*` / `tshot-replace-*`）、选字 / OCR 私有工作目录（`tshot-livetext-<UUID>` /
    /// `tshot-ocr-<UUID>`，崩溃 / 被强杀才可能残留）；暂存目录里无索引引用的旧孤儿文件移到 orphans/
    private func cleanupStaleTemporaryFiles() {
        RecordingOutput.cleanupStaleTemporaryFiles()
        PrivateTemporaryFiles.cleanupStale()
        _ = ShelfStore().reclaimOrphans()
    }

    /// 系统级自动化 URL Scheme（Info.plist 注册的 `tshot://...`）
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleAutomationURL(url)
        }
    }

    /// App 图标被点击/重新打开（例如状态栏图标隐藏时双击 tShot.app）：直接打开设置窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    // MARK: - 主菜单（让 ⌘Q 生效）

    /// tShot 是 accessory App（无 Dock 图标）：状态栏菜单里的 ⌘Q 只在菜单展开时有效。
    /// 补一个最小 NSApp.mainMenu（只含「退出 tShot ⌘Q」），这样设置窗口 / 截图遮罩等
    /// tShot 激活状态下直接按 ⌘Q 就能退出。
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu(title: "tShot")
        let quit = NSMenuItem(title: L10n.t("退出 tShot", "Quit tShot"),
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(quit)
        appMenuItem.submenu = appMenu

        NSApp.mainMenu = mainMenu
        mainMenuQuitItem = quit
    }

    /// 设置 → 状态栏：显示/隐藏主状态栏图标（录制中的红色停止按钮是独立状态项，不受这里影响）
    @objc func statusBarVisibilityDidChange() {
        statusItem.isVisible = StatusBarVisibility.showsIcon
    }

    /// 系统「增强对比度 / 降低透明度」切换：统一重画面板（并通知卡片式自绘视图刷新）
    @objc func accessibilityDisplayOptionsDidChange() {
        PanelStyle.refreshAppearance()
    }

    /// 屏幕配置变化（插拔显示器 / 分辨率 / 缩放）：贴图窗口重新夹回现有屏幕的可见范围
    @objc func screenParametersDidChange() {
        PinManager.shared.screenParametersDidChange()
    }

    // MARK: - 退出收尾（⌘Q / NSApp.terminate）

    /// 退出前确认：录屏（选区 / 倒计时 / 录制 / 收尾 / 录后预览）或截图流程（遮罩 / 合成 / 保存 / 长截图）
    /// 还在进行时不能直接退（录屏写的是临时文件，退出既不 finalize 也不提示）：
    /// 先弹确认框（Esc / 回车都落在安全的「取消」上），用户明确点「仍要退出」才返回 `.terminateNow`，
    /// 否则一律 `.terminateCancel` 保持当前流程；放行后的清理统一走 `applicationWillTerminate`。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recordingBusy = recordingFlow.isBusy
        let captureBusy = captureFlow.isBusy
        guard recordingBusy || captureBusy else { return .terminateNow }

        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if recordingBusy {
            alert.messageText = L10n.t("录屏进行中，仍要退出？", "Recording in progress — quit anyway?")
            alert.informativeText = L10n.t(
                "退出后本次录屏不会保存，未完成的录像临时文件会被清理。",
                "If you quit now, this recording won't be saved and its temporary recording will be removed."
            )
        } else {
            alert.messageText = L10n.t("截图尚未完成，仍要退出？", "Capture in progress — quit anyway?")
            alert.informativeText = L10n.t(
                "退出后当前选区、标注或未完成的长截图会丢失。",
                "If you quit now, the current selection, annotations or unfinished long screenshot will be lost."
            )
        }
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        alert.addButton(withTitle: L10n.t("仍要退出", "Quit Anyway"))
        if alert.buttons.count > 1 {
            alert.buttons[1].hasDestructiveAction = true
        }
        // 录制中的红框 / 控制条在 screenSaver+1 层级：确认框抬到 +2 保证盖得住；
        // 回车与 Esc 都落到第一个按钮（取消退出）这个安全项
        let response = AlertPresentation.runSafeConfirmation(alert)
        guard response == .alertSecondButtonReturn else { return .terminateCancel }
        appLifecycleLogger.info("用户确认退出（录屏/截图流程仍在进行）")
        return .terminateNow
    }

    /// 退出收尾（已确认退出 / 无流程进行中都会走到）：
    /// 清掉临时目录里本次进程未收尾的录屏 / 裁剪临时文件（`tShot-recording-*` / `tShot-trim-*`）、
    /// 选字 / OCR 私有工作目录（`tshot-livetext-<UUID>` / `tshot-ocr-<UUID>`），
    /// 以及暂存目录里的旧孤儿文件，避免中断的录屏（未 finalize）白占磁盘。
    /// 注意：不在这里清 `tshot-backup-*` / `tshot-replace-*` —— 还原旧文件失败时有意保留的备份会被误删。
    /// 贴图 helper 子进程也在这里收掉（关掉它的 stdin 读到 EOF 即退）+ 删掉贴图临时文件。
    func applicationWillTerminate(_ notification: Notification) {
        PinManager.shared.shutdown()
        // 界面 helper 子进程（设置 / 历史 / 引导 / OCR 面板）：关掉它的 stdin 即退
        UIHelperClient.shared.shutdown()
        // 录屏 helper 子进程：关掉它的 stdin 即退（正在录的也直接收掉，临时录像下面统一清）
        recordingFlow.shutdownHelper()
        let removed = RecordingOutput.cleanupStaleTemporaryFiles(olderThan: 0)
        let removedWorkDirs = PrivateTemporaryFiles.cleanupWorkDirectories(olderThan: 0)
        _ = ShelfStore().reclaimOrphans()
        if removed + removedWorkDirs > 0 {
            appLifecycleLogger.info("退出清理临时文件 \(removed, privacy: .public) 个 / 私有工作目录 \(removedWorkDirs, privacy: .public) 个")
        }
    }

    // MARK: - 单实例保护 / 更新后重授权说明

    /// 单实例：新实例启动时，把同 bundle id 的旧实例收掉。
    /// 更新后旧版本可能还没退出（或用户重复打开），两个实例并存会出现两套状态栏 / 两套热键 / 两套权限状态
    /// （旧实例有授权能出遮罩、新实例被系统问权限，看起来就像「已经授权了还要授权」）。
    private func terminateOtherInstances() {
        let running = NSWorkspace.shared.runningApplications.map {
            (pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
        }
        let others = SingleInstanceGuard.otherInstancePIDs(ourPID: ProcessInfo.processInfo.processIdentifier,
                                                           bundleIdentifier: Bundle.main.bundleIdentifier,
                                                           running: running)
        guard !others.isEmpty else { return }
        let targets = others.compactMap { NSRunningApplication(processIdentifier: $0) }
        for app in targets { app.terminate() }
        // 旧实例卡在弹窗上时 terminate() 可能没反应：1 秒后还没退就强杀
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            for app in targets where !app.isTerminated { app.forceTerminate() }
        }
    }

}
