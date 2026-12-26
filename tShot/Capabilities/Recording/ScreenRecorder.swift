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
    /// isRecording / isPaused 的存储（对外只暴露只读属性，见下）
    private var recording = false
    private var paused = false
    /// 最近一次 start 里麦克风没能启用的原因（nil = 正常采了麦克风，或选项没开）；失败时录制继续但不带麦克风
    private var microphoneFailure: String?
    /// 最近一次 start 里摄像头没能启用的原因；失败时录制继续但不带画中画
    private var cameraFailure: String?
    /// 输入音量峰值回调（0...1，音量表用；在 frameQueue 上回调）
    private var audioLevelCallback: ((Float) -> Void)?

    /// 录制中叠加层状态（实时标注 / 键盘按键 / 摄像头帧），UI 与合成器共用
    let overlay: RecordingOverlayState

    /// 是否正在录制（锁内读：主线程与各回调线程都会读）
    var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return recording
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
    }

    /// 开始录制到 outputURL。
    /// - 已经在录 → .alreadyRecording
    /// - region 不合法 → .invalidRegion
    /// - 麦克风启动失败（没设备 / 会话起不来）→ 不中止录制，降级为不带麦克风继续（原因记在 microphoneStartFailureDescription）
    /// - 写入器/抓屏启动失败 → 对应 RecordingError，状态回到未录制（不留半成品、已起的麦克风会停掉）
    /// - `format` 不支持音频（GIF）时：不启动麦克风、抓屏流强制关闭音频，`gifSampleRate` 作为写入器采样率（1...30）
    func start(region: RecordingRegion,
               outputURL: URL,
               options: RecordingOptions = .default,
               format: VideoFormat = .mp4,
               gifSampleRate: Int = RecordingGeometry.defaultGIFSampleRate) async throws {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        guard RecordingGeometry.isValid(region: region) else { throw RecordingError.invalidRegion }

        clearStartFailures()
        let supportsAudio = format.supportsAudio
        let systemAudioOn = supportsAudio && options.capturesSystemAudio
        let microphoneRequested = supportsAudio && options.capturesMicrophone

        // 1. 先起麦克风（如果选项开了且格式支持音频）：失败就降级为不带麦克风，不让整次录制黄掉
        var activeMicrophone: (any MicrophoneCapturing)?
        if microphoneRequested {
            if let candidate = makeMicrophone?(options.microphoneDeviceID) {
                candidate.onSample = { [weak self] sampleBuffer in
                    self?.handleMicrophone(sampleBuffer)
                }
                do {
                    try candidate.start()
                    activeMicrophone = candidate
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    // 异步方法里用 scoped 的 withLock（NSLock.lock/unlock 在 async 上下文不可用）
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

        // 1.5 再起摄像头（画中画）：失败同样降级，不影响整次录制
        var activeCamera: (any CameraCapturing)?
        if options.showsCamera {
            if let candidate = makeCamera?() {
                let overlay = self.overlay
                candidate.onFrame = { image in
                    overlay.setCameraFrame(image)
                }
                do {
                    try candidate.start()
                    activeCamera = candidate
                } catch {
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

        // 2. 写入器：系统声音 / 麦克风任一路开就加一条 AAC 音轨（两路同时开时先混成这一路）；
        //    GIF 不支持音频，includesAudio 强制 false，帧率参数传 GIF 采样率
        let includesAudio = supportsAudio && (systemAudioOn || microphoneActive)
        let writer = makeWriter(format)
        let pixelSize = RecordingGeometry.pixelSize(for: region, quality: options.quality)
        let writerFrameRate = format.supportsSamplingRate
            ? RecordingGeometry.normalizedSampleRate(gifSampleRate, format: format)
            : options.normalizedFrameRate
        do {
            try writer.start(writingTo: outputURL, pixelSize: pixelSize, frameRate: writerFrameRate,
                             includesAudio: includesAudio, format: format)
        } catch {
            activeMicrophone?.stop()
            activeCamera?.stop()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.writerFailed(error.localizedDescription)
        }

        // 3. 抓屏流：不支持音频的格式强制关闭音频采集（GIF 不启动 system audio stream）
        var streamOptions = options
        if !supportsAudio {
            streamOptions.capturesSystemAudio = false
            streamOptions.capturesMicrophone = false
        }
        do {
            try await stream.start(region: region, options: streamOptions,
                                   excludingWindowNumbers: [],
                                   onFrame: { [weak self] sampleBuffer in
                                       self?.handleFrame(sampleBuffer)
                                   },
                                   onAudio: { [weak self] sampleBuffer in
                                       self?.handleAudio(sampleBuffer)
                                   })
        } catch {
            writer.cancel()
            activeMicrophone?.stop()
            activeCamera?.stop()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.streamFailed(error.localizedDescription)
        }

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
        stateLock.withLock {
            self.writer = writer
            self.microphone = activeMicrophone
            self.camera = activeCamera
            self.compositor = activeCompositor
            self.mixer = activeMixer
            paused = false
            recording = true
        }
        recordingRecorderLogger.info("开始录制音轨：格式=\(format.rawValue, privacy: .public) 系统声音=\(systemAudioOn) 麦克风=\(microphoneActive) 音频轨=\(includesAudio) 帧率=\(writerFrameRate)")
    }

    /// 暂停录制：暂停期间进来的帧 / 音频全部丢弃；恢复时把暂停时长从成片时间轴上扣掉。
    /// 没在录 / 已经在暂停 → 什么都不做。
    func pause() {
        guard isRecording else { return }
        // 暂停要在 frameQueue 上落（锁序 frameQueue → stateLock）：之前已经入队的帧照常写完，
        // 之后到的帧才丢。所以「取暂停状态 / 写暂停状态 / 时间轴」都在这一个临界区里。
        frameQueue.sync {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard !paused else { return }
            paused = true
            timeline.pause()
        }
    }

    /// 继续录制：之后进来的帧照常写；第一帧的 PTS 会被用来量出暂停了多久
    func resume() {
        guard isRecording else { return }
        frameQueue.sync {
            stateLock.lock()
            paused = false
            stateLock.unlock()
        }
    }

    /// 停止录制：先停出帧 → 等已排队的帧 / 音频处理完 → 收尾写文件，返回结果。
    /// - 没在录 → .notRecording
    /// - 一帧都没录到 → .emptyRecording（半成品文件会被删掉）
    func stop() async throws -> RecordingResult {
        // 顺序固定：锁内「校验 + 置不在录制 + 取走引用」→ 停流 / 停外设 → 排空 frameQueue → finish
        guard let session = takeSessionForStopping() else { throw RecordingError.notRecording }
        await stream.stop()
        session.microphone?.stop()
        session.camera?.stop()
        frameQueue.sync {}   // 等排队的视频帧 / 混音输出都 append 完（暂停期间排队的帧照样被丢掉）
        resetPaused()
        overlay.clearCameraFrame()
        return try await session.writer.finish()
    }

    /// 放弃录制：停流 + 停麦克风 + 取消写入 + 删除半成品文件；没在录时调用也没事。
    func cancel() async {
        guard let session = takeSessionForStopping() else { return }
        await stream.stop()
        session.microphone?.stop()
        session.camera?.stop()
        frameQueue.sync {}   // 同上：等在吞吐的回调把已经抓到的帧 / 音频处理完
        resetPaused()
        overlay.clearCameraFrame()
        session.writer.cancel()
    }

    // MARK: - 状态（都在 stateLock 里）

    /// 每次 start 开头清掉上一次的降级原因（锁内写）
    private func clearStartFailures() {
        stateLock.lock()
        microphoneFailure = nil
        cameraFailure = nil
        stateLock.unlock()
    }

    /// 收尾后把暂停标记复位（队列已排空，下次 start 也要求从「未暂停」开始）
    private func resetPaused() {
        stateLock.lock()
        paused = false
        stateLock.unlock()
    }

    /// 锁内「校验还在录 + 置不在录制 + 取走 writer / 麦克风 / 摄像头 / 混音器 / 合成器的本地引用并清空字段」。
    /// 返回 nil = 当时没在录（stop → .notRecording，cancel → 直接返回）。
    ///
    /// 为什么必须「先取引用再排空队列」：回调线程只在校验那一刻需要写入器（stop 之后新抓到的帧一律丢掉），
    /// 但已经通过校验、还没轮到 frameQueue 执行的回调手里只有它自己取到的强引用——
    /// 这些引用必须在锁内、在清字段之前取出来，否则 finish() / cancel() 会跑在最后几帧 append 之前。
    /// 注意：这里拿完引用立刻放锁，`frameQueue.sync` 与 `await` 都在锁外（锁序 frameQueue → stateLock）。
    private func takeSessionForStopping() -> (writer: any VideoFrameWriting,
                                              microphone: (any MicrophoneCapturing)?,
                                              camera: (any CameraCapturing)?)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard recording, let activeWriter = writer else { return nil }
        recording = false
        self.writer = nil
        let activeMicrophone = microphone
        microphone = nil
        let activeCamera = camera
        camera = nil
        mixer = nil
        compositor = nil
        return (activeWriter, activeMicrophone, activeCamera)
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        // 锁内一次性取「还在录 + 写入器 / 合成器」的本地强引用，拿完立刻放锁再入队：
        // stop() / cancel() 是先置不在录制、再在锁内取走字段引用，所以已经通过校验的回调手里有强引用，
        // 帧仍然会写进文件（guard 只看「抓帧那一刻」是否在录）；带着锁入队会和 stop 里的 frameQueue.sync 互等。
        stateLock.lock()
        let activeWriter: (any VideoFrameWriting)? = recording ? writer : nil
        let activeCompositor: RecordingCompositor? = recording ? compositor : nil
        stateLock.unlock()
        guard let activeWriter else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                activeWriter.append(sampleBuffer)
                return
            }
            // 暂停期间抓到的帧直接丢掉（不写进文件，也不占时间轴）
            guard !self.isPaused else { return }
            if let ready = self.retimed(sampleBuffer) {
                // 实时标注 / 按键显示 / 摄像头画中画：合成进画面（没叠加内容时原样返回）
                let output = activeCompositor?.composite(ready) ?? ready
                activeWriter.append(output)
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        stateLock.lock()
        let activeWriter: (any VideoFrameWriting)? = recording ? writer : nil
        let activeMixer: RecordingAudioMixer? = recording ? mixer : nil
        stateLock.unlock()
        guard let activeWriter, let activeMixer else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                // self 已释放：没在混音也没法重打时间戳，直接按原样写（只在停止竞态时发生）
                if let output = activeMixer.process(sampleBuffer, source: .system) {
                    activeWriter.appendAudio(output)
                }
                return
            }
            // 暂停期间抓到的音频直接丢掉（不写进文件，也不占时间轴）
            guard !self.isPaused else { return }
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
        let activeWriter: (any VideoFrameWriting)? = recording ? writer : nil
        let activeMixer: RecordingAudioMixer? = recording ? mixer : nil
        stateLock.unlock()
        guard let activeWriter, let activeMixer else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                if let output = activeMixer.process(sampleBuffer, source: .microphone) {
                    activeWriter.appendAudio(output)
                }
                return
            }
            // 暂停期间抓到的麦克风音频直接丢掉
            guard !self.isPaused else { return }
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
