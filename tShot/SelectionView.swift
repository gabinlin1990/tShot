import Cocoa

/// 标注工具
enum AnnotationTool: Equatable {
    case rectangle      // 方框
    case arrow          // 箭头
}

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
/// 几何计算都在 `SelectionGeometry` / `AnnotationGeometry` 里（纯函数，有单测）。
class SelectionView: NSView {
    private enum DragMode {
        case none
        case creating                   // 从空白处/选区外按下：重新拉选区
        case moving                     // 按住选区内部：整体移动
        case resizing(SelectionGeometry.Handle)   // 按住选区边/角手柄：拉伸
        case drawingAnnotation          // 标注模式下：正在画新方框 / 新箭头
        case movingAnnotation           // 拖已选中的标注：整体平移
        case resizingAnnotation(AnnotationHandle) // 拖标注的手柄：改坐标（方框角 / 箭头两端）
        case pickerWheel                // 色盘滚轮里拖
        case pickerValue                // 色盘明度条里拖
    }

    private enum ToolbarItem {
        case tool(AnnotationTool)       // 「方框」「箭头」开关
        case color(Int)                 // 预设颜色圆点
        case customColor                // 打开/关闭色盘
        case thickness(Int)             // 细 / 中 / 粗
    }

    private struct ToolbarLayout {
        let frame: CGRect
        let toolRects: [CGRect]         // 顺序与 annotationTools 一致
        let colorRects: [CGRect]        // 未点工具/未选中标注时为空（不显示属性区）
        let customColorRect: CGRect?
        let widthRects: [CGRect]
    }

    private struct PickerLayout {
        let frame: CGRect
        let wheelRect: CGRect
        let valueRect: CGRect

        var wheelCenter: CGPoint { CGPoint(x: wheelRect.midX, y: wheelRect.midY) }
        var wheelRadius: CGFloat { wheelRect.width / 2 }
    }

    // 标注工具的可选项
    private let annotationTools: [AnnotationTool] = [.rectangle, .arrow]
    private let annotationToolNames = ["方框", "箭头"]
    private let annotationColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)    // 白
    ]
    private let annotationWidths: [CGFloat] = [2, 4, 8]          // 细 / 中 / 粗（点）
    private let annotationWidthNames = ["细", "中", "粗"]

    private let toolbarHeight: CGFloat = 34
    private let toolbarPadding: CGFloat = 8
    private let toolWidth: CGFloat = 44
    private let toolSpacing: CGFloat = 4
    private let colorDotSize: CGFloat = 22
    private let colorDotSpacing: CGFloat = 2
    private let thicknessWidth: CGFloat = 26
    private let pickerFullSize = CGSize(width: 144, height: 120)

    private let screenshotImage: NSImage

    private var mode: DragMode = .none

    private var anchor: CGPoint = .zero            // 创建选区/标注时的起点
    private var selection: CGRect = .null          // 当前选区（视图坐标）
    private var moveGrabOffset: CGPoint = .zero    // 移动选区时：鼠标相对选区左下角的偏移
    private var resizeBaseRect: CGRect = .null     // 拉伸选区时：按下那一刻的选区

    // 标注
    private var annotations: [Annotation] = []
    private var draftAnnotation: Annotation?       // 正在拖的新标注
    private var activeTool: AnnotationTool?        // 当前绘制工具（nil = 不在画新标注）
    private var selectedAnnotationIndex: Int?      // 当前选中的已画标注（可调属性/坐标）
    private var annotationDragBase: Annotation?    // 移动/调整标注时：按下前的状态
    private var annotationDragStart: CGPoint = .zero

    // 当前颜色/粗细：既是新标注的默认值，也是选中标注的属性
    private var annotationColor: NSColor = NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    private var annotationWidthIndex = 1           // 默认「中」

    // 取色器（内置 HSV 色盘）
    private var pickerOpen = false
    private var pickerHue: CGFloat = 0
    private var pickerSaturation: CGFloat = 0.85
    private var pickerValue: CGFloat = 1
    private var wheelImage: NSImage?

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

    /// 点了「方框 / 箭头」或选中了某个标注时，才显示颜色/粗细等属性区
    private var showsAttributes: Bool {
        activeTool != nil || selectedAnnotationIndex != nil
    }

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

        // 3. 标注（已落的 + 正在拖的）+ 选中标注的手柄
        for annotation in annotations {
            strokeAnnotation(annotation)
        }
        if let draft = draftAnnotation {
            strokeAnnotation(draft)
        }
        if let index = selectedAnnotationIndex, annotations.indices.contains(index) {
            drawAnnotationHandles(for: annotations[index])
        }

        // 4. 选区边框
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 5. 八个小手柄（四角 + 四边中点），提示可以拉伸选区
        drawSelectionHandles()

        // 6. 选区尺寸（像素）
        let scale = window?.backingScaleFactor ?? 2
        let text = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        NSAttributedString(string: text, attributes: attributes)
            .draw(at: CGPoint(x: selection.minX, y: selection.minY - 20))

        // 7. 工具栏 + 色盘
        if let layout = toolbarLayout() {
            drawToolbar(layout)
        }
        if let picker = pickerLayout() {
            drawPicker(picker)
        }
    }

    private func strokeAnnotation(_ annotation: Annotation) {
        let width = annotation.lineWidth
        switch annotation.shape {
        case .rectangle(let rect):
            guard rect.width > 0, rect.height > 0 else { return }
            let half = width / 2
            let inner = (rect.width > width && rect.height > width)
                ? rect.insetBy(dx: half, dy: half)
                : rect
            let path = NSBezierPath(rect: inner)
            path.lineWidth = width
            annotation.color.setStroke()
            path.stroke()

        case .arrow(let tail, let tip):
            guard tail != tip else { return }
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            // 箭身
            path.move(to: tail)
            path.line(to: tip)
            // 箭头（两条短边）
            if let head = AnnotationGeometry.arrowHeadPoints(from: tail, to: tip, lineWidth: width) {
                path.move(to: head.left)
                path.line(to: tip)
                path.line(to: head.right)
            }
            annotation.color.setStroke()
            path.stroke()
        }
    }

    /// 选中标注的编辑手柄：方框四角小方块 / 箭头两端的圆点（拖尖端 = 像钟针一样转指向）
    private func drawAnnotationHandles(for annotation: Annotation) {
        switch annotation.shape {
        case .rectangle(let rect):
            let side: CGFloat = 7
            NSColor.white.setFill()
            NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
            let corners = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.minX, y: rect.maxY),
                CGPoint(x: rect.maxX, y: rect.maxY)
            ]
            for corner in corners {
                let square = CGRect(x: corner.x - side / 2, y: corner.y - side / 2, width: side, height: side)
                let path = NSBezierPath(rect: square)
                path.fill()
                path.lineWidth = 1
                path.stroke()
            }

        case .arrow(let tail, let tip):
            for (index, point) in [tail, tip].enumerated() {
                let radius: CGFloat = index == 1 ? 6 : 5   // 尖端圆点略大，提示可拖动调指向
                let circle = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                         width: radius * 2, height: radius * 2))
                NSColor.white.setFill()
                circle.fill()
                NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
                circle.lineWidth = 1.5
                circle.stroke()
            }
        }
    }

    private func drawSelectionHandles() {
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

        let showAttrs = showsAttributes
        let toolsWidth = CGFloat(annotationTools.count) * toolWidth
            + CGFloat(annotationTools.count - 1) * toolSpacing
        let colorsWidth = CGFloat(annotationColors.count) * (colorDotSize + colorDotSpacing) - colorDotSpacing
        let widthsWidth = CGFloat(annotationWidths.count) * thicknessWidth

        var contentWidth = toolsWidth
        if showAttrs {
            contentWidth += 10 + colorsWidth + 6 + colorDotSize + 10 + widthsWidth
        }
        let totalWidth = toolbarPadding + contentWidth + toolbarPadding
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

        // 工具按钮
        var toolRects: [CGRect] = []
        var cursorX = frame.minX + toolbarPadding
        for _ in annotationTools {
            toolRects.append(CGRect(x: cursorX, y: midY - 11, width: toolWidth, height: 22))
            cursorX += toolWidth + toolSpacing
        }
        cursorX -= toolSpacing

        // 属性区（只有点了工具或选中标注时才出现）
        var colorRects: [CGRect] = []
        var customColorRect: CGRect?
        var widthRects: [CGRect] = []
        if showAttrs {
            cursorX += 10
            for _ in annotationColors {
                colorRects.append(CGRect(x: cursorX, y: midY - colorDotSize / 2, width: colorDotSize, height: colorDotSize))
                cursorX += colorDotSize + colorDotSpacing
            }
            cursorX -= colorDotSpacing

            cursorX += 6
            customColorRect = CGRect(x: cursorX, y: midY - colorDotSize / 2, width: colorDotSize, height: colorDotSize)
            cursorX += colorDotSize

            cursorX += 10
            for _ in annotationWidths {
                widthRects.append(CGRect(x: cursorX, y: midY - 11, width: thicknessWidth, height: 22))
                cursorX += thicknessWidth
            }
        }

        return ToolbarLayout(
            frame: frame,
            toolRects: toolRects,
            colorRects: colorRects,
            customColorRect: customColorRect,
            widthRects: widthRects
        )
    }

    private func toolbarItem(at point: CGPoint, layout: ToolbarLayout) -> ToolbarItem? {
        for (index, rect) in layout.toolRects.enumerated() where rect.contains(point) {
            return .tool(annotationTools[index])
        }
        for (index, rect) in layout.colorRects.enumerated() where rect.contains(point) {
            return .color(index)
        }
        if let rect = layout.customColorRect, rect.contains(point) {
            return .customColor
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

        // 「方框」「箭头」
        for (index, rect) in layout.toolRects.enumerated() {
            let isActive = activeTool == annotationTools[index]
            let toolBackground = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            if isActive {
                NSColor.white.setFill()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
            }
            toolBackground.fill()
            drawCenteredText(annotationToolNames[index], in: rect, color: isActive ? .black : .white)
        }

        // 预设颜色圆点
        for (index, rect) in layout.colorRects.enumerated() {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            annotationColors[index].setFill()
            dot.fill()
            if annotationColors[index].isEqual(annotationColor) {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                ring.lineWidth = 1.5
                NSColor.white.setStroke()
                ring.stroke()
            }
        }

        // 自定义颜色（色盘）按钮：显示当前颜色
        if let rect = layout.customColorRect {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            annotationColor.setFill()
            dot.fill()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = pickerOpen ? 2.5 : 1.2
            (pickerOpen ? NSColor.white : NSColor(calibratedWhite: 1, alpha: 0.7)).setStroke()
            ring.stroke()
            // 中间一个小「＋」，区别于纯色点
            drawCenteredText("+", in: rect, color: NSColor(calibratedWhite: 0, alpha: 0.65))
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

    // MARK: - 色盘

    private func pickerLayout() -> PickerLayout? {
        guard pickerOpen, let toolbar = toolbarLayout() else { return nil }
        let size = pickerFullSize

        var x = toolbar.frame.minX
        x = min(max(x, 8), bounds.width - size.width - 8)
        var y = toolbar.frame.maxY + 6
        if y + size.height > bounds.height - 8 {
            y = toolbar.frame.minY - 6 - size.height
        }
        if y < 8 { y = 8 }

        let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        let wheelRect = CGRect(x: frame.minX + 10, y: frame.minY + 10, width: 100, height: 100)
        let valueRect = CGRect(x: wheelRect.maxX + 10, y: frame.minY + 10, width: 14, height: 100)
        return PickerLayout(frame: frame, wheelRect: wheelRect, valueRect: valueRect)
    }

    private func drawPicker(_ layout: PickerLayout) {
        // 底板
        let background = NSBezierPath(roundedRect: layout.frame, xRadius: 10, yRadius: 10)
        NSColor(calibratedWhite: 0.12, alpha: 0.96).setFill()
        background.fill()
        NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
        background.lineWidth = 1
        background.stroke()

        // 色相-饱和度圆盘
        if let image = wheelImageIfNeeded() {
            image.draw(in: layout.wheelRect)
        }

        // 圆盘上的当前位置圈
        let center = layout.wheelCenter
        let radius = layout.wheelRadius
        let angle = pickerHue * 2 * .pi
        let markerPoint = CGPoint(
            x: center.x + cos(angle) * pickerSaturation * radius,
            y: center.y + sin(angle) * pickerSaturation * radius
        )
        let marker = NSBezierPath(ovalIn: CGRect(x: markerPoint.x - 5, y: markerPoint.y - 5, width: 10, height: 10))
        marker.lineWidth = 2
        NSColor.white.setStroke()
        marker.stroke()
        let markerInner = NSBezierPath(ovalIn: CGRect(x: markerPoint.x - 3, y: markerPoint.y - 3, width: 6, height: 6))
        markerInner.lineWidth = 1
        NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
        markerInner.stroke()

        // 明度条（上亮下暗）
        let valueRect = layout.valueRect
        let steps = max(1, Int(valueRect.height))
        for step in 0..<steps {
            let v = 1 - (CGFloat(step) + 0.5) / CGFloat(steps)
            let rgb = AnnotationGeometry.rgbFromHSV(h: pickerHue, s: pickerSaturation, v: v)
            NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: valueRect.minX, y: valueRect.maxY - CGFloat(step) - 1,
                                      width: valueRect.width, height: 1)).fill()
        }
        // 明度条上的位置线
        let knobY = valueRect.minY + valueRect.height * pickerValue
        let knob = NSBezierPath()
        knob.move(to: CGPoint(x: valueRect.minX - 3, y: knobY))
        knob.line(to: CGPoint(x: valueRect.maxX + 3, y: knobY))
        knob.lineWidth = 2
        NSColor.white.setStroke()
        knob.stroke()
    }

    /// 色相-饱和度圆盘（角度 = 色相，半径 = 饱和度）；按 200×200 像素生成一次
    private func wheelImageIfNeeded() -> NSImage? {
        if let wheelImage { return wheelImage }
        let diameter = 200
        var pixels = [UInt8](repeating: 0, count: diameter * diameter * 4)
        let center = (CGFloat(diameter) - 1) / 2
        let radius = CGFloat(diameter) / 2 - 1

        for row in 0..<diameter {
            let y = CGFloat(diameter - 1 - row) - center      // 视图坐标 y 向上
            for col in 0..<diameter {
                let x = CGFloat(col) - center
                let dist = (x * x + y * y).squareRoot()
                let offset = (row * diameter + col) * 4
                if dist <= radius {
                    var hue = atan2(y, x) / (2 * .pi)
                    if hue < 0 { hue += 1 }
                    let sat = min(dist / radius, 1)
                    let rgb = AnnotationGeometry.rgbFromHSV(h: hue, s: sat, v: 1)
                    pixels[offset] = UInt8(max(0, min(255, (rgb.r * 255).rounded())))
                    pixels[offset + 1] = UInt8(max(0, min(255, (rgb.g * 255).rounded())))
                    pixels[offset + 2] = UInt8(max(0, min(255, (rgb.b * 255).rounded())))
                    pixels[offset + 3] = 255
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                  width: diameter,
                  height: diameter,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: diameter * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let image = NSImage(cgImage: cgImage, size: CGSize(width: 100, height: 100))
        wheelImage = image
        return image
    }

    private func openPicker() {
        // 从当前颜色反推 HSV 作为起始位置
        if let rgb = annotationColor.usingColorSpace(.sRGB) {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            pickerHue = h
            pickerSaturation = s
            pickerValue = v
        }
        pickerOpen = true
        needsDisplay = true
    }

    private func closePicker() {
        guard pickerOpen else { return }
        pickerOpen = false
        needsDisplay = true
    }

    private func pickColorFromWheel(_ point: CGPoint, layout: PickerLayout) {
        let center = layout.wheelCenter
        let radius = layout.wheelRadius
        let dx = point.x - center.x
        let dy = point.y - center.y
        let dist = min((dx * dx + dy * dy).squareRoot(), radius)
        var hue = atan2(dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        pickerHue = hue
        pickerSaturation = dist / radius
        applyPickerColor()
    }

    private func pickValue(_ point: CGPoint, layout: PickerLayout) {
        let rect = layout.valueRect
        let t = (point.y - rect.minY) / rect.height
        pickerValue = min(max(t, 0), 1)
        applyPickerColor()
    }

    private func applyPickerColor() {
        let rgb = AnnotationGeometry.rgbFromHSV(h: pickerHue, s: pickerSaturation, v: pickerValue)
        let color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        applyColor(color)
    }

    // MARK: - 属性 / 选中

    private func applyColor(_ color: NSColor) {
        annotationColor = color
        if let index = selectedAnnotationIndex, annotations.indices.contains(index) {
            annotations[index].color = color
        }
        needsDisplay = true
    }

    private func applyThickness(_ index: Int) {
        guard annotationWidths.indices.contains(index) else { return }
        annotationWidthIndex = index
        if let annotationIndex = selectedAnnotationIndex, annotations.indices.contains(annotationIndex) {
            annotations[annotationIndex].lineWidth = annotationWidths[index]
        }
        needsDisplay = true
    }

    private func selectAnnotation(_ index: Int) {
        guard annotations.indices.contains(index) else { return }
        selectedAnnotationIndex = index
        activeTool = nil
        let annotation = annotations[index]
        annotationColor = annotation.color
        if let widthIndex = annotationWidths.firstIndex(of: annotation.lineWidth) {
            annotationWidthIndex = widthIndex
        }
        needsDisplay = true
    }

    private func handleToolbarClick(_ item: ToolbarItem) {
        switch item {
        case .tool(let tool):
            if activeTool == tool {
                activeTool = nil
            } else {
                activeTool = tool
                selectedAnnotationIndex = nil
                closePicker()
            }
        case .color(let index):
            guard annotationColors.indices.contains(index) else { return }
            applyColor(annotationColors[index])
            closePicker()
        case .customColor:
            if pickerOpen {
                closePicker()
            } else {
                openPicker()
            }
        case .thickness(let index):
            applyThickness(index)
            closePicker()
        }
        needsDisplay = true
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))

        // ⓪ 色盘优先
        if pickerOpen, let picker = pickerLayout() {
            let center = picker.wheelCenter
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= picker.wheelRadius + 2 {
                mode = .pickerWheel
                pickColorFromWheel(point, layout: picker)
                return
            }
            if picker.valueRect.insetBy(dx: -4, dy: 0).contains(point) {
                mode = .pickerValue
                pickValue(point, layout: picker)
                return
            }
            if picker.frame.contains(point) {
                return   // 面板空白处：吞掉
            }
            // 点在色盘按钮上：收回色盘（直接 return，不再走下面的 toggle，否则会立刻又打开）
            if let layout = toolbarLayout(), let customRect = layout.customColorRect, customRect.contains(point) {
                closePicker()
                return
            }
            closePicker()
            // 继续处理这次点击
        }

        // ① 工具栏按钮
        if let layout = toolbarLayout(), let item = toolbarItem(at: point, layout: layout) {
            handleToolbarClick(item)
            return
        }

        // ② 标注工具：在选区内按下 → 画新标注
        if let tool = activeTool, !selection.isNull, selection.contains(point) {
            mode = .drawingAnnotation
            anchor = point
            let shape: Annotation.Shape = (tool == .rectangle)
                ? .rectangle(CGRect(origin: point, size: .zero))
                : .arrow(from: point, to: point)
            draftAnnotation = Annotation(
                shape: shape,
                color: annotationColor,
                lineWidth: annotationWidths[annotationWidthIndex]
            )
            return
        }

        // ③ 标注编辑：先看选中标注的手柄 → 再看任意标注主体（重新选中）
        if activeTool == nil {
            if let index = selectedAnnotationIndex, annotations.indices.contains(index) {
                if let handle = annotationHandle(at: point, for: annotations[index]) {
                    mode = .resizingAnnotation(handle)
                    annotationDragBase = annotations[index]
                    return
                }
            }
            for index in annotations.indices.reversed() {
                if annotationBodyHit(at: point, annotation: annotations[index]) {
                    selectAnnotation(index)
                    mode = .movingAnnotation
                    annotationDragBase = annotations[index]
                    annotationDragStart = point
                    return
                }
            }
        }

        // ④ 点到空白：取消选中标注
        selectedAnnotationIndex = nil

        // ⑤ 选区编辑（手柄拉伸 / 内部移动）
        if !selection.isNull {
            switch SelectionGeometry.hitTest(point, in: selection) {
            case .handle(let handle):
                mode = .resizing(handle)
                resizeBaseRect = selection
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .inside:
                mode = .moving
                moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .outside:
                break
            }
        }

        // ⑥ 空白处（或选区外）按下 → 重新拉一个选区
        mode = .creating
        anchor = point
        selection = CGRect(origin: point, size: .zero)
        annotations.removeAll()
        draftAnnotation = nil
        activeTool = nil
        selectedAnnotationIndex = nil
        pickerOpen = false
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
            updateDraft(to: point)
        case .movingAnnotation:
            moveAnnotation(to: point)
        case .resizingAnnotation(let handle):
            resizeAnnotation(handle: handle, to: point)
        case .pickerWheel:
            if let picker = pickerLayout() { pickColorFromWheel(point, layout: picker) }
        case .pickerValue:
            if let picker = pickerLayout() { pickValue(point, layout: picker) }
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
            updateDraft(to: point)
            finishDraft()
        case .movingAnnotation:
            moveAnnotation(to: point)
        case .resizingAnnotation(let handle):
            resizeAnnotation(handle: handle, to: point)
            // 拖得太小就退回按下前的样子
            if let index = selectedAnnotationIndex, annotations.indices.contains(index),
               let base = annotationDragBase, !isAnnotationUsable(annotations[index]) {
                annotations[index] = base
            }
        case .pickerWheel, .pickerValue:
            break
        case .none:
            break
        }
        mode = .none

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            selection = .null
            annotations.removeAll()
            selectedAnnotationIndex = nil
        }
        needsDisplay = true
        print("选区（点）: \(selection)")
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 标注草稿 / 编辑

    private func updateDraft(to point: CGPoint) {
        guard var draft = draftAnnotation else { return }
        let inner = clampedToSelection(point)
        switch draft.shape {
        case .rectangle:
            draft.shape = .rectangle(SelectionGeometry.rect(from: anchor, to: inner))
        case .arrow:
            draft.shape = .arrow(from: anchor, to: inner)
        }
        draftAnnotation = draft
    }

    /// 松手：够大才落成正式标注，并让它保持选中（焦点留在刚画的标注上）
    private func finishDraft() {
        defer { draftAnnotation = nil }
        guard let draft = draftAnnotation, isAnnotationUsable(draft) else { return }
        annotations.append(draft)
        selectAnnotation(annotations.count - 1)
    }

    private func isAnnotationUsable(_ annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .arrow(let tail, let tip):
            return hypot(tip.x - tail.x, tip.y - tail.y) >= 5
        }
    }

    private func annotationHandle(at point: CGPoint, for annotation: Annotation) -> AnnotationHandle? {
        switch annotation.shape {
        case .rectangle(let rect):
            return AnnotationGeometry.rectHandle(at: point, in: rect)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.arrowHandle(at: point, from: tail, to: tip)
        }
    }

    private func annotationBodyHit(at point: CGPoint, annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return AnnotationGeometry.hitTestRect(at: point, in: rect)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.hitTestArrow(at: point, from: tail, to: tip, lineWidth: annotation.lineWidth)
        }
    }

    /// 平移选中标注（坐标夹在选区内）
    private func moveAnnotation(to point: CGPoint) {
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index),
              let base = annotationDragBase else { return }
        let dx = point.x - annotationDragStart.x
        let dy = point.y - annotationDragStart.y

        switch base.shape {
        case .rectangle(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .rectangle(moved)
        case .arrow(let tail, let tip):
            let moved = AnnotationGeometry.movedArrow(tail: tail, tip: tip,
                                                       delta: CGSize(width: dx, height: dy),
                                                       within: selection)
            annotations[index].shape = .arrow(from: moved.tail, to: moved.tip)
        }
    }

    /// 拖标注手柄：方框改角（改大小/坐标）、箭头改两端（拖尖端 = 像钟针一样转指向，同时可改长度）
    private func resizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index),
              let base = annotationDragBase else { return }
        let p = clampedToSelection(point)

        switch (base.shape, handle) {
        case (.rectangle(let rect), _):
            annotations[index].shape = .rectangle(AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.arrow(_, let tip), .arrowTail):
            annotations[index].shape = .arrow(from: p, to: tip)
        case (.arrow(let tail, _), .arrowTip):
            annotations[index].shape = .arrow(from: tail, to: p)
        default:
            break
        }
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
