import Cocoa

/// 录制中的输入音量表：贴在录屏区旁边的小浮窗，12 段电平（绿 / 黄 / 红），点击穿透、不抢焦点。
/// 电平数据来自 `ScreenRecorder.onAudioLevel`（音频帧峰值）；平滑与段数换算在 `AudioLevelMeter`。
final class RecordingAudioMeterController {
    static let size = CGSize(width: 176, height: 30)

    private let region: CGRect
    private var panel: NSPanel?
    private var meterView: MeterView?
    private var timer: Timer?
    /// 最近一次收到的原始峰值（定时器按 30fps 取走并清 0，静音没回调时电平自然回落）
    private var pendingPeak: Float = 0
    private var smoothedLevel: Float = 0
    private var lastTick: Date?
    private(set) var isRunning = false

    init(around screenRect: CGRect) {
        region = screenRect
    }

    deinit {
        timer?.invalidate()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        presentPanel()
        pendingPeak = 0
        smoothedLevel = 0
        lastTick = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        meterView = nil
    }

    /// 喂一个音频帧峰值（任意线程调用；内部切主线程）
    func update(peakAmplitude: Float) {
        if Thread.isMainThread {
            pendingPeak = max(pendingPeak, peakAmplitude)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.pendingPeak = max(self?.pendingPeak ?? 0, peakAmplitude)
            }
        }
    }

    private func tick() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTick ?? now)
        lastTick = now
        let peak = pendingPeak
        pendingPeak = 0
        smoothedLevel = AudioLevelMeter.smoothed(previous: smoothedLevel,
                                                 peakAmplitude: peak,
                                                 elapsed: elapsed)
        meterView?.level = smoothedLevel
        meterView?.needsDisplay = true
    }

    // MARK: - 浮窗

    private func presentPanel() {
        let view = MeterView(frame: CGRect(origin: .zero, size: Self.size))
        let panel = FloatingPanel.make(contentRect: CGRect(origin: .zero, size: Self.size),
                                       ignoresMouseEvents: true,
                                       contentView: view)
        panel.setFrame(frameForPanel(), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.meterView = view
    }

    /// 贴在录屏区上方左对齐（下方留给实时标注工具条）；上方放不下改放下方；夹在屏幕可见范围内
    private func frameForPanel() -> CGRect {
        let size = Self.size
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(region) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? region
        var x = region.minX
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        var y = region.maxY + 8
        if y + size.height > visible.maxY - 4 {
            y = region.minY - 8 - size.height
        }
        if y < visible.minY + 4 {
            y = visible.minY + 4
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: - 绘制

    private final class MeterView: NSView {
        var level: Float = 0

        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            PanelStyle.fillPanel(in: bounds)
            let palette = PanelStyle.currentPalette

            // 左边小标签
            let label = NSAttributedString(string: L10n.t("音量", "Level"), attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: palette.textSecondary
            ])
            label.draw(at: CGPoint(x: 10, y: (bounds.height - label.size().height) / 2))

            // 12 段电平条
            let count = AudioLevelMeter.segmentCount
            let lit = AudioLevelMeter.litSegments(level: level)
            let left: CGFloat = 46
            let rightInset: CGFloat = 10
            let spacing: CGFloat = 3
            let barWidth = max(2, (bounds.width - left - rightInset - spacing * CGFloat(count - 1)) / CGFloat(count))
            let barHeight: CGFloat = 14
            let y = (bounds.height - barHeight) / 2
            for index in 0..<count {
                let rect = CGRect(x: left + CGFloat(index) * (barWidth + spacing), y: y, width: barWidth, height: barHeight)
                let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
                if index < lit {
                    if AudioLevelMeter.isWarningSegment(index) {
                        NSColor(srgbRed: 0.95, green: 0.36, blue: 0.28, alpha: 1).setFill()
                    } else {
                        NSColor(srgbRed: 0.30, green: 0.78, blue: 0.46, alpha: 1).setFill()
                    }
                } else {
                    palette.buttonFillColor.setFill()
                }
                path.fill()
            }
        }
    }
}
