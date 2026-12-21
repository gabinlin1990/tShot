import Cocoa

/// 录制中的选区边框：整个录制过程中悬浮在录屏区四周，让用户一直看得见正在录的范围。
/// - 点击穿透（ignoresMouseEvents），不挡下面的 App 操作
/// - 自家 App 的窗口，ScreenCaptureKitStream 按 bundle 排除，不会录进视频里
final class RecordingFramePanel {
    private let panel: NSPanel
    private let frameView: FrameView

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

    /// 贴着录屏区（全局屏幕坐标，Cocoa 左下原点）：边框线骑在选区边界上，向外多留 2pt
    func show(around screenRect: CGRect) {
        let frame = screenRect.insetBy(dx: -2, dy: -2)
        guard frame.width >= 4, frame.height >= 4 else { return }
        panel.setFrame(frame, display: true)
        frameView.needsDisplay = true
        panel.orderFrontRegardless()
    }

    /// 选区挪了/缩放了：跟着更新边框位置（录制中一般不变，供以后复用）
    func update(around screenRect: CGRect) {
        show(around: screenRect)
    }

    func close() {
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
