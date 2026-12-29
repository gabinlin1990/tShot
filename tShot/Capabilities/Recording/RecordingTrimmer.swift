import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 录后裁剪：按 `RecordingTrim` 的各保留段把临时录屏文件裁成一个新文件（**不覆盖原文件**）。
/// - MP4（H.264 / HEVC）：AVMutableComposition 把各保留段依次拼成一条视频轨 + 音轨，再用 AVAssetExportSession 导成新 mp4（保留声音）
/// - GIF / HEIC 动图：ImageIO 读原帧与每帧延迟，只把落在保留段里的部分按段顺序重新写成同格式动图（无音轨）
/// - 区间等于全程时直接返回原 `RecordingResult`（保证「不裁剪」完全走原流程、不多一次转码）
/// - 只在临时目录写文件；失败时删掉半成品再抛错，原文件保持可用
enum RecordingTrimmer {
    /// 按各保留段裁剪 / 拼接：返回指向新临时文件的结果（全程未裁剪时原样返回）
    /// - Parameters:
    ///   - destination: 输出路径（默认在原文件同目录生成 `tShot-trim-<UUID>.<ext>`；导出 helper 传自己指定的路径）
    ///   - onProgress: 进度回调（0...1，目前只在 GIF / HEIC 动图逐帧写出时上报；可空）
    static func trimmed(_ result: RecordingResult,
                        trim: RecordingTrim,
                        format: VideoFormat,
                        destination: URL? = nil,
                        onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        let clamped = trim.clamped(to: result.duration)
        guard !clamped.isFull(duration: result.duration) else { return result }

        let destination = destination ?? result.url
            .deletingLastPathComponent()
            .appendingPathComponent("tShot-trim-\(UUID().uuidString).\(format.fileExtension)")
        do {
            switch format {
            case .mp4, .hevc:
                try await trimMP4(source: result.url, destination: destination,
                                  segments: clamped.segments, format: format)
            case .gif, .heics:
                try trimAnimatedImage(source: result.url, destination: destination,
                                      segments: clamped.segments, format: format, onProgress: onProgress)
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

    /// 按保留段重导视频（MP4 H.264 / HEVC）：各段视频 / 音轨依次接在同一条轨上（拼接），
    /// 导出用对应编码器的最高质量预设（按区间精确重编码，不按关键帧对齐）
    private static func trimMP4(source: URL, destination: URL, segments: [RecordingTrimSegment], format: VideoFormat) async throws {
        let asset = AVURLAsset(url: source)
        let assetDuration = try await asset.load(.duration).seconds

        let composition = AVMutableComposition()
        let videoSources = try await asset.loadTracks(withMediaType: .video)
        guard let videoSource = videoSources.first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingError.trimFailed(L10n.t("原录屏里没有视频轨", "The recording has no video track"))
        }
        videoTrack.preferredTransform = try await videoSource.load(.preferredTransform)

        // 音轨：有就带上，每段能插多少插多少（音频比视频短时不至于让整次导出失败）
        var audioSource: AVAssetTrack?
        var audioTrack: AVMutableCompositionTrack?
        var audioDuration: TimeInterval = 0
        if let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first {
            audioSource = sourceTrack
            audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                     preferredTrackID: kCMPersistentTrackID_Invalid)
            audioDuration = (try? await sourceTrack.load(.timeRange).duration.seconds) ?? 0
        }

        var videoCursor = CMTime.zero
        var insertedAny = false
        for segment in segments {
            let start = min(max(segment.start, 0), max(0, assetDuration - 0.01))
            let end = min(max(segment.end, start), assetDuration)
            let length = max(0, end - start)
            guard length > 0.0005 else { continue }
            let segmentCursor = videoCursor
            let videoRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                         duration: CMTime(seconds: length, preferredTimescale: 600))
            try videoTrack.insertTimeRange(videoRange, of: videoSource, at: segmentCursor)
            videoCursor = videoCursor + videoRange.duration
            insertedAny = true

            // 音轨也插在这一段的时间轴起点（和视频对齐；音频比视频短时后面留空，不挪下一段的起点）。
            // 插入失败是真实错误（不能静默导出一段没声音的视频）：显式抛错让调用方删半成品并提示
            if let audioSource, let audioTrack {
                let audioLength = min(length, max(0, audioDuration - start))
                if audioLength > 0 {
                    let audioRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                 duration: CMTime(seconds: audioLength, preferredTimescale: 600))
                    do {
                        try audioTrack.insertTimeRange(audioRange, of: audioSource, at: segmentCursor)
                    } catch {
                        throw RecordingError.trimFailed(L10n.t(
                            "拼接音轨失败：%@",
                            "Failed to splice the audio track: %@",
                            String(describing: error.localizedDescription)
                        ))
                    }
                }
            }
        }
        guard insertedAny else {
            throw RecordingError.trimFailed(L10n.t("裁剪区间为空", "The trim range is empty"))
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

    /// 按保留段重写动图（GIF / HEIC 图像序列）：读原帧 + 每帧延迟，只保留与各段重叠的部分（边界帧按重叠时长截断），
    /// 各段按时间顺序接在一起；累计时长按容器精度量化（GIF 1/100 秒；HEIC 序列 0.1 秒），循环次数沿用原动图。
    private static func trimAnimatedImage(source: URL, destination: URL, segments: [RecordingTrimSegment],
                                          format: VideoFormat,
                                          onProgress: (@Sendable (Double) -> Void)? = nil) throws {
        guard let container = AnimatedImageContainer.resolve(format) else {
            throw RecordingError.trimFailed(L10n.t("裁剪不支持 %@ 格式的动图", "Trimming does not support %@ animations", String(describing: format.displayName)))
        }
        // 不把解码结果留在 source 的 purgeable 缓存里（逐帧写盘，内存里只留当前这一帧）
        let frameOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, frameOptions) else {
            throw RecordingError.trimFailed(L10n.t("无法读取动图", "Could not read the animation"))
        }
        let count = CGImageSourceGetCount(imageSource)
        guard count > 0 else {
            throw RecordingError.trimFailed(L10n.t("动图里没有帧", "The animation has no frames"))
        }

        // 第一遍只算每帧在原时间轴上的起止（不持有 CGImage）
        var timings: [(index: Int, start: TimeInterval, end: TimeInterval)] = []
        var cursor = 0.0
        for index in 0..<count {
            let delay = frameDelay(of: imageSource, index: index, container: container)
            timings.append((index, cursor, cursor + delay))
            cursor += delay
        }

        // 第二遍只留帧序号 + 输出延迟（按容器精度计），各保留段依次拼接、累计时长不漂移
        var framePlan: [(index: Int, delayTicks: Int)] = []
        var writtenTicks = 0        // 已写入的累计单位数
        var keptBase = 0.0          // 当前保留段在输出时间轴上的起点（秒）
        for segment in segments {
            let length = max(0, segment.end - segment.start)
            guard length > 0.0005 else { continue }
            for timing in timings where timing.end > segment.start + 0.0005
                && timing.start < segment.end - 0.0005 {
                let overlapStart = max(timing.start, segment.start)
                let overlapEnd = min(timing.end, segment.end)
                guard overlapEnd - overlapStart > 0.0005 else { continue }
                let target = Int(((keptBase + overlapEnd - segment.start) / container.delayUnit).rounded())
                let delayTicks = max(1, target - writtenTicks)
                writtenTicks += delayTicks
                framePlan.append((timing.index, delayTicks))
            }
            keptBase += length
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
        for (position, frame) in framePlan.enumerated() {
            // destination 已按 framePlan.count 预声明帧数（HEICS 要求精确帧数）：解码失败必须显式抛错，
            // 不能默默少写一帧导致 finalize 失败或帧数对不上
            let added: Bool = autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(imageSource, frame.index, frameOptions) else { return false }
                let delay = Double(frame.delayTicks) * container.delayUnit
                let properties: [String: Any] = [
                    container.dictionaryKey: [
                        container.delayKey: delay,
                        container.unclampedDelayKey: delay
                    ] as [String: Any]
                ]
                CGImageDestinationAddImage(imageDestination, image, properties as CFDictionary)
                return true
            }
            guard added else {
                throw RecordingError.trimFailed(L10n.t(
                    "读取动图第 %@ 帧失败",
                    "Failed to read frame %@ of the animation",
                    String(describing: frame.index)
                ))
            }
            onProgress?(Double(position + 1) / Double(framePlan.count))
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
