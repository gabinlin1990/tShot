import Cocoa

/// 贴图悬停 / 选中时贴在贴图右上角的紧凑悬浮胶囊条（无边框子窗口，纯矢量自绘）。
/// 默认只有一行：拖动柄 · − · 100% · + · ↻ · 选字 · ×。
/// - 点击百分比（读数按钮）弹出缩放弹层：50% / 100% / 200% 预设 + 50%–200% 滑条（松开即应用，拖拽实时更新）
/// - 点击拖动柄（不拖动）弹出折叠的八向移动盘（1 屏幕像素 / 次，按住连续；默认不出现）
/// - 旋转按钮左键右转 90°；右键 / ⌥ 点击弹出小菜单：向左旋转 / 向右旋转 / 水平翻转 / 垂直翻转
/// - 拖动柄按住可拖动整张贴图；选字开关默认关、记住上次；× 关闭
/// 跟随深 / 浅 / 主题 PanelStyle；不成为 key（点面板不会抢走贴图窗口的键盘焦点），
/// 点击时由控制器把贴图窗口设为 key。
final class PinControlPanel {
    struct State: Equatable {
        var percent: CGFloat
        var textSelectionOn: Bool
        var popover: PinControlPopover = .none
    }

    enum SliderPhase { case began, changed, ended }

    // MARK: - 回调（控制器接线）

    var onZoomPreset: ((Int) -> Void)?
    var onZoomSlider: ((CGFloat, SliderPhase) -> Void)?
    /// − / + 按钮与 VoiceOver 滑块增减：±1 档 = ±10%
    var onZoomStep: ((Int) -> Void)?
    /// 弹层开关：点百分比 / 拖动柄 / 弹层外空白
    var onTogglePopover: ((PinControlPopover) -> Void)?
    /// 旋转 / 翻转（点击旋转按钮 = .rotateRight；VoiceOver 动作也可直接指定其它操作）
    var onImageOperation: ((PinImageOperation) -> Void)?
    /// 旋转按钮右键 / ⌥ 点击：弹出旋转翻转小菜单
    var onShowRotateMenu: (() -> Void)?
    var onPadStep: ((PinPadDirection) -> Void)?
    var onToggleTextSelection: (() -> Void)?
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
        let size = PinControlPanelLayout.windowSize(for: state.popover)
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
        view.onZoomStep = { [weak self] delta in
            self?.onRequestKeyWindow?()
            self?.onZoomStep?(delta)
        }
        view.onTogglePopover = { [weak self] popover in self?.onTogglePopover?(popover) }
        view.onImageOperation = { [weak self] operation in
            self?.onRequestKeyWindow?()
            self?.onImageOperation?(operation)
        }
        view.onShowRotateMenu = { [weak self] in self?.onShowRotateMenu?() }
        view.onPadStep = { [weak self] direction in self?.onPadStep?(direction) }
        view.onToggleTextSelection = { [weak self] in self?.onRequestKeyWindow?(); self?.onToggleTextSelection?() }
        view.onClose = { [weak self] in self?.onClose?() }
        view.onGripDragBegan = { [weak self] in
            self?.onRequestKeyWindow?()
            self?.onGripDragBegan?()
        }
        view.onGripDragDelta = { [weak self] delta in self?.onGripDragDelta?(delta) }
        view.onRequestKeyWindow = { [weak self] in self?.onRequestKeyWindow?() }
    }

    /// 当前窗口尺寸（胶囊 + 当前弹层）
    var size: CGSize { PinControlPanelLayout.windowSize(for: state.popover) }
    /// 面板窗口（挂为贴图窗口的 child window）
    var panelWindow: NSWindow { window }

    /// 显示（调用方先设置 frame 并 addChildWindow / orderFront）；首次出现轻微淡入
    func show() {
        let firstShow = !window.isVisible
        window.orderFrontRegardless()
        if firstShow {
            PanelStyle.fadeIn(window)
        } else {
            window.alphaValue = 1
        }
        view.postAccessibilityLayoutChanged()
    }

    /// 隐藏（等下次悬停重新创建，不常驻）
    func hide() {
        window.orderOut(nil)
    }

    /// 关闭并释放（`animated` = 先淡出再关窗；控制器在指针离开 / 失焦时用它做自动淡出）
    func close(animated: Bool = false) {
        view.stopRepeats()
        guard animated else {
            window.orderOut(nil)
            window.close()
            return
        }
        PanelStyle.fadeOut(window) { [window] in
            window.orderOut(nil)
            window.close()
        }
    }

    /// 更新状态；弹层 / 尺寸变化时保持窗口右上角（胶囊位置）不动，由控制器重新定位
    func update(_ newState: State) {
        guard newState != state else { return }
        let oldSize = size
        state = newState
        view.state = newState
        if oldSize != size {
            let newSize = size
            let frame = window.frame
            let resized = CGRect(x: frame.maxX - newSize.width, y: frame.maxY - newSize.height,
                                 width: newSize.width, height: newSize.height)
            window.setFrame(resized, display: true)
            view.frame = CGRect(origin: .zero, size: newSize)
            view.updateTrackingAreas()
            view.refreshToolTips()
            window.invalidateShadow()
        }
        view.needsDisplay = true
        view.postAccessibilityLayoutChanged()
    }
}

/// 悬浮胶囊条窗口：无边框非激活子窗口，不成为 key（焦点始终留在贴图窗口上）
private final class PinControlPanelWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: PinPanel.panelLevel, ignoresCycle: true, hasShadow: true)
    }
}

/// 自绘内容视图：命中 / 悬停 / 滑条拖动 / 八向盘连续移动 / 拖动柄移动窗口 / 弹层 / 工具提示 / VoiceOver
private final class PinControlPanelView: NSView, NSViewToolTipOwner {
    var state = PinControlPanel.State(percent: 1, textSelectionOn: false, popover: .none) {
        didSet {
            if oldValue.popover != state.popover {
                stopRepeats()
            }
            if oldValue.textSelectionOn != state.textSelectionOn || oldValue.popover != state.popover {
                refreshToolTips()
            }
            needsDisplay = true
        }
    }

    var onZoomPreset: ((Int) -> Void)?
    var onZoomSlider: ((CGFloat, PinControlPanel.SliderPhase) -> Void)?
    var onZoomStep: ((Int) -> Void)?
    var onTogglePopover: ((PinControlPopover) -> Void)?
    var onImageOperation: ((PinImageOperation) -> Void)?
    var onShowRotateMenu: (() -> Void)?
    var onPadStep: ((PinPadDirection) -> Void)?
    var onToggleTextSelection: (() -> Void)?
    var onClose: (() -> Void)?
    var onGripDragBegan: (() -> Void)?
    var onGripDragDelta: ((CGPoint) -> Void)?
    var onRequestKeyWindow: (() -> Void)?

    private var hoveredPoint: CGPoint?
    private var hoverTrackingArea: NSTrackingArea?
    private var sliderDragging = false
    private var lastSliderFraction: CGFloat = 0
    private var lastSliderEvent = Date.distantPast
    /// 拖动柄按下起点（屏幕坐标）；`gripAnchor != nil` 表示已经越过阈值、进入拖动
    private var gripPressStart: CGPoint?
    private var gripAnchor: CGPoint?
    private var pressedPad: PinPadDirection?
    private var padRepeatTimer: Timer?

    /// 正在交互（拖滑条 / 按方向 / 按住拖动柄）：控制器不自动隐藏面板
    var isInteracting: Bool {
        sliderDragging || pressedPad != nil || gripPressStart != nil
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
        guard window != nil else { return }
        for entry in PinControlPanelLayout.entries(popover: state.popover) {
            addToolTip(entry.rect, owner: self, userData: nil)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let item = PinControlPanelLayout.hitTest(point, popover: state.popover) else { return "" }
        return AccessibilityLabels.pinControlHelp(item) ?? ""
    }

    // MARK: - 无障碍（VoiceOver）

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { AccessibilityLabels.pinControlPanel() }
    override func accessibilityHelp() -> String? { AccessibilityLabels.pinControlPanelHelp() }

    override func accessibilityChildren() -> [Any]? {
        let items = AccessibilityItems.pinControlPanelItems(popover: state.popover,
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
            case .zoomOut: onZoomStep?(-1)
            case .zoomIn: onZoomStep?(1)
            case .rotateLeft: onImageOperation?(.rotateLeft)
            case .rotateRight: onImageOperation?(.rotateRight)
            case .flipHorizontal: onImageOperation?(.flipHorizontal)
            case .flipVertical: onImageOperation?(.flipVertical)
            case .toggleTextSelection: onToggleTextSelection?()
            case .close: onClose?()
            default: break
            }
        case .pinPopover(let popover):
            let target: PinControlPopover = state.popover == popover ? .none : popover
            onTogglePopover?(target)
        case .pinMove(let direction):
            onPadStep?(direction)
        case .pinZoomSlider:
            onZoomStep?(invocation == .decrement ? -1 : 1)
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
        if hoveredPoint != nil {
            hoveredPoint = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        onRequestKeyWindow?()
        let point = convert(event.locationInWindow, from: nil)
        hoveredPoint = point
        guard let item = PinControlPanelLayout.hitTest(point, popover: state.popover) else {
            // 点弹层外空白：关闭弹层；弹层内部空白保持打开
            if state.popover != .none,
               !(PinControlPanelLayout.popoverRect(for: state.popover)?.contains(point) ?? false) {
                onTogglePopover?(.none)
            }
            needsDisplay = true
            return
        }
        switch item {
        case .grip:
            gripPressStart = NSEvent.mouseLocation
            gripAnchor = nil
        case .zoomOut:
            onZoomStep?(-1)
        case .zoomIn:
            onZoomStep?(1)
        case .zoomReadout:
            onTogglePopover?(PinControlPopover.afterToggling(state.popover, item: .zoomReadout))
        case .rotateRight:
            if event.modifierFlags.contains(.option) {
                onShowRotateMenu?()
            } else {
                onImageOperation?(.rotateRight)
            }
        case .textSelection:
            onToggleTextSelection?()
        case .close:
            onClose?()
        case .zoomPreset(let index):
            onZoomPreset?(index)
        case .zoomSlider:
            sliderDragging = true
            let local = PinControlPanelLayout.popoverLocalPoint(point, popover: .zoom)
            let fraction = PinControlPanelLayout.sliderFraction(forX: local.x)
            lastSliderFraction = fraction
            lastSliderEvent = Date()
            onZoomSlider?(fraction, .began)
        case .pad(let direction):
            pressedPad = direction
            startPadRepeat(direction)
        case .rotateLeft, .flipHorizontal, .flipVertical:
            break
        }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if PinControlPanelLayout.hitTest(point, popover: state.popover) == .rotateRight {
            onRequestKeyWindow?()
            onShowRotateMenu?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoveredPoint = point
        if let pressStart = gripPressStart {
            let now = NSEvent.mouseLocation
            if let anchor = gripAnchor {
                onGripDragDelta?(CGPoint(x: now.x - anchor.x, y: now.y - anchor.y))
            } else if hypot(now.x - pressStart.x, now.y - pressStart.y) >= 3 {
                // 越过 3pt 门槛才算拖动（否则松手当单击 → 开 / 关移动弹层）
                gripAnchor = now
                onGripDragBegan?()
            }
        } else if sliderDragging {
            let local = PinControlPanelLayout.popoverLocalPoint(point, popover: .zoom)
            let fraction = PinControlPanelLayout.sliderFraction(forX: local.x)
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
        if gripPressStart != nil {
            if gripAnchor == nil {
                // 单击拖动柄（没拖动）→ 开 / 关八向移动弹层
                onTogglePopover?(PinControlPopover.afterToggling(state.popover, item: .grip))
            }
            gripPressStart = nil
            gripAnchor = nil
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
        gripPressStart = nil
        gripAnchor = nil
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        let capsuleRect = PinControlPanelLayout.capsuleRect(for: state.popover)
        PanelStyle.fillPanel(in: capsuleRect, cornerRadius: PinControlPanelLayout.cornerRadius, palette: palette)
        if let popRect = PinControlPanelLayout.popoverRect(for: state.popover) {
            PanelStyle.fillPanel(in: popRect, cornerRadius: PinControlPanelLayout.popoverCornerRadius, palette: palette)
        }
        drawCapsule(palette: palette)
        switch state.popover {
        case .none: break
        case .zoom: drawZoomPopover(palette: palette)
        case .move: drawMovePopover(palette: palette)
        }
    }

    private func drawCapsule(palette: PanelStyle.Palette) {
        // 拖动柄（两列小点；悬停 / 移动弹层打开时高亮）
        if let grip = PinControlPanelLayout.rect(for: .grip, popover: state.popover) {
            let active = isHovered(grip) || state.popover == .move
            let color = active ? palette.textPrimary : palette.textMuted
            color.setFill()
            for col in 0..<2 {
                for row in 0..<3 {
                    let dot = CGRect(x: grip.midX - 2.4 + CGFloat(col) * 3.2,
                                     y: grip.midY - 5 + CGFloat(row) * 4,
                                     width: 1.8, height: 1.8)
                    NSBezierPath(ovalIn: dot).fill()
                }
            }
        }
        // − / +
        if let rect = PinControlPanelLayout.rect(for: .zoomOut, popover: state.popover) {
            drawIconBackground(rect, palette: palette)
            drawGlyphLine(in: rect, horizontal: true, palette: palette)
        }
        if let rect = PinControlPanelLayout.rect(for: .zoomIn, popover: state.popover) {
            drawIconBackground(rect, palette: palette)
            drawGlyphLine(in: rect, horizontal: true, palette: palette)
            drawGlyphLine(in: rect, horizontal: false, palette: palette)
        }
        // 百分比读数按钮（点击开 / 关缩放弹层；弹层打开时高亮）
        if let readout = PinControlPanelLayout.rect(for: .zoomReadout, popover: state.popover) {
            let hovered = isHovered(readout)
            let active = state.popover == .zoom
            if active {
                PanelStyle.fillAccent(in: readout, cornerRadius: 7, palette: palette, hovered: hovered)
            } else if hovered {
                palette.buttonHoverFillColor.setFill()
                NSBezierPath(roundedRect: readout, xRadius: 7, yRadius: 7).fill()
            }
            drawText(PinZoom.percentText(forPercent: state.percent), in: readout,
                     color: active ? palette.textOnActive : palette.textPrimary,
                     size: 11, weight: .semibold, monospaced: true)
        }
        // 旋转（左键右转 90°；右键 / ⌥ 点击弹菜单）
        if let rect = PinControlPanelLayout.rect(for: .rotateRight, popover: state.popover) {
            drawIconBackground(rect, palette: palette)
            drawRotate(in: rect, clockwise: true, color: palette.textPrimary)
        }
        // 选字模式开关
        if let rect = PinControlPanelLayout.rect(for: .textSelection, popover: state.popover) {
            let on = state.textSelectionOn
            if on {
                PanelStyle.fillAccent(in: rect, cornerRadius: 7, palette: palette, hovered: isHovered(rect))
            } else {
                pillFill(hovered: isHovered(rect), palette: palette).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            }
            drawText(L10n.t("选字", "Text"), in: rect,
                     color: on ? palette.textOnActive : palette.textPrimary, size: 10, weight: .medium)
        }
        // 关闭
        if let rect = PinControlPanelLayout.rect(for: .close, popover: state.popover) {
            drawIconBackground(rect, palette: palette)
            drawClose(in: rect, color: palette.textPrimary)
        }
    }

    private func drawZoomPopover(palette: PanelStyle.Palette) {
        let popRect = PinControlPanelLayout.popoverRect(for: .zoom) ?? .zero
        // 预设按钮 50% / 100% / 200%
        for index in 0..<PinZoom.presets.count {
            guard let rect = PinControlPanelLayout.rect(for: .zoomPreset(index), popover: .zoom) else { continue }
            let current = PinZoom.matches(state.percent, preset: PinZoom.presets[index])
            let hovered = isHovered(rect)
            if current {
                PanelStyle.fillAccent(in: rect, cornerRadius: 7, palette: palette, hovered: hovered)
            } else {
                pillFill(hovered: hovered, palette: palette).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            }
            let text = PinZoom.percentText(forPercent: PinZoom.presets[index])
            drawText(text, in: rect, color: current ? palette.textOnActive : palette.textPrimary,
                     size: 10.5, weight: .semibold, monospaced: true)
        }
        // 滑条
        let track = PinControlPanelLayout.sliderTrackRect().offsetBy(dx: popRect.minX, dy: popRect.minY)
        let fraction = PinZoom.sliderFraction(forPercent: state.percent)
        let knobX = PinControlPanelLayout.sliderX(forFraction: fraction) + popRect.minX
        let trackPath = NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2)
        palette.trackFillColor.setFill()
        trackPath.fill()
        let active = CGRect(x: track.minX, y: track.minY, width: max(knobX - track.minX, 0), height: track.height)
        if active.width > 0 {
            palette.accentInkColor.setFill()
            NSBezierPath(roundedRect: active, xRadius: 2, yRadius: 2).fill()
        }
        let knobRect = CGRect(x: knobX - 5, y: track.midY - 5, width: 10, height: 10)
        let knob = NSBezierPath(ovalIn: knobRect)
        palette.accentInkColor.setFill()
        knob.fill()
        palette.fillColor.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
    }

    private func drawMovePopover(palette: PanelStyle.Palette) {
        let popRect = PinControlPanelLayout.popoverRect(for: .move) ?? .zero
        // 中心格小圆点
        let center = PinControlPanelLayout.padCellRect(col: 1, row: 1)
            .offsetBy(dx: popRect.minX, dy: popRect.minY).insetBy(dx: 7, dy: 7)
        palette.textMuted.withAlphaComponent(0.55).setFill()
        NSBezierPath(ovalIn: center).fill()
        for direction in PinPadDirection.allCases {
            guard let rect = PinControlPanelLayout.rect(for: .pad(direction), popover: .move) else { continue }
            if pressedPad == direction || isHovered(rect) {
                (pressedPad == direction ? palette.buttonHoverFillColor : palette.buttonFillColor).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
            }
            drawPadArrow(in: rect, direction: direction,
                         color: pressedPad == direction ? palette.accentInkColor : palette.textPrimary)
        }
    }

    private func drawGlyphLine(in rect: CGRect, horizontal: Bool, palette: PanelStyle.Palette) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let half: CGFloat = 4
        let path = NSBezierPath()
        if horizontal {
            path.move(to: CGPoint(x: c.x - half, y: c.y))
            path.line(to: CGPoint(x: c.x + half, y: c.y))
        } else {
            path.move(to: CGPoint(x: c.x, y: c.y - half))
            path.line(to: CGPoint(x: c.x, y: c.y + half))
        }
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        palette.textPrimary.setStroke()
        path.stroke()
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
        let half: CGFloat = 4.2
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
        let base = CGPoint(x: tip.x - ux * 3.4, y: tip.y - uy * 3.4)
        let perp = CGPoint(x: -uy * 2.2, y: ux * 2.2)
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
        NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
    }

    private func drawClose(in rect: CGRect, color: NSColor) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let d: CGFloat = 3.4
        let path = NSBezierPath()
        path.move(to: CGPoint(x: c.x - d, y: c.y - d))
        path.line(to: CGPoint(x: c.x + d, y: c.y + d))
        path.move(to: CGPoint(x: c.x - d, y: c.y + d))
        path.line(to: CGPoint(x: c.x + d, y: c.y - d))
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private func drawRotate(in rect: CGRect, clockwise: Bool, color: NSColor) {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let radius: CGFloat = 5.0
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
        let drawRect = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        text.draw(in: drawRect)
    }
}
