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

/// 「tShot 设置」窗口：截图快捷键 + 录屏快捷键（各自录制 + 恢复默认）+ 工具样式。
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
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 484),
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

    private func buildContent() {
        guard let content = window?.contentView else { return }

        // 最上：文字识别（OCR）精度 —— 存 UserDefaults，按 t / 点 OCR 按钮时生效
        let ocrTitle = NSTextField(labelWithString: "文字识别（OCR）精度")
        ocrTitle.frame = NSRect(x: 24, y: 450, width: 260, height: 20)
        ocrTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(ocrTitle)

        ocrLevelPopup.frame = NSRect(x: 24, y: 410, width: 190, height: 26)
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
        content.addSubview(ocrLevelPopup)

        let ocrHint = NSTextField(labelWithString: "也可在截图工具栏右键 OCR 按钮切换")
        ocrHint.frame = NSRect(x: 226, y: 414, width: 140, height: 18)
        ocrHint.font = NSFont.systemFont(ofSize: 10)
        ocrHint.textColor = .secondaryLabelColor
        content.addSubview(ocrHint)

        // 上：截图快捷键
        let captureTitle = NSTextField(labelWithString: "截图快捷键")
        captureTitle.frame = NSRect(x: 24, y: 378, width: 200, height: 20)
        captureTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(captureTitle)

        captureRecorder.frame = NSRect(x: 24, y: 340, width: 190, height: 30)
        content.addSubview(captureRecorder)

        let captureReset = NSButton(title: "恢复默认", target: self, action: #selector(resetCaptureToDefault))
        captureReset.bezelStyle = .rounded
        captureReset.frame = NSRect(x: 226, y: 341, width: 110, height: 28)
        content.addSubview(captureReset)

        // 录屏快捷键
        let recordingTitle = NSTextField(labelWithString: "录屏快捷键（选区录屏）")
        recordingTitle.frame = NSRect(x: 24, y: 306, width: 260, height: 20)
        recordingTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(recordingTitle)

        recordingRecorder.frame = NSRect(x: 24, y: 268, width: 190, height: 30)
        content.addSubview(recordingRecorder)

        let recordingReset = NSButton(title: "恢复默认", target: self, action: #selector(resetRecordingToDefault))
        recordingReset.bezelStyle = .rounded
        recordingReset.frame = NSRect(x: 226, y: 269, width: 110, height: 28)
        content.addSubview(recordingReset)

        let hintLabel = NSTextField(labelWithString: "点击上面的框后按下新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），按 Esc 取消录制。\n菜单栏「截图 / 录制屏幕」右侧显示的快捷键就是当前生效的快捷键。")
        hintLabel.frame = NSRect(x: 24, y: 226, width: 332, height: 36)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        content.addSubview(hintLabel)

        // 中：录屏选项（帧率 / 显示光标）——存 UserDefaults，下次录屏生效
        let optionsTitle = NSTextField(labelWithString: "录屏选项")
        optionsTitle.frame = NSRect(x: 24, y: 186, width: 200, height: 20)
        optionsTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(optionsTitle)

        let options = RecordingOptionsStore.load()

        let frameRateLabel = NSTextField(labelWithString: "帧率")
        frameRateLabel.frame = NSRect(x: 24, y: 145, width: 44, height: 18)
        frameRateLabel.font = NSFont.systemFont(ofSize: 12)
        content.addSubview(frameRateLabel)

        frameRatePopup.frame = NSRect(x: 72, y: 140, width: 104, height: 26)
        frameRatePopup.removeAllItems()
        for rate in RecordingOptionsStore.selectableFrameRates {
            frameRatePopup.addItem(withTitle: "\(rate) fps")
        }
        let currentRate = RecordingGeometry.normalizedFrameRate(options.frameRate)
        if let index = RecordingOptionsStore.selectableFrameRates.firstIndex(of: currentRate) {
            frameRatePopup.selectItem(at: index)
        }
        frameRatePopup.target = self
        frameRatePopup.action = #selector(frameRateChanged)
        content.addSubview(frameRatePopup)

        cursorCheckbox.frame = NSRect(x: 212, y: 141, width: 140, height: 24)
        cursorCheckbox.state = options.showsCursor ? .on : .off
        cursorCheckbox.target = self
        cursorCheckbox.action = #selector(cursorChanged)
        content.addSubview(cursorCheckbox)

        // 下：工具样式（各工具的颜色/线宽/字体存在 UserDefaults，下次启动仍生效）
        let styleTitleLabel = NSTextField(labelWithString: "工具样式")
        styleTitleLabel.frame = NSRect(x: 24, y: 104, width: 200, height: 20)
        styleTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(styleTitleLabel)

        let styleHintLabel = NSTextField(labelWithString: "工具的颜色 / 大小会记住，下次启动仍生效。")
        styleHintLabel.frame = NSRect(x: 24, y: 80, width: 332, height: 18)
        styleHintLabel.font = NSFont.systemFont(ofSize: 11)
        styleHintLabel.textColor = .secondaryLabelColor
        content.addSubview(styleHintLabel)

        let styleResetButton = NSButton(title: "恢复默认工具样式", target: self, action: #selector(resetToolStyles))
        styleResetButton.bezelStyle = .rounded
        styleResetButton.frame = NSRect(x: 24, y: 40, width: 150, height: 28)
        content.addSubview(styleResetButton)
        self.styleResetButton = styleResetButton
    }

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
