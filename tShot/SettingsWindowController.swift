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

/// 「tShot 设置」窗口：全局截图快捷键（录制 + 恢复默认）+ 工具样式（恢复默认工具样式）。
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let recorder: HotKeyRecorderView
    private let onConfigChange: (HotKeyConfig) -> Void
    private let onResetToolStyles: () -> Void
    private var styleResetButton: NSButton?

    init(currentConfig: @escaping () -> HotKeyConfig,
         onRecordingStateChange: @escaping (Bool) -> Void,
         onConfigChange: @escaping (HotKeyConfig) -> Void,
         onResetToolStyles: @escaping () -> Void) {
        self.recorder = HotKeyRecorderView(config: currentConfig())
        self.onConfigChange = onConfigChange
        self.onResetToolStyles = onResetToolStyles

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 250),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "tShot 设置"
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        recorder.onRecordingStateChange = onRecordingStateChange
        recorder.onRecorded = { [weak self] config in
            self?.onConfigChange(config)
        }
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }

        // 上：全局截图快捷键
        let titleLabel = NSTextField(labelWithString: "全局截图快捷键")
        titleLabel.frame = NSRect(x: 24, y: 204, width: 200, height: 20)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(titleLabel)

        recorder.frame = NSRect(x: 24, y: 166, width: 190, height: 30)
        content.addSubview(recorder)

        let resetButton = NSButton(title: "恢复默认", target: self, action: #selector(resetToDefault))
        resetButton.bezelStyle = .rounded
        resetButton.frame = NSRect(x: 226, y: 167, width: 110, height: 28)
        content.addSubview(resetButton)

        let hintLabel = NSTextField(labelWithString: "点击上面的框后按下新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），按 Esc 取消录制。\n菜单栏「截图」右侧显示的快捷键就是当前生效的快捷键。")
        hintLabel.frame = NSRect(x: 24, y: 124, width: 332, height: 38)
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        content.addSubview(hintLabel)

        // 下：工具样式（各工具的颜色/线宽/字体存在 UserDefaults，下次启动仍生效）
        let styleTitleLabel = NSTextField(labelWithString: "工具样式")
        styleTitleLabel.frame = NSRect(x: 24, y: 86, width: 200, height: 20)
        styleTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        content.addSubview(styleTitleLabel)

        let styleHintLabel = NSTextField(labelWithString: "工具的颜色 / 大小会记住，下次启动仍生效。")
        styleHintLabel.frame = NSRect(x: 24, y: 62, width: 332, height: 18)
        styleHintLabel.font = NSFont.systemFont(ofSize: 11)
        styleHintLabel.textColor = .secondaryLabelColor
        content.addSubview(styleHintLabel)

        let styleResetButton = NSButton(title: "恢复默认工具样式", target: self, action: #selector(resetToolStyles))
        styleResetButton.bezelStyle = .rounded
        styleResetButton.frame = NSRect(x: 24, y: 24, width: 150, height: 28)
        content.addSubview(styleResetButton)
        self.styleResetButton = styleResetButton
    }

    @objc private func resetToDefault() {
        recorder.cancelRecording()
        let config = HotKeyConfig.defaultValue
        recorder.config = config
        onConfigChange(config)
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
        recorder.cancelRecording()
    }
}
