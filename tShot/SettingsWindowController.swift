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

        let text = isRecording ? "按下新快捷键…" : config.displayString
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

/// 「tShot 设置」窗口：按功能分区（快捷键 / 录屏 / 文字识别 / 工具样式），每区一张卡片。
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let captureRecorder: HotKeyRecorderView
    private let recordingRecorder: HotKeyRecorderView
    private let onCaptureConfigChange: (HotKeyConfig) -> Void
    private let onRecordingConfigChange: (HotKeyConfig) -> Void
    private let onResetToolStyles: () -> Void
    private var styleResetButton: NSButton?
    private let frameRatePopup = NSPopUpButton()
    private let cursorCheckbox = NSButton(checkboxWithTitle: "显示光标", target: nil, action: nil)
    private let ocrLevelPopup = NSPopUpButton()

    /// 窗口尺寸（内容坐标）：宽 420；高度按四张分区卡片累加
    static let windowSize = CGSize(width: 420, height: 596)
    private static let sideMargin: CGFloat = 20
    private static let cardGap: CGFloat = 14
    private static let topMargin: CGFloat = 18
    private static let bottomMargin: CGFloat = 18

    init(currentCaptureConfig: @escaping () -> HotKeyConfig,
         currentRecordingConfig: @escaping () -> HotKeyConfig,
         onRecordingStateChange: @escaping (Bool) -> Void,
         onCaptureConfigChange: @escaping (HotKeyConfig) -> Void,
         onRecordingConfigChange: @escaping (HotKeyConfig) -> Void,
         onResetToolStyles: @escaping () -> Void) {
        self.captureRecorder = HotKeyRecorderView(config: currentCaptureConfig())
        self.recordingRecorder = HotKeyRecorderView(config: currentRecordingConfig())
        self.onCaptureConfigChange = onCaptureConfigChange
        self.onRecordingConfigChange = onRecordingConfigChange
        self.onResetToolStyles = onResetToolStyles

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "tShot 设置"
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        for recorder in [captureRecorder, recordingRecorder] {
            recorder.onRecordingStateChange = onRecordingStateChange
        }
        captureRecorder.onRecorded = { [weak self] config in
            self?.onCaptureConfigChange(config)
        }
        recordingRecorder.onRecorded = { [weak self] config in
            self?.onRecordingConfigChange(config)
        }
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 搭建分区

    private func buildContent() {
        guard let content = window?.contentView else { return }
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

        // ============ 1) 快捷键 ============
        let hotkeyCard = placeCard(title: "快捷键", height: 168)
        let captureRowY: CGFloat = 98
        let recordingRowY: CGFloat = 58

        captureRecorder.frame = NSRect(x: 14, y: captureRowY, width: 190, height: 30)
        hotkeyCard.addSubview(captureRecorder)
        let captureReset = NSButton(title: "恢复默认", target: self, action: #selector(resetCaptureToDefault))
        captureReset.bezelStyle = .rounded
        captureReset.frame = NSRect(x: 220, y: captureRowY + 1, width: 110, height: 28)
        hotkeyCard.addSubview(captureReset)

        recordingRecorder.frame = NSRect(x: 14, y: recordingRowY, width: 190, height: 30)
        hotkeyCard.addSubview(recordingRecorder)
        let recordingReset = NSButton(title: "恢复默认", target: self, action: #selector(resetRecordingToDefault))
        recordingReset.bezelStyle = .rounded
        recordingReset.frame = NSRect(x: 220, y: recordingRowY + 1, width: 110, height: 28)
        hotkeyCard.addSubview(recordingReset)

        let hintLabel = NSTextField(labelWithString: "上：截图快捷键；下：录屏快捷键。点击框后按下新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），按 Esc 取消录制。")
        hintLabel.frame = NSRect(x: 14, y: 12, width: cardWidth - 28, height: 32)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byWordWrapping
        hotkeyCard.addSubview(hintLabel)

        // ============ 2) 录屏 ============
        let recordingCard = placeCard(title: "录屏", height: 80)
        let recordingOptions = RecordingOptionsStore.load()

        let frameRateLabel = NSTextField(labelWithString: "帧率")
        frameRateLabel.frame = NSRect(x: 14, y: 16, width: 44, height: 18)
        frameRateLabel.font = NSFont.systemFont(ofSize: 12)
        recordingCard.addSubview(frameRateLabel)

        frameRatePopup.frame = NSRect(x: 66, y: 12, width: 104, height: 26)
        frameRatePopup.removeAllItems()
        for rate in RecordingOptionsStore.selectableFrameRates {
            frameRatePopup.addItem(withTitle: "\(rate) fps")
        }
        let currentRate = RecordingGeometry.normalizedFrameRate(recordingOptions.frameRate)
        if let index = RecordingOptionsStore.selectableFrameRates.firstIndex(of: currentRate) {
            frameRatePopup.selectItem(at: index)
        }
        frameRatePopup.target = self
        frameRatePopup.action = #selector(frameRateChanged)
        recordingCard.addSubview(frameRatePopup)

        cursorCheckbox.frame = NSRect(x: 200, y: 13, width: 140, height: 24)
        cursorCheckbox.state = recordingOptions.showsCursor ? .on : .off
        cursorCheckbox.target = self
        cursorCheckbox.action = #selector(cursorChanged)
        recordingCard.addSubview(cursorCheckbox)

        // ============ 3) 文字识别（OCR） ============
        let ocrCard = placeCard(title: "文字识别（OCR）", height: 80)

        let ocrLevelLabel = NSTextField(labelWithString: "识别精度")
        ocrLevelLabel.frame = NSRect(x: 14, y: 16, width: 60, height: 18)
        ocrLevelLabel.font = NSFont.systemFont(ofSize: 12)
        ocrCard.addSubview(ocrLevelLabel)

        ocrLevelPopup.frame = NSRect(x: 82, y: 12, width: 190, height: 26)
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

        // ============ 4) 工具样式：颜色 / 大小 两个小区 ============
        let styleCard = placeCard(title: "工具样式", height: 190)

        let colorLabel = NSTextField(labelWithString: "颜色")
        colorLabel.frame = NSRect(x: 14, y: 132, width: 60, height: 18)
        colorLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        styleCard.addSubview(colorLabel)

        let colorHint = NSTextField(labelWithString: "每个工具的颜色在截图工具栏点选，自动记住（下次启动仍生效）。")
        colorHint.frame = NSRect(x: 14, y: 112, width: cardWidth - 28, height: 16)
        colorHint.font = NSFont.systemFont(ofSize: 11)
        colorHint.textColor = .secondaryLabelColor
        styleCard.addSubview(colorHint)

        let sizeLabel = NSTextField(labelWithString: "大小")
        sizeLabel.frame = NSRect(x: 14, y: 82, width: 60, height: 18)
        sizeLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        styleCard.addSubview(sizeLabel)

        let sizeHint = NSTextField(labelWithString: "线宽 / 字号 / 马赛克格子大小同样自动记住，在工具属性区拖滑块调整。")
        sizeHint.frame = NSRect(x: 14, y: 62, width: cardWidth - 28, height: 16)
        sizeHint.font = NSFont.systemFont(ofSize: 11)
        sizeHint.textColor = .secondaryLabelColor
        styleCard.addSubview(sizeHint)

        let styleResetButton = NSButton(title: "恢复默认工具样式", target: self, action: #selector(resetToolStyles))
        styleResetButton.bezelStyle = .rounded
        styleResetButton.frame = NSRect(x: 14, y: 16, width: 150, height: 28)
        styleCard.addSubview(styleResetButton)
        self.styleResetButton = styleResetButton
    }

    // MARK: - 动作

    @objc private func ocrLevelChanged() {
        let index = ocrLevelPopup.indexOfSelectedItem
        guard OCROptionsStore.selectableLevels.indices.contains(index) else { return }
        OCROptionsStore.save(OCROptionsStore.selectableLevels[index])
    }

    @objc private func frameRateChanged() {
        var options = RecordingOptionsStore.load()
        let index = frameRatePopup.indexOfSelectedItem
        guard RecordingOptionsStore.selectableFrameRates.indices.contains(index) else { return }
        options.frameRate = RecordingOptionsStore.selectableFrameRates[index]
        RecordingOptionsStore.save(options)
    }

    @objc private func cursorChanged() {
        var options = RecordingOptionsStore.load()
        options.showsCursor = (cursorCheckbox.state == .on)
        RecordingOptionsStore.save(options)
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
        button.title = "已恢复默认"
        button.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak button] in
            button?.title = "恢复默认工具样式"
            button?.isEnabled = true
        }
    }

    func windowWillClose(_ notification: Notification) {
        captureRecorder.cancelRecording()
        recordingRecorder.cancelRecording()
    }
}
