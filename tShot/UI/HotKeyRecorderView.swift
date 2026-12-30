import Cocoa

/// 快捷键录制框：点击后进入录制状态，按下新组合键即生效；Esc 取消。
/// 录制期间用本地事件监听取键（连 ⌘ 组合也能接管，不会触发菜单快捷键）。
/// 全局同一时刻只允许一个录制框在录制（`HotKeyRecordingArbiter`）：点开新录制框会先把旧的取消掉。
/// 与别的槽位冲突时：红边 + 红字提示，**拒绝保存**并继续录制（原值不变，可按 Esc 退出）。
final class HotKeyRecorderView: NSView, HotKeyRecordingCancellable {
    var config: HotKeyConfig {
        didSet { needsDisplay = true }
    }

    /// 开始/结束录制（外部据此临时停用/恢复全局热键）
    var onRecordingStateChange: ((Bool) -> Void)?
    /// 录到合规的新快捷键。返回 nil = 已生效；返回文案 = 全局注册失败（如被别的 App 占用），
    /// 录制框回滚为原快捷键并红字提示。
    var onRecorded: ((HotKeyConfig) -> String?)?
    /// 录制到新组合后的校验：返回错误文案 = 拒绝保存（冲突），nil = 接受
    var onValidate: ((HotKeyConfig) -> String?)?

    private(set) var isRecording = false
    /// 提示文案（非 nil 时框显示红边 + 红字）：冲突拒绝 / 注册失败
    private(set) var rejectionText: String?
    /// 方案级冲突提示（设置页「快捷键方案」体检后逐行标红：系统保留 / 可能被占用 / 方案内重复）；
    /// 与 rejectionText 同样画红边红字，但不打断当前值、录制开始会自动让位
    private(set) var conflictText: String?
    private var eventMonitor: Any?

    init(config: HotKeyConfig) {
        self.config = config
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 成为 / 失去第一响应者时重画（外部聚焦，如「去改键」后，框要能看出焦点在这）
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: isRecording ? .arrow : .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        // 录制中只认 rejectionText（录制提示优先）；录完 / 未录制时冲突红框继续显示
        let notice: String? = isRecording ? rejectionText : (rejectionText ?? conflictText)
        let isRejected = notice != nil
        let isFocused = window?.firstResponder === self
        if isRejected {
            NSColor.systemRed.withAlphaComponent(0.16).setFill()
        } else if isRecording || isFocused {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        } else {
            NSColor.controlBackgroundColor.setFill()
        }
        box.fill()
        if isRejected {
            NSColor.systemRed.setStroke()
        } else {
            (isRecording || isFocused ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        }
        box.lineWidth = (isRejected || isRecording || isFocused) ? 2 : 1
        box.stroke()

        let text: String
        if let notice {
            text = notice
        } else if isRecording {
            text = L10n.t("按下新快捷键…", "Press new shortcut…")
        } else {
            text = config.displayString
        }
        let color: NSColor = isRejected ? .systemRed : (isRecording ? .controlAccentColor : .labelColor)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: isRejected ? 11 : 13, weight: .medium),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginRecording()
    }

    /// 外部取消录制（窗口关闭/失焦/切页/被别的录制框顶替时）；顺带清掉上次的失败提示
    func cancelRecording() {
        let hadRejection = rejectionText != nil
        rejectionText = nil
        endRecording()
        if hadRejection { needsDisplay = true }
    }

    /// 外部把一次注册失败显示在框上（红边 + 红字），例如「恢复默认」时默认键位被别的 App 占用
    func showFailure(_ message: String) {
        rejectionText = message
        NSSound.beep()
        needsDisplay = true
    }

    /// 外部把方案级冲突标在框上（红边 + 红字，不响铃、不改当前值）；nil 清除
    func showConflict(_ message: String?) {
        let changed = conflictText != message
        conflictText = message
        toolTip = message
        if changed { needsDisplay = true }
    }

    private func beginRecording() {
        guard !isRecording else { return }
        // 全局唯一当前录制者：先把别的录制框取消掉（它会在 cancelRecording 里移除自己的 local monitor），
        // 保证同一时刻只有一个按键监听在吞事件
        HotKeyRecordingArbiter.shared.begin(self)
        isRecording = true
        rejectionText = nil
        window?.invalidateCursorRects(for: self)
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
            // 与别的槽位冲突：拒绝保存、红边提示，继续留在录制状态等用户换一个（原值不变）
            if let message = onValidate?(candidate) {
                rejectionText = message
                NSSound.beep()
                needsDisplay = true
                shake()
                return
            }
            rejectionText = nil
            let previous = config
            config = candidate
            endRecording()
            if let failure = onRecorded?(candidate) {
                // 全局注册失败（如被别的 App 占用）：回滚显示 + 红字提示，不静默
                config = previous
                rejectionText = failure
                NSSound.beep()
                needsDisplay = true
                shake()
            }
        } else {
            NSSound.beep()                // 没带 ⌘/⌥/⌃ 或不支持的键：提示重按
        }
    }

    /// 冲突时横向轻抖（±5pt / 0.28s；系统开启「减弱动态效果」时跳过）
    private func shake() {
        guard PanelStyle.effectiveDuration(0.28) > 0 else { return }
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, -5, 5, -4, 4, -2, 2, 0]
        animation.duration = 0.28
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(animation, forKey: "hotkeyConflictShake")
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        rejectionText = nil
        toolTip = conflictText
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        window?.invalidateCursorRects(for: self)
        HotKeyRecordingArbiter.shared.end(self)
        onRecordingStateChange?(false)
        needsDisplay = true
    }
}
