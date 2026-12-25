import Cocoa
import UniformTypeIdentifiers
import os

private let longCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图模式的 AppKit 侧编排：
/// 遮罩退场、把屏幕还给原 App → 连续抓选区画面 → LongCaptureSession 自动识别方向并拼接 →
/// 选区边框 + 左侧悬浮面板实时预览 → 完成（剪贴板）/ 贴图 / 保存（NSSavePanel）/ 取消。
/// 面板上还有「自动滚动」开关：只往系统里发滚轮事件（`AutoScrollEventPoster`），
/// 节奏由 `AutoScrollPlan` 按会话状态自适应；抓帧 / 拼接仍然完全走上面那套流程。
/// 所有退出路径都走 `finish()`：停掉自动滚动与监测、关掉悬浮窗、回调 `onFinish`。
///
/// 线程分工（抓帧要快，主线程不能卡；抓帧与配准解耦，不让配准时间串进采样间隔）：
/// - `monitorTask`：非主线程的抓帧循环，只管按 `CapturePacer` 的间隔抓选区画面（`ScreenRegionCapturer`：
///   缓存 SCContentFilter + sourceRect 只抓选区），把帧连同抓帧时刻投进有界帧队列，**不等配准**；
/// - `workQueue`（串行）：从有界帧队列取帧 → 转 PixelBuffer、去重、配准拼接（纯 CPU，会吃掉几毫秒到几十毫秒），
///   并按每帧结果更新抓帧节奏；队列有上限（`frameQueueCapacity`），配准追不上时抓帧循环就等空位（背压），
///   既不丢帧也不无限堆积；
/// - 主线程：只收「画布快照」刷预览，不参与任何像素运算。
/// - 注意：`@unchecked Sendable` 是「有纪律的跨线程访问」的声明 —— 抓帧开关走 `stateLock`，
///   抓帧节奏走 `pacerLock`，帧队列走 `frameQueueLock`，会话状态只在 `workQueue` 上读写，
///   其余（窗口 / 预览图片 / 快照）只在主线程碰。
final class LongCaptureController: @unchecked Sendable {
    private let screen: NSScreen
    /// 选区（全局屏幕坐标，点）
    private let selectionScreenRect: CGRect
    /// 进入长截图前前台的那个 App（退出遮罩后把焦点还给它，滚轮才会滚它）
    private let previousApp: NSRunningApplication?
    private let config: StitchConfig

    /// 会话状态（只在 workQueue 上读写）
    private var session: LongCaptureSession
    private var overlayWindow: NSWindow?
    private var previewPanel: LongCapturePreviewPanel?
    /// 自家浮窗（选区边框遮罩 + 左侧预览面板）的窗口号：直接取 `NSWindow.windowNumber`，
    /// 不依赖有同步延迟的 CGWindowList；采集时作为显式排除列表传给抓帧源。
    private var overlayWindowNumbers: Set<CGWindowID> = []
    private var monitorTask: Task<Void, Never>?
    /// 抓帧源（缓存 SCContentFilter；每帧只抓选区）
    private var capturer: ScreenRegionCapturer?
    /// 上一帧的帧缓冲（mmap 临时文件；相同就不再喂给会话，省重复配准）——只在 workQueue 上读写。
    /// 只保留「上一帧 + 一块可复用 scratch」两块 mmap 缓冲，不再每帧 malloc 10MB 的 Swift 数组
    private var lastSeenFrame: CanvasBuffer?
    /// 下一帧复用画进去的 mmap 帧缓冲（和 lastSeenFrame 轮换，避免反复分配）
    private var frameScratch: CanvasBuffer?
    /// 上一帧的 dHash：只用于把「近似没动」的帧当空闲处理（光标闪烁等），绝不触发自动结束
    private var lastSeenHash: UInt64?
    /// 有界帧队列：待配准的帧上限（抓帧比配准快时最多积压这么多帧，再多抓帧循环就等配准追上）
    private static let frameQueueCapacity = 2
    /// 待配准帧队列的锁：抓帧循环投递，workQueue 上取帧
    private let frameQueueLock = NSLock()
    /// 待配准帧队列（只在 `frameQueueLock` 下读写；`CapturedFrame` 是图 + 抓帧时刻）
    private var frameQueue = BoundedFrameQueue<CapturedFrame>(capacity: LongCaptureController.frameQueueCapacity)
    /// 抓帧节奏的锁：workQueue 按每帧结果更新 `pacer`，抓帧循环读 `pacer.interval` 决定下一拍睡多久
    private let pacerLock = NSLock()
    private var pacer = CapturePacer()
    /// 上一帧被 workQueue 取出的抓帧时刻（只在 workQueue 上读写）：算位移速度的 elapsed 用
    private var lastProcessedCaptureDate: Date?
    /// 画布版本号：每拼进一帧 +1，用来避免同一张画布反复生成 CGImage
    private var canvasVersion = 0
    /// 最近一次画布快照（主线程读，刷新预览用）
    private var snapshot = CanvasSnapshot()
    /// 预览用缩小版 CGImage 缓存（只在 workQueue 读写；画布变了才重新生成）
    private var previewCache: CGImage?
    private var captureErrorText: String?

    // MARK: 自动滚动（只发滚动事件；抓帧 / 拼接完全沿用现有流程）

    /// 自动滚动进行中（主线程读写）：按钮文字 / 高亮跟着它
    private var autoScrollActive = false
    /// 缺「辅助功能」权限的提示（主线程读写）：没人别的可提醒时才显示
    private var autoScrollPermissionNotice: String?
    /// 自动滚动自动停下来的原因（主线程读写）：比会话警告更靠前，好让用户知道按钮为什么跳回去了
    private var autoScrollStopNotice: String?
    /// 是否已经弹过一次系统辅助功能授权引导（系统弹窗只弹一次，之后只开系统设置页）
    private var didPromptAccessibility = false
    /// 自动滚动自己的串行队列：发事件很轻，不占主线程也不占抓帧
    private let autoScrollQueue = DispatchQueue(label: "tShot.longcapture.autoscroll", qos: .userInteractive)
    /// 自动滚动的计时器与决策状态（只在 autoScrollQueue 上读写）
    private var autoScrollTimer: DispatchSourceTimer?
    private var autoScrollTicker: AutoScrollTicker?
    private var autoScrollPoster: AutoScrollEventPoster?
    /// 会话状态摘要：workQueue 上写（`makeSnapshot`），autoScrollQueue 上读（决定下一拍）
    private let autoScrollFeedbackLock = NSLock()
    private var autoScrollFeedback = AutoScrollPlan.Feedback()

    /// 抓帧循环 / 窗口事件（主线程）之间共享的开关
    private let stateLock = NSLock()
    private var pausedFlag = false
    private var finishedFlag = false
    /// 抓帧 / 拼接的串行工作队列
    private let workQueue = DispatchQueue(label: "tShot.longcapture.work", qos: .userInitiated)
    /// 预览缩略图输出尺寸：面板视口宽 × 屏幕缩放（像素）与视口高宽比（在 init 主线程先算好，
    /// workQueue 刷预览时不再碰 NSScreen）
    private let previewPixelWidth: Int
    private let previewViewportAspect: CGFloat
    /// 选区帧高（像素）：自动滚动按「帧高 × 目标比例」估每步该滚多少行
    private let viewportPixelHeight: Int
    /// 是否启用自动滚动（默认隐藏；后台 UserDefaults/环境变量开启）
    private let autoScrollEnabled: Bool
    /// 命名上下文（`{app}` / `{title}` / `{seq}`）：进长截图那一刻的，保存面板用（`{seq}` 保留原值，不重复计数）
    private let naming: FileNameContext

    /// 结束（完成 / 保存成功 / 取消）后回调，让上层清掉引用
    var onFinish: (() -> Void)?

    /// 画布快照（预览用）：**只带缩小版预览图**，不带整幅画布。
    /// 画布像素只留一份在 `session.canvas`（workQueue）—— 主线程快照若也拿 `PixelBuffer`，
    /// 值共享会让每次 append 触发整幅 CoW 拷贝（几百 MB × 每帧）。
    private struct CanvasSnapshot {
        var preview: CGImage? = nil
        var pixelWidth = 0
        var pixelHeight = 0
        var direction: ScrollDirection? = nil
        var isAtLimit = false
        var consecutiveFailures = 0
        var hasAlignmentRisk = false
        var version = 0
    }

    /// 有界帧队列里的一帧：抓到的选区画面 + 抓帧时刻（配准时算速度和 elapsed 用）
    private struct CapturedFrame {
        let image: CGImage
        let capturedAt: Date
    }

    /// 一次抓帧的结果
    private struct FrameOutcome {
        /// 这一帧交给会话的结果；nil = 没抓到新画面（和自己上一帧一样 / 已暂停 / 结束了）
        var result: LongCaptureSession.FrameResult?
        var snapshot: CanvasSnapshot
        /// 「快速对比」出来的位移比例（位移线数 / 帧长，0...1）：估滚动速度 → 算下一帧的采样间隔
        var shiftFraction: Double? = nil
    }

    private var isPaused: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return pausedFlag }
        set { stateLock.lock(); pausedFlag = newValue; stateLock.unlock() }
    }

    private var isFinished: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return finishedFlag }
        set { stateLock.lock(); finishedFlag = newValue; stateLock.unlock() }
    }

    init(screen: NSScreen, selectionScreenRect: CGRect,
         previousApp: NSRunningApplication?,
         naming: FileNameContext = .empty,
         config: StitchConfig = .default) {
        self.screen = screen
        self.selectionScreenRect = selectionScreenRect
        self.previousApp = previousApp
        self.naming = naming
        self.config = config
        self.session = LongCaptureSession(config: config)
        let autoScrollEnabled = AutoScrollFeature.isEnabled()
        self.autoScrollEnabled = autoScrollEnabled
        let previewRect = LongCapturePreviewLayout.rects(
            in: CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize(showsAutoScroll: autoScrollEnabled)),
            showsAutoScroll: autoScrollEnabled
        ).preview
        let backingScale = max(1, screen.backingScaleFactor)
        self.previewPixelWidth = max(1, Int((previewRect.width * backingScale).rounded()))
        self.previewViewportAspect = previewRect.width > 0 ? previewRect.height / previewRect.width : 1
        self.viewportPixelHeight = max(1, Int((selectionScreenRect.height * backingScale).rounded()))
    }

    func start() {
        presentOverlays()
        capturer = ScreenRegionCapturer(
            screen: screen,
            selection: selectionScreenRect,
            includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
            excludingOwnWindowNumbers: overlayWindowNumbers
        )
        restorePreviousApp()
        startMonitoring()
        scheduleDebugAutoScrollIfRequested()
    }

    /// 调试用（遥测调参）：`TSHOT_AUTO_SCROLL_AUTOSTART=1` 长截图起来后自动开滚，
    /// `TSHOT_AUTO_SCROLL_SECONDS=20` 跑够秒数自己停。不设环境变量时什么都不做。
    private func scheduleDebugAutoScrollIfRequested() {
        guard let delay = AutoScrollFeature.debugAutostartDelay() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.isFinished, self.autoScrollEnabled, !self.autoScrollActive else { return }
            self.startAutoScroll()
        }
        if let seconds = AutoScrollFeature.debugAutostopSeconds() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + seconds) { [weak self] in
                guard let self, self.autoScrollActive else { return }
                self.stopAutoScroll(reason: .userRequested)
            }
        }
    }

    // MARK: - 悬浮层（选区边框 + 左侧预览面板）

    private func presentOverlays() {
        // 1. 选区边框 + 选区外压暗：整窗不接收任何鼠标/滚轮事件（全部穿透给底下的 App）
        let localRect = CGRect(
            x: selectionScreenRect.minX - screen.frame.minX,
            y: selectionScreenRect.minY - screen.frame.minY,
            width: selectionScreenRect.width,
            height: selectionScreenRect.height
        )
        let borderView = LongCaptureBorderView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            selectionRect: localRect
        )
        let overlay = LongCaptureOverlayWindow(screen: screen, contentView: borderView)
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
        overlayWindow = overlay

        // 2. 左侧预览面板（非激活面板，点按钮不抢焦点）
        let panelFrame = LongCapturePreviewLayout.panelFrame(
            selectionScreen: selectionScreenRect,
            screen: screen.frame,
            showsAutoScroll: autoScrollEnabled
        )
        let previewView = LongCapturePreviewView(frame: CGRect(origin: .zero, size: panelFrame.size),
                                                 showsAutoScroll: autoScrollEnabled)
        previewView.onFinish = { [weak self] in self?.complete() }
        previewView.onPin = { [weak self] in self?.pinToScreen() }
        previewView.onSave = { [weak self] in self?.promptSave() }
        previewView.onCancel = { [weak self] in self?.cancel() }
        previewView.onToggleAutoScroll = { [weak self] in self?.toggleAutoScroll() }
        let panel = LongCapturePreviewPanel(frame: panelFrame, view: previewView)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        previewPanel = panel
        refreshPreview()

        // 记录浮窗可靠窗口号：之后建 SCContentFilter 时显式排除，不靠 bundleID 猜测 / 等 CGWindowList 同步
        var numbers = Set<CGWindowID>()
        for number in [overlay.windowNumber, panel.windowNumber] where number > 0 {
            numbers.insert(CGWindowID(number))
        }
        overlayWindowNumbers = numbers
    }

    /// 把焦点还给进入截图前的前台 App：滚动事件才会作用到它。
    /// macOS 14+ 用 yieldActivation 主动让出激活（旧的 activateIgnoringOtherApps 已失效）
    private func restorePreviousApp() {
        guard let previousApp,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !previousApp.isActive else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: previousApp)
        } else {
            previousApp.activate(options: [])
        }
    }

    // MARK: - 画面监测循环

    /// 等自家浮窗真正上屏（CGWindowList 能看到）后再抓第一帧。
    /// CGWindowList / 窗口服务器同步有几十毫秒延迟：必须等遮罩和预览面板都已登记，
    /// 才能保证第一帧基准和后续帧是在「同一套遮罩」状态下采到的，不会出现首帧不带边、后续帧带边。
    private func waitUntilOverlaysOnScreen(_ ids: Set<CGWindowID>, timeout: TimeInterval = 1.0) async -> Bool {
        guard !ids.isEmpty else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled {
            if ids.isSubset(of: OwnWindowListing.onScreenWindowIDs()) { return true }
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return false
    }

    private func startMonitoring() {
        let overlayIDs = overlayWindowNumbers
        // 抓帧循环跑在（非主线程的）并发执行器上：只管抓屏 + 投进有界队列，配准在 workQueue 上并行追，
        // 主线程只负责刷预览，所以滚动页面不会卡。
        monitorTask = Task { [weak self] in
            if let self { _ = await self.waitUntilOverlaysOnScreen(overlayIDs) }
            if Task.isCancelled { return }
            while !Task.isCancelled {
                guard let self else { break }
                if self.isFinished { break }
                let delay = await self.captureTick()
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            }
        }
    }

    /// 抓一帧选区画面投进有界帧队列（不等配准），返回下一次抓帧前睡多久。
    /// 配准（转像素 / 去重 / 拼接）在 `workQueue` 上并行进行，不再串在采样间隔里；
    /// 队列满了（配准没追上）就在这儿等空位，既不丢帧也不无限堆内存。
    private func captureTick() async -> TimeInterval {
        guard !isPaused, !isFinished, let capturer else { return CapturePacer.normal }
        // 有界队列满 = 配准还没追上：等空位（背压），期间照样响应暂停 / 结束 / 取消
        while !isPaused, !isFinished, !frameQueueHasSpace {
            if Task.isCancelled { return 0 }
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        guard !isPaused, !isFinished, !Task.isCancelled else { return CapturePacer.normal }
        let tickStart = Date()
        do {
            let image = try await capturer.capture()
            // 抓帧期间可能暂停 / 结束了：这一帧不要了（暂停期间 lastSeenFrame 已清，旧帧拼不上）
            if isPaused || isFinished { return CapturePacer.normal }
            enqueueFrame(CapturedFrame(image: image, capturedAt: tickStart))
            // 工作队列串行：每次投递排一次 drain，drain 自己会把队列取空，多余的调用取不到帧直接返回
            workQueue.async { [weak self] in self?.drainFramesOnWorkQueue() }
            // 睡到下一拍（配准 worker 已按上一帧结果更新过间隔；抓帧时间从间隔里扣掉）
            return currentPacerInterval() - Date().timeIntervalSince(tickStart)
        } catch {
            if !isPaused, !isFinished {
                let message = L10n.t("抓帧失败：%@", "Frame capture failed: %@", String(describing: (error.localizedDescription)))
                DispatchQueue.main.async { [weak self] in self?.reportCaptureError(message) }
            }
            return adaptPacer(to: .failed(.lowConfidence(bestCost: .infinity)))
        }
    }

    // MARK: - 有界队列与抓帧节奏（抓帧循环 ↔ workQueue 共享）

    private var frameQueueHasSpace: Bool {
        frameQueueLock.lock()
        defer { frameQueueLock.unlock() }
        return frameQueue.hasSpace
    }

    private func enqueueFrame(_ frame: CapturedFrame) {
        frameQueueLock.lock()
        defer { frameQueueLock.unlock() }
        frameQueue.enqueue(frame)
    }

    private func dequeueFrame() -> CapturedFrame? {
        frameQueueLock.lock()
        defer { frameQueueLock.unlock() }
        return frameQueue.dequeue()
    }

    /// 丢掉还没配准的帧（暂停 / 结束 / 恢复时用，避免旧画面被拼进新状态）
    private func discardQueuedFrames() {
        frameQueueLock.lock()
        defer { frameQueueLock.unlock() }
        frameQueue.removeAll()
    }

    private func currentPacerInterval() -> TimeInterval {
        pacerLock.lock()
        defer { pacerLock.unlock() }
        return pacer.interval
    }

    @discardableResult
    private func adaptPacer(to result: LongCaptureSession.FrameResult) -> TimeInterval {
        pacerLock.lock()
        defer { pacerLock.unlock() }
        return pacer.adapt(to: result)
    }

    @discardableResult
    private func adaptPacer(toShiftFraction fraction: Double, elapsed: TimeInterval) -> TimeInterval {
        pacerLock.lock()
        defer { pacerLock.unlock() }
        return pacer.adapt(toShiftFraction: fraction, elapsed: max(0, elapsed))
    }

    /// 工作队列上：把有界队列里的帧按序取出来配准拼接，并按每帧结果更新抓帧节奏、把快照送回主线程。
    /// 抓帧循环不等它（解耦），它也不等抓帧循环（队列空就直接返回）。
    private func drainFramesOnWorkQueue() {
        while !isPaused, !isFinished, let frame = dequeueFrame() {
            let outcome = processOnWorkQueue(frame.image)
            adaptPacer(from: outcome, capturedAt: frame.capturedAt)
            // 和原来一样：只有真的拼出东西 / 报错才回主线程刷预览（.ignored 的空闲帧不打扰 UI）
            if !isPaused, !isFinished, let result = outcome.result, result != .ignored {
                DispatchQueue.main.async { [weak self] in self?.apply(outcome) }
            }
        }
    }

    /// 按这一帧的结果更新抓帧节奏：elapsed = 这一帧和上一帧的抓帧时刻之差
    /// 滚动中：用「快速对比出来的位移比例」估速度，按中庸的目标位移（≈1/4 帧长）定采样间隔；
    /// 没新画面（和上一帧一模一样）按「没动」处理：节奏会自己放慢，省电。
    private func adaptPacer(from outcome: FrameOutcome, capturedAt: Date) {
        let elapsed = lastProcessedCaptureDate.map { capturedAt.timeIntervalSince($0) } ?? CapturePacer.normal
        lastProcessedCaptureDate = capturedAt
        if let fraction = outcome.shiftFraction {
            adaptPacer(toShiftFraction: fraction, elapsed: elapsed)
        } else {
            adaptPacer(to: outcome.result ?? .ignored)
        }
    }

    /// 工作队列上的像素活（只碰工作队列的私有状态：session / lastSeenFrame / canvasVersion）：
    /// 把新帧画进 mmap 帧缓冲（轮换复用、不每帧 malloc）、和上一帧一样就跳过、变了就喂给会话，
    /// 最后把「画布快照」当结果带回主线程
    private func processOnWorkQueue(_ image: CGImage) -> FrameOutcome {
        let skipped = FrameOutcome(result: nil, snapshot: CanvasSnapshot())
        guard !isPaused, !isFinished else { return skipped }
        guard let buffer = acquireFrameBuffer(from: image) else { return skipped }
        let view = buffer.view
        if let last = lastSeenFrame, last.matches(buffer) {
            // 和上一帧完全一样：这块新帧缓冲留着下次复用
            frameScratch = buffer
            return skipped
        }
        // dHash 近似静止（例如只有光标闪烁）：当空闲帧跳过，交给 CapturePacer 放慢采样
        let frameHash = DHash.hash(view)
        if let lastHash = lastSeenHash, DHash.isNearlyStatic(lastHash, frameHash) {
            let previous = lastSeenFrame
            lastSeenFrame = buffer
            lastSeenHash = frameHash
            reuseAsScratch(previous, matching: buffer)
            return FrameOutcome(result: .ignored, snapshot: makeSnapshot())
        }
        // 「快速对比图片变化」（便宜，不算配准）：估滚动速度 → 算采样间隔 + 给配准一个搜索窗口提示（带符号，正数 = 向下滚）
        var shiftFraction: Double?
        var shiftHint: Int?
        if let last = lastSeenFrame {
            let frameLines = buffer.height
            if let shift = FrameChangeProbe.estimateShift(previous: last.view, current: view),
               shift != 0, frameLines > 0 {
                // 带符号：正 = 向下滚，负 = 向上滚；速度按位移绝对值，提示原样交给会话试方向
                shiftFraction = Double(abs(shift)) / Double(frameLines)
                shiftHint = shift
            }
        }
        let previous = lastSeenFrame
        lastSeenFrame = buffer
        lastSeenHash = frameHash
        reuseAsScratch(previous, matching: buffer)

        let result = session.add(view, hintNewLines: shiftHint)
        switch result {
        case .started, .appended:
            canvasVersion += 1
            // 预览按面板视口像素尺寸输出（只取最新那一段，约 1MB），别把整幅画布再拷一份当预览；
            // 也不能按「最长边」压成小图，否则细长画布拉满视口会糊掉——向下看底 / 向上看顶 / 水平换向回原方向
            previewCache = session.makePreviewCGImage(pixelWidth: previewPixelWidth,
                                                      viewportAspect: previewViewportAspect)
        default:
            break
        }
        if case .failed(let failure) = result {
            longCaptureLogger.info("长图这一帧没拼上: \(String(describing: failure))")
        }
        if AutoScrollTrace.shared.isEnabled {
            var frameTrace: [String: Any] = [
                "canvasH": session.canvas?.height ?? -1,
                "canvasW": session.canvas?.width ?? -1,
                "failures": session.consecutiveFailures,
                "alignRisk": session.hasAlignmentRisk,
                "atLimit": session.isAtLimit,
                "hint": shiftHint ?? -1,
                "shiftFrac": shiftFraction ?? -1
            ]
            switch result {
            case .started:
                frameTrace["result"] = "started"
                frameTrace["newLines"] = 0
            case .appended(_, let newLines):
                frameTrace["result"] = "appended"
                frameTrace["newLines"] = newLines
            case .ignored:
                frameTrace["result"] = "ignored"
            case .failed(let failure):
                frameTrace["result"] = "failed"
                frameTrace["failure"] = String(describing: failure)
            case .limitReached:
                frameTrace["result"] = "limitReached"
            }
            AutoScrollTrace.shared.emit("frame", frameTrace)
        }
        return FrameOutcome(result: result, snapshot: makeSnapshot(), shiftFraction: shiftFraction)
    }

    /// 取一块帧缓冲并把新帧画进去：优先复用上一轮留下的 scratch（同尺寸 mmap 缓冲），没有就新建
    private func acquireFrameBuffer(from image: CGImage) -> CanvasBuffer? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let buffer: CanvasBuffer
        if let scratch = frameScratch, scratch.width == width, scratch.maxRows == height {
            buffer = scratch
        } else {
            buffer = CanvasBuffer(width: width, maxRows: height)
        }
        frameScratch = nil
        guard buffer.replace(with: image) else { return nil }
        return buffer
    }

    /// 上一帧缓冲退下来后留作下一个 scratch（尺寸一致才复用，否则丢掉让 allocator 回收映射）
    private func reuseAsScratch(_ previous: CanvasBuffer?, matching current: CanvasBuffer) {
        if let previous, previous.width == current.width, previous.maxRows == current.maxRows {
            frameScratch = previous
        } else {
            frameScratch = nil
        }
    }

    /// 工作队列上：按当前会话状态做一个预览快照（只带缩略预览图 + 尺寸，不带画布像素）
    private func makeSnapshot() -> CanvasSnapshot {
        // 自动滚动要看同一份会话状态（连续失败 / 到上限 / 对齐风险）以及实测进度（画布高度）
        let feedback = AutoScrollPlan.Feedback(consecutiveFailures: session.consecutiveFailures,
                                               isAtLimit: session.isAtLimit,
                                               hasAlignmentRisk: session.hasAlignmentRisk,
                                               canvasHeightPx: session.canvas?.height ?? 0,
                                               viewportHeightPx: viewportPixelHeight)
        autoScrollFeedbackLock.lock()
        autoScrollFeedback = feedback
        autoScrollFeedbackLock.unlock()
        if AutoScrollTrace.shared.isEnabled {
            AutoScrollTrace.shared.emit("sync", [
                "canvasH": session.canvas?.height ?? -1,
                "canvasW": session.canvas?.width ?? -1,
                "failures": session.consecutiveFailures,
                "atLimit": session.isAtLimit,
                "alignRisk": session.hasAlignmentRisk,
                "version": canvasVersion
            ])
        }

        return CanvasSnapshot(preview: previewCache,
                              pixelWidth: session.outputPixelWidth,
                              pixelHeight: session.outputPixelHeight,
                              direction: session.direction,
                              isAtLimit: session.isAtLimit,
                              consecutiveFailures: session.consecutiveFailures,
                              hasAlignmentRisk: session.hasAlignmentRisk,
                              version: canvasVersion)
    }

    /// 回到主线程：更新快照、清掉上一次的抓帧错误、刷新预览（调用方负责在主线程调）
    private func apply(_ outcome: FrameOutcome) {
        guard !isFinished, let result = outcome.result else { return }
        if captureErrorText != nil { captureErrorText = nil }
        guard result != .ignored else { return }   // 画面没动：不用重绘（省一次画布图片生成）
        snapshot = outcome.snapshot
        refreshPreview()
    }

    private func reportCaptureError(_ message: String) {
        captureErrorText = message
        refreshPreview()
    }

    /// 把会话状态同步到左侧预览面板（调用方负责在主线程调）
    private func refreshPreview() {
        guard let view = previewPanel?.contentView as? LongCapturePreviewView else { return }

        let status: String
        if snapshot.preview != nil {
            let stitched = L10n.t("已拼接 %@ × %@ px", "Stitched %@ × %@ px", String(describing: (snapshot.pixelWidth)), String(describing: (snapshot.pixelHeight)))
            status = autoScrollActive
                ? L10n.t("自动滚动中 · %@", "Auto-scrolling · %@", String(describing: (stitched)))
                : stitched
        } else {
            status = autoScrollActive
                ? L10n.t("自动滚动中 · 等待画面…", "Auto-scrolling · waiting for frames…")
                : L10n.t("等待画面…", "Waiting for frames…")
        }

        let warning: String?
        if let captureErrorText {
            warning = captureErrorText
        } else if let autoScrollStopNotice {
            warning = autoScrollStopNotice
        } else if snapshot.isAtLimit {
            warning = L10n.t("已达最大长度上限，可以完成或保存了", "Reached the maximum length — you can finish or save now")
        } else if snapshot.hasAlignmentRisk {
            warning = L10n.t("对齐存在风险：已保留当前画面，滚慢一点重试",
                             "Alignment risk — current canvas kept; scroll slower and retry")
        } else if snapshot.consecutiveFailures >= 2 {
            warning = L10n.t("这一下没拼上：滚慢一点试试", "This step didn't stitch — try scrolling a bit slower")
        } else {
            // 会话本身没别的问题时，才把「需要辅助功能权限」顶到警告行
            warning = autoScrollPermissionNotice
        }

        view.state = LongCapturePreviewView.State(
            canvas: snapshot.preview,
            direction: snapshot.direction,
            statusText: status,
            warningText: warning,
            canFinish: snapshot.preview != nil,
            isAutoScrolling: autoScrollActive
        )
    }

    // MARK: - 自动滚动（只发滚动事件，不动抓帧 / 拼接逻辑）

    /// 面板上的「自动滚动 / 停止滚动」开关（主线程）
    private func toggleAutoScroll() {
        guard autoScrollEnabled else { return }
        if autoScrollActive {
            stopAutoScroll(reason: .userRequested)
        } else {
            startAutoScroll()
        }
    }

    /// 开始自动滚动：先查「辅助功能」权限。没权限就只做引导（弹一次系统弹窗 / 开系统设置页），
    /// 一个事件都不发；有权限才起计时器，按 `AutoScrollPlan` 一小步一小步往下滚。
    private func startAutoScroll() {
        guard autoScrollEnabled, !isFinished else { return }
        let outcome = AutoScrollStartOutcome.resolve(isAccessibilityTrusted: AccessibilityPermission.isGranted,
                                                    didPromptBefore: didPromptAccessibility)
        switch outcome {
        case .needsPermission(let promptSystemDialog):
            autoScrollPermissionNotice = AccessibilityLabels.autoScrollPermissionNeeded()
            autoScrollStopNotice = nil
            didPromptAccessibility = true
            refreshPreview()
            if promptSystemDialog {
                AccessibilityPermission.requestSystemPrompt()
            } else {
                AccessibilityPermission.openSettings()
            }

        case .start:
            didPromptAccessibility = false
            autoScrollPermissionNotice = nil
            autoScrollStopNotice = nil
            autoScrollActive = true
            // 点按钮时前台还是底层 App；再让出一次激活，保证滚轮落在它身上
            restorePreviousApp()
            let ticker = AutoScrollTicker()
            let poster = AutoScrollEventPoster(location: selectionEventLocation(),
                                               selectionRect: selectionEventRect())
            let policy = ticker.plan.policy
            AutoScrollTrace.shared.emit("start", [
                "selW": Double(selectionScreenRect.width),
                "selH": Double(selectionScreenRect.height),
                "scale": Double(screen.backingScaleFactor),
                "baseLines": Int(policy.baseLines),
                "minLines": Int(policy.minLines),
                "maxLines": Int(policy.maxLines),
                "burstSteps": policy.burstSteps,
                "stepIntervalMs": policy.stepInterval * 1000,
                "pauseAfterBurstMs": policy.pauseAfterBurst * 1000,
                "holdAfterFailureMs": policy.holdAfterFailure * 1000,
                "recoveryStep": Int(policy.recoveryStep),
                "failureStopThreshold": policy.failureStopThreshold,
                "noProgressStopBeats": policy.noProgressStopBeats
            ])
            // 鼠标点击事件（mouseDown/mouseUp）收尾后再把光标停进选区，避免 mouseUp 落到别的窗口
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, self.autoScrollActive, !self.isFinished else { return }
                poster.parkCursor()
            }
            autoScrollQueue.async { [weak self] in
                guard let self else { return }
                self.autoScrollTicker = ticker
                self.autoScrollPoster = poster
                self.autoScrollTimer?.cancel()
                let timer = DispatchSource.makeTimerSource(queue: self.autoScrollQueue)
                timer.setEventHandler { [weak self] in self?.autoScrollTick() }
                self.autoScrollTimer = timer
                // 等光标挪到选区中心后发第一步（约 0.15s），之后每一拍按 AutoScrollPlan 给的间隔重新排期
                timer.schedule(deadline: .now() + 0.15, repeating: .never, leeway: .milliseconds(5))
                timer.activate()
            }
            refreshPreview()
        }
    }

    /// 停止自动滚动（主线程）：立刻不再发事件，按钮回到「自动滚动」
    private func stopAutoScroll(reason: AutoScrollStopReason) {
        AutoScrollTrace.shared.emit("stop", ["reason": String(describing: reason)])
        autoScrollActive = false
        autoScrollPermissionNotice = nil
        autoScrollStopNotice = AccessibilityLabels.autoScrollStopReason(reason)
        autoScrollQueue.async { [weak self] in
            guard let self else { return }
            self.autoScrollTimer?.cancel()
            self.autoScrollTimer = nil
            self.autoScrollTicker = nil
            self.autoScrollPoster?.restoreCursorIfUnmoved()
            self.autoScrollPoster = nil
        }
        refreshPreview()
    }

    /// 自动滚动的一拍（在 `autoScrollQueue` 上）：先把这一拍的外部状态收齐，
    /// 交给 `AutoScrollTicker` 决定「发滚 / 等 / 停 / 停表」（纯逻辑、可单测），这里只执行副作用。
    private func autoScrollTick() {
        guard let poster = autoScrollPoster, var ticker = autoScrollTicker else { return }
        let input = AutoScrollTicker.Input(isFinished: isFinished,
                                           isPaused: isPaused,
                                           cursorLeftSelection: poster.cursorLeftSelection(),
                                           feedback: currentAutoScrollFeedback())
        let linesBefore = ticker.plan.lines
        let stepsBefore = ticker.plan.stepsInBurst
        let decision = ticker.tick(input)
        autoScrollTicker = ticker

        func scheduleNext(_ after: TimeInterval, leewayMs: Int) {
            autoScrollTimer?.schedule(deadline: .now() + after, repeating: .never,
                                      leeway: .milliseconds(leewayMs))
        }
        func emitTick(_ act: String, _ extra: [String: Any]) {
            var trace: [String: Any] = [
                "fbFailures": input.feedback.consecutiveFailures,
                "fbAtLimit": input.feedback.isAtLimit,
                "fbAlignRisk": input.feedback.hasAlignmentRisk,
                "fbCanvasH": input.feedback.canvasHeightPx,
                "fbViewportH": input.feedback.viewportHeightPx,
                "linesBefore": Int(linesBefore),
                "stepsBefore": stepsBefore,
                "linesAfter": Int(ticker.plan.lines),
                "totalSteps": ticker.plan.totalSteps,
                "noProgressBeats": ticker.plan.noProgressBeats,
                "act": act
            ]
            for (k, v) in extra { trace[k] = v }
            AutoScrollTrace.shared.emit("tick", trace)
        }

        switch decision {
        case .finish:
            autoScrollTimer?.cancel()
            autoScrollTimer = nil
        case .pauseRetry(let after):
            scheduleNext(after, leewayMs: 20)
        case .stop(let reason):
            // 光标移出选区 / 计划判定停止：先停表，再回主线程收尾
            autoScrollTimer?.cancel()
            autoScrollTimer = nil
            emitTick("stop", ["reason": String(describing: reason)])
            DispatchQueue.main.async { [weak self] in
                self?.stopAutoScroll(reason: reason)
            }
        case .scroll(let lines, let nextDelay):
            let posted = poster.scrollDown(lines: lines)
            emitTick("scroll", ["actLines": Int(lines), "afterMs": nextDelay * 1000, "posted": posted])
            scheduleNext(nextDelay, leewayMs: 10)
        case .wait(let nextDelay):
            emitTick("wait", ["afterMs": nextDelay * 1000])
            scheduleNext(nextDelay, leewayMs: 10)
        }
    }

    /// 会话状态摘要（读锁保护的副本，避免在自动滚动队列上等 workQueue）
    private func currentAutoScrollFeedback() -> AutoScrollPlan.Feedback {
        autoScrollFeedbackLock.lock()
        defer { autoScrollFeedbackLock.unlock() }
        return autoScrollFeedback
    }

    /// 滚动事件落点：选区中心（CGEvent 全局坐标，左上原点），不挪用户的鼠标光标
    private func selectionEventLocation() -> CGPoint {
        AutoScrollGeometry.eventLocation(forCocoaGlobalRect: selectionScreenRect,
                                         primaryScreenHeight: primaryScreenHeight())
    }

    /// 选区在 CGEvent 坐标系里的矩形（判断光标是否移出选区用）
    private func selectionEventRect() -> CGRect {
        AutoScrollGeometry.eventRect(forCocoaGlobalRect: selectionScreenRect,
                                     primaryScreenHeight: primaryScreenHeight())
    }

    /// 主屏高度（CGEvent 左上原点换算用）
    private func primaryScreenHeight() -> CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? screen.frame.height
    }

    /// 当前画布图片（导出用）：在工作队列上同步拿（CGImage 零拷贝借画布内存，provider 会 retain 画布对象，
    /// 所以 `finish()` 清掉会话后图像仍可安全编码读取）
    private func currentCanvasImage() -> CGImage? {
        workQueue.sync { session.makeOutputCGImage() }
    }


    // MARK: - 出口（和普通截图同一套口径：剪贴板 / NSSavePanel / 取消）

    /// 「完成」：长图写剪贴板（PNG + TIFF），同普通截图的 ✓ / 回车
    private func complete() {
        guard let image = currentCanvasImage() else { return }
        finish()
        do {
            try autoreleasepool {
                let png = try ScreenshotOutput.copyToPasteboard(image)
                longCaptureLogger.info("长图已复制到剪贴板: \(image.width)×\(image.height)")
                addToShelf(image: image, pngData: png)
            }
        } catch {
            showError(error)
        }
    }

    /// 「贴图」：把当前长图贴到屏幕上（原地贴出，按屏幕缩放比换算点尺寸），然后结束长截图模式
    private func pinToScreen() {
        guard let image = currentCanvasImage() else { return }
        finish()
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        PinManager.shared.pin(image: image, pointSize: pointSize)
        longCaptureLogger.info("长图已贴图: \(image.width)×\(image.height)")
    }

    /// 「保存…」：同普通截图的保存（NSSavePanel → PNG）；取消则恢复预览、继续拼接
    private func promptSave() {
        guard let image = currentCanvasImage() else { return }

        // 保存面板开着时不能再往底层 App 发滚动事件
        stopAutoScroll(reason: .userRequested)
        isPaused = true
        overlayWindow?.orderOut(nil)
        previewPanel?.orderOut(nil)
        // 保存面板可能开着很久：暂停期间先放掉「上一帧」和预览缩略图（画布要留着，取消后还得继续拼）
        workQueue.sync {
            self.discardQueuedFrames()   // 暂停前还没配准的帧一并丢掉
            self.lastSeenFrame = nil
            self.frameScratch = nil
            self.lastSeenHash = nil
            self.lastProcessedCaptureDate = nil
            self.previewCache = nil
        }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let preferences = OutputPreferencesStore.load()
        let panel = NSSavePanel()
        panel.title = L10n.t("保存长截图", "Save Long Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(format: preferences.imageFormat,
                                                                     template: preferences.fileNameTemplate,
                                                                     context: naming)
        panel.allowedContentTypes = [preferences.imageFormat.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.write(image, to: url,
                                           format: preferences.imageFormat,
                                           quality: preferences.imageQuality)
                longCaptureLogger.info("长图已保存到: \(url.path, privacy: .public)（\(image.width)×\(image.height)）")
                addToShelf(image: image)
                finish()
            } catch {
                resumeAfterSavePanel()
                showError(error)
            }
        } else {
            resumeAfterSavePanel()
        }
    }

    /// 长图完成 / 保存成功 → 存入截图暂存（点尺寸按屏幕缩放比换算）；
    /// 同时挂一份无标注可编辑文档（长图本身即源图，不额外占盘），历史里可补标注 / 重新裁剪
    /// - Parameter pngData: 已经编码好的 PNG（复制到剪贴板时顺手复用，长图重编码很贵）
    private func addToShelf(image: CGImage, pngData: Data? = nil) {
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let store = ShelfStore()
        let saved: ShelfEntry?
        if let pngData {
            saved = store.add(pngData: pngData, pixelWidth: image.width, pixelHeight: image.height,
                              pointSize: pointSize)
        } else {
            saved = store.add(image: image, pointSize: pointSize)
        }
        guard let saved else { return }
        let draft = CaptureDocumentDraft(canvasSize: pointSize,
                                         selection: CGRect(origin: .zero, size: pointSize),
                                         annotations: [], transform: .identity)
        _ = store.attachDocument(draft, sourceImageData: nil, sourcePixelSize: nil, to: saved.id)
    }

    private func resumeAfterSavePanel() {
        guard !isFinished else { return }
        overlayWindow?.orderFrontRegardless()
        previewPanel?.orderFrontRegardless()
        overlayWindow?.displayIfNeeded()
        previewPanel?.displayIfNeeded()
        restorePreviousApp()
        refreshPreview()
        // 保存面板关闭后同样等浮窗重新上屏再恢复抓帧，避免恢复瞬间的帧和暂停前状态不一致
        let ids = overlayWindowNumbers
        Task { [weak self] in
            guard let self else { return }
            _ = await self.waitUntilOverlaysOnScreen(ids)
            guard !self.isFinished else { return }
            self.discardQueuedFrames()  // 暂停期间抓到的残留帧不留到恢复后
            self.isPaused = false
        }
    }

    private func cancel() {
        finish()
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        // 完成 / 保存成功 / 取消 / 退出：先掐掉自动滚动，绝不再往别的 App 发事件
        stopAutoScroll(reason: .finished)
        monitorTask?.cancel()
        monitorTask = nil
        // 与截图遮罩一致：close() + 断开 contentView，立刻释放视图 / 快照引用（不等 AppKit 回收窗口）
        overlayWindow?.close()
        overlayWindow?.contentView = nil
        overlayWindow = nil
        previewPanel?.close()
        previewPanel?.contentView = nil
        previewPanel = nil
        // 主动清掉大缓冲（画布 / 上一帧 / 预览）：长截图结束内存立刻回落，不等 ARC / 分配器慢慢回收。
        // 这里同步在 workQueue 上清（finish 只在主线程调；当前没有别的任务时马上执行，
        // 正在跑的一次抓帧处理也会在它前面排完），避免 async 清理还没跑控制器先释放导致跳过 / 延迟。
        capturer = nil
        snapshot = CanvasSnapshot()
        workQueue.sync {
            self.discardQueuedFrames()
            self.lastSeenFrame = nil
            self.frameScratch = nil
            self.lastSeenHash = nil
            self.lastProcessedCaptureDate = nil
            self.previewCache = nil
            self.session = LongCaptureSession(config: self.config)
        }
        let callback = onFinish
        onFinish = nil
        callback?()
    }

    private func showError(_ error: Error) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("长截图失败", "Long screenshot failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}

// MARK: - 选区边框遮罩

/// 选区外压暗 + 选区边框 + 顶部提示；窗口整体 ignoresMouseEvents，不拦底层 App 的滚动
private final class LongCaptureBorderView: NSView {
    let selectionRect: CGRect

    init(frame: NSRect, selectionRect: CGRect) {
        self.selectionRect = selectionRect
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // 选区外压暗（偶奇规则：大矩形 + 略外扩的镂空 → 选区内部保持原亮度，抗锯齿也不进选区）
        let dim = NSBezierPath(rect: bounds)
        dim.appendRect(LongCaptureOverlayGeometry.dimHoleRect(for: selectionRect))
        dim.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.32).setFill()
        dim.fill()

        // 选区边框：整圈画在选区外（内沿与选区留 1 点间隙），绝不被长截图采样进选区画面
        NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: 1).setStroke()
        let border = NSBezierPath(rect: LongCaptureOverlayGeometry.borderPathRect(for: selectionRect))
        border.lineWidth = LongCaptureOverlayGeometry.borderLineWidth
        border.stroke()

        // 提示文字：选区上方，放不下放下面；带深色小底板，什么背景上都看得清
        let text = L10n.t("滚动页面自动拼接（支持上下 / 左右）· 左侧实时预览",
                          "Scroll to auto-stitch (any direction) · live preview on the left")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var origin = CGPoint(x: selectionRect.minX, y: selectionRect.maxY + 10)
        if origin.y + size.height > bounds.maxY - 4 {
            origin.y = selectionRect.minY - 12 - size.height
        }
        let plate = CGRect(x: origin.x - 8, y: origin.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor(calibratedWhite: 0.1, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// 透明无边窗口：滚轮/点击全穿透，只负责显示边框和压暗
private final class LongCaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, contentView: NSView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        // 兜底：即使 ScreenCaptureKit 的排除窗口没生效，窗口内容也不允许被其他进程/录屏读取
        sharingType = .none
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: true)
        self.contentView = contentView
    }
}
