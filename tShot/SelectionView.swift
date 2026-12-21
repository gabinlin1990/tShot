import Cocoa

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

    // 标注工具的可选项
    private let annotationTools: [AnnotationTool] = [.rectangle, .arrow, .brush, .text, .mosaic]
    private let annotationColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)    // 白
    ]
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
    private var session = AnnotationSession()      // 工具 / 选中标注 id / 色盘开关（纯状态机，有单测）
    private var annotationDragBase: Annotation?    // 移动/调整标注时：按下前的状态
    private var annotationDragStart: CGPoint = .zero

    /// 当前选中的标注下标：按稳定 id 现查（不存下标，增删/撤销都不会错位）
    private var selectedAnnotationIndex: Int? {
        guard let id = session.selectedAnnotationID else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    /// 撤销/重做快照（文档内容：选区 + 标注）。
    /// 工具栏/交互状态（当前工具、选中标注、色盘开关、各工具属性）不进历史，撤销/重做不会回滚它们。
    private var history = HistoryStack<AnnotationDocument>()   // 每步一快照（PS 式）
    private var changeStartState: AnnotationDocument?          // 当前手势/操作开始前的状态（松开时提交）

    /// 每种标注工具自己的属性（颜色 + 线宽语义随工具）+ 字体家族 + 上次用的工具（纯状态，有单测）
    private var styleStore = ToolStyleStore()

    // 取色器（内置 HSV 色盘；开/关状态在 session 里）
    private var pickerHue: CGFloat = 0
    private var pickerSaturation: CGFloat = 0.85
    private var pickerValue: CGFloat = 1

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

        // 3. 标注（已落的 + 正在拖的）走统一画笔（和导出同一份实现）+ 选中标注的手柄
        if let context = NSGraphicsContext.current?.cgContext {
            let mosaic = previewMosaicSource()
            AnnotationPainter.draw(annotations, mosaic: mosaic, in: context)
            if let draft = draftAnnotation {
                AnnotationPainter.draw(draft, mosaic: mosaic, in: context)
            }
        }
        if let index = selectedAnnotationIndex {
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

        // 7. 工具栏 + 色盘（绘制交给 SelectionToolbarPainter，纯 UI 装饰、不进导出图）
        if let layout = toolbarLayout() {
            let state = SelectionToolbarRenderState(
                activeTool: session.activeTool,
                canUndo: history.canUndo,
                canRedo: history.canRedo,
                style: currentStyle(),
                styleKind: styleKind(),
                isPickerOpen: session.isPickerOpen,
                textFontFamily: styleStore.textFontFamily
            )
            SelectionToolbarPainter.drawToolbar(layout, tools: annotationTools, colors: annotationColors, state: state)
        }
        if let picker = pickerLayout() {
            SelectionToolbarPainter.drawPicker(picker, hue: pickerHue, saturation: pickerSaturation, value: pickerValue)
        }
    }

    /// 预览的马赛克源：整屏冻结截图 + 「视图坐标 → 源图像素（左上原点）」映射
    private func previewMosaicSource() -> AnnotationPainter.MosaicSource? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let sx = CGFloat(screenshotCG.width) / bounds.width
        let sy = CGFloat(screenshotCG.height) / bounds.height
        return AnnotationPainter.MosaicSource(
            image: screenshotCG,
            viewToImage: CGAffineTransform(a: sx, b: 0, c: 0, d: -sy,
                                           tx: 0, ty: bounds.height * sy)
        )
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

    private func toolbarLayout() -> SelectionToolbarLayout? {
        SelectionToolbarLayout.make(
            selection: selection,
            bounds: bounds,
            showsAttributes: session.showsAttributes,
            styleKind: styleKind(),
            toolCount: annotationTools.count,
            colorCount: annotationColors.count
        )
    }

    // MARK: - 色盘

    private func pickerLayout() -> SelectionPickerLayout? {
        guard session.isPickerOpen, let toolbar = toolbarLayout() else { return nil }
        return SelectionPickerLayout.make(toolbarFrame: toolbar.frame, bounds: bounds)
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

    private func pickColorFromWheel(_ point: CGPoint, layout: SelectionPickerLayout) {
        let hs = AnnotationGeometry.hueSaturation(
            inWheelAt: point,
            center: layout.wheelCenter,
            radius: layout.wheelRadius
        )
        pickerHue = hs.hue
        pickerSaturation = hs.saturation
        applyPickerColor()
    }

    private func pickValue(_ point: CGPoint, layout: SelectionPickerLayout) {
        pickerValue = AnnotationGeometry.brightness(inValueBarAt: point, rect: layout.valueRect)
        applyPickerColor()
    }

    private func applyPickerColor() {
        let rgb = AnnotationGeometry.rgbFromHSV(h: pickerHue, s: pickerSaturation, v: pickerValue)
        let color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        applyColor(color)
    }

    // MARK: - 属性 / 选中

    /// 当前属性归属哪种工具：选中标注的类型优先，其次当前激活的工具，都没有就回退到「上次用的工具」
    /// （属性区已经展开但既无工具也无选中时，仍然显示并编辑上次那套属性）
    private func styleKind() -> AnnotationTool {
        let selectedKind = selectedAnnotationIndex.map { ToolStyleStore.kind(of: annotations[$0].shape) }
        return styleStore.styleKind(selectedKind: selectedKind, activeTool: session.activeTool)
    }

    private func style(for tool: AnnotationTool) -> ToolStyle {
        styleStore.style(for: tool)
    }

    /// 工具栏属性区当前展示的样式
    private func currentStyle() -> ToolStyle {
        styleStore.style(for: styleKind())
    }

    /// 改颜色：选中标注时改它（并记为该类型的当前属性），否则改当前工具的默认
    private func applyColor(_ color: NSColor) {
        if let index = selectedAnnotationIndex {
            annotations[index].color = color
        }
        styleStore.setColor(color, for: styleKind())
        needsDisplay = true
    }

    /// 改线宽 / 字号 / 格子大小：同上（夹在该工具自己的滑块范围内）
    private func applyLineWidth(_ width: CGFloat) {
        let kind = styleKind()
        let clamped = styleStore.setLineWidth(width, for: kind)
        if let index = selectedAnnotationIndex {
            annotations[index].lineWidth = clamped
        }
        needsDisplay = true
    }

    private func selectAnnotation(_ index: Int) {
        guard annotations.indices.contains(index) else { return }
        session.selectAnnotation(id: annotations[index].id)
        syncStyleFromSelectedAnnotation()
        needsDisplay = true
    }

    /// 让该类型自己的属性跟随选中的标注（切回另一种类型时还是它自己的属性）
    private func syncStyleFromSelectedAnnotation() {
        guard let index = selectedAnnotationIndex else { return }
        styleStore.adopt(annotations[index])
    }

    // MARK: - 撤销 / 重做（PS 式历史）

    private func currentHistoryState() -> AnnotationDocument {
        AnnotationDocument(selection: selection, annotations: annotations)
    }

    /// 手势/拖动开始：记下操作前的文档快照，结束时用 `endEdit()` 提交（没变化会被历史栈忽略）
    private func beginEdit() {
        changeStartState = currentHistoryState()
    }

    /// 手势/拖动结束：提交自 `beginEdit()` 以来的变更
    private func endEdit() {
        guard let before = changeStartState else { return }
        changeStartState = nil
        commitChange(from: before)
    }

    /// 一次性编辑（点按钮改颜色、落成标注、方向键微调等）：前后各取一次快照提交
    private func performEdit(_ body: () -> Void) {
        let before = currentHistoryState()
        body()
        commitChange(from: before)
    }

    /// 提交一次变更：before 为操作前状态；与当前相同则被历史栈忽略
    private func commitChange(from before: AnnotationDocument) {
        history.commit(before: before, after: currentHistoryState())
        needsDisplay = true
    }

    private func applyHistoryState(_ state: AnnotationDocument) {
        // 只替换文档内容；工具/选中/颜色线宽/色盘等工具栏状态一律不动
        selection = state.selection
        annotations = state.annotations
        // 唯一例外：选中的那个标注被撤没了 → 清掉选中（按稳定 id 判断，不受数组顺序影响）
        if let id = session.selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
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

    private func setLineWidth(from point: CGPoint, track: CGRect) {
        guard track.width > 0 else { return }
        let range = ToolStyleStore.sliderRange(for: styleKind())
        let t = min(max((point.x - track.minX) / track.width, 0), 1)
        let raw = range.lowerBound + t * (range.upperBound - range.lowerBound)
        // 按 0.5 取整，免得数值出现一长串小数
        applyLineWidth((raw * 2).rounded() / 2)
    }

    private func handleToolbarClick(_ item: SelectionToolbarItem) {
        switch item {
        case .tool(let tool):
            styleStore.noteUsed(tool)
            session.clickTool(tool)
        case .color(let index):
            guard annotationColors.indices.contains(index) else { return }
            performEdit {
                applyColor(annotationColors[index])
                session.didPickPreset()
            }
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
                beginEdit()
                pickColorFromWheel(point, layout: picker)
                return
            }
            if picker.valueRect.insetBy(dx: -4, dy: 0).contains(point) {
                mode = .pickerValue
                beginEdit()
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
            if let item = layout.item(at: point, tools: annotationTools) {
                handleToolbarClick(item)
                return
            }
            if let hit = layout.sliderHitRect(), hit.contains(point), let track = layout.sliderTrackRect {
                session.didPickPreset()          // 拖滑块也收起色盘
                mode = .widthSlider
                beginEdit()
                setLineWidth(from: point, track: track)
                return
            }
        }

        // ② 选中标注的手柄：不论工具是否激活，抓住手柄就能拉伸/改大小（画的优先级让给手柄）
        if let index = selectedAnnotationIndex {
            if let handle = annotationHandle(at: point, for: annotations[index]) {
                beginEdit()
                mode = .resizingAnnotation(handle)
                annotationDragBase = annotations[index]
                return
            }
        }

        // ③ 选着工具时：在选区内按下 → 按当前工具效果画新标注（可以压着旧标注画，比如在马赛克上写文本）
        //    —— 工具激活期间"拖动 = 画"，想移动/点选旧标注先再点一次工具按钮取消它
        if let tool = session.activeTool, !selection.isNull, selection.contains(point) {
            styleStore.noteUsed(tool)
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
                    beginEdit()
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
                beginEdit()
                mode = .resizing(handle)
                resizeBaseRect = selection
                annotations.removeAll()
                draftAnnotation = nil
                return
            case .inside:
                beginEdit()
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
            if let index = selectedAnnotationIndex,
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
        } else {
            endEdit()                           // 没实际变化会自动忽略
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
        performEdit {
            annotations.append(finalDraft)
            session.didAddAnnotation(id: finalDraft.id)
            syncStyleFromSelectedAnnotation()
        }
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
        guard let index = selectedAnnotationIndex,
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
        guard let index = selectedAnnotationIndex,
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
        if let index = selectedAnnotationIndex {
            performEdit {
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
            }
            needsDisplay = true
            return
        }
        // 已经开始标注（有标注存在）→ 大选区锁定，方向键也不挪选区
        guard !selection.isNull, annotations.isEmpty else { return }
        performEdit {
            selection = SelectionGeometry.moved(rect: selection,
                                                to: CGPoint(x: selection.minX + dx, y: selection.minY + dy),
                                                grabOffset: .zero, bounds: bounds)
        }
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
        let current = styleStore.textFontFamily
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
        performEdit {
            if let index = selectedAnnotationIndex,
               case .text(let rect, let text, _) = annotations[index].shape {
                annotations[index].shape = .text(rect: rect, text: text, fontFamily: family)
            }
            styleStore.setTextFontFamily(family)
        }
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
        editor.font = TextBoxRenderer.font(family: styleStore.textFontFamily, size: textStyle.lineWidth)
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
        let annotation = Annotation(
            shape: .text(rect: rect, text: text, fontFamily: styleStore.textFontFamily),
            color: textStyle.color,
            lineWidth: textStyle.lineWidth
        )
        performEdit {
            annotations.append(annotation)
            session.didAddAnnotation(id: annotation.id)
            syncStyleFromSelectedAnnotation()
        }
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
