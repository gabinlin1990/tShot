import Cocoa

/// 录制控制条（无边框悬浮小面板）。
/// 两个状态：
/// - ready：选区选好后出现 ——「● 开始录制」+「✕」（也可以直接按回车开始）
/// - recording：录制中 —— 红点 + 计时 mm:ss +「■ 停止」
/// 它是自家 App 的窗口，录制时会被 ScreenCaptureKitStream 按 bundle 自动排除，不会录进去。
final class RecordingControlPanel {
    enum Mode {
        case ready
        case recording
    }

    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let panel: NSPanel
    private let controlView: ControlView
    private var timer: Timer?
    private var startedAt: Date?

    init() {
        controlView = ControlView(frame: NSRect(x: 0, y: 0, width: 176, height: 36))
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 176, height: 36),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = controlView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // 选区遮罩是 screenSaver 层级 → 控制条比它再高一档，选区时也能点
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true

        controlView.onStart = { [weak self] in self?.onStart?() }
        controlView.onStop = { [weak self] in self?.onStop?() }
        controlView.onCancel = { [weak self] in self?.onCancel?() }
    }

    /// 就绪态：贴在选区下方 8pt（放不下放上方），水平对齐选区并夹在屏幕可见范围内
    func showReady(near screenRect: CGRect, in screen: NSScreen) {
        stopTimer()
        controlView.mode = .ready
        controlView.elapsedText = ""
        controlView.needsDisplay = true
        if panel.frame.size != CGSize(width: 176, height: 36) {
            panel.setFrame(NSRect(origin: panel.frame.origin, size: CGSize(width: 176, height: 36)), display: true)
        }
        place(near: screenRect, in: screen)
        panel.orderFrontRegardless()
    }

    /// 录制中：红点 + 计时 + 停止
    func showRecording(startedAt: Date) {
        self.startedAt = startedAt
        controlView.mode = .recording
        updateElapsed()
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.updateElapsed()
        }
        panel.orderFrontRegardless()
    }

    func close() {
        stopTimer()
        startedAt = nil
        panel.orderOut(nil)
        panel.close()
    }

    private func updateElapsed() {
        guard let startedAt else { return }
        controlView.elapsedText = RecordingGeometry.formatElapsed(Date().timeIntervalSince(startedAt))
        controlView.needsDisplay = true
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func place(near screenRect: CGRect, in screen: NSScreen) {
        let size = panel.frame.size
        let visible = screen.visibleFrame
        var x = screenRect.minX
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        var y = screenRect.minY - 8 - size.height
        if y < visible.minY + 4 {
            y = screenRect.maxY + 8
        }
        if y + size.height > visible.maxY - 4 {
            y = visible.maxY - size.height - 4
        }
        panel.setFrameOrigin(CGPoint(x: x, y: y))
    }

    // MARK: - 内容视图

    private final class ControlView: NSView {
        var mode: Mode = .ready
        var elapsedText: String = ""
        var onStart: (() -> Void)?
        var onStop: (() -> Void)?
        var onCancel: (() -> Void)?

        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private var startRect: CGRect { CGRect(x: 8, y: 6, width: 122, height: 24) }
        private var stopRect: CGRect { CGRect(x: 108, y: 6, width: 60, height: 24) }
        private var cancelRect: CGRect { CGRect(x: 136, y: 6, width: 32, height: 24) }

        override func draw(_ dirtyRect: NSRect) {
            let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            NSColor(calibratedWhite: 0.12, alpha: 0.94).setFill()
            background.fill()
            NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
            background.lineWidth = 1
            background.stroke()

            switch mode {
            case .ready:
                drawReady()
            case .recording:
                drawRecording()
            }
        }

        private func drawReady() {
            // [● 开始录制]
            let button = NSBezierPath(roundedRect: startRect, xRadius: 6, yRadius: 6)
            NSColor(srgbRed: 0.90, green: 0.26, blue: 0.22, alpha: 1).setFill()
            button.fill()
            let dot = NSBezierPath(ovalIn: CGRect(x: startRect.minX + 9, y: startRect.midY - 4, width: 8, height: 8))
            NSColor.white.setFill()
            dot.fill()
            drawText("开始录制",
                     in: CGRect(x: startRect.minX + 24, y: startRect.minY, width: startRect.width - 28, height: startRect.height),
                     color: .white, size: 12, weight: .medium, align: .left)

            // [✕]
            let cancel = NSBezierPath(roundedRect: cancelRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: 0.14).setFill()
            cancel.fill()
            drawText("✕", in: cancelRect, color: NSColor(calibratedWhite: 1, alpha: 0.9), size: 12, weight: .medium)
        }

        private func drawRecording() {
            // 红点
            let dot = NSBezierPath(ovalIn: CGRect(x: 12, y: bounds.midY - 5, width: 10, height: 10))
            NSColor(srgbRed: 0.95, green: 0.23, blue: 0.19, alpha: 1).setFill()
            dot.fill()
            // 计时
            drawText(elapsedText,
                     in: CGRect(x: 28, y: 0, width: 74, height: bounds.height),
                     color: .white, size: 13, weight: .semibold, align: .left, monospaced: true)
            // [■ 停止]
            let stop = NSBezierPath(roundedRect: stopRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: 0.16).setFill()
            stop.fill()
            let square = NSBezierPath(rect: CGRect(x: stopRect.minX + 9, y: stopRect.midY - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            square.fill()
            drawText("停止",
                     in: CGRect(x: stopRect.minX + 24, y: stopRect.minY, width: stopRect.width - 26, height: stopRect.height),
                     color: .white, size: 12, weight: .medium, align: .left)
        }

        private func drawText(_ string: String, in rect: CGRect, color: NSColor, size: CGFloat,
                              weight: NSFont.Weight = .regular, align: NSTextAlignment = .center,
                              monospaced: Bool = false) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = align
            let font = monospaced
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
            let text = NSAttributedString(string: string, attributes: attributes)
            let height = text.size().height
            text.draw(in: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height))
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            switch mode {
            case .ready:
                if startRect.contains(point) {
                    onStart?()
                } else if cancelRect.contains(point) {
                    onCancel?()
                }
            case .recording:
                if stopRect.contains(point) {
                    onStop?()
                }
            }
        }
    }
}
