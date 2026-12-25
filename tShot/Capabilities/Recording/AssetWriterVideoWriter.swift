import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation

/// VideoFrameWriting 的 AVFoundation 实现：H.264 / HEVC 视频 + （可选）AAC 音频 → .mp4，流式写入（不攒帧在内存）。
/// macOS 26+ 用新的 inputReceiver 接口（appendImmediately / start() / receiver.finish()）；
/// macOS 14–25 走旧的 AVAssetWriterInput（在 LegacyAssetWriterEngine 里，按 26 弃用隔离，不产生警告）。
final class AssetWriterVideoWriter: VideoFrameWriting {
    private let engine: any VideoFrameWriting

    init() {
        if #available(macOS 26.0, *) {
            engine = ModernAssetWriterEngine()
        } else {
            engine = LegacyAssetWriterEngine()
        }
    }

    var isReadyForMoreMediaData: Bool { engine.isReadyForMoreMediaData }
    var frameCount: Int { engine.frameCount }
    var audioFrameCount: Int { engine.audioFrameCount }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        try engine.start(writingTo: url, pixelSize: pixelSize, frameRate: frameRate, includesAudio: includesAudio, format: format)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        engine.append(sampleBuffer)
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        engine.appendAudio(sampleBuffer)
    }

    func finish() async throws -> RecordingResult {
        try await engine.finish()
    }

    func cancel() {
        engine.cancel()
    }
}

// MARK: - 共用小工具

extension VideoFormat {
    /// AVAssetWriter 可写的容器类型；动图（GIF / HEIC 序列）不走 AVFoundation（由 AnimatedImageVideoWriter 写），返回 nil
    var avFileType: AVFileType? {
        switch self {
        case .mp4, .hevc: return .mp4
        case .gif, .heics: return nil
        }
    }

    /// AVAssetWriter 用的视频编码器；动图格式返回 nil
    var avVideoCodec: AVVideoCodecType? {
        switch self {
        case .mp4: return .h264
        case .hevc: return .hevc
        case .gif, .heics: return nil
        }
    }
}

/// 两个引擎共用的收尾结果计算 / 输出参数
private enum AssetWriterSupport {
    static func videoSettings(pixelSize: RecordingPixelSize, codec: AVVideoCodecType) -> [String: Any] {
        [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: pixelSize.width,
            AVVideoHeightKey: pixelSize.height
        ]
    }

    /// 音频输出参数：AAC-LC 48kHz 立体声 128kbps（mp4 通用、体积小）
    static func audioSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
    }

    /// AVAssetWriter 要求目标文件不存在：存在就先删掉
    static func prepareOutputURL(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw RecordingError.writerFailed(L10n.t("无法覆盖目标文件：%@", "Could not overwrite the target file: %@", String(describing: (error.localizedDescription))))
            }
        }
    }

    static func makeResult(url: URL,
                           pixelSize: RecordingPixelSize,
                           frameRate: Int,
                           frameCount: Int,
                           audioFrameCount: Int,
                           firstPTS: CMTime,
                           lastPTS: CMTime) -> RecordingResult {
        let duration = RecordingGeometry.duration(
            firstPTS: firstPTS.seconds,
            lastPTS: lastPTS.seconds,
            frameCount: frameCount,
            frameInterval: 1.0 / Double(frameRate)
        )
        return RecordingResult(url: url, duration: duration, frameCount: frameCount, pixelSize: pixelSize,
                               audioFrameCount: audioFrameCount)
    }
}

// MARK: - macOS 26+：新 inputReceiver 接口

@available(macOS 26.0, *)
private final class ModernAssetWriterEngine: VideoFrameWriting {
    private var writer: AVAssetWriter?
    private var receiver: AVAssetWriterInput.SampleBufferReceiver?
    private var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var outputURL: URL?
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultFrameRate
    private var firstPTS: CMTime = .invalid
    private var lastPTS: CMTime = .invalid
    private var sessionStartPTS: CMTime = .invalid
    private var sessionStarted = false
    private var failureMessage: String?

    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    /// 新接口没有 fetch 式的 ready 属性：appendImmediately 自己返回是否收下
    var isReadyForMoreMediaData: Bool { true }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        cancel()
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedFrameRate(frameRate)
        try AssetWriterSupport.prepareOutputURL(url)

        guard let fileType = format.avFileType, let videoCodec = format.avVideoCodec else {
            throw RecordingError.writerFailed(
                L10n.t("AVAssetWriter 不支持 %@ 格式", "AVAssetWriter does not support %@", String(describing: (format.displayName)))
            )
        }
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: AssetWriterSupport.videoSettings(pixelSize: pixelSize, codec: videoCodec)
            )
            let videoReceiver = writer.inputReceiver(for: videoInput)

            var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
            if includesAudio {
                let audioInput = AVAssetWriterInput(
                    mediaType: .audio,
                    outputSettings: AssetWriterSupport.audioSettings()
                )
                audioReceiver = writer.inputReceiver(for: audioInput)
            }

            try writer.start()
            self.writer = writer
            self.receiver = videoReceiver
            self.audioReceiver = audioReceiver
            self.outputURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }
    }

    /// 第一帧视频到达时才开会话：以它 PTS 为 0 基准，避免开头一大段空白。
    /// 音频不参与开会话（早于首帧视频的音频会被丢弃，见 appendAudio）。
    private func ensureSession(writer: AVAssetWriter, pts: CMTime) {
        guard !sessionStarted else { return }
        sessionStarted = true
        sessionStartPTS = pts
        writer.startSession(atSourceTime: pts)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let receiver, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        ensureSession(writer: writer, pts: pts)
        do {
            let ready = CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
            // 返回 false = 写入器背压没收下，这一帧丢掉（实时录制宁可掉帧也不堵抓屏队列）
            if try receiver.appendImmediately(ready) {
                if frameCount == 0 { firstPTS = pts }
                lastPTS = pts
                frameCount += 1
            }
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let audioReceiver, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }
        // 早于首帧视频（会话还没开始）的音频丢弃：不让音频抢先用更早的 PTS 开会话，也避免 append 到会话起点之前
        guard sessionStarted, CMTimeCompare(pts, sessionStartPTS) >= 0 else { return }
        do {
            let ready = CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
            if try audioReceiver.appendImmediately(ready) {
                audioFrameCount += 1
            }
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    func finish() async throws -> RecordingResult {
        guard let writer, let receiver, let url = outputURL else {
            throw RecordingError.writerFailed(L10n.t("写入器未启动", "Writer not started"))
        }
        let audio = audioReceiver
        self.writer = nil
        self.receiver = nil
        self.audioReceiver = nil
        self.outputURL = nil

        if let failureMessage {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(failureMessage)
        }
        guard frameCount > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.emptyRecording
        }

        receiver.finish()
        audio?.finish()
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("视频收尾失败", "Failed to finish video"))
        }
        return AssetWriterSupport.makeResult(url: url, pixelSize: pixelSize, frameRate: frameRate,
                                             frameCount: frameCount, audioFrameCount: audioFrameCount,
                                             firstPTS: firstPTS, lastPTS: lastPTS)
    }

    func cancel() {
        if let writer, writer.status == .writing || writer.status == .unknown {
            writer.cancelWriting()
        }
        if let url = outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        writer = nil
        receiver = nil
        audioReceiver = nil
        outputURL = nil
        firstPTS = .invalid
        lastPTS = .invalid
        sessionStartPTS = .invalid
        sessionStarted = false
        failureMessage = nil
        frameCount = 0
        audioFrameCount = 0
    }
}

// MARK: - macOS 14–25：旧 AVAssetWriterInput 接口

/// 旧接口在 SDK 27 里统一标了 macOS 26 弃用；把整个类标成 deprecated: 26.0，
/// 这样类内部的旧 API 调用不再报弃用警告，且只在 `#available(macOS 26.0, *)` 的 else 分支被引用。
@available(macOS, introduced: 10.9, deprecated: 26.0)
private final class LegacyAssetWriterEngine: VideoFrameWriting {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultFrameRate
    private var firstPTS: CMTime = .invalid
    private var lastPTS: CMTime = .invalid
    private var sessionStartPTS: CMTime = .invalid
    private var sessionStarted = false
    private var failureMessage: String?

    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    var isReadyForMoreMediaData: Bool {
        input?.isReadyForMoreMediaData ?? false
    }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        cancel()
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedFrameRate(frameRate)
        try AssetWriterSupport.prepareOutputURL(url)

        guard let fileType = format.avFileType, let videoCodec = format.avVideoCodec else {
            throw RecordingError.writerFailed(
                L10n.t("AVAssetWriter 不支持 %@ 格式", "AVAssetWriter does not support %@", String(describing: (format.displayName)))
            )
        }
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: AssetWriterSupport.videoSettings(pixelSize: pixelSize, codec: videoCodec)
            )
            videoInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(videoInput) else {
                throw RecordingError.writerFailed(L10n.t("编码器不接受视频输入", "Encoder rejected video input"))
            }
            writer.add(videoInput)

            var audioInput: AVAssetWriterInput?
            if includesAudio {
                let candidate = AVAssetWriterInput(
                    mediaType: .audio,
                    outputSettings: AssetWriterSupport.audioSettings()
                )
                candidate.expectsMediaDataInRealTime = true
                guard writer.canAdd(candidate) else {
                    throw RecordingError.writerFailed(L10n.t("编码器不接受音频输入", "Encoder rejected audio input"))
                }
                writer.add(candidate)
                audioInput = candidate
            }

            guard writer.startWriting() else {
                throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("AVAssetWriter 启动失败", "AVAssetWriter failed to start"))
            }
            self.writer = writer
            self.input = videoInput
            self.audioInput = audioInput
            self.outputURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }
    }

    /// 第一帧视频到达时才开会话；音频不参与（早于首帧视频的音频丢弃）
    private func ensureSession(writer: AVAssetWriter, pts: CMTime) {
        guard !sessionStarted else { return }
        sessionStarted = true
        sessionStartPTS = pts
        writer.startSession(atSourceTime: pts)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let input, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        ensureSession(writer: writer, pts: pts)
        guard input.isReadyForMoreMediaData else { return }

        if input.append(sampleBuffer) {
            if frameCount == 0 { firstPTS = pts }
            lastPTS = pts
            frameCount += 1
        } else {
            failureMessage = writer.error?.localizedDescription ?? L10n.t("写入帧失败", "Failed to write frame")
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let audioInput, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }
        // 早于首帧视频（会话还没开始 / 起点之前）的音频丢弃
        guard sessionStarted, CMTimeCompare(pts, sessionStartPTS) >= 0 else { return }
        guard audioInput.isReadyForMoreMediaData else { return }

        if audioInput.append(sampleBuffer) {
            audioFrameCount += 1
        } else {
            failureMessage = writer.error?.localizedDescription ?? L10n.t("写入音频失败", "Failed to write audio")
        }
    }

    func finish() async throws -> RecordingResult {
        guard let writer, let input, let url = outputURL else {
            throw RecordingError.writerFailed(L10n.t("写入器未启动", "Writer not started"))
        }
        let audio = audioInput
        self.writer = nil
        self.input = nil
        self.audioInput = nil
        self.outputURL = nil

        if let failureMessage {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(failureMessage)
        }
        guard frameCount > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.emptyRecording
        }

        input.markAsFinished()
        audio?.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("视频收尾失败", "Failed to finish video"))
        }
        return AssetWriterSupport.makeResult(url: url, pixelSize: pixelSize, frameRate: frameRate,
                                             frameCount: frameCount, audioFrameCount: audioFrameCount,
                                             firstPTS: firstPTS, lastPTS: lastPTS)
    }

    func cancel() {
        if let writer, writer.status == .writing || writer.status == .unknown {
            writer.cancelWriting()
        }
        if let url = outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        writer = nil
        input = nil
        audioInput = nil
        outputURL = nil
        firstPTS = .invalid
        lastPTS = .invalid
        sessionStartPTS = .invalid
        sessionStarted = false
        failureMessage = nil
        frameCount = 0
        audioFrameCount = 0
    }
}
