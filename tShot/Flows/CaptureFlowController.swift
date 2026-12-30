import Cocoa
import UniformTypeIdentifiers
import os

private let captureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Capture")

/// 截图输出重活的统一后台入口：整图编码 / 写盘 / 暂存编码都不占主线程。
/// `shelfQueue` 串行化两条截图流程（普通截图 / 长截图）对 `ShelfStore` 索引的读改写。
enum CaptureOutputWork {
    /// 暂存库写盘串行队列（CaptureFlowController 与 LongCaptureController 共用）
    static let shelfQueue = DispatchQueue(label: "tShot.capture.shelf.write", qos: .utility)

    /// 后台编码并写入文件（`ScreenshotOutput.write` 内部：容器临时目录 ImageIO 编码 → 直接写入目标 URL，不在目标同目录建兄弟临时文件）。
    /// 写盘前按当前「导出装饰」设置套装饰（默认 `.none` 直接返回原图；只影响写文件，剪贴板 / 贴图 / 暂存不变）。
    static func writeImage(_ image: CGImage, to url: URL,
                           format: ImageFormat, quality: ImageQuality) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = ExportDecorator.decorate(image, preferences: OutputPreferencesStore.load())
                    try ScreenshotOutput.write(output, to: url, format: format, quality: quality)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 后台自动保存到默认目录（重名自动 -2/-3；security-scoped 访问与编码 / 写盘一起在后台）。
    /// 写盘前按当前「导出装饰」设置套装饰（只影响这次写文件；调用方手里的原图不变）。
    static func autoSave(_ image: CGImage, in directory: URL,
                         format: ImageFormat, quality: ImageQuality,
                         template: String?, context: FileNameContext) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let didAccess = directory.startAccessingSecurityScopedResource()
                defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
                do {
                    let output = ExportDecorator.decorate(image, preferences: OutputPreferencesStore.load())
                    let url = try ScreenshotOutput.autoSave(output, in: directory,
                                                            format: format, quality: quality,
                                                            template: template, context: context)
                    continuation.resume(returning: url)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// 一次截图的完整流程编排：
/// 入口守卫 → 权限检查 → 逐屏冻结截图 → 铺不透明遮罩（SelectionView）→
/// 确认（写剪贴板）/ 保存（NSSavePanel → PNG）/ 取消 / 保存取消后恢复遮罩。
/// AppDelegate 只负责状态栏菜单与热键接线，触发时调 `start()`。
///
/// 跨屏选区：选区只在**起始屏**那个视图里维护，但允许它越过本屏边缘（见 `SelectionView.allowsCrossScreenSelection`）；
/// 本控制器负责把选区广播给其它屏的遮罩做高亮（`broadcastCrossScreenSelection`），
/// 并在确认 / 保存 / 贴图时按 `CrossScreenCompose.plan` 逐屏裁剪再拼成一张图。
final class CaptureFlowController {
    /// 一块屏的遮罩上下文：屏 + 它的冻结快照 + 遮罩窗口/视图
    private struct MaskTarget {
        let screen: NSScreen
        let snapshot: ScreenSnapshot
        let window: MaskWindow
        let view: SelectionView
    }

    /// 保存面板结果：成功 / 用户取消 / 写入失败（取消与失败的下游处理不同）
    private enum SaveOutcome {
        case saved
        case cancelled
        case failed
    }

    /// 合成结果
    private struct ComposedImage {
        let image: CGImage
        /// 图在屏幕上占的尺寸（点）
        let pointSize: CGSize
        /// 实际出图区域（全局屏幕坐标，点）——贴图定位用
        let globalRect: CGRect
        /// 可编辑文档草稿（nil = 这条路径暂不生成可编辑文档：跨屏 / 多窗口 / 重复上次选区）
        let document: CaptureDocumentDraft?
        /// 未标注源图（nil = 源图就是成品图，要求文档是无标注 / 无变换 / 全画布）
        let sourceImage: CGImage?

        init(image: CGImage, pointSize: CGSize, globalRect: CGRect,
             document: CaptureDocumentDraft? = nil, sourceImage: CGImage? = nil) {
            self.image = image
            self.pointSize = pointSize
            self.globalRect = globalRect
            self.document = document
            self.sourceImage = sourceImage
        }
    }

    private var maskTargets: [MaskTarget] = []
    private var isPreparing = false
    /// Shift 按住 / 松开监听（多窗口点选模式）
    private var shiftFlagsMonitor: Any?
    private var lastShiftDown = false
    /// 正在做多窗口点选的起始屏（其它屏在 Shift 松开前吞掉点击，避免同时起第二个选区）
    private weak var multiWindowOwnerView: SelectionView?
    /// 多窗口抓图结果（完整窗口图；独立截图按网格平铺 + 标注时逐窗渲染后复用）
    private struct MultiWindowCaptureResult {
        let images: [CGWindowID: CGImage]
    }
    /// 多窗口选区预抓结果：Shift 松开定稿后立刻一次列出 SCShareableContent 逐窗抓完整窗口，确认 / 保存 / 贴图 / OCR 直接复用
    private struct MultiWindowCompositeCache {
        let view: SelectionView
        let selection: MultiWindowSelection
        let task: Task<MultiWindowCaptureResult, Error>
    }
    private var multiWindowCompositeCache: MultiWindowCompositeCache?
    /// 跨屏截图会话：设置开启或松手按住 ⌘ 后保留其它屏，可去另一块屏再选一个区域（最多两块屏、每屏一个选区）
    private var crossScreenSessionActive = false
    /// 跨屏截图两块屏的选择顺序（先定稿的在前；按选择顺序拼接 / 分别输出时用）
    private var crossScreenOrderViews: [SelectionView] = []
    /// 延时截图进行中（倒计时窗 + 取消用）
    private var countdownTask: Task<Void, Never>?
    private var countdownHUD: CaptureCountdownHUD?
    private var isCountingDown = false
    private var isSaving = false
    /// 多窗口异步收尾（逐窗抓取 / 拼画布）在飞：防止连按回车 / ⌘C / 贴图 / 保存 / OCR 重复输出
    private var isFinalizing = false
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

    /// 是否有截图相关流程在进行（遮罩在屏 / 准备 / 保存 / 多窗口收尾在飞 / 长截图进行中）——录屏入口据此互斥
    var isBusy: Bool {
        maskTargets.contains { $0.window.isVisible } || isPreparing || isSaving || isFinalizing || longCapture != nil
    }
    /// 打开遮罩之前的前台 App：进入长截图、遮罩退场后要把焦点还给它
    private var previousApp: NSRunningApplication?

    /// 开始一次截图（热键 / 菜单都走这里）；已有遮罩在屏上、或正在准备/保存时忽略。
    /// - Parameter ocr: true = 全局 OCR 选区模式：框选松手后自动识别，不再等回车 / t
    func start(ocr: Bool = false) {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, !isFinalizing, longCapture == nil else { return }
        autoOCRNextCapture = ocr
        previousApp = NSWorkspace.shared.frontmostApplication

        // 没授权：走统一权限引导（首次系统弹窗 / 之后打开系统设置）；点了「打开系统设置」时
        // 记下这次操作，授权完回到 tShot 会自动继续（见 `ensureScreenRecordingPermission`）
        guard ensureScreenRecordingPermission(ocr ? .ocr : .capture) else {
            autoOCRNextCapture = false
            return
        }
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
                // 1. 逐屏截成"冻结画面"并立刻生成原始分辨率快照（映射区直接给遮罩显示）；
                //    SCShareableContent 只列一次、各屏并发抓。
                //    贴图窗口算进画面：二次截图能把贴在屏幕上的图一起框进去。
                let frozen = try await ScreenCapturer.captureFrozenScreens(
                    includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                    showsCursor: self.showsCursorInCapture,
                    includesOwnWindows: true
                )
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
        guard maskTargets.isEmpty, !isPreparing, !isSaving, !isFinalizing, longCapture == nil else { return }
        autoOCRNextCapture = false
        guard ensureScreenRecordingPermission(.fullScreenCapture) else { return }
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
                    showsCursor: self.showsCursorInCapture,
                    includesOwnWindows: true
                )
                self.recordLastSelection(screen: screen, rect: screen.frame)
                captureLogger.info("全屏截图: \(image.width)×\(image.height)px @ \(screen.localizedName, privacy: .public)")
                let fullRect = CGRect(origin: .zero, size: screen.frame.size)
                let draft = CaptureDocumentDraft(canvasSize: screen.frame.size, selection: fullRect,
                                                 annotations: [], transform: .identity)
                await self.performConfirmAction(image: image, pointSize: screen.frame.size, screenRect: screen.frame,
                                                document: draft, sourceImage: nil)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 窗口截图直达入口：截鼠标下最前面的可见普通窗口（不进遮罩），走当前确认动作链路。
    /// 找不到窗口 / 抓取失败只给声音轻提示（不弹窗、不崩）。
    func startWindowCapture() {
        maskTargets.removeAll { !$0.window.isVisible }
        guard maskTargets.isEmpty, !isPreparing, !isSaving, !isFinalizing, longCapture == nil else { return }
        autoOCRNextCapture = false
        guard ensureScreenRecordingPermission(.windowCapture) else { return }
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
                let canvasSize = target.frame.size
                let draft = CaptureDocumentDraft(canvasSize: canvasSize,
                                                 selection: CGRect(origin: .zero, size: canvasSize),
                                                 annotations: [], transform: .identity)
                await self.performConfirmAction(image: image, pointSize: canvasSize, screenRect: target.frame,
                                                document: draft, sourceImage: nil)
            } catch {
                captureLogger.error("窗口截图失败: \(error.localizedDescription, privacy: .private)")
                NSSound.beep()
            }
        }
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
        guard maskTargets.isEmpty, !isPreparing, !isSaving, !isFinalizing, longCapture == nil else { return }
        autoOCRNextCapture = false
        previousApp = NSWorkspace.shared.frontmostApplication
        guard let record = LastCaptureSelectionStore.load() else {
            NSSound.beep()
            return
        }
        guard ensureScreenRecordingPermission(.repeatLastSelection) else { return }
        naming = CaptureNamingContext.current(frontmostApp: previousApp)
        let wanted = record.rect.standardized
        guard SelectionGeometry.isValid(wanted) else {
            NSSound.beep()
            return
        }
        // 跨屏截图（两块屏各一个选区）：按记录的两块分别重截再按当前偏好拼 / 分开
        if let secondaryID = record.secondaryDisplayID,
           let secondary = record.secondaryRect?.standardized,
           SelectionGeometry.isValid(secondary) {
            startRepeatLastCrossScreenSelection(record: record, primary: wanted,
                                                secondary: secondary, secondaryDisplayID: secondaryID)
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
                        showsCursor: showsCursor,
                        includesOwnWindows: true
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
                // 单屏重复上次选区：源图 = 本次整屏抓图，选区换成本屏视图坐标 → 进历史可重新编辑 / 裁剪
                var draft: CaptureDocumentDraft?
                var sourceImage: CGImage?
                if plan.pieces.count == 1, let piece = plan.pieces.first,
                   images.indices.contains(piece.screenIndex),
                   targetScreens.indices.contains(piece.screenIndex) {
                    let screen = targetScreens[piece.screenIndex]
                    draft = CaptureDocumentDraft.fullScreenRegion(
                        canvasSize: screen.frame.size,
                        selection: CaptureDocumentDraft.screenLocalSelection(globalRect: plan.selection,
                                                                             screenFrame: screen.frame)
                    )
                    sourceImage = images[piece.screenIndex]
                }
                await self.performConfirmAction(image: image, pointSize: plan.selection.size,
                                                screenRect: plan.selection,
                                                document: draft, sourceImage: sourceImage)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 重复上次选区（跨屏截图）：按记录的两块选区分别重截，按当前「跨屏截图」偏好拼成一张 / 分别当两次。
    private func startRepeatLastCrossScreenSelection(record: LastCaptureSelection, primary: CGRect,
                                                     secondary: CGRect, secondaryDisplayID: UInt32) {
        let screens = NSScreen.screens
        guard let primaryScreen = screens.first(where: { $0.displayID == record.displayID }),
              let secondaryScreen = screens.first(where: { $0.displayID == secondaryDisplayID }) else {
            NSSound.beep()
            return
        }
        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                let showsCursor = self.showsCursorInCapture
                let primaryImage = try await ScreenCapturer.captureFullScreen(
                    primaryScreen,
                    includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                    showsCursor: showsCursor,
                    includesOwnWindows: true
                )
                let secondaryImage = try await ScreenCapturer.captureFullScreen(
                    secondaryScreen,
                    includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                    showsCursor: showsCursor,
                    includesOwnWindows: true
                )
                guard let crop1 = self.cropRepeatSelection(image: primaryImage, screen: primaryScreen,
                                                           selection: primary),
                      let crop2 = self.cropRepeatSelection(image: secondaryImage, screen: secondaryScreen,
                                                           selection: secondary) else {
                    throw CaptureError.cropFailed
                }
                let preferences = OutputPreferencesStore.load()
                let savedRecord = LastCaptureSelection(displayID: record.displayID, rect: primary,
                                                       secondaryDisplayID: secondaryDisplayID,
                                                       secondaryRect: secondary)
                var results: [ComposedImage] = []
                if preferences.crossScreenOutputMode == .separate {
                    // 分别当两次截图：每张各自带整屏源图 + 本屏选区，历史里可分别重编辑
                    let draft1 = CaptureDocumentDraft.fullScreenRegion(
                        canvasSize: primaryScreen.frame.size,
                        selection: CaptureDocumentDraft.screenLocalSelection(globalRect: primary,
                                                                             screenFrame: primaryScreen.frame)
                    )
                    let draft2 = CaptureDocumentDraft.fullScreenRegion(
                        canvasSize: secondaryScreen.frame.size,
                        selection: CaptureDocumentDraft.screenLocalSelection(globalRect: secondary,
                                                                             screenFrame: secondaryScreen.frame)
                    )
                    results = [
                        ComposedImage(image: crop1, pointSize: primary.size, globalRect: primary,
                                      document: draft1, sourceImage: primaryImage),
                        ComposedImage(image: crop2, pointSize: secondary.size, globalRect: secondary,
                                      document: draft2, sourceImage: secondaryImage)
                    ]
                } else {
                    let pieces = [
                        CrossScreenCombine.Piece(imageIndex: 0, pointSize: primary.size,
                                                 pixelSize: CGSize(width: crop1.width, height: crop1.height),
                                                 screenFrame: primaryScreen.frame, selectionOrder: 0),
                        CrossScreenCombine.Piece(imageIndex: 1, pointSize: secondary.size,
                                                 pixelSize: CGSize(width: crop2.width, height: crop2.height),
                                                 screenFrame: secondaryScreen.frame, selectionOrder: 1)
                    ]
                    guard let plan = CrossScreenCombine.plan(pieces: pieces,
                                                             order: preferences.crossScreenOrderMode),
                          let combined = CrossScreenCombine.compose(plan: plan, images: [crop1, crop2]) else {
                        throw CaptureError.cropFailed
                    }
                    let canvasPoints = CrossScreenCombine.canvasPointSize(of: plan)
                    let union = primary.union(secondary)
                    // 重复上次选区（跨屏拼成一张）：无标注长图即源图，历史可回编辑 / 裁剪
                    let combinedDraft = CaptureDocumentDraft(
                        canvasSize: canvasPoints,
                        selection: CGRect(origin: .zero, size: canvasPoints),
                        annotations: [], transform: .identity
                    )
                    results = [ComposedImage(image: combined, pointSize: canvasPoints,
                                             globalRect: CGRect(origin: union.origin, size: canvasPoints),
                                             document: combinedDraft, sourceImage: nil)]
                }
                captureLogger.info("重复上次选区（跨屏）: \(results.count) 张，\(preferences.crossScreenOutputMode.rawValue)")
                if preferences.confirmAction == .save {
                    await self.promptSaveCrossScreen(results, record: savedRecord)
                } else {
                    self.saveLastSelection(savedRecord)
                    for result in results {
                        await self.performConfirmAction(image: result.image, pointSize: result.pointSize,
                                                        screenRect: result.globalRect,
                                                        document: result.document, sourceImage: result.sourceImage)
                    }
                }
            } catch {
                self.showError(error)
            }
        }
    }

    /// 按像素矩形从整屏截图里裁出选区（重复上次选区用）
    private func cropRepeatSelection(image: CGImage, screen: NSScreen, selection: CGRect) -> CGImage? {
        guard let pixelRect = CaptureGeometry.pixelRect(
            for: selection,
            screenFrame: screen.frame,
            imageSize: CGSize(width: image.width, height: image.height)
        ) else { return nil }
        return image.cropping(to: pixelRect)
    }

    /// 用冻结快照铺遮罩：窗口不透明，画的就是刚才截到的原始分辨率画面，底下没有真实窗口可点
    private func presentMask(frozen: [(screen: NSScreen, snapshot: ScreenSnapshot)]) {
        // 把 App 真正顶到前台，遮罩窗口才能成为 key window 接到 ESC / 回车。
        // 注意：macOS 14 新的 NSApp.activate() 在热键唤起这种后台时机不生效（实测 isActive 仍 false），
        // 只有 activate(ignoringOtherApps:) 能把 App 激活。
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let autoOCR = autoOCRNextCapture
        autoOCRNextCapture = false
        crossScreenSessionActive = false
        crossScreenOrderViews.removeAll()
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
                // 连续识别选下一块时按 Esc 取消选区：结束这次连续识别文档
                if autoOCR {
                    MainActor.assumeIsolated { OCRSelectionService.shared.handleSelectionCancelled() }
                }
                self?.closeMaskWindows()
            }
            // 选区变了 → 同步给其它屏的遮罩（高亮显示）
            view.onSelectionChanged = { [weak self, weak view] localRect in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.broadcastCrossScreenSelection(ownerIndex: index, localRect: localRect)
            }
            // 选区定下来（拖框松手）→ 默认释放副屏遮罩；跨屏截图会话（设置开 / 松手按住 ⌘）则保留其它屏
            view.onSelectionSettled = { [weak self, weak view] isValid, keepOtherScreens in
                guard let self, let view else { return }
                self.handleSelectionSettled(view: view, isValid: isValid, keepOtherScreens: keepOtherScreens)
            }
            // 多窗口截图（iShot 式）：Shift 点选窗口 / 桌面；选择集合变了 → 仲裁起始屏 + 作废旧预抓
            view.onMultiWindowSelectionChanged = { [weak self, weak view] selection in
                guard let self, let view else { return }
                self.handleMultiWindowSelectionChanged(view: view, selection: selection)
            }
            // 松开 Shift 定稿 → 立刻预抓窗口图（确认时几乎不用等）
            view.onMultiWindowFinalized = { [weak self, weak view] _ in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.prefetchMultiWindowComposite(ownerIndex: index)
            }
            // 多窗口选区按 O / OCR：识别合成后的画布（不是冻结屏上的并集裁剪）
            view.onMultiWindowOCR = { [weak self, weak view] _ in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performMultiWindowOCR(ownerIndex: index)
            }
            view.onConfirm = { [weak self, weak view] viewRect, annotations, transform, watermark in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performConfirm(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                    transform: transform, watermark: watermark)
            }
            view.onPin = { [weak self, weak view] viewRect, annotations, transform, watermark in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performPin(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                transform: transform, watermark: watermark)
            }
            // ⌘C：强制复制到剪贴板（不受「确认动作」设置影响），复制后关遮罩
            view.onCopy = { [weak self, weak view] viewRect, annotations, transform, watermark in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performCopy(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                 transform: transform, watermark: watermark)
            }
            // 保存：保存面板要能在取消后回到遮罩继续编辑，所以只合成、不关遮罩
            view.onSave = { [weak self, weak view] viewRect, annotations, transform, watermark in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performSave(ownerIndex: index, viewRect: viewRect, annotations: annotations,
                                 transform: transform, watermark: watermark)
            }
            // 注意：这里只弱引用 window，不要捕获整屏冻结图（item / image）；
            // 否则 MaskWindow → contentView(SelectionView) → 闭包 → MaskWindow 形成环，
            // 每次截图都会把整屏遮罩窗口和 4K 截图留在内存里（内存随截图次数一路涨）。
            let ownerScreen = item.screen
            view.onLiveText = { [weak self, weak view] viewRect in
                guard let self, let view, let index = self.maskIndex(of: view) else { return }
                self.performLiveText(ownerIndex: index, viewRect: viewRect)
            }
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

            targets.append(MaskTarget(screen: item.screen, snapshot: item.snapshot, window: window, view: view))
        }
        maskTargets = targets
        // 遮罩不做淡入 / 窗口动画：MaskWindow.init 里已把首帧 display + CATransaction.flush 提交好，
        // 这里直接把整屏遮罩瞬开（像 iShot 一样），不会看到画面从中间往外铺开的过渡。
        for (index, target) in targets.enumerated() {
            if index == 0 {
                target.window.makeKeyAndOrderFront(nil)
                target.window.makeFirstResponder(target.view)
            } else {
                target.window.orderFrontRegardless()
            }
        }
        installShiftMonitor()
        // 焦点看门狗：遮罩存续期间 App 被抢走激活时自动拉回前台，Esc 始终能退出
        MaskFocusKeeper.shared.start()
    }

    // MARK: - 跨屏遮罩的释放

    /// 视图在 maskTargets 里的当前下标（释放副屏遮罩后数组会缩短，所以统一现查、不缓存下标）
    private func maskIndex(of view: SelectionView) -> Int? {
        maskTargets.firstIndex { $0.view === view }
    }

    /// 选区定下来了（起始屏拖框松手且有效）：
    /// - 跨屏截图会话（设置开启 / 松手时按住 ⌘，且不是录屏选区 / 全局 OCR）：保留其它屏遮罩与快照，
    ///   清掉跨屏高亮让其它屏可以独立拖一个新的选区；记录选择顺序；两块屏都选好后其它屏不再响应新框选；
    /// - 多窗口选区定稿 / 默认情况：关掉其它屏的遮罩窗口、丢掉它们的快照，只留起始屏一项。
    private func handleSelectionSettled(view: SelectionView, isValid: Bool, keepOtherScreens: Bool) {
        guard maskIndex(of: view) != nil else { return }
        if view.multiWindowSelection != nil {
            // 多窗口选区不参与跨屏多选区（沿用原逻辑：释放副屏）
            releasePassiveMasks(ownerView: view)
            return
        }
        guard isValid else {
            clearCrossScreenHighlights()
            noteCrossScreenOrder(view: view, isValid: false)
            updateCrossScreenInteractionLimits()
            return
        }
        let canKeep = (keepOtherScreens || crossScreenSessionActive)
            && maskTargets.count > 1
            && !view.isRecordingPicker
            && !view.autoOCROnRelease
        if canKeep {
            crossScreenSessionActive = true
            // 其它屏接下来要能独立拖选区：清掉跨屏高亮（isPassiveCrossScreen / 被动高亮框都收掉）；
            // 会话期间禁用 Shift 多窗口点选，避免两种选区模式互相打断
            clearCrossScreenHighlights()
            for target in maskTargets {
                target.view.allowsMultiWindowPicking = false
            }
            noteCrossScreenOrder(view: view, isValid: true)
            updateCrossScreenInteractionLimits()
        } else {
            releasePassiveMasks(ownerView: view)
        }
    }

    /// 选区定下来了：释放其它屏遮罩（或退出跨屏会话）
    private func releasePassiveMasks(ownerView: SelectionView) {
        guard let ownerIndex = maskTargets.firstIndex(where: { $0.view === ownerView }) else { return }
        let owner = maskTargets[ownerIndex]
        for (index, target) in maskTargets.enumerated() where index != ownerIndex {
            target.view.crossScreenHighlight = nil
            target.view.cancelWindowCandidatesLoad()   // 释放副屏遮罩：作废它排期中的候选窗口加载
            target.window.contentView = nil      // 断开窗口对 SelectionView（快照）的引用
            target.window.close()
        }
        maskTargets = [owner]
        owner.view.allowsMultiWindowPicking = true
        crossScreenSessionActive = false
        crossScreenOrderViews.removeAll()
    }

    /// 跨屏选择顺序：有效定稿 → 记到最后（重新框选会排到后面）；清空选区 → 移出
    private func noteCrossScreenOrder(view: SelectionView, isValid: Bool) {
        crossScreenOrderViews.removeAll { $0 === view }
        if isValid, crossScreenOrderViews.count < 2 {
            crossScreenOrderViews.append(view)
        }
    }

    /// 跨屏会话已选满两块屏时：其它还没有选区的屏暂时不响应新框选（避免第三块屏也起选区）
    private func updateCrossScreenInteractionLimits() {
        let selectedViews = maskTargets.map(\.view).filter {
            $0.multiWindowSelection == nil && SelectionGeometry.isValid($0.selection)
        }
        let full = crossScreenSessionActive && selectedViews.count >= 2
        for target in maskTargets {
            let isSelected = selectedViews.contains { $0 === target.view }
            target.view.crossScreenSelectionBlocked = full && !isSelected
        }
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

    // MARK: - 跨屏截图（两块屏各一个选区 → 拼成一张 / 分别当两次）

    private struct CrossScreenPiece {
        let index: Int
        let screenDisplayID: UInt32?
        let screenFrame: CGRect
        let viewRect: CGRect
        let globalRect: CGRect
        let transform: OutputTransform
        /// 已把该屏标注烧进去的裁剪图（像素）
        let image: CGImage
        /// 未标注的该屏裁剪块（像素）：拼成一张图时再拼一份未标注底图作可编辑源图
        let unannotatedImage: CGImage
        /// 该屏未标注整屏源图 + 画布点尺寸 + 该屏自己的标注（「分别当两次截图」生成可编辑文档用）
        let sourceImage: CGImage
        let canvasSize: CGSize
        let annotations: [Annotation]
        /// 这块屏上这张图的水印（「分别当两次截图」时各存各的）
        let watermark: Watermark?
    }

    private struct CrossScreenResult {
        let images: [ComposedImage]
        /// 两块屏选区的「上次选区」记录（重复上次选区用）
        let lastSelection: LastCaptureSelection?
    }

    /// 两块屏都有有效选区时，产出最终要执行的图：
    /// - 拼成一张图（默认）→ 1 张（按屏幕位置或选择顺序拼，始终用当前视图的整图变换）；
    /// - 分别当两次截图 → 每块屏各 1 张（按选择顺序，各自用自己视图的整图变换）。
    /// 不足两块屏 / 都不在跨屏会话 → nil（走原单屏链路，行为不变）。
    private func crossScreenResults(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                                    transform: OutputTransform,
                                    watermark: Watermark?) throws -> CrossScreenResult? {
        guard maskTargets.indices.contains(ownerIndex) else { return nil }
        var pieces: [CrossScreenPiece] = []
        for (index, target) in maskTargets.enumerated() {
            let view = target.view
            // 多窗口选区单独走（不参与跨屏两屏拼接）
            if view.multiWindowSelection != nil { continue }
            let viewRectForView: CGRect
            let annotationsForView: [Annotation]
            let transformForView: OutputTransform
            let watermarkForView: Watermark?
            if index == ownerIndex {
                viewRectForView = viewRect
                annotationsForView = annotations
                transformForView = transform
                watermarkForView = watermark
            } else {
                viewRectForView = view.selection
                annotationsForView = view.annotations
                transformForView = view.outputTransform
                watermarkForView = view.watermark
            }
            guard SelectionGeometry.isValid(viewRectForView) else { continue }
            guard let globalRect = globalRect(ownerIndex: index, viewRect: viewRectForView) else {
                throw CaptureError.cropFailed
            }
            guard let pixelRect = CaptureGeometry.pixelRect(for: globalRect,
                                                             screenFrame: target.screen.frame,
                                                             imageSize: target.snapshot.pixelSize),
                  let cropped = target.snapshot.croppedImage(pixelRect: pixelRect) else {
                throw CaptureError.cropFailed
            }
            let rendered = AnnotationRenderer.render(on: cropped, selection: viewRectForView,
                                                     annotations: annotationsForView,
                                                     watermark: watermarkForView)
            pieces.append(CrossScreenPiece(index: index, screenDisplayID: target.screen.displayID,
                                           screenFrame: target.screen.frame,
                                           viewRect: viewRectForView, globalRect: globalRect,
                                           transform: transformForView, image: rendered,
                                           unannotatedImage: cropped,
                                           sourceImage: target.snapshot.previewImage,
                                           canvasSize: target.view.bounds.size,
                                           annotations: annotationsForView,
                                           watermark: watermarkForView))
        }
        guard pieces.count >= 2 else { return nil }

        // 选择顺序（先定稿的在前）；不在记录里的排最后，同序按屏幕下标兜底
        func orderIndex(for viewIndex: Int) -> Int {
            guard maskTargets.indices.contains(viewIndex) else { return Int.max }
            let view = maskTargets[viewIndex].view
            return crossScreenOrderViews.firstIndex { $0 === view } ?? Int.max
        }
        var ordered = pieces.map { (piece: $0, order: orderIndex(for: $0.index)) }
        ordered.sort { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.piece.index < rhs.piece.index
        }
        // 只支持两块屏（正常 UI 已禁止第三块屏再选；这里兜底只取最早定稿的两块）
        if ordered.count > 2 { ordered = Array(ordered.prefix(2)) }

        let lastSelection: LastCaptureSelection? = {
            guard ordered.count >= 2,
                  let firstID = ordered[0].piece.screenDisplayID,
                  let secondID = ordered[1].piece.screenDisplayID else { return nil }
            return LastCaptureSelection(displayID: firstID, rect: ordered[0].piece.globalRect,
                                        secondaryDisplayID: secondID,
                                        secondaryRect: ordered[1].piece.globalRect)
        }()

        let preferences = OutputPreferencesStore.load()
        if preferences.crossScreenOutputMode == .separate {
            // 分别当两次截图：每张对应一屏的「整屏源图 + 本屏选区 + 本屏标注 + 本屏变换」，可分别回编辑
            let images = ordered.map { item -> ComposedImage in
                let piece = item.piece
                let draft = CaptureDocumentDraft(canvasSize: piece.canvasSize,
                                                 selection: piece.viewRect,
                                                 annotations: piece.annotations,
                                                 transform: piece.transform,
                                                 watermark: piece.watermark)
                return finishedComposition(image: piece.image, selection: piece.globalRect,
                                           transform: piece.transform,
                                           document: draft, sourceImage: piece.sourceImage)
            }
            return CrossScreenResult(images: images, lastSelection: lastSelection)
        }

        let images = ordered.map(\.piece.image)
        let unannotatedImages = ordered.map(\.piece.unannotatedImage)
        let combinePieces = ordered.enumerated().map { slot, item in
            CrossScreenCombine.Piece(
                imageIndex: slot,
                pointSize: item.piece.viewRect.size,
                pixelSize: CGSize(width: item.piece.image.width, height: item.piece.image.height),
                screenFrame: item.piece.screenFrame,
                selectionOrder: item.order
            )
        }
        guard let plan = CrossScreenCombine.plan(pieces: combinePieces,
                                                 order: preferences.crossScreenOrderMode),
              let combined = CrossScreenCombine.compose(plan: plan, images: images) else {
            throw CaptureError.cropFailed
        }
        let canvasPoints = CrossScreenCombine.canvasPointSize(of: plan)
        var union = CGRect.null
        for item in ordered { union = union.union(item.piece.globalRect) }
        let outputRect = CGRect(origin: union.isNull ? .zero : union.origin, size: canvasPoints)

        // 拼成一张图的可编辑文档：再拼一份未标注合成底图作源图，把各屏标注换到拼接画布坐标
        var combinedDraft: CaptureDocumentDraft?
        var combinedSource: CGImage?
        if let base = CrossScreenCombine.compose(plan: plan, images: unannotatedImages) {
            var canvasAnnotations: [Annotation] = []
            var mappedAll = true
            for (slot, item) in ordered.enumerated() {
                guard let mapped = CrossScreenCombine.canvasAnnotations(item.piece.annotations,
                                                                        plan: plan,
                                                                        imageIndex: slot,
                                                                        viewRect: item.piece.viewRect) else {
                    mappedAll = false
                    break
                }
                canvasAnnotations.append(contentsOf: mapped)
            }
            if mappedAll, SelectionGeometry.isValid(CGRect(origin: .zero, size: canvasPoints)) {
                combinedDraft = CaptureDocumentDraft(canvasSize: canvasPoints,
                                                     selection: CGRect(origin: .zero, size: canvasPoints),
                                                     annotations: canvasAnnotations,
                                                     transform: transform,
                                                     watermark: watermark)
                combinedSource = base
            }
        }
        return CrossScreenResult(
            images: [finishedComposition(image: combined, selection: outputRect, transform: transform,
                                         document: combinedDraft, sourceImage: combinedSource)],
            lastSelection: lastSelection
        )
    }

    /// 跨屏截图保存：逐张走保存面板（「分别当两次截图」时两张各弹一次；
    /// 用户取消后续不再弹；写失败只跳过当前这张，不跳过后续张）
    @MainActor
    private func promptSaveCrossScreen(_ images: [ComposedImage], record: LastCaptureSelection? = nil) async {
        var savedAny = false
        saveLoop: for result in images {
            switch await promptSave(result.image, pointSize: result.pointSize,
                                    document: result.document, sourceImage: result.sourceImage) {
            case .saved:
                savedAny = true
            case .cancelled:
                break saveLoop
            case .failed:
                continue
            }
        }
        // 保存成功后才记「上次选区」（与单屏保存面板取消不记录一致）
        if savedAny, let record { saveLastSelection(record) }
    }

    private func saveLastSelection(_ record: LastCaptureSelection) {
        LastCaptureSelectionStore.save(displayID: record.displayID, rect: record.rect,
                                       secondaryDisplayID: record.secondaryDisplayID,
                                       secondaryRect: record.secondaryRect)
    }

    /// 回车 / 工具栏 ✓：按设置的「确认动作」走。
    /// - 保存动作先不关遮罩（保存面板取消后还能回来继续编辑）
    /// - 复制 / 贴图动作：合成完立刻关遮罩再执行
    /// - 多窗口选区：先逐窗抓取拼画布（异步），再走同一套出口；不记「上次选区」（重复上次选区是整屏裁剪）
    /// - 跨屏截图（两块屏各一个选区）：拼成一张 / 分别当两次，走同一套确认动作
    /// 入口同步占住 `isFinalizing`，异步编码 / 写盘 / 保存面板期间连按都会被挡住，完成后复位。
    private func performConfirm(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                                transform: OutputTransform, watermark: Watermark?) {
        guard !isFinalizing else { return }
        isFinalizing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinalizing = false }
            await self.confirmNow(ownerIndex: ownerIndex, viewRect: viewRect,
                                  annotations: annotations, transform: transform, watermark: watermark)
        }
    }

    @MainActor
    private func confirmNow(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                            transform: OutputTransform, watermark: Watermark?) async {
        if isMultiWindowOwner(ownerIndex: ownerIndex) {
            do {
                let preferences = OutputPreferencesStore.load()
                let result = try await composeMultiWindowFinalImage(ownerIndex: ownerIndex,
                                                                     viewRect: viewRect,
                                                                     annotations: annotations,
                                                                     transform: transform,
                                                                     watermark: watermark)
                if preferences.confirmAction == .save {
                    captureLogger.info("确认截图（多窗口 / 保存）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                    _ = await promptSave(result.image, pointSize: result.pointSize,
                                         document: result.document, sourceImage: result.sourceImage)
                } else {
                    closeMaskWindows()
                    captureLogger.info("确认截图（多窗口）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                    await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                               screenRect: result.globalRect,
                                               document: result.document, sourceImage: result.sourceImage)
                }
            } catch {
                showError(error)
            }
            return
        }
        do {
            if let cross = try crossScreenResults(ownerIndex: ownerIndex, viewRect: viewRect,
                                                  annotations: annotations, transform: transform,
                                                  watermark: watermark) {
                let preferences = OutputPreferencesStore.load()
                if preferences.confirmAction == .save {
                    await promptSaveCrossScreen(cross.images, record: cross.lastSelection)
                } else {
                    closeMaskWindows()
                    if let record = cross.lastSelection { saveLastSelection(record) }
                    for result in cross.images {
                        captureLogger.info("确认截图（跨屏）: \(result.image.width)×\(result.image.height)（共 \(cross.images.count) 张）")
                        await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                                   screenRect: result.globalRect,
                                                   document: result.document, sourceImage: result.sourceImage)
                    }
                }
                return
            }
        } catch {
            showError(error)
            return
        }
        do {
            let preferences = OutputPreferencesStore.load()
            if preferences.confirmAction == .save {
                guard let globalRect = globalRect(ownerIndex: ownerIndex, viewRect: viewRect) else {
                    throw CaptureError.cropFailed
                }
                let result = try composeFinalImage(targets: maskTargets, ownerIndex: ownerIndex,
                                                   globalRect: globalRect, viewRect: viewRect,
                                                   annotations: annotations, transform: transform,
                                                   watermark: watermark)
                captureLogger.info("确认截图（保存）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                // 保存成功后才记「上次选区」（取消保存面板不该把没确认过的选区记进去）
                let record = maskTargets.indices.contains(ownerIndex)
                    ? (screen: maskTargets[ownerIndex].screen, rect: result.globalRect)
                    : nil
                _ = await promptSave(result.image, pointSize: result.pointSize, recordSelection: record,
                                     document: result.document, sourceImage: result.sourceImage)
            } else {
                let result = try composeAndClose(ownerIndex: ownerIndex, viewRect: viewRect,
                                                 annotations: annotations, transform: transform,
                                                 watermark: watermark)
                captureLogger.info("确认截图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                           screenRect: result.globalRect,
                                           document: result.document, sourceImage: result.sourceImage)
            }
        } catch {
            showError(error)
        }
    }

    /// ⌘C 强制复制：合成后关遮罩，固定走「复制到剪贴板」（其余自动保存 / 暂存 / 通知照旧）
    private func performCopy(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                             transform: OutputTransform, watermark: Watermark?) {
        guard !isFinalizing else { return }
        isFinalizing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinalizing = false }
            await self.copyNow(ownerIndex: ownerIndex, viewRect: viewRect,
                               annotations: annotations, transform: transform, watermark: watermark)
        }
    }

    @MainActor
    private func copyNow(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                         transform: OutputTransform, watermark: Watermark?) async {
        if isMultiWindowOwner(ownerIndex: ownerIndex) {
            do {
                let result = try await composeMultiWindowFinalImage(ownerIndex: ownerIndex,
                                                                     viewRect: viewRect,
                                                                     annotations: annotations,
                                                                     transform: transform,
                                                                     watermark: watermark)
                closeMaskWindows()
                captureLogger.info("复制截图（多窗口）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                           screenRect: result.globalRect, forcedAction: .copy,
                                           document: result.document, sourceImage: result.sourceImage)
            } catch {
                showError(error)
            }
            return
        }
        do {
            if let cross = try crossScreenResults(ownerIndex: ownerIndex, viewRect: viewRect,
                                                  annotations: annotations, transform: transform,
                                                  watermark: watermark) {
                closeMaskWindows()
                if let record = cross.lastSelection { saveLastSelection(record) }
                for result in cross.images {
                    captureLogger.info("复制截图（跨屏）: \(result.image.width)×\(result.image.height)（共 \(cross.images.count) 张）")
                    await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                               screenRect: result.globalRect, forcedAction: .copy,
                                               document: result.document, sourceImage: result.sourceImage)
                }
                return
            }
        } catch {
            showError(error)
            return
        }
        do {
            let result = try composeAndClose(ownerIndex: ownerIndex, viewRect: viewRect,
                                             annotations: annotations, transform: transform,
                                             watermark: watermark)
            captureLogger.info("复制截图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
            await performConfirmAction(image: result.image, pointSize: result.pointSize,
                                       screenRect: result.globalRect, forcedAction: .copy,
                                       document: result.document, sourceImage: result.sourceImage)
        } catch {
            showError(error)
        }
    }

    /// 工具栏贴图：合成完立刻关遮罩，把图钉在屏幕上（多窗口走异步合成）
    private func performPin(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                            transform: OutputTransform, watermark: Watermark?) {
        guard !isFinalizing else { return }
        isFinalizing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinalizing = false }
            await self.pinNow(ownerIndex: ownerIndex, viewRect: viewRect,
                              annotations: annotations, transform: transform, watermark: watermark)
        }
    }

    @MainActor
    private func pinNow(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                        transform: OutputTransform, watermark: Watermark?) async {
        if isMultiWindowOwner(ownerIndex: ownerIndex) {
            do {
                let result = try await composeMultiWindowFinalImage(ownerIndex: ownerIndex,
                                                                     viewRect: viewRect,
                                                                     annotations: annotations,
                                                                     transform: transform,
                                                                     watermark: watermark)
                closeMaskWindows()
                PinManager.shared.pin(image: result.image, pointSize: result.pointSize, near: result.globalRect)
                captureLogger.info("已贴图（多窗口）: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
                let entryID = await addToShelf(image: result.image, pointSize: result.pointSize,
                                               document: result.document, sourceImage: result.sourceImage)
                notify(image: result.image, action: .pin,
                       editEntryID: result.document == nil ? nil : entryID)
            } catch {
                showError(error)
            }
            return
        }
        do {
            if let cross = try crossScreenResults(ownerIndex: ownerIndex, viewRect: viewRect,
                                                  annotations: annotations, transform: transform,
                                                  watermark: watermark) {
                closeMaskWindows()
                if let record = cross.lastSelection { saveLastSelection(record) }
                for result in cross.images {
                    PinManager.shared.pin(image: result.image, pointSize: result.pointSize,
                                          near: result.globalRect)
                    captureLogger.info("已贴图（跨屏）: \(result.image.width)×\(result.image.height)（共 \(cross.images.count) 张）")
                    let entryID = await addToShelf(image: result.image, pointSize: result.pointSize,
                                                   document: result.document, sourceImage: result.sourceImage)
                    notify(image: result.image, action: .pin,
                           editEntryID: result.document == nil ? nil : entryID)
                }
                return
            }
        } catch {
            showError(error)
            return
        }
        do {
            let result = try composeAndClose(ownerIndex: ownerIndex, viewRect: viewRect,
                                             annotations: annotations, transform: transform,
                                             watermark: watermark)
            PinManager.shared.pin(image: result.image, pointSize: result.pointSize, near: result.globalRect)
            captureLogger.info("已贴图: \(result.image.width)×\(result.image.height)（标注 \(annotations.count) 个）")
            let entryID = await addToShelf(image: result.image, pointSize: result.pointSize,
                                           document: result.document, sourceImage: result.sourceImage)
            notify(image: result.image, action: .pin,
                   editEntryID: result.document == nil ? nil : entryID)
        } catch {
            showError(error)
        }
    }

    /// 工具栏保存：只合成、不关遮罩（保存面板取消后回来继续编辑；多窗口走异步合成）
    private func performSave(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                             transform: OutputTransform, watermark: Watermark?) {
        guard !isFinalizing else { return }
        isFinalizing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isFinalizing = false }
            await self.saveNow(ownerIndex: ownerIndex, viewRect: viewRect,
                               annotations: annotations, transform: transform, watermark: watermark)
        }
    }

    @MainActor
    private func saveNow(ownerIndex: Int, viewRect: CGRect, annotations: [Annotation],
                         transform: OutputTransform, watermark: Watermark?) async {
        if isMultiWindowOwner(ownerIndex: ownerIndex) {
            do {
                let result = try await composeMultiWindowFinalImage(ownerIndex: ownerIndex,
                                                                     viewRect: viewRect,
                                                                     annotations: annotations,
                                                                     transform: transform,
                                                                     watermark: watermark)
                _ = await promptSave(result.image, pointSize: result.pointSize,
                                     document: result.document, sourceImage: result.sourceImage)
            } catch {
                showError(error)
            }
            return
        }
        do {
            if let cross = try crossScreenResults(ownerIndex: ownerIndex, viewRect: viewRect,
                                                  annotations: annotations, transform: transform,
                                                  watermark: watermark) {
                await promptSaveCrossScreen(cross.images, record: cross.lastSelection)
                return
            }
        } catch {
            showError(error)
            return
        }
        guard let globalRect = globalRect(ownerIndex: ownerIndex, viewRect: viewRect) else { return }
        do {
            let result = try composeFinalImage(targets: maskTargets, ownerIndex: ownerIndex,
                                               globalRect: globalRect, viewRect: viewRect,
                                               annotations: annotations, transform: transform,
                                               watermark: watermark)
            _ = await promptSave(result.image, pointSize: result.pointSize,
                                 document: result.document, sourceImage: result.sourceImage)
        } catch {
            showError(error)
        }
    }

    // MARK: - 多窗口截图（iShot 式）：Shift 点选 / 预抓 / 合成

    /// 本地监听 Shift 按下 / 松开（遮罩铺开后装，关遮罩时拆；保存面板取消恢复遮罩时重装）：
    /// 按下 → 各屏遮罩进入多窗口点选模式；松开 → 定稿并预抓窗口图。
    private func installShiftMonitor() {
        uninstallShiftMonitor()
        shiftFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleShiftFlagsChanged(event)
            return event
        }
        // 以系统当前修饰键为准同步状态：遮罩铺开时 Shift 可能已按着，
        // 保存面板取消恢复时遮罩下屏期间 Shift 也可能已经按下或松开
        applyShiftState(down: NSEvent.modifierFlags.contains(.shift))
    }

    private func uninstallShiftMonitor() {
        if let monitor = shiftFlagsMonitor {
            NSEvent.removeMonitor(monitor)
            shiftFlagsMonitor = nil
        }
        lastShiftDown = false
    }

    /// 按 Shift 是否按下同步多窗口点选状态（不读 lastShiftDown，恢复遮罩时强制对齐各屏视图）
    private func applyShiftState(down: Bool) {
        lastShiftDown = down
        if down {
            // 注意：不重置 acceptsMultiWindowPicking（其它屏可能正被起始屏仲裁抑制）
            for target in maskTargets {
                target.view.beginMultiWindowPicking()
            }
        } else {
            // 先定稿起始屏（会释放其它屏遮罩），再给剩下的视图收尾
            let owner = multiWindowOwnerView
            owner?.endMultiWindowPicking()
            for target in maskTargets where target.view !== owner {
                target.view.endMultiWindowPicking()
            }
            multiWindowOwnerView = nil
        }
    }

    private func handleShiftFlagsChanged(_ event: NSEvent) {
        let down = event.modifierFlags.contains(.shift)
        // 保存面板 / 提示窗期间遮罩暂时下屏：不响应 Shift，避免在系统面板里切换大小写时误触
        guard !isSaving, maskTargets.contains(where: { $0.window.isVisible }) else {
            lastShiftDown = down
            return
        }
        guard down != lastShiftDown else { return }
        applyShiftState(down: down)
    }

    /// 多窗口选择集合变化：只允许一块屏当起始屏（其它屏在 Shift 松开前吞掉点击），并作废旧预抓结果
    private func handleMultiWindowSelectionChanged(view: SelectionView, selection: MultiWindowSelection?) {
        if selection != nil {
            if multiWindowOwnerView == nil || multiWindowOwnerView === view {
                multiWindowOwnerView = view
                for target in maskTargets where target.view !== view {
                    // 其它屏也置成「点选抑制」状态（不管它们是靠 flagsChanged 还是鼠标按下才进的点选）
                    target.view.beginMultiWindowPicking()
                    target.view.acceptsMultiWindowPicking = false
                }
            }
        } else if multiWindowOwnerView === view {
            multiWindowOwnerView = nil
            for target in maskTargets {
                target.view.acceptsMultiWindowPicking = true
            }
        }
        if let cache = multiWindowCompositeCache, cache.view === view {
            multiWindowCompositeCache = nil
        }
    }

    /// 当前屏是不是多窗口选区（已定稿）
    private func isMultiWindowOwner(ownerIndex: Int) -> Bool {
        guard maskTargets.indices.contains(ownerIndex) else { return false }
        return maskTargets[ownerIndex].view.multiWindowSelection != nil
    }

    /// 取（或启动）多窗口抓图任务：一次列出 SCShareableContent → 逐窗抓完整窗口。
    /// 同一块屏 + 同一个选择集合复用同一个 Task（Shift 松开定稿时预抓，确认 / 保存 / 贴图 / OCR 复用）。
    private func multiWindowCompositeTask(ownerIndex: Int,
                                          selection: MultiWindowSelection) -> Task<MultiWindowCaptureResult, Error>? {
        guard maskTargets.indices.contains(ownerIndex) else { return nil }
        let owner = maskTargets[ownerIndex]
        if let cache = multiWindowCompositeCache, cache.view === owner.view, cache.selection == selection {
            return cache.task
        }
        let requests = selection.windows.map {
            ScreenCapturer.WindowCaptureRequest(windowID: $0.windowID, pointSize: $0.fullFrame.size)
        }
        let task = Task { () throws -> MultiWindowCaptureResult in
            let images = try await ScreenCapturer.captureWindows(requests)
            return MultiWindowCaptureResult(images: images)
        }
        multiWindowCompositeCache = MultiWindowCompositeCache(view: owner.view, selection: selection, task: task)
        return task
    }

    /// 多窗口像素比（视图所在屏的 backing scale）
    private func multiWindowScale(ownerIndex: Int) -> CGFloat? {
        guard maskTargets.indices.contains(ownerIndex) else { return nil }
        let owner = maskTargets[ownerIndex]
        return owner.view.window?.backingScaleFactor ?? owner.screen.backingScaleFactor
    }

    /// 平铺画布的输出点矩形（尺寸 = 画布像素 ÷ 像素比；原点沿用原选区，供贴图定位 / 暂存元数据）
    private func multiWindowOutputRect(plan: MultiWindowCompose.Plan,
                                       canvas: CGRect) -> CGRect {
        let points = CGSize(width: plan.canvasSize.width / plan.scale,
                            height: plan.canvasSize.height / plan.scale)
        return CGRect(origin: canvas.origin, size: points)
    }

    /// 取多窗口抓图结果（独立截图 / 标注渲染用）；失败清缓存以便重试
    @MainActor
    private func multiWindowCapturedImages(ownerIndex: Int,
                                           selection: MultiWindowSelection) async throws -> MultiWindowCaptureResult {
        guard maskTargets.indices.contains(ownerIndex),
              let task = multiWindowCompositeTask(ownerIndex: ownerIndex, selection: selection) else {
            throw CaptureError.cropFailed
        }
        do {
            return try await task.value
        } catch {
            if let cache = multiWindowCompositeCache, cache.view === maskTargets[ownerIndex].view {
                multiWindowCompositeCache = nil
            }
            throw error
        }
    }

    /// 窗口完整 frame（全局）→ 所属遮罩视图坐标（标注坐标空间；允许超出视图 bounds）
    @MainActor
    private func viewRectForWindowFullFrame(_ target: MultiWindowTarget, owner: MaskTarget) -> CGRect? {
        guard let window = owner.view.window else { return nil }
        return owner.view.convert(window.convertFromScreen(target.fullFrame), from: nil)
    }

    /// 松开 Shift 定稿后预抓（失败留给确认时报错；这里只启动）；「按实际遮罩出图」不用逐窗抓，跳过
    private func prefetchMultiWindowComposite(ownerIndex: Int) {
        guard maskTargets.indices.contains(ownerIndex) else { return }
        let view = maskTargets[ownerIndex].view
        guard view.multiWindowOutputMode != .masked else { return }
        guard let selection = view.multiWindowSelection else { return }
        _ = multiWindowCompositeTask(ownerIndex: ownerIndex, selection: selection)
    }

    /// 取多窗口基础画布（无标注）：独立截图 = 完整窗口按网格平铺；按实际遮罩 = 冻结屏按选中窗口矩形裁剪
    @MainActor
    private func composeMultiWindowBase(ownerIndex: Int) async throws -> (image: CGImage, globalRect: CGRect) {
        guard maskTargets.indices.contains(ownerIndex) else { throw CaptureError.cropFailed }
        let owner = maskTargets[ownerIndex]
        // 「按实际遮罩出图」：不用逐窗抓取，直接用冻结屏像素（同步）
        if owner.view.multiWindowOutputMode == .masked {
            return try composeMultiWindowMaskedBase(ownerIndex: ownerIndex)
        }
        // 「独立截图」：完整窗口图按网格平铺（互不重叠）
        guard let selection = owner.view.multiWindowSelection,
              let canvas = selection.canvasRect,
              let scale = multiWindowScale(ownerIndex: ownerIndex),
              let plan = MultiWindowCompose.plan(selection: selection, scale: scale) else {
            throw CaptureError.cropFailed
        }
        let captured = try await multiWindowCapturedImages(ownerIndex: ownerIndex, selection: selection)
        let background: CGImage? = selection.includesDesktop
            ? DesktopWallpaper.image(for: owner.screen, pixelSize: plan.canvasSize) : nil
        guard let image = MultiWindowCompose.compose(plan: plan, windowImages: captured.images,
                                                     background: background) else {
            throw CaptureError.cropFailed
        }
        return (image, multiWindowOutputRect(plan: plan, canvas: canvas))
    }

    /// 「按实际遮罩出图」基础画布：按画布从冻结屏快照裁一块，只保留选中窗口矩形内的实际像素（其余透明）；
    /// 选了桌面壁纸底板 → 整屏都在遮罩内，原样返回整屏冻结画面。
    @MainActor
    private func composeMultiWindowMaskedBase(ownerIndex: Int) throws -> (image: CGImage, globalRect: CGRect) {
        guard maskTargets.indices.contains(ownerIndex) else { throw CaptureError.cropFailed }
        let owner = maskTargets[ownerIndex]
        guard let selection = owner.view.multiWindowSelection,
              let canvas = selection.canvasRect,
              let pixelRect = CaptureGeometry.pixelRect(for: canvas, screenFrame: owner.screen.frame,
                                                         imageSize: owner.snapshot.pixelSize),
              let cropped = owner.snapshot.croppedImage(pixelRect: pixelRect),
              let masked = MultiWindowCompose.maskedImage(selection: selection, croppedCanvas: cropped) else {
            throw CaptureError.cropFailed
        }
        return (masked, canvas)
    }

    /// 多窗口选区的最终合成：
    /// - 独立截图：标注先按「窗口在原遮罩里的位置」逐个画到各窗口完整图上，再按网格平铺（互不重叠）；
    /// - 按实际遮罩出图：基础画布（冻结屏裁剪）+ 整图标注（`viewRect` 与画布一一对应）；
    /// 最后统一套整图变换（旋转 / 翻转）。
    @MainActor
    private func composeMultiWindowFinalImage(ownerIndex: Int, viewRect: CGRect,
                                              annotations: [Annotation],
                                              transform: OutputTransform,
                                              watermark: Watermark? = nil) async throws -> ComposedImage {
        guard maskTargets.indices.contains(ownerIndex) else { throw CaptureError.cropFailed }
        let owner = maskTargets[ownerIndex]
        if owner.view.multiWindowOutputMode == .masked {
            let base = try composeMultiWindowMaskedBase(ownerIndex: ownerIndex)
            let rendered = AnnotationRenderer.render(on: base.image, selection: viewRect,
                                                     annotations: annotations, watermark: watermark)
            // 按实际遮罩出图：未标注底图（冻结屏按选中窗口遮罩出的画布）作源图；
            // 标注从遮罩视图坐标平移到画布点坐标（canvas 原点 = 视图里选区左下角），之后可历史回编辑
            var draft: CaptureDocumentDraft?
            if SelectionGeometry.isValid(viewRect) {
                let canvasSize = viewRect.size
                let translation = CGAffineTransform(translationX: -viewRect.minX, y: -viewRect.minY)
                draft = CaptureDocumentDraft(
                    canvasSize: canvasSize,
                    selection: CGRect(origin: .zero, size: canvasSize),
                    annotations: annotations.map { $0.mapped(by: translation) },
                    transform: transform,
                    watermark: watermark
                )
            }
            return finishedComposition(image: rendered, selection: base.globalRect, transform: transform,
                                       document: draft, sourceImage: base.image)
        }
        guard let selection = owner.view.multiWindowSelection,
              let canvas = selection.canvasRect,
              let scale = multiWindowScale(ownerIndex: ownerIndex),
              let plan = MultiWindowCompose.plan(selection: selection, scale: scale) else {
            throw CaptureError.cropFailed
        }
        let captured = try await multiWindowCapturedImages(ownerIndex: ownerIndex, selection: selection)
        let background: CGImage? = selection.includesDesktop
            ? DesktopWallpaper.image(for: owner.screen, pixelSize: plan.canvasSize) : nil
        var annotated: [CGWindowID: CGImage] = [:]
        for target in selection.windows {
            guard let image = captured.images[target.windowID] else { continue }
            if annotations.isEmpty {
                annotated[target.windowID] = image
            } else if let fullViewRect = viewRectForWindowFullFrame(target, owner: owner) {
                // 标注坐标是遮罩视图坐标：以该窗口完整 frame 在视图里的矩形作选区映射，
                // 画在窗口内的标注落在窗口图对应位置（窗口外的标注被裁掉，不会串到别的窗口）
                annotated[target.windowID] = AnnotationRenderer.render(on: image,
                                                                       selection: fullViewRect,
                                                                       annotations: annotations,
                                                                       watermark: watermark)
            } else {
                annotated[target.windowID] = image
            }
        }
        guard let combined = MultiWindowCompose.compose(plan: plan, windowImages: annotated,
                                                        background: background) else {
            throw CaptureError.cropFailed
        }
        let outputRect = multiWindowOutputRect(plan: plan, canvas: canvas)

        // 独立截图的可编辑文档：再拼一份未标注的平铺底图作源图，把遮罩视图里的标注换算到平铺画布点坐标
        let canvasPoints = MultiWindowCompose.canvasPointSize(of: plan)
        var documentDraft: CaptureDocumentDraft?
        var sourceImage: CGImage?
        if let base = MultiWindowCompose.compose(plan: plan, windowImages: captured.images,
                                                 background: background) {
            var mappings: [MultiWindowCompose.WindowMapping] = []
            for target in selection.windows {
                guard captured.images[target.windowID] != nil,
                      let fullViewRect = viewRectForWindowFullFrame(target, owner: owner),
                      let transform = MultiWindowCompose.viewToCanvasTransform(
                        plan: plan, windowID: target.windowID, fullViewRect: fullViewRect
                      ) else { continue }
                mappings.append(MultiWindowCompose.WindowMapping(viewRect: fullViewRect, transform: transform))
            }
            let canvasAnnotations = MultiWindowCompose.canvasAnnotations(annotations, windows: mappings)
            if SelectionGeometry.isValid(CGRect(origin: .zero, size: canvasPoints)) {
                let draft = CaptureDocumentDraft(
                    canvasSize: canvasPoints,
                    selection: CGRect(origin: .zero, size: canvasPoints),
                    annotations: canvasAnnotations,
                    transform: transform,
                    watermark: watermark
                )
                documentDraft = draft
                // 全画布无标注无变换：源图就是成品本身，不重复存一张平铺底图
                sourceImage = draft.isPristineFullCanvas ? nil : base
            }
        }
        return finishedComposition(image: combined, selection: outputRect, transform: transform,
                                   document: documentDraft, sourceImage: sourceImage)
    }

    /// 多窗口选区按 O / OCR 按钮：识别合成后的画布（异步合成 → 关遮罩 → 交给 OCR）
    private func performMultiWindowOCR(ownerIndex: Int) {
        guard !isFinalizing else { return }
        isFinalizing = true
        Task { @MainActor in
            defer { self.isFinalizing = false }
            do {
                let base = try await self.composeMultiWindowBase(ownerIndex: ownerIndex)
                guard self.maskTargets.indices.contains(ownerIndex) else { return }
                let owner = self.maskTargets[ownerIndex]
                let view = owner.view
                self.closeMaskWindows()
                OCRSelectionService.shared.recognize(
                    croppedImage: base.image,
                    screenRect: base.globalRect,
                    screen: owner.screen,
                    onSuccess: { [weak view] in
                        view?.announceAccessibility(AccessibilityLabels.ocrFinished())
                    },
                    onError: { [weak view] message in
                        view?.announceAccessibility(AccessibilityLabels.ocrFailed(message), priority: .high)
                        self.showOCRError(message)
                    }
                )
            } catch {
                self.showError(error)
            }
        }
    }

    /// 回车 / 工具栏 ✓ 的出口：按设置里的「默认保存行为」执行（默认复制到剪贴板）；
    /// 传 `forcedAction` 时无视设置（⌘C 强制复制）。顺序：先读设置再按动作走。
    /// - 复制：写剪贴板 + 存暂存
    /// - 贴图：原位贴到屏幕上 + 存暂存
    /// - 直接保存到目录：按图片格式 / 质量存到默认保存目录 + 存暂存
    /// - 保存：走 NSSavePanel 手动选位置（这种手动保存不再额外自动保存）
    /// 「自动保存」开着且这次不是手动保存动作 → 再往默认目录存一份（按图片格式 / 质量）。
    @MainActor
    private func performConfirmAction(image: CGImage, pointSize: CGSize, screenRect: CGRect,
                                      forcedAction: ConfirmAction? = nil,
                                      document: CaptureDocumentDraft? = nil,
                                      sourceImage: CGImage? = nil) async {
        let preferences = OutputPreferencesStore.load()
        let action = forcedAction ?? preferences.confirmAction
        let output = (image: image, pointSize: pointSize)
        // 整屏源图（完全未标注时用的就是冻结快照的 previewImage，4K 约 32MB IOSurface）只在「入库
        // 写可编辑文档」时用：放可变局部，入库后立刻置 nil —— 后面的自动保存（PNG 编码）/ 缩略通知
        // 都不再用它，别让整屏快照跟着这一帧的异步栈继续挂着
        var pendingSourceImage = sourceImage

        switch action {
        case .copy:
            let pngForShelf: Data
            do {
                pngForShelf = try await ScreenshotOutput.copyToPasteboardAsync(output.image)
                captureLogger.info("已复制到剪贴板: \(output.image.width)×\(output.image.height)")
            } catch {
                showError(error)
                return
            }
            let entryID = await addToShelf(image: output.image, pointSize: output.pointSize, pngData: pngForShelf,
                                           document: document, sourceImage: pendingSourceImage)
            pendingSourceImage = nil
            let autoSaved = await autoSave(image: output.image, preferences: preferences)
            notify(image: output.image, action: .copy, autoSavedURL: autoSaved,
                   editEntryID: document == nil ? nil : entryID)

        case .pin:
            PinManager.shared.pin(image: image, pointSize: pointSize, near: screenRect)
            captureLogger.info("已贴图: \(image.width)×\(image.height)")
            let entryID = await addToShelf(image: image, pointSize: pointSize,
                                           document: document, sourceImage: pendingSourceImage)
            pendingSourceImage = nil
            let autoSaved = await autoSave(image: image, preferences: preferences)
            notify(image: image, action: .pin, autoSavedURL: autoSaved,
                   editEntryID: document == nil ? nil : entryID)

        case .saveToDirectory:
            await saveToDirectory(image: output.image, pointSize: output.pointSize, preferences: preferences,
                                  document: document, sourceImage: pendingSourceImage)

        case .save:
            _ = await promptSave(image, pointSize: pointSize, document: document, sourceImage: pendingSourceImage)
        }
    }

    /// 直接保存到默认保存目录（按图片格式 / 质量；重名自动 -2/-3 后缀）
    @MainActor
    private func saveToDirectory(image: CGImage, pointSize: CGSize, preferences: OutputPreferences,
                                 document: CaptureDocumentDraft? = nil,
                                 sourceImage: CGImage? = nil) async {
        let current = prepareDirectoryPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        // 整屏源图只给 addToShelf（存可编辑文档）用；入库后置 nil，后面的缩略通知别再攥着整屏快照
        var pendingSourceImage = sourceImage
        do {
            let url = try await CaptureOutputWork.autoSave(image, in: directory,
                                                           format: current.imageFormat,
                                                           quality: current.imageQuality,
                                                           template: current.fileNameTemplate,
                                                           context: naming)
            captureLogger.info("已保存到默认目录: \(url.path, privacy: .private)（\(image.width)×\(image.height)）")
            let entryID = await addToShelf(image: image, pointSize: pointSize,
                                           document: document, sourceImage: pendingSourceImage)
            pendingSourceImage = nil
            notify(image: image, action: .saveToDirectory, savedURL: url,
                   editEntryID: document == nil ? nil : entryID)
        } catch {
            showError(error)
        }
    }

    /// 自动保存：按设置把图额外存一份到默认保存目录（重名自动 -2/-3 后缀），返回存到的文件。
    /// 没开开关就返回 nil；失败只记日志（不影响已经复制/贴好的图）。编码 / 写盘在后台。
    @MainActor
    private func autoSave(image: CGImage, preferences: OutputPreferences) async -> URL? {
        guard preferences.autoSaveEnabled else { return nil }
        let current = prepareDirectoryPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        do {
            let url = try await CaptureOutputWork.autoSave(image, in: directory,
                                                           format: current.imageFormat,
                                                           quality: current.imageQuality,
                                                           template: current.fileNameTemplate,
                                                           context: naming)
            captureLogger.info("已自动保存到: \(url.path, privacy: .private)")
            return url
        } catch {
            captureLogger.error("自动保存失败: \(error.localizedDescription, privacy: .private)")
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
    /// - Parameter editEntryID: 本次存入的暂存条目 id（带可编辑文档时传）：通知上出现「编辑」按钮，点了直接进编辑器
    private func notify(image: CGImage, action: ConfirmAction,
                        savedURL: URL? = nil, autoSavedURL: URL? = nil,
                        editEntryID: String? = nil) {
        let notice = OutputNotice.make(
            action: action,
            pixelWidth: image.width,
            pixelHeight: image.height,
            savedFileName: savedURL?.lastPathComponent,
            autoSavedFileName: autoSavedURL?.lastPathComponent
        )
        ThumbnailNotificationPresenter.shared.show(image: image, notice: notice,
                                                   fileURL: savedURL ?? autoSavedURL,
                                                   editEntryID: editEntryID)
    }

    // MARK: - 全局 OCR 选区

    /// OCR 选区模式：框选松手 → 按选区从快照裁剪出原分辨率裁剪图，立刻收遮罩，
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
            screen: screen,
            rememberAsFixedRegion: true
        ) { [weak self] message in
            self?.showOCRError(message)
        }
    }

    /// 选区遮罩「选字」：裁出选区紧致图 → 关遮罩 → 拉起短命 Live Text helper 子进程显示选字面板。
    /// 主进程不碰 VisionKit：Live Text 的 ~10–14MB 进程内缓存只活在 helper 里，helper 退出即整块回收。
    private func performLiveText(ownerIndex: Int, viewRect: CGRect) {
        guard maskTargets.indices.contains(ownerIndex) else { return }
        let owner = maskTargets[ownerIndex]
        let view = owner.view
        // 跨屏选区超出本屏的部分不参与（裁剪图按本屏冻结快照裁，面板也只盖本屏）
        let clipped = viewRect.intersection(view.bounds)
        guard SelectionGeometry.isValid(clipped) else {
            NSSound.beep()
            return
        }
        let pixelRect = OCRCrop.pixelRect(selection: clipped, viewSize: view.bounds.size,
                                          imageSize: owner.snapshot.pixelSize)
        guard let cropped = pixelRect.flatMap({ owner.snapshot.croppedImage(pixelRect: $0) }) else {
            NSSound.beep()
            return
        }
        let windowRect = view.convert(clipped, to: nil)
        let screenRect = owner.window.convertToScreen(windowRect)
        let screenFrame = owner.screen.frame
        // 先关遮罩（释放整屏快照 / 遮罩位图），再把裁剪图交给 helper（只传选区那一块，不传整屏 4K）
        closeMaskWindows()
        LiveTextFlowController.shared.start(croppedImage: cropped, screenRect: screenRect,
                                            screenFrame: screenFrame) { [weak self] message in
            self?.showLiveTextError(message)
        }
    }

    private func showLiveTextError(_ message: String) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("选字启动失败", "Could not start Live Text")
        alert.informativeText = message
        AlertPresentation.runModalAboveOverlay(alert)
    }

    /// 连续识别 / 重选区域：重新进入 OCR 选区模式（先收掉残留遮罩，重新抓屏铺遮罩 → 框选松手自动识别）
    func resumeOCRSelection() {
        if maskTargets.contains(where: { $0.window.isVisible }) {
            closeMaskWindows()
        }
        start(ocr: true)
    }

    private func showOCRError(_ message: String) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message
        // 遮罩在 screenSaver+1：弹窗再抬一层，否则看不见却抢输入
        AlertPresentation.runModalAboveOverlay(alert)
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
        MaskFocusKeeper.shared.stop()
        uninstallShiftMonitor()
        multiWindowOwnerView = nil
        multiWindowCompositeCache = nil
        crossScreenSessionActive = false
        crossScreenOrderViews.removeAll()
        for target in maskTargets {
            // 断开视图上的全部回调，帮整屏快照 / 冻结图尽快释放
            let view = target.view
            view.cancelWindowCandidatesLoad()
            view.crossScreenSelectionBlocked = false
            view.allowsMultiWindowPicking = true
            view.closeWatermarkPanel()
            // 关窗前摘掉各图层挂的位图（底图 = 整屏冻结图 / 标注 / 水印 / 叠加层），立刻少一份引用
            view.releaseLayerContents()
            view.onConfirm = nil
            view.onSave = nil
            view.onLongCapture = nil
            view.onLiveText = nil
            view.onPin = nil
            view.onCopy = nil
            view.onRecordingSelectionChanged = nil
            view.onAutoOCRSelection = nil
            view.onCancel = nil
            view.onSelectionChanged = nil
            view.onSelectionSettled = nil
            view.onMultiWindowSelectionChanged = nil
            view.onMultiWindowFinalized = nil
            view.onMultiWindowOCR = nil
            target.window.makeFirstResponder(nil)
            target.window.close()
            // 立刻断开窗口对 SelectionView（整屏截图 + 遮罩位图）的引用，不等 AppKit 释放窗口
            target.window.contentView = nil
        }
        maskTargets.removeAll()
        // 遮罩关掉后引用已释放，但整屏抓图（31.7MB / 36.0MB，purgeable zone）还挂在 malloc
        // 空闲链表上，footprint 照样按脏页统计（实测关遮罩后仍有 71MB）→ 主动请求把空闲页还给系统
        MemoryRelief.relieve()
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
                                 transform: OutputTransform = .identity,
                                 watermark: Watermark? = nil) throws -> ComposedImage {
        guard let globalRect = globalRect(ownerIndex: ownerIndex, viewRect: viewRect) else {
            throw CaptureError.cropFailed
        }
        let targets = maskTargets
        if targets.indices.contains(ownerIndex) {
            recordLastSelection(screen: targets[ownerIndex].screen, rect: globalRect)
        }
        closeMaskWindows()
        return try composeFinalImage(targets: targets, ownerIndex: ownerIndex, globalRect: globalRect,
                                     viewRect: viewRect, annotations: annotations, transform: transform,
                                     watermark: watermark)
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
                                   transform: OutputTransform = .identity,
                                   watermark: Watermark? = nil) throws -> ComposedImage {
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
            let image = AnnotationRenderer.render(on: cropped, selection: viewRect,
                                                  annotations: annotations, watermark: watermark)
            // 单屏普通截图：存「整屏冻结源图 + 选区 + 矢量标注 + 变换 + 水印」的可编辑文档
            let canvasSize = owner.view.bounds.size
            let canvasRect = CGRect(origin: .zero, size: canvasSize)
            var draft: CaptureDocumentDraft?
            var sourceImage: CGImage?
            if SelectionGeometry.isValid(viewRect),
               canvasRect.insetBy(dx: -0.5, dy: -0.5).contains(viewRect) {
                let documentDraft = CaptureDocumentDraft(canvasSize: canvasSize,
                                                          selection: viewRect,
                                                          annotations: annotations,
                                                          transform: transform,
                                                          watermark: watermark)
                draft = documentDraft
                // 全画布 + 无标注 + 无变换：源图就是成品，不重复存一张整屏源图
                sourceImage = documentDraft.isPristineFullCanvas ? nil : owner.snapshot.previewImage
            }
            return finishedComposition(image: image, selection: plan.selection, transform: transform,
                                       document: draft, sourceImage: sourceImage)
        }

        // ② 跨屏（或多屏里只有一块被选中）：逐屏从快照裁剪 → 按方案拼接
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
                                              annotations: annotations, watermark: watermark)
        captureLogger.info("跨屏合成: \(plan.pieces.count) 块屏 → \(image.width)×\(image.height)px")
        return finishedComposition(image: image, selection: plan.selection, transform: transform)
    }

    /// 把「整图变换」（旋转 / 翻转）作用到合成好的图上，并同步换掉点尺寸。
    /// 没有变换时原样返回（`OutputTransform.apply` 直接给回同一个 CGImage），输出与旧版逐字节一致。
    private func finishedComposition(image: CGImage, selection: CGRect,
                                     transform: OutputTransform,
                                     document: CaptureDocumentDraft? = nil,
                                     sourceImage: CGImage? = nil) -> ComposedImage {
        let finalImage = transform.apply(to: image) ?? image
        // 旋转 90° 后宽高互换：贴图 / 暂存的显示尺寸要跟着换，不然贴图窗口会歪
        let pointSize = transform.transformedSize(selection.size)
        return ComposedImage(image: finalImage, pointSize: pointSize, globalRect: selection,
                             document: document, sourceImage: sourceImage)
    }

    /// 截图成功（复制 / 保存）后顺手存入「截图暂存」（最近 N 张，存满丢最旧）
    /// - Parameter pngData: 已经编码好的 PNG（复制到剪贴板时顺手传进来复用，避免整幅再编码一次）
    /// - Parameter document: 可编辑文档草稿；有它才写 `{id}.doc.json`（+ 源图），历史可回编辑
    /// - Parameter sourceImage: 未标注源图（nil = 源图引用成品，要求草稿是全画布无标注无变换）
    @MainActor
    private func addToShelf(image: CGImage, pointSize: CGSize, pngData: Data? = nil,
                            document: CaptureDocumentDraft? = nil,
                            sourceImage: CGImage? = nil) async -> String? {
        let naming = self.naming
        let pixelWidth = image.width
        let pixelHeight = image.height
        // PNG 编码（无 pngData 时）+ 写盘 + 索引更新都在后台串行队列：不占主线程，也不和另一条截图抢写 index.json
        let saved: ShelfEntry? = await withCheckedContinuation { (continuation: CheckedContinuation<ShelfEntry?, Never>) in
            CaptureOutputWork.shelfQueue.async {
                let store = ShelfStore()
                let entry: ShelfEntry?
                if let pngData {
                    entry = store.add(pngData: pngData, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                      pointSize: pointSize, naming: naming)
                } else {
                    entry = store.add(image: image, pointSize: pointSize, naming: naming)
                }
                continuation.resume(returning: entry)
            }
        }
        guard let saved else { return nil }
        captureLogger.info("已存入截图暂存（最多 \(ShelfStore.loadMaxCount()) 张）")
        guard let document else { return saved.id }
        if let sourceImage {
            // 整屏源图 PNG 编码较重：后台编码后再挂文档（不阻塞确认 / 剪贴板）；文档写盘走同一串行队列
            let pixelSize = CGSize(width: sourceImage.width, height: sourceImage.height)
            let entryID = saved.id
            DispatchQueue.global(qos: .utility).async {
                guard let data = ScreenshotOutput.pngData(sourceImage) else {
                    captureLogger.info("可编辑源图编码失败，本次截图不可回编辑")
                    return
                }
                CaptureOutputWork.shelfQueue.async {
                    let store = ShelfStore()
                    if !store.attachDocument(document, sourceImageData: data,
                                             sourcePixelSize: pixelSize, to: entryID) {
                        captureLogger.info("可编辑文档保存失败（条目可能已删除）")
                    }
                }
            }
        } else {
            let attached: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                CaptureOutputWork.shelfQueue.async {
                    let store = ShelfStore()
                    let ok = store.attachDocument(document, sourceImageData: nil, sourcePixelSize: nil, to: saved.id)
                    continuation.resume(returning: ok)
                }
            }
            if !attached {
                captureLogger.info("可编辑文档保存失败（全画布无标注文档未附着）")
            }
        }
        return saved.id
    }

    /// 弹系统保存面板（NSSavePanel）选位置和文件名；取消 / 写失败都恢复遮罩继续编辑（只有成功才关遮罩）。
    /// - Returns: 成功写出 / 取消 / 写失败（跨屏「分别当两次截图」逐张弹面板时据此决定是否继续）
    @MainActor
    @discardableResult
    private func promptSave(_ image: CGImage, pointSize: CGSize,
                            recordSelection: (screen: NSScreen, rect: CGRect)? = nil,
                            document: CaptureDocumentDraft? = nil,
                            sourceImage: CGImage? = nil) async -> SaveOutcome {
        // 重入守卫：保存面板 / 后台写盘期间不重复弹面板（外层 perform* 另有 isFinalizing）
        guard !isSaving else { return .cancelled }
        isSaving = true
        defer { isSaving = false }

        let finalImage = image
        let finalPointSize = pointSize
        // 整屏源图只给 addToShelf（写可编辑文档）用；入库后置 nil，别让缩略通知跟着攥住整屏快照
        var pendingSourceImage = sourceImage

        // 遮罩是 screenSaver 层级，会盖住系统面板 → 先隐藏（暂停焦点看门狗，免得把焦点从保存面板抢回遮罩），取消 / 写失败后再恢复
        MaskFocusKeeper.shared.stop()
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
                try await CaptureOutputWork.writeImage(finalImage, to: url,
                                                       format: preferences.imageFormat,
                                                       quality: preferences.imageQuality)
                closeMaskWindows()
                if let recordSelection {
                    recordLastSelection(screen: recordSelection.screen, rect: recordSelection.rect)
                }
                captureLogger.info("已保存到: \(url.path, privacy: .private)（\(finalImage.width)×\(finalImage.height)）")
                let entryID = await addToShelf(image: finalImage, pointSize: finalPointSize,
                                               document: document, sourceImage: pendingSourceImage)
                pendingSourceImage = nil
                notify(image: finalImage, action: .save, savedURL: url,
                       editEntryID: document == nil ? nil : entryID)
                return .saved
            } catch {
                // 写入失败不丢图：恢复遮罩继续编辑 / 可重试，弹错误提示（只有成功才 closeMaskWindows）
                if !maskTargets.isEmpty {
                    restoreMaskWindows()
                }
                showError(error)
                return .failed
            }
        } else {
            // 取消：把遮罩原样恢复，继续编辑（跨屏分别保存时遮罩可能已随上一张关闭，别空转）
            if !maskTargets.isEmpty {
                restoreMaskWindows()
            }
            return .cancelled
        }
    }

    /// 保存面板取消 / 写失败后把遮罩重新显示，把键盘焦点还给遮罩，
    /// 并重装 Shift 监听、按当前 NSEvent.modifierFlags 同步多窗口点选状态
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
        // 遮罩下屏期间 Shift 监听状态可能已经错位（lastShiftDown 与实际按键 / 视图点选态不同步），
        // 统一在恢复路径里重装并按当前修饰键对齐
        installShiftMonitor()
        MaskFocusKeeper.shared.start()
    }

    // MARK: - 提示

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("截屏失败", "Capture failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        // 遮罩在 screenSaver+1：弹窗再抬一层，否则看不见却抢输入
        AlertPresentation.runModalAboveOverlay(alert)
    }
}
