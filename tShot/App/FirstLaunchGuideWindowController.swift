import Cocoa

/// 首次启动引导小窗：列默认热键（截图 / 全屏截图 / 窗口截图 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色）、
/// 屏幕录制权限状态与「去设置」按钮、右下角「知道了」（点了写 FirstLaunchGuide 标记，之后不再自动弹）。
/// 状态栏菜单「显示引导」可随时再打开（那时标记已写过，只是看一眼）。
final class FirstLaunchGuideWindowController: NSWindowController, NSWindowDelegate {
    /// 关掉（不管是点了「知道了」还是点 ✕）后回调
    var onClose: (() -> Void)?

    private let capture: HotKeyConfig
    private let fullScreen: HotKeyConfig
    private let windowCapture: HotKeyConfig
    private let recording: HotKeyConfig
    private let pin: HotKeyConfig
    private let history: HotKeyConfig
    private let ocr: HotKeyConfig
    private let colorPicker: HotKeyConfig
    /// 上次渲染的权限状态（窗口激活时系统权限变了才重建）
    private var renderedPermissionGranted: Bool?
    private var permissionObserver: NSObjectProtocol?

    static let windowSize = CGSize(width: 460, height: 572)

    init(capture: HotKeyConfig,
         fullScreen: HotKeyConfig = .fullScreenDefaultValue,
         window: HotKeyConfig = .windowDefaultValue,
         recording: HotKeyConfig,
         pin: HotKeyConfig,
         history: HotKeyConfig = .historyDefaultValue,
         ocr: HotKeyConfig = .ocrDefaultValue,
         colorPicker: HotKeyConfig = .colorPickerDefaultValue,
         onClose: (() -> Void)? = nil) {
        self.capture = capture
        self.fullScreen = fullScreen
        self.windowCapture = window
        self.recording = recording
        self.pin = pin
        self.history = history
        self.ocr = ocr
        self.colorPicker = colorPicker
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

    deinit {
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
        }
    }

    // MARK: - 界面

    private func buildContent() {
        guard let content = window?.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        let width = content.bounds.width
        let height = content.bounds.height

        // 图标徽标：圆角底 + 单色 logo
        let badge = GuideBadgeView(frame: NSRect(x: 24, y: height - 72, width: 44, height: 44))
        content.addSubview(badge)
        let logo = NSImageView(frame: NSRect(x: 24 + 9, y: height - 72 + 9, width: 26, height: 26))
        logo.image = StatusBarIcon.image
        logo.contentTintColor = .labelColor
        logo.imageScaling = .scaleProportionallyUpOrDown
        content.addSubview(logo)

        let title = NSTextField(labelWithString: FirstLaunchGuide.title())
        title.frame = NSRect(x: 84, y: height - 58, width: width - 108, height: 28)
        title.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: FirstLaunchGuide.subtitle())
        subtitle.frame = NSRect(x: 84, y: height - 98, width: width - 108, height: 34)
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.maximumNumberOfLines = 2
        subtitle.lineBreakMode = .byWordWrapping
        content.addSubview(subtitle)

        // 快捷键卡片：八行，键位做成键帽胶囊
        let rows = FirstLaunchGuide.hotkeyRows(capture: capture, fullScreen: fullScreen, window: windowCapture,
                                               recording: recording, pin: pin, history: history, ocr: ocr,
                                               colorPicker: colorPicker)
        let rowHeight: CGFloat = 34
        let cardPadding: CGFloat = 10
        let cardWidth = width - 48
        let cardHeight = cardPadding * 2 + rowHeight * CGFloat(rows.count)
        let cardX: CGFloat = 24
        let cardY = height - 114 - cardHeight
        let card = GuideCardView(frame: NSRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight))
        content.addSubview(card)

        for (index, row) in rows.enumerated() {
            let rowBottom = cardHeight - cardPadding - CGFloat(index + 1) * rowHeight
            let name = NSTextField(labelWithString: row.title)
            name.frame = NSRect(x: 16, y: rowBottom + 8, width: 180, height: 18)
            name.font = NSFont.systemFont(ofSize: 13, weight: .regular)
            card.addSubview(name)

            let keycap = GuideKeycapView(text: row.value)
            keycap.frame = NSRect(x: cardWidth - 16 - keycap.fittingWidth,
                                  y: rowBottom + (rowHeight - 24) / 2,
                                  width: keycap.fittingWidth, height: 24)
            card.addSubview(keycap)

            if index < rows.count - 1 {
                let separator = GuideSeparatorView(frame: NSRect(x: 16, y: rowBottom, width: cardWidth - 32, height: 1))
                card.addSubview(separator)
            }
        }

        // 屏幕录制权限卡片（只查询不弹窗）
        let granted = ScreenPermission.isGranted
        renderedPermissionGranted = granted
        let permissionY = cardY - 14 - 42
        let permissionCard = GuideCardView(frame: NSRect(x: 24, y: permissionY, width: width - 48, height: 42))
        content.addSubview(permissionCard)

        let dot = GuideStatusDotView(frame: NSRect(x: 16, y: 14, width: 14, height: 14), granted: granted)
        permissionCard.addSubview(dot)

        let permission = NSTextField(labelWithString: FirstLaunchGuide.permissionText(granted: granted))
        permission.frame = NSRect(x: 40, y: 11, width: cardWidth - 56, height: 20)
        permission.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        permission.textColor = granted ? .systemGreen : .systemOrange
        permission.lineBreakMode = .byTruncatingTail
        permissionCard.addSubview(permission)

        let footer = NSTextField(labelWithString: FirstLaunchGuide.footer())
        footer.frame = NSRect(x: 24, y: permissionY - 10 - 32, width: width - 48, height: 32)
        footer.font = NSFont.systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.maximumNumberOfLines = 2
        footer.lineBreakMode = .byWordWrapping
        content.addSubview(footer)

        // 去系统设置：未授权时写「打开系统设置」，已授权后弱化成「屏幕录制设置」
        let settingsTitle = granted
            ? L10n.t("屏幕录制设置", "Screen Recording Settings")
            : L10n.t("打开系统设置", "Open System Settings")
        let settingsButton = NSButton(title: settingsTitle,
                                      target: self, action: #selector(openPermissionSettings))
        settingsButton.bezelStyle = .rounded
        settingsButton.frame = NSRect(x: 24, y: 20, width: 170, height: 32)
        settingsButton.setAccessibilityLabel(settingsTitle)
        content.addSubview(settingsButton)

        let acknowledge = NSButton(title: L10n.t("知道了", "Got it"),
                                   target: self, action: #selector(acknowledge))
        acknowledge.bezelStyle = .rounded
        acknowledge.keyEquivalent = "\r"
        acknowledge.frame = NSRect(x: width - 24 - 120, y: 20, width: 120, height: 32)
        content.addSubview(acknowledge)
    }

    // MARK: - 展示 / 动作

    /// 弹到前台（引导窗要能看到按钮，所以这里可以抢焦点）
    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if permissionObserver == nil {
            permissionObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.refreshPermissionIfNeeded()
            }
        }
    }

    /// 用户去系统设置勾完权限切回来：状态卡片 / 按钮文案立即跟着变（没变不重画）
    private func refreshPermissionIfNeeded() {
        guard window?.isVisible == true, renderedPermissionGranted != ScreenPermission.isGranted else { return }
        buildContent()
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
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
            self.permissionObserver = nil
        }
        FirstLaunchGuide.markSeen()
        let handler = onClose
        onClose = nil
        DispatchQueue.main.async {
            handler?()
        }
    }
}

// MARK: - 引导窗小部件

/// 圆角卡片底：跟随系统深浅色（controlBackgroundColor + 细边）
private final class GuideCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// 卡片里的细分隔线
private final class GuideSeparatorView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.45).setFill()
        bounds.fill()
    }
}

/// 顶部圆角徽标：accent 淡底 + tShot 单色 logo
private final class GuideBadgeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        path.fill()
    }
}

/// 快捷键键帽：圆角胶囊 + 等宽字
private final class GuideKeycapView: NSView {
    let text: String
    let fittingWidth: CGFloat

    init(text: String) {
        self.text = text
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        ]
        let textWidth = ceil((text as NSString).size(withAttributes: attributes).width)
        self.fittingWidth = max(44, textWidth + 20)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = NSRect(x: 0, y: (bounds.height - size.height) / 2, width: bounds.width, height: size.height)
        (text as NSString).draw(in: rect, withAttributes: attributes)
    }
}

/// 权限状态圆点：外圈淡色光晕 + 实心点
private final class GuideStatusDotView: NSView {
    let granted: Bool

    init(frame: NSRect, granted: Bool) {
        self.granted = granted
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = granted ? .systemGreen : .systemOrange
        color.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let inner = bounds.insetBy(dx: 4, dy: 4)
        color.setFill()
        NSBezierPath(ovalIn: inner).fill()
    }
}
