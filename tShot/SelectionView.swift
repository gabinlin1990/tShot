import Cocoa

private let tShotDefaultAnnotationColor = NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)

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
        case widthSlider                // 拖粗细滑块
    }

    private enum ToolbarItem {
        case tool(AnnotationTool)       // 方框/箭头/画笔/文本/马赛克 开关
        case font                       // 文本字体（弹系统字体菜单）
        case mosaicType                 // 模糊类型（弹菜单，目前只有马赛克）
        case color(Int)                 // 预设颜色圆点
        case customColor                // 打开/关闭色盘
        case undo                       // 撤销
        case redo                       // 重做
        case save                       // 保存 PNG 到本地
        case confirm                    // ✓ 确认（同回车）
    }

    private struct ToolbarLayout {
        let frame: CGRect
        let toolRects: [CGRect]         // 第一行：顺序与 annotationTools 一致
        let colorRects: [CGRect]        // 第二行（属性区）：未点工具/未选中标注时为空
        let customColorRect: CGRect?
        let fontButtonRect: CGRect?     // 文本工具：字体按钮
        let typeButtonRect: CGRect?     // 马赛克工具：类型按钮
        let sliderTrackRect: CGRect?    // 粗细/字号/格子大小 滑块轨道
        let sliderValueRect: CGRect?    // 滑块右侧数值文字
        let undoRect: CGRect            // 第一行右侧：撤销
        let redoRect: CGRect            // 第一行右侧：重做
        let saveRect: CGRect            // 第一行右侧：保存
        let confirmRect: CGRect         // 第一行最右：✓ 确认
    }

    private struct PickerLayout {
        let frame: CGRect
        let wheelRect: CGRect
        let valueRect: CGRect

        var wheelCenter: CGPoint { CGPoint(x: wheelRect.midX, y: wheelRect.midY) }
        var wheelRadius: CGFloat { wheelRect.width / 2 }
    }

    // 标注工具的可选项
    private let annotationTools: [AnnotationTool] = [.rectangle, .arrow, .brush, .text, .mosaic]
    private let annotationColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)    // 白
    ]
    private let toolbarPadding: CGFloat = 8
    private let toolbarPaddingV: CGFloat = 6
    private let toolbarRowHeight: CGFloat = 24
    private let toolbarRowGap: CGFloat = 4
    private let toolWidth: CGFloat = 44
    private let toolSpacing: CGFloat = 4
    private let colorDotSize: CGFloat = 22
    private let colorDotSpacing: CGFloat = 2
    private let sliderTrackWidth: CGFloat = 110
    private let sliderTrackHeight: CGFloat = 4
    private let sliderValueWidth: CGFloat = 34
    private let saveButtonWidth: CGFloat = 30
    private let confirmButtonWidth: CGFloat = 30
    private let historyButtonWidth: CGFloat = 30
    private let rightButtonsGap: CGFloat = 4
    private let rightBlockLeftGap: CGFloat = 16
    private let pickerFullSize = CGSize(width: 144, height: 120)

    /// 粗细（线宽）范围，点
    static let minLineWidth: CGFloat = 1
    static let maxLineWidth: CGFloat = 20

    private let screenshotImage: NSImage
    private let screenshotCG: CGImage

    private var mode: DragMode = .none

    private var anchor: CGPoint = .zero            // 创建选区/标注时的起点
    private var selection: CGRect = .null          // 当前选区（视图坐标）
    private var moveGrabOffset: CGPoint = .zero    // 移动选区时：鼠标相对选区左下角的偏移
    private var resizeBaseRect: CGRect = .null     // 拉伸选区时：按下那一刻的选区

    // 标注
    private var annotations: [Annotation] = []
    private var draftAnnotation: Annotation?       // 正在拖的新标注
    private var session = AnnotationSession()      // 工具 / 选中标注 / 色盘开关（纯状态机，有单测）
    private var annotationDragBase: Annotation?    // 移动/调整标注时：按下前的状态
    private var annotationDragStart: CGPoint = .zero

    /// 一步历史的快照：只包含“文档内容”（选区 + 标注）。
    /// 工具栏/交互状态（当前工具、选中标注、色盘开关、方框/箭头各自的颜色线宽）不进历史，
    /// 撤销/重做不会回滚它们（工具栏管自己的状态）。
    private struct HistoryState: Equatable {
        var selection: CGRect
        var annotations: [Annotation]
    }
    private var history = HistoryStack<HistoryState>()   // 撤销/重做（PS 式，每步一快照）
    private var changeStartState: HistoryState?          // 当前手势/操作开始前的状态（松开时提交）

    /// 一种标注工具自己的属性（各工具独立，不共用）。
    /// lineWidth 的含义随工具：方框/箭头/画笔 = 线宽；文本 = 字号；马赛克 = 格子大小。
    private struct ToolStyle {
        var color: NSColor
        var lineWidth: CGFloat
    }
    private var toolStyles: [AnnotationTool: ToolStyle] = [
        .rectangle: ToolStyle(color: tShotDefaultAnnotationColor, lineWidth: 4),
        .arrow: ToolStyle(color: tShotDefaultAnnotationColor, lineWidth: 4),
        .brush: ToolStyle(color: tShotDefaultAnnotationColor, lineWidth: 6),
        .text: ToolStyle(color: tShotDefaultAnnotationColor, lineWidth: 24),
        .mosaic: ToolStyle(color: .white, lineWidth: 12)
    ]
    /// 文本工具的字体家族（系统字体菜单里选；选中文本标注时跟随它的字体）
    private var textFontFamily: String = NSFont.systemFont(ofSize: 24).familyName ?? "Helvetica Neue"
    private let fontButtonWidth: CGFloat = 88
    private let mosaicTypeButtonWidth: CGFloat = 64
    /// 上次使用的工具（属性区粘性展开但无工具无选中时，显示/编辑它那套属性）
    private var lastStyleTool: AnnotationTool = .rectangle

    // 取色器（内置 HSV 色盘；开/关状态在 session 里）
    private var pickerHue: CGFloat = 0
    private var pickerSaturation: CGFloat = 0.85
    private var pickerValue: CGFloat = 1
    private var wheelImage: NSImage?

    // 文本框原位编辑（NSTextView 覆盖在选区上，支持中文输入法）
    private var textEditor: NSTextView?
    private var textEditorRect: CGRect = .null

    /// 回车确认：把选区（视图坐标）和标注交出去
    var onConfirm: ((CGRect, [Annotation]) -> Void)?
    /// 点「保存」：把选区（视图坐标）和标注交出去（AppDelegate 存 PNG）
    var onSave: ((CGRect, [Annotation]) -> Void)?
    /// ESC / 右键取消
    var onCancel: (() -> Void)?

    init(frame frameRect: NSRect, screenshot: CGImage) {
        screenshotImage = NSImage(cgImage: screenshot, size: frameRect.size)
        screenshotCG = screenshot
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

        // 3. 标注（已落的 + 正在拖的）+ 选中标注的手柄
        for annotation in annotations {
            strokeAnnotation(annotation)
        }
        if let draft = draftAnnotation {
            strokeAnnotation(draft)
        }
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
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

        case .brush(let points):
            guard points.count >= 2 else { return }
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: points[0])
            for point in points.dropFirst() {
                path.line(to: point)
            }
            annotation.color.setStroke()
            path.stroke()

        case .text(let rect, let text, let family):
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            // lineWidth 对文本 = 字号
            TextBoxRenderer.draw(text: text, family: family, size: width, color: annotation.color, in: rect, context: context)

        case .mosaic(let rect):
            // lineWidth 对马赛克 = 格子大小
            drawMosaicPreview(in: rect, blockSize: width)
        }
    }

    /// 屏幕预览马赛克：从冻结截图取对应区域 → 缩小取样 → 最近邻放大
    private func drawMosaicPreview(in rect: CGRect, blockSize: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let viewSize = bounds.size
        guard viewSize.width > 0, viewSize.height > 0,
              rect.width >= 1, rect.height >= 1 else { return }
        let sx = CGFloat(screenshotCG.width) / viewSize.width
        let sy = CGFloat(screenshotCG.height) / viewSize.height
        // 视图（左下原点）→ 截图（左上原点）像素区
        let pixelRect = CGRect(
            x: rect.minX * sx,
            y: (viewSize.height - rect.maxY) * sy,
            width: rect.width * sx,
            height: rect.height * sy
        ).integral
        let imageBounds = CGRect(x: 0, y: 0, width: screenshotCG.width, height: screenshotCG.height)
        let clipped = pixelRect.intersection(imageBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              let source = screenshotCG.cropping(to: clipped) else { return }

        let blockPx = max(2, blockSize * sx)
        let smallWidth = max(1, Int((clipped.width / blockPx).rounded(.up)))
        let smallHeight = max(1, Int((clipped.height / blockPx).rounded(.up)))
        guard let smallContext = CGContext(
            data: nil,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        smallContext.interpolationQuality = .medium
        smallContext.draw(source, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let small = smallContext.makeImage() else { return }

        context.saveGState()
        context.interpolationQuality = .none
        context.draw(small, in: rect)
        context.restoreGState()
    }

    /// 选中标注的编辑手柄：方框四角小方块 / 箭头两端的圆点（拖尖端 = 像钟针一样转指向）
    private func drawAnnotationHandles(for annotation: Annotation) {
        switch annotation.shape {
        case .rectangle(let rect), .text(let rect, _, _), .mosaic(let rect):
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

        case .brush:
            break   // 画笔没有手柄，拖主体整体移动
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

    /// 各工具滑块的范围：方框/箭头/画笔 = 线宽，文本 = 字号，马赛克 = 格子大小
    private func sliderRange(for kind: AnnotationTool) -> ClosedRange<CGFloat> {
        switch kind {
        case .text: return 8...72
        case .mosaic: return 4...40
        default: return Self.minLineWidth...Self.maxLineWidth
        }
    }

    private func toolbarLayout() -> ToolbarLayout? {
        guard SelectionGeometry.isValid(selection) else { return nil }

        let showAttrs = session.showsAttributes
        let kind = styleKind()
        let showsColors = kind != .mosaic
        let showsFont = kind == .text
        let showsType = kind == .mosaic

        let toolsWidth = CGFloat(annotationTools.count) * toolWidth
            + CGFloat(annotationTools.count - 1) * toolSpacing
        let rightWidth = historyButtonWidth * 2 + rightButtonsGap * 2
            + saveButtonWidth + rightButtonsGap + confirmButtonWidth
        let toolsRowWidth = toolsWidth + rightBlockLeftGap + rightWidth

        let colorsWidth = showsColors
            ? CGFloat(annotationColors.count) * (colorDotSize + colorDotSpacing) - colorDotSpacing + 6 + colorDotSize
            : 0
        let fontBlockWidth = showsFont ? 6 + fontButtonWidth : 0
        let typeBlockWidth = showsType ? mosaicTypeButtonWidth : 0
        let attrsWidth = colorsWidth + fontBlockWidth + typeBlockWidth
            + 10 + sliderTrackWidth + 6 + sliderValueWidth
        let contentWidth = showAttrs ? max(attrsWidth, toolsRowWidth) : toolsRowWidth
        let totalWidth = toolbarPadding + contentWidth + toolbarPadding

        let rowHeight = toolbarRowHeight
        let contentHeight = showAttrs ? (rowHeight + toolbarRowGap + rowHeight) : rowHeight
        let height = toolbarPaddingV + contentHeight + toolbarPaddingV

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

        // 第一行（上）：工具按钮（方框 / 箭头 / 画笔 / 文本 / 马赛克）
        let topMidY = frame.maxY - toolbarPaddingV - rowHeight / 2
        var toolRects: [CGRect] = []
        var cursorX = frame.minX + toolbarPadding
        for _ in annotationTools {
            toolRects.append(CGRect(x: cursorX, y: topMidY - rowHeight / 2, width: toolWidth, height: rowHeight))
            cursorX += toolWidth + toolSpacing
        }

        // 第一行右侧：✓ 确认在最右，保存是它左边（从右数第二个）
        let confirmRect = CGRect(x: frame.maxX - toolbarPadding - confirmButtonWidth,
                                 y: topMidY - rowHeight / 2, width: confirmButtonWidth, height: rowHeight)
        let saveRect = CGRect(x: confirmRect.minX - rightButtonsGap - saveButtonWidth,
                              y: topMidY - rowHeight / 2, width: saveButtonWidth, height: rowHeight)
        let redoRect = CGRect(x: saveRect.minX - rightButtonsGap - historyButtonWidth,
                              y: topMidY - rowHeight / 2, width: historyButtonWidth, height: rowHeight)
        let undoRect = CGRect(x: redoRect.minX - rightButtonsGap - historyButtonWidth,
                              y: topMidY - rowHeight / 2, width: historyButtonWidth, height: rowHeight)

        // 第二行（下）：属性区 —— 颜色圆点 / 字体按钮（文本）/ 类型按钮（马赛克）/ 大小滑块
        var colorRects: [CGRect] = []
        var customColorRect: CGRect?
        var fontButtonRect: CGRect?
        var typeButtonRect: CGRect?
        var sliderTrackRect: CGRect?
        var sliderValueRect: CGRect?
        if showAttrs {
            let bottomMidY = frame.minY + toolbarPaddingV + rowHeight / 2
            var cx = frame.minX + toolbarPadding
            if showsColors {
                for _ in annotationColors {
                    colorRects.append(CGRect(x: cx, y: bottomMidY - colorDotSize / 2, width: colorDotSize, height: colorDotSize))
                    cx += colorDotSize + colorDotSpacing
                }
                cx -= colorDotSpacing

                cx += 6
                customColorRect = CGRect(x: cx, y: bottomMidY - colorDotSize / 2, width: colorDotSize, height: colorDotSize)
                cx += colorDotSize
            }
            if showsFont {
                cx += 6
                fontButtonRect = CGRect(x: cx, y: bottomMidY - 11, width: fontButtonWidth, height: 22)
                cx += fontButtonWidth
            }
            if showsType {
                typeButtonRect = CGRect(x: cx, y: bottomMidY - 11, width: mosaicTypeButtonWidth, height: 22)
                cx += mosaicTypeButtonWidth
            }
            cx += 10
            sliderTrackRect = CGRect(x: cx, y: bottomMidY - sliderTrackHeight / 2,
                                     width: sliderTrackWidth, height: sliderTrackHeight)
            cx += sliderTrackWidth + 6
            sliderValueRect = CGRect(x: cx, y: bottomMidY - 10, width: sliderValueWidth, height: 20)
        }

        return ToolbarLayout(
            frame: frame,
            toolRects: toolRects,
            colorRects: colorRects,
            customColorRect: customColorRect,
            fontButtonRect: fontButtonRect,
            typeButtonRect: typeButtonRect,
            sliderTrackRect: sliderTrackRect,
            sliderValueRect: sliderValueRect,
            undoRect: undoRect,
            redoRect: redoRect,
            saveRect: saveRect,
            confirmRect: confirmRect
        )
    }

    private func toolbarItem(at point: CGPoint, layout: ToolbarLayout) -> ToolbarItem? {
        if layout.confirmRect.contains(point) { return .confirm }
        if layout.saveRect.contains(point) { return .save }
        if layout.undoRect.contains(point) { return .undo }
        if layout.redoRect.contains(point) { return .redo }
        for (index, rect) in layout.toolRects.enumerated() where rect.contains(point) {
            return .tool(annotationTools[index])
        }
        for (index, rect) in layout.colorRects.enumerated() where rect.contains(point) {
            return .color(index)
        }
        if let rect = layout.customColorRect, rect.contains(point) {
            return .customColor
        }
        if let rect = layout.fontButtonRect, rect.contains(point) {
            return .font
        }
        if let rect = layout.typeButtonRect, rect.contains(point) {
            return .mosaicType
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
            let isActive = session.activeTool == annotationTools[index]
            let toolBackground = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            if isActive {
                NSColor.white.setFill()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
            }
            toolBackground.fill()
            drawToolIcon(annotationTools[index], in: rect, color: isActive ? .black : .white)
        }

        // 右侧最左两个：↶ 撤销 / ↷ 重做（不可用时变暗）
        let historyButtons: [(CGRect, String, Bool)] = [
            (layout.undoRect, "arrow.uturn.backward", history.canUndo),
            (layout.redoRect, "arrow.uturn.forward", history.canRedo)
        ]
        for (rect, symbolName, enabled) in historyButtons {
            let bg = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 1, alpha: enabled ? 0.15 : 0.06).setFill()
            bg.fill()
            drawSymbol(symbolName, in: rect, color: enabled ? .white : NSColor(calibratedWhite: 1, alpha: 0.28))
        }

        // 右侧：下载图标（保存，紧挨 ✓ 左边）/ ✓ 确认（最右，点完等同回车）
        let saveBackground = NSBezierPath(roundedRect: layout.saveRect, xRadius: 5, yRadius: 5)
        NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
        saveBackground.fill()
        drawDownloadIcon(in: layout.saveRect, color: .white)

        let confirmBackground = NSBezierPath(roundedRect: layout.confirmRect, xRadius: 5, yRadius: 5)
        NSColor.white.setFill()
        confirmBackground.fill()
        let check = NSBezierPath()
        check.move(to: CGPoint(x: layout.confirmRect.minX + 9, y: layout.confirmRect.midY + 1))
        check.line(to: CGPoint(x: layout.confirmRect.minX + 14, y: layout.confirmRect.midY - 4))
        check.line(to: CGPoint(x: layout.confirmRect.maxX - 8, y: layout.confirmRect.midY + 5))
        check.lineWidth = 2.2
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor.black.setStroke()
        check.stroke()

        // 当前正在用的属性（选中标注的类型 / 当前工具，各用各的）
        let style = currentStyle()

        // 预设颜色圆点
        for (index, rect) in layout.colorRects.enumerated() {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            annotationColors[index].setFill()
            dot.fill()
            if annotationColors[index].isEqual(style.color) {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                ring.lineWidth = 1.5
                NSColor.white.setStroke()
                ring.stroke()
            }
        }

        // 自定义颜色（色盘）按钮：显示当前颜色
        if let rect = layout.customColorRect {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            style.color.setFill()
            dot.fill()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = session.isPickerOpen ? 2.5 : 1.2
            (session.isPickerOpen ? NSColor.white : NSColor(calibratedWhite: 1, alpha: 0.7)).setStroke()
            ring.stroke()
            // 中间一个小「＋」，区别于纯色点
            drawCenteredText("+", in: rect, color: NSColor(calibratedWhite: 0, alpha: 0.65))
        }

        // 字体按钮（文本工具）：显示当前字体家族，点了弹系统字体菜单
        if let rect = layout.fontButtonRect {
            let bg = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
            bg.fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let title = NSAttributedString(string: textFontFamily, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ])
            title.draw(with: rect.insetBy(dx: 4, dy: max(0, (rect.height - title.size().height) / 2)),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }

        // 类型按钮（马赛克工具）：目前只有「马赛克」，点了弹类型菜单
        if let rect = layout.typeButtonRect {
            let bg = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 1, alpha: 0.15).setFill()
            bg.fill()
            drawCenteredText("马赛克", in: rect, color: .white, size: 11)
        }

        // 大小滑块（线宽 1–20 / 字号 8–72 / 格子大小 4–40，可拖）
        if let track = layout.sliderTrackRect {
            let trackPath = NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2)
            NSColor(calibratedWhite: 1, alpha: 0.25).setFill()
            trackPath.fill()

            let range = sliderRange(for: styleKind())
            let t = (style.lineWidth - range.lowerBound) / (range.upperBound - range.lowerBound)
            let clampedT = min(max(t, 0), 1)
            let knobX = track.minX + track.width * clampedT

            if clampedT > 0 {
                let fillRect = CGRect(x: track.minX, y: track.minY, width: knobX - track.minX, height: track.height)
                style.color.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2).fill()
            }

            let knob = NSBezierPath(ovalIn: CGRect(x: knobX - 7, y: track.midY - 7, width: 14, height: 14))
            NSColor.white.setFill()
            knob.fill()
            NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
            knob.lineWidth = 1
            knob.stroke()

            if let rect = layout.sliderValueRect {
                drawCenteredText(Self.formatLineWidth(style.lineWidth), in: rect,
                                 color: NSColor(calibratedWhite: 1, alpha: 0.9), size: 11)
            }
        }
    }

    /// 工具图标：方框（空心矩形）/ 箭头（斜向箭头），用贝塞尔画，不依赖字体符号
    private func drawToolIcon(_ tool: AnnotationTool, in rect: CGRect, color: NSColor) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        switch tool {
        case .rectangle:
            let box = CGRect(x: center.x - 7, y: center.y - 5.5, width: 14, height: 11)
            path.appendRect(box)
        case .arrow:
            let tail = CGPoint(x: center.x - 7, y: center.y - 6)
            let tip = CGPoint(x: center.x + 7, y: center.y + 6)
            path.move(to: tail)
            path.line(to: tip)
            if let head = AnnotationGeometry.arrowHeadPoints(from: tail, to: tip, lineWidth: 1.6) {
                path.move(to: head.left)
                path.line(to: tip)
                path.line(to: head.right)
            }
        case .brush:
            // 一笔波浪
            path.move(to: CGPoint(x: center.x - 8, y: center.y - 3))
            path.curve(to: CGPoint(x: center.x + 1, y: center.y + 1),
                       controlPoint1: CGPoint(x: center.x - 4, y: center.y + 7),
                       controlPoint2: CGPoint(x: center.x - 2, y: center.y - 6))
            path.curve(to: CGPoint(x: center.x + 8, y: center.y + 3),
                       controlPoint1: CGPoint(x: center.x + 4, y: center.y + 6),
                       controlPoint2: CGPoint(x: center.x + 5, y: center.y + 4))
        case .text:
            // 字母 T
            path.move(to: CGPoint(x: center.x - 6, y: center.y + 5.5))
            path.line(to: CGPoint(x: center.x + 6, y: center.y + 5.5))
            path.move(to: CGPoint(x: center.x, y: center.y + 5.5))
            path.line(to: CGPoint(x: center.x, y: center.y - 6))
        case .mosaic:
            // 棋盘格小方块
            let cells: [(CGFloat, CGFloat)] = [(0, 0), (2, 0), (1, 1), (0, 2), (2, 2)]
            let cellSide: CGFloat = 4
            let originX = center.x - 7
            let originY = center.y - 7
            for (ix, iy) in cells {
                path.appendRect(CGRect(x: originX + ix * 5, y: originY + iy * 5, width: cellSide, height: cellSide))
            }
            color.setFill()
            path.fill()
            return
        }
        color.setStroke()
        path.stroke()
    }

    /// 下载图标：向下箭头 + 底部托盘（保存按钮）
    private func drawDownloadIcon(in rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        // 竖杆 + 箭头
        path.move(to: CGPoint(x: cx, y: cy + 6))
        path.line(to: CGPoint(x: cx, y: cy - 2.5))
        path.move(to: CGPoint(x: cx - 4, y: cy + 2))
        path.line(to: CGPoint(x: cx, y: cy - 2.5))
        path.line(to: CGPoint(x: cx + 4, y: cy + 2))
        // 托盘（U 形）
        path.move(to: CGPoint(x: cx - 7, y: cy - 3.5))
        path.line(to: CGPoint(x: cx - 7, y: cy - 6.5))
        path.line(to: CGPoint(x: cx + 7, y: cy - 6.5))
        path.line(to: CGPoint(x: cx + 7, y: cy - 3.5))
        color.setStroke()
        path.stroke()
    }

    /// 用 SF Symbols 画符号图标并染色（撤销 / 重做）
    private func drawSymbol(_ name: String, in rect: CGRect, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let drawRect = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height)
        image.draw(in: drawRect)
    }

    private func drawCenteredText(_ text: String, in rect: CGRect, color: NSColor, size: CGFloat = 12) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    // MARK: - 色盘

    private func pickerLayout() -> PickerLayout? {
        guard session.isPickerOpen, let toolbar = toolbarLayout() else { return nil }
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
        // 从当前颜色（选中标注 / 当前工具自己的颜色）反推 HSV 作为起始位置
        if let rgb = currentStyle().color.usingColorSpace(.sRGB) {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            pickerHue = h
            pickerSaturation = s
            pickerValue = v
        }
        session.setPickerOpen(true)
        needsDisplay = true
    }

    private func pickColorFromWheel(_ point: CGPoint, layout: PickerLayout) {
        let hs = AnnotationGeometry.hueSaturation(
            inWheelAt: point,
            center: layout.wheelCenter,
            radius: layout.wheelRadius
        )
        pickerHue = hs.hue
        pickerSaturation = hs.saturation
        applyPickerColor()
    }

    private func pickValue(_ point: CGPoint, layout: PickerLayout) {
        pickerValue = AnnotationGeometry.brightness(inValueBarAt: point, rect: layout.valueRect)
        applyPickerColor()
    }

    private func applyPickerColor() {
        let rgb = AnnotationGeometry.rgbFromHSV(h: pickerHue, s: pickerSaturation, v: pickerValue)
        let color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        applyColor(color)
    }

    // MARK: - 属性 / 选中

    // MARK: - 属性（颜色 / 线宽；方框和箭头各记各的）

    /// 当前属性归属哪种工具：优先选中标注的类型，其次当前激活的工具，都没有就回退到“上次用的工具”
    /// （属性区已经展开但既无工具也无选中时，仍然显示并编辑上次那套属性）
    private func styleKind() -> AnnotationTool {
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
            switch annotations[index].shape {
            case .rectangle: return .rectangle
            case .arrow: return .arrow
            case .brush: return .brush
            case .text: return .text
            case .mosaic: return .mosaic
            }
        }
        if let active = session.activeTool { return active }
        return lastStyleTool
    }

    private func style(for tool: AnnotationTool) -> ToolStyle {
        toolStyles[tool] ?? ToolStyle(color: tShotDefaultAnnotationColor, lineWidth: 4)
    }

    private func setStyle(_ style: ToolStyle, for tool: AnnotationTool) {
        toolStyles[tool] = style
    }

    /// 工具栏属性区当前展示的样式
    private func currentStyle() -> ToolStyle {
        style(for: styleKind())
    }

    /// 改颜色：选中标注时改它（并记为该类型的当前属性），否则改当前工具的默认
    private func applyColor(_ color: NSColor) {
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
            annotations[index].color = color
        }
        let kind = styleKind()
        var style = style(for: kind)
        style.color = color
        setStyle(style, for: kind)
        needsDisplay = true
    }

    /// 改线宽：同上（范围夹在 minLineWidth...maxLineWidth）
    private func applyLineWidth(_ width: CGFloat) {
        let kind = styleKind()
        let range = sliderRange(for: kind)
        let clamped = min(max(width, range.lowerBound), range.upperBound)
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
            annotations[index].lineWidth = clamped
        }
        var style = style(for: kind)
        style.lineWidth = clamped
        setStyle(style, for: kind)
        needsDisplay = true
    }

    private func selectAnnotation(_ index: Int) {
        guard annotations.indices.contains(index) else { return }
        session.selectAnnotation(at: index, count: annotations.count)
        syncStyleFromSelectedAnnotation()
        needsDisplay = true
    }

    /// 让该类型自己的属性跟随选中的标注（切回另一种类型时还是它自己的属性）
    private func syncStyleFromSelectedAnnotation() {
        guard let index = session.selectedAnnotationIndex, annotations.indices.contains(index) else { return }
        let annotation = annotations[index]
        let kind: AnnotationTool
        switch annotation.shape {
        case .rectangle: kind = .rectangle
        case .arrow: kind = .arrow
        case .brush: kind = .brush
        case .text(_, _, let family):
            kind = .text
            textFontFamily = family
        case .mosaic: kind = .mosaic
        }
        lastStyleTool = kind
        setStyle(ToolStyle(color: annotation.color, lineWidth: annotation.lineWidth), for: kind)
    }

    // MARK: - 撤销 / 重做（PS 式历史）

    private func currentHistoryState() -> HistoryState {
        HistoryState(selection: selection, annotations: annotations)
    }

    /// 提交一次变更：before 为操作前状态；与当前相同则被历史栈忽略
    private func commitChange(from before: HistoryState) {
        history.commit(before: before, after: currentHistoryState())
        needsDisplay = true
    }

    private func applyHistoryState(_ state: HistoryState) {
        // 只替换文档内容；工具/选中/颜色线宽/色盘等工具栏状态一律不动
        selection = state.selection
        annotations = state.annotations
        // 唯一例外：选中的那个标注被撤没了 → 清掉选中（避免指向不存在的下标）
        if let index = session.selectedAnnotationIndex, !annotations.indices.contains(index) {
            session.setSelectedAnnotation(nil)
        }
        draftAnnotation = nil
        annotationDragBase = nil
        mode = .none
        needsDisplay = true
    }

    private func undo() {
        guard let previous = history.undo(current: currentHistoryState()) else { return }
        applyHistoryState(previous)
    }

    private func redo() {
        guard let next = history.redo(current: currentHistoryState()) else { return }
        applyHistoryState(next)
    }

    private func sliderHitRect(_ track: CGRect) -> CGRect {
        track.insetBy(dx: -6, dy: -12)
    }

    private func setLineWidth(from point: CGPoint, track: CGRect) {
        guard track.width > 0 else { return }
        let range = sliderRange(for: styleKind())
        let t = min(max((point.x - track.minX) / track.width, 0), 1)
        let raw = range.lowerBound + t * (range.upperBound - range.lowerBound)
        // 按 0.5 取整，免得数值出现一长串小数
        applyLineWidth((raw * 2).rounded() / 2)
    }

    private static func formatLineWidth(_ width: CGFloat) -> String {
        let rounded = (width * 2).rounded() / 2
        if rounded == rounded.rounded() {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", rounded)
    }

    private func handleToolbarClick(_ item: ToolbarItem) {
        switch item {
        case .tool(let tool):
            lastStyleTool = tool
            session.clickTool(tool)
        case .color(let index):
            guard annotationColors.indices.contains(index) else { return }
            let before = currentHistoryState()
            applyColor(annotationColors[index])
            session.didPickPreset()
            commitChange(from: before)
        case .font:
            if let rect = toolbarLayout()?.fontButtonRect {
                showFontMenu(from: rect)
            }
        case .mosaicType:
            if let rect = toolbarLayout()?.typeButtonRect {
                showMosaicTypeMenu(from: rect)
            }
        case .customColor:
            if session.isPickerOpen {
                session.setPickerOpen(false)
            } else {
                openPicker()
            }
        case .undo:
            undo()
        case .redo:
            redo()
        case .save:
            save()
        case .confirm:
            confirm()
        }
        needsDisplay = true
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))

        // 文本框正在编辑：点到外面 = 收下文字结束编辑，这一下先不干别的
        if textEditor != nil {
            endTextEditing(commit: true)
            return
        }

        // ⓪ 色盘优先
        if session.isPickerOpen, let picker = pickerLayout() {
            let center = picker.wheelCenter
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= picker.wheelRadius + 2 {
                mode = .pickerWheel
                changeStartState = currentHistoryState()
                pickColorFromWheel(point, layout: picker)
                return
            }
            if picker.valueRect.insetBy(dx: -4, dy: 0).contains(point) {
                mode = .pickerValue
                changeStartState = currentHistoryState()
                pickValue(point, layout: picker)
                return
            }
            if picker.frame.contains(point) {
                return   // 面板空白处：吞掉
            }
            // 点在面板外：色盘收起；点在「＋」按钮上只收起并消耗这次点击（避免又 toggle 打开）
            let onCustomColorButton = toolbarLayout()?.customColorRect?.contains(point) ?? false
            let consumed = session.consumeOutsideClickWhilePickerOpen(onCustomColorButton: onCustomColorButton)
            needsDisplay = true
            if consumed { return }
            // 其余情况继续按正常流程处理这次点击
        }

        // ① 工具栏按钮 / 粗细滑块
        if let layout = toolbarLayout() {
            if let item = toolbarItem(at: point, layout: layout) {
                handleToolbarClick(item)
                return
            }
            if let track = layout.sliderTrackRect, sliderHitRect(track).contains(point) {
                session.didPickPreset()          // 拖滑块也收起色盘
                mode = .widthSlider
                changeStartState = currentHistoryState()
                setLineWidth(from: point, track: track)
                return
            }
        }

        // ② 选中标注的手柄：不论工具是否激活，抓住手柄就能拉伸/改大小（画的优先级让给手柄）
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
            if let handle = annotationHandle(at: point, for: annotations[index]) {
                changeStartState = currentHistoryState()
                mode = .resizingAnnotation(handle)
                annotationDragBase = annotations[index]
                return
            }
        }

        // ③ 选着工具时：在选区内按下 → 按当前工具效果画新标注（可以压着旧标注画，比如在马赛克上写文本）
        //    —— 工具激活期间"拖动 = 画"，想移动/点选旧标注先再点一次工具按钮取消它
        if let tool = session.activeTool, !selection.isNull, selection.contains(point) {
            lastStyleTool = tool
            mode = .drawingAnnotation
            anchor = point
            let shape: Annotation.Shape
            switch tool {
            case .rectangle:
                shape = .rectangle(CGRect(origin: point, size: .zero))
            case .arrow:
                shape = .arrow(from: point, to: point)
            case .brush:
                shape = .brush(points: [point])
            case .text, .mosaic:
                shape = .rectangle(CGRect(origin: point, size: .zero))   // 拖出框，松手时转文本编辑/马赛克
            }
            let style = style(for: tool)
            draftAnnotation = Annotation(
                shape: shape,
                color: style.color,
                lineWidth: style.lineWidth
            )
            return
        }

        // ③.5 没选工具：点中已有标注主体 → 选中并拖动它
        if session.activeTool == nil {
            for index in annotations.indices.reversed() {
                if annotationBodyHit(at: point, annotation: annotations[index]) {
                    selectAnnotation(index)
                    changeStartState = currentHistoryState()
                    mode = .movingAnnotation
                    annotationDragBase = annotations[index]
                    annotationDragStart = point
                    return
                }
            }
        }

        // ④ 点到空白：取消选中标注
        session.deselectAnnotation()

        // ⑤ 已经开始标注（有标注存在）→ 大选区锁定：不允许移动 / 拉伸 / 重新框选
        if !annotations.isEmpty {
            needsDisplay = true
            return
        }

        // ⑥ 还没开始标注：选区可以移动 / 拉伸 / 重新框
        if !selection.isNull {
            switch SelectionGeometry.hitTest(point, in: selection) {
            case .handle(let handle):
                changeStartState = currentHistoryState()
                mode = .resizing(handle)
                resizeBaseRect = selection
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .inside:
                changeStartState = currentHistoryState()
                mode = .moving
                moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .outside:
                break
            }
        }

        // ⑦ 空白处（或选区外）按下 → 重新拉一个选区
        mode = .creating
        anchor = point
        selection = CGRect(origin: point, size: .zero)
        annotations.removeAll()
        draftAnnotation = nil
        session.resetAll()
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
        case .widthSlider:
            if let track = toolbarLayout()?.sliderTrackRect { setLineWidth(from: point, track: track) }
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
            if let index = session.selectedAnnotationIndex, annotations.indices.contains(index),
               let base = annotationDragBase, !isAnnotationUsable(annotations[index]) {
                annotations[index] = base
            }
        case .pickerWheel, .pickerValue, .widthSlider:
            break
        case .none:
            break
        }
        let finishedMode = mode
        mode = .none

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            selection = .null
            annotations.removeAll()
            session.resetAll()
            history.reset()
            changeStartState = nil
        }

        if case .creating = finishedMode {
            // 重新拉了选区：作为新历史的起点（旧历史清空）
            history.reset()
            changeStartState = nil
        } else if let before = changeStartState {
            commitChange(from: before)          // 没实际变化会自动忽略
            changeStartState = nil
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
        case .brush(let points):
            var updated = points
            if let last = updated.last, hypot(inner.x - last.x, inner.y - last.y) >= 1.5 {
                updated.append(inner)
            }
            draft.shape = .brush(points: updated)
        case .text, .mosaic:
            break
        }
        draftAnnotation = draft
    }

    /// 松手：够大才落成正式标注，并让它保持选中（焦点留在刚画的标注上）
    private func finishDraft() {
        guard let draft = draftAnnotation else { return }
        draftAnnotation = nil

        // 文本工具：拖出的框 → 原地进入文字编辑（写完才落成标注）
        if session.activeTool == .text, case .rectangle(let rect) = draft.shape {
            if rect.width >= 20, rect.height >= 14 {
                beginTextEditing(in: rect)
            }
            return
        }

        // 马赛克工具：拖动时是矩形预览，落成马赛克区域
        var finalDraft = draft
        if session.activeTool == .mosaic, case .rectangle(let rect) = draft.shape {
            finalDraft.shape = .mosaic(rect: rect)
        }

        guard isAnnotationUsable(finalDraft) else { return }
        let before = currentHistoryState()
        annotations.append(finalDraft)
        session.didAddAnnotation(at: annotations.count - 1)
        syncStyleFromSelectedAnnotation()
        commitChange(from: before)
    }

    private func isAnnotationUsable(_ annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .arrow(let tail, let tip):
            return hypot(tip.x - tail.x, tip.y - tail.y) >= 5
        case .brush(let points):
            guard points.count >= 2 else { return false }
            var length: CGFloat = 0
            for index in 0..<(points.count - 1) {
                length += hypot(points[index + 1].x - points[index].x, points[index + 1].y - points[index].y)
            }
            return length >= 3
        case .text(let rect, let text, _):
            return rect.width >= 8 && rect.height >= 8 && !text.isEmpty
        case .mosaic(let rect):
            return rect.width >= 3 && rect.height >= 3
        }
    }

    private func annotationHandle(at point: CGPoint, for annotation: Annotation) -> AnnotationHandle? {
        switch annotation.shape {
        case .rectangle(let rect), .text(let rect, _, _), .mosaic(let rect):
            return AnnotationGeometry.rectHandle(at: point, in: rect)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.arrowHandle(at: point, from: tail, to: tip)
        case .brush:
            return nil
        }
    }

    private func annotationBodyHit(at point: CGPoint, annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect), .text(let rect, _, _), .mosaic(let rect):
            return AnnotationGeometry.hitTestRect(at: point, in: rect)
        case .arrow(let tail, let tip):
            return AnnotationGeometry.hitTestArrow(at: point, from: tail, to: tip, lineWidth: annotation.lineWidth)
        case .brush(let points):
            return AnnotationGeometry.hitTestBrush(at: point, points: points, lineWidth: annotation.lineWidth)
        }
    }

    /// 平移选中标注（坐标夹在选区内）
    private func moveAnnotation(to point: CGPoint) {
        guard let index = session.selectedAnnotationIndex, annotations.indices.contains(index),
              let base = annotationDragBase else { return }
        let dx = point.x - annotationDragStart.x
        let dy = point.y - annotationDragStart.y

        switch base.shape {
        case .rectangle(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .rectangle(moved)
        case .text(let rect, let text, let family):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .text(rect: moved, text: text, fontFamily: family)
        case .mosaic(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .mosaic(rect: moved)
        case .arrow(let tail, let tip):
            let moved = AnnotationGeometry.movedArrow(tail: tail, tip: tip,
                                                       delta: CGSize(width: dx, height: dy),
                                                       within: selection)
            annotations[index].shape = .arrow(from: moved.tail, to: moved.tip)
        case .brush(let points):
            annotations[index].shape = .brush(points: AnnotationGeometry.movedPoints(
                points, delta: CGSize(width: dx, height: dy), within: selection
            ))
        }
    }

    /// 拖标注手柄：方框改角（改大小/坐标）、箭头改两端（拖尖端 = 像钟针一样转指向，同时可改长度）
    private func resizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let index = session.selectedAnnotationIndex, annotations.indices.contains(index),
              let base = annotationDragBase else { return }
        let p = clampedToSelection(point)

        switch (base.shape, handle) {
        case (.rectangle(let rect), _):
            annotations[index].shape = .rectangle(AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.text(let rect, let text, let family), _):
            annotations[index].shape = .text(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p),
                                             text: text, fontFamily: family)
        case (.mosaic(let rect), _):
            annotations[index].shape = .mosaic(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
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
        // ⌘Z 撤销 / ⇧⌘Z 重做
        if event.modifierFlags.contains(.command), event.keyCode == 6 {
            if event.modifierFlags.contains(.shift) {
                redo()
            } else {
                undo()
            }
            return
        }
        // 方向键：平移当前焦点（选中标注优先；否则移动选区）；按住 Shift 一次 10 点
        if let delta = AnnotationGeometry.nudgeDelta(keyCode: event.keyCode) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            nudgeFocused(dx: delta.width * step, dy: delta.height * step)
            return
        }
        switch event.keyCode {
        case 53:          // ESC
            onCancel?()
        case 36, 76:      // 回车 / 小键盘回车
            confirm()
        default:
            super.keyDown(with: event)
        }
    }

    /// 方向键平移：选中标注 → 移动标注；否则 → 移动选区（分别夹在选区 / 屏幕内）
    private func nudgeFocused(dx: CGFloat, dy: CGFloat) {
        let before = currentHistoryState()
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index) {
            switch annotations[index].shape {
            case .rectangle(let rect):
                let moved = SelectionGeometry.moved(rect: rect,
                                                    to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                    grabOffset: .zero, bounds: selection)
                annotations[index].shape = .rectangle(moved)
            case .text(let rect, let text, let family):
                let moved = SelectionGeometry.moved(rect: rect,
                                                    to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                    grabOffset: .zero, bounds: selection)
                annotations[index].shape = .text(rect: moved, text: text, fontFamily: family)
            case .mosaic(let rect):
                let moved = SelectionGeometry.moved(rect: rect,
                                                    to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                    grabOffset: .zero, bounds: selection)
                annotations[index].shape = .mosaic(rect: moved)
            case .arrow(let tail, let tip):
                let moved = AnnotationGeometry.movedArrow(tail: tail, tip: tip,
                                                          delta: CGSize(width: dx, height: dy),
                                                          within: selection)
                annotations[index].shape = .arrow(from: moved.tail, to: moved.tip)
            case .brush(let points):
                annotations[index].shape = .brush(points: AnnotationGeometry.movedPoints(
                    points, delta: CGSize(width: dx, height: dy), within: selection
                ))
            }
            commitChange(from: before)
            needsDisplay = true
            return
        }
        // 已经开始标注（有标注存在）→ 大选区锁定，方向键也不挪选区
        guard !selection.isNull, annotations.isEmpty else { return }
        selection = SelectionGeometry.moved(rect: selection,
                                            to: CGPoint(x: selection.minX + dx, y: selection.minY + dy),
                                            grabOffset: .zero, bounds: bounds)
        commitChange(from: before)
        needsDisplay = true
    }

    private func confirm() {
        guard SelectionGeometry.isValid(selection) else { return }
        onConfirm?(selection, annotations)
    }

    /// 点「保存」：把选区 + 标注交出去（AppDelegate 负责落盘 PNG）
    private func save() {
        guard SelectionGeometry.isValid(selection) else { return }
        onSave?(selection, annotations)
    }

    // MARK: - 字体 / 马赛克类型 / 文本编辑

    /// 弹系统字体家族菜单：选中后改文本标注（或文本工具）的字体
    private func showFontMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = textFontFamily
        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            let item = NSMenuItem(title: family, action: #selector(selectFontFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = family
            item.state = (family == current) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectFontFromMenu(_ sender: NSMenuItem) {
        guard let family = sender.representedObject as? String else { return }
        applyFontFamily(family)
    }

    /// 换字体：选中文本标注时改它；同时成为文本工具的当前字体
    private func applyFontFamily(_ family: String) {
        let before = currentHistoryState()
        if let index = session.selectedAnnotationIndex, annotations.indices.contains(index),
           case .text(let rect, let text, _) = annotations[index].shape {
            annotations[index].shape = .text(rect: rect, text: text, fontFamily: family)
        }
        textFontFamily = family
        commitChange(from: before)
        needsDisplay = true
    }

    /// 模糊类型菜单：目前只有「马赛克」（勾选态）
    private func showMosaicTypeMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let item = NSMenuItem(title: "马赛克", action: #selector(selectMosaicTypeFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.state = .on
        menu.addItem(item)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectMosaicTypeFromMenu(_ sender: NSMenuItem) {
        needsDisplay = true
    }

    /// 在 rect 处放一个覆盖式文字编辑框开始编辑（NSTextView，支持中文输入法）
    private func beginTextEditing(in rect: CGRect) {
        endTextEditing(commit: false)
        let textStyle = style(for: .text)
        let editor = TextEditorView(frame: rect)
        editor.owner = self
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainerInset = NSSize(width: 2, height: 2)
        editor.textContainer?.lineFragmentPadding = 2
        editor.textContainer?.widthTracksTextView = true
        editor.font = TextBoxRenderer.font(family: textFontFamily, size: textStyle.lineWidth)
        editor.textColor = textStyle.color
        editor.insertionPointColor = textStyle.color
        editor.drawsBackground = true
        editor.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.88)
        editor.string = ""
        addSubview(editor)
        textEditor = editor
        textEditorRect = rect
        window?.makeFirstResponder(editor)
    }

    /// 结束文字编辑：commit=true 时非空文字落成文本标注（记历史），空文本丢弃
    private func endTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        let rect = textEditorRect
        let text = editor.string
        editor.removeFromSuperview()
        textEditor = nil
        textEditorRect = .null
        window?.makeFirstResponder(self)
        needsDisplay = true

        guard commit, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let textStyle = style(for: .text)
        let before = currentHistoryState()
        let annotation = Annotation(
            shape: .text(rect: rect, text: text, fontFamily: textFontFamily),
            color: textStyle.color,
            lineWidth: textStyle.lineWidth
        )
        annotations.append(annotation)
        session.didAddAnnotation(at: annotations.count - 1)
        syncStyleFromSelectedAnnotation()
        commitChange(from: before)
    }

    /// 文字编辑框按 Esc：收下文字结束编辑（不是取消整个截图）
    fileprivate func finishTextEditingFromEditor() {
        endTextEditing(commit: true)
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

/// 覆盖在选区上的文字编辑框：Esc = 结束编辑并保留文字
private final class TextEditorView: NSTextView {
    weak var owner: SelectionView?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {          // Esc
            owner?.finishTextEditingFromEditor()
            return
        }
        super.keyDown(with: event)
    }
}
