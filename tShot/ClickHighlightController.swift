import Cocoa

/// 录制时的鼠标点击光圈：在录屏区上叠一层「点击穿透」的 overlay，点到哪里就在哪里画一个短暂扩散的圆。
/// - **不录进视频**：overlay 是自家 App 的窗口，`ScreenCaptureKitStream` 按 bundle 把自家窗口排除掉了
/// - **不干扰操作**：`ignoresMouseEvents = true`，鼠标点击 / 滚轮照常传给下面的 App；非激活面板，不抢焦点
/// - **点击来源**：全局 `NSEvent` 监听（鼠标按下事件不需要辅助功能权限）；
///   拿不到全局监听时退回「轮询 `NSEvent.pressedMouseButtons` + `mouseLocation`」——这条路同样不需要任何权限
/// - 只有出现光圈时才跑 60fps 动画定时器，没点击时零开销
final class ClickHighlightController {
    /// 光圈扩散时长（秒）
    static let duration: TimeInterval = 0.45
    /// 光圈起始 / 结束半径（点）
    static let startRadius: CGFloat = 6
    static let endRadius: CGFloat = 26

    /// 录屏区（全局屏幕坐标，左下原点）
    private let region: CGRect
    private var panel: NSPanel?
    private var rippleView: RippleView?
    private var globalMonitor: Any?
    private var pollTimer: Timer?
    private var animationTimer: Timer?
    /// 上一次轮询到的鼠标按键状态（只在轮询兜底时用）
    private var lastPressedButtons = 0

    init(around screenRect: CGRect) {
        region = screenRect.insetBy(dx: -2, dy: -2)
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        pollTimer?.invalidate()
        animationTimer?.invalidate()
    }

    func start() {
        guard region.width >= 8, region.height >= 8 else { return }
        presentPanel()
        startMonitoring()
    }

    func stop() {
        animationTimer?.invalidate()
        animationTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        rippleView?.ripples.removeAll()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        rippleView = nil
    }

    // MARK: - overlay

    private func presentPanel() {
        let view = RippleView(frame: CGRect(origin: .zero, size: region.size))
        let panel = NSPanel(contentRect: region, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.setFrame(region, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.rippleView = view
    }

    // MARK: - 点击监听

    private func startMonitoring() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            // 全局监听里 event.locationInWindow 没意义，统一取鼠标的全局屏幕坐标
            self?.addRipple(at: NSEvent.mouseLocation)
        }) {
            globalMonitor = monitor
        } else {
            startPolling()
        }
    }

    /// 兜底：全局监听拿不到时（例如没给输入监控权限的环境）用轮询发现「按下」这个动作
    private func startPolling() {
        lastPressedButtons = NSEvent.pressedMouseButtons
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let pressed = NSEvent.pressedMouseButtons
            if pressed != 0, self.lastPressedButtons == 0 {
                self.addRipple(at: NSEvent.mouseLocation)
            }
            self.lastPressedButtons = pressed
        }
        pollTimer = timer
    }

    /// 在全局坐标 `point` 处放一个光圈（只保留落在录屏区里的）
    private func addRipple(at point: CGPoint) {
        guard region.contains(point), let view = rippleView else { return }
        view.ripples.append(Ripple(point: CGPoint(x: point.x - region.minX, y: point.y - region.minY),
                                   bornAt: Date()))
        startAnimationIfNeeded()
    }

    private func startAnimationIfNeeded() {
        guard animationTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        animationTimer = timer
    }

    private func tick() {
        guard let view = rippleView else {
            stopAnimation()
            return
        }
        let now = Date()
        view.ripples.removeAll { now.timeIntervalSince($0.bornAt) >= Self.duration }
        view.needsDisplay = true
        if view.ripples.isEmpty { stopAnimation() }
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    // MARK: - 光圈视图

    struct Ripple {
        /// 视图坐标（左下原点）
        var point: CGPoint
        var bornAt: Date
    }

    private final class RippleView: NSView {
        var ripples: [Ripple] = []

        override var isOpaque: Bool { false }
        /// 完全不参与命中测试，绝不挡住下面的 App
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            let now = Date()
            for ripple in ripples {
                let age = now.timeIntervalSince(ripple.bornAt)
                guard age >= 0, age < ClickHighlightController.duration else { continue }
                let radius = RecordingGeometry.rippleRadius(
                    age: age, duration: ClickHighlightController.duration,
                    startRadius: ClickHighlightController.startRadius,
                    endRadius: ClickHighlightController.endRadius
                )
                let alpha = RecordingGeometry.rippleAlpha(age: age, duration: ClickHighlightController.duration)
                let circle = CGRect(x: ripple.point.x - radius, y: ripple.point.y - radius,
                                    width: radius * 2, height: radius * 2)

                // 淡色填充 + 一圈更实的描边，深浅背景上都看得清
                NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: alpha * 0.28).setFill()
                NSBezierPath(ovalIn: circle).fill()
                NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: alpha).setStroke()
                let ring = NSBezierPath(ovalIn: circle)
                ring.lineWidth = 2
                ring.stroke()
            }
        }
    }
}
