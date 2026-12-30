import Cocoa
import UniformTypeIdentifiers
import os

private let pinLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴在屏幕上的一张图（无边框浮动面板，跑在 `--pin-helper` 子进程里）：
/// - 外观：系统窗口阴影（`hasShadow`，默认开）+ 可选 1px 细边框（独立开关，默认关）；圆角裁切
/// - 拖动任意位置移动；四角拖拽等比缩放；滚轮以鼠标为锚缩放
/// - 悬停（短延迟）/ 选中（成为 key）时贴图右上角浮出紧凑胶囊条（`PinControlPanel`）：
///   `− 100% +`（点百分比弹缩放弹层：50/100/200 预设 + 50%–200% 滑条）、`↻`（左键右转 90°；
///   右键 / ⌥ 点击弹旋转翻转小菜单）、选字开关、关闭；拖动柄按住可拖移动（单击弹折叠的八向移动盘）；
///   静止时无任何常驻按钮，鼠标离开自动淡出销毁
/// - 选字模式：系统 VisionKit Live Text（`PinLiveTextController`，`ImageAnalysisOverlayView`），
///   按需分析、只在 helper 进程；模式内按住 ⌥ 拖动或拖面板拖动柄移动贴图
/// - 右键菜单只放低频动作（识别文字 / 另存为… / 从文件打开… / 标注 / 阴影 / 不透明度 / 鼠标穿透 /
///   关闭 / 全部贴图 ▸）
/// - 键盘（贴图窗口为 key 时）：⌘W 关闭、⇧⌘W 全部关闭、⌃H 隐藏/显示全部、H 阴影、空格 标注、
///   方向键微调（可同时按出斜向）、0/1/2 缩放 50/100/200%、Esc 关闭、⌘C 复制、⌘S 保存、[ / ] 不透明度
final class PinWindowController: NSWindowController, NSWindowDelegate {
    /// PinManager 分配的稳定编号：状态栏「贴图」菜单靠它指定操作哪一张
    var id: Int = 0
    private(set) var image: CGImage
    /// 100% 时的显示尺寸（点）；旋转 / 翻转 / 替换内容后更新
    private(set) var baseSize: CGSize
    /// 窗口关了以后回调（PinManager 用它把 controller 移出列表）
    var onClose: (() -> Void)?
    /// 用户调了不透明度（记住最后一张的不透明度，新贴图沿用它）
    var onOpacityChanged: ((CGFloat) -> Void)?
    /// 鼠标穿透状态变了（右键菜单开关 / `setClickThrough(_:)`）
    var onClickThroughChanged: ((Bool) -> Void)?
    /// 用户切换了阴影（主进程持久化）
    var onShadowChanged: ((Bool) -> Void)?
    /// 用户切换了 1px 细边框（主进程持久化）
    var onBorderChanged: ((Bool) -> Void)?
    /// 右键菜单 / 快捷键请求主进程执行的动作（helper 往主进程发事件）
    var onRequestEdit: (() -> Void)?
    var onRequestOCR: (() -> Void)?
    var onRequestOpenFile: ((Bool) -> Void)?
    var onRequestSaveToShelf: (() -> Void)?
    var onRequestCloseAll: (() -> Void)?
    var onRequestToggleHideAll: (() -> Void)?

    /// 当前是否显示系统窗口阴影
    private(set) var shadowOn: Bool
    /// 当前是否在贴图表面画 1px 细边框（独立开关，默认关；只画在视图上，不改原图）
    private(set) var borderOn: Bool
    /// 是否已经入暂存库（截图 / 暂存来源 = true；决定右键「保存至暂存库」是否出现）
    private(set) var isInShelf: Bool
    /// 当前是否处于「隐藏全部贴图」状态
    private(set) var isAllHidden = false
    /// 选字模式（默认关，记住上次；持久化在 PinTextSelectionStore）
    private(set) var isTextSelectionOn: Bool

    private let pinView: PinView
    /// 系统 Live Text（只有选字模式打开才创建；关闭即释放）
    private var liveText: PinLiveTextController?
    /// 悬浮控制胶囊条（第一次悬停才创建；隐藏即销毁，不常驻）
    private var controlPanel: PinControlPanel?
    /// 当前打开的弹层（新开面板 / 隐藏销毁时回到 .none）
    private var controlPanelPopover: PinControlPopover = .none
    private var controlPanelHideWork: DispatchWorkItem?
    private var controlPanelShowWork: DispatchWorkItem?
    /// 悬停多久后浮出胶囊条（短延迟，鼠标只是扫过不打扰）
    private static let hoverShowDelay: TimeInterval = 0.18
    /// 鼠标离开贴图 / 面板后多久自动淡出
    private static let panelHideDelay: TimeInterval = 0.25
    private var gripDragStartOrigin: CGPoint?
    private var sliderAnchorCenter: CGPoint?
    /// 选字模式下的 ⌥ 拖动窗口监听
    private var optionDragMonitor: Any?
    private var optionDragStart: (mouse: CGPoint, origin: CGPoint)?
    /// 按住的方向键集合（可多键同时按形成斜向）
    private var arrowDirections: PinMoveDirection = []
    /// 方向键 / 八向盘微调的不足 1 点余量（窗口原点只能落在整数点，见 `PinMoveAccumulator`）
    private var moveAccumulator = PinMoveAccumulator()

    init(image: CGImage, pointSize: CGSize, frame: CGRect,
         inShelf: Bool = false, shadowOn: Bool? = nil, borderOn: Bool? = nil,
         textSelectionOn: Bool? = nil) {
        self.image = image
        self.baseSize = pointSize
        self.isInShelf = inShelf
        self.shadowOn = shadowOn ?? PinShadowStore.load()
        self.borderOn = borderOn ?? PinBorderStore.load()
        self.isTextSelectionOn = textSelectionOn ?? PinTextSelectionStore.load()
        self.pinView = PinView(frame: CGRect(origin: .zero, size: frame.size))

        let panel = PinPanel(contentRect: frame)
        super.init(window: panel)

        panel.contentView = pinView
        panel.delegate = self
        panel.hasShadow = self.shadowOn
        panel.keyHandler = { [weak self] event in self?.handleKeyEvent(event) ?? false }

        pinView.image = image
        pinView.baseSize = pointSize
        pinView.shadowOn = self.shadowOn
        pinView.borderOn = self.borderOn
        pinView.isInShelf = inShelf
        pinView.isTextSelectionOn = self.isTextSelectionOn
        pinView.onCopy = { [weak self] in self?.copyImage() }
        pinView.onSave = { [weak self] in self?.saveImage() }
        pinView.onClose = { [weak self] in self?.close() }
        pinView.onOpacityChanged = { [weak self] value in self?.onOpacityChanged?(value) }
        pinView.onToggleClickThrough = { [weak self] in
            guard let self else { return }
            self.setClickThrough(!self.isClickThrough)
        }
        pinView.onPointerEnter = { [weak self] in self?.scheduleShowControlPanel() }
        pinView.onPointerDown = { [weak self] in self?.showControlPanelIfNeeded() }
        pinView.onPointerExit = { [weak self] in self?.scheduleHideControlPanel() }
        pinView.onGeometryChanged = { [weak self] in self?.geometryDidChange() }
        pinView.onRecognizeText = { [weak self] in self?.onRequestOCR?() }
        pinView.onOpenFile = { [weak self] optionHeld in self?.onRequestOpenFile?(optionHeld) }
        pinView.onAnnotate = { [weak self] in self?.onRequestEdit?() }
        pinView.onSaveToShelf = { [weak self] in self?.onRequestSaveToShelf?() }
        pinView.onToggleShadow = { [weak self] in self?.toggleShadow() }
        pinView.onToggleBorder = { [weak self] in self?.toggleBorder() }
        pinView.onRotateLeft = { [weak self] in self?.applyImageOperation(.rotateLeft) }
        pinView.onRotateRight = { [weak self] in self?.applyImageOperation(.rotateRight) }
        pinView.onFlipHorizontal = { [weak self] in self?.applyImageOperation(.flipHorizontal) }
        pinView.onFlipVertical = { [weak self] in self?.applyImageOperation(.flipVertical) }
        pinView.onToggleTextSelection = { [weak self] in self?.toggleTextSelection() }
        pinView.onZoomPreset = { [weak self] index in self?.setZoomPreset(index) }
        pinView.onStepZoom = { [weak self] delta in self?.stepZoom(delta) }
        pinView.onRequestCloseAll = { [weak self] in self?.onRequestCloseAll?() }
        pinView.onRequestToggleHideAll = { [weak self] in self?.onRequestToggleHideAll?() }

        // 选字模式记住的是「上一次开着」：开关状态沿用，但 **不** 在贴图创建时就建 Live Text
        //（#85 实测 overlay + analysis 常驻 ~9.5MB 且释放不回到进程；按需在第一次悬停 / 交互时才挂上）
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        removeOptionDragMonitor()
        controlPanelHideWork?.cancel()
        controlPanelShowWork?.cancel()
    }

    /// 显示到屏幕上（不抢当前 App 焦点，只在最前）+ 轻微淡入
    func present() {
        guard let window else { return }
        window.orderFrontRegardless()
        window.invalidateShadow()
        PanelStyle.fadeIn(window)
    }

    // MARK: - 状态（不透明度 / 鼠标穿透 / 阴影 / 入库 / 全部隐藏）

    /// 当前不透明度（0.2 ~ 1.0）
    var opacity: CGFloat { pinView.opacity }

    /// 鼠标穿透中：窗口不接收鼠标事件（点不到，只能从状态栏「贴图」菜单恢复）
    var isClickThrough: Bool { window?.ignoresMouseEvents ?? false }

    /// 设置不透明度：作用在 panel.alphaValue 上，并通知外部记住
    func setOpacity(_ value: CGFloat, remember: Bool = true) {
        pinView.applyOpacity(value, notify: remember)
    }

    /// 鼠标穿透开关。开启后 `ignoresMouseEvents = true`：点不到也拖不动
    func setClickThrough(_ on: Bool) {
        window?.ignoresMouseEvents = on
        pinView.isClickThrough = on
        if on { hideControlPanelNow() }
        refreshControlPanel()
        onClickThroughChanged?(on)
    }

    /// 切换 / 设置系统窗口阴影（取消阴影即纯无边框无阴影；细边框由 `borderOn` 独立控制）
    func toggleShadow() {
        setShadow(!shadowOn)
    }

    func setShadow(_ on: Bool) {
        guard shadowOn != on else { return }
        shadowOn = on
        window?.hasShadow = on
        window?.invalidateShadow()
        pinView.shadowOn = on
        refreshControlPanel()
        onShadowChanged?(on)
    }

    /// 切换 / 设置 1px 细边框（只改视图绘制，不动 `image` 原图）
    func toggleBorder() {
        setBorder(!borderOn)
    }

    func setBorder(_ on: Bool) {
        guard borderOn != on else { return }
        borderOn = on
        pinView.borderOn = on
        refreshControlPanel()
        onBorderChanged?(on)
    }

    /// 主进程告知是否已入暂存库
    func setInShelf(_ inShelf: Bool) {
        guard isInShelf != inShelf else { return }
        isInShelf = inShelf
        pinView.isInShelf = inShelf
    }

    /// 全局隐藏 / 显示（保留窗口状态与位置；不销毁窗口）
    func setAllHidden(_ hidden: Bool) {
        guard isAllHidden != hidden else { return }
        isAllHidden = hidden
        pinView.isAllHidden = hidden
        if hidden {
            hideControlPanelNow()
            window?.orderOut(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    /// 当前窗口在屏幕上的位置（全局屏幕坐标，点）
    var frame: CGRect { window?.frame ?? .zero }

    /// 当前缩放比（相对 100% 基准）
    var zoomPercent: CGFloat { PinZoom.percent(frame: frame, baseSize: baseSize) }

    // MARK: - 替换内容（从文件打开 / 标注回写 / 旋转翻转）

    /// 原地替换图像 / 基准尺寸 / 窗口 frame；同步选字覆盖层与控制面板
    func replaceImage(_ newImage: CGImage, baseSize newBaseSize: CGSize, frame newFrame: CGRect) {
        moveAccumulator.reset()
        image = newImage
        baseSize = newBaseSize
        pinView.image = newImage
        pinView.baseSize = newBaseSize
        window?.setFrame(newFrame, display: true)
        window?.invalidateShadow()
        if let liveText { MainActor.assumeIsolated { liveText.updateImage(newImage) } }
        refreshControlPanel()
        positionControlPanel()
    }

    /// 旋转 90° / 翻转：图像和窗口一起变，保持中心；旋转宽高互换；缩放比保持不变
    func applyImageOperation(_ operation: PinImageOperation) {
        guard let newImage = PinImageGeometry.apply(operation, to: image) else {
            NSSound.beep()
            return
        }
        let oldFrame = frame
        let newBase = PinImageGeometry.transformedSize(baseSize, by: operation)
        let newFrame = PinImageGeometry.frameKeepingCenter(oldFrame, after: operation)
        replaceImage(newImage, baseSize: newBase, frame: newFrame)
        pinView.showZoomHUD(PinZoom.percentText(forPercent: zoomPercent))
    }

    // MARK: - 缩放（面板滑条 / 快捷按钮 / VoiceOver / 滚轮）

    func setZoomPreset(_ index: Int) {
        guard PinZoom.presets.indices.contains(index) else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        applyZoom(PinZoom.presets[index], center: center, showHUD: true)
    }

    /// − / + 按钮与 VoiceOver 滑块增减：±10%（50%–200%），以窗口中心为锚
    func stepZoom(_ steps: Int) {
        guard steps != 0 else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        applyZoom(PinZoom.steppedPercent(zoomPercent, by: steps), center: center, showHUD: true)
    }

    private func applyZoom(_ percent: CGFloat, center: CGPoint, showHUD: Bool) {
        guard let newFrame = PinZoom.frame(settingPercent: percent, baseSize: baseSize, center: center) else { return }
        window?.setFrame(newFrame, display: true)
        geometryDidChange()
        if showHUD {
            pinView.showZoomHUD(PinZoom.percentText(forPercent: percent))
        }
    }

    private func handleSlider(fraction: CGFloat, phase: PinControlPanel.SliderPhase) {
        let center: CGPoint
        if phase == .began {
            let current = CGPoint(x: frame.midX, y: frame.midY)
            sliderAnchorCenter = current
            center = current
        } else if phase == .ended {
            center = sliderAnchorCenter ?? CGPoint(x: frame.midX, y: frame.midY)
        } else {
            let current = sliderAnchorCenter ?? CGPoint(x: frame.midX, y: frame.midY)
            sliderAnchorCenter = current
            center = current
        }
        let percent = PinZoom.percent(forSliderFraction: fraction)
        applyZoom(percent, center: center, showHUD: false)
        if phase == .ended {
            sliderAnchorCenter = nil
        }
    }

    /// 贴图几何变了（鼠标拖动 / 拖角缩放 / 滚轮 / 缩放 / 旋转 / 换屏夹回）：刷新阴影、选字覆盖层尺寸、
    /// 面板读数与位置，并清掉方向键微调的半格余量——外部把窗口整点重设过位置，不能再沿用拖动前的余量
    /// （否则下一次按方向键会立刻多跳 1pt）。方向键自己的 moveWindow 走的是 moveAccumulator，不经过这里。
    private func geometryDidChange() {
        moveAccumulator.reset()
        window?.invalidateShadow()
        if let liveText { MainActor.assumeIsolated { liveText.layoutChanged() } }
        refreshControlPanel()
        positionControlPanel()
    }

    // MARK: - 选字模式（系统 VisionKit Live Text）

    func toggleTextSelection() {
        setTextSelection(!isTextSelectionOn, remember: true)
    }

    func setTextSelection(_ on: Bool, remember: Bool) {
        guard isTextSelectionOn != on else { return }
        if on {
            enableTextSelection()
        } else {
            disableTextSelection()
        }
        if remember {
            PinTextSelectionStore.save(on)
        }
        pinView.isTextSelectionOn = on
        pinView.textModeHintChanged()
        refreshControlPanel()
        pinView.showZoomHUD(on ? L10n.t("选字模式：开", "Live Text: On")
                              : L10n.t("选字模式：关", "Live Text: Off"))
    }

    private func enableTextSelection() {
        isTextSelectionOn = true
        MainActor.assumeIsolated {
            let controller = liveText ?? PinLiveTextController()
            liveText = controller
            controller.attach(to: pinView, image: image)
        }
        installOptionDragMonitor()
    }

    private func disableTextSelection() {
        isTextSelectionOn = false
        if let liveText { MainActor.assumeIsolated { liveText.detach() } }
        liveText = nil
        removeOptionDragMonitor()
    }

    /// 选字模式：拖选文字交给系统覆盖层；按住 ⌥ 在贴图上拖动可移动窗口（面板拖动柄随时可拖）
    private func installOptionDragMonitor() {
        guard optionDragMonitor == nil else { return }
        optionDragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, self.isTextSelectionOn, event.window === self.window,
                  event.modifierFlags.contains(.option) else { return event }
            let mouse = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDown:
                self.optionDragStart = (mouse, self.frame.origin)
                NSCursor.closedHand.set()
                return nil
            case .leftMouseDragged:
                if let start = self.optionDragStart {
                    self.window?.setFrameOrigin(CGPoint(x: start.origin.x + (mouse.x - start.mouse.x),
                                                        y: start.origin.y + (mouse.y - start.mouse.y)))
                    self.moveAccumulator.reset()
                    self.repositionControlPanel()
                }
                return nil
            case .leftMouseUp:
                if self.optionDragStart != nil {
                    self.optionDragStart = nil
                    NSCursor.openHand.set()
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeOptionDragMonitor() {
        if let monitor = optionDragMonitor {
            NSEvent.removeMonitor(monitor)
            optionDragMonitor = nil
        }
        optionDragStart = nil
    }

    // MARK: - 悬浮胶囊条（悬停短延迟 / 点选 / 聚焦浮出；离开自动淡出）

    private func makeControlPanelState() -> PinControlPanel.State {
        PinControlPanel.State(percent: zoomPercent, textSelectionOn: isTextSelectionOn,
                              popover: controlPanelPopover)
    }

    /// 鼠标移入贴图：短延迟后浮出（只挂一个等待任务，鼠标在图上持续移动不会反复重置）
    private func scheduleShowControlPanel() {
        guard controlPanel == nil, controlPanelShowWork == nil,
              !isAllHidden, !isClickThrough, window?.isVisible == true else { return }
        controlPanelHideWork?.cancel()
        controlPanelHideWork = nil
        let work = DispatchWorkItem { [weak self] in
            self?.controlPanelShowWork = nil
            self?.showControlPanelIfNeeded()
        }
        controlPanelShowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverShowDelay, execute: work)
    }

    /// 立即浮出（点选贴图 / 贴图成为 key / 悬停延迟到点）
    private func showControlPanelIfNeeded() {
        guard !isAllHidden, !isClickThrough, window?.isVisible == true else { return }
        controlPanelShowWork?.cancel()
        controlPanelShowWork = nil
        // 选字模式上次开着：第一次悬停 / 交互时才按需挂系统 Live Text（不在开图时建）
        if isTextSelectionOn && liveText == nil {
            enableTextSelection()
        }
        controlPanelHideWork?.cancel()
        controlPanelHideWork = nil
        if controlPanel == nil {
            controlPanelPopover = .none
            let panel = PinControlPanel(state: makeControlPanelState())
            wireControlPanel(panel)
            controlPanel = panel
            if let window {
                window.addChildWindow(panel.panelWindow, ordered: .above)
            }
        }
        controlPanel?.update(makeControlPanelState())
        positionControlPanel()
        controlPanel?.show()
    }

    private func wireControlPanel(_ panel: PinControlPanel) {
        panel.onZoomPreset = { [weak self] index in self?.setZoomPreset(index) }
        panel.onZoomSlider = { [weak self] fraction, phase in self?.handleSlider(fraction: fraction, phase: phase) }
        panel.onZoomStep = { [weak self] delta in self?.stepZoom(delta) }
        panel.onTogglePopover = { [weak self] popover in self?.setControlPanelPopover(popover) }
        panel.onImageOperation = { [weak self] operation in self?.applyImageOperation(operation) }
        panel.onShowRotateMenu = { [weak self] in self?.showRotateFlipMenu() }
        panel.onPadStep = { [weak self] direction in self?.moveByScreenPixels(direction.directions) }
        panel.onToggleTextSelection = { [weak self] in self?.toggleTextSelection() }
        panel.onClose = { [weak self] in self?.close() }
        panel.onGripDragBegan = { [weak self] in self?.gripDragStartOrigin = self?.frame.origin }
        panel.onGripDragDelta = { [weak self] delta in
            guard let self, let start = self.gripDragStartOrigin else { return }
            self.window?.setFrameOrigin(CGPoint(x: start.x + delta.x, y: start.y + delta.y))
            self.moveAccumulator.reset()
            self.repositionControlPanel()
        }
        panel.onRequestKeyWindow = { [weak self] in
            guard let self, let window = self.window, !window.isKeyWindow else { return }
            window.makeKey()
        }
    }

    /// 弹层开关（缩放弹层 / 移动弹层互斥；.none 全关）；胶囊位置不动，窗口向左下展开
    private func setControlPanelPopover(_ popover: PinControlPopover) {
        controlPanelPopover = popover
        refreshControlPanel()
    }

    /// 旋转按钮右键 / ⌥ 点击小菜单：向左旋转 / 向右旋转 / 水平翻转 / 垂直翻转
    private func showRotateFlipMenu() {
        guard let panel = controlPanel, let window else { return }
        let menu = NSMenu()
        for model in PinMenuModel.rotateFlipMenuItems() {
            guard case .action(let action) = model.kind else { continue }
            let operation: PinImageOperation
            switch action {
            case .rotateLeft: operation = .rotateLeft
            case .rotateRight: operation = .rotateRight
            case .flipHorizontal: operation = .flipHorizontal
            case .flipVertical: operation = .flipVertical
            default: continue
            }
            let item = ClosureMenuItem(title: model.title, action: nil, keyEquivalent: "")
            item.target = item
            item.handler = { [weak self] in self?.applyImageOperation(operation) }
            item.action = #selector(ClosureMenuItem.fire)
            menu.addItem(item)
        }
        let anchor: CGPoint
        if let rect = PinControlPanelLayout.rect(for: .rotateRight, popover: panel.state.popover) {
            anchor = CGPoint(x: window.frame.minX + rect.midX, y: window.frame.minY + rect.midY)
        } else {
            anchor = CGPoint(x: window.frame.midX, y: window.frame.midY)
        }
        menu.popUp(positioning: nil, at: anchor, in: nil)
    }

    private func refreshControlPanel() {
        pinView.shadowOn = self.shadowOn
        pinView.borderOn = self.borderOn
        pinView.isInShelf = isInShelf
        guard let controlPanel else { return }
        controlPanel.update(makeControlPanelState())
        positionControlPanel()
    }

    private func repositionControlPanel() {
        positionControlPanel()
    }

    private func positionControlPanel() {
        guard let controlPanel, let window, controlPanel.panelWindow.parent === window else { return }
        let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let target = PinControlPanelLayout.frame(pinFrame: window.frame,
                                                 popover: controlPanel.state.popover,
                                                 visibleFrame: visible)
        if controlPanel.panelWindow.frame != target {
            controlPanel.panelWindow.setFrame(target, display: true)
        }
    }

    private func scheduleHideControlPanel() {
        controlPanelShowWork?.cancel()
        controlPanelShowWork = nil
        controlPanelHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideControlPanelIfPointerOutside() }
        controlPanelHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.panelHideDelay, execute: work)
    }

    private func hideControlPanelIfPointerOutside() {
        guard controlPanel != nil else { return }
        if controlPanel?.isInteracting == true {
            scheduleHideControlPanel()
            return
        }
        let mouse = NSEvent.mouseLocation
        let overPin = window?.frame.contains(mouse) ?? false
        let overPanel = controlPanel?.panelWindow.frame.contains(mouse) ?? false
        if overPin || overPanel {
            scheduleHideControlPanel()
            return
        }
        hideControlPanelNow()
    }

    private func hideControlPanelNow(animated: Bool = true) {
        controlPanelHideWork?.cancel()
        controlPanelHideWork = nil
        controlPanelShowWork?.cancel()
        controlPanelShowWork = nil
        guard let panel = controlPanel else { return }
        controlPanel = nil
        controlPanelPopover = .none
        if let window, panel.panelWindow.parent === window {
            window.removeChildWindow(panel.panelWindow)
        }
        panel.close(animated: animated)
    }

    // MARK: - 移动（方向键 / 移动弹层八向盘）

    /// 按方向集合移动一次：1 屏幕像素 = 1 / backingScale 点（Retina 0.5pt）；斜向两轴各 1 像素
    func moveByScreenPixels(_ directions: PinMoveDirection) {
        let scale = window?.backingScaleFactor ?? 2
        let delta = PinMovement.translation(for: directions, screenScale: scale)
        guard delta != .zero else { return }
        moveWindow(by: delta)
    }

    private func moveWindow(by delta: CGPoint) {
        guard let window else { return }
        // 窗口原点只能是整数点（`setFrameOrigin` 对小数向下取整）：Retina 2x 下「1 屏幕像素 = 0.5pt」
        // 要先在累加器里攒成整点再移，否则 +0.5pt 原地不动（↑ / → 没反应）、−0.5pt 跳 1pt（↓ / ← 走两步）
        let step = moveAccumulator.take(delta)
        guard step != .zero else { return }
        var origin = window.frame.origin
        origin.x += step.x
        origin.y += step.y
        window.setFrameOrigin(origin)
        repositionControlPanel()
    }

    // MARK: - 屏幕配置变化（分辨率 / 缩放 / 插拔显示器）

    func clampToVisibleScreens(_ screens: [NSScreen] = NSScreen.screens) {
        guard let window, let target = Self.targetScreen(for: window.frame, in: screens) else { return }
        let clamped = Self.clampedFrame(window.frame, into: target.visibleFrame)
        if clamped != window.frame {
            window.setFrame(clamped, display: true)
            geometryDidChange()
        }
    }

    static func targetScreen(for frame: CGRect, in screens: [NSScreen]) -> NSScreen? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let containing = screens.first(where: { $0.frame.contains(center) }) { return containing }
        func intersectionArea(_ screen: NSScreen) -> CGFloat {
            let inter = screen.frame.intersection(frame)
            return inter.isNull ? 0 : max(0, inter.width) * max(0, inter.height)
        }
        if let best = screens.max(by: { intersectionArea($0) < intersectionArea($1) }), intersectionArea(best) > 0 {
            return best
        }
        func distanceSquared(_ screen: NSScreen) -> CGFloat {
            let dx = center.x - screen.frame.midX
            let dy = center.y - screen.frame.midY
            return dx * dx + dy * dy
        }
        return screens.min { distanceSquared($0) < distanceSquared($1) }
    }

    static func clampedFrame(_ frame: CGRect, into visible: CGRect) -> CGRect {
        guard frame.width > 0, frame.height > 0, visible.width > 0, visible.height > 0 else { return frame }
        var result = frame
        let fit = min(1, visible.width / frame.width, visible.height / frame.height)
        if fit < 1 {
            let size = CGSize(width: frame.width * fit, height: frame.height * fit)
            result = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                            width: size.width, height: size.height)
        }
        let maxX = max(visible.maxX - result.width, visible.minX)
        let maxY = max(visible.maxY - result.height, visible.minY)
        result.origin.x = min(max(result.minX, visible.minX), maxX)
        result.origin.y = min(max(result.minY, visible.minY), maxY)
        return result
    }

    // MARK: - 复制 / 保存（当前图像）

    private func copyImage() {
        let image = self.image
        Task { @MainActor [weak self] in
            do {
                _ = try await ScreenshotOutput.copyToPasteboardAsync(image)
                pinLogger.info("贴图已复制到剪贴板: \(image.width)×\(image.height)")
            } catch {
                self?.showError(title: L10n.t("复制失败", "Copy failed"), error: error)
            }
        }
    }

    private func saveImage() {
        let panel = NSSavePanel()
        panel.title = L10n.t("保存贴图", "Save Pinned Image")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(
            template: OutputPreferencesStore.load().fileNameTemplate
        )
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                let output = ExportDecorator.decorate(image, preferences: OutputPreferencesStore.load())
                try ScreenshotOutput.writePNG(output, to: url)
                pinLogger.info("贴图已保存到: \(url.path, privacy: .private)（\(self.image.width)×\(self.image.height)）")
            } catch {
                showError(title: L10n.t("保存失败", "Save failed"), error: error)
            }
        }
    }

    private func showError(title: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }

    // MARK: - 键盘（贴图窗口为 key 时生效，不注册全局热键）

    /// 返回 true = 已消费该事件。`PinPanel.sendEvent` 在事件交给第一响应者之前调用。
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            if let direction = PinPadDirection.fromArrowKeyCode(event.keyCode) {
                arrowDirections.remove(direction)
                return true
            }
            return false
        }
        guard event.type == .keyDown else { return false }
        let keyCode = event.keyCode
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // ⌘ 组合：⌘W 关闭 / ⇧⌘W 全部关闭 / ⌘C 复制 / ⌘S 保存
        if flags.contains(.command) {
            if keyCode == 13 && !flags.contains(.option) && !flags.contains(.control) {   // W
                if flags.contains(.shift) {
                    onRequestCloseAll?()
                } else {
                    close()
                }
                return true
            }
            if keyCode == 8 && !flags.contains(.option) && !flags.contains(.control) {   // C
                // 选字模式下选中了文字：把系统 Live Text 的选中文本复制到剪贴板。
                // （helper 没有 Edit → Copy 主菜单，#85 实测只靠第一响应者 ⌘C 不生效 → 这里自己读 selectedText 写剪贴板）
                if isTextSelectionOn {
                    let selected = MainActor.assumeIsolated { liveText?.selectedText ?? "" }
                    if !selected.isEmpty {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(selected, forType: .string)
                        return true
                    }
                }
                onCopyAction()
                return true
            }
            if keyCode == 1 && !flags.contains(.option) && !flags.contains(.control) && !flags.contains(.shift) {  // S
                saveImage()
                return true
            }
            return false
        }
        // ⌃H 隐藏 / 显示全部贴图
        if flags.contains(.control) {
            if keyCode == 4 && !flags.contains(.option) && !flags.contains(.shift) {
                onRequestToggleHideAll?()
                return true
            }
            return false
        }
        if flags.contains(.option) { return false }

        switch keyCode {
        case 4:   // H：切换阴影
            toggleShadow()
            return true
        case 49:  // 空格：标注（打开标注编辑器编辑当前钉图）
            onRequestEdit?()
            return true
        case 123, 124, 125, 126:
            if let direction = PinPadDirection.fromArrowKeyCode(keyCode) {
                arrowDirections.insert(direction)
                let scale = window?.backingScaleFactor ?? 2
                let delta = PinMovement.translation(for: arrowDirections, screenScale: scale)
                moveWindow(by: delta)
                return true
            }
            return false
        case 29:  // 0 → 50%
            setZoomPreset(0)
            return true
        case 18:  // 1 → 100%
            setZoomPreset(1)
            return true
        case 19:  // 2 → 200%
            setZoomPreset(2)
            return true
        case 30:  // ] 变不透明
            applyOpacityStepped(1)
            return true
        case 33:  // [ 变透明
            applyOpacityStepped(-1)
            return true
        case 53, 51, 117:   // Esc / Delete / 前向删除：关掉贴图
            close()
            return true
        default:
            return false
        }
    }

    private func onCopyAction() {
        copyImage()
    }

    private func applyOpacityStepped(_ levels: Int) {
        pinView.applyOpacity(PinOpacity.stepped(from: opacity, levels: levels), notify: true)
    }

    // MARK: - 统一动作入口（VoiceOver 自定义操作 / 右键菜单 / 面板）

    func performPinAction(_ action: PinAction) {
        switch action {
        case .copy: copyImage()
        case .saveAs: saveImage()
        case .actualSize:
            let center = CGPoint(x: frame.midX, y: frame.midY)
            applyZoom(1.0, center: center, showHUD: true)
        case .close: close()
        case .recognizeText: onRequestOCR?()
        case .openFile: onRequestOpenFile?(false)
        case .annotate: onRequestEdit?()
        case .saveToShelf: onRequestSaveToShelf?()
        case .toggleShadow: toggleShadow()
        case .rotateLeft: applyImageOperation(.rotateLeft)
        case .rotateRight: applyImageOperation(.rotateRight)
        case .flipHorizontal: applyImageOperation(.flipHorizontal)
        case .flipVertical: applyImageOperation(.flipVertical)
        case .toggleTextSelection: toggleTextSelection()
        case .zoom50: setZoomPreset(0)
        case .zoom100: setZoomPreset(1)
        case .zoom200: setZoomPreset(2)
        case .zoomOut: stepZoom(-1)
        case .zoomIn: stepZoom(1)
        case .toggleClickThrough: setClickThrough(!isClickThrough)
        case .closeAll: onRequestCloseAll?()
        case .toggleHideAll: onRequestToggleHideAll?()
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        geometryDidChange()
    }

    func windowDidMove(_ notification: Notification) {
        repositionControlPanel()
    }

    /// 点选 / 聚焦（成为 key）→ 立即浮出胶囊条
    func windowDidBecomeKey(_ notification: Notification) {
        showControlPanelIfNeeded()
    }

    func windowDidResignKey(_ notification: Notification) {
        arrowDirections = []
        if controlPanel != nil && NSEvent.pressedMouseButtons == 0 {
            scheduleHideControlPanel()
        }
    }

    func windowWillClose(_ notification: Notification) {
        hideControlPanelNow()
        if let liveText { MainActor.assumeIsolated { liveText.detach() } }
        liveText = nil
        removeOptionDragMonitor()
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 贴图窗口：无边框、浮动层（浮在普通窗口之上）、能接键盘；系统窗口阴影（透明圆角窗口靠 invalidateShadow 刷新）
final class PinPanel: NSPanel {
    /// 贴图窗口层级：`.floating`(3) 往上抬 1 级
    static let panelLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    /// 窗口级按键处理（贴图窗口为 key 时优先于第一响应者消费快捷键；返回 true = 吞掉）
    var keyHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: Self.panelLevel, hasShadow: true)
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        isMovableByWindowBackground = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, let keyHandler, keyHandler(event) {
            return
        }
        super.sendEvent(event)
    }
}

/// 贴图内容视图：画图（默认无描边；可选 1px 细边框，是视图覆盖层、不改原图）、拖动 / 四角等比缩放 / 滚轮缩放、右键菜单、键盘
private final class PinView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    /// 100% 时的显示尺寸（点）
    var baseSize: CGSize = .zero
    var shadowOn = true { didSet { needsDisplay = true } }
    /// 1px 细边框（只画在视图上，不改 `image`）
    var borderOn = false { didSet { needsDisplay = true } }
    var isClickThrough = false
    var isInShelf = false
    var isAllHidden = false
    var isTextSelectionOn = false

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?
    var onOpacityChanged: ((CGFloat) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var onPointerEnter: (() -> Void)?
    /// 鼠标按下贴图（点选 / 聚焦）：立即显示胶囊条
    var onPointerDown: (() -> Void)?
    var onPointerExit: (() -> Void)?
    var onGeometryChanged: (() -> Void)?
    var onRecognizeText: (() -> Void)?
    var onOpenFile: ((Bool) -> Void)?
    var onAnnotate: (() -> Void)?
    var onSaveToShelf: (() -> Void)?
    var onToggleShadow: (() -> Void)?
    var onToggleBorder: (() -> Void)?
    var onRotateLeft: (() -> Void)?
    var onRotateRight: (() -> Void)?
    var onFlipHorizontal: (() -> Void)?
    var onFlipVertical: (() -> Void)?
    var onToggleTextSelection: (() -> Void)?
    var onZoomPreset: ((Int) -> Void)?
    var onStepZoom: ((Int) -> Void)?
    var onRequestCloseAll: (() -> Void)?
    var onRequestToggleHideAll: (() -> Void)?

    var opacity: CGFloat = 1 {
        didSet { window?.alphaValue = opacity }
    }

    private var hudText: String?
    private var hudWorkItem: DispatchWorkItem?

    func applyOpacity(_ value: CGFloat, notify: Bool) {
        let clamped = PinOpacity.clamped(value)
        guard clamped != opacity else { return }
        opacity = clamped
        if notify {
            onOpacityChanged?(clamped)
            showHUD(String(format: "%.0f%%", clamped * 100))
        }
    }

    func showZoomHUD(_ text: String) {
        showHUD(text)
    }

    private func showHUD(_ text: String) {
        hudText = text
        hudWorkItem?.cancel()
        needsDisplay = true
        let work = DispatchWorkItem { [weak self] in
            self?.hudText = nil
            self?.hudWorkItem = nil
            self?.needsDisplay = true
        }
        hudWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private enum Corner {
        case bottomLeft, bottomRight, topLeft, topRight
        var isRight: Bool { self == .bottomRight || self == .topRight }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    private enum DragMode {
        case none
        case move
        case resize(Corner)
    }

    private var dragMode: DragMode = .none
    private var mouseDownScreenPoint: CGPoint = .zero
    private var frameAtMouseDown: CGRect = .zero
    private var hoveredCorner: Corner?
    private var hoverTrackingArea: NSTrackingArea?

    private let cornerHitSize: CGFloat = 14
    private let minSide: CGFloat = 32

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
        let body = bounds.insetBy(dx: s, dy: s)
        if body.width > 0, body.height > 0 {
            addCursorRect(body, cursor: .openHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerEnter?()
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerEnter?()
        let corner = corner(at: convert(event.locationInWindow, from: nil))
        if corner != hoveredCorner {
            hoveredCorner = corner
            needsDisplay = true
            if case .none = dragMode {
                (corner == nil ? NSCursor.openHand : NSCursor.arrow).set()
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredCorner != nil {
            hoveredCorner = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
        onPointerExit?()
    }

    func textModeHintChanged() {
        needsDisplay = true
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let displaySize = baseSize.width > 0 && baseSize.height > 0 ? baseSize : bounds.size
        let palette = PanelStyle.currentPalette
        let radius = min(PanelStyle.cornerRadius, min(bounds.width, bounds.height) / 2)

        // 图按统一面板圆角裁切
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        NSImage(cgImage: image, size: displaySize).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()

        // 外观：1px 细描边只画在视图上（覆盖层，不写进 `image` 像素，也不影响复制 / 保存 / OCR / 标注）；
        // 由「显示边框」独立开关控制，默认关（不再跟着「取消阴影」自动出现）。
        if PinBorder.isVisible(shadowOn: shadowOn, borderOn: borderOn) {
            let inset: CGFloat = 0.5
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                      xRadius: max(radius - inset, 0), yRadius: max(radius - inset, 0))
            border.lineWidth = 1
            (palette.isDark ? palette.borderColor : palette.outerStrokeColor).setStroke()
            border.stroke()
        }

        // 四角悬停：画一个白色角标（配深色描边，深浅底图都看得清）
        if let hoveredCorner {
            let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
            let inset: CGFloat = 3
            let length = max(5, min(12, s - 2))
            let x = hoveredCorner.isRight ? bounds.width - inset : inset
            let y = hoveredCorner.isTop ? bounds.height - inset : inset
            let dx: CGFloat = hoveredCorner.isRight ? -length : length
            let dy: CGFloat = hoveredCorner.isTop ? -length : length
            let path = NSBezierPath()
            path.move(to: CGPoint(x: x + dx, y: y))
            path.line(to: CGPoint(x: x, y: y))
            path.line(to: CGPoint(x: x, y: y + dy))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor(calibratedWhite: 0, alpha: 0.55).setStroke()
            path.lineWidth = 3.5
            path.stroke()
            NSColor(calibratedWhite: 1, alpha: 0.95).setStroke()
            path.lineWidth = 1.75
            path.stroke()
        }

        // 临时数值 HUD：底部居中小胶囊
        if let hudText, bounds.width >= 24, bounds.height >= 20 {
            let padding: CGFloat = 6
            let fontSize: CGFloat = bounds.width < 70 ? 8 : 10.5
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = (hudText as NSString).size(withAttributes: attrs)
            let bubbleW = min(textSize.width + padding * 2, max(bounds.width - 4, 0))
            let bubbleH = min(textSize.height + 5, max(bounds.height - 4, 0))
            let bubbleRect = CGRect(x: bounds.midX - bubbleW / 2, y: 3, width: bubbleW, height: bubbleH)
            let bubblePath = NSBezierPath(roundedRect: bubbleRect, xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 0.06, alpha: 0.82).setFill()
            bubblePath.fill()
            NSColor(calibratedWhite: 1, alpha: 0.22).setStroke()
            bubblePath.lineWidth = 1
            bubblePath.stroke()
            (hudText as NSString).draw(in: CGRect(x: bubbleRect.minX + 2, y: bubbleRect.midY - textSize.height / 2,
                                                  width: bubbleRect.width - 4, height: textSize.height),
                                       withAttributes: attrs)
        }
    }

    // MARK: - 鼠标（拖动 / 四角缩放 / 滚轮）

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        onPointerDown?()
        let point = convert(event.locationInWindow, from: nil)
        mouseDownScreenPoint = NSEvent.mouseLocation
        frameAtMouseDown = window?.frame ?? frame
        if let corner = corner(at: point) {
            dragMode = .resize(corner)
        } else {
            dragMode = .move
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - mouseDownScreenPoint.x
        let dy = now.y - mouseDownScreenPoint.y
        switch dragMode {
        case .none:
            break
        case .move:
            window?.setFrameOrigin(CGPoint(x: frameAtMouseDown.minX + dx, y: frameAtMouseDown.minY + dy))
            onGeometryChanged?()
        case .resize(let corner):
            resizeByDrag(corner: corner, dx: dx, dy: dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
        hoveredCorner = corner(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
        (hoveredCorner == nil ? NSCursor.openHand : NSCursor.arrow).set()
    }

    private func resizeByDrag(corner: Corner, dx: CGFloat, dy: CGFloat) {
        guard let window, baseSize.width > 0, baseSize.height > 0 else { return }
        let base = frameAtMouseDown
        let aspect = baseSize.width / baseSize.height

        let widthDeltaFromX = corner.isRight ? dx : -dx
        let widthDeltaFromY = (corner.isTop ? dy : -dy) * aspect
        let widthDelta = abs(widthDeltaFromX) >= abs(widthDeltaFromY) ? widthDeltaFromX : widthDeltaFromY

        var newWidth = base.width + widthDelta
        let minWidth = max(minSide, minSide * aspect)
        newWidth = max(newWidth, minWidth)
        var newHeight = newWidth / aspect
        if newHeight < minSide {
            newHeight = minSide
            newWidth = newHeight * aspect
        }

        var newFrame = base
        newFrame.origin.x = corner.isRight ? base.minX : base.maxX - newWidth
        newFrame.origin.y = corner.isTop ? base.minY : base.maxY - newHeight
        newFrame.size = CGSize(width: newWidth, height: newHeight)
        window.setFrame(newFrame, display: true)
        onGeometryChanged?()
    }

    private func corner(at point: CGPoint) -> Corner? {
        let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
        let candidates: [(Corner, CGRect)] = [
            (.bottomLeft, CGRect(x: 0, y: 0, width: s, height: s)),
            (.bottomRight, CGRect(x: bounds.width - s, y: 0, width: s, height: s)),
            (.topLeft, CGRect(x: 0, y: bounds.height - s, width: s, height: s)),
            (.topRight, CGRect(x: bounds.width - s, y: bounds.height - s, width: s, height: s))
        ]
        return candidates.first { $0.1.contains(point) }?.0
    }

    // MARK: - 滚轮缩放（以鼠标位置为锚；可超过 200%，面板读数同步实际值）

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0, baseSize.width > 0, baseSize.height > 0, let window else { return }
        let factor: CGFloat
        if event.hasPreciseScrollingDeltas {
            factor = CGFloat(exp(Double(delta) * 0.01))
        } else {
            factor = delta > 0 ? 1.1 : 1 / 1.1
        }
        guard let newFrame = PinZoom.frameByScrolling(frame: window.frame, baseSize: baseSize,
                                                      factor: factor, anchor: NSEvent.mouseLocation) else { return }
        window.setFrame(newFrame, display: true)
        onGeometryChanged?()
        showHUD(PinZoom.percentText(forPercent: PinZoom.percent(frame: newFrame, baseSize: baseSize)))
    }

    /// 回到 100%（以窗口中心为锚）
    func resetToActualSize() {
        guard let window, baseSize.width > 0, baseSize.height > 0 else { return }
        let frame = window.frame
        let origin = CGPoint(x: frame.midX - baseSize.width / 2, y: frame.midY - baseSize.height / 2)
        window.setFrame(CGRect(origin: origin, size: baseSize), display: true)
        onGeometryChanged?()
        showHUD("100%")
    }

    // MARK: - 无障碍（VoiceOver）

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }

    override func accessibilityLabel() -> String? {
        guard let image else { return L10n.t("贴图", "Pinned image") }
        return AccessibilityLabels.pin(pixelWidth: image.width, pixelHeight: image.height)
    }

    override func accessibilityHelp() -> String? { AccessibilityLabels.pinHelp() }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        AccessibilityItems.pinActions().map { action in
            NSAccessibilityCustomAction(name: AccessibilityLabels.pinAction(action)) { [weak self] in
                self?.performPinAction(action)
                return true
            }
        }
    }

    func performPinAction(_ action: PinAction) {
        switch action {
        case .copy: onCopy?()
        case .saveAs: onSave?()
        case .actualSize: resetToActualSize()
        case .close: onClose?()
        case .recognizeText: onRecognizeText?()
        case .openFile: onOpenFile?(false)
        case .annotate: onAnnotate?()
        case .saveToShelf: onSaveToShelf?()
        case .toggleShadow: onToggleShadow?()
        case .rotateLeft: onRotateLeft?()
        case .rotateRight: onRotateRight?()
        case .flipHorizontal: onFlipHorizontal?()
        case .flipVertical: onFlipVertical?()
        case .toggleTextSelection: onToggleTextSelection?()
        case .zoom50: onZoomPreset?(0)
        case .zoom100: onZoomPreset?(1)
        case .zoom200: onZoomPreset?(2)
        case .zoomOut: onStepZoom?(-1)
        case .zoomIn: onStepZoom?(1)
        case .toggleClickThrough: onToggleClickThrough?()
        case .closeAll: onRequestCloseAll?()
        case .toggleHideAll: onRequestToggleHideAll?()
        }
    }

    // MARK: - 右键菜单（纯模型 `PinMenuModel` 生成，只放低频动作）

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let optionHeld = event.modifierFlags.contains(.option) || NSEvent.modifierFlags.contains(.option)
        let context = PinMenuContext(shadowOn: shadowOn,
                                     borderOn: borderOn,
                                     isClickThrough: isClickThrough,
                                     opacity: opacity,
                                     textSelectionOn: isTextSelectionOn,
                                     inShelf: isInShelf,
                                     optionHeld: optionHeld,
                                     isAllHidden: isAllHidden)
        let model = PinMenuModel.rightClickMenu(context: context)
        let menu = NSMenu()
        for item in model {
            menu.addItem(makeMenuItem(item, optionHeld: optionHeld))
        }
        menu.popUp(positioning: nil, at: point, in: self)
    }

    private func makeMenuItem(_ model: PinMenuItem, optionHeld: Bool) -> NSMenuItem {
        if case .separator = model.kind {
            return NSMenuItem.separator()
        }
        let item = ClosureMenuItem(title: model.title, action: nil, keyEquivalent: model.keyEquivalent)
        item.target = item
        if !model.keyEquivalent.isEmpty {
            item.keyEquivalentModifierMask = model.modifiers.nsFlags
        }
        if let checked = model.checked {
            item.state = checked ? .on : .off
        }
        item.isEnabled = model.isEnabled
        if model.isDestructive {
            DestructiveUI.styleMenuItem(item)
        }
        if case .submenu = model.kind {
            let submenu = NSMenu()
            for child in model.submenu {
                submenu.addItem(makeMenuItem(child, optionHeld: optionHeld))
            }
            item.submenu = submenu
        } else if case .action(let action) = model.kind {
            item.handler = { [weak self] in
                self?.handleMenuAction(action, optionHeld: optionHeld)
            }
            item.action = #selector(ClosureMenuItem.fire)
        }
        return item
    }

    private func handleMenuAction(_ action: PinMenuAction, optionHeld: Bool) {
        switch action {
        case .copy: onCopy?()
        case .recognizeText: onRecognizeText?()
        case .saveAs: onSave?()
        case .openFile: onOpenFile?(optionHeld)
        case .annotate: onAnnotate?()
        case .rotateLeft: onRotateLeft?()
        case .rotateRight: onRotateRight?()
        case .flipHorizontal: onFlipHorizontal?()
        case .flipVertical: onFlipVertical?()
        case .saveToShelf: onSaveToShelf?()
        case .toggleShadow: onToggleShadow?()
        case .toggleBorder: onToggleBorder?()
        case .opacity(let value): applyOpacity(value, notify: true)
        case .clickThrough: onToggleClickThrough?()
        case .close: onClose?()
        case .closeAll: onRequestCloseAll?()
        case .toggleHideAll: onRequestToggleHideAll?()
        }
    }
}

/// 右键菜单项：带闭包回调的 NSMenuItem（避免一堆 @objc selector）
private final class ClosureMenuItem: NSMenuItem {
    var handler: (() -> Void)?

    @objc func fire() {
        handler?()
    }
}

private extension PinMenuModifiers {
    var nsFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        return flags
    }
}
