import Cocoa

/// 首次启动引导小窗：列默认热键（截图 / 全屏截图 / 窗口截图 / 录屏 / 全屏录屏 / 窗口录屏 / 贴图 / 历史截图 / 文字识别 / 取色）、
/// 「设置与权限」卡片（屏幕录制权限状态与授权步骤、菜单栏图标开关、设置入口、其他按需权限）、
/// 右下角「知道了」（点了写 FirstLaunchGuide 标记，之后不再自动弹）。
/// 状态栏菜单「显示引导」可随时再打开（那时标记已写过，只是看一眼）。
final class FirstLaunchGuideWindowController: NSWindowController, NSWindowDelegate {
    /// 关掉（不管是点了「知道了」还是点 ✕）后回调
    var onClose: (() -> Void)?
    /// 点「打开设置…」：由 AppDelegate 打开设置窗口并定位到「通用」页
    private let onOpenSettings: (() -> Void)?

    private let capture: HotKeyConfig
    private let fullScreen: HotKeyConfig
    private let windowCapture: HotKeyConfig
    private let recording: HotKeyConfig
    private let fullScreenRecording: HotKeyConfig
    private let windowRecording: HotKeyConfig
    private let pin: HotKeyConfig
    private let history: HotKeyConfig
    private let ocr: HotKeyConfig
    private let colorPicker: HotKeyConfig
    /// 上次渲染的权限状态（窗口激活时系统权限变了才重建）
    private var renderedPermissionGranted: Bool?
    private var permissionObserver: NSObjectProtocol?
    /// 菜单栏图标开关：设置窗口里改了要同步回引导窗复选框
    private var statusBarObserver: NSObjectProtocol?
    private weak var statusBarCheckbox: NSButton?

    /// 版式常量：窗口高度按文字实测高度算（中英文都能完整显示，不靠写死高度）
    private enum Layout {
        static let width: CGFloat = 480
        static let margin: CGFloat = 24
        static let gap: CGFloat = 12
        static let topBlockHeight: CGFloat = 108
        static let hotkeyRowHeight: CGFloat = 27
        static let hotkeyCardPadding: CGFloat = 10
        static let keycapHeight: CGFloat = 22
        static let footerGap: CGFloat = 8
        static let buttonsTopGap: CGFloat = 12
        static let buttonHeight: CGFloat = 32
        static let buttonBottom: CGFloat = 20
        static let permissionButtonWidth: CGFloat = 188
        static let openSettingsButtonWidth: CGFloat = 126
        static let acknowledgeButtonWidth: CGFloat = 96
        static let buttonSpacing: CGFloat = 8
    }

    /// 引导窗内容尺寸（按当前语言文案实测高度）
    static func preferredWindowSize() -> CGSize {
        let cardWidth = Layout.width - Layout.margin * 2
        let hotkeyCardHeight = Layout.hotkeyCardPadding * 2
            + Layout.hotkeyRowHeight * CGFloat(FirstLaunchGuide.hotkeyRowCount)
        let setup = GuideSetupLayout(width: cardWidth, granted: false)
        let footerHeight = GuideTextMetrics.height(FirstLaunchGuide.footer(),
                                                   font: GuideTextMetrics.footerFont,
                                                   width: cardWidth)
        let height = Layout.topBlockHeight + hotkeyCardHeight + Layout.gap + setup.height
            + Layout.footerGap + footerHeight + Layout.buttonsTopGap
            + Layout.buttonHeight + Layout.buttonBottom
        return CGSize(width: Layout.width, height: ceil(height))
    }

    init(capture: HotKeyConfig,
         fullScreen: HotKeyConfig = .fullScreenDefaultValue,
         window: HotKeyConfig = .windowDefaultValue,
         recording: HotKeyConfig,
         fullScreenRecording: HotKeyConfig = .fullScreenRecordingDefaultValue,
         windowRecording: HotKeyConfig = .windowRecordingDefaultValue,
         pin: HotKeyConfig,
         history: HotKeyConfig = .historyDefaultValue,
         ocr: HotKeyConfig = .ocrDefaultValue,
         colorPicker: HotKeyConfig = .colorPickerDefaultValue,
         onOpenSettings: (() -> Void)? = nil,
         onClose: (() -> Void)? = nil) {
        self.capture = capture
        self.fullScreen = fullScreen
        self.windowCapture = window
        self.recording = recording
        self.fullScreenRecording = fullScreenRecording
        self.windowRecording = windowRecording
        self.pin = pin
        self.history = history
        self.ocr = ocr
        self.colorPicker = colorPicker
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.preferredWindowSize()),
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
        if let statusBarObserver {
            NotificationCenter.default.removeObserver(statusBarObserver)
        }
    }

    // MARK: - 界面

    private func buildContent() {
        guard let content = window?.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        statusBarCheckbox = nil
        let width = content.bounds.width
        let height = content.bounds.height
        let cardWidth = width - Layout.margin * 2

        // 图标徽标：圆角底 + 单色 logo
        let badge = GuideBadgeView(frame: NSRect(x: Layout.margin, y: height - 72, width: 44, height: 44))
        content.addSubview(badge)
        let logo = NSImageView(frame: NSRect(x: Layout.margin + 9, y: height - 72 + 9, width: 26, height: 26))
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

        // 快捷键卡片：十行，键位做成键帽胶囊
        let rows = FirstLaunchGuide.hotkeyRows(capture: capture, fullScreen: fullScreen, window: windowCapture,
                                               recording: recording, fullScreenRecording: fullScreenRecording,
                                               windowRecording: windowRecording, pin: pin, history: history, ocr: ocr,
                                               colorPicker: colorPicker)
        let rowHeight = Layout.hotkeyRowHeight
        let cardPadding = Layout.hotkeyCardPadding
        let hotkeyCardHeight = cardPadding * 2 + rowHeight * CGFloat(rows.count)
        let cardY = height - Layout.topBlockHeight - hotkeyCardHeight
        let card = GuideCardView(frame: NSRect(x: Layout.margin, y: cardY, width: cardWidth, height: hotkeyCardHeight))
        content.addSubview(card)

        for (index, row) in rows.enumerated() {
            let rowBottom = hotkeyCardHeight - cardPadding - CGFloat(index + 1) * rowHeight
            let name = NSTextField(labelWithString: row.title)
            name.frame = NSRect(x: 16, y: rowBottom + (rowHeight - 18) / 2, width: 180, height: 18)
            name.font = NSFont.systemFont(ofSize: 13, weight: .regular)
            card.addSubview(name)

            let keycap = GuideKeycapView(text: row.value)
            keycap.frame = NSRect(x: cardWidth - 16 - keycap.fittingWidth,
                                  y: rowBottom + (rowHeight - Layout.keycapHeight) / 2,
                                  width: keycap.fittingWidth, height: Layout.keycapHeight)
            card.addSubview(keycap)

            if index < rows.count - 1 {
                let separator = GuideSeparatorView(frame: NSRect(x: 16, y: rowBottom, width: cardWidth - 32, height: 1))
                card.addSubview(separator)
            }
        }

        // 「设置与权限」卡片：屏幕录制权限 + 授权步骤 / 菜单栏图标开关 / 设置入口 / 其他按需权限
        let granted = ScreenPermission.isGranted
        renderedPermissionGranted = granted
        let setup = GuideSetupLayout(width: cardWidth, granted: granted)
        let setupTop = cardY - Layout.gap
        let setupCard = makeSetupCard(layout: setup)
        setupCard.frame = NSRect(x: Layout.margin, y: setupTop - setup.height,
                                 width: cardWidth, height: setup.height)
        content.addSubview(setupCard)

        // 底部说明
        let footerHeight = GuideTextMetrics.height(FirstLaunchGuide.footer(),
                                                   font: GuideTextMetrics.footerFont,
                                                   width: cardWidth)
        let footer = makeWrappingLabel(FirstLaunchGuide.footer(),
                                       font: GuideTextMetrics.footerFont,
                                       color: .secondaryLabelColor)
        footer.frame = NSRect(x: Layout.margin, y: setupTop - setup.height - Layout.footerGap - footerHeight,
                              width: cardWidth, height: footerHeight)
        content.addSubview(footer)

        // 去系统设置：未授权时写「打开系统设置」，已授权后弱化成「屏幕录制设置」
        let settingsTitle = granted
            ? L10n.t("屏幕录制设置", "Screen Recording Settings")
            : L10n.t("打开系统设置", "Open System Settings")
        let settingsButton = NSButton(title: settingsTitle,
                                      target: self, action: #selector(openPermissionSettings))
        settingsButton.bezelStyle = .rounded
        settingsButton.frame = NSRect(x: Layout.margin, y: Layout.buttonBottom,
                                      width: Layout.permissionButtonWidth, height: Layout.buttonHeight)
        settingsButton.setAccessibilityLabel(settingsTitle)
        content.addSubview(settingsButton)

        let openSettingsTitle = L10n.t("打开设置…", "Open Settings…")
        let openSettingsButton = NSButton(title: openSettingsTitle,
                                          target: self, action: #selector(openAppSettings))
        openSettingsButton.bezelStyle = .rounded
        openSettingsButton.frame = NSRect(x: Layout.margin + Layout.permissionButtonWidth + Layout.buttonSpacing,
                                          y: Layout.buttonBottom,
                                          width: Layout.openSettingsButtonWidth, height: Layout.buttonHeight)
        openSettingsButton.setAccessibilityLabel(openSettingsTitle)
        content.addSubview(openSettingsButton)

        let acknowledge = NSButton(title: L10n.t("知道了", "Got it"),
                                   target: self, action: #selector(acknowledge))
        acknowledge.bezelStyle = .rounded
        acknowledge.keyEquivalent = "\r"
        acknowledge.frame = NSRect(x: width - Layout.margin - Layout.acknowledgeButtonWidth,
                                   y: Layout.buttonBottom,
                                   width: Layout.acknowledgeButtonWidth, height: Layout.buttonHeight)
        content.addSubview(acknowledge)
    }

    /// 「设置与权限」卡片：从上到下四段，段间细分隔线
    private func makeSetupCard(layout: GuideSetupLayout) -> NSView {
        let card = GuideCardView(frame: NSRect(x: 0, y: 0, width: layout.width, height: layout.height))
        let cardHeight = layout.height
        let padX = GuideSetupLayout.padX
        let separatorInset = padX
        func topDownY(_ top: CGFloat, _ rowHeight: CGFloat) -> CGFloat {
            cardHeight - top - rowHeight
        }
        func addSeparator(atTop top: CGFloat) {
            let separator = GuideSeparatorView(frame: NSRect(x: separatorInset,
                                                             y: topDownY(top, GuideSetupLayout.separatorHeight),
                                                             width: layout.width - separatorInset * 2,
                                                             height: GuideSetupLayout.separatorHeight))
            card.addSubview(separator)
        }

        // 1) 屏幕录制权限状态 + 授权步骤
        let statusTop = GuideSetupLayout.statusTop
        let dot = GuideStatusDotView(frame: NSRect(x: padX,
                                                   y: topDownY(statusTop + (GuideSetupLayout.statusRowHeight - 14) / 2, 14),
                                                   width: 14, height: 14),
                                     granted: layout.granted)
        card.addSubview(dot)

        let status = NSTextField(labelWithString: layout.statusText)
        status.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        status.textColor = layout.granted ? .systemGreen : .systemOrange
        status.frame = NSRect(x: padX + 24,
                              y: topDownY(statusTop, 18),
                              width: layout.width - padX - 24 - padX,
                              height: 18)
        status.lineBreakMode = .byTruncatingTail
        card.addSubview(status)

        let howToTop = statusTop + GuideSetupLayout.statusRowHeight + 4
        let howTo = makeWrappingLabel(layout.howTo, font: GuideTextMetrics.smallFont, color: .secondaryLabelColor)
        howTo.frame = NSRect(x: padX, y: topDownY(howToTop, layout.howToHeight),
                             width: layout.width - padX * 2, height: layout.howToHeight)
        card.addSubview(howTo)

        // 2) 菜单栏图标（默认隐藏，可在这里直接勾选，也可去设置里开）
        addSeparator(atTop: layout.permissionHeight)
        let menuTop = layout.permissionHeight + GuideSetupLayout.separatorHeight
        let menuLabel = makeRowLabel(L10n.t("菜单栏图标", "Menu bar"))
        menuLabel.frame = NSRect(x: padX,
                                 y: topDownY(menuTop + GuideSetupLayout.sectionTop + 2, GuideSetupLayout.labelHeight),
                                 width: GuideSetupLayout.labelWidth, height: GuideSetupLayout.labelHeight)
        card.addSubview(menuLabel)

        let checkbox = NSButton(checkboxWithTitle: StatusBarVisibility.checkboxTitle(),
                                target: self, action: #selector(toggleStatusBarIcon(_:)))
        checkbox.state = StatusBarVisibility.showsIcon ? .on : .off
        checkbox.frame = NSRect(x: layout.valueX,
                                y: topDownY(menuTop + GuideSetupLayout.sectionTop, GuideSetupLayout.checkboxHeight),
                                width: layout.valueWidth, height: GuideSetupLayout.checkboxHeight)
        checkbox.setAccessibilityLabel(StatusBarVisibility.checkboxTitle())
        card.addSubview(checkbox)
        statusBarCheckbox = checkbox

        let menuHintTop = menuTop + GuideSetupLayout.sectionTop + GuideSetupLayout.checkboxHeight + 3
        let menuHint = makeWrappingLabel(layout.menuHint, font: GuideTextMetrics.smallFont, color: .secondaryLabelColor)
        menuHint.frame = NSRect(x: layout.valueX, y: topDownY(menuHintTop, layout.menuHintHeight),
                                width: layout.valueWidth, height: layout.menuHintHeight)
        card.addSubview(menuHint)

        // 3) 设置在哪（菜单栏图标 / 再次打开 App）
        let menuBottom = menuTop + layout.menuHeight
        addSeparator(atTop: menuBottom)
        let settingsTop = menuBottom + GuideSetupLayout.separatorHeight
        let settingsLabel = makeRowLabel(L10n.t("设置入口", "Settings"))
        settingsLabel.frame = NSRect(x: padX,
                                     y: topDownY(settingsTop + GuideSetupLayout.sectionTop, GuideSetupLayout.labelHeight),
                                     width: GuideSetupLayout.labelWidth, height: GuideSetupLayout.labelHeight)
        card.addSubview(settingsLabel)

        let settingsHint = makeWrappingLabel(layout.settingsHint,
                                             font: GuideTextMetrics.smallFont,
                                             color: .secondaryLabelColor)
        settingsHint.frame = NSRect(x: layout.valueX,
                                    y: topDownY(settingsTop + GuideSetupLayout.sectionTop, layout.settingsHintHeight),
                                    width: layout.valueWidth, height: layout.settingsHintHeight)
        card.addSubview(settingsHint)

        // 4) 其他按需权限（麦克风）
        let settingsBottom = settingsTop + layout.settingsHeight
        addSeparator(atTop: settingsBottom)
        let otherTop = settingsBottom + GuideSetupLayout.separatorHeight
        let otherLabel = makeRowLabel(L10n.t("其他权限", "Permissions"))
        otherLabel.frame = NSRect(x: padX,
                                  y: topDownY(otherTop + GuideSetupLayout.sectionTop, GuideSetupLayout.labelHeight),
                                  width: GuideSetupLayout.labelWidth, height: GuideSetupLayout.labelHeight)
        card.addSubview(otherLabel)

        let otherHint = makeWrappingLabel(layout.otherHint,
                                          font: GuideTextMetrics.smallFont,
                                          color: .secondaryLabelColor)
        otherHint.frame = NSRect(x: layout.valueX,
                                 y: topDownY(otherTop + GuideSetupLayout.sectionTop, layout.otherHintHeight),
                                 width: layout.valueWidth, height: layout.otherHintHeight)
        card.addSubview(otherHint)

        return card
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        return label
    }

    private func makeRowLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = GuideTextMetrics.rowLabelFont
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        return label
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
        if statusBarObserver == nil {
            statusBarObserver = NotificationCenter.default.addObserver(
                forName: StatusBarVisibility.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.syncStatusBarCheckbox()
            }
        }
        syncStatusBarCheckbox()
    }

    /// 界面语言变了（设置里切换）：按新语言重建引导窗文案（高度按新文案重新量，窗口以顶边为轴微调）
    func refreshForLanguage() {
        guard let window else { return }
        window.title = FirstLaunchGuide.title()
        let contentSize = Self.preferredWindowSize()
        let currentFrame = window.frame
        var newFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        newFrame.origin.x = currentFrame.origin.x + (currentFrame.width - newFrame.width) / 2
        newFrame.origin.y = currentFrame.origin.y + currentFrame.height - newFrame.height
        window.setFrame(newFrame, display: true)
        buildContent()
    }

    /// 用户去系统设置勾完权限切回来：状态卡片 / 按钮文案立刻跟着变（没变不重画）
    private func refreshPermissionIfNeeded() {
        guard window?.isVisible == true, renderedPermissionGranted != ScreenPermission.isGranted else { return }
        buildContent()
    }

    /// 设置窗口 / 别处改了菜单栏图标开关：引导窗复选框跟着同步
    private func syncStatusBarCheckbox() {
        statusBarCheckbox?.state = StatusBarVisibility.showsIcon ? .on : .off
    }

    @objc private func toggleStatusBarIcon(_ sender: NSButton) {
        StatusBarVisibility.showsIcon = (sender.state == .on)
    }

    @objc private func openPermissionSettings() {
        ScreenPermission.openSettings()
    }

    @objc private func openAppSettings() {
        onOpenSettings?()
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
        if let statusBarObserver {
            NotificationCenter.default.removeObserver(statusBarObserver)
            self.statusBarObserver = nil
        }
        FirstLaunchGuide.markSeen()
        let handler = onClose
        onClose = nil
        DispatchQueue.main.async {
            handler?()
        }
    }
}

// MARK: - 文案实测高度 / 「设置与权限」卡片版式

/// 文字高度实测：按真实 NSTextField 折行结果算（中英文、换行都准）
private enum GuideTextMetrics {
    static let smallFont = NSFont.systemFont(ofSize: 11)
    static let rowLabelFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let footerFont = NSFont.systemFont(ofSize: 11)

    static func height(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        let size = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(width, 1),
                                                          height: 10_000)) ?? .zero
        return ceil(max(size.height, 1))
    }
}

/// 「设置与权限」卡片的尺寸计算（同一份 layout 给窗口高度和卡片绘制用，避免两处漂移）
private struct GuideSetupLayout {
    static let padX: CGFloat = 16
    static let labelWidth: CGFloat = 76
    static let labelGap: CGFloat = 10
    static let labelHeight: CGFloat = 16
    static let separatorHeight: CGFloat = 1
    static let statusTop: CGFloat = 12
    static let statusRowHeight: CGFloat = 20
    static let checkboxHeight: CGFloat = 20
    static let sectionTop: CGFloat = 10
    static let sectionBottom: CGFloat = 10

    let width: CGFloat
    let granted: Bool
    let valueX: CGFloat
    let valueWidth: CGFloat
    let statusText: String
    let howTo: String
    let howToHeight: CGFloat
    let menuHint: String
    let menuHintHeight: CGFloat
    let settingsHint: String
    let settingsHintHeight: CGFloat
    let otherHint: String
    let otherHintHeight: CGFloat
    let permissionHeight: CGFloat
    let menuHeight: CGFloat
    let settingsHeight: CGFloat
    let otherHeight: CGFloat
    let height: CGFloat

    init(width: CGFloat, granted: Bool) {
        let computedValueX = Self.padX + Self.labelWidth + Self.labelGap
        let computedValueWidth = max(width - computedValueX - Self.padX, 80)
        let computedStatusText = FirstLaunchGuide.permissionText(granted: granted)
        let computedHowTo = FirstLaunchGuide.screenRecordingHowTo()
        let computedHowToHeight = GuideTextMetrics.height(computedHowTo,
                                                          font: GuideTextMetrics.smallFont,
                                                          width: width - Self.padX * 2)
        let computedMenuHint = FirstLaunchGuide.menuBarIconHint()
        let computedMenuHintHeight = GuideTextMetrics.height(computedMenuHint,
                                                             font: GuideTextMetrics.smallFont,
                                                             width: computedValueWidth)
        let computedSettingsHint = FirstLaunchGuide.settingsHint()
        let computedSettingsHintHeight = GuideTextMetrics.height(computedSettingsHint,
                                                                 font: GuideTextMetrics.smallFont,
                                                                 width: computedValueWidth)
        let computedOtherHint = FirstLaunchGuide.otherPermissionsHint()
        let computedOtherHintHeight = GuideTextMetrics.height(computedOtherHint,
                                                              font: GuideTextMetrics.smallFont,
                                                              width: computedValueWidth)
        let computedPermissionHeight = Self.statusTop + Self.statusRowHeight + 4 + computedHowToHeight + Self.sectionBottom
        let computedMenuHeight = Self.sectionTop + Self.checkboxHeight + 3 + computedMenuHintHeight + Self.sectionBottom
        let computedSettingsHeight = Self.sectionTop + max(Self.labelHeight, computedSettingsHintHeight) + Self.sectionBottom
        let computedOtherHeight = Self.sectionTop + max(Self.labelHeight, computedOtherHintHeight) + Self.sectionBottom
        let computedHeight = computedPermissionHeight + Self.separatorHeight
            + computedMenuHeight + Self.separatorHeight
            + computedSettingsHeight + Self.separatorHeight
            + computedOtherHeight

        self.width = width
        self.granted = granted
        self.valueX = computedValueX
        self.valueWidth = computedValueWidth
        self.statusText = computedStatusText
        self.howTo = computedHowTo
        self.howToHeight = computedHowToHeight
        self.menuHint = computedMenuHint
        self.menuHintHeight = computedMenuHintHeight
        self.settingsHint = computedSettingsHint
        self.settingsHintHeight = computedSettingsHintHeight
        self.otherHint = computedOtherHint
        self.otherHintHeight = computedOtherHintHeight
        self.permissionHeight = computedPermissionHeight
        self.menuHeight = computedMenuHeight
        self.settingsHeight = computedSettingsHeight
        self.otherHeight = computedOtherHeight
        self.height = computedHeight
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
