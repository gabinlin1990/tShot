import Cocoa
import CoreMedia
import CoreVideo
import UniformTypeIdentifiers
import os

private let longCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图模式的 AppKit 侧编排：
/// 遮罩退场、把屏幕还给原 App → 连续抓选区画面 → LongCaptureSession 自动识别方向并拼接 →
/// 选区边框 + 左侧悬浮面板实时预览 → 完成（剪贴板）/ 贴图 / 保存（NSSavePanel）/ 取消。
/// 面板上还有「自动滚动」开关：只往系统里发滚轮事件（`AutoScrollEventPoster`），
/// 节奏由 `AutoScrollPlan` 按会话状态自适应；抓帧 / 拼接仍然完全走上面那套流程。
/// 所有退出路径都走 `finish()`：停掉自动滚动与流 / 监测、关掉悬浮窗、回调 `onFinish`。
///
/// 两条抓帧路径（`LongCaptureStreamFeature` 开关；默认走流，不可用时自动回退轮询）：
/// 1. **流式（默认）**：会话期间一条 `SCStream`（`ScreenRegionStreamCapturer`：`sourceRect` 只抓选区、
///    32BGRA、`.best`、不拍光标、60fps）连续抓帧；回调侧**不拷像素**，只把 `(PTS, CVPixelBuffer)` 塞进
///    有界的 PTS 环（`StreamFrameRing`，8 帧上限）。`workQueue` 上按需挑帧：用指纹估位移（垂直用行指纹、
///    横向用列指纹），位移攒到约 1/8 帧高（目标 1/4）才把那一帧拷进复用的 mmap 帧缓冲喂会话。
///    某一帧拼不上（重叠不足 / 置信不足）时，环里「上次已处理帧之后、这帧之前」的中间帧还在 ——
///    按时间顺序逐帧喂给 `LongCaptureSession`（每帧都走正常配准 / 校验，不猜位移、不做链式推断），
///    中间帧真的补上了内容再重试原来那帧。流起不来（权限 / 系统错误）或中途 `didStopWithError`
///    → 自动回退轮询抓帧，画布与会话状态原样保留。
///    环、指纹缓存、选帧 / 补拼决策、流式诊断计数都在 `StreamFramePipeline` 里（纯逻辑可单测）；
///    控制器只做收帧转交、把像素画进 mmap 帧缓冲、刷预览、回退轮询的生命周期。
/// 2. **轮询（回退 / 调试开关关掉时）**：`ScreenRegionCapturer` 按 `CapturePacer` 的自适应间隔
///    （33–120ms）逐帧 `SCScreenshotManager` 抓图，投进有界帧队列（背压、不丢帧）。
///
/// 线程分工（抓帧要快，主线程不能卡；抓帧与配准解耦，不让配准时间串进采样间隔）：
/// - 流回调（`screenQueue`）/ `monitorTask`（非主线程）：只管收帧、进环 / 进队，**不等配准**；
/// - `workQueue`（串行）：挑帧 → 拷像素 / 转 PixelBuffer → 去重 → 配准拼接（纯 CPU，几毫秒到几十毫秒），
///   并按每帧结果更新轮询节奏；
/// - 主线程：只收「画布快照」刷预览，不参与任何像素运算。
/// - 注意：`@unchecked Sendable` 是「有纪律的跨线程访问」的声明 —— 抓帧开关走 `stateLock`，
///   抓帧节奏走 `pacerLock`，帧队列走 `frameQueueLock`，PTS 环由 `StreamFramePipeline` 内部加锁
///   （回调线程入环、`workQueue` 消费），流式抓帧源走 `streamLock`，轮询抓帧源走 `capturerLock`，
///   流帧像素尺寸走 `streamPixelSizeLock`，会话状态 / 诊断计数只在 `workQueue` 上读写，
///   其余（窗口 / 预览图片 / 快照 / 自动滚动面板状态）只在主线程碰。
final class LongCaptureController: @unchecked Sendable {
    private let screen: NSScreen
    /// 屏幕 frame（主线程 init 时缓存：workQueue 兜底裁剪整屏流帧时不再跨线程读 NSScreen）
    private let screenFrame: CGRect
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
    /// 轮询抓帧源（缓存 SCContentFilter；每帧只抓选区）：主线程在 start()/finish() 写入 / 清空，
    /// 抓帧 Task（captureTick）读取 → `capturerLock` 保护
    private let capturerLock = NSLock()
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
    /// 选区内滚轮事件判出来的方向提示（主线程读写）：会话还没锁定方向时预览面板先显示它
    private var scrollDirectionHint: ScrollDirection?
    /// 选区内的全局滚轮监听：只读方向提示、不拦滚动；不需要辅助功能 / 输入监控授权
    private var scrollWheelMonitor: ScrollWheelDirectionMonitor?

    // MARK: 流式抓帧（SCStream 连续抓帧 + PTS 环 + 中间帧补拼；不可用时回退轮询）

    /// 流里的一帧（PTS + 像素缓冲；回调侧不拷像素）
    private typealias StreamFrame = StreamFrameRing<CVPixelBuffer>.Frame
    /// 是否启用流式抓帧（隐藏调试开关，默认开；关掉强制走轮询抓帧）
    private let streamEnabled: Bool
    /// 当前那条流的抓帧源（只在 `streamLock` 下读写；`finish()` 要能随时停流）
    private let streamLock = NSLock()
    private var streamCapturer: ScreenRegionStreamCapturer?
    /// 已经明确停过流（`finish()` / 回退）：之后不再起流、也不再回退
    private var streamStopRequested = false
    /// 已经回退到轮询抓帧了（流起不来 / 中途被系统停掉）：之后不再走流（只在主线程读写）
    private var didFallBackToPolling = false
    /// 流式抓帧的消费侧管线：PTS 环、指纹缓存、「上次已处理帧」状态、选帧 / 补拼决策、
    /// 流式诊断计数都在里面（`StreamFramePipeline`：纯逻辑可单测）。本会话的诊断计数也放在它身上
    /// （`streamPipeline.stats`，流式与轮询共用一份，只在 workQueue 上读写）。
    /// 在 `init` 里一次性建好（不是 `lazy`）：流回调线程和 `workQueue` 都会碰它，
    /// 惰性初始化在多线程下可能各自建一份
    private var streamPipeline: StreamFramePipeline<CVPixelBuffer>!
    /// 流帧尺寸（sourceRect 没生效时按选区裁，兜底口径同轮询抓帧）：由 `streamSourceReady` 在任意线程写入，
    /// workQueue 上消费；`streamPixelSizeLock` 保护跨线程读写
    private let streamPixelSizeLock = NSLock()
    private var streamPixelSize: CGSize?

    /// 每会话诊断计数（流式与轮询共用一份）：存在管线里，控制器照常按字段记
    /// （只在 workQueue 上读写，`finish()` 里异步取一次打汇总）
    private var stats: LongCaptureStats {
        get { streamPipeline.stats }
        set { streamPipeline.stats = newValue }
    }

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
    /// 光标是否已经停进选区中心（`parkCursor` 跑完才置 true）：`parkCursor` 挂在主线程 asyncAfter 上，
    /// 主线程忙的时候会被推迟 —— 第一拍 tick 先等它落地，别把「光标还在按钮上」误判成「鼠标移出选区」
    private let autoScrollParkLock = NSLock()
    private var autoScrollCursorParked = false

    /// 抓帧循环 / 窗口事件（主线程）之间共享的开关
    private let stateLock = NSLock()
    private var pausedFlag = false
    private var finishedFlag = false
    /// 正在导出画布（完成 / 贴图 / 保存面板）：只在主线程读写，挡住导出期间的重复触发
    private var isExporting = false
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
        /// 会话锁定的滚动轴上的位移比例（位移线数 / 帧长，0...1）：估滚动速度 → 算下一帧的采样间隔。
        /// 只有轮询路径的 `adaptPacer` 消费它（流式路径没有采样间隔可调，选帧门槛就是它的节奏控制），
        /// 流式帧带出来的值只进 `AutoScrollTrace` 遥测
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
        self.screenFrame = screen.frame
        self.selectionScreenRect = selectionScreenRect
        self.previousApp = previousApp
        self.naming = naming
        self.config = config
        self.session = LongCaptureSession(config: config)
        let autoScrollEnabled = AutoScrollFeature.isEnabled()
        self.autoScrollEnabled = autoScrollEnabled
        self.streamEnabled = LongCaptureStreamFeature.isEnabled()
        let previewRect = LongCapturePreviewLayout.rects(
            in: CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize(showsAutoScroll: autoScrollEnabled)),
            showsAutoScroll: autoScrollEnabled
        ).preview
        let backingScale = max(1, screen.backingScaleFactor)
        self.previewPixelWidth = max(1, Int((previewRect.width * backingScale).rounded()))
        self.previewViewportAspect = previewRect.width > 0 ? previewRect.height / previewRect.width : 1
        self.viewportPixelHeight = max(1, Int((selectionScreenRect.height * backingScale).rounded()))
        // 流式抓帧的管线（所有存储属性都就位后才能闭包捕 self，所以放在 init 最后一次性建好）
        self.streamPipeline = StreamFramePipeline<CVPixelBuffer>(
            // 选帧用的指纹轴向跟着会话锁定的方向走：垂直用行指纹，横向用列指纹。
            // 还没锁定时先用滚轮事件的方向提示：横向提示也能按列指纹挑帧，不必等帧配准先锁横向
            isHorizontal: { [weak self] in
                guard let self else { return false }
                return self.effectiveScrollDirection?.isHorizontal == true
            },
            // 指纹直接从 32BGRA 像素区算，不拷进内存
            signatures: { frame, horizontal in
                horizontal
                    ? StreamFrameImage.columnSignatures(frame.payload)
                    : StreamFrameImage.lineSignatures(frame.payload)
            },
            // 算位移比例的分母：滚动轴方向的帧长（行高 / 列宽）
            frameLines: { frame, horizontal in
                horizontal
                    ? CVPixelBufferGetWidth(frame.payload)
                    : CVPixelBufferGetHeight(frame.payload)
            },
            // 喂帧 = 画进 mmap 帧缓冲 + 共同核心（去重 / 配准 / 拼预览），提示由管线给
            feed: { [weak self] frame, hint in self?.feedStreamFrame(frame, hintNewLines: hint) },
            // 暂停 / 结束就停手（补拼途中不再喂帧）
            shouldStop: { [weak self] in
                guard let self else { return true }
                return self.isPaused || self.isFinished
            }
        )
    }

    func start() {
        presentOverlays()
        startScrollWheelMonitoring()
        // 贴图窗口照常入画（按窗口号白名单），浮窗（遮罩 + 预览面板）显式排除；两条抓帧路径共用这套名单
        let includingWindows = Set(PinManager.shared.windowNumbers)
        setCapturer(ScreenRegionCapturer(
            screen: screen,
            selection: selectionScreenRect,
            includingOwnWindowNumbers: includingWindows,
            excludingOwnWindowNumbers: overlayWindowNumbers
        ))
        restorePreviousApp()
        if streamEnabled {
            startStreamMonitoring(includingOwnWindowNumbers: includingWindows)
        } else {
            startMonitoring()
        }
        scheduleDebugAutoScrollIfRequested()
    }

    /// 调试用（遥测调参）：`TSHOT_AUTO_SCROLL_AUTOSTART=1` 长截图起来后自动开滚，
    /// `TSHOT_AUTO_SCROLL_SECONDS=20` 跑够秒数自己停。不设环境变量时什么都不做。
    private func scheduleDebugAutoScrollIfRequested() {
#if DEBUG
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
#endif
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
        guard NSApp.isActive else {
            previousApp.activate(options: [])
            return
        }
        // macOS 14+：`yieldActivation(to:)` 只是「允许对方激活」，**不会**真的把前台切过去
        // （文档原文：Calling this method will not deactivate the current app, nor will it activate
        // the other app）。只让出许可不请对方激活的话，tShot 仍是前台 App：
        // 自动滚动发出的合成滚轮事件到不了底下的 App（真实滚轮不受影响，所以手动滚正常）。
        // 所以先让出许可，再请对方主动激活（`activate(from:options:)` 是新 API；失败退回老的 activate）。
        NSApp.yieldActivation(to: previousApp)
        if !previousApp.activate(from: NSRunningApplication.current, options: []) {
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
        guard !isPaused, !isFinished, let capturer = currentCapturer() else { return CapturePacer.normal }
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

    // MARK: - 流式抓帧（SCStream 连续抓帧 → PTS 环 → 按位移挑帧 / 中间帧补拼）

    /// 起流：等浮窗上屏 → 建 `ScreenRegionStreamCapturer`（与轮询抓帧共用 filter / 排除口径）→ `startCapture`。
    /// 起流失败（权限 / 系统错误）→ 自动回退轮询抓帧，画布与会话状态不丢。
    private func startStreamMonitoring(includingOwnWindowNumbers: Set<CGWindowID>) {
        let overlayIDs = overlayWindowNumbers
        let excludingIDs = overlayWindowNumbers
        monitorTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.waitUntilOverlaysOnScreen(overlayIDs)
            if Task.isCancelled || self.isFinished { return }
            let source = ScreenRegionStreamCapturer(
                screen: self.screen,
                selection: self.selectionScreenRect,
                includingOwnWindowNumbers: includingOwnWindowNumbers,
                excludingOwnWindowNumbers: excludingIDs
            )
            self.setStreamCapturer(source)
            do {
                try await source.start(
                    onFrame: { [weak self] frame in
                        self?.handleStreamFrame(pts: frame.pts, pixelBuffer: frame.pixelBuffer)
                    },
                    onStop: { [weak self] reason in
                        // 中途被系统停掉（权限被收回 / 屏幕配置变化）：回主线程回退轮询
                        DispatchQueue.main.async { self?.fallbackToPolling(reason: reason) }
                    },
                    onReady: { [weak self] pixelSize in
                        // 选区像素尺寸在 `startCapture` 之前就到（不是等 `start` 返回）：
                        // 流一起来系统就可能立刻回调帧，等 start 返回再写就晚了 —— 那一帧会先被消费，
                        // 而 `sourceRect` 没生效时（拿回整屏）的兜底裁剪要靠这个尺寸才裁得出来
                        self?.streamSourceReady(pixelSize: pixelSize)
                    }
                )
            } catch {
                let reason = error.localizedDescription
                DispatchQueue.main.async { [weak self] in self?.fallbackToPolling(reason: reason) }
            }
        }
    }

    /// 流式抓帧不可用（起流失败 / 中途 `didStopWithError` / 首帧重建 filter 后仍起不来）：
    /// 回退到原有轮询抓帧路径。**画布与会话状态原样保留**（只换抓帧来源，已拼好的长图不受影响）。
    /// 只在主线程调。
    private func fallbackToPolling(reason: String) {
        guard !isFinished, !didFallBackToPolling, !isStreamingStopped else { return }
        didFallBackToPolling = true
        let stoppedSource = stopStreamSource()
        monitorTask?.cancel()
        monitorTask = nil
        longCaptureLogger.info("长截图流式抓帧不可用，回退轮询抓帧：\(reason, privacy: .private)")
        // 环里残留的是已停掉那条流的帧：丢掉（顺带清「上一帧 / 已处理 PTS」状态），别和轮询帧混在一起
        workQueue.async { [weak self] in
            guard let self else { return }
            self.discardStreamFrames()
            self.stats.fallbacks += 1
        }
        if let stoppedSource {
            // stop() 已同步置 stopped（迟到回调在锁内丢弃）；等系统侧停流真正完成再起轮询，
            // 避免旧 SCStream 与新的轮询抓帧短暂并行；等待期间会话结束就不再起轮询
            Task { @MainActor [weak self] in
                await stoppedSource.waitForStop()
                guard let self, !self.isFinished, self.didFallBackToPolling else { return }
                self.startMonitoring()
            }
        } else {
            startMonitoring()
        }
    }

    /// SCStream 回调（在流自己的串行队列上）：只把 `(PTS, 像素缓冲)` 记进有界 PTS 环 —— 不拷像素、不配准；
    /// 暂停 / 结束时直接丢弃。真正的挑帧与拼接在 `workQueue` 上按需做。
    private func handleStreamFrame(pts: CMTime, pixelBuffer: CVPixelBuffer) {
        guard !isPaused, !isFinished else { return }
        guard streamPipeline.enqueue(pts: pts, payload: pixelBuffer) else { return }
        workQueue.async { [weak self] in self?.drainStreamOnWorkQueue() }
    }

    /// 工作队列上：消费 PTS 环 —— 决策（按位移挑帧、拼不上时补拼中间帧、重试原帧、丢弃已处理帧）
    /// 全在 `StreamFramePipeline` 里，这里只负责循环到「没有够位移的帧」为止。
    /// 位移攒到约 1/8 帧高才拷像素（目标 1/4 帧高）；环里没有够位移的帧就返回（帧留着当补拼素材）。
    private func drainStreamOnWorkQueue() {
        while true {
            guard !isFinished, !isPaused else {
                discardStreamFrames()
                return
            }
            guard streamPipeline.consumeNextReadyFrame() else { return }
        }
    }

    /// 工作队列上：把一个流帧拷进复用的 mmap 帧缓冲 → 共同核心（去重 + 配准拼接）。
    /// - Parameter hintNewLines: 选帧时已算好的带符号位移（`StreamFramePipeline` 给的）：
    ///   直接当配准提示用，不再对同一帧重算一遍指纹位移；nil = 让 `stitchOnWorkQueue` 自己估
    ///   （中间帧补拼 / 重试 / 轮询路径）。
    private func feedStreamFrame(_ frame: StreamFrame, hintNewLines: Int?) -> LongCaptureSession.FrameResult? {
        guard !isPaused, !isFinished else { return nil }
        guard let buffer = acquireFrameBuffer(from: frame) else { return nil }
        let outcome = stitchOnWorkQueue(buffer, hintNewLines: hintNewLines)
        // 和轮询路径一样：只有真的拼出东西 / 报错才回主线程刷预览（.ignored 的空闲帧不打扰 UI）
        if !isPaused, !isFinished, let result = outcome.result, result != .ignored {
            DispatchQueue.main.async { [weak self] in self?.apply(outcome) }
        }
        return outcome.result
    }

    /// 把流帧画进一块复用的 mmap 帧缓冲（和轮询路径同一套轮换复用，不每帧 malloc）。
    /// `sourceRect` 没生效（拿回来的是整屏）时按选区裁一次，保证交给拼接的一定是选区画面。
    private func acquireFrameBuffer(from frame: StreamFrame) -> CanvasBuffer? {
        let width = CVPixelBufferGetWidth(frame.payload)
        let height = CVPixelBufferGetHeight(frame.payload)
        guard width > 0, height > 0 else { return nil }
        var targetWidth = width
        var targetHeight = height
        var crop: ((CGImage) -> CGImage?)?
        if let expected = currentStreamPixelSize(), Int(expected.width) != width || Int(expected.height) != height {
            targetWidth = Int(expected.width)
            targetHeight = Int(expected.height)
            let selection = self.selectionScreenRect
            let frame = self.screenFrame
            // 纯几何裁剪（与 ScreenCapturer.crop 同口径）：workQueue 上不碰 NSScreen
            crop = { image in
                guard let pixelRect = CaptureGeometry.pixelRect(
                    for: selection,
                    screenFrame: frame,
                    imageSize: CGSize(width: image.width, height: image.height)
                ) else { return nil }
                return image.cropping(to: pixelRect)
            }
        }
        let buffer = takeFrameBuffer(width: targetWidth, height: targetHeight)
        guard StreamFrameImage.draw(frame.payload, into: buffer, crop: crop) else { return nil }
        return buffer
    }

    /// 丢掉 PTS 环里的帧 + 流式抓帧的「上一帧」状态（暂停 / 恢复 / 结束 / 回退时用：
    /// 不能把暂停期间的旧帧拼进恢复后的画布）。只在 workQueue 上调。
    private func discardStreamFrames() {
        streamPipeline.reset()
    }

    /// 抓帧源给的选区像素尺寸到了（在 `startCapture` 之前、可能在任意线程回调）：
    /// 异步投到 workQueue 并走锁写，不阻塞回调线程；因为 onReady 在首帧回调之前触发，
    /// 同一串行队列 FIFO 保证任何流帧被处理前尺寸已经就位（否则兜底裁剪会落空）
    private func streamSourceReady(pixelSize: CGSize) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.streamPixelSizeLock.lock()
            self.streamPixelSize = pixelSize
            self.streamPixelSizeLock.unlock()
        }
    }

    private func currentStreamPixelSize() -> CGSize? {
        streamPixelSizeLock.lock()
        defer { streamPixelSizeLock.unlock() }
        return streamPixelSize
    }

    /// 写入 / 清空轮询抓帧源（主线程调；读取走 `currentCapturer()`）
    private func setCapturer(_ source: ScreenRegionCapturer?) {
        capturerLock.lock()
        capturer = source
        capturerLock.unlock()
    }

    /// 抓帧 Task 取当前轮询抓帧源（锁内取强引用；之后本次抓帧用局部引用）
    private func currentCapturer() -> ScreenRegionCapturer? {
        capturerLock.lock()
        defer { capturerLock.unlock() }
        return capturer
    }

    private func setStreamCapturer(_ source: ScreenRegionStreamCapturer) {
        streamLock.lock()
        let finished = isFinished
        if finished {
            streamLock.unlock()
            source.stop()   // 起流期间会话已经结束：别把流留在系统里
            return
        }
        streamCapturer = source
        streamLock.unlock()
    }

    /// 停流并放掉抓帧源（结束 / 回退时调；幂等）。`stop()` 之后不会再有帧回调；返回被停掉的源供需要等待的一方使用
    @discardableResult
    private func stopStreamSource() -> ScreenRegionStreamCapturer? {
        streamLock.lock()
        let source = streamCapturer
        streamCapturer = nil
        streamStopRequested = true
        streamLock.unlock()
        source?.stop()
        return source
    }

    /// 是否已经明确停过流（`finish()` / 回退之后不再起流、也不再回退）
    private var isStreamingStopped: Bool {
        streamLock.lock()
        defer { streamLock.unlock() }
        return streamStopRequested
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

    /// 清掉「帧状态」：待配准的轮询帧队列、流式管线的环与已处理 PTS、上一帧缓冲与指纹、
    /// 上一帧抓帧时刻、预览缩略图。暂停（保存面板）、恢复、结束三处都要把同一批字段清干净，
    /// 集中在这里免得以后加字段时漏掉一处。**画布（`session`）不在其中** —— 取消保存后还要接着往上拼。
    /// - Parameter clearingPreview: 是否顺手放掉预览缩略图（`previewCache`）。暂停 / 结束时放掉，
    ///   保存面板可能开很久，先把这块内存还回去；恢复时不放 —— 恢复后的第一帧万一拼不上，
    ///   快照会因为拿不到缩略图而让预览面板退回「等待画面…」，把已拼好的长图从界面上抹掉。
    /// 只在 workQueue 上（或 `workQueue.async` 里）调。
    private func resetFrameState(clearingPreview: Bool) {
        discardQueuedFrames()
        streamPipeline.reset()   // 环 + 已处理 PTS + 上次处理帧的指纹 / 缓存
        lastSeenFrame = nil
        frameScratch = nil
        lastSeenHash = nil
        lastProcessedCaptureDate = nil
        if clearingPreview { previewCache = nil }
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
            // 轮询帧单独记：它不参与流式的 `skipped = 收帧 - 选中`（轮询没有「选帧」这一步，
            // 记进 `received` 会把每一帧轮询帧都算成被跳过）
            stats.polled += 1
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
    /// 最后把「画布快照」当结果带回主线程。轮询抓帧的入口（流式抓帧走 `stitchOnWorkQueue`）
    private func processOnWorkQueue(_ image: CGImage) -> FrameOutcome {
        let skipped = FrameOutcome(result: nil, snapshot: CanvasSnapshot())
        guard !isPaused, !isFinished else { return skipped }
        guard let buffer = acquireFrameBuffer(from: image) else { return skipped }
        return stitchOnWorkQueue(buffer)
    }

    /// 去重 + 配准拼接的共同核心（轮询抓帧与流式抓帧共用，判定语义完全一致）：
    /// 这一帧已经画进 mmap 帧缓冲，这里做「和上一帧一样 / dHash 近似静止」的低成本去重，
    /// 过了就交给 `LongCaptureSession` 正常配准 / 校验，并更新预览缓存与诊断计数
    /// - Parameter hintNewLines: 流式抓帧选帧时已经算好的带符号帧间位移（正 = 向下 / 向右）：
    ///   直接当配准提示用（同一帧不必再算一遍指纹位移）；nil = 这里自己估（轮询路径、中间帧补拼、重试）
    private func stitchOnWorkQueue(_ buffer: CanvasBuffer, hintNewLines: Int? = nil) -> FrameOutcome {
        let skipped = FrameOutcome(result: nil, snapshot: CanvasSnapshot())
        guard !isPaused, !isFinished else { return skipped }
        stats.processed += 1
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
            let result = LongCaptureSession.FrameResult.ignored
            stats.record(result)
            return FrameOutcome(result: result, snapshot: makeSnapshot())
        }
        // 「快速对比图片变化」（便宜，不算配准）：估滚动速度 → 算采样间隔 + 给配准一个搜索窗口提示
        // （带符号：垂直正 = 向下滚，横向正 = 向右滚）。指纹轴向跟着会话锁定的方向走 ——
        // 横向滚动的两帧在行指纹上几乎没有位移，拿行指纹算出来的是噪声
        var shiftFraction: Double?
        var shiftHint: Int? = hintNewLines
        let horizontal = effectiveScrollDirection?.isHorizontal == true
        if let shift = shiftHint ?? estimatedShift(from: lastSeenFrame, to: view, horizontal: horizontal) {
            let frameLines = horizontal ? buffer.width : buffer.height
            if shift != 0, frameLines > 0 {
                shiftFraction = Double(abs(shift)) / Double(frameLines)
                shiftHint = shift
            } else {
                shiftHint = nil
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
        // 失败不逐帧打日志（流式 60fps 下会刷屏）：会话结束时统一打一条汇总（见 `finish()`）
        stats.record(result)
        if AutoScrollTrace.shared.isEnabled {
            var frameTrace: [String: Any] = [
                "canvasH": session.canvas?.height ?? -1,
                "canvasW": session.canvas?.width ?? -1,
                "failures": session.consecutiveFailures,
                "alignRisk": session.hasAlignmentRisk,
                "atLimit": session.isAtLimit,
                // hint / shiftFrac 都在会话锁定的滚动轴上（垂直：正 = 向下；横向：正 = 向右）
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

    /// 帧间位移的快速估计（带符号：垂直正 = 向下滚，横向正 = 向右滚）：轴向跟着会话锁定的方向选
    /// 行指纹 / 列指纹。只用来缩小配准搜索窗口、估轮询采样速度 —— 拼不拼得上仍由 `ScrollStitch` 复核。
    /// - Returns: nil = 没有上一帧可比 / 估不出（内容变化太大、尺寸变了）
    private func estimatedShift(from previous: CanvasBuffer?, to current: CanvasView,
                                horizontal: Bool) -> Int? {
        guard let previous else { return nil }
        return FrameChangeProbe.estimateShift(previous: previous.view, current: current,
                                             horizontal: horizontal)
    }

    /// 取一块可用的 mmap 帧缓冲：优先复用上一轮退下来的 scratch（同尺寸），没有就新建
    private func takeFrameBuffer(width: Int, height: Int) -> CanvasBuffer {
        let scratch = frameScratch
        frameScratch = nil
        if let scratch, scratch.width == width, scratch.maxRows == height { return scratch }
        return CanvasBuffer(width: width, maxRows: height)
    }

    /// 取一块帧缓冲并把新帧画进去（轮询抓帧：`CGImage` 入口）
    private func acquireFrameBuffer(from image: CGImage) -> CanvasBuffer? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let buffer = takeFrameBuffer(width: width, height: height)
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
            // 会话帧配准锁定的方向优先；还没锁定时先显示滚轮事件判出来的提示方向（不再干等「检测中」）
            direction: snapshot.direction ?? scrollDirectionHint,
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
            // 自动滚动只往下滚：方向是已知的，直接让会话锁定「向下」，
            // 不再在四个候选方向里逐个试（既慢，也可能被重复内容误锁成向上 / 横向）
            workQueue.async { [weak self] in _ = self?.session.lockDirectionDown() }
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
                "noProgressStopAfterMs": policy.noProgressStopAfter * 1000
            ])
            setAutoScrollCursorParked(false)
            // 鼠标点击事件（mouseDown/mouseUp）收尾后再把光标停进选区，避免 mouseUp 落到别的窗口
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, self.autoScrollActive, !self.isFinished else { return }
                poster.parkCursor()
                self.setAutoScrollCursorParked(true)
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
                                           feedback: currentAutoScrollFeedback(),
                                           isCursorParked: isAutoScrollCursorParked)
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
                "noProgressElapsedMs": ticker.plan.noProgressElapsed * 1000,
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

    private var isAutoScrollCursorParked: Bool {
        autoScrollParkLock.lock()
        defer { autoScrollParkLock.unlock() }
        return autoScrollCursorParked
    }

    private func setAutoScrollCursorParked(_ value: Bool) {
        autoScrollParkLock.lock()
        autoScrollCursorParked = value
        autoScrollParkLock.unlock()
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

    // MARK: - 选区内滚轮方向提示（只读滚轮、不拦滚动；不需要任何授权）

    /// 会话当前的滚动轴方向：帧配准锁定的优先，还没锁定时用滚轮事件提示。
    /// 只在 workQueue 上读（`streamPipeline` 选指纹轴向 / `stitchOnWorkQueue` 估位移用）
    private var effectiveScrollDirection: ScrollDirection? {
        session.direction ?? session.directionHint
    }

    /// 起「选区内滚轮监听」：用户在选区里一滚就给方向提示（面板立刻显示方向、会话把它排候选最前）。
    /// 只是提示：拖滚动条 / 键盘翻页没有滚轮事件，仍由帧配准识别方向；监听不可用也不影响原有流程。
    private func startScrollWheelMonitoring() {
        let monitor = ScrollWheelDirectionMonitor(
            selectionRect: selectionEventRect(),
            isActive: { [weak self] in
                guard let self else { return false }
                return !self.isPaused && !self.isFinished
            },
            onDirection: { [weak self] direction in
                self?.applyScrollDirectionHint(direction)
            }
        )
        monitor.start()
        scrollWheelMonitor = monitor
    }

    /// 选区内滚出方向了（主线程）：立刻更新面板方向，并把提示交给会话排候选顺序。
    /// 只改提示不锁方向：真正锁方向 / 拼画布仍由 workQueue 上的帧配准决定（提示不准 / 收不到事件都有兜底）
    private func applyScrollDirectionHint(_ direction: ScrollDirection) {
        guard !isFinished, !isPaused else { return }
        scrollDirectionHint = direction
        workQueue.async { [weak self] in
            self?.session.hintDirection(direction)
        }
        refreshPreview()
    }

    /// 取当前画布图片（导出用）：异步投到 workQueue 生成，主线程不再 `workQueue.sync` 等配准队列。
    /// CanvasBuffer.makeCGImage 是写时复制快照（provider 持有画布存储），之后会话 reset / 继续拼接都安全可读。
    private func fetchCanvasImage() async -> CGImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            workQueue.async { [weak self] in
                continuation.resume(returning: self?.session.makeOutputCGImage())
            }
        }
    }


    // MARK: - 出口（和普通截图同一套口径：剪贴板 / NSSavePanel / 取消）

    /// 「完成」：长图写剪贴板（PNG + TIFF），同普通截图的 ✓ / 回车。
    /// 顺序：先完成异步编码并写入剪贴板，成功后才结束会话并存暂存；
    /// 编码失败时不 finish（保留浮窗 / 画布），清掉导出标记并弹错，用户可重试，不丢未保存长图。
    private func complete() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }
            do {
                let png = try await ScreenshotOutput.copyToPasteboardAsync(image)
                // 编码期间用户可能已取消：剪贴板已写入，但不再存暂存 / 触发结束回调
                guard !self.isFinished else { return }
                longCaptureLogger.info("长图已复制到剪贴板: \(image.width)×\(image.height)")
                self.finish()
                await self.addToShelf(image: image, pngData: png)
            } catch {
                self.isExporting = false
                guard !self.isFinished else { return }
                self.showError(error)
            }
        }
    }

    /// 「贴图」：把当前长图贴到屏幕上（原地贴出，按屏幕缩放比换算点尺寸），然后结束长截图模式。
    /// 顺序：先贴图、成功后再 finish；贴图失败时保留会话并提示，不丢未保存长图。
    private func pinToScreen() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }
            let scale = self.screen.backingScaleFactor > 0 ? self.screen.backingScaleFactor : 2
            let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            guard PinManager.shared.pin(image: image, pointSize: pointSize) != nil else {
                self.isExporting = false
                self.showError(LongCaptureExportError.pinFailed)
                return
            }
            self.finish()
            longCaptureLogger.info("长图已贴图: \(image.width)×\(image.height)")
        }
    }

    /// 「保存…」：同普通截图的保存（NSSavePanel → PNG）；取消则恢复预览、继续拼接
    private func promptSave() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }

            // 保存面板开着时不能再往底层 App 发滚动事件
            self.stopAutoScroll(reason: .userRequested)
            self.isPaused = true
            self.overlayWindow?.orderOut(nil)
            self.previewPanel?.orderOut(nil)
            // 保存面板可能开着很久：暂停期间先放掉「上一帧」和预览缩略图（画布要留着，取消后还得继续拼）
            self.workQueue.async { [weak self] in
                // 暂停前还没配准的帧、流式环里的帧一并丢掉（暂停期间的帧不许拼进恢复后的画布）
                self?.resetFrameState(clearingPreview: true)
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
                                                                         context: self.naming)
            panel.allowedContentTypes = [preferences.imageFormat.contentType]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)

            if panel.runModal() == .OK, let url = panel.url {
                do {
                    // 整图编码 / 写盘挪后台：保存面板关掉后主线程仍能响应，失败再回主线程恢复预览 / 弹错
                    try await CaptureOutputWork.writeImage(image, to: url,
                                                           format: preferences.imageFormat,
                                                           quality: preferences.imageQuality)
                    longCaptureLogger.info("长图已保存到: \(url.path, privacy: .private)（\(image.width)×\(image.height)）")
                    await self.addToShelf(image: image)
                    self.finish()
                } catch {
                    self.resumeAfterSavePanel()
                    self.showError(error)
                }
            } else {
                self.resumeAfterSavePanel()
            }
            self.isExporting = false
        }
    }

    /// 长图完成 / 保存成功 → 存入截图暂存（点尺寸按屏幕缩放比换算）；
    /// 同时挂一份无标注可编辑文档（长图本身即源图，不额外占盘），历史里可补标注 / 重新裁剪
    /// - Parameter pngData: 已经编码好的 PNG（复制到剪贴板时顺手复用，长图重编码很贵）
    @MainActor
    private func addToShelf(image: CGImage, pngData: Data? = nil) async {
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let naming = self.naming
        let pixelWidth = image.width
        let pixelHeight = image.height
        // 暂存 PNG 编码（无 pngData 时）+ 写盘 + 索引更新走后台串行队列，不阻塞主线程
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            CaptureOutputWork.shelfQueue.async {
                let store = ShelfStore()
                let saved: ShelfEntry?
                if let pngData {
                    saved = store.add(pngData: pngData, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                      pointSize: pointSize, naming: naming)
                } else {
                    saved = store.add(image: image, pointSize: pointSize, naming: naming)
                }
                guard let saved else {
                    continuation.resume()
                    return
                }
                let draft = CaptureDocumentDraft(canvasSize: pointSize,
                                                 selection: CGRect(origin: .zero, size: pointSize),
                                                 annotations: [], transform: .identity)
                _ = store.attachDocument(draft, sourceImageData: nil, sourcePixelSize: nil, to: saved.id)
                continuation.resume()
            }
        }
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
            // 暂停期间抓到的残留帧不留到恢复后；流式环里的陈旧帧 + 「上一帧 / 已处理 PTS」状态一并清掉
            // （预览缩略图留着，否则恢复后第一帧拼不上会把预览面板清成「等待画面…」）。
            // 异步投到 workQueue，不阻塞主线程；清完再取消暂停，避免恢复帧抢在清理前被配准
            self.workQueue.async { [self] in
                guard !self.isFinished else { return }
                self.resetFrameState(clearingPreview: false)
                self.isPaused = false
            }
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
        // 滚轮监听和方向提示随会话结束一起收掉
        scrollWheelMonitor?.stop()
        scrollWheelMonitor = nil
        scrollDirectionHint = nil
        monitorTask?.cancel()
        monitorTask = nil
        // 流式抓帧只在会话期间存活：结束 / 取消立刻停流（`stop()` 之后不会再有帧回调）
        stopStreamSource()
        // 与截图遮罩一致：close() + 断开 contentView，立刻释放视图 / 快照引用（不等 AppKit 回收窗口）
        overlayWindow?.close()
        overlayWindow?.contentView = nil
        overlayWindow = nil
        previewPanel?.close()
        previewPanel?.contentView = nil
        previewPanel = nil
        // 主动清掉大缓冲（画布 / 上一帧 / 预览）：长截图结束内存立刻回落，不等 ARC / 分配器慢慢回收。
        // 清理异步投到 workQueue，主线程不等（finish 只在主线程调，主线程先置状态 / 撤窗 / 停流）；
        // 闭包强持有 self，避免 onFinish 清掉外部引用后清理被跳过。
        setCapturer(nil)
        snapshot = CanvasSnapshot()
        workQueue.async { [self] in
            self.resetFrameState(clearingPreview: true)
            self.session = LongCaptureSession(config: self.config)
            // 诊断：每会话只在结束打一条汇总（收帧 / 处理 / 拼入 / 失败分类 / 中间帧补回），不逐帧刷屏
            let summary = self.stats
            self.stats = LongCaptureStats()
            if summary.received > 0 || summary.polled > 0 || summary.processed > 0 {
                longCaptureLogger.info("\(summary.summary, privacy: .public)")
            }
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

    /// 长截图出口错误（贴图）
    private enum LongCaptureExportError: LocalizedError {
        case pinFailed

        var errorDescription: String? {
            switch self {
            case .pinFailed:
                return L10n.t("无法把长图贴到屏幕上，请重试或改用保存。",
                              "Could not pin the long screenshot — try again or use Save.")
            }
        }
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
