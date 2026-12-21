import Cocoa

/// 快捷键录制框：点击后进入录制状态，按下新组合键即生效；Esc 取消。
/// 录制期间用本地事件监听取键（连 ⌘ 组合也能接管，不会触发菜单快捷键）。
final class HotKeyRecorderView: NSView {
    var config: HotKeyConfig {
        didSet { needsDisplay = true }
    }

    /// 开始/结束录制（外部据此临时停用/恢复全局热键）
    var onRecordingStateChange: ((Bool) -> Void)?
    /// 录到合规的新快捷键
    var onRecorded: ((HotKeyConfig) -> Void)?

    private(set) var isRecording = false
    private var eventMonitor: Any?

    init(config: HotKeyConfig) {
        self.config = config
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        if isRecording {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        } else {
            NSColor.controlBackgroundColor.setFill()
        }
        box.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        box.lineWidth = isRecording ? 2 : 1
        box.stroke()

        let text = isRecording ? L10n.t("按下新快捷键…", "Press new shortcut…") : config.displayString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: isRecording ? NSColor.controlAccentColor : NSColor.labelColor
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginRecording()
    }

    /// 外部取消录制（窗口关闭/失焦时）
    func cancelRecording() {
        endRecording()
    }

    private func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        onRecordingStateChange?(true)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.handleRecording(event)
            return nil   // 吞掉这次按键，避免触发其他快捷键
        }
        needsDisplay = true
    }

    private func handleRecording(_ event: NSEvent) {
        if event.keyCode == 53 {          // Esc：取消录制
            endRecording()
            return
        }
        if let candidate = HotKeyConfig.from(event: event) {
            config = candidate
            endRecording()
            onRecorded?(candidate)
        } else {
            NSSound.beep()                // 没带 ⌘/⌥/⌃ 或不支持的键：提示重按
        }
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        onRecordingStateChange?(false)
        needsDisplay = true
    }
}

/// 设置窗口里的分区卡片：圆角底 + 顶部小标题；子控件用卡片内坐标（左下原点）摆放。
final class SettingsSectionView: NSView {
    let title: String

    init(frame: NSRect, title: String) {
        self.title = title
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 卡片标题占的顶部高度（子控件从 `bounds.maxY - headerHeight` 往下摆）
    static let headerHeight: CGFloat = 34

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        NSColor.separatorColor.setStroke()
        box.lineWidth = 1
        box.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (title as NSString).draw(at: CGPoint(x: 14, y: bounds.maxY - 14 - 15), withAttributes: attributes)
    }
}

/// 「tShot 设置」窗口：按功能分区（语言 / 快捷键 / 文字识别 / 截图暂存 / 工具样式），每区一张卡片。
/// 录屏的帧率 / 光标不在这里配——每次触发录屏时在选区旁的控制条上现选。
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let captureRecorder: HotKeyRecorderView
    private let recordingRecorder: HotKeyRecorderView
    private let pinRecorder: HotKeyRecorderView
    private let onCaptureConfigChange: (HotKeyConfig) -> Void
    private let onRecordingConfigChange: (HotKeyConfig) -> Void
    private let onPinConfigChange: (HotKeyConfig) -> Void
    private let onResetToolStyles: () -> Void
    private var styleResetButton: NSButton?
    private let ocrLevelPopup = NSPopUpButton()
    private let languagePopup = NSPopUpButton()
    private let shelfMaxPopup = NSPopUpButton()
    private let statusBarCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    /// 窗口尺寸（内容坐标）：宽 420；高度按五张分区卡片（语言 / 快捷键 / OCR / 截图暂存 / 工具样式）累加
    static let windowSize = CGSize(width: 420, height: 856)
    private static let sideMargin: CGFloat = 20
    private static let cardGap: CGFloat = 14
    private static let topMargin: CGFloat = 18
    private static let bottomMargin: CGFloat = 18

    init(currentCaptureConfig: @escaping () -> HotKeyConfig,
         currentRecordingConfig: @escaping () -> HotKeyConfig,
         currentPinConfig: @escaping () -> HotKeyConfig,
         onRecordingStateChange: @escaping (Bool) -> Void,
         onCaptureConfigChange: @escaping (HotKeyConfig) -> Void,
         onRecordingConfigChange: @escaping (HotKeyConfig) -> Void,
         onPinConfigChange: @escaping (HotKeyConfig) -> Void,
         onResetToolStyles: @escaping () -> Void) {
        self.captureRecorder = HotKeyRecorderView(config: currentCaptureConfig())
        self.recordingRecorder = HotKeyRecorderView(config: currentRecordingConfig())
        self.pinRecorder = HotKeyRecorderView(config: currentPinConfig())
        self.onCaptureConfigChange = onCaptureConfigChange
        self.onRecordingConfigChange = onRecordingConfigChange
        self.onPinConfigChange = onPinConfigChange
        self.onResetToolStyles = onResetToolStyles

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.t("tShot 设置", "tShot Settings")
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        for recorder in [captureRecorder, recordingRecorder, pinRecorder] {
            recorder.onRecordingStateChange = onRecordingStateChange
        }
        captureRecorder.onRecorded = { [weak self] config in
            self?.onCaptureConfigChange(config)
        }
        recordingRecorder.onRecorded = { [weak self] config in
            self?.onRecordingConfigChange(config)
        }
        pinRecorder.onRecorded = { [weak self] config in
            self?.onPinConfigChange(config)
        }
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 搭建分区

    /// 切换语言后重建界面（窗口标题 + 所有文案立刻换成新语言）
    func rebuildForLanguage() {
        window?.title = L10n.t("tShot 设置", "tShot Settings")
        captureRecorder.cancelRecording()
        recordingRecorder.cancelRecording()
        pinRecorder.cancelRecording()
        buildContent()
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        // 重建前清掉旧控件（语言切换时复用）
        content.subviews.forEach { $0.removeFromSuperview() }
        styleResetButton = nil
        let contentWidth = content.bounds.width
        let cardWidth = contentWidth - Self.sideMargin * 2
        var cursorTop = content.bounds.maxY - Self.topMargin

        /// 在当前位置放一张分区卡片，返回卡片并把游标下移
        func placeCard(title: String, height: CGFloat) -> SettingsSectionView {
            let card = SettingsSectionView(
                frame: NSRect(x: Self.sideMargin, y: cursorTop - height, width: cardWidth, height: height),
                title: title
            )
            content.addSubview(card)
            cursorTop -= height + Self.cardGap
            return card
        }

        // ============ 0) 语言 ============
        let languageCard = placeCard(title: L10n.t("语言", "Language"), height: 66)
        let languageLabel = NSTextField(labelWithString: L10n.t("界面语言", "Interface language"))
        languageLabel.frame = NSRect(x: 14, y: 16, width: 110, height: 18)
        languageLabel.font = NSFont.systemFont(ofSize: 12)
        languageCard.addSubview(languageLabel)

        languagePopup.frame = NSRect(x: 130, y: 12, width: 200, height: 26)
        languagePopup.removeAllItems()
        for lang in AppLanguage.allCases {
            languagePopup.addItem(withTitle: lang.displayName)
        }
        if let index = AppLanguage.allCases.firstIndex(of: L10n.language) {
            languagePopup.selectItem(at: index)
        }
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        languageCard.addSubview(languagePopup)

        // ============ 0.5) 状态栏 ============
        let statusBarCard = placeCard(title: L10n.t("状态栏", "Menu Bar"), height: 102)
        statusBarCheckbox.title = L10n.t("在状态栏显示 tShot 图标", "Show tShot icon in the menu bar")
        statusBarCheckbox.frame = NSRect(x: 14, y: 42, width: cardWidth - 28, height: 24)
        statusBarCheckbox.state = StatusBarVisibility.showsIcon ? .on : .off
        statusBarCheckbox.target = self
        statusBarCheckbox.action = #selector(statusBarVisibilityChanged)
        statusBarCard.addSubview(statusBarCheckbox)

        let statusBarHint = NSTextField(labelWithString: L10n.t("默认隐藏（用快捷键即可，双击 App 图标也能打开本设置）；录制时的红色停止按钮是独立状态项，不受这里影响。", "Hidden by default (shortcuts still work; double-click the app icon to open Settings). The red stop button while recording is a separate item and is not affected."))
        statusBarHint.frame = NSRect(x: 14, y: 8, width: cardWidth - 28, height: 30)
        statusBarHint.font = NSFont.systemFont(ofSize: 11)
        statusBarHint.textColor = .secondaryLabelColor
        statusBarHint.maximumNumberOfLines = 2
        statusBarHint.lineBreakMode = .byWordWrapping
        statusBarCard.addSubview(statusBarHint)

        // ============ 1) 快捷键（截图 / 录屏 / 贴图） ============
        let hotkeyCard = placeCard(title: L10n.t("快捷键", "Shortcuts"), height: 212)
        let captureRowY: CGFloat = 140
        let recordingRowY: CGFloat = 100
        let pinRowY: CGFloat = 60

        captureRecorder.frame = NSRect(x: 14, y: captureRowY, width: 190, height: 30)
        hotkeyCard.addSubview(captureRecorder)
        let captureReset = NSButton(title: L10n.t("恢复默认", "Restore Defaults"), target: self, action: #selector(resetCaptureToDefault))
        captureReset.bezelStyle = .rounded
        captureReset.frame = NSRect(x: 220, y: captureRowY + 1, width: 110, height: 28)
        hotkeyCard.addSubview(captureReset)

        recordingRecorder.frame = NSRect(x: 14, y: recordingRowY, width: 190, height: 30)
        hotkeyCard.addSubview(recordingRecorder)
        let recordingReset = NSButton(title: L10n.t("恢复默认", "Restore Defaults"), target: self, action: #selector(resetRecordingToDefault))
        recordingReset.bezelStyle = .rounded
        recordingReset.frame = NSRect(x: 220, y: recordingRowY + 1, width: 110, height: 28)
        hotkeyCard.addSubview(recordingReset)

        pinRecorder.frame = NSRect(x: 14, y: pinRowY, width: 190, height: 30)
        hotkeyCard.addSubview(pinRecorder)
        let pinReset = NSButton(title: L10n.t("恢复默认", "Restore Defaults"), target: self, action: #selector(resetPinToDefault))
        pinReset.bezelStyle = .rounded
        pinReset.frame = NSRect(x: 220, y: pinRowY + 1, width: 110, height: 28)
        hotkeyCard.addSubview(pinReset)

        let hintLabel = NSTextField(labelWithString: L10n.t("上：截图；中：录屏；下：贴图（把最近一张暂存截图贴到屏幕上）。点击框后按新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），Esc 取消。", "Top: capture; middle: recording; bottom: pin (pins the latest shelved screenshot). Click a box then press the new combination (must include ⌘ / ⌥ / ⌃). Esc cancels."))
        hintLabel.frame = NSRect(x: 14, y: 12, width: cardWidth - 28, height: 36)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byWordWrapping
        hotkeyCard.addSubview(hintLabel)

        // ============ 2) 文字识别（OCR） ============
        let ocrCard = placeCard(title: L10n.t("文字识别（OCR）", "Text Recognition (OCR)"), height: 80)

        let ocrLevelLabel = NSTextField(labelWithString: L10n.t("识别精度", "Recognition accuracy"))
        ocrLevelLabel.frame = NSRect(x: 14, y: 16, width: 110, height: 18)
        ocrLevelLabel.font = NSFont.systemFont(ofSize: 12)
        ocrCard.addSubview(ocrLevelLabel)

        ocrLevelPopup.frame = NSRect(x: 130, y: 12, width: 210, height: 26)
        ocrLevelPopup.removeAllItems()
        for level in OCROptionsStore.selectableLevels {
            ocrLevelPopup.addItem(withTitle: OCROptionsStore.title(for: level))
        }
        let currentLevel = OCROptionsStore.load()
        if let index = OCROptionsStore.selectableLevels.firstIndex(of: currentLevel) {
            ocrLevelPopup.selectItem(at: index)
        }
        ocrLevelPopup.target = self
        ocrLevelPopup.action = #selector(ocrLevelChanged)
        ocrCard.addSubview(ocrLevelPopup)

        // ============ 3) 截图暂存（最多保存 1–30 张） ============
        let shelfCard = placeCard(title: L10n.t("截图暂存", "Screenshot Shelf"), height: 100)

        let shelfLabel = NSTextField(labelWithString: L10n.t("最多保存", "Keep at most"))
        shelfLabel.frame = NSRect(x: 14, y: 36, width: 100, height: 18)
        shelfLabel.font = NSFont.systemFont(ofSize: 12)
        shelfCard.addSubview(shelfLabel)

        shelfMaxPopup.frame = NSRect(x: 130, y: 32, width: 150, height: 26)
        shelfMaxPopup.removeAllItems()
        for count in ShelfStore.minMaxCount...ShelfStore.maxMaxCount {
            shelfMaxPopup.addItem(withTitle: L10n.t("\(count) 张", "\(count) images"))
        }
        let currentMax = ShelfStore.loadMaxCount()
        shelfMaxPopup.selectItem(at: currentMax - ShelfStore.minMaxCount)
        shelfMaxPopup.target = self
        shelfMaxPopup.action = #selector(shelfMaxChanged)
        shelfCard.addSubview(shelfMaxPopup)

        let shelfHint = NSTextField(labelWithString: L10n.t("每次截图成功自动存入，最新在前，超出丢最旧；快捷键贴图默认贴最新一张。", "Every successful capture is shelved automatically, newest first; the oldest is dropped past the limit. The pin shortcut pins the newest one."))
        shelfHint.frame = NSRect(x: 14, y: 10, width: cardWidth - 28, height: 16)
        shelfHint.font = NSFont.systemFont(ofSize: 11)
        shelfHint.textColor = .secondaryLabelColor
        shelfCard.addSubview(shelfHint)

        // ============ 4) 工具样式：颜色 / 大小 两个小区 ============
        let styleCard = placeCard(title: L10n.t("工具样式", "Tool Styles"), height: 190)

        let colorLabel = NSTextField(labelWithString: L10n.t("颜色", "Color"))
        colorLabel.frame = NSRect(x: 14, y: 132, width: 60, height: 18)
        colorLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        styleCard.addSubview(colorLabel)

        let colorHint = NSTextField(labelWithString: L10n.t("每个工具的颜色在截图工具栏点选，自动记住（下次启动仍生效）。", "Pick each tool's color in the capture toolbar; it is remembered across launches."))
        colorHint.frame = NSRect(x: 14, y: 112, width: cardWidth - 28, height: 16)
        colorHint.font = NSFont.systemFont(ofSize: 11)
        colorHint.textColor = .secondaryLabelColor
        styleCard.addSubview(colorHint)

        let sizeLabel = NSTextField(labelWithString: L10n.t("大小", "Size"))
        sizeLabel.frame = NSRect(x: 14, y: 82, width: 60, height: 18)
        sizeLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        styleCard.addSubview(sizeLabel)

        let sizeHint = NSTextField(labelWithString: L10n.t("线宽 / 字号 / 马赛克格子大小同样自动记住，在工具属性区拖滑块调整。", "Line width / font size / mosaic block size are remembered too; adjust with the slider in the tool options."))
        sizeHint.frame = NSRect(x: 14, y: 62, width: cardWidth - 28, height: 16)
        sizeHint.font = NSFont.systemFont(ofSize: 11)
        sizeHint.textColor = .secondaryLabelColor
        styleCard.addSubview(sizeHint)

        let styleResetButton = NSButton(title: L10n.t("恢复默认工具样式", "Reset tool styles"), target: self, action: #selector(resetToolStyles))
        styleResetButton.bezelStyle = .rounded
        styleResetButton.frame = NSRect(x: 14, y: 16, width: 150, height: 28)
        styleCard.addSubview(styleResetButton)
        self.styleResetButton = styleResetButton
    }

    // MARK: - 动作

    @objc private func statusBarVisibilityChanged() {
        StatusBarVisibility.showsIcon = (statusBarCheckbox.state == .on)
    }

    @objc private func ocrLevelChanged() {
        let index = ocrLevelPopup.indexOfSelectedItem
        guard OCROptionsStore.selectableLevels.indices.contains(index) else { return }
        OCROptionsStore.save(OCROptionsStore.selectableLevels[index])
    }

    @objc private func shelfMaxChanged() {
        let index = shelfMaxPopup.indexOfSelectedItem
        let count = ShelfStore.minMaxCount + index
        guard count >= ShelfStore.minMaxCount, count <= ShelfStore.maxMaxCount else { return }
        ShelfStore.saveMaxCount(count)
    }

    @objc private func resetPinToDefault() {
        pinRecorder.cancelRecording()
        let config = HotKeyConfig.pinDefaultValue
        pinRecorder.config = config
        onPinConfigChange(config)
    }

    @objc private func resetCaptureToDefault() {
        captureRecorder.cancelRecording()
        let config = HotKeyConfig.defaultValue
        captureRecorder.config = config
        onCaptureConfigChange(config)
    }

    @objc private func resetRecordingToDefault() {
        recordingRecorder.cancelRecording()
        let config = HotKeyConfig.recordingDefaultValue
        recordingRecorder.config = config
        onRecordingConfigChange(config)
    }

    /// 恢复默认工具样式：清掉持久化并重置当前遮罩（经 AppDelegate 接线）；按钮短暂变「已恢复默认」
    @objc private func resetToolStyles() {
        onResetToolStyles()
        guard let button = styleResetButton else { return }
        button.title = L10n.t("已恢复默认", "Restored")
        button.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak button] in
            button?.title = L10n.t("恢复默认工具样式", "Reset tool styles")
            button?.isEnabled = true
        }
    }

    /// 切换语言：写入设置（发通知刷菜单）→ 重建设置窗口文案
    @objc private func languageChanged() {
        let index = languagePopup.indexOfSelectedItem
        guard AppLanguage.allCases.indices.contains(index) else { return }
        L10n.language = AppLanguage.allCases[index]
        rebuildForLanguage()
    }

    func windowWillClose(_ notification: Notification) {
        captureRecorder.cancelRecording()
        recordingRecorder.cancelRecording()
        pinRecorder.cancelRecording()
    }
}
