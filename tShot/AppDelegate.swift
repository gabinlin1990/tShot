import Cocoa

/// 只负责状态栏菜单、全局热键接线、设置窗口；截图流程交给 `CaptureFlowController`。
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let hotKeyCenter = HotKeyCenter(config: HotKeyConfig.load())
    private let captureFlow = CaptureFlowController()
    private var captureItem: NSMenuItem!
    private var settingsController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "tShot")
            button.image?.isTemplate = true
            button.toolTip = "tShot"
        }

        let menu = NSMenu()
        let captureItem = NSMenuItem(title: "截图", action: #selector(menuCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)
        self.captureItem = captureItem

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 tShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // 全局热键：别的 App 在前台时也能唤起截图（默认 ⌥⌘A，可在设置里改）
        hotKeyCenter.onPressed = { [weak self] in
            self?.startCapture()
        }
        hotKeyCenter.register()
        updateCaptureMenuShortcut()
    }

    // MARK: - 设置 / 快捷键

    /// 菜单里「截图」右侧显示的快捷键 = 当前生效的全局热键
    private func updateCaptureMenuShortcut() {
        let config = hotKeyCenter.config
        captureItem.keyEquivalent = config.menuKeyEquivalent
        captureItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    @objc private func openSettings() {
        if settingsController == nil {
            let controller = SettingsWindowController(
                currentConfig: { [weak self] in self?.hotKeyCenter.config ?? .defaultValue },
                onRecordingStateChange: { [weak self] recording in
                    guard let self else { return }
                    if recording {
                        self.hotKeyCenter.suspend()      // 录制时停用旧热键，避免按到旧组合直接弹遮罩
                    } else {
                        self.hotKeyCenter.register()     // 录完 / 取消后按当前配置恢复
                    }
                },
                onConfigChange: { [weak self] config in
                    self?.applyHotKey(config)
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

    /// 应用新快捷键：重新注册全局热键、持久化、刷新菜单展示
    private func applyHotKey(_ config: HotKeyConfig) {
        hotKeyCenter.update(config)
        config.save()
        updateCaptureMenuShortcut()
    }

    /// 恢复默认工具样式：清掉持久化，并让当前还开着的截图遮罩立即用回默认样式
    private func resetToolStyles() {
        ToolStyleStore.clearPersistence()
        captureFlow.resetToolStyles()
    }

    // MARK: - 截图入口

    /// 状态栏菜单点「截图」：等这一轮 runloop 把菜单/提示气泡完全收掉后再开始，
    /// 否则紧接着的 activate 会让 AppKit 对系统玻璃窗口（_NSGlassEffectWindow）调 makeKeyWindow 刷警告
    @objc private func menuCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startCapture()
        }
    }

    private func startCapture() {
        captureFlow.start()
    }
}
