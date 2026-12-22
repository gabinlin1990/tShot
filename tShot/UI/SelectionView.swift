import Cocoa

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
/// 几何计算都在 `SelectionGeometry` / `AnnotationGeometry` 里（纯函数，有单测）。
class SelectionView: NSView {
    enum DragMode {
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
    let annotationTools: [AnnotationTool] = [.rectangle, .arrow, .brush, .text, .mosaic]
    let annotationColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)    // 白
    ]

    /// 冻结屏低内存快照：显示用降采样预览，取色 / 放大镜 / 裁剪按需解码原图方块
    let snapshot: ScreenSnapshot
    let screenshotImage: NSImage

    var mode: DragMode = .none

    var anchor: CGPoint = .zero            // 创建选区/标注时的起点
    var selection: CGRect = .null          // 当前选区（视图坐标）
    var moveGrabOffset: CGPoint = .zero    // 移动选区时：鼠标相对选区左下角的偏移
    var resizeBaseRect: CGRect = .null     // 拉伸选区时：按下那一刻的选区

    // 标注
    var annotations: [Annotation] = []
    var draftAnnotation: Annotation?       // 正在拖的新标注
    var session = AnnotationSession()      // 工具 / 选中标注 id / 色盘开关（纯状态机，有单测）
    var annotationDragBase: Annotation?    // 移动/调整标注时：按下前的状态
    var annotationDragStart: CGPoint = .zero

    /// 当前选中的标注下标：按稳定 id 现查（不存下标，增删/撤销都不会错位）
    var selectedAnnotationIndex: Int? {
        guard let id = session.selectedAnnotationID else { return nil }
        return annotations.firstIndex { $0.id == id }
    }

    /// 撤销/重做快照（文档内容：选区 + 标注）。
    /// 工具栏/交互状态（当前工具、选中标注、色盘开关、各工具属性）不进历史，撤销/重做不会回滚它们。
    var history = HistoryStack<AnnotationDocument>()   // 每步一快照（PS 式）
    var changeStartState: AnnotationDocument?          // 当前手势/操作开始前的状态（松开时提交）

    /// 每种标注工具自己的属性（颜色 + 线宽语义随工具）+ 字体家族 + 上次用的工具（纯状态，有单测）
    /// 初始化时从 UserDefaults 载入上次的样式（缺失/损坏则默认），见 `ToolStyleStore(persistingTo:)`。
    var styleStore: ToolStyleStore
    /// 样式写盘去抖：拖滑块 / 拖色盘时连续改属性，停下 0.3s 后才写一次（见 SelectionView+Styling）
    var styleSaveWorkItem: DispatchWorkItem?
    var styleSavePending = false

    // 取色器（内置 HSV 色盘；开/关状态在 session 里）
    var pickerHue: CGFloat = 0
    var pickerSaturation: CGFloat = 0.85
    var pickerValue: CGFloat = 1

    // 文本框原位编辑（NSTextView 覆盖在选区上，支持中文输入法）
    var textEditor: NSTextView?
    var textEditorRect: CGRect = .null
    /// 正在重新编辑的已有文本标注 id（双击进入）；nil = 正在新建文本框。编辑期间该标注不重复绘制
    var editingTextAnnotationID: Annotation.ID?
    /// 文本编辑框的固定左上角锚点（视图坐标）与编辑所用的字体/字号/颜色（随字数向右下扩时锚点不动）
    var textEditorTopLeft: CGPoint = .zero
    var textEditorFontFamily: String = ""
    var textEditorFontSize: CGFloat = 24
    var textEditorColor: NSColor = .white

    // 选区体验打磨：光标跟随状态（十字线 / 窗口候选高亮 / 吸附参考线 / 放大镜取色）
    /// 光标位置（视图坐标；nil = 光标还没进过遮罩）
    var cursorPoint: CGPoint?
    /// 屏幕上的候选窗口 frame（视图坐标；供吸附与悬停高亮）
    var windowFrames: [CGRect] = []
    /// 候选窗口是否已经抓过（进遮罩时抓一次，避免每次鼠标移动都查窗口列表）
    var windowCandidatesLoaded = false
    /// 光标下正在高亮的候选窗口
    var highlightedWindow: CGRect?
    /// 拖动时命中的吸附参考线（贴住窗口边 / 屏幕边的那条候选边）
    var snapGuideX: CGFloat?
    var snapGuideY: CGFloat?
    /// 放大镜「已复制」提示的失效时刻（按 C 复制颜色后短暂提示）
    var magnifierCopiedUntil: Date?

    // 快捷键反馈：不可用轻提示（顶部小胶囊）与速查浮层
    var shortcutToastText: String?
    var shortcutToastWorkItem: DispatchWorkItem?
    var isShortcutHelpVisible = false

    /// 回车确认：把选区（视图坐标）和标注交出去
    var onConfirm: ((CGRect, [Annotation]) -> Void)?
    /// 点「保存」：把选区（视图坐标）和标注交出去（AppDelegate 存 PNG）
    var onSave: ((CGRect, [Annotation]) -> Void)?
    /// 点工具栏「长截图」：把选区（视图坐标）交出去，进入长截图模式（滚动监测 + 实时拼接）
    var onLongCapture: ((CGRect) -> Void)?
    /// 点工具栏「贴图」：把选区（视图坐标）和标注交出去（控制台合成后钉在屏幕上）
    var onPin: ((CGRect, [Annotation]) -> Void)?
    /// ⌘C 复制到剪贴板：把选区（视图坐标）和标注交出去（控制器合成后强制复制）
    var onCopy: ((CGRect, [Annotation]) -> Void)?
    /// 录制选区模式：只选区域（不画标注、不显示标注工具栏/色盘）
    var isRecordingPicker = false
    /// 录制选区模式下：选区变化（拖选/移动/拉伸松手）后回调当前选区（视图坐标）
    var onRecordingSelectionChanged: ((CGRect) -> Void)?
    /// 全局 OCR 选区模式：框选（或单击选窗口）松手后回调当前选区，控制器随即收遮罩并识别
    var autoOCROnRelease = false
    var onAutoOCRSelection: ((CGRect) -> Void)?
    /// ESC / 右键取消
    var onCancel: (() -> Void)?

    /// 跨屏选区：允许选区越过本屏边缘（拖到相邻屏继续拉框）。
    /// 开启后拖框 / 拉伸时不再把鼠标点夹回本屏 `bounds`，选区矩形可以延伸到相邻屏；
    /// 确认 / 保存 / 贴图时由 `CaptureFlowController` 按各屏分别裁剪再拼成一张图（见 `CrossScreenCompose`）。
    var allowsCrossScreenSelection = false
    /// 别的屏上正在拖的跨屏选区落在**本屏**的那一块（本视图坐标）：只用来高亮显示，本视图不参与交互。
    /// 由 CaptureFlowController 广播（`broadcastCrossScreenSelection`），nil = 本屏不在跨屏选区里。
    var crossScreenHighlight: CGRect? {
        didSet { if oldValue != crossScreenHighlight { needsDisplay = true } }
    }
    /// 选区变化后回调（视图坐标；选区被清空 / 太小时回调 nil）。
    /// CaptureFlowController 用它把跨屏选区广播给其它屏的遮罩。
    var onSelectionChanged: ((CGRect?) -> Void)?

    /// 正在为别的屏做「跨屏选区」的被动高亮显示（自己不接交互、不画标注/工具栏）
    var isPassiveCrossScreen: Bool { crossScreenHighlight != nil }

    init(frame frameRect: NSRect, snapshot: ScreenSnapshot) {
        self.snapshot = snapshot
        screenshotImage = NSImage(cgImage: snapshot.previewImage, size: frameRect.size)
        styleStore = ToolStyleStore(persistingTo: .standard)
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        // 视图销毁时还有未落盘的样式改动（去抖任务没来得及跑）：先取消任务再立即保存
        styleSaveWorkItem?.cancel()
        if styleSavePending {
            styleStore.save()
        }
        shortcutToastWorkItem?.cancel()
    }

    // 悬停追踪区域（光标形状 / 十字线 / 放大镜 / 悬停说明都靠它收 mouseMoved）
    var hoverTrackingArea: NSTrackingArea?
    /// 鼠标当前悬停的工具栏按钮：只用来给按钮加一层高亮底色（不参与点击命中 / tooltip）
    var hoveredToolbarItem: SelectionToolbarItem?
    /// 自绘的工具栏悬停说明（系统 toolTip 在 screenSaver 层级遮罩下会被压住看不见）
    var hoverTooltipText: String?
    var hoverTooltipAnchor: CGRect?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        // activeAlways：多屏时非 key 的那几块遮罩也要收到 mouseMoved（十字线 / 放大镜 / 窗口高亮跟着鼠标走）
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    /// 遮罩上屏：抓一次屏幕上的候选窗口（吸附 + 悬停高亮的来源）
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        refreshWindowCandidates()
    }

    override func mouseMoved(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        cursorPoint = point
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        updateHighlightedWindow(at: point)
        updateHoverCursor(at: point)
        updateHoverTooltip(at: point)
        updateToolbarHover(at: point)
        needsDisplay = true                     // 十字线 / 放大镜 / 窗口高亮跟着光标走
    }

    override func mouseExited(with event: NSEvent) {
        cursorPoint = nil
        highlightedWindow = nil
        clearSnapGuides()
        NSCursor.arrow.set()
        clearHoverTooltip()
        needsDisplay = true
        if hoveredToolbarItem != nil {
            hoveredToolbarItem = nil
            needsDisplay = true
        }
    }

    /// 悬停高亮：命中工具栏按钮就记下来并重画（悬停内容没变就不重画，省电）
    func updateToolbarHover(at point: CGPoint) {
        var hovered: SelectionToolbarItem?
        if textEditor == nil, case .none = mode, !isRecordingPicker, !isShortcutHelpVisible,
           let layout = toolbarLayout() {
            hovered = layout.item(at: point, tools: annotationTools)
        }
        if hovered != hoveredToolbarItem {
            hoveredToolbarItem = hovered
            needsDisplay = true
        }
    }

    /// 悬停工具栏按钮 / 滑块：记录自绘气泡文案与锚点（中文或英文，随语言设置）；其余清空
    func updateHoverTooltip(at point: CGPoint) {
        guard textEditor == nil, case .none = mode, !isRecordingPicker, !isShortcutHelpVisible,
              let layout = toolbarLayout(), layout.frame.contains(point) else {
            clearHoverTooltip()
            return
        }
        var tip: String?
        var anchor: CGRect?
        if let item = layout.item(at: point, tools: annotationTools) {
            // 确认按钮的说明跟随当前「确认动作」设置
            tip = SelectionToolbarTooltip.tip(for: item,
                                              confirmAction: OutputPreferencesStore.load().confirmAction)
            anchor = layout.rect(for: item, tools: annotationTools)
        } else if let hit = layout.sliderHitRect(), hit.contains(point) {
            tip = SelectionToolbarTooltip.sliderTip(kind: styleKind(), value: currentStyle().lineWidth)
            anchor = layout.sliderTrackRect ?? hit
        }
        if let tip, let anchor {
            if hoverTooltipText != tip || hoverTooltipAnchor != anchor {
                hoverTooltipText = tip
                hoverTooltipAnchor = anchor
            }
        } else {
            clearHoverTooltip()
        }
    }

    /// 收起悬停说明（系统 toolTip 也一并清掉，避免残留）
    func clearHoverTooltip() {
        if hoverTooltipText != nil || hoverTooltipAnchor != nil {
            hoverTooltipText = nil
            hoverTooltipAnchor = nil
        }
        if toolTip != nil { toolTip = nil }
    }

    /// 悬停光标（形状判定在 `SelectionCursor`，见 SelectionView+Overlay）：
    /// 选区外 / 拉框 → 十字准星；选区内部 / 可抓标注 → 张开抓手；手柄 → 对应方向的拉伸；工具栏 → 箭头。
    /// 正在拖动或正在编辑文字时不抢光标（拖动中由 mouseDragged 设，文本编辑保持 I 型光标）。
    func updateHoverCursor(at point: CGPoint) {
        applyHoverCursor(at: point)
    }

    override var acceptsFirstResponder: Bool { true }

    /// App 还没激活时，第一下点击也直接交给这个视图当拖动起点（不用先点一下"进入"遮罩）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 无障碍（VoiceOver）
    // 自绘工具栏 / 选区 / 标注全是画出来的，要把它们暴露成虚拟 accessibility children：
    // 本视图是个「容器」（group），子元素清单在 `accessibilityChildren()` 里**现算**（见 SelectionView+Accessibility.swift）

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { accessibilityLabelText() }

    override func accessibilityHelp() -> String? { AccessibilityLabels.selectionHelp() }

    override func accessibilityChildren() -> [Any]? { accessibilityElementChildren() }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        // 1. 先铺满冻结的屏幕截图（原始亮度）
        screenshotImage.draw(in: bounds)

        // 高亮区域：自己的选区；或者「别的屏正在跨屏拖框、落在本屏的那一块」（被动显示）
        let highlight = crossScreenHighlight ?? selection

        // 2. 除选区外蒙一层半透明黑（偶奇规则：大矩形 + 选区 → 选区保持原亮度）
        let dim = NSColor(white: 0, alpha: 0.45)
        let mask = NSBezierPath(rect: bounds)
        if !highlight.isNull {
            mask.appendRect(highlight)
        }
        mask.windingRule = .evenOdd
        dim.setFill()
        mask.fill()

        // 2.5 光标跟随装饰（压在选区/标注之下）：光标所在窗口的候选高亮 + 贯穿全屏的十字线
        //     被动显示（跨屏选区的另一半）不画这些，免得两块屏出现双份十字线/放大镜
        if !isPassiveCrossScreen {
            drawWindowHighlight()
            if let cursor = cursorPoint {
                drawCrosshair(at: cursor)
            }
        }

        // 还没拖出选区就只画暗色 + 光标装饰（放大镜照常可用：选区外也能取色）
        guard !highlight.isNull, !highlight.isEmpty else {
            if !isPassiveCrossScreen {
                drawMagnifier()
                drawShortcutToast()
                if isShortcutHelpVisible { drawShortcutHelp() }
            }
            return
        }

        // 被动显示（跨屏选区的另一半）：只画高亮边框，标注 / 工具栏 / 手柄 / 尺寸文字都由起始屏那个视图负责
        if isPassiveCrossScreen {
            let passiveBorder = NSBezierPath(rect: highlight)
            passiveBorder.lineWidth = 1
            NSColor.white.setStroke()
            passiveBorder.stroke()
            return
        }

        // 3. 标注（已落的 + 正在拖的）走统一画笔（和导出同一份实现）+ 选中标注的手柄
        //    录制选区模式没有标注，跳过
        if !isRecordingPicker {
            if let context = NSGraphicsContext.current?.cgContext {
                let mosaic = previewMosaicSource()
                // 正在原位重编辑的文本先不画（下面盖着 NSTextView，免得旧字透出来）
                let visible = editingTextAnnotationID == nil
                    ? annotations
                    : annotations.filter { $0.id != editingTextAnnotationID }
                AnnotationPainter.draw(visible, mosaic: mosaic, in: context)
                if let draft = draftAnnotation {
                    AnnotationPainter.draw(draft, mosaic: mosaic, in: context)
                }
            }
            if let index = selectedAnnotationIndex, annotations[index].id != editingTextAnnotationID {
                drawAnnotationHandles(for: annotations[index])
            }
        }

        // 4. 吸附参考线（拖框/移动/拉伸贴住窗口边或屏幕边时）
        drawSnapGuides()

        // 5. 选区边框
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        NSColor.white.setStroke()
        border.stroke()

        // 6. 八个小手柄（四角 + 四边中点），提示可以拉伸选区
        drawSelectionHandles()

        // 7. 实时尺寸角标（像素，深色圆角小标签；拖框/移动/拉伸时跟着变）
        drawSizeBadge()

        // 录制选区模式：只画选区，不画标注工具栏 / 色盘（但屏蔽无关快捷键的轻提示仍要可见）
        if isRecordingPicker {
            drawMagnifier()
            drawShortcutToast()
            return
        }

        // 8. 工具栏 + 色盘（绘制交给 SelectionToolbarPainter，纯 UI 装饰、不进导出图）
        if let layout = toolbarLayout() {
            let state = SelectionToolbarRenderState(
                activeTool: session.activeTool,
                canUndo: history.canUndo,
                canRedo: history.canRedo,
                style: currentStyle(),
                styleKind: styleKind(),
                isPickerOpen: session.isPickerOpen,
                textFontFamily: styleStore.textFontFamily,
                hoveredItem: hoveredToolbarItem
            )
            SelectionToolbarPainter.drawToolbar(layout, tools: annotationTools, colors: annotationColors, state: state)
        }
        if let picker = pickerLayout() {
            SelectionToolbarPainter.drawPicker(picker, hue: pickerHue, saturation: pickerSaturation, value: pickerValue)
        }

        // 9. 放大镜取色（最上层；拖动 / 输入文字 / 色盘 / 悬停工具栏时自己藏起来）
        drawMagnifier()

        // 10. 工具栏悬停说明 / 快捷键反馈（不可用轻提示 / 速查浮层，最上层）
        drawHoverTooltip()
        drawShortcutToast()
        if isShortcutHelpVisible { drawShortcutHelp() }
    }

    /// 预览的马赛克源：降采样预览图 + 「视图坐标 → 源图像素（左上原点）」映射
    /// （最终导出仍用原分辨率裁剪图重新渲染，预览只看位置/风格）
    func previewMosaicSource() -> AnnotationPainter.MosaicSource? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let preview = snapshot.previewImage
        let sx = CGFloat(preview.width) / bounds.width
        let sy = CGFloat(preview.height) / bounds.height
        return AnnotationPainter.MosaicSource(
            image: preview,
            viewToImage: CGAffineTransform(a: sx, b: 0, c: 0, d: -sy,
                                           tx: 0, ty: bounds.height * sy)
        )
    }

    /// 选中标注的编辑手柄：方框四角小方块 / 箭头两端的圆点（拖尖端 = 像钟针一样转指向）
    func drawAnnotationHandles(for annotation: Annotation) {
        switch annotation.shape {
        case .rectangle(let rect), .mosaic(let rect):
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

        case .brush, .text:
            break   // 画笔没有手柄；文本自动尺寸（随字数长），也没有手柄
        }
    }

    func drawSelectionHandles() {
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

    // MARK: - 几何辅助

    func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    func clampedToSelection(_ point: CGPoint) -> CGPoint {
        guard !selection.isNull else { return clamped(point) }
        return CGPoint(
            x: min(max(point.x, selection.minX), selection.maxX),
            y: min(max(point.y, selection.minY), selection.maxY)
        )
    }
}
