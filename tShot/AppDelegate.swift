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
    private var pinItem: NSMenuItem!
    private var recentItem: NSMenuItem!
    private let recentMenu = NSMenu()
    private var settingsItem: NSMenuItem!
    private var quitItem: NSMenuItem!
    private var settingsController: SettingsWindowController?
    // 录制中：状态栏红点 + 计时 + 顶部「■ 停止录制」菜单项
    private var recordingStatusStopItem: NSMenuItem?
    private var recordingStatusSeparator: NSMenuItem?
    private var recordingStatusTimer: Timer?
    private var recordingStartedAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "tShot")
            button.image?.isTemplate = true
            button.toolTip = "tShot"
        }

        let menu = NSMenu()
        captureItem = NSMenuItem(title: "", action: #selector(menuCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        recordingItem = NSMenuItem(title: "", action: #selector(menuRecording), keyEquivalent: "")
        recordingItem.target = self
        menu.addItem(recordingItem)

        pinItem = NSMenuItem(title: "", action: #selector(menuPinLatest), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

        recentMenu.delegate = self
        recentItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        settingsItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
        localizeMenu()
        statusItem.menu = menu

        // 语言切换（设置窗口里改）：菜单标题跟着刷新
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange),
                                               name: L10n.didChangeNotification, object: nil)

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

        // 录制开始 / 结束：状态栏切到「录制中」（红点 + 计时 + 停止菜单），页面上只留每 5 秒闪一下的红框
        recordingFlow.onRecordingDidStart = { [weak self] startedAt in
            self?.enterRecordingStatus(startedAt: startedAt)
        }
        recordingFlow.onRecordingDidEnd = { [weak self] in
            self?.leaveRecordingStatus()
        }
    }

    // MARK: - 菜单文案（中/英）

    @objc private func languageDidChange() {
        localizeMenu()
    }

    private func localizeMenu() {
        captureItem.title = L10n.t("截图", "Capture")
        recordingItem.title = L10n.t("录制屏幕…", "Record Screen…")
        pinItem.title = L10n.t("贴图最近一张", "Pin Latest Screenshot")
        recentItem.title = L10n.t("最近截图", "Recent Screenshots")
        settingsItem.title = L10n.t("设置…", "Settings…")
        quitItem.title = L10n.t("退出 tShot", "Quit tShot")
        rebuildRecentMenu()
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

    /// 应用新截图快捷键：重新注册全局热键、持久化、刷新菜单展示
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

    // MARK: - 录制中的状态栏（停止按钮 + 计时）

    private func enterRecordingStatus(startedAt: Date) {
        recordingStartedAt = startedAt
        statusItem.length = NSStatusItem.variableLength
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: L10n.t("录制中", "Recording"))
            button.image?.isTemplate = true
            button.contentTintColor = .systemRed
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }
        if let menu = statusItem.menu {
            let stopItem = NSMenuItem(title: L10n.t("■ 停止录制", "■ Stop Recording"), action: #selector(menuStopRecording), keyEquivalent: "")
            stopItem.target = self
            let separator = NSMenuItem.separator()
            menu.insertItem(separator, at: 0)
            menu.insertItem(stopItem, at: 0)
            recordingStatusStopItem = stopItem
            recordingStatusSeparator = separator
        }
        recordingStatusTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateRecordingStatusTitle()
        }
        recordingStatusTimer = timer
        updateRecordingStatusTitle()
    }

    private func updateRecordingStatusTitle() {
        guard let startedAt = recordingStartedAt else { return }
        let elapsed = RecordingGeometry.formatElapsed(Date().timeIntervalSince(startedAt))
        statusItem.button?.title = " " + elapsed
        recordingStatusStopItem?.title = L10n.t("■ 停止录制（\(elapsed)）", "■ Stop Recording (\(elapsed))")
    }

    private func leaveRecordingStatus() {
        recordingStatusTimer?.invalidate()
        recordingStatusTimer = nil
        recordingStartedAt = nil
        if let menu = statusItem.menu {
            if let stop = recordingStatusStopItem, let index = menu.items.firstIndex(of: stop) {
                menu.removeItem(at: index)
            }
            if let separator = recordingStatusSeparator, let index = menu.items.firstIndex(of: separator) {
                menu.removeItem(at: index)
            }
        }
        recordingStatusStopItem = nil
        recordingStatusSeparator = nil
        statusItem.length = NSStatusItem.squareLength
        if let button = statusItem.button {
            button.title = ""
            button.contentTintColor = nil
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "tShot")
            button.image?.isTemplate = true
        }
    }

    @objc private func menuStopRecording() {
        recordingFlow.stopFromMenuBar()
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

    /// 「最近截图」子菜单每次打开时重建（反映暂存最新状态）
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        rebuildRecentMenu()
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
