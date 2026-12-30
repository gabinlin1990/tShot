import Cocoa

/// 贴图悬停 / 选中时贴在图角上的小型悬浮控制面板（无边框子窗口，纯矢量自绘）。
/// 内容：缩放滑条 50%–200% + 50/100/200 快捷按钮 + 百分比读数；八向方向盘；旋转 90° / 翻转；
/// 选字模式开关；收起（变成小胶囊）/ 关闭。跟随深 / 浅 / 主题 PanelStyle。
/// 面板窗口不成为 key（点面板不会抢走贴图窗口的键盘焦点），点击时由控制器把贴图窗口设为 key。
final class PinControlPanel {
    struct State: Equatable {
        var percent: CGFloat
        var textSelectionOn: Bool
        var collapsed: Bool
    }

    enum SliderPhase { case began, changed, ended }

    // MARK: - 回调（控制器接线）

    var onZoomPreset: ((Int) -> Void)?
    var onZoomSlider: ((CGFloat, SliderPhase) -> Void)?
    var onRotateLeft: (() -> Void)?
    var onRotateRight: (() -> Void)?
    var onFlipHorizontal: (() -> Void)?
    var onFlipVertical: (() -> Void)?
    var onPadStep: ((PinPadDirection) -> Void)?
    var onToggleTextSelection: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onClose: (() -> Void)?
    var onGripDragBegan: (() -> Void)?
    var onGripDragDelta: ((CGPoint) -> Void)?
    /// 鼠标按下面板时让贴图窗口成为 key（之后方向键 / 快捷键可用）
    var onRequestKeyWindow: (() -> Void)?

    private let window: PinControlPanelWindow
    private let view: PinControlPanelView
    private(set) var state: State
    /// 是否正在拖滑条 / 按方向盘 / 拖拖动柄（控制器据此不自动隐藏面板）
    var isInteracting: Bool { view.isInteracting }

    init(state: State) {
        self.state = state
        let size = state.collapsed ? PinControlPanelLayout.collapsedSize : PinControlPanelLayout.size
        view = PinControlPanelView(frame: CGRect(origin: .zero, size: size))
        window = PinControlPanelWindow(contentRect: CGRect(origin: .zero, size: size))
        window.contentView = view
        view.state = state
        view.onZoomPreset = { [weak self] index in
            self?.onRequestKeyWindow?()
            self?.onZoomPreset?(index)
        }
        view.onZoomSlider = { [weak self] fraction, phase in
            if phase == .began || phase == .changed { self?.onRequestKeyWindow?() }
            self?.onZoomSlider?(fraction, phase)
        }
        view.onZoomAdjustBy = { [weak self] deltaPercent in
            guard let self else { return }
            let current = PinZoom.clampedPercent(self.state.percent)
            let target = PinZoom.clampedPercent(current + deltaPercent)
            self.onZoomSlider?(PinZoom.sliderFraction(forPercent: target), .changed)
        }
        view.onRotateLeft = { [weak self] in self?.onRequestKeyWindow?(); self?.onRotateLeft?() }
        view.onRotateRight = { [weak self] in self?.onRequestKeyWindow?(); self?.onRotateRight?() }
        view.onFlipHorizontal = { [weak self] in self?.onRequestKeyWindow?(); self?.onFlipHorizontal?() }
        view.onFlipVertical = { [weak self] in self?.onRequestKeyWindow?(); self?.onFlipVertical?() }
        view.onPadStep = { [weak self] direction in self?.onRequestKeyWindow?(); self?.onPadStep?(direction) }
        view.onToggleTextSelection = { [weak self] in self?.onRequestKeyWindow?(); self?.onToggleTextSelection?() }
        view.onToggleCollapse = { [weak self] in self?.onRequestKeyWindow?(); self?.onToggleCollapse?() }
        view.onClose = { [weak self] in self?.onClose?() }
        view.onGripDragBegan = { [weak self] in
            self?.onRequestKeyWindow?()
            self?.onGripDragBegan?()
        }
        view.onGripDragDelta = { [weak self] delta in self?.onGripDragDelta?(delta) }
        view.onRequestKeyWindow = { [weak self] in self?.onRequestKeyWindow?() }
    }

    /// 当前面板尺寸（展开 / 收起）
    var size: CGSize { state.collapsed ? PinControlPanelLayout.collapsedSize : PinControlPanelLayout.size }
    /// 面板窗口（挂为贴图窗口的 child window）
    var panelWindow: NSWindow { window }

    /// 显示（调用方先设置 frame 并 addChildWindow / orderFront）
    func show() {
        window.orderFrontRegardless()
        view.postAccessibilityLayoutChanged()
    }

    /// 隐藏（等下次悬停重新创建，不常驻）
    func hide() {
        window.orderOut(nil)
    }

    /// 关闭并释放（控制器在面板隐藏时可销毁本对象）
    func close() {
        view.stopRepeats()
        window.orderOut(nil)
        window.close()
    }

    /// 更新状态；尺寸变化（收起 / 展开）由控制器重新定位
    func update(_ newState: State) {
        guard newState != state else { return }
        let oldCollapsed = state.collapsed
        state = newState
        view.state = newState
        if oldCollapsed != newState.collapsed {
            let newSize = size
            var frame = window.frame
            frame.size = newSize
            window.setFrame(frame, display: true)
            view.frame = CGRect(origin: .zero, size: newSize)
            view.updateTrackingAreas()
            view.refreshToolTips()
            window.invalidateShadow()
        }
        view.needsDisplay = true
        view.postAccessibilityLayoutChanged()
    }
}

/// 悬浮控制面板窗口：无边框非激活子窗口，不成为 key（焦点始终留在贴图窗口上）
private final class PinControlPanelWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: PinPanel.panelLevel, ignoresCycle: true, hasShadow: true)
    }
}

/// 自绘内容视图：命中 / 悬停 / 滑条拖动 / 方向盘连续移动 / 拖动柄移动窗口 / 工具提示 / VoiceOver
private final class PinControlPanelView: NSView, NSViewToolTipOwner {
    var state = PinControlPanel.State(percent: 1, textSelectionOn: false, collapsed: false) {
        didSet {
            if oldValue.collapsed != state.collapsed {
                stopRepeats()
            }
            if oldValue.textSelectionOn != state.textSelectionOn || oldValue.collapsed != state.collapsed {
                refreshToolTips()
            }
            needsDisplay = true
        }
    }

    var onZoomPreset: ((Int) -> Void)?
    var onZoomSlider: ((CGFloat, PinControlPanel.SliderPhase) -> Void)?
    var onZoomAdjustBy: ((CGFloat) -> Void)?
    var onRotateLeft: (() -> Void)?
    var onRotateRight: (() -> Void)?
    var onFlipHorizontal: (() -> Void)?
    var onFlipVertical: (() -> Void)?
    var onPadStep: ((PinPadDirection) -> Void)?
    var onToggleTextSelection: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onClose: (() -> Void)?
    var onGripDragBegan: (() -> Void)?
    var onGripDragDelta: ((CGPoint) -> Void)?
    var onRequestKeyWindow: (() -> Void)?

    private var hoveredPoint: CGPoint?
    private var hoverTrackingArea: NSTrackingArea?
    private var sliderDragging = false
    private var lastSliderFraction: CGFloat = 0
    private var lastSliderEvent = Date.distantPast
    private var gripDragStart: CGPoint?
    private var pressedPad: PinPadDirection?
    private var padRepeatTimer: Timer?

    /// 正在交互（拖滑条 / 按方向 / 拖拖动柄）：控制器不自动隐藏面板
    var isInteracting: Bool {
        sliderDragging || pressedPad != nil || gripDragStart != nil
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshToolTips()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshToolTips()
        if let hoveredPoint, !bounds.contains(hoveredPoint) {
            self.hoveredPoint = nil
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    // MARK: - 工具提示

    func refreshToolTips() {
        removeAllToolTips()
        guard let window else { return }
        let entries = state.collapsed ? PinControlPanelLayout.collapsedItems() : PinControlPanelLayout.items()
        for entry in entries where entry.item != .grip && entry.item != .zoomReadout {
            addToolTip(entry.rect, owner: self, userData: nil)
        }
        _ = window
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let item = PinControlPanelLayout.hitTest(point, collapsed: state.collapsed) else { return "" }
        return AccessibilityLabels.pinControlHelp(item, collapsed: state.collapsed) ?? ""
    }

    // MARK: - 无障碍（VoiceOver）

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { AccessibilityLabels.pinControlPanel() }
    override func accessibilityHelp() -> String? { AccessibilityLabels.pinControlPanelHelp() }

    override func accessibilityChildren() -> [Any]? {
        let items = AccessibilityItems.pinControlPanelItems(collapsed: state.collapsed,
                                                           percent: state.percent,
                                                           textSelectionOn: state.textSelectionOn)
        return AccessibilityElementFactory.make(items, in: self) { [weak self] action, invocation in
            self?.perform(accessibilityAction: action, invocation: invocation)
        }
    }

    private func perform(accessibilityAction action: AccessibilityItem.Action,
                         invocation: AccessibilityItem.Invocation) {
        switch action {
        case .pin(let pinAction):
            switch pinAction {
            case .zoom50: onZoomPreset?(0)
            case .zoom100: onZoomPreset?(1)
            case .zoom200: onZoomPreset?(2)
            case .rotateLeft: onRotateLeft?()
            case .rotateRight: onRotateRight?()
            case .flipHorizontal: onFlipHorizontal?()
            case .flipVertical: onFlipVertical?()
            case .toggleTextSelection: onToggleTextSelection?()
            case .togglePanelCollapsed: onToggleCollapse?()
            case .close: onClose?()
            default: break
            }
        case .pinMove(let direction):
            onPadStep?(direction)
        case .pinZoomSlider:
            let step: CGFloat = invocation == .decrement ? -10 : 10
            onZoomAdjustBy?(step)
        default:
            break
        }
    }

    // MARK: - 鼠标

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if hoveredPoint != point {
            hoveredPoint = point
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let hoveredPoint {
            self.hoveredPoint = nil
            needsDisplay = true
            _ = hoveredPoint
        }
    }

    override func mouseDown(with event: NSEvent) {
        onRequestKeyWindow?()
        let point = convert(event.locationInWindow, from: nil)
        guard let item = PinControlPanelLayout.hitTest(point, collapsed: state.collapsed) else { return }
        hoveredPoint = point
        switch item {
        case .grip:
            gripDragStart = NSEvent.mouseLocation
            onGripDragBegan?()
        case .zoomSlider:
            sliderDragging = true
            let fraction = PinControlPanelLayout.sliderFraction(forX: point.x)
            lastSliderFraction = fraction
            lastSliderEvent = Date()
            onZoomSlider?(fraction, .began)
        case .pad(let direction):
            pressedPad = direction
            startPadRepeat(direction)
        case .zoomPreset(let index):
            onZoomPreset?(index)
        case .rotateLeft:
            onRotateLeft?()
        case .rotateRight:
            onRotateRight?()
        case .flipHorizontal:
            onFlipHorizontal?()
        case .flipVertical:
            onFlipVertical?()
        case .textSelection:
            onToggleTextSelection?()
        case .collapse:
            onToggleCollapse?()
        case .close:
            onClose?()
        case .zoomReadout:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoveredPoint = point
        if let start = gripDragStart {
            let now = NSEvent.mouseLocation
            onGripDragDelta?(CGPoint(x: now.x - start.x, y: now.y - start.y))
        } else if sliderDragging {
            let fraction = PinControlPanelLayout.sliderFraction(forX: point.x)
            lastSliderFraction = fraction
            // 拖动中节流到 ~60Hz（避免每个鼠标事件都 setFrame）
            let now = Date()
            if now.timeIntervalSince(lastSliderEvent) >= 1.0 / 60.0 {
                lastSliderEvent = now
                onZoomSlider?(fraction, .changed)
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if gripDragStart != nil {
            gripDragStart = nil
        }
        if sliderDragging {
            sliderDragging = false
            // 松手时补发最终位置（节流窗口内的最后一点别丢）
            onZoomSlider?(lastSliderFraction, .ended)
        }
        stopPadRepeat()
        needsDisplay = true
    }

    private func startPadRepeat(_ direction: PinPadDirection) {
        // 点按立即走 1 步；按住每 0.05s 连续走，系统按键重复手感
        onPadStep?(direction)
        stopPadRepeat()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let current = self.pressedPad else { return }
            self.onPadStep?(current)
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        padRepeatTimer = timer
    }

    private func stopPadRepeat() {
        padRepeatTimer?.invalidate()
        padRepeatTimer = nil
        pressedPad = nil
        needsDisplay = true
    }

    func stopRepeats() {
        stopPadRepeat()
        sliderDragging = false
        gripDragStart = nil
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        PanelStyle.fillPanel(in: bounds, cornerRadius: PinControlPanelLayout.cornerRadius, palette: palette)
        if state.collapsed {
            drawCollapsed(palette: palette)
        } else {
            drawExpanded(palette: palette)
        }
    }

    private func drawExpanded(palette: PanelStyle.Palette) {
        // 拖动柄（两列小点）
        if let grip = PinControlPanelLayout.rect(for: .grip) {
            let color = (isHovered(grip) ? palette.textPrimary : palette.textMuted)
            color.setFill()
            for col in 0..<2 {
                for row in 0..<3 {
                    let dot = CGRect(x: grip.minX + 1 + CGFloat(col) * 3.5,
                                     y: grip.midY - 5 + CGFloat(row) * 4, width: 2, height: 2)
                    NSBezierPath(ovalIn: dot).fill()
                }
            }
        }
        // 缩放快捷档位
        for index in 0..<PinZoom.presets.count {
            guard let rect = PinControlPanelLayout.rect(for: .zoomPreset(index)) else { continue }
            let current = PinZoom.matches(state.percent, preset: PinZoom.presets[index])
            let hovered = isHovered(rect)
            if current {
                PanelStyle.fillAccent(in: rect, cornerRadius: 6, palette: palette, hovered: hovered)
            } else {
                pillFill(hovered: hovered, palette: palette).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            }
            let text = PinZoom.percentText(forPercent: PinZoom.presets[index])
            drawText(text, in: rect, color: current ? palette.textOnActive : palette.textPrimary,
                     size: 10, weight: .semibold, monospaced: true)
        }
        // 滑条
        drawSlider(palette: palette)
        // 读数（实际百分比；超过 200% 显示真实值）
        if let readout = PinControlPanelLayout.rect(for: .zoomReadout) {
            drawText(PinZoom.percentText(forPercent: state.percent), in: readout,
                     color: palette.textPrimary, size: 11, weight: .semibold, align: .right, monospaced: true)
        }
        // 收起 / 展开
        if let rect = PinControlPanelLayout.rect(for: .collapse) {
            drawIconBackground(rect, palette: palette)
            drawChevron(in: rect, up: true, color: palette.textPrimary)
        }
        // 关闭
        if let rect = PinControlPanelLayout.rect(for: .close) {
            drawIconBackground(rect, palette: palette)
            drawClose(in: rect, color: palette.textPrimary)
        }
        // 方向盘
        drawPad(palette: palette)
        // 旋转 / 翻转
        for item in [PinControlPanelItem.rotateLeft, .rotateRight, .flipHorizontal, .flipVertical] {
            guard let rect = PinControlPanelLayout.rect(for: item) else { continue }
            drawIconBackground(rect, palette: palette)
            switch item {
            case .rotateLeft: drawRotate(in: rect, clockwise: false, color: palette.textPrimary)
            case .rotateRight: drawRotate(in: rect, clockwise: true, color: palette.textPrimary)
            case .flipHorizontal: drawFlip(in: rect, horizontal: true, color: palette.textPrimary)
            case .flipVertical: drawFlip(in: rect, horizontal: false, color: palette.textPrimary)
            default: break
            }
        }
        // 选字模式开关
        if let rect = PinControlPanelLayout.rect(for: .textSelection) {
            let on = state.textSelectionOn
            if on {
                PanelStyle.fillAccent(in: rect, cornerRadius: 8, palette: palette, hovered: isHovered(rect))
            } else {
                pillFill(hovered: isHovered(rect), palette: palette).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            }
            drawText(L10n.t("选字模式", "Live Text"), in: rect,
                     color: on ? palette.textOnActive : palette.textPrimary, size: 11, weight: .medium)
        }
        // 选字模式打开时：右侧提示「⌥ 拖动」
        if state.textSelectionOn {
            let hintRect = CGRect(x: 244, y: 8, width: 74, height: 54)
            drawText(L10n.t("⌥ 拖动移动", "⌥ drag to move"), in: hintRect,
                     color: palette.textMuted, size: 9.5, weight: .regular)
        }
    }

    private func drawCollapsed(palette: PanelStyle.Palette) {
        if let grip = PinControlPanelLayout.rect(for: .grip, collapsed: true) {
            let color = isHovered(grip) ? palette.textPrimary : palette.textMuted
            color.setFill()
            for row in 0..<3 {
                NSBezierPath(ovalIn: CGRect(x: grip.midX - 1, y: grip.midY - 5 + CGFloat(row) * 4,
                                            width: 2, height: 2)).fill()
            }
        }
        if let readout = PinControlPanelLayout.rect(for: .zoomReadout, collapsed: true) {
            drawText(PinZoom.percentText(forPercent: state.percent), in: readout,
                     color: palette.textPrimary, size: 10.5, weight: .semibold, align: .left, monospaced: true)
        }
        if let rect = PinControlPanelLayout.rect(for: .collapse, collapsed: true) {
            drawIconBackground(rect, palette: palette)
            drawChevron(in: rect, up: false, color: palette.textPrimary)
        }
        if let rect = PinControlPanelLayout.rect(for: .close, collapsed: true) {
            drawIconBackground(rect, palette: palette)
            drawClose(in: rect, color: palette.textPrimary)
        }
    }

    private func drawSlider(palette: PanelStyle.Palette) {
        let track = PinControlPanelLayout.sliderTrackRect()
        let fraction = PinZoom.sliderFraction(forPercent: state.percent)
        let knobX = PinControlPanelLayout.sliderX(forFraction: fraction)
        // 轨道
        let trackPath = NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2)
        palette.trackFillColor.setFill()
        trackPath.fill()
        // 活动段
        let active = CGRect(x: track.minX, y: track.minY, width: max(knobX - track.minX, 0), height: track.height)
        if active.width > 0 {
            palette.accentInkColor.setFill()
            NSBezierPath(roundedRect: active, xRadius: 2, yRadius: 2).fill()
        }
        // 圆钮
        let knobRect = CGRect(x: knobX - 5, y: track.midY - 5, width: 10, height: 10)
        let knob = NSBezierPath(ovalIn: knobRect)
        palette.accentInkColor.setFill()
        knob.fill()
        palette.fillColor.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
    }

    private func drawPad(palette: PanelStyle.Palette) {
        // 中心格小圆点
        let center = PinControlPanelLayout.padCellRect(col: 1, row: 1).insetBy(dx: 6, dy: 6)
        palette.textMuted.withAlphaComponent(0.55).setFill()
        NSBezierPath(ovalIn: center).fill()
        for direction in PinPadDirection.allCases {
            guard let rect = PinControlPanelLayout.rect(for: .pad(direction)) else { continue }
            if pressedPad == direction || isHovered(rect) {
                (pressedPad == direction ? palette.buttonHoverFillColor : palette.buttonFillColor).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            }
            drawPadArrow(in: rect, direction: direction,
                         color: pressedPad == direction ? palette.accentInkColor : palette.textPrimary)
        }
    }

    private func drawPadArrow(in rect: CGRect, direction: PinPadDirection, color: NSColor) {
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        switch direction {
        case .up: dy = 1
        case .upRight: dx = 1; dy = 1
        case .right: dx = 1
        case .downRight: dx = 1; dy = -1
        case .down: dy = -1
        case .downLeft: dx = -1; dy = -1
        case .left: dx = -1
        case .upLeft: dx = -1; dy = 1
        }
        let length: CGFloat = sqrt(dx * dx + dy * dy)
        let ux = dx / length
        let uy = dy / length
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let half: CGFloat = 3.6
        let path = NSBezierPath()
        path.move(to: CGPoint(x: c.x - ux * half, y: c.y - uy * half))
        path.line(to: CGPoint(x: c.x + ux * half, y: c.y + uy * half))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
        // 箭头小三角
        let tip = CGPoint(x: c.x + ux * half, y: c.y + uy * half)
        let base = CGPoint(x: tip.x - ux * 3.2, y: tip.y - uy * 3.2)
        let perp = CGPoint(x: -uy * 2.1, y: ux * 2.1)
        let head = NSBezierPath()
        head.move(to: tip)
        head.line(to: CGPoint(x: base.x + perp.x, y: base.y + perp.y))
        head.line(to: CGPoint(x: base.x - perp.x, y: base.y - perp.y))
        head.close()
        color.setFill()
        head.fill()
    }

    private func drawIconBackground(_ rect: CGRect, palette: PanelStyle.Palette) {
        guard isHovered(rect) else { return }
        palette.buttonHoverFillColor.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    private func drawChevron(in rect: CGRect, up: Bool, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let path = NSBezierPath()
        let s: CGFloat = up ? 1 : -1
        path.move(to: CGPoint(x: cx - 4, y: cy - 1.8 * s))
        path.line(to: CGPoint(x: cx, y: cy + 2.2 * s))
        path.line(to: CGPoint(x: cx + 4, y: cy - 1.8 * s))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    private func drawClose(in rect: CGRect, color: NSColor) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let d: CGFloat = 3.6
        let path = NSBezierPath()
        path.move(to: CGPoint(x: c.x - d, y: c.y - d))
        path.line(to: CGPoint(x: c.x + d, y: c.y + d))
        path.move(to: CGPoint(x: c.x - d, y: c.y + d))
        path.line(to: CGPoint(x: c.x + d, y: c.y - d))
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private func drawRotate(in rect: CGRect, clockwise: Bool, color: NSColor) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let radius: CGFloat = 5.2
        let path = NSBezierPath()
        // 画 ~260° 的圆弧（留开口给箭头）
        if clockwise {
            path.appendArc(withCenter: c, radius: radius, startAngle: 50, endAngle: -210, clockwise: true)
        } else {
            path.appendArc(withCenter: c, radius: radius, startAngle: 130, endAngle: 390, clockwise: false)
        }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
        // 箭头（在开口端）
        let angle: CGFloat = clockwise ? 50 : 130
        let rad = angle * .pi / 180
        let tip = CGPoint(x: c.x + cos(rad) * radius, y: c.y + sin(rad) * radius)
        let tangent = clockwise
            ? CGPoint(x: sin(rad), y: -cos(rad))
            : CGPoint(x: -sin(rad), y: cos(rad))
        let normal = CGPoint(x: cos(rad), y: sin(rad))
        let head = NSBezierPath()
        head.move(to: tip)
        head.line(to: CGPoint(x: tip.x - tangent.x * 3.4 + normal.x * 2.2,
                              y: tip.y - tangent.y * 3.4 + normal.y * 2.2))
        head.line(to: CGPoint(x: tip.x - tangent.x * 3.4 - normal.x * 2.2,
                              y: tip.y - tangent.y * 3.4 - normal.y * 2.2))
        head.close()
        color.setFill()
        head.fill()
    }

    private func drawFlip(in rect: CGRect, horizontal: Bool, color: NSColor) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        // 虚线轴
        let axis = NSBezierPath()
        if horizontal {
            axis.move(to: CGPoint(x: c.x, y: c.y - 5.5))
            axis.line(to: CGPoint(x: c.x, y: c.y + 5.5))
        } else {
            axis.move(to: CGPoint(x: c.x - 5.5, y: c.y))
            axis.line(to: CGPoint(x: c.x + 5.5, y: c.y))
        }
        axis.lineWidth = 1.2
        axis.setLineDash([2, 2], count: 2, phase: 0)
        axis.lineCapStyle = .round
        color.withAlphaComponent(0.75).setStroke()
        axis.stroke()
        // 两侧三角形（指向轴）
        let tri = NSBezierPath()
        if horizontal {
            tri.move(to: CGPoint(x: c.x - 1.6, y: c.y + 4.6))
            tri.line(to: CGPoint(x: c.x - 5.6, y: c.y))
            tri.line(to: CGPoint(x: c.x - 1.6, y: c.y - 4.6))
            tri.close()
            tri.move(to: CGPoint(x: c.x + 1.6, y: c.y + 4.6))
            tri.line(to: CGPoint(x: c.x + 5.6, y: c.y))
            tri.line(to: CGPoint(x: c.x + 1.6, y: c.y - 4.6))
            tri.close()
        } else {
            tri.move(to: CGPoint(x: c.x - 4.6, y: c.y + 1.6))
            tri.line(to: CGPoint(x: c.x, y: c.y + 5.6))
            tri.line(to: CGPoint(x: c.x + 4.6, y: c.y + 1.6))
            tri.close()
            tri.move(to: CGPoint(x: c.x - 4.6, y: c.y - 1.6))
            tri.line(to: CGPoint(x: c.x, y: c.y - 5.6))
            tri.line(to: CGPoint(x: c.x + 4.6, y: c.y - 1.6))
            tri.close()
        }
        color.setFill()
        tri.fill()
    }

    private func isHovered(_ rect: CGRect) -> Bool {
        guard let hoveredPoint else { return false }
        return rect.contains(hoveredPoint)
    }

    private func pillFill(hovered: Bool, palette: PanelStyle.Palette) -> NSColor {
        hovered ? palette.buttonHoverFillColor : palette.buttonFillColor
    }

    private func drawText(_ string: String, in rect: CGRect, color: NSColor, size: CGFloat,
                          weight: NSFont.Weight = .regular, align: NSTextAlignment = .center,
                          monospaced: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineBreakMode = .byTruncatingTail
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
        let drawRect: CGRect
        if align == .left {
            drawRect = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        } else if align == .right {
            drawRect = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        } else {
            drawRect = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        }
        text.draw(in: drawRect)
    }
}
