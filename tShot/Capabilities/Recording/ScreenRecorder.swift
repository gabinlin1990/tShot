import CoreMedia
import Foundation
import os

private let recordingRecorderLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Recording")

/// 录屏能力层入口：App 只碰它，不直接碰 ScreenCaptureKit / AVAssetWriter / 麦克风采集。
/// 组合「屏幕帧流（ScreenStreaming）」+「视频写入器（VideoFrameWriting）」+「可选麦克风采集（MicrophoneCapturing）」，
/// 管理 未录制 → 录制中 → 收尾 的生命周期。
/// 这个文件本身只依赖 CoreMedia / Foundation（系统实现在 ScreenRecorder+Live.swift 里接上），所以可单测。
final class ScreenRecorder {
    private let stream: any ScreenStreaming
    /// 按输出格式选择写入器：.mp4 / .hevc → AssetWriterVideoWriter，.gif / .heics → AnimatedImageVideoWriter
    private let makeWriter: (VideoFormat) -> any VideoFrameWriting
    /// 麦克风采集工厂（nil = 没接线，开了麦克风选项也只能降级为不带麦克风）；参数是所选设备 ID（nil = 系统默认）
    private let makeMicrophone: ((String?) -> any MicrophoneCapturing)?
    /// 摄像头采集工厂（nil = 没接线，开了画中画选项也只能降级为不叠画中画）
    private let makeCamera: (() -> any CameraCapturing)?
    /// 帧写入串行队列：抓屏回调 / 麦克风回调 → 混音器 + 写入器 append 全部排队在这里
    private let frameQueue = DispatchQueue(label: "tShot.recording.writer")
    private let frameQueueKey = DispatchSpecificKey<Bool>()

    /// 保护下面这些跨线程共享的可变状态（writer / 麦克风 / 摄像头 / 合成器 / 混音器 / isRecording / isPaused 等）。
    /// 这个类会被三方同时摸：App 主线程（start / stop / cancel / pause / resume、状态栏看 isRecording / isPaused）、
    /// 抓屏与音频回调线程（handleFrame / handleAudio / handleMicrophone 取引用）、frameQueue（写帧）。
    /// 两条规则：
    /// 1. 这些字段只能在「拿着 stateLock」时读写；跨线程读也一律过锁（对外暴露成只读 computed property）。
    /// 2. stateLock 是叶子锁：拿着它绝不 `await`、不 `frameQueue.sync`、也不调外部回调（onAudioLevel），
    ///    锁序固定为「frameQueue → stateLock」。stop() / cancel() 因此必须先放锁再排空 frameQueue，
    ///    否则会和 frameQueue 上正在等锁的回调互相等成死锁。
    private let stateLock = NSLock()

    private var writer: (any VideoFrameWriting)?
    private var microphone: (any MicrophoneCapturing)?
    private var camera: (any CameraCapturing)?
    /// 把叠加层烧进视频帧的合成器（没开任何叠加功能时为 nil，零开销）
    private var compositor: RecordingCompositor?
    private var mixer: RecordingAudioMixer?
    /// 录制生命周期：idle → starting → recording → stopping → idle（stateLock 保护）
    private enum Lifecycle: Equatable {
        case idle
        case starting
        case recording
        case stopping
    }
    private var lifecycle: Lifecycle = .idle
    /// stop / cancel 在锁内做出的决定（避免锁内 await）
    private enum StopDecision {
        case abortStart(UInt64)
        case session(any VideoFrameWriting, (any MicrophoneCapturing)?, (any CameraCapturing)?)
        case notRecording
    }
    /// 正在进行的 start 被 stop/cancel 要求中止（stateLock 保护）
    private var startAborted = false
    /// start 递增编号（防止旧 wait 误伤后来的一次 start）
    private var startAttempt: UInt64 = 0
    /// starting 期间收到 stop/cancel 的等待者；start 回滚完成后统一唤醒（stateLock 保护）
    private var startAbortWaiters: [CheckedContinuation<Void, Never>] = []
    private var paused = false
    /// 最近一次 start 里麦克风没能启用的原因（nil = 正常采了麦克风，或选项没开）；失败时录制继续但不带麦克风
    private var microphoneFailure: String?
    /// 最近一次 start 里摄像头没能启用的原因；失败时录制继续但不带画中画
    private var cameraFailure: String?
    /// 抓屏流被系统意外停掉 / 停流失败的原因（录制可能已截断）：stop() 据此抛错，不静默丢录像
    private var streamFailure: String?
    /// 输入音量峰值回调（0...1，音量表用；在 frameQueue 上回调）
    private var audioLevelCallback: ((Float) -> Void)?
    /// 录制中抓屏流异常结束（系统收流 / 停流失败）回调：可能在任意线程调用，上层据此立刻收尾不再计时
    private var streamFailureCallback: ((RecordingError) -> Void)?
    /// 录制中摄像头断开 / 出错回调：可能在任意线程调用（录制继续，只是不再叠画中画）
    private var cameraFailureCallback: ((String) -> Void)?

    /// 录制中叠加层状态（实时标注 / 键盘按键 / 摄像头帧），UI 与合成器共用
    let overlay: RecordingOverlayState

    /// 是否正在录制（锁内读：主线程与各回调线程都会读）
    var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lifecycle == .recording
    }

    /// 是否处于暂停（暂停期间进来的帧 / 音频全部丢弃，不写进文件）
    var isPaused: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return paused
    }

    /// 最近一次 start 里麦克风没能启用的原因（nil = 正常采了麦克风，或选项没开）；失败时录制继续但不带麦克风
    var microphoneStartFailureDescription: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return microphoneFailure
    }

    /// 最近一次 start 里摄像头没能启用的原因；失败时录制继续但不带画中画
    var cameraStartFailureDescription: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cameraFailure
    }

    /// 抓屏流被系统意外停掉 / 停流失败的原因（nil = 没发生）
    var streamFailureDescription: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return streamFailure
    }

    /// 录制中抓屏流异常结束回调（任意线程；设置后由 ScreenRecorder 转发流上报的错误）
    var onStreamFailure: ((RecordingError) -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return streamFailureCallback
        }
        set {
            stateLock.lock()
            streamFailureCallback = newValue
            stateLock.unlock()
        }
    }

    /// 录制中摄像头断开 / 出错回调（任意线程；录制继续，只是不再叠画中画）
    var onCameraFailure: ((String) -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return cameraFailureCallback
        }
        set {
            stateLock.lock()
            cameraFailureCallback = newValue
            stateLock.unlock()
        }
    }

    /// 这个错误是否只是「正常取消」（启动被停止打断 / 本来就不在录制）：上层不该为它弹错误框
    static func isCancellation(_ error: Error) -> Bool {
        if error is RecordingCancelledError { return true }
        if let recordingError = error as? RecordingError, recordingError == .notRecording { return true }
        return false
    }

    /// 输入音量峰值回调（0...1，音量表用；在 frameQueue 上回调）。
    /// 主线程设置、frameQueue 读取，所以读写都过锁（回调本身在锁外执行）。
    var onAudioLevel: ((Float) -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return audioLevelCallback
        }
        set {
            stateLock.lock()
            audioLevelCallback = newValue
            stateLock.unlock()
        }
    }

    /// 时间轴（只在 frameQueue 上读写，不受 stateLock 保护）：累计暂停时长，并给恢复后的帧重新打时间戳
    private var timeline = RecordingTimeline()

    init(stream: any ScreenStreaming,
         makeWriter: @escaping (VideoFormat) -> any VideoFrameWriting,
         makeMicrophone: ((String?) -> any MicrophoneCapturing)? = nil,
         makeCamera: (() -> any CameraCapturing)? = nil,
         overlay: RecordingOverlayState = RecordingOverlayState()) {
        self.stream = stream
        self.makeWriter = makeWriter
        self.makeMicrophone = makeMicrophone
        self.makeCamera = makeCamera
        self.overlay = overlay
        frameQueue.setSpecific(key: frameQueueKey, value: true)
        // 支持上报的流（ScreenCaptureKitStream）：系统收流 / 停流失败时把错误交回这里
        (stream as? ScreenStreamReporting)?.onStreamFailure = { [weak self] message in
            self?.handleStreamFailure(message)
        }
    }

    deinit {
        // 兜底：未走 stop/cancel 就释放（例如流程丢了引用）时也要停流、停外设、取消写入器，不留幽灵录制
        (stream as? ScreenStreamReporting)?.onStreamFailure = nil
        stateLock.lock()
        let activeWriter = writer
        let activeMicrophone = microphone
        let activeCamera = camera
        let shouldStopStream = lifecycle != .idle
        let waiters = startAbortWaiters
        writer = nil
        microphone = nil
        camera = nil
        compositor = nil
        mixer = nil
        lifecycle = .idle
        startAbortWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters { waiter.resume() }
        activeMicrophone?.onSample = nil
        activeMicrophone?.stop()
        activeCamera?.onFrame = nil
        activeCamera?.onFailure = nil
        activeCamera?.stop()
        if let activeWriter {
            // 先等帧队列里已入队的 append 跑完再取消（若本就在帧队列上则不 sync 自己）
            if DispatchQueue.getSpecific(key: frameQueueKey) != true {
                frameQueue.sync {}
            }
            activeWriter.cancel()
        }
        if shouldStopStream {
            // ScreenStreaming.stop() 是 async，deinit 是同步的：这里只能起非结构化任务兜底停流（stop 幂等）。
            // 正常流程不走这里：stop() / cancel() 都会显式 await stream.stop()（见调用方），deinit 只兜「引用丢了」。
            // 记一条日志便于排查「停流晚于对象释放」的情况。
            recordingRecorderLogger.info("ScreenRecorder 未经 stop/cancel 直接释放：异步兜底停止抓屏流")
            let activeStream = stream
            Task { await activeStream.stop() }
        }
    }

    /// 开始录制到 outputURL。
    /// - 已经在录 / 正在启动 / 正在收尾 → .alreadyRecording
    /// - region 不合法 → .invalidRegion
    /// - 麦克风启动失败（没设备 / 会话起不来）→ 不中止录制，降级为不带麦克风继续（原因记在 microphoneStartFailureDescription）
    /// - 写入器/抓屏启动失败 → 对应 RecordingError，状态回到未录制（不留半成品、已起的麦克风会停掉）
    /// - 启动期间被 stop/cancel 取消 → 回滚已启动的外设与写入器，不发布 recording，抛取消错误
    /// - `format` 不支持音频（GIF）时：不启动麦克风、抓屏流强制关闭音频，`gifSampleRate` 作为写入器采样率（1...30）
    func start(region: RecordingRegion,
               outputURL: URL,
               options: RecordingOptions = .default,
               format: VideoFormat = .mp4,
               gifSampleRate: Int = RecordingGeometry.defaultGIFSampleRate) async throws {
        // 开头在锁内占位：并发 start / 启动中重复 start 都只会进一个
        let attempt: UInt64
        do {
            attempt = try stateLock.withLock {
                guard lifecycle == .idle else { throw RecordingError.alreadyRecording }
                guard RecordingGeometry.isValid(region: region) else { throw RecordingError.invalidRegion }
                lifecycle = .starting
                startAttempt &+= 1
                startAborted = false
                microphoneFailure = nil
                cameraFailure = nil
                streamFailure = nil
                return startAttempt
            }
        } catch let error as RecordingError {
            throw error
        }

        let supportsAudio = format.supportsAudio
        let systemAudioOn = supportsAudio && options.capturesSystemAudio
        let microphoneRequested = supportsAudio && options.capturesMicrophone

        var activeMicrophone: (any MicrophoneCapturing)?
        var activeCamera: (any CameraCapturing)?
        var startedWriter: (any VideoFrameWriting)?
        var writerStarted = false
        var streamStarted = false

        do {
            try ensureStartActive(attempt: attempt)

            // 1. 先起麦克风（如果选项开了且格式支持音频）：失败就降级为不带麦克风，不让整次录制黄掉
            if microphoneRequested {
                if let candidate = makeMicrophone?(options.microphoneDeviceID) {
                    candidate.onSample = { [weak self] sampleBuffer in
                        self?.handleMicrophone(sampleBuffer)
                    }
                    do {
                        try candidate.start()
                        activeMicrophone = candidate
                    } catch {
                        candidate.onSample = nil
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        stateLock.withLock { microphoneFailure = message }
                        recordingRecorderLogger.error("麦克风采集启动失败，本次录制不带麦克风：\(message, privacy: .private)")
                        candidate.stop()
                    }
                } else {
                    let message = L10n.t("没有接上麦克风采集", "Microphone capture is not available")
                    stateLock.withLock { microphoneFailure = message }
                    recordingRecorderLogger.error("麦克风采集未接线，本次录制不带麦克风")
                }
            }
            let microphoneActive = activeMicrophone != nil
            try ensureStartActive(attempt: attempt)

            // 1.5 再起摄像头（画中画）：失败同样降级，不影响整次录制
            if options.showsCamera {
                if let candidate = makeCamera?() {
                    let overlay = self.overlay
                    candidate.onFrame = { image in
                        overlay.setCameraFrame(image)
                    }
                    candidate.onFailure = { [weak self, weak candidate] message in
                        guard let self, let candidate else { return }
                        self.handleCameraRuntimeFailure(message, from: candidate)
                    }
                    do {
                        try candidate.start()
                        activeCamera = candidate
                    } catch {
                        candidate.onFrame = nil
                        candidate.onFailure = nil
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        stateLock.withLock { cameraFailure = message }
                        recordingRecorderLogger.error("摄像头采集启动失败，本次录制不带画中画：\(message, privacy: .private)")
                        candidate.stop()
                    }
                } else {
                    let message = L10n.t("没有接上摄像头采集", "Camera capture is not available")
                    stateLock.withLock { cameraFailure = message }
                    recordingRecorderLogger.error("摄像头采集未接线，本次录制不带画中画")
                }
            }
            try ensureStartActive(attempt: attempt)

            // 2+3. 写入器与抓屏流并发起步：
            //    写入器：系统声音 / 麦克风任一路开就加一条 AAC 音轨（两路同时开时先混成这一路）；
            //    GIF 不支持音频，includesAudio 强制 false，帧率参数传 GIF 采样率。
            //    写入器冷启（AVAssetWriter 首次初始化编码器 ~100ms）与抓屏流 start（SCK XPC ~150ms）互不依赖：
            //    写入器启动放进独立任务，当前任务马上去 await 流，两段重叠（串行路径省掉较短的一段）。
            //    写入器任务必须落地才能往前推进（await writerTask.value）：成功后置 writerStarted 供回滚 cancel；
            //    失败把错误带回来；流先失败也要等它结束，别让后台任务在回滚结束后还在动写入器。
            let includesAudio = supportsAudio && (systemAudioOn || microphoneActive)
            let writer = makeWriter(format)
            startedWriter = writer
            let pixelSize = RecordingGeometry.pixelSize(for: region, quality: options.quality)
            let writerFrameRate = format.supportsSamplingRate
                ? RecordingGeometry.normalizedSampleRate(gifSampleRate, format: format)
                : options.normalizedFrameRate
            let writerTask = Task.detached(priority: .userInitiated) { () -> RecordingError? in
                do {
                    try writer.start(writingTo: outputURL, pixelSize: pixelSize, frameRate: writerFrameRate,
                                     includesAudio: includesAudio, format: format)
                    return nil
                } catch let error as RecordingError {
                    return error
                } catch {
                    return .writerFailed(error.localizedDescription)
                }
            }

            // 3. 抓屏流：不支持音频的格式强制关闭音频采集（GIF 不启动 system audio stream）
            var streamOptions = options
            if !supportsAudio {
                streamOptions.capturesSystemAudio = false
                streamOptions.capturesMicrophone = false
            }
            var streamStartError: RecordingError?
            do {
                try await stream.start(region: region, options: streamOptions,
                                       excludingWindowNumbers: [],
                                       onFrame: { [weak self] sampleBuffer in
                                           self?.handleFrame(sampleBuffer)
                                       },
                                       onAudio: { [weak self] sampleBuffer in
                                           self?.handleAudio(sampleBuffer)
                                       })
                streamStarted = true
            } catch {
                if let error = error as? RecordingError {
                    streamStartError = error
                } else {
                    streamStartError = .streamFailed(error.localizedDescription)
                }
            }
            // 等写入器任务落地（不论流成败）：失败拿错误、成功才置 writerStarted
            let writerStartError = await writerTask.value
            if let writerStartError { throw writerStartError }
            writerStarted = true
            // 错误优先级与串行时一致：写入器先起，写入器失败优先抛
            if let streamStartError { throw streamStartError }
            // 两段都回来后必须再看一眼：期间 stop/cancel 过就回滚，绝不发布 recording=true
            try ensureStartActive(attempt: attempt)

            // 4. 准备这次录制的合成器 / 混音器，然后一次性发布全部共享状态：
            //    字段和 isRecording 必须在同一次加锁里落到别人眼里，否则回调线程可能看到「在录但没写入器」的半套状态
            //    叠加层合成器：开了实时标注 / 按键显示 / 摄像头画中画任一才建（否则每帧零开销）
            let activeCompositor: RecordingCompositor? = (options.liveAnnotation || options.displaysKeystrokes || options.showsCamera)
                ? RecordingCompositor(regionSize: region.selection.size, overlay: overlay)
                : nil
            let activeMixer: RecordingAudioMixer?
            if includesAudio {
                let mode: RecordingAudioMixer.Mode
                if systemAudioOn && microphoneActive {
                    mode = .mixed
                } else if microphoneActive {
                    mode = .microphoneOnly
                } else {
                    mode = .systemOnly
                }
                activeMixer = RecordingAudioMixer(mode: mode)
            } else {
                activeMixer = nil
            }
            // 时间轴只在 frameQueue 上读写：把重置排进队列，保证不和已排队的回调抢
            frameQueue.sync {
                timeline = RecordingTimeline(frameInterval: RecordingGeometry.frameInterval(forFrameRate: options.normalizedFrameRate))
            }
            try ensureStartActive(attempt: attempt)

            // 发布前最后一次锁内确认（与 stop/cancel 的置位同一把锁，二选一）：被取消 / 流已失败就丢进 catch 回滚
            let canPublish = stateLock.withLock { () -> Bool in
                let allowed = lifecycle == .starting && startAttempt == attempt && !startAborted && streamFailure == nil
                if allowed {
                    self.writer = writer
                    self.microphone = activeMicrophone
                    self.camera = activeCamera
                    self.compositor = activeCompositor
                    self.mixer = activeMixer
                    paused = false
                    lifecycle = .recording
                }
                return allowed
            }
            guard canPublish else { throw Self.cancelledStartError() }
            recordingRecorderLogger.info("开始录制音轨：格式=\(format.rawValue, privacy: .public) 系统声音=\(systemAudioOn) 麦克风=\(microphoneActive) 音频轨=\(includesAudio) 帧率=\(writerFrameRate)")
            return
        } catch {
            // 回滚本次 start 已经起来的所有资源：停流 / 停外设 / 取消已启动的写入器
            if streamStarted {
                await stream.stop()
            }
            activeMicrophone?.onSample = nil
            activeMicrophone?.stop()
            activeCamera?.onFrame = nil
            activeCamera?.onFailure = nil
            activeCamera?.stop()
            if let startedWriter, writerStarted {
                startedWriter.cancel()
            }
            // 启动期间流被系统停掉：把真实原因抛给上层（而不是「启动已取消」被当正常取消吞掉）
            let failure = stateLock.withLock { streamFailure }
            completeStartRollback(attempt: attempt)
            if let failure, error is RecordingCancelledError {
                throw RecordingError.streamFailed(failure)
            }
            throw error
        }
    }

    /// 录制中摄像头断开 / 出错（采集实现上报）：记下原因、清掉画中画帧，录制照常继续；通知上层（helper 转发给主进程）
    private func handleCameraRuntimeFailure(_ message: String, from source: any CameraCapturing) {
        var accepted = false
        var notify: ((String) -> Void)?
        stateLock.withLock {
            if lifecycle == .recording, camera === source {
                if cameraFailure == nil { cameraFailure = message }
                notify = cameraFailureCallback
                accepted = true
            } else if lifecycle == .starting {
                // 启动阶段（极少）：原因记进 cameraFailure，随 startResult 带回主进程
                if cameraFailure == nil { cameraFailure = message }
                accepted = true
            }
        }
        guard accepted else { return }
        source.onFrame = nil
        source.onFailure = nil
        overlay.clearCameraFrame()
        recordingRecorderLogger.error("录制中摄像头断开 / 出错，本次录制不再显示画中画：\(message, privacy: .private)")
        notify?(message)
    }

    /// 流上报异常（系统收流 / 停流失败）：记下原因，录制中立刻通知上层收尾
    private func handleStreamFailure(_ message: String) {
        let callback: ((RecordingError) -> Void)? = stateLock.withLock {
            // 已空闲 / 停止完成后收到的回落忽略；录制 / 启动 / 收尾中都记下原因（收尾后 stop() 据此抛错）
            guard lifecycle != .idle else { return nil }
            if streamFailure == nil { streamFailure = message }
            return lifecycle == .recording ? streamFailureCallback : nil
        }
        recordingRecorderLogger.error("抓屏流异常结束：\(message, privacy: .private)")
        callback?(.streamFailed(message))
    }

    /// 暂停录制：暂停期间进来的帧 / 音频全部丢弃；恢复时把暂停时长从成片时间轴上扣掉。
    /// 没在录 / 已经在暂停 → 什么都不做。
    /// 注意：不在主线程上 `frameQueue.sync` 等写盘队列（可能卡界面）；只在锁内切暂停标记，
    /// 时间轴暂停点异步排到 frameQueue（之前已排队的帧按新标记丢掉，不写进文件）。
    func pause() {
        let accepted: Bool = stateLock.withLock {
            guard lifecycle == .recording, !paused else { return false }
            paused = true
            return true
        }
        guard accepted else { return }
        // 时间轴只在 frameQueue 上读写：暂停点异步排进帧队列（之前已入队的帧排在前面照常写入并先更新最后一帧 PTS，
        // 之后到达的帧在入队前就按 paused 标记丢掉）——主线程不等写盘队列
        frameQueue.async { [weak self] in
            self?.timeline.pause()
        }
    }

    /// 继续录制：之后进来的帧照常写；第一帧的 PTS 会被用来量出暂停了多久（恢复点由 retimed 在帧队列上量）
    func resume() {
        stateLock.withLock {
            guard lifecycle == .recording, paused else { return }
            paused = false
        }
    }

    /// 停止录制：先停出帧 → 等已排队的帧 / 音频处理完 → 收尾写文件，返回结果。
    /// - 没在录 → .notRecording（启动中收到 stop：取消并等该次 start 回滚，同样 .notRecording）
    /// - 一帧都没录到 → .emptyRecording（半成品文件会被删掉）
    func stop() async throws -> RecordingResult {
        // 顺序固定：锁内「校验 + 置不在录制 + 取走引用」→ 停流 / 停外设 → 排空 frameQueue → finish
        let decision: StopDecision = stateLock.withLock {
            if lifecycle == .starting {
                // 同一把锁内置位中止标志：start 之后（在任何 await 之后 / 发布前）必然看到它并回滚
                let attempt = startAttempt
                startAborted = true
                return .abortStart(attempt)
            }
            guard lifecycle == .recording, let activeWriter = writer else { return .notRecording }
            lifecycle = .stopping
            self.writer = nil
            let activeMicrophone = microphone
            microphone = nil
            let activeCamera = camera
            camera = nil
            mixer = nil
            compositor = nil
            return .session(activeWriter, activeMicrophone, activeCamera)
        }
        let activeWriter: any VideoFrameWriting
        let activeMicrophone: (any MicrophoneCapturing)?
        let activeCamera: (any CameraCapturing)?
        switch decision {
        case .abortStart(let attempt):
            // 取消在飞的 start 并等它回滚完（期间不发布 recording=true）
            await waitForStartRollback(attempt: attempt)
            // 启动期间流被系统停掉：抛真实原因而不是「没在录制」（取消），避免上层当正常取消吞掉
            if let failure = stateLock.withLock({ streamFailure }) {
                throw RecordingError.streamFailed(failure)
            }
            throw RecordingError.notRecording
        case .notRecording:
            throw RecordingError.notRecording
        case .session(let writer, let microphone, let camera):
            activeWriter = writer
            activeMicrophone = microphone
            activeCamera = camera
        }

        await stream.stop()
        activeMicrophone?.onSample = nil
        activeMicrophone?.stop()
        activeCamera?.onFrame = nil
        activeCamera?.onFailure = nil
        activeCamera?.stop()
        frameQueue.sync {}   // 等排队的视频帧 / 混音输出都 append 完（暂停期间排队的帧照样被丢掉）
        resetPaused()
        overlay.clearCameraFrame()
        defer { finishStopping() }
        let result = try await activeWriter.finish()
        // 录制期间抓屏流被系统停掉 / 停流失败：文件已截断，把真实原因抛给上层（不静默返回截断成片）
        if let failure = stateLock.withLock({ streamFailure }) {
            throw RecordingError.streamFailed(failure)
        }
        return result
    }

    /// 放弃录制：停流 + 停麦克风 + 取消写入 + 删除半成品文件；没在录时调用也没事。
    /// 启动中收到 cancel：取消并等该次 start 回滚（不发布 recording），再返回。
    func cancel() async {
        let decision: StopDecision = stateLock.withLock {
            if lifecycle == .starting {
                let attempt = startAttempt
                startAborted = true
                return .abortStart(attempt)
            }
            guard lifecycle == .recording, let activeWriter = writer else { return .notRecording }
            lifecycle = .stopping
            self.writer = nil
            let activeMicrophone = microphone
            microphone = nil
            let activeCamera = camera
            camera = nil
            mixer = nil
            compositor = nil
            return .session(activeWriter, activeMicrophone, activeCamera)
        }
        let activeWriter: any VideoFrameWriting
        let activeMicrophone: (any MicrophoneCapturing)?
        let activeCamera: (any CameraCapturing)?
        switch decision {
        case .abortStart(let attempt):
            await waitForStartRollback(attempt: attempt)
            return
        case .notRecording:
            return
        case .session(let writer, let microphone, let camera):
            activeWriter = writer
            activeMicrophone = microphone
            activeCamera = camera
        }

        await stream.stop()
        activeMicrophone?.onSample = nil
        activeMicrophone?.stop()
        activeCamera?.onFrame = nil
        activeCamera?.onFailure = nil
        activeCamera?.stop()
        frameQueue.sync {}   // 同上：等在吞吐的回调把已经抓到的帧 / 音频处理完
        resetPaused()
        overlay.clearCameraFrame()
        activeWriter.cancel()
        finishStopping()
    }

    // MARK: - 启动中止 / 生命周期辅助（都在 stateLock 里）

    /// 启动中的每一步（同步阶段之后 / 每个 await 之后）都检查：被 stop/cancel 要求中止就回滚
    private func ensureStartActive(attempt: UInt64) throws {
        stateLock.lock()
        let active = lifecycle == .starting && startAttempt == attempt && !startAborted
        stateLock.unlock()
        guard active else { throw Self.cancelledStartError() }
    }

    /// 启动被 stop/cancel 取消时 start 抛出的错误（本地化文案，控制器照常清理并提示）
    /// 与 helper 模式共用 `RecordingCancelledError`，`isCancellation` 两种来源一视同仁。
    private static func cancelledStartError() -> Error {
        RecordingCancelledError()
    }

    /// 等待指定编号的 start 回滚完成（中止标志已由 stop/cancel 在锁内置位）；若该次 start 已结束则立即返回
    private func waitForStartRollback(attempt: UInt64) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldWait = stateLock.withLock { () -> Bool in
                guard lifecycle == .starting, startAttempt == attempt else { return false }
                startAbortWaiters.append(continuation)
                return true
            }
            if !shouldWait { continuation.resume() }
        }
    }

    /// start 回滚（失败 / 失败被取消）结束：状态回到 idle 并唤醒等待中的 stop/cancel
    private func completeStartRollback(attempt: UInt64) {
        stateLock.lock()
        guard lifecycle == .starting, startAttempt == attempt else {
            stateLock.unlock()
            return
        }
        startAborted = false
        lifecycle = .idle
        let waiters = startAbortWaiters
        startAbortWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters { waiter.resume() }
    }

    /// stop / cancel 收尾完成：stopping → idle（失败也复位，避免卡死无法再次 start）
    private func finishStopping() {
        stateLock.lock()
        if lifecycle == .stopping { lifecycle = .idle }
        startAborted = false
        let waiters = startAbortWaiters
        startAbortWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters { waiter.resume() }
    }

    /// 收尾后把暂停标记复位（队列已排空，下次 start 也要求从「未暂停」开始）
    private func resetPaused() {
        stateLock.lock()
        paused = false
        stateLock.unlock()
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        // 锁内一次性取「还在录 + 写入器 / 合成器」的本地强引用，并在锁内完成入队（入队不阻塞）：
        // stop() / cancel() 是先置不在录制再排空 frameQueue，所以入队要么发生在置位前（会被排空等到），
        // 要么发生在置位后（直接丢弃）；不会出现排空先结束、随后才 append 与 finish 并发。
        stateLock.lock()
        defer { stateLock.unlock() }
        // 暂停标记在锁内、在入队前判：暂停后到达的帧直接丢掉（不写进文件，也不占时间轴、不排队）
        guard lifecycle == .recording, let activeWriter = writer, !paused else { return }
        let activeCompositor = compositor
        frameQueue.async { [weak self] in
            guard let self else {
                activeWriter.append(sampleBuffer)
                return
            }
            if let ready = self.retimed(sampleBuffer) {
                // 实时标注 / 按键显示 / 摄像头画中画：合成进画面（没叠加内容时原样返回）
                let output = activeCompositor?.composite(ready) ?? ready
                activeWriter.append(output)
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard lifecycle == .recording, let activeWriter = writer, let activeMixer = mixer, !paused else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                // self 已释放：没在混音也没法重打时间戳，直接按原样写（只在停止竞态时发生）
                if let output = activeMixer.process(sampleBuffer, source: .system) {
                    activeWriter.appendAudio(output)
                }
                return
            }
            // 系统声音：单路直通 / 双路混音 / 只有麦克风时忽略系统声
            if let output = activeMixer.process(sampleBuffer, source: .system),
               let ready = self.retimed(output) {
                activeWriter.appendAudio(ready)
                self.reportAudioLevel(from: ready)
            }
        }
    }

    private func handleMicrophone(_ sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard lifecycle == .recording, let activeWriter = writer, let activeMixer = mixer, !paused else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                if let output = activeMixer.process(sampleBuffer, source: .microphone) {
                    activeWriter.appendAudio(output)
                }
                return
            }
            // 麦克风：单路统一格式 / 双路混音
            if let output = activeMixer.process(sampleBuffer, source: .microphone),
               let ready = self.retimed(output) {
                activeWriter.appendAudio(ready)
                self.reportAudioLevel(from: ready)
            }
        }
    }

    /// 把这一小段音频的峰值报给音量表（没接回调就不解析，零开销）
    /// 回调是主线程设定的：锁内只取本地引用，回调本身在锁外调（锁内不跑外部代码）
    private func reportAudioLevel(from sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        let callback = audioLevelCallback
        stateLock.unlock()
        guard let callback else { return }
        callback(RecordingAudioPCM.peakAmplitude(of: sampleBuffer))
    }

    // MARK: - 暂停 / 时间轴（只在 frameQueue 上调用）

    /// 更新时间轴并把这一帧的时间戳平移回「成片时间轴」：
    /// 暂停后恢复的第一帧会顺带量出这次暂停了多久，后面所有帧都往前平移这么多。
    /// 返回 nil = 这一帧没法（或不必）重打时间戳（重打失败就丢掉，不写时间戳错乱的帧）。
    private func retimed(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        let sourcePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard sourcePTS.isValid else { return sampleBuffer }
        if timeline.isPaused {
            timeline.resume(sourcePTS: sourcePTS.seconds)
        }
        timeline.note(sourcePTS: sourcePTS.seconds)
        let shift = timeline.pausedTotal
        guard shift > 0 else { return sampleBuffer }
        return Self.sampleBuffer(sampleBuffer, shiftedBy: -shift)
    }

    /// 复制一份 sample buffer，把所有时间戳平移 `delta` 秒（暂停时长扣减用）。
    /// 失败返回 nil。
    private static func sampleBuffer(_ sampleBuffer: CMSampleBuffer, shiftedBy delta: Double) -> CMSampleBuffer? {
        var count = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil,
                                                     entriesNeededOut: &count) == noErr, count > 0 else { return nil }
        var entries = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &entries,
                                                     entriesNeededOut: &count) == noErr else { return nil }
        for index in 0..<count {
            if entries[index].presentationTimeStamp.isValid {
                entries[index].presentationTimeStamp = shifted(entries[index].presentationTimeStamp, by: delta)
            }
            if entries[index].decodeTimeStamp.isValid {
                entries[index].decodeTimeStamp = shifted(entries[index].decodeTimeStamp, by: delta)
            }
        }
        var output: CMSampleBuffer?
        let status = entries.withUnsafeMutableBufferPointer { buffer in
            CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                                  sampleTimingEntryCount: count,
                                                  sampleTimingArray: buffer.baseAddress,
                                                  sampleBufferOut: &output)
        }
        return status == noErr ? output : nil
    }

    private static func shifted(_ time: CMTime, by delta: Double) -> CMTime {
        let timescale = time.timescale > 0 ? time.timescale : CMTimeScale(600)
        return CMTimeAdd(time, CMTime(seconds: delta, preferredTimescale: timescale))
    }
}
