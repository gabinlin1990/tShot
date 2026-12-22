import Cocoa
import Carbon.HIToolbox

/// 录制控件提交新键位后的回调（弱引用，避免控制器 ↔ 视图循环持有）
protocol SelectionShortcutRecorderDelegate: AnyObject {
    func selectionShortcutRecorderWillBeginRecording(_ recorder: SelectionShortcutRecorderView)
    func selectionShortcutRecorderDidCommit(_ recorder: SelectionShortcutRecorderView)
}

/// 设置 → 标注页里的「选区快捷键」录制控件：
/// - 平时用圆角键帽展示当前键位（修饰键逐个拆开，如 ⇧ ⌘ Z）；
/// - 点击进入录制，用本地事件监听取键（不受遮罩是否聚焦影响）；Esc 取消；
/// - 与其它命令冲突 / 不支持的键：红边 + 提示并继续录制（原值不变）；
/// - 校验与持久化全部委托给 `SelectionShortcuts` 唯一事实源，这里只画界面。
final class SelectionShortcutRecorderView: NSView {
    let command: SelectionShortcuts.Command
    /// 录制成功后通知设置页（刷新重置按钮状态）
    weak var delegate: SelectionShortcutRecorderDelegate?

    private(set) var isRecording = false
    private(set) var rejectionText: String?
    private var eventMonitor: Any?

    init(command: SelectionShortcuts.Command) {
        self.command = command
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(L10n.t("点击后按下新快捷键，Esc 取消", "Click then press a new shortcut; Esc cancels"))
        refreshAccessibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 外部刷新（重置 / 语言切换后）
    func refreshAccessibility() {
        let key = SelectionShortcuts.displayString(for: command)
        setAccessibilityLabel(L10n.t("\(SelectionShortcuts.title(for: command))，快捷键 \(key)",
                                     "\(SelectionShortcuts.title(for: command)), shortcut \(key)"))
        setAccessibilityValue(key)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        let isRejected = rejectionText != nil
        if isRejected {
            NSColor.systemRed.withAlphaComponent(0.12).setFill()
        } else if isRecording {
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        } else {
            NSColor.controlBackgroundColor.setFill()
        }
        box.fill()
        if isRejected {
            NSColor.systemRed.setStroke()
        } else if isRecording {
            NSColor.controlAccentColor.setStroke()
        } else {
            NSColor.separatorColor.setStroke()
        }
        box.lineWidth = (isRejected || isRecording) ? 1.5 : 1
        box.stroke()

        if let rejectionText {
            drawTruncatedText(rejectionText,
                              font: .systemFont(ofSize: 10.5, weight: .medium),
                              color: .systemRed)
        } else if isRecording {
            drawTruncatedText(L10n.t("按下新快捷键…", "Press new shortcut…"),
                              font: .systemFont(ofSize: 11, weight: .medium),
                              color: .controlAccentColor)
        } else {
            drawKeycaps(SelectionShortcuts.keycaps(for: command))
        }
    }

    // MARK: - 键帽绘制

    private func drawKeycaps(_ labels: [String]) {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let height: CGFloat = 20
        let spacing: CGFloat = 4
        let horizontalPadding: CGFloat = 6
        let minWidth: CGFloat = 22
        let top = bounds.midY - height / 2
        var x: CGFloat = bounds.minX + 6

        for label in labels {
            let size = (label as NSString).size(withAttributes: attributes)
            let width = max(size.width + horizontalPadding * 2, minWidth)
            guard x + width <= bounds.maxX - 4 else { break }
            let rect = CGRect(x: x, y: top, width: width, height: height)
            let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            (label as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2,
                                                 y: rect.midY - size.height / 2),
                                     withAttributes: attributes)
            x += width + spacing
        }
    }

    private func drawTruncatedText(_ text: String, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
        let size = attributed.size()
        let width = min(size.width, bounds.width - 12)
        let rect = CGRect(x: bounds.midX - width / 2,
                          y: bounds.midY - size.height / 2,
                          width: width, height: size.height)
        attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: - 录制

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginRecording()
    }

    /// 外部取消录制（切页 / 关窗 / 切语言时）
    func cancelRecording() {
        endRecording()
    }

    private func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        rejectionText = nil
        needsDisplay = true
        delegate?.selectionShortcutRecorderWillBeginRecording(self)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.handleRecording(event)
            return nil   // 吞掉这次按键，避免触发其它快捷键
        }
    }

    private func handleRecording(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {          // Esc：取消录制
            endRecording()
            return
        }
        guard let candidate = SelectionShortcuts.Binding.from(event: event) else {
            rejectionText = L10n.t("不支持的按键", "Unsupported key")
            NSSound.beep()
            needsDisplay = true
            return
        }
        switch SelectionShortcuts.update(candidate, for: command) {
        case .updated:
            endRecording()
            refreshAccessibility()
            AccessibilityAnnouncement.post(
                L10n.t("\(SelectionShortcuts.title(for: command)) 已设为 \(candidate.displayString)",
                       "\(SelectionShortcuts.title(for: command)) set to \(candidate.displayString)"))
            delegate?.selectionShortcutRecorderDidCommit(self)
        case .conflict(let other):
            rejectionText = L10n.t("与「\(SelectionShortcuts.title(for: other))」冲突",
                                   "Conflicts with \(SelectionShortcuts.title(for: other))")
            NSSound.beep()
            needsDisplay = true
        case .unsupportedKey:
            rejectionText = L10n.t("不支持的按键", "Unsupported key")
            NSSound.beep()
            needsDisplay = true
        }
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        rejectionText = nil
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        needsDisplay = true
    }
}
