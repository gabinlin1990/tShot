import Cocoa
import CoreGraphics

/// 录制中「实时标注」的绘制工具
enum RecordingAnnotationTool: Equatable, CaseIterable {
    /// 操作模式：标注层点击穿透，鼠标照常操作下面的 App
    case hand
    case arrow
    case rectangle
    case ellipse
    case brush

    var title: String {
        switch self {
        case .hand: return L10n.t("操作", "Move")
        case .arrow: return L10n.t("箭头", "Arrow")
        case .rectangle: return L10n.t("方框", "Box")
        case .ellipse: return L10n.t("椭圆", "Oval")
        case .brush: return L10n.t("画笔", "Pen")
        }
    }

    /// 是否需要拖拽画标注（false = 穿透）
    var draws: Bool { self != .hand }
}

/// 录制中实时标注控制器：
/// - 一块盖在录屏区上的标注画布（默认点击穿透，选了工具才接管鼠标拖拽绘制）
/// - 录屏区旁边的小工具条：操作 / 箭头 / 方框 / 椭圆 / 画笔 / 撤销 / 清空
/// 画下的标注写进 `RecordingOverlayState`，由 `RecordingCompositor` 烧进视频帧；
/// 画布本身是自家窗口（ScreenCaptureKit 按 bundle 排除），不会把预览残影录进去。
final class RecordingAnnotationController {
    static let toolbarSize = CGSize(width: 356, height: 34)

    private let region: CGRect
    private let overlay: RecordingOverlayState
    private var overlayWindow: NSPanel?
    private var canvas: AnnotationCanvasView?
    private var toolbarWindow: NSPanel?
    private var toolbarView: ToolbarView?
    private var tool: RecordingAnnotationTool = .hand
    private(set) var isRunning = false

    init(around screenRect: CGRect, overlay: RecordingOverlayState) {
        region = screenRect
        self.overlay = overlay
    }

    func start() {
        guard !isRunning, region.width >= 8, region.height >= 8 else { return }
        isRunning = true
        presentCanvas()
        presentToolbar()
        applyTool(.hand)
    }

    func stop() {
        isRunning = false
        overlayWindow?.orderOut(nil)
        overlayWindow?.close()
        overlayWindow = nil
        canvas = nil
        toolbarWindow?.orderOut(nil)
        toolbarWindow?.close()
        toolbarWindow = nil
        toolbarView = nil
    }

    // MARK: - 画布（录屏区大小）

    private func presentCanvas() {
        let view = AnnotationCanvasView(frame: CGRect(origin: .zero, size: region.size))
        view.annotationsProvider = { [weak self] in self?.overlay.annotationsSnapshot() ?? [] }
        view.onCommit = { [weak self] annotation in
            self?.overlay.addAnnotation(annotation)
            self?.refreshCanvas()
        }
        view.onCancelTool = { [weak self] in
            self?.applyTool(.hand)
        }
        let panel = FloatingPanel.make(contentRect: region,
                                       ignoresMouseEvents: true,
                                       hasShadow: false,
                                       contentView: view)
        panel.setFrame(region, display: true)
        panel.orderFrontRegardless()
        overlayWindow = panel
        canvas = view
    }

    // MARK: - 工具条

    private func presentToolbar() {
        let view = ToolbarView(frame: CGRect(origin: .zero, size: Self.toolbarSize))
        view.activeTool = tool
        view.onSelectTool = { [weak self] selected in
            guard let self else { return }
            if self.tool == selected, selected.draws {
                self.applyTool(.hand)   // 再点一次当前工具 → 回到操作（穿透）
            } else {
                self.applyTool(selected)
            }
        }
        view.onUndo = { [weak self] in
            self?.overlay.undoLastAnnotation()
            self?.refreshCanvas()
        }
        view.onClear = { [weak self] in
            self?.overlay.clearAnnotations()
            self?.refreshCanvas()
        }
        let panel = FloatingPanel.make(contentRect: CGRect(origin: .zero, size: Self.toolbarSize),
                                       contentView: view)
        panel.setFrame(frameForToolbar(), display: true)
        panel.orderFrontRegardless()
        toolbarWindow = panel
        toolbarView = view
    }

    /// 贴在录屏区下方左对齐；放不下放上方；夹在屏幕可见范围内
    private func frameForToolbar() -> CGRect {
        let size = Self.toolbarSize
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(region) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? region
        var x = region.minX
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        var y = region.minY - 8 - size.height
        if y < visible.minY + 4 {
            y = region.maxY + 8
        }
        if y + size.height > visible.maxY - 4 {
            y = visible.maxY - size.height - 4
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 切换工具：选绘图工具时画布接管鼠标（不穿透），操作模式恢复穿透
    private func applyTool(_ newTool: RecordingAnnotationTool) {
        tool = newTool
        canvas?.activeTool = newTool
        canvas?.current = nil
        canvas?.needsDisplay = true
        overlayWindow?.ignoresMouseEvents = !newTool.draws
        toolbarView?.activeTool = newTool
        toolbarView?.needsDisplay = true
    }

    private func refreshCanvas() {
        canvas?.needsDisplay = true
    }

    // MARK: - 提示

    /// 当前是否处于绘制态（鼠标被画布接管）
    var isDrawing: Bool { tool.draws }
}

// MARK: - 标注画布

final class AnnotationCanvasView: NSView {
    var activeTool: RecordingAnnotationTool = .hand
    var annotationsProvider: () -> [Annotation] = { [] }
    var onCommit: ((Annotation) -> Void)?
    var onCancelTool: (() -> Void)?

    /// 正在拖拽的标注（松手才提交）
    var current: Annotation?
    private var dragStart: CGPoint = .zero
    private var brushPoints: [CGPoint] = []
    /// 实时标注样式：红、3pt 线宽（随输出分辨率等比放大）
    static let strokeColor = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.22, alpha: 1)
    static let strokeWidth: CGFloat = 3

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { activeTool.draws }
    /// 穿透模式下完全不参与命中；绘图模式才接鼠标
    override func hitTest(_ point: NSPoint) -> NSView? {
        activeTool.draws ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let committed = annotationsProvider()
        if !committed.isEmpty {
            AnnotationPainter.draw(committed, mosaic: nil, in: ctx)
        }
        if let current {
            AnnotationPainter.draw(current, mosaic: nil, in: ctx)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard activeTool.draws else { return }
        let point = convert(event.locationInWindow, from: nil)
        dragStart = point
        brushPoints = [point]
        current = makeAnnotation(to: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard activeTool.draws else { return }
        let point = convert(event.locationInWindow, from: nil)
        if activeTool == .brush {
            // 太密的点隔几个像素再记，文件更小
            if let last = brushPoints.last, hypot(point.x - last.x, point.y - last.y) < 2 { return }
            brushPoints.append(point)
        }
        current = makeAnnotation(to: point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard activeTool.draws, let finished = current else { return }
        defer {
            current = nil
            brushPoints = []
            needsDisplay = true
        }
        let point = convert(event.locationInWindow, from: nil)
        switch activeTool {
        case .arrow:
            guard hypot(point.x - dragStart.x, point.y - dragStart.y) >= 6 else { return }
        case .rectangle, .ellipse:
            guard abs(point.x - dragStart.x) >= 4, abs(point.y - dragStart.y) >= 4 else { return }
        case .brush:
            guard brushPoints.count >= 2 else { return }
        case .hand:
            return
        }
        onCommit?(finished)
    }

    override func cancelOperation(_ sender: Any?) {
        current = nil
        brushPoints = []
        needsDisplay = true
        onCancelTool?()
    }

    private func makeAnnotation(to point: CGPoint) -> Annotation {
        let shape: Annotation.Shape
        switch activeTool {
        case .arrow:
            shape = .arrow(from: dragStart, to: point)
        case .rectangle:
            shape = .rectangle(rect(from: dragStart, to: point))
        case .ellipse:
            shape = .ellipse(rect: rect(from: dragStart, to: point))
        case .brush:
            shape = .brush(points: brushPoints)
        case .hand:
            shape = .arrow(from: dragStart, to: point)   // 不会走到
        }
        return Annotation(shape: shape, color: Self.strokeColor, lineWidth: Self.strokeWidth)
    }

    private func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
}

// MARK: - 工具条

private final class ToolbarView: NSView {
    var activeTool: RecordingAnnotationTool = .hand
    var onSelectTool: ((RecordingAnnotationTool) -> Void)?
    var onUndo: (() -> Void)?
    var onClear: (() -> Void)?
    private var hoveredPoint: CGPoint?
    private var hoverTrackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private enum Item: Equatable {
        case tool(RecordingAnnotationTool)
        case undo
        case clear
    }

    private static let items: [Item] = RecordingAnnotationTool.allCases.map { .tool($0) } + [.undo, .clear]
    /// 各工具宽度（文字多的宽一点）
    private static let widths: [CGFloat] = [46, 46, 46, 46, 46, 46, 46]

    private func rects() -> [(Item, CGRect)] {
        let inset: CGFloat = 8
        let gap: CGFloat = 4
        let available = bounds.width - inset * 2 - gap * CGFloat(Self.items.count - 1)
        let totalWidths = Self.widths.reduce(0, +)
        let scale = available / totalWidths
        var x = inset
        var result: [(Item, CGRect)] = []
        for (index, item) in Self.items.enumerated() {
            let width = Self.widths[index] * scale
            result.append((item, CGRect(x: x, y: 5, width: width, height: 24)))
            x += width + gap
        }
        return result
    }

    private func item(at point: CGPoint) -> Item? {
        rects().first(where: { $0.1.contains(point) })?.0
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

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
        let point = convert(event.locationInWindow, from: nil)
        guard let item = item(at: point) else { return }
        switch item {
        case .tool(let tool): onSelectTool?(tool)
        case .undo: onUndo?()
        case .clear: onClear?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        PanelStyle.fillPanel(in: bounds)
        let palette = PanelStyle.currentPalette
        for (item, rect) in rects() {
            let isActive: Bool
            let title: String
            switch item {
            case .tool(let tool):
                isActive = tool == activeTool && tool.draws
                title = tool.title
            case .undo:
                isActive = false
                title = L10n.t("撤销", "Undo")
            case .clear:
                isActive = false
                title = L10n.t("清空", "Clear")
            }
            let hovered = hoveredPoint.map { rect.contains($0) } ?? false
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            if isActive {
                NSColor(srgbRed: 0.94, green: 0.27, blue: 0.22, alpha: 0.92).setFill()
            } else {
                (hovered ? palette.buttonHoverFillColor : palette.buttonFillColor).setFill()
            }
            path.fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: palette.textPrimary
            ]
            let text = NSAttributedString(string: title, attributes: attributes)
            let size = text.size()
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }
}
