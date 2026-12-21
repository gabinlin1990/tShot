import AVFoundation
import CoreMedia
import Foundation

/// VideoFrameWriting 的 AVFoundation 实现：H.264 + .mp4，流式写入（不攒帧在内存）。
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

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int) throws {
        try engine.start(writingTo: url, pixelSize: pixelSize, frameRate: frameRate)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        engine.append(sampleBuffer)
    }

    func finish() async throws -> RecordingResult {
        try await engine.finish()
    }

    func cancel() {
        engine.cancel()
    }
}

// MARK: - 共用小工具

/// 两个引擎共用的收尾结果计算 / 输出参数
private enum AssetWriterSupport {
    static func videoSettings(pixelSize: RecordingPixelSize) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelSize.width,
            AVVideoHeightKey: pixelSize.height
        ]
    }

    /// AVAssetWriter 要求目标文件不存在：存在就先删掉
    static func prepareOutputURL(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw RecordingError.writerFailed(L10n.t("无法覆盖目标文件：\(error.localizedDescription)", "Could not overwrite the target file: \(error.localizedDescription)"))
            }
        }
    }

    static func makeResult(url: URL,
                           pixelSize: RecordingPixelSize,
                           frameRate: Int,
                           frameCount: Int,
                           firstPTS: CMTime,
                           lastPTS: CMTime) -> RecordingResult {
        let duration = RecordingGeometry.duration(
            firstPTS: firstPTS.seconds,
            lastPTS: lastPTS.seconds,
            frameCount: frameCount,
            frameInterval: 1.0 / Double(frameRate)
        )
        return RecordingResult(url: url, duration: duration, frameCount: frameCount, pixelSize: pixelSize)
    }
}

// MARK: - macOS 26+：新 inputReceiver 接口

@available(macOS 26.0, *)
private final class ModernAssetWriterEngine: VideoFrameWriting {
    private var writer: AVAssetWriter?
    private var receiver: AVAssetWriterInput.SampleBufferReceiver?
    private var outputURL: URL?
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultFrameRate
    private var firstPTS: CMTime = .invalid
    private var lastPTS: CMTime = .invalid
    private var sessionStarted = false
    private var failureMessage: String?

    private(set) var frameCount = 0

    /// 新接口没有 fetch 式的 ready 属性：appendImmediately 自己返回是否收下
    var isReadyForMoreMediaData: Bool { true }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int) throws {
        cancel()
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedFrameRate(frameRate)
        try AssetWriterSupport.prepareOutputURL(url)

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: AssetWriterSupport.videoSettings(pixelSize: pixelSize)
            )
            let receiver = writer.inputReceiver(for: input)
            try writer.start()
            self.writer = writer
            self.receiver = receiver
            self.outputURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let receiver, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        // 第一帧到达时才开会话：以首帧 PTS 为 0 基准，避免开头一大段空白
        if !sessionStarted {
            sessionStarted = true
            firstPTS = pts
            writer.startSession(atSourceTime: pts)
        }
        do {
            let ready = CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
            // 返回 false = 写入器背压没收下，这一帧丢掉（实时录制宁可掉帧也不堵抓屏队列）
            if try receiver.appendImmediately(ready) {
                lastPTS = pts
                frameCount += 1
            }
        } catch {
            failureMessage = error.localizedDescription
        }
    }

    func finish() async throws -> RecordingResult {
        guard let writer, let receiver, let url = outputURL else {
            throw RecordingError.writerFailed(L10n.t("写入器未启动", "Writer not started"))
        }
        self.writer = nil
        self.receiver = nil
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
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("视频收尾失败", "Failed to finish video"))
        }
        return AssetWriterSupport.makeResult(url: url, pixelSize: pixelSize, frameRate: frameRate,
                                             frameCount: frameCount, firstPTS: firstPTS, lastPTS: lastPTS)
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
        outputURL = nil
        firstPTS = .invalid
        lastPTS = .invalid
        sessionStarted = false
        failureMessage = nil
        frameCount = 0
    }
}

// MARK: - macOS 14–25：旧 AVAssetWriterInput 接口

/// 旧接口在 SDK 27 里统一标了 macOS 26 弃用；把整个类标成 deprecated: 26.0，
/// 这样类内部的旧 API 调用不再报弃用警告，且只在 `#available(macOS 26.0, *)` 的 else 分支被引用。
@available(macOS, introduced: 10.9, deprecated: 26.0)
private final class LegacyAssetWriterEngine: VideoFrameWriting {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var outputURL: URL?
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultFrameRate
    private var firstPTS: CMTime = .invalid
    private var lastPTS: CMTime = .invalid
    private var failureMessage: String?

    private(set) var frameCount = 0

    var isReadyForMoreMediaData: Bool {
        input?.isReadyForMoreMediaData ?? false
    }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int) throws {
        cancel()
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedFrameRate(frameRate)
        try AssetWriterSupport.prepareOutputURL(url)

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: AssetWriterSupport.videoSettings(pixelSize: pixelSize)
            )
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                throw RecordingError.writerFailed(L10n.t("编码器不接受视频输入", "Encoder rejected video input"))
            }
            writer.add(input)
            guard writer.startWriting() else {
                throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("AVAssetWriter 启动失败", "AVAssetWriter failed to start"))
            }
            self.writer = writer
            self.input = input
            self.outputURL = url
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let writer, let input, writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        if !firstPTS.isValid {
            firstPTS = pts
            writer.startSession(atSourceTime: pts)
        }
        guard input.isReadyForMoreMediaData else { return }

        if input.append(sampleBuffer) {
            lastPTS = pts
            frameCount += 1
        } else {
            failureMessage = writer.error?.localizedDescription ?? L10n.t("写入帧失败", "Failed to write frame")
        }
    }

    func finish() async throws -> RecordingResult {
        guard let writer, let input, let url = outputURL else {
            throw RecordingError.writerFailed(L10n.t("写入器未启动", "Writer not started"))
        }
        self.writer = nil
        self.input = nil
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
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(writer.error?.localizedDescription ?? L10n.t("视频收尾失败", "Failed to finish video"))
        }
        return AssetWriterSupport.makeResult(url: url, pixelSize: pixelSize, frameRate: frameRate,
                                             frameCount: frameCount, firstPTS: firstPTS, lastPTS: lastPTS)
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
        outputURL = nil
        firstPTS = .invalid
        lastPTS = .invalid
        failureMessage = nil
        frameCount = 0
    }
}
