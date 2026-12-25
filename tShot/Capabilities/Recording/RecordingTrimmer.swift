import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 录后裁剪：按 `RecordingTrim` 区间把临时录屏文件裁成一个新文件（**不覆盖原文件**）。
/// - MP4（H.264 / HEVC）：AVMutableComposition 按区间拼出视频轨 + 音轨，再用 AVAssetExportSession 导成新 mp4（保留声音）
/// - GIF / HEIC 动图：ImageIO 读原帧与每帧延迟，只把落在区间里的那部分重新写成同格式动图（无音轨）
/// - 区间等于全程时直接返回原 `RecordingResult`（保证「不裁剪」完全走原流程、不多一次转码）
/// - 只在临时目录写文件；失败时删掉半成品再抛错，原文件保持可用
enum RecordingTrimmer {
    /// 按区间裁剪：返回指向新临时文件的结果（区间 = 全程时原样返回）
    static func trimmed(_ result: RecordingResult,
                        trim: RecordingTrim,
                        format: VideoFormat) async throws -> RecordingResult {
        let clamped = trim.clamped(to: result.duration)
        guard !clamped.isFull(duration: result.duration) else { return result }

        let destination = result.url
            .deletingLastPathComponent()
            .appendingPathComponent("tShot-trim-\(UUID().uuidString).\(format.fileExtension)")
        do {
            switch format {
            case .mp4, .hevc:
                try await trimMP4(source: result.url, destination: destination,
                                  start: clamped.start, end: clamped.end, format: format)
            case .gif, .heics:
                try trimAnimatedImage(source: result.url, destination: destination,
                                      start: clamped.start, end: clamped.end, format: format)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let recordingError = error as? RecordingError { throw recordingError }
            throw RecordingError.trimFailed(error.localizedDescription)
        }
        return RecordingResult(
            url: destination,
            duration: clamped.duration,
            frameCount: clamped.estimatedFrameCount(totalFrames: result.frameCount, totalDuration: result.duration),
            pixelSize: result.pixelSize,
            audioFrameCount: format.supportsAudio ? result.audioFrameCount : 0
        )
    }

    // MARK: - MP4（AVFoundation）

    /// 按区间重导视频（MP4 H.264 / HEVC）：视频轨 + （有就带上的）音轨，
    /// 导出用对应编码器的最高质量预设（按区间精确重编码，不按关键帧对齐）
    private static func trimMP4(source: URL, destination: URL, start: TimeInterval, end: TimeInterval, format: VideoFormat) async throws {
        let asset = AVURLAsset(url: source)
        let assetDuration = try await asset.load(.duration).seconds
        let rangeStart = min(max(start, 0), max(0, assetDuration - 0.01))
        let rangeEnd = min(max(end, rangeStart), assetDuration)
        let rangeDuration = max(0, rangeEnd - rangeStart)
        guard rangeDuration > 0 else {
            throw RecordingError.trimFailed(L10n.t("裁剪区间为空", "The trim range is empty"))
        }
        let timeRange = CMTimeRange(start: CMTime(seconds: rangeStart, preferredTimescale: 600),
                                    duration: CMTime(seconds: rangeDuration, preferredTimescale: 600))

        let composition = AVMutableComposition()
        let videoSources = try await asset.loadTracks(withMediaType: .video)
        guard let videoSource = videoSources.first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingError.trimFailed(L10n.t("原录屏里没有视频轨", "The recording has no video track"))
        }
        try videoTrack.insertTimeRange(timeRange, of: videoSource, at: .zero)
        videoTrack.preferredTransform = try await videoSource.load(.preferredTransform)

        // 音轨：能插多少插多少（音频比视频短时不至于让整次导出失败）
        if let audioSource = try await asset.loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                        preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioSource.load(.timeRange).duration.seconds
            let audioRange = min(rangeDuration, max(0, audioDuration - rangeStart))
            if audioRange > 0 {
                let audioTimeRange = CMTimeRange(start: CMTime(seconds: rangeStart, preferredTimescale: 600),
                                                 duration: CMTime(seconds: audioRange, preferredTimescale: 600))
                try? audioTrack.insertTimeRange(audioTimeRange, of: audioSource, at: .zero)
            }
        }

        // 导出：AVAssetExportSession 要求目标文件不存在
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        // HEVC 源用 HEVC 预设重编码（最高质量预设会导成 H.264）；容器同为 .mp4
        let presetName = format == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: presetName) else {
            throw RecordingError.trimFailed(L10n.t("无法创建视频导出会话", "Could not create the video export session"))
        }
        session.outputURL = destination
        session.outputFileType = .mp4
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            throw RecordingError.trimFailed(session.error?.localizedDescription
                ?? L10n.t("视频导出未完成", "The video export did not complete"))
        }
    }

    // MARK: - 动图（GIF / HEIC 图像序列，ImageIO）

    /// 按区间重写动图（GIF / HEIC 图像序列）：读原帧 + 每帧延迟，只保留与区间重叠的部分（边界帧按重叠时长截断），
    /// 累计时长按容器精度量化（GIF 1/100 秒；HEIC 序列 0.1 秒），循环次数沿用原动图。
    private static func trimAnimatedImage(source: URL, destination: URL, start: TimeInterval, end: TimeInterval, format: VideoFormat) throws {
        guard let container = AnimatedImageContainer.resolve(format) else {
            throw RecordingError.trimFailed(L10n.t("裁剪不支持 %@ 格式的动图", "Trimming does not support %@ animations", String(describing: format.displayName)))
        }
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw RecordingError.trimFailed(L10n.t("无法读取动图", "Could not read the animation"))
        }
        let count = CGImageSourceGetCount(imageSource)
        guard count > 0 else {
            throw RecordingError.trimFailed(L10n.t("动图里没有帧", "The animation has no frames"))
        }

        // 第一遍只留帧序号 + 延迟（不持有 CGImage）；第二遍再逐帧解码、写入、立刻释放，
        // 长动图不再把整段帧同时攒在内存里
        var framePlan: [(index: Int, delayTicks: Int)] = []
        var cursor = 0.0        // 原动图的时间轴（秒）
        var written = 0         // 已写入的累计单位数（按容器精度，保证总时长不漂移）
        for index in 0..<count {
            let delay = frameDelay(of: imageSource, index: index, container: container)
            let frameStart = cursor
            let frameEnd = cursor + delay
            cursor = frameEnd
            let overlapStart = max(frameStart, start)
            let overlapEnd = min(frameEnd, end)
            guard overlapEnd - overlapStart > 0.0005 else { continue }
            let target = Int(((overlapEnd - start) / container.delayUnit).rounded())
            let delayTicks = max(1, target - written)
            written += delayTicks
            framePlan.append((index, delayTicks))
        }
        guard !framePlan.isEmpty else {
            throw RecordingError.trimFailed(L10n.t("裁剪区间里没有动图帧", "No animation frames in the trim range"))
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        guard let imageDestination = CGImageDestinationCreateWithURL(
            destination as CFURL, container.typeIdentifier, framePlan.count, nil
        ) else {
            throw RecordingError.trimFailed(L10n.t("无法创建动图写入器", "Could not create the animation writer"))
        }
        // 循环次数沿用原动图（读不到就 0 = 无限循环）
        let loopCount = loopCount(of: imageSource, container: container) ?? 0
        CGImageDestinationSetProperties(imageDestination, [
            container.dictionaryKey: [container.loopKey: loopCount] as [String: Any]
        ] as CFDictionary)
        for frame in framePlan {
            autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(imageSource, frame.index, nil) else { return }
                let delay = Double(frame.delayTicks) * container.delayUnit
                let properties: [String: Any] = [
                    container.dictionaryKey: [
                        container.delayKey: delay,
                        container.unclampedDelayKey: delay
                    ] as [String: Any]
                ]
                CGImageDestinationAddImage(imageDestination, image, properties as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(imageDestination) else {
            throw RecordingError.trimFailed(L10n.t("动图收尾失败", "Failed to finish the animation"))
        }
    }

    /// 源动图第 index 帧的延迟（秒）；读不到按 0.1 秒（GIF 没有延迟时浏览器默认值）
    private static func frameDelay(of source: CGImageSource, index: Int, container: AnimatedImageContainer) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any],
              let containerProps = properties[container.dictionaryKey] as? [String: Any] else { return 0.1 }
        let unclamped = (containerProps[container.unclampedDelayKey] as? NSNumber)?.doubleValue
        let clamped = (containerProps[container.delayKey] as? NSNumber)?.doubleValue
        let delay = unclamped ?? clamped ?? 0.1
        return delay > 0 ? delay : 0.1
    }

    /// 源动图的循环次数（0 = 无限循环）；读不到返回 nil
    private static func loopCount(of source: CGImageSource, container: AnimatedImageContainer) -> Int? {
        guard let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any],
              let containerProps = properties[container.dictionaryKey] as? [String: Any] else { return nil }
        return (containerProps[container.loopKey] as? NSNumber)?.intValue
    }
}
