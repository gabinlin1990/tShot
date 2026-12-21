import Cocoa

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
/// 几何计算都在 `SelectionGeometry` 里（纯函数，有单测）。
class SelectionView: NSView {
    private enum DragMode {
        case none
        case creating                   // 从空白处/选区外按下：重新拉选区
        case moving                     // 按住选区内部：整体移动
        case resizing(SelectionGeometry.Handle)   // 按住边/角手柄：拉伸
        case drawingAnnotation          // 方框标注模式下：拖出一个标注方框
    }

    private enum ToolbarItem {
        case toolToggle                 // 「方框」开关
        case color(Int)                 // 颜色圆点
        case thickness(Int)             // 细 / 中 / 粗
    }

    private struct ToolbarLayout {
        let frame: CGRect
        let toolRect: CGRect
        let colorRects: [CGRect]
        let widthRects: [CGRect]
    }

    // 标注工具的可选项
    private let annotationColors: [NSColor] = [
        NSColor(red: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(red: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor.white                                             // 白
    ]
    private let annotationWidths: [CGFloat] = [2, 4, 8]          // 细 / 中 / 粗（点）
    private let annotationWidthNames = ["细", "中", "粗"]

    private let toolbarHeight: CGFloat = 34
    private let toolbarPadding: CGFloat = 8
    private let toolbarToolWidth: CGFloat = 52
    private let colorDotSize: CGFloat = 22
    private let colorDotSpacing: CGFloat = 2
    private let thicknessWidth: CGFloat = 26

    private let screenshotImage: NSImage

    private var mode: DragMode = .none

    private var anchor: CGPoint = .zero            // 创建选区/标注时的起点
    private var selection: CGRect = .null          // 当前选区（视图坐标）
    private var moveGrabOffset: CGPoint = .zero    // 移动时：鼠标相对选区左下角的偏移
    private var resizeBaseRect: CGRect = .null     // 拉伸时：按下那一刻的选区

    // 标注
    private var annotations: [Annotation] = []
    private var draftAnnotation: Annotation?       // 正在拖的那个
    private var annotationToolActive = false       // 「方框」模式开关
    private var annotationColorIndex = 0
    private var annotationWidthIndex = 1           // 默认「中」

    /// 回车确认：把选区（视图坐标）和标注交出去
    var onConfirm: ((CGRect, [Annotation]) -> Void)?
    /// ESC / 右键取消
    var onCancel: (() -> Void)?

    init(frame frameRect: NSRect, screenshot: CGImage) {
        screenshotImage = NSImage(cgImage: screenshot, size: frameRect.size)
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    /// App 还没激活时，第一下点击也直接交给这个视图当拖动起点（不用先点一下"进入"遮罩）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        // 1. 先铺满冻结的屏幕截图（原始亮度）
        screenshotImage.draw(in: bounds)

        // 2. 除选区外蒙一层半透明黑（偶奇规则：大矩形 + 选区 → 选区保持原亮度）
        let dim = NSColor(white: 0, alpha: 0.45)
        let mask = NSBezierPath(rect: bounds)
        if !selection.isNull {
            mask.appendRect(selection)
        }
        mask.windingRule = .evenOdd
        dim.setFill()
        mask.fill()

        // 还没拖出选区就只画暗色
        guard !selection.isNull, !selection.isEmpty else { return }

        // 3. 标注方框（已落的 + 正在拖的）
        for annotation in annotations {
            strokeAnnotation(annotation)
        }
        if let draft = draftAnnotation {
            strokeAnnotation(draft)
        }

        // 4. 选区边框
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 5. 八个小手柄（四角 + 四边中点），提示可以拉伸
        drawHandles()

        // 6. 选区尺寸（像素）
        let scale = window?.backingScaleFactor ?? 2
        let text = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        NSAttributedString(string: text, attributes: attributes)
            .draw(at: CGPoint(x: selection.minX, y: selection.minY - 20))

        // 7. 工具栏（方框 / 颜色 / 粗细）
        if let layout = toolbarLayout() {
            drawToolbar(layout)
        }
    }

    private func strokeAnnotation(_ annotation: Annotation) {
        let rect = annotation.rect
        guard rect.width > 0, rect.height > 0 else { return }
        let half = annotation.lineWidth / 2
        let inner = (rect.width > annotation.lineWidth && rect.height > annotation.lineWidth)
            ? rect.insetBy(dx: half, dy: half)
            : rect
        let path = NSBezierPath(rect: inner)
        path.lineWidth = annotation.lineWidth
        annotation.color.setStroke()
        path.stroke()
    }

    private func drawHandles() {
        let side: CGFloat = 6
        NSColor.white.setFill()
        NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
        for point in SelectionGeometry.handlePoints(for: selection) {
            let square = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            let path = NSBezierPath(rect: square)
            path.fill()
            path.lineWidth = 1
            path.stroke()
        }
    }

    // MARK: - 工具栏布局 / 绘制

    private func toolbarLayout() -> ToolbarLayout? {
        guard SelectionGeometry.isValid(selection) else { return nil }

        let colorsWidth = CGFloat(annotationColors.count) * (colorDotSize + colorDotSpacing) - colorDotSpacing
        let widthsWidth = CGFloat(annotationWidths.count) * thicknessWidth
        let totalWidth = toolbarPadding + toolbarToolWidth + 10 + colorsWidth + 10 + widthsWidth + toolbarPadding
        let height = toolbarHeight

        // 默认贴选区下方；放不下放上方；再不行夹在屏幕里
        var y = selection.minY - 8 - height
        if y < 8 {
            y = selection.maxY + 8
        }
        if y + height > bounds.height - 8 {
            y = bounds.height - height - 8
        }
        var x = selection.minX
        x = min(max(x, 8), bounds.width - totalWidth - 8)

        let frame = CGRect(x: x, y: y, width: totalWidth, height: height)
        let midY = frame.midY

        let toolRect = CGRect(x: frame.minX + toolbarPadding, y: midY - 11, width: toolbarToolWidth, height: 22)

        var colorRects: [CGRect] = []
        var cursorX = toolRect.maxX + 10
        for _ in annotationColors {
            colorRects.append(CGRect(x: cursorX, y: midY - colorDotSize / 2, width: colorDotSize, height: colorDotSize))
            cursorX += colorDotSize + colorDotSpacing
        }

        var widthRects: [CGRect] = []
        cursorX += 10 - colorDotSpacing
        for _ in annotationWidths {
            widthRects.append(CGRect(x: cursorX, y: midY - 11, width: thicknessWidth, height: 22))
            cursorX += thicknessWidth
        }

        return ToolbarLayout(frame: frame, toolRect: toolRect, colorRects: colorRects, widthRects: widthRects)
    }

    private func toolbarItem(at point: CGPoint, layout: ToolbarLayout) -> ToolbarItem? {
        if layout.toolRect.contains(point) { return .toolToggle }
        for (index, rect) in layout.colorRects.enumerated() where rect.contains(point) {
            return .color(index)
        }
        for (index, rect) in layout.widthRects.enumerated() where rect.contains(point) {
            return .thickness(index)
        }
        return nil
    }

    private func drawToolbar(_ layout: ToolbarLayout) {
        // 底板
        let background = NSBezierPath(roundedRect: layout.frame, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: 0.12, alpha: 0.92).setFill()
        background.fill()
        NSColor(calibratedWhite: 1, alpha: 0.15).setStroke()
        background.lineWidth = 1
        background.stroke()

        // 「方框」开关
        let toolBackground = NSBezierPath(roundedRect: layout.toolRect, xRadius: 5, yRadius: 5)
        if annotationToolActive {
            NSColor.white.setFill()
        } else {
            NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
        }
        toolBackground.fill()
        drawCenteredText("方框", in: layout.toolRect, color: annotationToolActive ? .black : .white)

        // 颜色圆点
        for (index, rect) in layout.colorRects.enumerated() {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            annotationColors[index].setFill()
            dot.fill()
            if index == annotationColorIndex {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                ring.lineWidth = 1.5
                NSColor.white.setStroke()
                ring.stroke()
            }
        }

        // 粗细（细 / 中 / 粗）
        for (index, rect) in layout.widthRects.enumerated() {
            let inner = rect.insetBy(dx: 1, dy: 2)
            if index == annotationWidthIndex {
                let selected = NSBezierPath(roundedRect: inner, xRadius: 4, yRadius: 4)
                NSColor.white.setFill()
                selected.fill()
            }
            drawCenteredText(
                annotationWidthNames[index],
                in: inner,
                color: index == annotationWidthIndex ? .black : .white
            )
        }
    }

    private func drawCenteredText(_ text: String, in rect: CGRect, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private func handleToolbarClick(_ item: ToolbarItem) {
        switch item {
        case .toolToggle:
            annotationToolActive.toggle()
        case .color(let index):
            annotationColorIndex = index
        case .thickness(let index):
            annotationWidthIndex = index
        }
        needsDisplay = true
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))

        // ⓪ 工具栏按钮
        if let layout = toolbarLayout(), let item = toolbarItem(at: point, layout: layout) {
            handleToolbarClick(item)
            return
        }

        // ① 方框标注模式：在选区内拖 → 画一个新方框
        if annotationToolActive, !selection.isNull, selection.contains(point) {
            mode = .drawingAnnotation
            anchor = point
            draftAnnotation = Annotation(
                rect: CGRect(origin: point, size: .zero),
                color: annotationColors[annotationColorIndex],
                lineWidth: annotationWidths[annotationWidthIndex]
            )
            return
        }

        if !selection.isNull {
            switch SelectionGeometry.hitTest(point, in: selection) {
            case .handle(let handle):
                // ② 按在边/角手柄上 → 拉伸（选区变了，旧标注作废）
                mode = .resizing(handle)
                resizeBaseRect = selection
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .inside:
                // ③ 按在选区内部 → 整体移动
                mode = .moving
                moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .outside:
                break
            }
        }

        // ④ 空白处（或选区外）按下 → 重新拉一个选区
        mode = .creating
        anchor = point
        selection = CGRect(origin: point, size: .zero)
        annotations.removeAll()
        draftAnnotation = nil
        annotationToolActive = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch mode {
        case .creating:
            selection = SelectionGeometry.rect(from: anchor, to: point)
        case .moving:
            selection = SelectionGeometry.moved(rect: selection, to: point, grabOffset: moveGrabOffset, bounds: bounds)
        case .resizing(let handle):
            selection = SelectionGeometry.resized(base: resizeBaseRect, handle: handle, to: point)
        case .drawingAnnotation:
            let inner = clampedToSelection(point)
            draftAnnotation?.rect = SelectionGeometry.rect(from: anchor, to: inner)
        case .none:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        switch mode {
        case .creating:
            selection = SelectionGeometry.rect(from: anchor, to: point)
        case .moving:
            selection = SelectionGeometry.moved(rect: selection, to: point, grabOffset: moveGrabOffset, bounds: bounds)
        case .resizing(let handle):
            selection = SelectionGeometry.resized(base: resizeBaseRect, handle: handle, to: point)
        case .drawingAnnotation:
            let inner = clampedToSelection(point)
            let rect = SelectionGeometry.rect(from: anchor, to: inner)
            if rect.width >= 3, rect.height >= 3, var draft = draftAnnotation {
                draft.rect = rect
                annotations.append(draft)
            }
            draftAnnotation = nil
        case .none:
            break
        }
        mode = .none

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            selection = .null
            annotations.removeAll()
        }
        needsDisplay = true
        print("选区（点）: \(selection)")
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:          // ESC
            onCancel?()
        case 36, 76:      // 回车 / 小键盘回车
            confirm()
        default:
            super.keyDown(with: event)
        }
    }

    private func confirm() {
        guard SelectionGeometry.isValid(selection) else { return }
        onConfirm?(selection, annotations)
    }

    // MARK: - 几何辅助

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    private func clampedToSelection(_ point: CGPoint) -> CGPoint {
        guard !selection.isNull else { return clamped(point) }
        return CGPoint(
            x: min(max(point.x, selection.minX), selection.maxX),
            y: min(max(point.y, selection.minY), selection.maxY)
        )
    }
}
