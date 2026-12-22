import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// VideoFrameWriting 的 GIF 实现：ImageIO `CGImageDestination` 增量写出 256 色动图（无音轨）。
/// - 按帧 PTS 以固定采样率（`frameRate`，1...30）抽帧：只保留采样时刻之后的画面，跳过中间帧
/// - 帧延迟按累计时间量化到 1/100 秒（GIF 延迟精度），避免长录制平均帧率漂移
/// - 只把待提交的一帧（CGImage）留在内存，不攒整个录制；音频帧直接忽略
/// - 每一帧需要 `CVPixelBuffer`，由 Core Image 转成 CGImage（ScreenCaptureKit 帧自带图像缓冲）
final class GIFVideoWriter: VideoFrameWriting {
    private let ciContext = CIContext()
    private var destination: CGImageDestination?
    private var outputURL: URL?
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultGIFSampleRate
    private var firstPTS: Double?
    private var nextSampleTime: Double = 0
    private var pendingImage: CGImage?
    private var pendingPTS: Double = 0
    private var lastFrameGap: Double = 0
    /// 已写入 GIF 的累计时长（1/100 秒），用来把下一帧延迟量化成不漂移的整数厘秒
    private var writtenCentiseconds = 0
    private var failureMessage: String?

    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    var isReadyForMoreMediaData: Bool { destination != nil }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        cancel()
        guard format == .gif else {
            throw RecordingError.writerFailed(
                L10n.t("GIF 写入器不支持 \(format.displayName) 格式", "GIF writer does not support \(format.displayName)")
            )
        }
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedGIFSampleRate(frameRate)

        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw RecordingError.writerFailed(
                    L10n.t("无法覆盖目标文件：\(error.localizedDescription)", "Could not overwrite the target file: \(error.localizedDescription)")
                )
            }
        }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.gif.identifier as CFString, 0, nil
        ) else {
            throw RecordingError.writerFailed(L10n.t("无法创建 GIF 写入器", "Could not create GIF writer"))
        }
        // 循环次数 0 = 无限循环
        let properties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0] as [CFString: Any]
        ]
        CGImageDestinationSetProperties(destination, properties as CFDictionary)

        self.destination = destination
        self.outputURL = url
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard destination != nil, failureMessage == nil else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }
        let time = pts.seconds
        let interval = 1.0 / Double(frameRate)
        let tolerance = 0.0005

        // 按固定采样网格决定这一帧要不要留：网格锚定在第一帧 PTS 上
        if firstPTS != nil {
            guard time + tolerance >= nextSampleTime else { return }
            while nextSampleTime <= time + tolerance {
                nextSampleTime += interval
            }
        } else {
            firstPTS = time
            nextSampleTime = time + interval
        }

        guard let image = makeImage(from: sampleBuffer) else {
            failureMessage = L10n.t("GIF 帧缺少图像缓冲或转换失败", "GIF frame is missing an image buffer or could not be converted")
            return
        }

        if let pendingImage, let firstPTS {
            // 上一帧的显示时长 = 到当前选中帧的时间差；按累计厘秒取整保证总时长不漂移
            let targetCentiseconds = Int(((time - firstPTS) * 100.0).rounded())
            let delayCentiseconds = max(1, targetCentiseconds - writtenCentiseconds)
            let gap = time - pendingPTS
            if gap > 0 { lastFrameGap = gap }
            guard addFrame(pendingImage, delayCentiseconds: delayCentiseconds) else { return }
        }

        pendingImage = image
        pendingPTS = time
    }

    /// GIF 没有音轨：忽略所有音频帧（includesAudio 也按 false 处理）
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {}

    func finish() async throws -> RecordingResult {
        guard let destination, let url = outputURL else {
            throw RecordingError.writerFailed(L10n.t("写入器未启动", "Writer not started"))
        }
        if let failureMessage {
            cleanup()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(failureMessage)
        }
        guard pendingImage != nil || frameCount > 0 else {
            cleanup()
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.emptyRecording
        }

        if let pendingImage {
            let nominal = 1.0 / Double(frameRate)
            // 源帧率低于采样率时，末帧按实际帧间隔停留，避免成片比录制时长短
            let finalGap = min(max(nominal, lastFrameGap), 0.5)
            let finalDelayCentiseconds = max(1, Int((finalGap * 100.0).rounded()))
            guard addFrame(pendingImage, delayCentiseconds: finalDelayCentiseconds) else {
                cleanup()
                try? FileManager.default.removeItem(at: url)
                throw RecordingError.writerFailed(failureMessage ?? L10n.t("GIF 收尾失败", "Failed to finish GIF"))
            }
        }

        let finalized = CGImageDestinationFinalize(destination)
        let duration = Double(writtenCentiseconds) / 100.0
        let totalFrames = frameCount
        let finalPixelSize = pixelSize
        cleanup()
        guard finalized else {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(L10n.t("GIF 收尾失败", "Failed to finish GIF"))
        }
        return RecordingResult(url: url, duration: duration, frameCount: totalFrames,
                               pixelSize: finalPixelSize, audioFrameCount: 0)
    }

    func cancel() {
        // 不调用 Finalize：先释放 destination，再丢弃半成品文件
        let url = outputURL
        destination = nil
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
        outputURL = nil
        pixelSize = RecordingPixelSize(width: 0, height: 0)
        frameRate = RecordingGeometry.defaultGIFSampleRate
        firstPTS = nil
        nextSampleTime = 0
        pendingImage = nil
        pendingPTS = 0
        lastFrameGap = 0
        writtenCentiseconds = 0
        failureMessage = nil
        frameCount = 0
        audioFrameCount = 0
    }

    // MARK: - 内部

    private func makeImage(from sampleBuffer: CMSampleBuffer) -> CGImage? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard !extent.isEmpty else { return nil }
        return ciContext.createCGImage(ciImage, from: extent)
    }

    @discardableResult
    private func addFrame(_ image: CGImage, delayCentiseconds: Int) -> Bool {
        guard let destination, failureMessage == nil else { return false }
        let delay = Double(delayCentiseconds) / 100.0
        let properties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay
            ] as [CFString: Any]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        writtenCentiseconds += delayCentiseconds
        frameCount += 1
        return true
    }

    private func cleanup() {
        destination = nil
        outputURL = nil
        pixelSize = RecordingPixelSize(width: 0, height: 0)
        frameRate = RecordingGeometry.defaultGIFSampleRate
        firstPTS = nil
        nextSampleTime = 0
        pendingImage = nil
        pendingPTS = 0
        lastFrameGap = 0
        writtenCentiseconds = 0
        failureMessage = nil
        frameCount = 0
        audioFrameCount = 0
    }
}
