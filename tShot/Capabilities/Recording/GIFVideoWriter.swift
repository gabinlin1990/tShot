import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 动图容器规格（GIF / HEIC 图像序列）：ImageIO 类型、属性字典键、延迟 / 循环键与时间量化单位。
/// 写入（AnimatedImageVideoWriter）与录后裁剪（RecordingTrimmer）共用这一份，读写的键不会对不上。
struct AnimatedImageContainer {
    let typeIdentifier: CFString
    let dictionaryKey: String
    let delayKey: String
    let unclampedDelayKey: String
    let loopKey: String
    /// 一帧延迟的量化单位（秒）：GIF = 0.01（1/100 秒）；HEIC 序列 = 0.1（每帧最短 0.1 秒）
    let delayUnit: Double
    /// 能否边录边写（创建 destination 时帧数填 0）：GIF 可以；HEICS 必须在创建时给出精确帧数，只能先暂存每帧
    let streamsDirectly: Bool

    static let gif = AnimatedImageContainer(
        typeIdentifier: UTType.gif.identifier as CFString,
        dictionaryKey: kCGImagePropertyGIFDictionary as String,
        delayKey: kCGImagePropertyGIFDelayTime as String,
        unclampedDelayKey: kCGImagePropertyGIFUnclampedDelayTime as String,
        loopKey: kCGImagePropertyGIFLoopCount as String,
        delayUnit: 0.01,
        streamsDirectly: true
    )

    static let heics = AnimatedImageContainer(
        typeIdentifier: (UTType(filenameExtension: "heics")?.identifier ?? "public.heics") as CFString,
        dictionaryKey: kCGImagePropertyHEICSDictionary as String,
        delayKey: kCGImagePropertyHEICSDelayTime as String,
        unclampedDelayKey: kCGImagePropertyHEICSUnclampedDelayTime as String,
        loopKey: kCGImagePropertyHEICSLoopCount as String,
        delayUnit: 0.1,
        streamsDirectly: false
    )

    /// 按格式取动图容器；视频格式（MP4 / HEVC）不走 ImageIO，返回 nil
    static func resolve(_ format: VideoFormat) -> AnimatedImageContainer? {
        switch format {
        case .gif: return .gif
        case .heics: return .heics
        case .mp4, .hevc: return nil
        }
    }
}

/// VideoFrameWriting 的动图实现（GIF / HEIC 图像序列）：ImageIO 增量写出（无音轨）。
/// - 按帧 PTS 以固定采样率（`frameRate`：GIF 1...30 / HEIC 1...10）抽帧：只保留采样时刻之后的画面，跳过中间帧
/// - 帧延迟按累计时间量化到容器精度（GIF 1/100 秒；HEIC 序列 0.1 秒），避免长录制平均帧率漂移
/// - GIF：边录边写进 `CGImageDestination`；HEIC 序列创建时必须给出精确帧数，
///   所以录制期间先把每帧压成 Still HEIC（体积小）暂存，收尾时再按精确帧数一次性写成 `.heics`
/// - 只把待提交的一帧（CGImage）留在内存，不攒整段原始帧；音频帧直接忽略
/// - 每一帧需要 `CVPixelBuffer`，由 Core Image 转成 CGImage（ScreenCaptureKit 帧自带图像缓冲）
final class AnimatedImageVideoWriter: VideoFrameWriting {
    private let ciContext = CIContext()
    private var destination: CGImageDestination?
    private var container: AnimatedImageContainer?
    private var outputURL: URL?
    private var isStarted = false
    private var pixelSize = RecordingPixelSize(width: 0, height: 0)
    private var frameRate = RecordingGeometry.defaultGIFSampleRate
    private var firstPTS: Double?
    private var nextSampleTime: Double = 0
    private var pendingImage: CGImage?
    private var pendingPTS: Double = 0
    private var lastFrameGap: Double = 0
    /// 已写入动图的累计时长（按容器的 delayUnit 计），用来把下一帧延迟量化成不漂移的整数份
    private var writtenTicks = 0
    /// HEIC 序列的暂存帧（Still HEIC 压缩数据 + 延迟单位数）；GIF 不走这里
    private var bufferedFrames: [(data: Data, delayTicks: Int)] = []
    private var failureMessage: String?

    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    var isReadyForMoreMediaData: Bool { isStarted }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        cancel()
        guard let container = AnimatedImageContainer.resolve(format) else {
            throw RecordingError.writerFailed(
                L10n.t("动图写入器不支持 %@ 格式", "Animation writer does not support %@", String(describing: (format.displayName)))
            )
        }
        self.container = container
        self.pixelSize = pixelSize
        self.frameRate = RecordingGeometry.normalizedSampleRate(frameRate, format: format)

        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw RecordingError.writerFailed(
                    L10n.t("无法覆盖目标文件：%@", "Could not overwrite the target file: %@", String(describing: (error.localizedDescription)))
                )
            }
        }
        if container.streamsDirectly {
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL, container.typeIdentifier, 0, nil
            ) else {
                throw RecordingError.writerFailed(L10n.t("无法创建动图写入器", "Could not create the animation writer"))
            }
            // 循环次数 0 = 无限循环
            let properties: [String: Any] = [
                container.dictionaryKey: [container.loopKey: 0] as [String: Any]
            ]
            CGImageDestinationSetProperties(destination, properties as CFDictionary)
            self.destination = destination
        }
        self.outputURL = url
        self.isStarted = true
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard isStarted, failureMessage == nil, let container else { return }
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
            failureMessage = L10n.t("动图帧缺少图像缓冲或转换失败", "Animation frame is missing an image buffer or could not be converted")
            return
        }

        if let pendingImage, let firstPTS {
            // 上一帧的显示时长 = 到当前选中帧的时间差；按累计单位取整保证总时长不漂移
            let targetTicks = Int(((time - firstPTS) / container.delayUnit).rounded())
            let delayTicks = max(1, targetTicks - writtenTicks)
            let gap = time - pendingPTS
            if gap > 0 { lastFrameGap = gap }
            guard emitFrame(pendingImage, delayTicks: delayTicks) else { return }
        }

        pendingImage = image
        pendingPTS = time
    }

    /// 动图没有音轨：忽略所有音频帧（includesAudio 也按 false 处理）
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {}

    func finish() async throws -> RecordingResult {
        guard isStarted, let url = outputURL, let container else {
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
            let finalDelayTicks = max(1, Int((finalGap / container.delayUnit).rounded()))
            guard emitFrame(pendingImage, delayTicks: finalDelayTicks) else {
                let message = failureMessage
                cleanup()
                try? FileManager.default.removeItem(at: url)
                throw RecordingError.writerFailed(message ?? L10n.t("动图收尾失败", "Failed to finish the animation"))
            }
        }

        let finalized: Bool
        if let destination {
            finalized = CGImageDestinationFinalize(destination)
        } else {
            finalized = writeBufferedHEICS(container: container, to: url)
        }
        let duration = Double(writtenTicks) * container.delayUnit
        let totalFrames = frameCount
        let finalPixelSize = pixelSize
        cleanup()
        guard finalized else {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.writerFailed(L10n.t("动图收尾失败", "Failed to finish the animation"))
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
        isStarted = false
        container = nil
        pixelSize = RecordingPixelSize(width: 0, height: 0)
        frameRate = RecordingGeometry.defaultGIFSampleRate
        firstPTS = nil
        nextSampleTime = 0
        pendingImage = nil
        pendingPTS = 0
        lastFrameGap = 0
        writtenTicks = 0
        bufferedFrames.removeAll()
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

    /// 记下一帧：GIF 直接写进 destination；HEIC 序列先压成 Still HEIC 暂存
    @discardableResult
    private func emitFrame(_ image: CGImage, delayTicks: Int) -> Bool {
        guard let container, failureMessage == nil else { return false }
        if let destination {
            return addFrame(image, delayTicks: delayTicks, to: destination, container: container)
        }
        guard let data = encodeStillHEIC(image) else {
            failureMessage = L10n.t("HEIC 动图帧编码失败", "Failed to encode a HEIC frame")
            return false
        }
        bufferedFrames.append((data, delayTicks))
        writtenTicks += delayTicks
        frameCount += 1
        return true
    }

    @discardableResult
    private func addFrame(_ image: CGImage, delayTicks: Int, to destination: CGImageDestination, container: AnimatedImageContainer) -> Bool {
        let delay = Double(delayTicks) * container.delayUnit
        let properties: [String: Any] = [
            container.dictionaryKey: [
                container.delayKey: delay,
                container.unclampedDelayKey: delay
            ] as [String: Any]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        writtenTicks += delayTicks
        frameCount += 1
        return true
    }

    /// 单帧压成 Still HEIC（HEICS 只能按精确帧数创建，先把每帧压小暂存）
    private func encodeStillHEIC(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let stillDestination = CGImageDestinationCreateWithData(
            data, UTType.heic.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(stillDestination, image, nil)
        guard CGImageDestinationFinalize(stillDestination) else { return nil }
        return data as Data
    }

    /// 收尾：按暂存帧数（精确）创建 HEICS，逐帧解码后按延迟写进去
    private func writeBufferedHEICS(container: AnimatedImageContainer, to url: URL) -> Bool {
        let frames = bufferedFrames
        bufferedFrames.removeAll()
        guard !frames.isEmpty,
              let heicsDestination = CGImageDestinationCreateWithURL(
                  url as CFURL, container.typeIdentifier, frames.count, nil
              ) else { return false }
        let loopProperties: [String: Any] = [
            container.dictionaryKey: [container.loopKey: 0] as [String: Any]
        ]
        CGImageDestinationSetProperties(heicsDestination, loopProperties as CFDictionary)
        let decodeOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        for frame in frames {
            guard let source = CGImageSourceCreateWithData(frame.data as CFData, decodeOptions),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
            let delay = Double(frame.delayTicks) * container.delayUnit
            let properties: [String: Any] = [
                container.dictionaryKey: [
                    container.delayKey: delay,
                    container.unclampedDelayKey: delay
                ] as [String: Any]
            ]
            CGImageDestinationAddImage(heicsDestination, image, properties as CFDictionary)
        }
        return CGImageDestinationFinalize(heicsDestination)
    }

    private func cleanup() {
        destination = nil
        outputURL = nil
        isStarted = false
        container = nil
        pixelSize = RecordingPixelSize(width: 0, height: 0)
        frameRate = RecordingGeometry.defaultGIFSampleRate
        firstPTS = nil
        nextSampleTime = 0
        pendingImage = nil
        pendingPTS = 0
        lastFrameGap = 0
        writtenTicks = 0
        bufferedFrames.removeAll()
        failureMessage = nil
        frameCount = 0
        audioFrameCount = 0
    }
}
