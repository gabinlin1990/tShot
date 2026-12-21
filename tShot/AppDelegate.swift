import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// 只负责状态栏菜单、全局热键接线、设置窗口；截图流程交给 `CaptureFlowController`。
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let hotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .capture))
    /// 录屏热键（默认 ⌥⌘R，可在设置里改）：独立于截图热键
    private let recordingHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .recording), id: 2)
    /// 贴图热键（默认 ⌥⌘P）：把最近一张暂存截图贴到屏幕上
    private let pinHotKeyCenter = HotKeyCenter(config: HotKeyConfig.load(slot: .pin), id: 3)
    private let captureFlow = CaptureFlowController()
    private let recordingFlow = RecordingFlowController()
    private var captureItem: NSMenuItem!
    private var recordingItem: NSMenuItem!
    /// 录制中的「暂停 / 继续录制」（录制时才启用，标题跟着状态变）
    private var pauseRecordingItem: NSMenuItem!
    private var pinItem: NSMenuItem!
    private var recentItem: NSMenuItem!
    private let recentMenu = NSMenu()
    /// 状态栏主菜单（打开时刷新「贴图」子菜单的显示/隐藏）
    private var statusMenu: NSMenu!
    /// 「贴图」子菜单：列出所有贴图（尺寸 + 位置），可单独关闭 / 取消穿透 / 全部关闭
    private var pinsItem: NSMenuItem!
    private let pinsMenu = NSMenu()
    private var settingsItem: NSMenuItem!
    private var guideItem: NSMenuItem!
    private var diagnosticsItem: NSMenuItem!
    private var quitItem: NSMenuItem!
    /// 主菜单（App 菜单）里的「退出 tShot ⌘Q」：accessory App 必须靠 NSApp.mainMenu 才能让 ⌘Q 在窗口激活时生效
    private var mainMenuQuitItem: NSMenuItem?
    private var settingsController: SettingsWindowController?
    private var guideController: FirstLaunchGuideWindowController?
    /// 录制中的红色停止按钮：独立状态栏项（不挂在主状态栏图标上）
    private let recordingStatusItem = RecordingStatusItemController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = StatusBarIcon.image   // logo 的单色（灰色）版：取景角 + 圆点，template 自适应菜单栏深浅色
            button.toolTip = "tShot"
        }
        // 主状态栏图标默认隐藏（设置 → 状态栏 可打开）；录制时的红色停止按钮独立显示，不受影响
        statusItem.isVisible = StatusBarVisibility.showsIcon

        let menu = NSMenu()
        captureItem = NSMenuItem(title: "", action: #selector(menuCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        recordingItem = NSMenuItem(title: "", action: #selector(menuRecording), keyEquivalent: "")
        recordingItem.target = self
        menu.addItem(recordingItem)

        // 录制中才有用：暂停 / 继续（停止在独立的红色状态项上，这里也留一份入口）
        pauseRecordingItem = NSMenuItem(title: "", action: #selector(menuToggleRecordingPause), keyEquivalent: "")
        pauseRecordingItem.target = self
        pauseRecordingItem.isEnabled = false
        menu.addItem(pauseRecordingItem)

        pinItem = NSMenuItem(title: "", action: #selector(menuPinLatest), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        recentMenu.delegate = self
        recentItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        // 「贴图」子菜单：有贴图时才显示（状态栏菜单每次打开时重建）
        pinsMenu.delegate = self
        pinsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        pinsItem.submenu = pinsMenu
        menu.addItem(pinsItem)

        settingsItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        guideItem = NSMenuItem(title: "", action: #selector(menuShowGuide), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)

        diagnosticsItem = NSMenuItem(title: "", action: #selector(menuCopyDiagnostics), keyEquivalent: "")
        diagnosticsItem.target = self
        menu.addItem(diagnosticsItem)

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

        // 全局热键：别的 App 在前台时也能唤起截图（默认 ⌥⌘A，可在设置里改）
        hotKeyCenter.onPressed = { [weak self] in
            self?.startCapture()
        }
        hotKeyCenter.register()
        updateCaptureMenuShortcut()

        // 录屏热键：唤起选区录屏（默认 ⌥⌘R，可在设置里改）
        recordingHotKeyCenter.onPressed = { [weak self] in
            self?.startRecording()
        }
        recordingHotKeyCenter.register()
        updateRecordingMenuShortcut()

        // 贴图热键：把最近一张暂存截图贴到屏幕上（默认 ⌥⌘P，可在设置里改）
        pinHotKeyCenter.onPressed = { [weak self] in
            self?.pinLatestScreenshot()
        }
        pinHotKeyCenter.register()
        updatePinMenuShortcut()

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

        // 首次启动（还没有标记）→ 弹一次欢迎引导；之后不再自动弹（菜单「显示引导」可再看）
        if FirstLaunchGuide.shouldShow() {
            DispatchQueue.main.async { [weak self] in
                self?.showFirstLaunchGuide()
            }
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

    // MARK: - 菜单文案（中/英）

    @objc private func languageDidChange() {
        localizeMenu()
    }

    @objc private func statusBarVisibilityDidChange() {
        statusItem.isVisible = StatusBarVisibility.showsIcon
    }

    private func localizeMenu() {
        captureItem.title = L10n.t("截图", "Capture")
        recordingItem.title = L10n.t("录制屏幕…", "Record Screen…")
        pauseRecordingItem.title = recordingFlow.isRecordingPaused
            ? L10n.t("继续录制", "Resume Recording")
            : L10n.t("暂停录制", "Pause Recording")
        pinItem.title = L10n.t("贴图最近一张", "Pin Latest Screenshot")
        recentItem.title = L10n.t("最近截图", "Recent Screenshots")
        pinsItem.title = L10n.t("贴图", "Pinned Images")
        settingsItem.title = L10n.t("设置…", "Settings…")
        guideItem.title = L10n.t("显示引导", "Show Guide")
        diagnosticsItem.title = L10n.t("拷贝诊断信息", "Copy Diagnostics")
        quitItem.title = L10n.t("退出 tShot", "Quit tShot")
        mainMenuQuitItem?.title = L10n.t("退出 tShot", "Quit tShot")
        rebuildRecentMenu()
        rebuildPinMenu()
    }

    // MARK: - 设置 / 快捷键

    /// 菜单里「截图」右侧显示的快捷键 = 当前生效的全局热键
    private func updateCaptureMenuShortcut() {
        let config = hotKeyCenter.config
        captureItem.keyEquivalent = config.menuKeyEquivalent
        captureItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    private func updateRecordingMenuShortcut() {
        let config = recordingHotKeyCenter.config
        recordingItem.keyEquivalent = config.menuKeyEquivalent
        recordingItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    private func updatePinMenuShortcut() {
        let config = pinHotKeyCenter.config
        pinItem.keyEquivalent = config.menuKeyEquivalent
        pinItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    @objc private func openSettings() {
        if settingsController == nil {
            let controller = SettingsWindowController(
                currentCaptureConfig: { [weak self] in self?.hotKeyCenter.config ?? .defaultValue },
                currentRecordingConfig: { [weak self] in self?.recordingHotKeyCenter.config ?? .recordingDefaultValue },
                currentPinConfig: { [weak self] in self?.pinHotKeyCenter.config ?? .pinDefaultValue },
                onRecordingStateChange: { [weak self] recording in
                    guard let self else { return }
                    if recording {
                        // 录新快捷键时三个热键都先停用，避免按到旧组合直接弹截图/录屏/贴图
                        self.hotKeyCenter.suspend()
                        self.recordingHotKeyCenter.suspend()
                        self.pinHotKeyCenter.suspend()
                    } else {
                        self.hotKeyCenter.register()
                        self.recordingHotKeyCenter.register()
                        self.pinHotKeyCenter.register()
                    }
                },
                onCaptureConfigChange: { [weak self] config in
                    self?.applyHotKey(config)
                },
                onRecordingConfigChange: { [weak self] config in
                    self?.applyRecordingHotKey(config)
                },
                onPinConfigChange: { [weak self] config in
                    self?.applyPinHotKey(config)
                },
                onResetToolStyles: { [weak self] in
                    self?.resetToolStyles()
                }
            )
            settingsController = controller
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 首次启动引导 / 诊断信息

    /// 弹欢迎引导窗（首次启动自动弹；菜单「显示引导」手动弹）
    private func showFirstLaunchGuide() {
        if guideController == nil {
            let controller = FirstLaunchGuideWindowController(
                capture: hotKeyCenter.config,
                recording: recordingHotKeyCenter.config,
                pin: pinHotKeyCenter.config,
                onClose: { [weak self] in self?.guideController = nil }
            )
            guideController = controller
        }
        guideController?.present()
    }

    @objc private func menuShowGuide() {
        DispatchQueue.main.async { [weak self] in
            self?.showFirstLaunchGuide()
        }
    }

    /// 「拷贝诊断信息」：把版本 / 系统 / 权限 / 热键 / 各项配置现状拼成纯文本拷到剪贴板
    @objc private func menuCopyDiagnostics() {
        let text = DiagnosticsReport.text(diagnosticsInput())
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func diagnosticsInput() -> DiagnosticsReport.Input {
        let info = Bundle.main.infoDictionary
        let preferences = OutputPreferencesStore.load()
        var input = DiagnosticsReport.Input()
        input.appVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        input.build = info?["CFBundleVersion"] as? String ?? "1"
        input.macOSVersion = ProcessInfo.processInfo.operatingSystemVersionString
        input.language = L10n.effectiveLanguage == "en" ? "English" : "简体中文"
        input.screenRecordingGranted = ScreenPermission.isGranted
        input.capture = hotKeyCenter.config
        input.recording = recordingHotKeyCenter.config
        input.pin = pinHotKeyCenter.config
        input.ocrAccuracy = OCROptionsStore.title(for: OCROptionsStore.load())
        input.shelfCount = ShelfStore().entries().count
        input.shelfMaxCount = ShelfStore.loadMaxCount()
        input.pinCount = PinManager.shared.count
        input.confirmAction = preferences.confirmAction
        input.autoSaveEnabled = preferences.autoSaveEnabled
        input.autoSaveDirectory = OutputPreferencesStore.displayPath(preferences)
        input.launchAtLogin = LaunchAtLoginService.state
        return input
    }

    private func applyHotKey(_ config: HotKeyConfig) {
        hotKeyCenter.update(config)
        config.save(slot: .capture)
        updateCaptureMenuShortcut()
    }

    /// 应用新录屏快捷键
    private func applyRecordingHotKey(_ config: HotKeyConfig) {
        recordingHotKeyCenter.update(config)
        config.save(slot: .recording)
        updateRecordingMenuShortcut()
    }

    /// 应用新贴图快捷键
    private func applyPinHotKey(_ config: HotKeyConfig) {
        pinHotKeyCenter.update(config)
        config.save(slot: .pin)
        updatePinMenuShortcut()
    }

    /// 恢复默认工具样式：清掉持久化，并让当前还开着的截图遮罩立即用回默认样式
    private func resetToolStyles() {
        ToolStyleStore.clearPersistence()
        captureFlow.resetToolStyles()
    }

    // MARK: - 录制中的红色停止按钮（独立状态项）+ 暂停 / 继续

    private func enterRecordingStatus(startedAt: Date) {
        recordingStatusItem.start(startedAt: startedAt)
        updateRecordingPause(false)
        pauseRecordingItem.isEnabled = true
    }

    private func leaveRecordingStatus() {
        recordingStatusItem.stop()
        updateRecordingPause(false)
        pauseRecordingItem.isEnabled = false
    }

    /// 暂停 / 继续：状态栏红点的计时跟着冻结，文案变「已暂停」，菜单标题跟着翻
    private func updateRecordingPause(_ paused: Bool) {
        recordingStatusItem.setPaused(paused)
        pauseRecordingItem.title = paused ? L10n.t("继续录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording")
    }

    @objc private func menuStopRecording() {
        recordingFlow.stopFromMenuBar()
    }

    @objc private func menuToggleRecordingPause() {
        recordingFlow.togglePauseFromMenuBar()
    }

    // MARK: - 贴图 / 截图暂存（最近截图）

    /// 贴图热键 / 菜单「贴图最近一张」：把暂存里最新一张截图贴到屏幕上；
    /// 暂存为空时退回剪贴板里的图；都没有就响一声。
    private func pinLatestScreenshot() {
        let store = ShelfStore()
        if let entry = store.entries().first, let image = store.image(for: entry) {
            PinManager.shared.pin(image: image, pointSize: entry.pointSize)
            return
        }
        if let (image, size) = clipboardImage() {
            PinManager.shared.pin(image: image, pointSize: size)
        } else {
            NSSound.beep()
        }
    }

    /// 剪贴板里的图（PNG / TIFF）→ CGImage + 显示点尺寸（按 1/2 像素估算）
    private func clipboardImage() -> (CGImage, CGSize)? {
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .png),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return (image, CGSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        }
        if let data = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: data), let image = rep.cgImage {
            return (image, CGSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        }
        return nil
    }

    @objc private func menuPinLatest() {
        DispatchQueue.main.async { [weak self] in
            self?.pinLatestScreenshot()
        }
    }

    /// 「最近截图」/「贴图」子菜单每次打开时重建；主菜单打开时刷新「贴图」入口的显示与隐藏
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu {
            rebuildRecentMenu()
        } else if menu === pinsMenu {
            rebuildPinMenu()
        } else if menu === statusMenu {
            rebuildPinMenu()
        }
    }

    // MARK: - 贴图管理（状态栏「贴图」子菜单）

    /// 重建「贴图」子菜单：没有贴图时把入口整个藏起来；
    /// 有条目时顶部是「全部关闭」/「取消全部穿透」，下面是每张的尺寸与位置（可单独关闭 / 取消穿透）。
    private func rebuildPinMenu() {
        pinsMenu.removeAllItems()
        let pins = PinManager.shared.summaries
        pinsItem?.isHidden = pins.isEmpty
        guard !pins.isEmpty else { return }

        let closeAll = NSMenuItem(title: L10n.t("全部关闭", "Close All"),
                                  action: #selector(closeAllPins), keyEquivalent: "")
        closeAll.target = self
        pinsMenu.addItem(closeAll)

        // 有贴图被设成鼠标穿透（点不到）时，这里是恢复入口
        if pins.contains(where: { $0.isClickThrough }) {
            let clearAll = NSMenuItem(title: L10n.t("取消全部穿透", "Disable All Click-through"),
                                      action: #selector(clearAllPinClickThrough), keyEquivalent: "")
            clearAll.target = self
            pinsMenu.addItem(clearAll)
        }
        pinsMenu.addItem(.separator())

        for pin in pins {
            let item = NSMenuItem(title: pin.title, action: nil, keyEquivalent: "")
            item.representedObject = pin.id

            let submenu = NSMenu()
            let close = NSMenuItem(title: L10n.t("关闭", "Close"),
                                   action: #selector(closePin(_:)), keyEquivalent: "")
            close.target = self
            close.representedObject = pin.id
            submenu.addItem(close)

            // 每张贴图独立记录穿透状态：开着的显示「取消穿透」，没开的显示「鼠标穿透」
            let through = NSMenuItem(title: pin.isClickThrough
                                        ? L10n.t("取消穿透", "Disable Click-through")
                                        : L10n.t("鼠标穿透（点不到）", "Click-through (unclickable)"),
                                     action: #selector(togglePinClickThrough(_:)), keyEquivalent: "")
            through.target = self
            through.representedObject = pin.id
            through.state = pin.isClickThrough ? .on : .off
            submenu.addItem(through)

            item.submenu = submenu
            pinsMenu.addItem(item)
        }
    }

    @objc private func closePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        PinManager.shared.close(id: id)
    }

    @objc private func closeAllPins() {
        PinManager.shared.closeAll()
    }

    @objc private func togglePinClickThrough(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        // 菜单项当前状态就是贴图的穿透状态：点一下取反
        PinManager.shared.setClickThrough(sender.state != .on, id: id)
    }

    @objc private func clearAllPinClickThrough() {
        PinManager.shared.clearClickThrough()
    }

    private func rebuildRecentMenu() {
        recentMenu.removeAllItems()
        let store = ShelfStore()
        let entries = store.entries()
        if entries.isEmpty {
            let empty = NSMenuItem(title: L10n.t("暂无截图", "No screenshots yet"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"

        for entry in entries {
            let title = "\(formatter.string(from: entry.createdAt)) · \(entry.pixelWidth)×\(entry.pixelHeight)"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = entry.id
            if let image = store.image(for: entry) {
                item.image = thumbnail(from: image)
            }

            let submenu = NSMenu()
            let pin = NSMenuItem(title: L10n.t("贴到屏幕", "Pin to Screen"), action: #selector(shelfPin(_:)), keyEquivalent: "")
            pin.target = self
            pin.representedObject = entry.id
            submenu.addItem(pin)

            let copy = NSMenuItem(title: L10n.t("复制", "Copy"), action: #selector(shelfCopy(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = entry.id
            submenu.addItem(copy)

            let save = NSMenuItem(title: L10n.t("保存为…", "Save As…"), action: #selector(shelfSave(_:)), keyEquivalent: "")
            save.target = self
            save.representedObject = entry.id
            submenu.addItem(save)

            submenu.addItem(.separator())
            let delete = NSMenuItem(title: L10n.t("删除", "Delete"), action: #selector(shelfDelete(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = entry.id
            submenu.addItem(delete)

            item.submenu = submenu
            recentMenu.addItem(item)
        }
        recentMenu.addItem(.separator())
        let clear = NSMenuItem(title: L10n.t("清空暂存", "Clear All"), action: #selector(shelfClear), keyEquivalent: "")
        clear.target = self
        recentMenu.addItem(clear)
    }

    /// 菜单缩略图（最长边 36pt）
    private func thumbnail(from image: CGImage, maxSide: CGFloat = 36) -> NSImage {
        let ratio = min(1, maxSide / CGFloat(max(image.width, 1)), maxSide / CGFloat(max(image.height, 1)))
        return NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) * ratio, height: CGFloat(image.height) * ratio))
    }

    @objc private func shelfPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let store = ShelfStore()
        guard let entry = store.entries().first(where: { $0.id == id }),
              let image = store.image(for: entry) else { return }
        PinManager.shared.pin(image: image, pointSize: entry.pointSize)
    }

    @objc private func shelfCopy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let image = ShelfStore().image(id: id) else { return }
        try? ScreenshotOutput.copyToPasteboard(image)
    }

    @objc private func shelfSave(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let image = ShelfStore().image(id: id) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            try? ScreenshotOutput.writePNG(image, to: url)
        }
    }

    @objc private func shelfDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ShelfStore().remove(id: id)
    }

    @objc private func shelfClear() {
        ShelfStore().clear()
    }

    // MARK: - 截图入口

    /// 状态栏菜单点「截图」：等这一轮 runloop 把菜单/提示气泡完全收掉后再开始，
    /// 否则紧接着的 activate 会让 AppKit 对系统玻璃窗口（_NSGlassEffectWindow）调 makeKeyWindow 刷警告
    @objc private func menuCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startCapture()
        }
    }

    @objc private func menuRecording() {
        // 同 menuCapture：等菜单/气泡这一轮收掉再开始，避免激活时刷系统玻璃窗警告
        DispatchQueue.main.async { [weak self] in
            self?.startRecording()
        }
    }

    private func startCapture() {
        guard !recordingFlow.isBusy else { return }
        captureFlow.start()
    }

    private func startRecording() {
        guard !captureFlow.isBusy else { return }
        recordingFlow.start()
    }
}
