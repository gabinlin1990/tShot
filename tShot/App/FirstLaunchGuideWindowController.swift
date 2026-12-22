import Cocoa

/// 首次启动引导小窗：列默认热键（截图 / 录屏 / 贴图 / 历史截图 / 文字识别）、屏幕录制权限状态与「去设置」按钮、
/// 右下角「知道了」（点了写 FirstLaunchGuide 标记，之后不再自动弹）。
/// 状态栏菜单「显示引导」可随时再打开（那时标记已写过，只是看一眼）。
final class FirstLaunchGuideWindowController: NSWindowController, NSWindowDelegate {
    /// 关掉（不管是点了「知道了」还是点 ✕）后回调
    var onClose: (() -> Void)?

    private let capture: HotKeyConfig
    private let recording: HotKeyConfig
    private let pin: HotKeyConfig
    private let history: HotKeyConfig
    private let ocr: HotKeyConfig

    static let windowSize = CGSize(width: 420, height: 372)

    init(capture: HotKeyConfig, recording: HotKeyConfig, pin: HotKeyConfig,
         history: HotKeyConfig = .historyDefaultValue,
         ocr: HotKeyConfig = .ocrDefaultValue,
         onClose: (() -> Void)? = nil) {
        self.capture = capture
        self.recording = recording
        self.pin = pin
        self.history = history
        self.ocr = ocr
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = FirstLaunchGuide.title()
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 界面

    private func buildContent() {
        guard let content = window?.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        let width = content.bounds.width

        let title = NSTextField(labelWithString: FirstLaunchGuide.title())
        title.frame = NSRect(x: 20, y: 318, width: width - 40, height: 26)
        title.font = NSFont.systemFont(ofSize: 18, weight: .semibold)
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: FirstLaunchGuide.subtitle())
        subtitle.frame = NSRect(x: 20, y: 278, width: width - 40, height: 34)
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.maximumNumberOfLines = 2
        subtitle.lineBreakMode = .byWordWrapping
        content.addSubview(subtitle)

        // 五个热键行：左边名字，右边实际按键（取自当前生效的热键，用户改过就显示改后的）
        let rows = FirstLaunchGuide.hotkeyRows(capture: capture, recording: recording, pin: pin,
                                               history: history, ocr: ocr)
        for (index, row) in rows.enumerated() {
            let y = 242 - CGFloat(index) * 26
            let name = NSTextField(labelWithString: row.title)
            name.frame = NSRect(x: 20, y: y, width: 200, height: 22)
            name.font = NSFont.systemFont(ofSize: 13)
            content.addSubview(name)

            let value = NSTextField(labelWithString: row.value)
            value.frame = NSRect(x: width - 220, y: y, width: 200, height: 22)
            value.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            value.alignment = .right
            content.addSubview(value)
        }

        // 屏幕录制权限状态（只查询不弹窗）
        let granted = ScreenPermission.isGranted
        let permission = NSTextField(labelWithString: FirstLaunchGuide.permissionText(granted: granted))
        permission.frame = NSRect(x: 20, y: 100, width: width - 40, height: 20)
        permission.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        permission.textColor = granted ? .systemGreen : .systemOrange
        content.addSubview(permission)

        let footer = NSTextField(labelWithString: FirstLaunchGuide.footer())
        footer.frame = NSRect(x: 20, y: 62, width: width - 40, height: 30)
        footer.font = NSFont.systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.maximumNumberOfLines = 2
        footer.lineBreakMode = .byWordWrapping
        content.addSubview(footer)

        // 去系统设置授权（未授权时更醒目）
        let settingsButton = NSButton(title: L10n.t("打开系统设置", "Open System Settings"),
                                      target: self, action: #selector(openPermissionSettings))
        settingsButton.bezelStyle = .rounded
        settingsButton.frame = NSRect(x: 20, y: 18, width: 160, height: 30)
        content.addSubview(settingsButton)

        let acknowledge = NSButton(title: L10n.t("知道了", "Got it"),
                                   target: self, action: #selector(acknowledge))
        acknowledge.bezelStyle = .rounded
        acknowledge.keyEquivalent = "\r"
        acknowledge.frame = NSRect(x: width - 130, y: 18, width: 110, height: 30)
        content.addSubview(acknowledge)
    }

    // MARK: - 展示 / 动作

    /// 弹到前台（引导窗要能看到按钮，所以这里可以抢焦点）
    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openPermissionSettings() {
        ScreenPermission.openSettings()
    }

    /// 右下角「知道了」：写标记 + 关掉
    @objc private func acknowledge() {
        FirstLaunchGuide.markSeen()
        close()
    }

    func windowWillClose(_ notification: Notification) {
        FirstLaunchGuide.markSeen()
        let handler = onClose
        onClose = nil
        DispatchQueue.main.async {
            handler?()
        }
    }
}
