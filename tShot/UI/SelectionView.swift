import Cocoa

/// 铺满单块屏幕的选区视图。
/// 它画的是一张"冻结的屏幕截图"（不是透明挖洞）：整屏都是我们自己的不透明内容，
/// 所以鼠标/键盘事件永远只落在本视图上，碰不到下面的任何真实窗口。
/// 几何计算都在 `SelectionGeometry` / `AnnotationGeometry` 里（纯函数，有单测）。
class SelectionView: NSView {
    // 标注工具的可选项（顺序 = 工具栏从左到右）
    let annotationTools: [AnnotationTool] = [.rectangle, .ellipse, .arrow, .line,
                                             .brush, .highlighter, .eraser, .text, .step, .mosaic]
    let annotationColors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),   // 红
        NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),   // 黄
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),   // 绿
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),   // 蓝
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)    // 白
    ]

    /// 冻结屏快照：遮罩底图按原始分辨率显示，取色 / 放大镜 / 裁剪直接读同一份原始像素
    let snapshot: ScreenSnapshot
    /// 取色值格式（HEX / RGB / HSL）：进遮罩时读一次当前设置，放大镜信息行与 `C` 复制都按它输出
    let copyFormat: ColorValueFormat
    /// 历史编辑窗口模式：普通窗口里的文档画布，不是整屏遮罩 →
    /// 关掉窗口候选高亮 / 吸附 / 多窗口点选等屏幕期能力；改选区裁切框不清空标注（标注锚在画布上）
    let isDocumentEditor: Bool

    // 分层渲染的图层（见 SelectionView+Layers.swift）：底图 / 暗化蒙层 / 选区与装饰 / 局部离屏叠加层
    let baseLayer = CALayer()
    let dimLayer = CAShapeLayer()
    let windowHighlightLayer = CAShapeLayer()
    /// 多窗口选区：选中窗口各自的蓝色边框（可多个矩形；几何锁定，不画八向手柄）
    let multiBorderLayer = CAShapeLayer()
    let crosshairLayer = CAShapeLayer()
    let guidesLayer = CAShapeLayer()
    let selectionBorderLayer = CAShapeLayer()
    let handlesFillLayer = CAShapeLayer()
    let handlesStrokeLayer = CAShapeLayer()
    let passiveBorderLayer = CAShapeLayer()
    let annotationLayer = CALayer()
    /// 水印层：画在所有标注之上（最顶层）、工具栏等 chrome 之下
    let watermarkLayer = CALayer()
    let overlayLayer = CALayer()
    /// 工具栏悬停气泡独立一层：气泡尺寸随悬停按钮变化，单独渲染才不会撑动工具栏那块叠加层位图
    let tooltipLayer = CALayer()
    var layerTreeReady = false

    /// 一次鼠标手势（按下 → 拖动 → 松开）期间的临时交互状态（纯状态，有单测）：
    /// 当前的拖动模式 / 建框起点 / 移动抓取偏移 / 拉伸基准 / 标注拖动基准 / ⌃ 拖动起点 / 标注草稿。
    var drag = SelectionDragState()

    var selection: CGRect = .null          // 当前选区（视图坐标）

    // 标注
    var annotations: [Annotation] = []
    /// 这张图的水印（按图独立；进撤销 / 重做快照与文档持久化。默认 nil = 没有水印）
    var watermark: Watermark?
    /// 水印配置面板（nil = 没开）
    var watermarkPanel: WatermarkPanelController?
    /// 水印连续编辑（拖滑块）开始前的文档快照：松手 / 关面板时一次性提交进历史
    var watermarkEditStartState: AnnotationDocument?
    var session = AnnotationSession()      // 工具 / 选中标注 id / 色盘开关（纯状态机，有单测）

    /// 当前选中的所有标注下标（按文档数组顺序；按稳定 id 现查，增删/撤销都不会错位）
    var selectedAnnotationIndices: [Int] {
        guard !session.selectedAnnotationIDs.isEmpty else { return [] }
        return annotations.indices.filter { session.isSelected(annotations[$0].id) }
    }

    /// 仅单选时的那个标注下标；多选时返回 nil（多选不画单标注手柄 / 不进入单标注专属编辑）
    var selectedAnnotationIndex: Int? {
        let indices = selectedAnnotationIndices
        return indices.count == 1 ? indices[0] : nil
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
    /// 拖色盘开始前的颜色（松手时记成「上一色」，拖动中间帧不算）
    var pickerDragStartColor: NSColor?

    // 取色器（内置 HSV 色盘；开/关状态在 session 里，HSV 取值在 picker 里）
    var picker = ColorPickerState()

    // 文本框原位编辑（NSTextView 覆盖在选区上，支持中文输入法）
    /// 覆盖式编辑框本体：AppKit 视图留在视图层，`textEditor == nil` 仍是「没在编辑」的唯一事实源
    var textEditor: NSTextView?
    /// 文本编辑的值状态（编辑框矩形 / 正在重编辑的标注 id / 锚点 / 字体 / 字号 / 颜色；纯状态，有单测）
    var textEditing = TextEditingState()

    // 选区数值精确输入（Tab / 双击选区内部打开；见 SelectionView+NumericEdit）
    /// 内联数值编辑面板（宽 / 高 / X / Y，像素）；nil = 没在编辑
    var numericEditor: SelectionNumericEditorView?

    // 选区体验打磨：光标跟随状态（十字线 / 窗口候选高亮 / 吸附参考线 / 放大镜取色）
    /// 光标位置（视图坐标；nil = 光标还没进过遮罩）
    var cursorPoint: CGPoint?
    /// 屏幕上的候选窗口 frame（视图坐标；供吸附与悬停高亮）
    var windowFrames: [CGRect] = []
    /// 候选窗口（带窗口号 + 完整全局 frame；多窗口点选 / 抓取用）——与 `windowFrames` 同源同顺序
    var windowCandidates: [WindowCandidateProvider.WindowCandidate] = []
    /// 候选窗口是否已经抓过（遮罩上屏后延后一拍抓一次；结果缓存，避免每次鼠标移动都查窗口列表）
    var windowCandidatesLoaded: Bool { windowCandidatesLoad.isLoaded }
    /// 候选窗口延后加载状态机（排期 / 同步兜底 / 只查一次 / 取消时丢弃迟到回调）
    var windowCandidatesLoad = WindowCandidateLoadScheduler()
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

    /// 回车确认：把选区（视图坐标）、标注、整图变换与水印交出去
    var onConfirm: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// 点「保存」：把选区（视图坐标）、标注、整图变换与水印交出去（控制器合成后存文件）
    var onSave: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// 点工具栏「选字」（或按 L）：把选区（视图坐标）交出去，由控制器裁紧致图拉起短命 Live Text helper 子进程
    var onLiveText: ((CGRect) -> Void)?
    /// 点工具栏「长截图」：把选区（视图坐标）交出去，进入长截图模式（滚动监测 + 实时拼接）
    var onLongCapture: ((CGRect) -> Void)?
    /// 点工具栏「贴图」：把选区（视图坐标）、标注、整图变换与水印交出去（控制台合成后钉在屏幕上）
    var onPin: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// ⌘C 复制到剪贴板：把选区（视图坐标）、标注、整图变换与水印交出去（控制器合成后强制复制）
    var onCopy: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// 多窗口选区（iShot 式）：nil = 不是多窗口选区；非 nil 时选区几何锁定（只能标注），
    /// 最终合成走控制器逐窗抓取（见 `MultiWindowCapture` / `MultiWindowCompose`）
    var multiWindowSelection: MultiWindowSelection?
    /// 正在按住 Shift 做多窗口点选（点窗口 / 点桌面空白切换选中）
    var isMultiWindowPicking = false
    /// 跨屏截图会话进行中时禁用 Shift 多窗口点选（避免两种选区模式互相打断）；控制器设置
    var allowsMultiWindowPicking = true
    /// 控制器仲裁：当前屏是否允许接多窗口点选（别的屏已经开始多窗口选区时本屏置 false，直到 Shift 松开）
    var acceptsMultiWindowPicking = true {
        didSet { if oldValue != acceptsMultiWindowPicking { needsDisplay = true } }
    }
    /// 多窗口出图方式（顶部按钮切换；默认「独立截图」= 逐窗独立抓取后按原位拼）
    var multiWindowOutputMode: MultiWindowOutputMode = .independent {
        didSet { if oldValue != multiWindowOutputMode { needsDisplay = true } }
    }
    /// 多窗口选中集合变化（每次点选切换；nil = 清空）
    var onMultiWindowSelectionChanged: ((MultiWindowSelection?) -> Void)?
    /// 松开 Shift 定稿多窗口选区（控制器据此预抓窗口图）
    var onMultiWindowFinalized: ((MultiWindowSelection) -> Void)?
    /// 多窗口选区按 O / OCR 按钮：识别合成后的画布（控制器合成好再交给 OCR）
    var onMultiWindowOCR: ((CGRect) -> Void)?

    /// 导出前的整图变换（顺时针旋转 90° / 水平翻转 / 垂直翻转）。
    /// 只影响最终合成图，选区与标注坐标不变；重新框选 / 选区作废时重置。
    var outputTransform = OutputTransform.identity {
        didSet { if oldValue != outputTransform { needsDisplay = true } }
    }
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
    /// 选区定下来了（拖框松手）：参数 = (选区是否有效, 是否请求保留其它屏遮罩用于跨屏截图再选一块)。
    /// 控制器据此释放副屏遮罩，或进入跨屏截图会话（设置开启 / 松手时按住 ⌘）。
    var onSelectionSettled: ((Bool, Bool) -> Void)?
    /// 跨屏截图已选满两块屏时：其它还没有选区的屏暂时不响应新框选（控制器设置）
    var crossScreenSelectionBlocked = false

    /// 正在为别的屏做「跨屏选区」的被动高亮显示（自己不接交互、不画标注/工具栏）
    var isPassiveCrossScreen: Bool { crossScreenHighlight != nil }

    /// 选区已经定下来（有效选区 + 没在调整选区）：收起十字线 / 放大镜取色 / 尺寸角标这些「测量态」装饰。
    /// 多窗口点选（Shift 按住）时也收起测量装饰（只留窗口高亮 / 选中框）。
    var hidesMeasuringChrome: Bool {
        guard !isRecordingPicker, !isPassiveCrossScreen else { return false }
        if isMultiWindowPicking { return true }
        guard !drag.isAdjustingSelection else { return false }
        return SelectionGeometry.isValid(selection)
    }

    /// 当前是不是多窗口选区（已定稿、几何锁定，只允许标注；再按住 Shift 可重新点选窗口）
    var isMultiWindowSettled: Bool {
        multiWindowSelection != nil && !isMultiWindowPicking
    }

    init(frame frameRect: NSRect, snapshot: ScreenSnapshot, isDocumentEditor: Bool = false) {
        self.snapshot = snapshot
        self.copyFormat = ColorCopyFormatStore.load()
        self.isDocumentEditor = isDocumentEditor
        styleStore = ToolStyleStore(persistingTo: .standard)
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayerTree()
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        // 视图销毁时还有开着的面板：一起收掉（面板不会自己变成孤儿窗口）
        watermarkPanel?.close()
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
    /// 自绘的工具栏悬停说明（系统 toolTip 在 screenSaver 层级遮罩下会被压住看不见）：
    /// 隐藏 / 延迟待上屏 / 已显示三态的状态机见 `SelectionTooltipState`
    var tooltip = SelectionTooltipState()
    /// 首次悬停的延迟显示任务（避免快速划过工具栏时气泡闪烁；已显示后切换按钮不再延迟）
    var tooltipWorkItem: DispatchWorkItem?

    // MARK: - 渲染缓存（按状态键跳过未变化的叠加层重绘与 payload 重算）

    var toolbarLayoutCacheKey: ToolbarLayoutCacheKey?
    var toolbarLayoutCacheValue: SelectionToolbarLayout?
    var magnifierCacheKey: MagnifierRenderCacheKey?
    var magnifierCacheValue: MagnifierRender?
    var sizeBadgeCacheKey: SizeBadgeCacheKey?
    var sizeBadgeCacheValue: BadgePayload?
    var transformBadgeCacheKey: TransformBadgeCacheKey?
    var transformBadgeCacheValue: BadgePayload?
    var toastCacheKey: ToastCacheKey?
    var toastCacheValue: BadgePayload?
    var operationHintCacheKey: ToastCacheKey?
    var operationHintCacheValue: OperationHintPayload?
    var tooltipPayloadCacheKey: TooltipPayloadCacheKey?
    var tooltipPayloadCacheValue: BadgePayload?
    var vectorLayerKeys: SelectionVectorKeys?
    var annotationLayerRenderKey: AnnotationLayerRenderKey?
    var watermarkLayerRenderKey: WatermarkLayerRenderKey?
    var chromeLayerRenderKey: ChromeLayerRenderKey?
    var tooltipLayerRenderKey: TooltipLayerRenderKey?
    /// 上一帧离屏叠加层位图用的色域：窗色域变了（换屏 / 视图晚于首次渲染才进窗口）要清掉渲染键按新色域重画
    var overlayBitmapColorSpace: CGColorSpace?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
    // activeAlways：多屏时非 key 的那几块遮罩也要收到 mouseMoved（十字线 / 放大镜 / 窗口高亮跟着鼠标走）
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

    /// 遮罩上屏：排期抓一次屏幕上的候选窗口（吸附 + 悬停高亮的来源）。
    /// 不在进窗口时同步查（首次 `CGWindowListCopyWindowInfo` 冷调 ~20ms 会推迟遮罩首帧），
    /// 上屏后下一拍异步抓；离窗时作废还没跑的回调。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            cancelWindowCandidatesLoad()
            return
        }
        scheduleWindowCandidatesLoad()
    }

    /// 换屏（1x / 2x 不同缩放的显示器）时按新的 backingScaleFactor 重设图层内容缩放并重画
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        setupLayerTree()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        let previousCursor = cursorPoint
        cursorPoint = point
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        updateHighlightedWindow(at: point)
        updateHoverCursor(at: point)
        updateHoverTooltip(at: point)
        updateToolbarHover(at: point)
        // 只有光标跟随装饰（十字线 / 放大镜 / 尺寸角标）还可见时才需要重画：
        // 选区定下来后（hidesMeasuringChrome）移动鼠标不再重画整块叠加层。
        // 悬停工具栏 / 提示气泡显示状态各自在变化时标脏（updateToolbarHover / updateHoverTooltip）。
        if previousCursor != cursorPoint, cursorMovementAffectsDrawing() {
            needsDisplay = true
        }
    }

    /// 光标移动是否会改变画面（十字线 / 放大镜 / 尺寸角标都只在选区未定下来时显示）
    private func cursorMovementAffectsDrawing() -> Bool {
        guard !isPassiveCrossScreen else { return false }
        return !hidesMeasuringChrome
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
        if textEditor == nil, numericEditor == nil, case .none = drag.mode, !isRecordingPicker, !isShortcutHelpVisible,
           let layout = toolbarLayout() {
            hovered = layout.item(at: point, tools: annotationTools)
        }
        if hovered != hoveredToolbarItem {
            hoveredToolbarItem = hovered
            needsDisplay = true
        }
    }

    /// 悬停工具栏按钮 / 滑块：算出候选气泡文案与锚点（中文或英文，随语言设置）交给 `tooltip` 状态机，
    /// 再按它返回的动作驱动视图侧的延迟任务；候选为空时收起
    func updateHoverTooltip(at point: CGPoint) {
        var candidate: SelectionTooltipState.Content?
        if textEditor == nil, numericEditor == nil, case .none = drag.mode, !isRecordingPicker, !isShortcutHelpVisible,
           let layout = toolbarLayout(), layout.frame.contains(point) {
            if let item = layout.item(at: point, tools: annotationTools) {
                // 确认按钮的说明跟随当前「确认动作」设置
                if let anchor = layout.rect(for: item, tools: annotationTools) {
                    candidate = SelectionTooltipState.Content(
                        text: SelectionToolbarTooltip.tip(for: item,
                                                          confirmAction: OutputPreferencesStore.load().confirmAction),
                        anchor: anchor
                    )
                }
            } else if let hit = layout.sliderHitRect(), hit.contains(point) {
                candidate = SelectionTooltipState.Content(
                    text: SelectionToolbarTooltip.sliderTip(kind: styleKind(),
                                                            redactionStyle: currentRedactionStyle(),
                                                            value: currentStyle().lineWidth),
                    anchor: layout.sliderTrackRect ?? hit
                )
            }
        }
        switch tooltip.hover(candidate) {
        case .none:
            break
        case .cancelPending:
            // 同内容已显示：撤掉旧延迟任务即可，画面不用动
            tooltipWorkItem?.cancel()
            tooltipWorkItem = nil
        case .show:
            // 已显示的气泡切了内容：立即替换并重画（tooltip 层按内容键单独判断是否真的重画）
            tooltipWorkItem?.cancel()
            tooltipWorkItem = nil
            needsDisplay = true
        case .schedule(let content):
            // 首次出现：延迟 120ms 再显示；到点变成 shown 后要主动标脏
            tooltipWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.tooltip.pendingFired(content) != nil else { return }
                self.tooltipWorkItem = nil
                self.needsDisplay = true
            }
            tooltipWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + SelectionTooltipState.delay, execute: work)
        case .hide:
            clearHoverTooltip()
        }
    }

    /// 收起悬停说明（含未到点的延迟任务；系统 toolTip 也一并清掉，避免残留）
    func clearHoverTooltip() {
        let wasShown = tooltip.shown != nil
        _ = tooltip.hover(nil)
        tooltipWorkItem?.cancel()
        tooltipWorkItem = nil
        if toolTip != nil { toolTip = nil }
        if wasShown { needsDisplay = true }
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
    // 本视图是个「容器」（group），子元素清单在 `accessibilityChildren()` 里按当前状态现算、
    // 对应的 NSAccessibilityElement 按 item id 强引用缓存复用（见 SelectionView+Accessibility.swift）

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { accessibilityLabelText() }

    override func accessibilityHelp() -> String? { AccessibilityLabels.selectionHelp() }

    override func accessibilityChildren() -> [Any]? { accessibilityElementChildren() }

    // MARK: - 绘制（分层渲染，见 SelectionView+Layers.swift）

    /// 用 CALayer 分层渲染：底图进 CALayer.contents、遮罩/选区/装饰走矢量 CAShapeLayer，
    /// 只有标注 / 工具栏 / 放大镜等局部内容画进一块「按内容包围盒裁剪」的离屏叠加层。
    /// 这样全屏窗口不再需要 4K 位图 backing（每块 4K 屏省 ~32 MB），同时叠加层仍按 2x 渲染保持清晰。
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        syncSelectionLayers()
    }

    /// 预览的马赛克源：原始分辨率冻结图 + 「视图坐标 → 源图像素（左上原点）」映射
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

    /// 测量数值的换算口径：每点像素数。
    /// 直接取预览底图的「视图坐标 → 源图像素」比例（与尺寸角标 / 选区数值编辑 / 放大镜同源，不另造一套）：
    /// - 选区遮罩：底图按原始像素显示 → 就是屏幕 backingScaleFactor；
    /// - 历史编辑窗口：底图是源图、画布是文档画布点 → 源图像素 ÷ 画布点。
    /// 拿不到底图时回退窗口 backingScaleFactor。
    var measurePixelScale: CGFloat {
        if let source = previewMosaicSource() {
            let scale = AnnotationPainter.pixelScale(for: source)
            if scale.isFinite, scale > 0 { return scale }
        }
        return max(window?.backingScaleFactor ?? 2, 1)
    }

    /// 测量标签翻转 / 拖拽夹取的参照区：有有效选区就用选区（导出正好裁到它，所见即所得），否则用视图 bounds
    var measureLabelBounds: CGRect {
        SelectionGeometry.isValid(selection) ? selection : bounds
    }

    /// 测量线命中判定用的场景参数（每点像素数 + 标签参照区）
    func measureHitContext() -> MeasureHitContext {
        MeasureHitContext(pixelScale: measurePixelScale, labelBounds: measureLabelBounds)
    }

    /// 选中标注的编辑手柄：方框/椭圆/马赛克四角小方块 / 箭头两端的圆点 / 直线两端端点
    func drawAnnotationHandles(for annotation: Annotation) {
        switch annotation.shape {
        case .rectangle(let rect), .ellipse(let rect), .redaction(let rect, _):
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

        case .line(let start, let end):
            for point in [start, end] {
                let radius: CGFloat = 5
                let circle = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                         width: radius * 2, height: radius * 2))
                NSColor.white.setFill()
                circle.fill()
                NSColor(calibratedWhite: 0, alpha: 0.6).setStroke()
                circle.lineWidth = 1.5
                circle.stroke()
            }
            // 测量线：数字标签上再画一个可拖手柄（描边圈 + 右下角小圆点），提示标签位置能拖、双击归位
            if annotation.isMeasure,
               let layout = MeasureAnnotation.labelLayout(for: annotation, pixelScale: measurePixelScale,
                                                          bounds: measureLabelBounds) {
                let ring = NSBezierPath(roundedRect: layout.rect.insetBy(dx: -2.5, dy: -2.5),
                                        xRadius: 5, yRadius: 5)
                ring.lineWidth = 1.5
                NSColor.controlAccentColor.setStroke()
                ring.stroke()
                let grip = NSBezierPath(ovalIn: CGRect(x: layout.rect.maxX - 4, y: layout.rect.minY - 4,
                                                        width: 9, height: 9))
                NSColor.controlAccentColor.setFill()
                grip.fill()
                NSColor.white.setStroke()
                grip.lineWidth = 1.2
                grip.stroke()
            }

        case .brush, .highlighter, .text, .step:
            break   // 画笔/高亮笔没有手柄；文本自动尺寸（随字数长）、序号是圆点，也没有手柄
        }
    }

    /// 多选时给每个选中标注画一圈浅蓝边框（不画手柄，避免误以为能同时拉伸多个）
    func drawAnnotationSelectionOutline(for annotation: Annotation) {
        let base = AccessibilityItems.annotationFrame(annotation)
        guard !base.isNull, base.width > 0 || base.height > 0 else { return }
        let frame = base.insetBy(dx: -4, dy: -4)
        let path = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        path.stroke()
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
