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

    /// 倒计时期间常驻显示（不闪）：让用户在倒数时一直看得到要录的区域
    func showSteady(around screenRect: CGRect) {
        stopTimers()
        let frame = screenRect.insetBy(dx: -2, dy: -2)
        guard frame.width >= 4, frame.height >= 4 else { return }
        panel.setFrame(frame, display: true)
        frameView.needsDisplay = true
        panel.orderFrontRegardless()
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
            // VCR 式取景角标：不画整圈边框，只在四角各画一个带圆弧的「┌ ┐ └ ┘」
            let inset: CGFloat = 2
            let arm = min(22, min(bounds.width, bounds.height) / 3)
            let radius = min(10, arm / 2)
            let corners = cornerPaths(inset: inset, arm: arm, radius: radius)

            // 先垫一层半透明深色描边（浅背景上也能看清），再画 3px 红角标
            NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
            for path in corners {
                path.lineWidth = 5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
            NSColor(srgbRed: 0.95, green: 0.23, blue: 0.19, alpha: 1).setStroke()
            for path in corners {
                path.lineWidth = 3
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
        }

        /// 四个角的圆角折线路径（视图坐标，左下原点）
        private func cornerPaths(inset: CGFloat, arm: CGFloat, radius: CGFloat) -> [NSBezierPath] {
            let minX = bounds.minX + inset
            let maxX = bounds.maxX - inset
            let minY = bounds.minY + inset
            let maxY = bounds.maxY - inset

            func corner(_ points: (CGPoint, CGPoint, CGPoint, CGPoint), center: CGPoint,
                        startAngle: CGFloat, endAngle: CGFloat) -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: points.0)          // 臂端 → 圆角起点
                path.line(to: points.1)
                path.appendArc(withCenter: center, radius: radius,
                               startAngle: startAngle, endAngle: endAngle, clockwise: false)
                path.line(to: points.3)          // 圆角终点 → 另一臂端
                return path
            }

            // 左下角：竖臂上端 → (minX, minY+radius) → 绕圆心 (−90°→−180°?) → (minX+radius, minY) → 横臂右端
            let bottomLeft = corner(
                (CGPoint(x: minX, y: minY + arm), CGPoint(x: minX, y: minY + radius),
                 CGPoint(x: minX + radius, y: minY), CGPoint(x: minX + arm, y: minY)),
                center: CGPoint(x: minX + radius, y: minY + radius),
                startAngle: 180, endAngle: 270
            )
            // 右下角
            let bottomRight = corner(
                (CGPoint(x: maxX - arm, y: minY), CGPoint(x: maxX - radius, y: minY),
                 CGPoint(x: maxX, y: minY + radius), CGPoint(x: maxX, y: minY + arm)),
                center: CGPoint(x: maxX - radius, y: minY + radius),
                startAngle: 270, endAngle: 360
            )
            // 右上角
            let topRight = corner(
                (CGPoint(x: maxX, y: maxY - arm), CGPoint(x: maxX, y: maxY - radius),
                 CGPoint(x: maxX - radius, y: maxY), CGPoint(x: maxX - arm, y: maxY)),
                center: CGPoint(x: maxX - radius, y: maxY - radius),
                startAngle: 0, endAngle: 90
            )
            // 左上角
            let topLeft = corner(
                (CGPoint(x: minX + arm, y: maxY), CGPoint(x: minX + radius, y: maxY),
                 CGPoint(x: minX, y: maxY - radius), CGPoint(x: minX, y: maxY - arm)),
                center: CGPoint(x: minX + radius, y: maxY - radius),
                startAngle: 90, endAngle: 180
            )
            return [bottomLeft, bottomRight, topRight, topLeft]
        }
    }
}
