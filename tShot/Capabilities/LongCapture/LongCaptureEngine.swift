import Cocoa
import CoreMedia
import CoreVideo
import os

private let longCaptureEngineLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图的采集拼接引擎（不带任何界面）：抓帧 → 去重 → 配准拼接 → 画布 / 预览更新。
///
/// 在长截图 helper 子进程里跑（`LongCaptureHelper`）；主进程只留选区边框遮罩、左侧预览面板、
/// 滚轮监听和导出（剪贴板 / 贴图 / 保存面板）。这样 SCStream 帧环（`CVPixelBuffer`）、mmap 帧缓冲、
/// 画布 `CanvasBuffer`、重配准中间缓冲这些内存大头都算在 helper 头上，会话结束 helper 退出即全部归还系统。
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
///    引擎只做收帧转交、把像素画进 mmap 帧缓冲、刷预览、回退轮询的生命周期。
/// 2. **轮询（回退 / 调试开关关掉时）**：`ScreenRegionCapturer` 按 `CapturePacer` 的自适应间隔
///    （33–120ms）逐帧 `SCScreenshotManager` 抓图，投进有界帧队列（背压、不丢帧）。
///
/// 线程分工（抓帧要快，主线程不能卡；抓帧与配准解耦，不让配准时间串进采样间隔）：
/// - 流回调（`sampleQueue`）/ `monitorTask`（非主线程）：只管收帧、进环 / 进队，**不等配准**；
/// - `workQueue`（串行）：挑帧 → 拷像素 / 转 PixelBuffer → 去重 → 配准拼接（纯 CPU，几毫秒到几十毫秒），
///   并按每帧结果更新轮询节奏；
/// - 调用方（helper 的 stdout 写出 / 主进程 UI）：只收 `onSnapshot` 快照（缩略预览 + 小字段），不碰像素。
/// - 注意：`@unchecked Sendable` 是「有纪律的跨线程访问」的声明 —— 抓帧开关走 `stateLock`，
///   抓帧节奏走 `pacerLock`，帧队列走 `frameQueueLock`，PTS 环由 `StreamFramePipeline` 内部加锁
///   （回调线程入环、`workQueue` 消费），流式抓帧源走 `streamLock`，轮询抓帧源走 `capturerLock`，
///   流帧像素尺寸走 `streamPixelSizeLock`，画布快照状态在 `workQueue` 上读写（`onSnapshot` 也在 `workQueue`
///   上回调，调用方自己切到需要的线程）。
final class LongCaptureEngine: @unchecked Sendable {
    /// 一次快照（只带缩略预览图 + 尺寸 + 状态，不带整幅画布）
    struct Snapshot {
        var preview: CGImage? = nil
        var pixelWidth = 0
        var pixelHeight = 0
        var direction: ScrollDirection? = nil
        var isAtLimit = false
        var consecutiveFailures = 0
        var hasAlignmentRisk = false
        var version = 0
        /// 最近的抓帧错误文案；拼入新内容后清掉
        var captureError: String? = nil
    }

    /// 启动配置（主进程通过 `start` 命令传进来的那一份）
    struct Configuration {
        let screen: NSScreen
        let selectionScreenRect: CGRect
        let includingOwnWindowNumbers: Set<CGWindowID>
        let excludingOwnWindowNumbers: Set<CGWindowID>
        let streamEnabled: Bool
        let previewPixelWidth: Int
        let previewViewportAspect: CGFloat
        let config: StitchConfig
    }

    /// 快照回调：**在 `workQueue` 上回调**（不是主线程）；调用方自己切线程 / 串行化。
    /// 只在「拼入新内容 / 抓帧出错」时回调（和旧控制器一样：.ignored 的空闲帧不打扰 UI）。
    var onSnapshot: ((Snapshot) -> Void)?

    private let screen: NSScreen
    /// 屏幕 frame（init 时缓存：workQueue 兜底裁剪整屏流帧时不再跨线程读 NSScreen）
    private let screenFrame: CGRect
    /// 选区（全局屏幕坐标，点）
    private let selectionScreenRect: CGRect
    private let config: StitchConfig

    /// 会话状态（只在 workQueue 上读写）
    private var session: LongCaptureSession

    /// 轮询抓帧源（缓存 SCContentFilter；每帧只抓选区）：主线程在 start()/stop() 写入 / 清空，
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
    private var frameQueue = BoundedFrameQueue<CapturedFrame>(capacity: LongCaptureEngine.frameQueueCapacity)
    /// 抓帧节奏的锁：workQueue 按每帧结果更新 `pacer`，抓帧循环读 `pacer.interval` 决定下一拍睡多久
    private let pacerLock = NSLock()
    private var pacer = CapturePacer()
    /// 上一帧被 workQueue 取出的抓帧时刻（只在 workQueue 上读写）：算位移速度的 elapsed 用
    private var lastProcessedCaptureDate: Date?
    /// 画布版本号：每拼进一帧 +1，用来避免同一张画布反复生成 CGImage
    private var canvasVersion = 0
    /// 预览用缩小版 CGImage 缓存（只在 workQueue 读写；画布变了才重新生成）
    private var previewCache: CGImage?
    /// 最近一次抓帧错误文案（只在 workQueue 上读写；成功拼入新内容时清掉）
    private var captureErrorText: String?

    // MARK: 流式抓帧（SCStream 连续抓帧 + PTS 环 + 中间帧补拼；不可用时回退轮询）

    /// 流里的一帧（PTS + 像素缓冲；回调侧不拷像素）
    private typealias StreamFrame = StreamFrameRing<CVPixelBuffer>.Frame
    /// 是否启用流式抓帧（由主进程按 `LongCaptureStreamFeature` 决定后传进来）
    private let streamEnabled: Bool
    /// 当前那条流的抓帧源（只在 `streamLock` 下读写；`stop()` 要能随时停流）
    private let streamLock = NSLock()
    private var streamCapturer: ScreenRegionStreamCapturer?
    /// 已经明确停过流（`stop()` / 回退）：之后不再起流、也不再回退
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
    /// （只在 workQueue 上读写，`stop()` 里异步取一次打汇总）
    private var stats: LongCaptureStats {
        get { streamPipeline.stats }
        set { streamPipeline.stats = newValue }
    }

    /// 抓帧循环 / 主线程（pause / resume / stop）之间共享的开关
    private let stateLock = NSLock()
    private var pausedFlag = false
    private var finishedFlag = false
    /// 抓帧 / 拼接的串行工作队列
    private let workQueue = DispatchQueue(label: "tShot.longcapture.work", qos: .userInitiated)
    /// 预览缩略图输出尺寸：面板视口宽 × 屏幕缩放（像素）与视口高宽比（init 时由主进程算好传进来）
    private let previewPixelWidth: Int
    private let previewViewportAspect: CGFloat
    /// 照常入画的自家贴图窗口号 / 必须排除的自家浮窗号（两条抓帧路径共用这一份）
    private let includingOwnWindowNumbers: Set<CGWindowID>
    private let excludingOwnWindowNumbers: Set<CGWindowID>
    private var monitorTask: Task<Void, Never>?

    /// 有界帧队列里的一帧：抓到的选区画面 + 抓帧时刻（配准时算速度和 elapsed 用）
    private struct CapturedFrame {
        let image: CGImage
        let capturedAt: Date
    }

    /// 一次抓帧的结果
    private struct FrameOutcome {
        /// 这一帧交给会话的结果；nil = 没抓到新画面（和自己上一帧一样 / 已暂停 / 结束了）
        var result: LongCaptureSession.FrameResult?
        /// 会话锁定的滚动轴上的位移比例（位移线数 / 帧长，0...1）：估滚动速度 → 算下一帧的采样间隔。
        /// 只有轮询路径的 `adaptPacer` 消费它（流式路径没有采样间隔可调，选帧门槛就是它的节奏控制）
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

    init(configuration: Configuration) {
        let config = configuration.config
        self.screen = configuration.screen
        self.screenFrame = configuration.screen.frame
        self.selectionScreenRect = configuration.selectionScreenRect
        self.config = config
        self.session = LongCaptureSession(config: config)
        self.streamEnabled = configuration.streamEnabled
        self.previewPixelWidth = max(1, configuration.previewPixelWidth)
        self.previewViewportAspect = configuration.previewViewportAspect > 0 ? configuration.previewViewportAspect : 1
        self.includingOwnWindowNumbers = configuration.includingOwnWindowNumbers
        self.excludingOwnWindowNumbers = configuration.excludingOwnWindowNumbers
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

    /// 主进程那边已经把浮窗等上屏了（`start` 命令就是在等完之后才发过来的），这里直接起抓帧
    func start() {
        setCapturer(ScreenRegionCapturer(
            screen: screen,
            selection: selectionScreenRect,
            includingOwnWindowNumbers: includingOwnWindowNumbers,
            excludingOwnWindowNumbers: excludingOwnWindowNumbers
        ))
        if streamEnabled {
            startStreamMonitoring()
        } else {
            startMonitoring()
        }
    }

    // MARK: - 画面监测循环

    private func startMonitoring() {
        // 抓帧循环跑在（非主线程的）并发执行器上：只管抓屏 + 投进有界队列，配准在 workQueue 上并行追，
        // 主线程只负责刷预览，所以滚动页面不会卡。
        monitorTask = Task { [weak self] in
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
                reportCaptureError(message)
            }
            return adaptPacer(to: .failed(.lowConfidence(bestCost: .infinity)))
        }
    }

    // MARK: - 流式抓帧（SCStream 连续抓帧 → PTS 环 → 按位移挑帧 / 中间帧补拼）

    /// 起流：建 `ScreenRegionStreamCapturer`（与轮询抓帧共用 filter / 排除口径）→ `startCapture`。
    /// 起流失败（权限 / 系统错误）→ 自动回退轮询抓帧，画布与会话状态不丢。
    private func startStreamMonitoring() {
        let includingIDs = includingOwnWindowNumbers
        let excludingIDs = excludingOwnWindowNumbers
        monitorTask = Task { [weak self] in
            guard let self else { return }
            if Task.isCancelled || self.isFinished { return }
            let source = ScreenRegionStreamCapturer(
                screen: self.screen,
                selection: self.selectionScreenRect,
                includingOwnWindowNumbers: includingIDs,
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
    /// 只在主线程调（helper 里主线程只处理 stdin 命令 / 回调切回主线程，没有别的 UI）。
    private func fallbackToPolling(reason: String) {
        guard !isFinished, !didFallBackToPolling, !isStreamingStopped else { return }
        didFallBackToPolling = true
        let stoppedSource = stopStreamSource()
        monitorTask?.cancel()
        monitorTask = nil
        longCaptureEngineLogger.info("长截图流式抓帧不可用，回退轮询抓帧：\(reason, privacy: .private)")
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
        // 和轮询路径一样：只有真的拼出东西 / 报错才回调刷预览（.ignored 的空闲帧不打扰 UI）
        apply(outcome)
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
        // 帧缓冲沿用流帧的 RGB 色彩空间（P3 屏幕保持 P3）；帧没带色彩信息 → DeviceRGB（旧行为）
        let buffer = takeFrameBuffer(width: targetWidth, height: targetHeight,
                                     colorSpace: PixelColorSpace.output(for: frame.payload))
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

    /// 是否已经明确停过流（`stop()` / 回退之后不再起流、也不再回退）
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
    ///   快照会因为没有缩略图而让预览面板退回「等待画面…」，把已拼好的长图从界面上抹掉。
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

    /// 工作队列上：把有界队列里的帧按序取出来配准拼接，并按每帧结果更新抓帧节奏、把快照送回调用方。
    /// 抓帧循环不等它（解耦），它也不等抓帧循环（队列空就直接返回）。
    private func drainFramesOnWorkQueue() {
        while !isPaused, !isFinished, let frame = dequeueFrame() {
            // 轮询帧单独记：它不参与流式的 `skipped = 收帧 - 选中`（轮询没有「选帧」这一步，
            // 记进 `received` 会把每一帧轮询帧都算成被跳过）
            stats.polled += 1
            let outcome = processOnWorkQueue(frame.image)
            adaptPacer(from: outcome, capturedAt: frame.capturedAt)
            // 和原来一样：只有真的拼出东西 / 报错才回调刷预览（.ignored 的空闲帧不打扰 UI）
            apply(outcome)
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
    /// 最后返回结果。轮询抓帧的入口（流式抓帧走 `stitchOnWorkQueue`）
    private func processOnWorkQueue(_ image: CGImage) -> FrameOutcome {
        let skipped = FrameOutcome(result: nil)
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
        let skipped = FrameOutcome(result: nil)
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
            return FrameOutcome(result: result)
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
        // 失败不逐帧打日志（流式 60fps 下会刷屏）：会话结束时统一打一条汇总（见 `stop()`）
        stats.record(result)
        return FrameOutcome(result: result, shiftFraction: shiftFraction)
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

    /// 取一块可用的 mmap 帧缓冲：优先复用上一轮退下来的 scratch（同尺寸且同色彩空间），没有就新建
    private func takeFrameBuffer(width: Int, height: Int, colorSpace: CGColorSpace) -> CanvasBuffer {
        let scratch = frameScratch
        frameScratch = nil
        if let scratch, scratch.width == width, scratch.maxRows == height,
           scratch.colorSpace == colorSpace { return scratch }
        return CanvasBuffer(width: width, maxRows: height, colorSpace: colorSpace)
    }

    /// 取一块帧缓冲并把新帧画进去（轮询抓帧：`CGImage` 入口）
    private func acquireFrameBuffer(from image: CGImage) -> CanvasBuffer? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        // 帧缓冲沿用抓屏图的 RGB 色彩空间（P3 屏幕保持 P3），`replace(with:)` 用同一色域画进去不做转换
        let buffer = takeFrameBuffer(width: width, height: height,
                                     colorSpace: PixelColorSpace.output(for: image))
        guard buffer.replace(with: image) else { return nil }
        return buffer
    }

    /// 上一帧缓冲退下来后留作下一个 scratch（尺寸与色彩空间都一致才复用，否则丢掉让 allocator 回收映射）
    private func reuseAsScratch(_ previous: CanvasBuffer?, matching current: CanvasBuffer) {
        if let previous, previous.width == current.width, previous.maxRows == current.maxRows,
           previous.colorSpace == current.colorSpace {
            frameScratch = previous
        } else {
            frameScratch = nil
        }
    }

    /// 工作队列上：按当前会话状态做一个预览快照（只带缩略预览图 + 尺寸，不带画布像素）并回调
    private func emitSnapshot() {
        guard let onSnapshot else { return }
        onSnapshot(Snapshot(preview: previewCache,
                            pixelWidth: session.outputPixelWidth,
                            pixelHeight: session.outputPixelHeight,
                            direction: session.direction,
                            isAtLimit: session.isAtLimit,
                            consecutiveFailures: session.consecutiveFailures,
                            hasAlignmentRisk: session.hasAlignmentRisk,
                            version: canvasVersion,
                            captureError: captureErrorText))
    }

    /// 工作队列上：按这一帧的抓帧结果刷新快照（旧控制器 `apply` 的对应物）
    private func apply(_ outcome: FrameOutcome) {
        guard !isFinished, let result = outcome.result, result != .ignored else { return }
        if captureErrorText != nil { captureErrorText = nil }
        emitSnapshot()
    }

    /// 抓帧出错（任意线程调）→ 投到 workQueue 记下文案并回调快照
    private func reportCaptureError(_ message: String) {
        workQueue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.captureErrorText = message
            self.emitSnapshot()
        }
    }

    // MARK: - 滚轮方向提示（只改候选顺序，不锁方向）

    /// 会话当前的滚动轴方向：帧配准锁定的优先，还没锁定时用滚轮事件提示。
    /// 只在 workQueue 上读（`streamPipeline` 选指纹轴向 / `stitchOnWorkQueue` 估位移用）
    private var effectiveScrollDirection: ScrollDirection? {
        session.direction ?? session.directionHint
    }

    /// 主进程那边滚轮监听到了方向提示：立刻交给会话排在候选最前（不锁方向；提示错了也能锁对）
    func hintDirection(_ direction: ScrollDirection) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.session.hintDirection(direction)
        }
    }

    // MARK: - 暂停 / 恢复 / 导出 / 结束

    /// 暂停（保存面板打开期间）：先置暂停挡住新帧，再清帧状态（不清画布）
    func pause(clearingPreview: Bool) {
        isPaused = true
        workQueue.async { [weak self] in
            self?.resetFrameState(clearingPreview: clearingPreview)
        }
    }

    /// 恢复（主进程已等浮窗重新上屏）：清掉暂停期间的残留帧再放开抓帧；预览缩略图留着
    func resume() {
        workQueue.async { [weak self] in
            guard let self, !self.isFinished else { return }
            self.resetFrameState(clearingPreview: false)
            self.isPaused = false
        }
    }

    /// 导出当前画布（异步投到 workQueue 生成，调用方不再 `workQueue.sync` 等配准队列）。
    /// `CanvasBuffer.makeCGImage` 是写时复制快照（provider 持有画布存储），之后会话 reset / 继续拼接都安全可读。
    func exportCanvasImage() async -> CGImage? {
        guard !isFinished else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            workQueue.async { [weak self] in
                guard let self, !self.isFinished else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: self.session.makeOutputCGImage())
            }
        }
    }

    /// 结束会话：停流 / 停轮询 / 撤掉大缓冲、打一条诊断汇总。幂等；可重复调。
    func stop() {
        guard !isFinished else { return }
        isFinished = true
        monitorTask?.cancel()
        monitorTask = nil
        // 流式抓帧只在会话期间存活：结束 / 取消立刻停流（`stop()` 之后不会再有帧回调）
        stopStreamSource()
        setCapturer(nil)
        // 主动清掉大缓冲（画布 / 上一帧 / 预览）：异步投到 workQueue，不阻塞调用方；
        // 闭包强持有 self，避免外部引用放掉后清理被跳过。
        workQueue.async { [self] in
            // autoreleasepool：配准 / 画图 / 打日志产生的临时 autorelease 对象随这一拍放掉，
            // 不挂在 work 线程的自动释放池上等到下一拍（长截图结束时那一拍可能很久才来）
            autoreleasepool {
                self.resetFrameState(clearingPreview: true)
                self.session = LongCaptureSession(config: self.config)
                // 诊断：每会话只在结束打一条汇总（收帧 / 处理 / 拼入 / 失败分类 / 中间帧补回），不逐帧刷屏
                let summary = self.stats
                self.stats = LongCaptureStats()
                if summary.received > 0 || summary.polled > 0 || summary.processed > 0 {
                    longCaptureEngineLogger.info("\(summary.summary, privacy: .public)")
                }
            }
        }
    }
}
