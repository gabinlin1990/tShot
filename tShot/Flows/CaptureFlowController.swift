import Cocoa
import UniformTypeIdentifiers
import os

private let captureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Capture")

/// 一次截图的完整流程编排：
/// 入口守卫 → 权限检查 → 逐屏冻结截图 → 铺不透明遮罩（SelectionView）→
/// 确认（写剪贴板）/ 保存（NSSavePanel → PNG）/ 取消 / 保存取消后恢复遮罩。
/// AppDelegate 只负责状态栏菜单与热键接线，触发时调 `start()`。
///
/// 跨屏选区：选区只在**起始屏**那个视图里维护，但允许它越过本屏边缘（见 `SelectionView.allowsCrossScreenSelection`）；
/// 本控制器负责把选区广播给其它屏的遮罩做高亮（`broadcastCrossScreenSelection`），
/// 并在确认 / 保存 / 贴图时按 `CrossScreenCompose.plan` 逐屏裁剪再拼成一张图。
final class CaptureFlowController {
    /// 一块屏的遮罩上下文：屏 + 它的低内存冻结快照 + 遮罩窗口/视图
    private struct MaskTarget {
        let screen: NSScreen
        let snapshot: ScreenSnapshot
        let window: MaskWindow
        let view: SelectionView
    }

    /// 合成结果
    private struct ComposedImage {
        let image: CGImage
        /// 图在屏幕上占的尺寸（点）
        let pointSize: CGSize
        /// 实际出图区域（全局屏幕坐标，点）——贴图定位用
        let globalRect: CGRect
    }

    private var maskTargets: [MaskTarget] = []
    private var isPreparing = false
    /// 延时截图进行中（倒计时窗 + 取消用）
    private var countdownTask: Task<Void, Never>?
    private var countdownHUD: CaptureCountdownHUD?
    private var isCountingDown = false
    private var isSaving = false
    /// 下一次铺好的遮罩是否走「全局 OCR 选区模式」（框选松手自动识别）
    private var autoOCRNextCapture = false
    /// 正在进行的「长截图」模式（nil = 不在长截图里）
    private var longCapture: LongCaptureController?
    /// 本次截图的命名上下文（`{app}` / `{title}` / `{seq}`）：触发瞬间取，保存 / 自动保存时用
    private var naming = FileNameContext.empty

    /// 截图时是否把系统鼠标指针画进画面（设置 → 截图，默认关）
    private var showsCursorInCapture: Bool {
        OutputPreferencesStore.load().showsCursorInCapture
    }

    /// 是否有截图相关流程在进行（遮罩在屏 / 准备 / 保存 / 长截图进行中）——录屏入口据此互斥
    var isBusy: Bool {
        maskTargets.contains { $0.window.isVisible } || isPreparing || isSaving || longCapture != nil
    }
    /// 打开遮罩之前的前台 App：进入长截图、遮罩退场后要把焦点还给它
    private var previousApp: NSRunningApplication?

    /// 开始一次截图（热键 / 菜单都走这里）；已有遮罩在屏上、或正在准备/保存时忽略。
    /// - Parameter ocr: true = 全局 OCR 选区模式：框选松手后自动识别，不再等回车 / t
    func start(ocr: Bool = false) {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, longCapture == nil else { return }
        autoOCRNextCapture = ocr
        previousApp = NSWorkspace.shared.frontmostApplication

        guard ScreenPermission.isGranted else {
            autoOCRNextCapture = false
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            // 系统授权弹窗只弹一次：用户拒绝过就不再调 request（否则 macOS 15+ 每次按热键都重弹），只给自家提示
            if ScreenPermission.shouldRequest {
                ScreenPermission.request()
            }
            showPermissionAlert()
            return
        }
        ScreenPermission.noteGranted()
        // 文件名占位符 {app} / {title} 要在还焦点给原 App 之前取（此刻前台还是被截的那个 App）
        naming = CaptureNamingContext.current(frontmostApp: previousApp)

        isPreparing = true
        let delaySeconds = CaptureDelay.load().seconds
        countdownTask = Task { @MainActor in
            defer {
                self.isPreparing = false
                self.isCountingDown = false
                self.countdownHUD?.close()
                self.countdownHUD = nil
                self.countdownTask = nil
            }
            if delaySeconds > 0 {
                self.isCountingDown = true
                let hud = CaptureCountdownHUD()
                hud.onCancel = {
                    _ = self.cancelPendingCountdownIfNeeded()
                }
                self.countdownHUD = hud
                for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                    hud.update(seconds: remaining)
                    do {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    } catch {
                        return   // 再次按截图热键取消
                    }
                }
                hud.close()
                self.countdownHUD = nil
                // 等倒计时窗彻底下屏再抓屏，避免把提示窗截进去；
                // 这 80ms 里再按截图热键仍算取消（isCountingDown 还是 true，sleep 被取消就真的不抓了）
                do {
                    try await Task.sleep(nanoseconds: 80_000_000)
                } catch {
                    return
                }
                self.isCountingDown = false
            }
            do {
                // 1. 逐屏截成"冻结画面"并立刻压成低内存快照（预览图 + 分块 PNG）；
                //    每屏处理完就释放整屏原图，避免把所有屏的原图同时留在内存里
                var frozen: [(screen: NSScreen, snapshot: ScreenSnapshot)] = []
                // 逐屏抓取（含跨屏各屏）：是否把鼠标指针画进画面跟着设置走（默认关）
                let showsCursor = self.showsCursorInCapture
                for screen in NSScreen.screens {
                    // 贴图窗口算进画面：二次截图能把贴在屏幕上的图一起框进去
                    let image = try await ScreenCapturer.captureFullScreen(
                        screen,
                        includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                        showsCursor: showsCursor
                    )
                    guard let snapshot = ScreenSnapshot(image: image) else {
                        throw CaptureError.encodeFailed
                    }
                    frozen.append((screen: screen, snapshot: snapshot))
                }
                // 2. 再用快照铺遮罩
                self.presentMask(frozen: frozen)
            } catch {
                self.autoOCRNextCapture = false
                self.showError(error)
            }
        }
    }

    /// 延时倒计时中再次按截图热键：取消这次待执行的截图；不在倒计时返回 false
    func cancelPendingCountdownIfNeeded() -> Bool {
        guard isCountingDown else { return false }
        countdownTask?.cancel()
        return true
    }

    /// 记下这次选区（按屏幕 displayID + 全局坐标），给「重复上次选区」用
    private func recordLastSelection(screen: NSScreen, rect: CGRect) {
        guard let id = screen.displayID else { return }
        LastCaptureSelectionStore.save(displayID: id, rect: rect)
    }

    // MARK: - 直达入口（全屏截图 / 窗口截图：不进选区遮罩）

    /// 全屏截图直达入口：截鼠标所在屏幕整屏（不进遮罩），直接走当前确认动作链路
    /// （默认保存行为 / 暂存 / 通知 / 自动保存 / 上次选区记录都与选区截图一致）。
    /// 已有选区流程 / 录制占着时忽略；没授权时走与选区截图相同的权限提示。
    func startFullScreenCapture() {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, longCapture == nil else { return }
        autoOCRNextCapture = false
        guard requireScreenPermission() else { return }
        naming = CaptureNamingContext.current(frontmostApp: NSWorkspace.shared.frontmostApplication)
        let point = NSEvent.mouseLocation
        guard let screen = screen(containing: point) else {
            NSSound.beep()
            return
        }
        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 贴图窗口算进画面（与选区截图同一口径）；鼠标指针跟着设置走
                let image = try await ScreenCapturer.captureFullScreen(
                    screen,
                    includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                    showsCursor: self.showsCursorInCapture
                )
                self.recordLastSelection(screen: screen, rect: screen.frame)
                captureLogger.info("全屏截图: \(image.width)×\(image.height)px @ \(screen.localizedName, privacy: .public)")
                self.performConfirmAction(image: image, pointSize: screen.frame.size, screenRect: screen.frame)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 窗口截图直达入口：截鼠标下最前面的可见普通窗口（不进遮罩），走当前确认动作链路。
    /// 找不到窗口 / 抓取失败只给声音轻提示（不弹窗、不崩）。
    func startWindowCapture() {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, longCapture == nil else { return }
        autoOCRNextCapture = false
        guard requireScreenPermission() else { return }
        naming = CaptureNamingContext.current(frontmostApp: NSWorkspace.shared.frontmostApplication)
        let point = NSEvent.mouseLocation
        guard let target = WindowCandidateProvider.topmostWindow(at: point),
              SelectionGeometry.isValid(target.frame) else {
            captureLogger.info("窗口截图: 鼠标下没有可用窗口")
            NSSound.beep()
            return
        }
        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 窗口尺寸 = frame 点大小；像素以返回的 CGImage 实际尺寸为准
                let image = try await ScreenCapturer.captureWindow(windowID: target.windowID,
                                                                   pointSize: target.frame.size)
                if let hostScreen = NSScreen.screens.first(where: { $0.frame.intersects(target.frame) }) {
                    self.recordLastSelection(screen: hostScreen, rect: target.frame)
                }
                captureLogger.info("窗口截图: \(image.width)×\(image.height)px（窗口 \(target.windowID)）")
                self.performConfirmAction(image: image, pointSize: target.frame.size, screenRect: target.frame)
            } catch {
                captureLogger.error("窗口截图失败: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    /// 屏幕录制权限检查（直达入口用）：未授权时激活 App、按策略请求系统授权并弹自家说明；
    /// 已授权时记一次「已授权」（清掉拒绝标记）。返回是否已授权。
    private func requireScreenPermission() -> Bool {
        guard ScreenPermission.isGranted else {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if ScreenPermission.shouldRequest {
                ScreenPermission.request()
            }
            showPermissionAlert()
            return false
        }
        ScreenPermission.noteGranted()
        return true
    }

    /// 包含某个全局屏幕坐标（Cocoa 点）的屏幕；不在任何屏上时退回主屏 / 第一块屏
    private func screen(containing point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let index = WindowCapturePicker.screenIndex(containing: point, in: screens.map(\.frame)) {
            return screens[index]
        }
        return NSScreen.main ?? screens.first
    }

    /// 重复上次选区：按上次的位置/大小直接截一次（不进遮罩），走当前确认动作（复制/保存/贴图…）。
    /// 选区可能跨屏：与选区相交的每块屏各自整屏抓取，再按 `CrossScreenCompose` 拼回一张图
    /// （单屏时输出与旧版逐像素一致）。
    func startRepeatLastSelection() {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, longCapture == nil else { return }
        autoOCRNextCapture = false
        previousApp = NSWorkspace.shared.frontmostApplication
        guard let record = LastCaptureSelectionStore.load() else {
            NSSound.beep()
            return
        }
        guard ScreenPermission.isGranted else {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            if ScreenPermission.shouldRequest { ScreenPermission.request() }
            showPermissionAlert()
            return
        }
        ScreenPermission.noteGranted()
        naming = CaptureNamingContext.current(frontmostApp: previousApp)
        let wanted = record.rect.standardized
        guard SelectionGeometry.isValid(wanted) else {
            NSSound.beep()
            return
        }
        // 与选区有 ≥1pt 交集的屏都要抓（跨屏选区）；顺序沿用 NSScreen.screens
        let targetScreens = NSScreen.screens.filter { screen in
            let portion = wanted.intersection(screen.frame)
            return !portion.isNull && portion.width >= 1 && portion.height >= 1
        }
        guard !targetScreens.isEmpty else {
            NSSound.beep()
            return
        }
        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                var images: [CGImage] = []
                var specs: [CrossScreenCompose.ScreenSpec] = []
                let showsCursor = self.showsCursorInCapture
                for screen in targetScreens {
                    let image = try await ScreenCapturer.captureFullScreen(
                        screen,
                        includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                        showsCursor: showsCursor
                    )
                    images.append(image)
                    specs.append(CrossScreenCompose.ScreenSpec(
                        frame: screen.frame,
                        pixelSize: CGSize(width: image.width, height: image.height)
                    ))
                }
                guard let plan = CrossScreenCompose.plan(selection: wanted, screens: specs) else {
                    throw CaptureError.cropFailed
                }
                var pieces: [CGImage] = []
                for piece in plan.pieces {
                    guard images.indices.contains(piece.screenIndex),
                          let cropped = images[piece.screenIndex].cropping(to: piece.crop) else {
                        throw CaptureError.cropFailed
                    }
                    pieces.append(cropped)
                }
                let image: CGImage
                if plan.pieces.count == 1, let only = pieces.first {
                    image = only        // 单屏：直接裁片，与旧版逐像素一致
                } else {
                    guard let stitched = ScreenCapturer.stitch(plan: plan, images: pieces) else {
                        throw CaptureError.cropFailed
                    }
                    image = stitched
                }
                self.recordLastSelection(screen: targetScreens[0], rect: plan.selection)
                captureLogger.info("重复上次选区: \(image.width)×\(image.height)px @ (\(Int(plan.selection.minX)), \(Int(plan.selection.minY)))（\(plan.pieces.count) 块屏）")
                self.performConfirmAction(image: image, pointSize: plan.selection.size, screenRect: plan.selection)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 用冻结快照铺遮罩：窗口不透明，画的就是刚才截到的降采样预览，底下没有真实窗口可点
    private func presentMask(frozen: [(screen: NSScreen, snapshot: ScreenSnapshot)]) {
        // 把 App 真正顶到前台，遮罩窗口才能成为 key window 接到 ESC / 回车。
        // 注意：macOS 14 新的 NSApp.activate() 在热键唤起这种后台时机不生效（实测 isActive 仍 false），
        // 只有 activate(ignoringOtherApps:) 能把 App 激活。
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let autoOCR = autoOCRNextCapture
        autoOCRNextCapture = false
        var targets: [MaskTarget] = []
        for (index, item) in frozen.enumerated() {
            let window = MaskWindow(screen: item.screen, snapshot: item.snapshot)
            guard let view = window.contentView as? SelectionView else { continue }
            // 跨屏选区：允许选区越过本屏边缘，拖到相邻屏继续拉框
            view.allowsCrossScreenSelection = true
            // 全局 OCR 入口：框选松手自动识别（不再等回车 / t）
            view.autoOCROnRelease = autoOCR
            view.onAutoOCRSelection = { [weak self, weak view] viewRect in
                MainActor.assumeIsolated {
                    guard let self, let view, let index = self.maskIndex(of: view) else { return }
                    self.performOCR(ownerIndex: index, viewRect: viewRect)
                }
            }

            view.onCancel = { [weak self] in
                self?.closeMaskWindows()
            }
            // 选区变了 → 同步给其它屏的遮罩（高亮显示）
            view.onSelectionChanged = { [weak self, weak view] localRect in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.broadcastCrossScreenSelection(ownerIndex: index, localRect: localRect)
            }
            // 选区定下来（拖框松手）→ 释放副屏遮罩，之后选区只能在本屏内调整
            view.onSelectionSettled = { [weak self, weak view] isValid in
                guard let self, let view else { return }
                if isValid {
                    self.releasePassiveMasks(ownerView: view)
                } else {
                    self.clearCrossScreenHighlights()
                }
            }
            view.onConfirm = { [weak self, weak view] viewRect, annotations, transform in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performConfirm(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                    transform: transform)
            }
            view.onPin = { [weak self, weak view] viewRect, annotations, transform in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                do {
                    let result = try self.composeAndClose(ownerIndex: index, viewRect: viewRect,
                                                          annotations: annotations, transform: transform)
                    PinManager.shared.pin(image: result.image, pointSize: result.pointSize, near: result.globalRect)
                    captureLogger.info("已贴图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                    self.addToShelf(image: result.image, pointSize: result.pointSize)
                    self.notify(image: result.image, action: .pin)
                } catch {
                    self.showError(error)
                }
            }
            // ⌘C：强制复制到剪贴板（不受「确认动作」设置影响），复制后关遮罩
            view.onCopy = { [weak self, weak view] viewRect, annotations, transform in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performCopy(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                 transform: transform)
            }
            // 保存：保存面板要能在取消后回到遮罩继续编辑，所以只合成、不关遮罩
            view.onSave = { [weak self, weak view] viewRect, annotations, transform in
                guard let self, let view, let index = self.maskIndex(of: view),
                      let globalRect = self.globalRect(ownerIndex: index, viewRect: viewRect) else { return }
                do {
                    let result = try self.composeFinalImage(targets: self.maskTargets, ownerIndex: index,
                                                            globalRect: globalRect, viewRect: viewRect,
                                                            annotations: annotations, transform: transform)
                    self.promptSave(result.image, pointSize: result.pointSize)
                } catch {
                    self.showError(error)
                }
            }
            // 注意：这里只弱引用 window，不要捕获整屏冻结图（item / image）；
            // 否则 MaskWindow → contentView(SelectionView) → 闭包 → MaskWindow 形成环，
            // 每次截图都会把整屏遮罩窗口和 4K 截图留在内存里（内存随截图次数一路涨）。
            let ownerScreen = item.screen
            view.onLongCapture = { [weak self, weak view, weak window] viewRect in
                guard let self, let view, let window else { return }
                // 视图坐标 → 窗口坐标 → 屏幕（全局）坐标；交给长截图模式
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                // 长截图只跟着**一块屏**滚动：跨屏选区时取落在起始屏内的那部分
                let onOwnerScreen = screenRect.intersection(ownerScreen.frame)
                guard SelectionGeometry.isValid(onOwnerScreen) else {
                    NSSound.beep()
                    return
                }
                self.beginLongCapture(screen: ownerScreen, screenRect: onOwnerScreen)
            }

            if index == 0 {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
            } else {
                window.orderFrontRegardless()
            }
            // 轻微淡入（0.12s）：窗口此时已经是 key window，回车 / ESC / 拖动立刻可用，不拖慢手感
            window.fadeIn()
            targets.append(MaskTarget(screen: item.screen, snapshot: item.snapshot, window: window, view: view))
        }
        maskTargets = targets
    }

    // MARK: - 跨屏遮罩的释放

    /// 视图在 maskTargets 里的当前下标（释放副屏遮罩后数组会缩短，所以统一现查、不缓存下标）
    private func maskIndex(of view: SelectionView) -> Int? {
        maskTargets.firstIndex { $0.view === view }
    }

    /// 选区定下来了（起始屏拖框松手且有效）：关掉其它屏的遮罩窗口、丢掉它们的快照，只留起始屏一项。
    /// 起始屏视图那边同时把 `allowsCrossScreenSelection` 关掉 —— 之后选区只能在本屏内移动 / 拉伸。
    private func releasePassiveMasks(ownerView: SelectionView) {
        guard let ownerIndex = maskTargets.firstIndex(where: { $0.view === ownerView }) else { return }
        let owner = maskTargets[ownerIndex]
        for (index, target) in maskTargets.enumerated() where index != ownerIndex {
            target.view.crossScreenHighlight = nil
            target.window.contentView = nil      // 断开窗口对 SelectionView（快照）的引用
            target.window.close()
        }
        maskTargets = [owner]
    }

    /// 拖框松手但选区无效（只是点了一下）：只收掉其它屏上的跨屏高亮，遮罩都留着
    private func clearCrossScreenHighlights() {
        for target in maskTargets { target.view.crossScreenHighlight = nil }
    }

    // MARK: - 跨屏选区

    /// 起始屏视图里的选区变了 → 换算成全局屏幕坐标，广播给其它屏的遮罩视图：
    /// 它们只把落在自己屏上的那一块高亮画出来（`crossScreenHighlight`），不参与交互。
    private func broadcastCrossScreenSelection(ownerIndex: Int, localRect: CGRect?) {
        guard maskTargets.indices.contains(ownerIndex) else { return }
        let owner = maskTargets[ownerIndex]
        let globalRect: CGRect? = localRect.flatMap { rect in
            guard SelectionGeometry.isValid(rect) else { return nil }
            // 视图坐标 → 窗口坐标 → 屏幕（全局）坐标
            return owner.window.convertToScreen(owner.view.convert(rect, to: nil))
        }
        for (index, target) in maskTargets.enumerated() where index != ownerIndex {
            guard let globalRect else {
                target.view.crossScreenHighlight = nil
                continue
            }
            let windowRect = target.window.convertFromScreen(globalRect)
            let local = target.view.convert(windowRect, from: nil)
            target.view.crossScreenHighlight = local.intersects(target.view.bounds) ? local : nil
        }
    }

    /// 回车 / 工具栏 ✓：按设置的「确认动作」走。
    /// - 保存动作先不关遮罩（保存面板取消后还能回来继续编辑）
    /// - 复制 / 贴图动作：合成完立刻关遮罩再执行
    private func performConfirm(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                                transform: OutputTransform) {
        do {
            let preferences = OutputPreferencesStore.load()
            if preferences.confirmAction == .save {
                guard let globalRect = globalRect(ownerIndex: ownerIndex, viewRect: viewRect) else {
                    throw CaptureError.cropFailed
                }
                let result = try composeFinalImage(targets: maskTargets, ownerIndex: ownerIndex,
                                                   globalRect: globalRect, viewRect: viewRect,
                                                   annotations: annotations, transform: transform)
                captureLogger.info("确认截图（保存）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                // 保存成功后才记「上次选区」（取消保存面板不该把没确认过的选区记进去）
                let record = maskTargets.indices.contains(ownerIndex)
                    ? (screen: maskTargets[ownerIndex].screen, rect: result.globalRect)
                    : nil
                promptSave(result.image, pointSize: result.pointSize, recordSelection: record)
            } else {
                let result = try composeAndClose(ownerIndex: ownerIndex, viewRect: viewRect,
                                                 annotations: annotations, transform: transform)
                captureLogger.info("确认截图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                performConfirmAction(image: result.image, pointSize: result.pointSize, screenRect: result.globalRect)
            }
        } catch {
            showError(error)
        }
    }

    /// ⌘C 强制复制：合成后关遮罩，固定走「复制到剪贴板」（其余自动保存 / 暂存 / 通知照旧）
    private func performCopy(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                             transform: OutputTransform) {
        do {
            let result = try composeAndClose(ownerIndex: ownerIndex, viewRect: viewRect,
                                             annotations: annotations, transform: transform)
            captureLogger.info("复制截图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
            performConfirmAction(image: result.image, pointSize: result.pointSize,
                                 screenRect: result.globalRect, forcedAction: .copy)
        } catch {
            showError(error)
        }
    }

    /// 回车 / 工具栏 ✓ 的出口：按设置里的「默认保存行为」执行（默认复制到剪贴板）；
    /// 传 `forcedAction` 时无视设置（⌘C 强制复制）。顺序：先读设置再按动作走。
    /// - 复制：写剪贴板 + 存暂存
    /// - 贴图：原位贴到屏幕上 + 存暂存
    /// - 直接保存到目录：按图片格式 / 质量存到默认保存目录 + 存暂存
    /// - 保存：走 NSSavePanel 手动选位置（这种手动保存不再额外自动保存）
    /// 「自动保存」开着且这次不是手动保存动作 → 再往默认目录存一份（按图片格式 / 质量）。
    private func performConfirmAction(image: CGImage, pointSize: CGSize, screenRect: CGRect,
                                      forcedAction: ConfirmAction? = nil) {
        let preferences = OutputPreferencesStore.load()
        let action = forcedAction ?? preferences.confirmAction
        let output = (image: image, pointSize: pointSize)

        switch action {
        case .copy:
            let pngForShelf: Data?
            do {
                pngForShelf = try ScreenshotOutput.copyToPasteboard(output.image)
                captureLogger.info("已复制到剪贴板: \(output.image.width)×\(output.image.height)")
            } catch {
                showError(error)
                return
            }
            addToShelf(image: output.image, pointSize: output.pointSize, pngData: pngForShelf)
            let autoSaved = autoSave(image: output.image, preferences: preferences)
            notify(image: output.image, action: .copy, autoSavedURL: autoSaved)

        case .pin:
            PinManager.shared.pin(image: image, pointSize: pointSize, near: screenRect)
            captureLogger.info("已贴图: \(image.width)×\(image.height)")
            addToShelf(image: image, pointSize: pointSize)
            let autoSaved = autoSave(image: image, preferences: preferences)
            notify(image: image, action: .pin, autoSavedURL: autoSaved)

        case .saveToDirectory:
            saveToDirectory(image: output.image, pointSize: output.pointSize, preferences: preferences)

        case .save:
            promptSave(image, pointSize: pointSize)
        }
    }

    /// 直接保存到默认保存目录（按图片格式 / 质量；重名自动 -2/-3 后缀）
    private func saveToDirectory(image: CGImage, pointSize: CGSize, preferences: OutputPreferences) {
        let current = prepareDirectoryPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        do {
            let url = try ScreenshotOutput.autoSave(image, in: directory,
                                                    format: current.imageFormat,
                                                    quality: current.imageQuality,
                                                    template: current.fileNameTemplate,
                                                    context: naming)
            captureLogger.info("已保存到默认目录: \(url.path, privacy: .public)（\(image.width)×\(image.height)）")
            addToShelf(image: image, pointSize: pointSize)
            notify(image: image, action: .saveToDirectory, savedURL: url)
        } catch {
            showError(error)
        }
    }

    /// 自动保存：按设置把图额外存一份到默认保存目录（重名自动 -2/-3 后缀），返回存到的文件。
    /// 没开开关就返回 nil；失败只记日志（不影响已经复制/贴好的图）。
    private func autoSave(image: CGImage, preferences: OutputPreferences) -> URL? {
        guard preferences.autoSaveEnabled else { return nil }
        let current = prepareDirectoryPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        do {
            let url = try ScreenshotOutput.autoSave(image, in: directory,
                                                    format: current.imageFormat,
                                                    quality: current.imageQuality,
                                                    template: current.fileNameTemplate,
                                                    context: naming)
            captureLogger.info("已自动保存到: \(url.path, privacy: .public)")
            return url
        } catch {
            captureLogger.error("自动保存失败: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 目录 bookmark 过期时重造并保存（目录被移动/重命名过：顺手更新），返回最新偏好
    private func prepareDirectoryPreferences(_ preferences: OutputPreferences) -> OutputPreferences {
        if let refreshed = OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(preferences) {
            OutputPreferencesStore.save(refreshed)
            return refreshed
        }
        return preferences
    }

    /// 缩略通知浮窗（不抢焦点，2.5s 自动消失；有文件时点一下在 Finder 里显示）
    private func notify(image: CGImage, action: ConfirmAction,
                        savedURL: URL? = nil, autoSavedURL: URL? = nil) {
        let notice = OutputNotice.make(
            action: action,
            pixelWidth: image.width,
            pixelHeight: image.height,
            savedFileName: savedURL?.lastPathComponent,
            autoSavedFileName: autoSavedURL?.lastPathComponent
        )
        ThumbnailNotificationPresenter.shared.show(image: image, notice: notice,
                                                   fileURL: savedURL ?? autoSavedURL)
    }

    // MARK: - 全局 OCR 选区

    /// OCR 选区模式：框选松手 → 按选区从快照方块解码出裁剪图，立刻收遮罩，
    /// 再交给 `OCRSelectionService` 识别（结果浮窗 / 失败提示都显示在真实桌面上）。
    @MainActor
    private func performOCR(ownerIndex: Int, viewRect: CGRect) {
        guard maskTargets.indices.contains(ownerIndex) else { return }
        let owner = maskTargets[ownerIndex]
        let screenRect = owner.window.convertToScreen(owner.view.convert(viewRect, to: nil))
        let pixelRect = OCRCrop.pixelRect(selection: viewRect, viewSize: owner.view.bounds.size,
                                          imageSize: owner.snapshot.pixelSize)
        let cropped = pixelRect.flatMap { owner.snapshot.croppedImage(pixelRect: $0) }
        let screen = owner.screen
        recordLastSelection(screen: screen, rect: screenRect)
        closeMaskWindows()
        OCRSelectionService.shared.recognize(
            croppedImage: cropped,
            screenRect: screenRect,
            screen: screen
        ) { [weak self] message in
            self?.showOCRError(message)
        }
    }

    private func showOCRError(_ message: String) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message
        alert.runModal()
    }

    /// 从遮罩切到长截图模式：遮罩退场 → 还焦点给原 App → 选区滚动监测 + 左侧预览 + 实时拼接
    private func beginLongCapture(screen: NSScreen, screenRect: CGRect) {
        guard longCapture == nil else { return }
        closeMaskWindows()

        let controller = LongCaptureController(
            screen: screen,
            selectionScreenRect: screenRect,
            previousApp: previousApp,
            naming: naming
        )
        controller.onFinish = { [weak self] in
            self?.longCapture = nil
        }
        longCapture = controller
        controller.start()
    }

    private func closeMaskWindows() {
        for target in maskTargets {
            // 断开视图上的全部回调，并清掉按需解码的方块缓存，帮整屏快照 / 预览图尽快释放
            let view = target.view
            view.onConfirm = nil
            view.onSave = nil
            view.onLongCapture = nil
            view.onPin = nil
            view.onCopy = nil
            view.onRecordingSelectionChanged = nil
            view.onAutoOCRSelection = nil
            view.onCancel = nil
            view.onSelectionChanged = nil
            view.onSelectionSettled = nil
            view.snapshot.releaseCaches()
            target.window.makeFirstResponder(nil)
            target.window.close()
            // 立刻断开窗口对 SelectionView（整屏截图 + 遮罩位图）的引用，不等 AppKit 释放窗口
            target.window.contentView = nil
        }
        maskTargets.removeAll()
    }

    /// 让当前还开着的截图遮罩立即恢复默认工具样式（设置窗口点「恢复默认工具样式」时调用）
    func resetToolStyles() {
        for target in maskTargets {
            target.view.resetStyleToDefault()
        }
    }

    // MARK: - 合成

    /// 合成最终图然后关掉遮罩。
    /// 注意顺序：**先**在窗口还活着的时候把「视图坐标 → 全局屏幕坐标」换算好、
    /// 并把遮罩上下文快照下来，**再**关窗口 —— 窗口关掉之后不能再依赖它的坐标换算，
    /// 而快照里的冻结整屏图 / 屏幕信息值语义保存，关掉后仍然可用。
    /// 用户看到的效果还是"一确认遮罩就消失"（跟以前一样）。
    private func composeAndClose(ownerIndex: Int, viewRect: CGRect,
                                 annotations: [Annotation],
                                 transform: OutputTransform = .identity) throws -> ComposedImage {
        guard let globalRect = globalRect(ownerIndex: ownerIndex, viewRect: viewRect) else {
            throw CaptureError.cropFailed
        }
        let targets = maskTargets
        if targets.indices.contains(ownerIndex) {
            recordLastSelection(screen: targets[ownerIndex].screen, rect: globalRect)
        }
        closeMaskWindows()
        return try composeFinalImage(targets: targets, ownerIndex: ownerIndex, globalRect: globalRect,
                                     viewRect: viewRect, annotations: annotations, transform: transform)
    }

    /// 视图坐标（某块屏的遮罩视图）→ 窗口坐标 → 屏幕（全局）坐标
    private func globalRect(ownerIndex: Int, viewRect: CGRect) -> CGRect? {
        guard maskTargets.indices.contains(ownerIndex) else { return nil }
        let owner = maskTargets[ownerIndex]
        return owner.window.convertToScreen(owner.view.convert(viewRect, to: nil))
    }

    /// 冻结整屏图 → 裁选区 → 把标注合成进去，得到最终截图。
    /// 选区可能跨屏（起始屏视图里的坐标能超出本屏）：与选区相交的**每块屏各自裁一块**
    /// （用各自的冻结整屏图，贴图白名单逻辑不变），再按屏幕位置拼成一张图；
    /// 只有一块屏时走原来的单屏裁剪路径，输出与改跨屏之前逐像素一致。
    /// 几何全部由 `CrossScreenCompose.plan`（纯函数、有单测）算，这里只负责取图与拼接。
    /// - Parameters:
    ///   - globalRect: 选区（全局屏幕坐标，点）——必须由调用方在遮罩还开着时换算好
    ///   - viewRect: 选区在起始屏视图里的矩形（点）——标注坐标与它同一坐标系
    ///   - transform: 导出前的整图变换（旋转 / 翻转）——只在最后一步作用在合成图上
    private func composeFinalImage(targets: [MaskTarget], ownerIndex: Int, globalRect: CGRect,
                                   viewRect: CGRect, annotations: [Annotation],
                                   transform: OutputTransform = .identity) throws -> ComposedImage {
        guard targets.indices.contains(ownerIndex) else { throw CaptureError.cropFailed }
        let owner = targets[ownerIndex]

        let specs = targets.map {
            CrossScreenCompose.ScreenSpec(
                frame: $0.screen.frame,
                pixelSize: $0.snapshot.pixelSize
            )
        }
        guard let plan = CrossScreenCompose.plan(selection: globalRect, screens: specs) else {
            throw CaptureError.cropFailed
        }

        // ① 单屏且选区完全落在起始屏里：沿用原来的裁剪 + 标注渲染（输出与旧版逐像素一致）
        if plan.pieces.count == 1, let piece = plan.pieces.first,
           piece.screenIndex == ownerIndex, plan.selection == globalRect {
            guard let cropRect = CaptureGeometry.pixelRect(
                for: globalRect,
                screenFrame: owner.screen.frame,
                imageSize: owner.snapshot.pixelSize
            ), let cropped = owner.snapshot.croppedImage(pixelRect: cropRect) else {
                throw CaptureError.cropFailed
            }
            let image = AnnotationRenderer.render(on: cropped, selection: viewRect, annotations: annotations)
            return finishedComposition(image: image, selection: plan.selection, transform: transform)
        }

        // ② 跨屏（或多屏里只有一块被选中）：逐屏从快照方块裁剪 → 按方案拼接
        var pieces: [CGImage] = []
        for piece in plan.pieces {
            guard targets.indices.contains(piece.screenIndex),
                  let cropped = targets[piece.screenIndex].snapshot.croppedImage(pixelRect: piece.crop) else {
                throw CaptureError.cropFailed
            }
            pieces.append(cropped)
        }
        guard let stitched = ScreenCapturer.stitch(plan: plan, images: pieces) else {
            throw CaptureError.cropFailed
        }
        // 标注只有起始屏那一份（坐标是起始屏视图的局部坐标）：乘上跨屏方案的仿射变换烧进画布
        let annotationTransform = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: owner.screen.frame)
        let image = AnnotationRenderer.render(on: stitched, transform: annotationTransform,
                                              annotations: annotations)
        captureLogger.info("跨屏合成: \(plan.pieces.count) 块屏 → \(image.width)×\(image.height)px")
        return finishedComposition(image: image, selection: plan.selection, transform: transform)
    }

    /// 把「整图变换」（旋转 / 翻转）作用到合成好的图上，并同步换掉点尺寸。
    /// 没有变换时原样返回（`OutputTransform.apply` 直接给回同一个 CGImage），输出与旧版逐字节一致。
    private func finishedComposition(image: CGImage, selection: CGRect,
                                     transform: OutputTransform) -> ComposedImage {
        let finalImage = transform.apply(to: image) ?? image
        // 旋转 90° 后宽高互换：贴图 / 暂存的显示尺寸要跟着换，不然贴图窗口会歪
        let pointSize = transform.transformedSize(selection.size)
        return ComposedImage(image: finalImage, pointSize: pointSize, globalRect: selection)
    }

    /// 截图成功（复制 / 保存）后顺手存入「截图暂存」（最近 N 张，存满丢最旧）
    /// - Parameter pngData: 已经编码好的 PNG（复制到剪贴板时顺手传进来复用，避免整幅再编码一次）
    private func addToShelf(image: CGImage, pointSize: CGSize, pngData: Data? = nil) {
        let saved: ShelfEntry?
        if let pngData {
            saved = ShelfStore().add(pngData: pngData, pixelWidth: image.width, pixelHeight: image.height,
                                     pointSize: pointSize)
        } else {
            saved = ShelfStore().add(image: image, pointSize: pointSize)
        }
        if saved != nil {
            captureLogger.info("已存入截图暂存（最多 \(ShelfStore.loadMaxCount()) 张）")
        }
    }

    /// 弹系统保存面板（NSSavePanel）选位置和文件名；取消则恢复遮罩继续编辑
    private func promptSave(_ image: CGImage, pointSize: CGSize,
                            recordSelection: (screen: NSScreen, rect: CGRect)? = nil) {
        isSaving = true
        defer { isSaving = false }

        let finalImage = image
        let finalPointSize = pointSize

        // 遮罩是 screenSaver 层级，会盖住系统面板 → 先隐藏，取消后再恢复
        for target in maskTargets {
            target.window.orderOut(nil)
        }

        let preferences = OutputPreferencesStore.load()
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(format: preferences.imageFormat,
                                                                     template: preferences.fileNameTemplate,
                                                                     context: naming)
        panel.allowedContentTypes = [preferences.imageFormat.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        // 起始目录：设置里配过的默认保存目录（没配就是默认目录）
        panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.write(finalImage, to: url,
                                           format: preferences.imageFormat,
                                           quality: preferences.imageQuality)
                closeMaskWindows()
                if let recordSelection {
                    recordLastSelection(screen: recordSelection.screen, rect: recordSelection.rect)
                }
                captureLogger.info("已保存到: \(url.path, privacy: .public)（\(finalImage.width)×\(finalImage.height)）")
                addToShelf(image: finalImage, pointSize: finalPointSize)
                notify(image: finalImage, action: .save, savedURL: url)
            } catch {
                closeMaskWindows()
                showError(error)
            }
        } else {
            // 取消：把遮罩原样恢复，继续编辑
            restoreMaskWindows()
        }
    }

    /// 保存面板取消后把遮罩重新显示，并把键盘焦点还给遮罩
    private func restoreMaskWindows() {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        for (index, target) in maskTargets.enumerated() {
            if index == 0 {
                target.window.makeKeyAndOrderFront(nil)
                target.window.makeFirstResponder(target.view)
            } else {
                target.window.orderFrontRegardless()
            }
        }
    }

    // MARK: - 提示

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“屏幕录制”权限", "Screen Recording permission needed")
        alert.informativeText = L10n.t("""
            tShot 需要屏幕录制权限才能截取屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，然后重新打开 tShot。
            如果刚更新过版本：请到 系统设置 → 隐私与安全性 → 屏幕录制，把 tShot 从列表里删掉（点「−」），再点「+」重新把它加进去。
            """, """
            tShot needs Screen Recording permission to capture the screen.

            Please enable tShot in System Settings → Privacy & Security → Screen Recording, then reopen tShot.
            If you just updated: in System Settings → Privacy & Security → Screen Recording, remove tShot (click “−”) and add it back with “+” (the old grant doesn't apply to the new build).
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("截屏失败", "Capture failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}
