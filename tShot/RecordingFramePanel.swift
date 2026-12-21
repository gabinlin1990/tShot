import Cocoa

/// 录制中的选区边框：**不常驻**——开始录制时闪一下，之后每 5 秒闪一下（约 0.8 秒后自动隐去），
/// 让用户知道正在录哪块区域，其余时间页面上什么都不留。
/// - 点击穿透（ignoresMouseEvents），不挡下面的 App 操作
/// - 自家 App 的窗口，ScreenCaptureKitStream 按 bundle 排除，不会录进视频里
final class RecordingFramePanel {
    /// 闪烁间隔（秒）与每次停留时长（秒）
    static let flashInterval: TimeInterval = 5
    static let flashDuration: TimeInterval = 0.8

    private let panel: NSPanel
    private let frameView: FrameView
    private var flashTimer: Timer?
    private var hideTimer: Timer?

    init() {
        frameView = FrameView(frame: .zero)
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = frameView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
    }

    /// 开始闪烁：立刻闪一下，之后每 `flashInterval` 秒再闪一下（每次约 `flashDuration` 秒后隐去）
    /// `screenRect` 是录屏区（全局屏幕坐标，Cocoa 左下原点）
    func startFlashing(around screenRect: CGRect) {
        stopTimers()
        let frame = screenRect.insetBy(dx: -2, dy: -2)
        guard frame.width >= 4, frame.height >= 4 else { return }
        panel.setFrame(frame, display: true)
        frameView.needsDisplay = true
        showFlash()

        let timer = Timer.scheduledTimer(withTimeInterval: Self.flashInterval, repeats: true) { [weak self] _ in
            self?.showFlash()
        }
        flashTimer = timer
    }

    /// 显示一次边框，`flashDuration` 后自动收掉
    private func showFlash() {
        panel.orderFrontRegardless()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.flashDuration, repeats: false) { [weak self] _ in
            self?.panel.orderOut(nil)
        }
    }

    private func stopTimers() {
        flashTimer?.invalidate()
        flashTimer = nil
        hideTimer?.invalidate()
        hideTimer = nil
    }

    func close() {
        stopTimers()
        panel.orderOut(nil)
        panel.close()
    }

    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            // 最外 1px 半透明深色描边，浅背景上也能看清边界
            let outer = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            outer.lineWidth = 1
            NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
            outer.stroke()

            // 3px 红框：录屏区边界
            let border = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
            border.lineWidth = 3
            NSColor(srgbRed: 0.95, green: 0.23, blue: 0.19, alpha: 1).setStroke()
            border.stroke()
        }
    }
}
