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
    private let makeWriter: () -> any VideoFrameWriting
    /// 麦克风采集工厂（nil = 没接线，开了麦克风选项也只能降级为不带麦克风）
    private let makeMicrophone: (() -> any MicrophoneCapturing)?
    /// 帧写入串行队列：抓屏回调 / 麦克风回调 → 混音器 + 写入器 append 全部排队在这里
    private let frameQueue = DispatchQueue(label: "tShot.recording.writer")

    private var writer: (any VideoFrameWriting)?
    private var microphone: (any MicrophoneCapturing)?
    private var mixer: RecordingAudioMixer?
    private(set) var isRecording = false
    /// 最近一次 start 里麦克风没能启用的原因（nil = 正常采了麦克风，或选项没开）；失败时录制继续但不带麦克风
    private(set) var microphoneStartFailureDescription: String?

    init(stream: any ScreenStreaming,
         makeWriter: @escaping () -> any VideoFrameWriting,
         makeMicrophone: (() -> any MicrophoneCapturing)? = nil) {
        self.stream = stream
        self.makeWriter = makeWriter
        self.makeMicrophone = makeMicrophone
    }

    /// 开始录制到 outputURL。
    /// - 已经在录 → .alreadyRecording
    /// - region 不合法 → .invalidRegion
    /// - 麦克风启动失败（没设备 / 会话起不来）→ 不中止录制，降级为不带麦克风继续（原因记在 microphoneStartFailureDescription）
    /// - 写入器/抓屏启动失败 → 对应 RecordingError，状态回到未录制（不留半成品、已起的麦克风会停掉）
    func start(region: RecordingRegion, outputURL: URL, options: RecordingOptions = .default) async throws {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        guard RecordingGeometry.isValid(region: region) else { throw RecordingError.invalidRegion }

        microphoneStartFailureDescription = nil
        let systemAudioOn = options.capturesSystemAudio

        // 1. 先起麦克风（如果选项开了）：失败就降级为不带麦克风，不让整次录制黄掉
        var activeMicrophone: (any MicrophoneCapturing)?
        if options.capturesMicrophone {
            if let candidate = makeMicrophone?() {
                candidate.onSample = { [weak self] sampleBuffer in
                    self?.handleMicrophone(sampleBuffer)
                }
                do {
                    try candidate.start()
                    activeMicrophone = candidate
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    microphoneStartFailureDescription = message
                    recordingRecorderLogger.error("麦克风采集启动失败，本次录制不带麦克风：\(message, privacy: .public)")
                    candidate.stop()
                }
            } else {
                let message = L10n.t("没有接上麦克风采集", "Microphone capture is not available")
                microphoneStartFailureDescription = message
                recordingRecorderLogger.error("麦克风采集未接线，本次录制不带麦克风")
            }
        }
        let microphoneActive = activeMicrophone != nil

        // 2. 写入器：系统声音 / 麦克风任一路开就加一条 AAC 音轨（两路同时开时先混成这一路）
        let includesAudio = systemAudioOn || microphoneActive
        let writer = makeWriter()
        let pixelSize = RecordingGeometry.pixelSize(for: region, quality: options.quality)
        do {
            try writer.start(writingTo: outputURL, pixelSize: pixelSize, frameRate: options.normalizedFrameRate,
                             includesAudio: includesAudio)
        } catch {
            activeMicrophone?.stop()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.writerFailed(error.localizedDescription)
        }

        // 3. 抓屏流
        do {
            try await stream.start(region: region, options: options,
                                   onFrame: { [weak self] sampleBuffer in
                                       self?.handleFrame(sampleBuffer)
                                   },
                                   onAudio: { [weak self] sampleBuffer in
                                       self?.handleAudio(sampleBuffer)
                                   })
        } catch {
            writer.cancel()
            activeMicrophone?.stop()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.streamFailed(error.localizedDescription)
        }

        self.writer = writer
        self.microphone = activeMicrophone
        if includesAudio {
            let mode: RecordingAudioMixer.Mode
            if systemAudioOn && microphoneActive {
                mode = .mixed
            } else if microphoneActive {
                mode = .microphoneOnly
            } else {
                mode = .systemOnly
            }
            self.mixer = RecordingAudioMixer(mode: mode)
        } else {
            self.mixer = nil
        }
        isRecording = true
        recordingRecorderLogger.info("开始录制音轨：系统声音=\(systemAudioOn) 麦克风=\(microphoneActive) 音频轨=\(includesAudio)")
    }

    /// 停止录制：先停出帧 → 等已排队的帧 / 音频处理完 → 收尾写文件，返回结果。
    /// - 没在录 → .notRecording
    /// - 一帧都没录到 → .emptyRecording（半成品文件会被删掉）
    func stop() async throws -> RecordingResult {
        guard isRecording, let writer else { throw RecordingError.notRecording }
        isRecording = false
        self.writer = nil
        let activeMicrophone = microphone
        microphone = nil
        await stream.stop()
        activeMicrophone?.stop()
        frameQueue.sync {}   // 等排队的视频帧 / 混音输出都 append 完
        mixer = nil
        return try await writer.finish()
    }

    /// 放弃录制：停流 + 停麦克风 + 取消写入 + 删除半成品文件；没在录时调用也没事。
    func cancel() async {
        guard isRecording, let writer else { return }
        isRecording = false
        self.writer = nil
        let activeMicrophone = microphone
        microphone = nil
        await stream.stop()
        activeMicrophone?.stop()
        frameQueue.sync {}
        mixer = nil
        writer.cancel()
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        // 捕获当前 writer 强引用：stop() 先置空 self.writer 再等队列排空，
        // 已经进队的帧仍然要写进去（guard 只看入队那一刻是否在录）
        guard isRecording, let activeWriter = writer else { return }
        frameQueue.async {
            activeWriter.append(sampleBuffer)
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording, let activeWriter = writer, let activeMixer = mixer else { return }
        frameQueue.async {
            // 系统声音：单路直通 / 双路混音 / 只有麦克风时忽略系统声
            if let output = activeMixer.process(sampleBuffer, source: .system) {
                activeWriter.appendAudio(output)
            }
        }
    }

    private func handleMicrophone(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording, let activeWriter = writer, let activeMixer = mixer else { return }
        frameQueue.async {
            // 麦克风：单路统一格式 / 双路混音
            if let output = activeMixer.process(sampleBuffer, source: .microphone) {
                activeWriter.appendAudio(output)
            }
        }
    }
}
