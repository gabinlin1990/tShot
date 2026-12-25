import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let tb = TestBed("RecordingTrimExportTests.swift")

// 录后裁剪的真实导出单测：
// - GIF：用 AnimatedImageVideoWriter 造一段 1 秒动图 → RecordingTrimmer 裁区间 → 用 ImageIO 读回帧数与总时长
// - MP4：用 AVAssetWriter 造一段「视频 + 音轨」的 mp4 → RecordingTrimmer 裁区间 →
//        检查新文件时长、视频轨、**音轨仍在**（音轨保留是验收点）
// - 区间 = 全程时原样返回（不转码、不复制文件）

/// 把 async 操作跑完拿回结果（单测入口是同步顶层代码，用信号量桥接）
private func rteRun<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error> = .failure(RecordingError.notRecording)
    Task {
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()
    return result
}

// MARK: - 造测试素材

private func rtePixelBuffer(width: Int, height: Int, gray: UInt8) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferCGImageCompatibilityKey: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey: true
    ]
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let pointer = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        let row = pointer + y * bytesPerRow
        for x in 0..<width {
            let pixel = row + x * 4
            pixel[0] = gray
            pixel[1] = gray
            pixel[2] = gray
            pixel[3] = 255
        }
    }
    return buffer
}

/// 带真实图像缓冲的测试帧（AnimatedImageVideoWriter 需要 CVPixelBuffer）
private func rteImageSampleBuffer(ptsSeconds: Double, width: Int = 8, height: Int = 8, gray: UInt8 = 128) -> CMSampleBuffer? {
    guard let pixelBuffer = rtePixelBuffer(width: width, height: height, gray: gray) else { return nil }
    var formatDescription: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                       imageBuffer: pixelBuffer,
                                                       formatDescriptionOut: &formatDescription) == noErr,
          let format = formatDescription else { return nil }
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 60),
        presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                          imageBuffer: pixelBuffer,
                                                          formatDescription: format,
                                                          sampleTiming: &timing,
                                                          sampleBufferOut: &sampleBuffer)
    return status == noErr ? sampleBuffer : nil
}

/// 造一段 frames 帧 × 0.1 秒的 GIF（默认 10 帧 = 1.0 秒，10 fps）
private func rteMakeGIF(at url: URL, frames: Int = 10) throws {
    let writer = AnimatedImageVideoWriter()
    try writer.start(writingTo: url, pixelSize: RecordingPixelSize(width: 8, height: 8),
                     frameRate: 10, includesAudio: false, format: .gif)
    for index in 0..<frames {
        guard let buffer = rteImageSampleBuffer(ptsSeconds: Double(index) / 10.0, gray: UInt8((index * 20) % 256)) else {
            throw RecordingError.writerFailed("测试 GIF 帧构造失败")
        }
        writer.append(buffer)
    }
    _ = rteRun { try await writer.finish() }
}

/// 读回 GIF 的帧数与各帧延迟合计
private func rteReadGIF(_ url: URL) -> (frames: Int, totalDelay: Double, loopCount: Int?) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (0, 0, nil) }
    let count = CGImageSourceGetCount(source)
    var total = 0.0
    for index in 0..<count {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0
        total += delay
    }
    let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    let containerGIF = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    let loop = (containerGIF?[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue
    return (count, total, loop)
}

/// 造一段「视频（默认 H.264，可传 .hevc）+ AAC 音轨」的 mp4（视频 15 fps、音频 48kHz 立体声，音视频交替写入避免互等）
private func rteMakeMovie(at url: URL, duration: Double, includesAudio: Bool, codec: AVVideoCodecType = .h264) throws {
    let width = 64
    let height = 48
    let fps = 15
    let audioChunkFrames = 4800        // 0.1 秒 @48kHz

    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height
    ])
    videoInput.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: videoInput,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
    )
    tb.expect(writer.canAdd(videoInput), "可以加视频输入")
    writer.add(videoInput)

    var audioInput: AVAssetWriterInput?
    if includesAudio {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ])
        input.expectsMediaDataInRealTime = false
        tb.expect(writer.canAdd(input), "可以加音频输入")
        writer.add(input)
        audioInput = input
    }

    guard writer.startWriting() else {
        throw writer.error ?? RecordingError.writerFailed("测试 mp4 开写失败")
    }
    writer.startSession(atSourceTime: .zero)

    /// 等输入 ready（最多 5 秒），超时算失败
    func waitReady(_ input: AVAssetWriterInput) -> Bool {
        var waited = 0
        while !input.isReadyForMoreMediaData && waited < 5_000_000 {
            usleep(1_000)
            waited += 1_000
        }
        return input.isReadyForMoreMediaData
    }

    let totalVideoFrames = Int((duration * Double(fps)).rounded())
    let totalAudioChunks = includesAudio ? Int((duration / 0.1).rounded()) : 0
    // 两路输入**各自按时间顺序**写完：先视频帧、再音频块（AVAssetWriter 内部会自己按时间交错落盘）。
    // 原来按时间轴交替 append 时，视频编码器偶发不再 ready（`isReadyForMoreMediaData` 一直为 false，
    // 等待超时提前收尾 → 生成的 mp4 只有 1.4~1.9 秒），测试跟着随机失败；分开写完 50/50 稳定。
    for frame in 0..<totalVideoFrames {
        guard waitReady(videoInput) else { break }
        guard let buffer = rtePixelBuffer(width: width, height: height, gray: UInt8((frame * 8) % 256)) else {
            throw RecordingError.writerFailed("测试视频帧构造失败")
        }
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    if let audioInput {
        for index in 0..<totalAudioChunks {
            guard waitReady(audioInput) else { break }
            var samples = [Float](repeating: 0, count: audioChunkFrames)
            for sampleIndex in 0..<audioChunkFrames {
                samples[sampleIndex] = sinf(Float(sampleIndex) * 0.05) * 0.2
            }
            let chunk = RecordingAudioChunk(left: samples, right: samples)
            let pts = CMTime(value: CMTimeValue(index * audioChunkFrames), timescale: 48_000)
            if let buffer = RecordingAudioPCM.makeSampleBuffer(chunk, pts: pts) {
                audioInput.append(buffer)
            }
        }
    }
    videoInput.markAsFinished()
    audioInput?.markAsFinished()

    let semaphore = DispatchSemaphore(value: 0)
    writer.finishWriting { semaphore.signal() }
    semaphore.wait()
    guard writer.status == .completed else {
        throw writer.error ?? RecordingError.writerFailed("测试 mp4 收尾失败")
    }
}

/// 读回 mp4 的时长与轨道情况
private func rteInspectMovie(_ url: URL) -> (duration: Double, videoTracks: Int, audioTracks: Int) {
    let result = rteRun { () async throws -> (Double, Int, Int) in
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video).count
        let audio = try await asset.loadTracks(withMediaType: .audio).count
        return (duration, video, audio)
    }
    switch result {
    case .success(let value): return (value.0, value.1, value.2)
    case .failure: return (0, 0, 0)
    }
}

/// 读回 mp4 视频轨的编码 FourCC（H.264 = avc1 / HEVC = hvc1；读不到返回 nil）
private func rteVideoSubtype(_ url: URL) -> String? {
    let result = rteRun { () async throws -> String? in
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let description = try await track.load(.formatDescriptions).first else { return nil }
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        let bytes: [UInt8] = [
            UInt8((subtype >> 24) & 0xFF), UInt8((subtype >> 16) & 0xFF),
            UInt8((subtype >> 8) & 0xFF), UInt8(subtype & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii)
    }
    if case .success(let value) = result { return value }
    return nil
}

/// 造一段 10 帧 × 0.1 秒 = 1.0 秒的动图（10 fps；GIF 或 HEIC 图像序列）
private func rteMakeAnimation(at url: URL, format: VideoFormat) throws {
    let writer = AnimatedImageVideoWriter()
    try writer.start(writingTo: url, pixelSize: RecordingPixelSize(width: 8, height: 8),
                     frameRate: 10, includesAudio: false, format: format)
    for index in 0..<10 {
        guard let buffer = rteImageSampleBuffer(ptsSeconds: Double(index) / 10.0, gray: UInt8(index * 20)) else {
            throw RecordingError.writerFailed("测试动图帧构造失败")
        }
        writer.append(buffer)
    }
    _ = rteRun { try await writer.finish() }
}

/// 读回动图（GIF / HEIC 图像序列）的帧数与各帧延迟合计
private func rteReadAnimation(_ url: URL, format: VideoFormat) -> (frames: Int, totalDelay: Double, loopCount: Int?) {
    guard let container = AnimatedImageContainer.resolve(format),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (0, 0, nil) }
    let count = CGImageSourceGetCount(source)
    var total = 0.0
    for index in 0..<count {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let frame = properties?[container.dictionaryKey] as? [String: Any]
        let delay = (frame?[container.unclampedDelayKey] as? NSNumber)?.doubleValue
            ?? (frame?[container.delayKey] as? NSNumber)?.doubleValue ?? 0
        total += delay
    }
    let containerProps = CGImageSourceCopyProperties(source, nil) as? [String: Any]
    let containerDict = containerProps?[container.dictionaryKey] as? [String: Any]
    let loop = (containerDict?[container.loopKey] as? NSNumber)?.intValue
    return (count, total, loop)
}

func runRecordingTrimExportTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-trim-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    } catch {
        tb.expect(false, "创建测试临时目录失败：\(error)")
        print("❌ RecordingTrimExport \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }

    // MARK: GIF 裁剪（ImageIO 真实读写）
    do {
        let gifURL = root.appendingPathComponent("source.gif")
        try rteMakeGIF(at: gifURL)
        let before = rteReadGIF(gifURL)
        tb.expectEqual(before.frames, 10, "源 GIF 有 10 帧")
        tb.expectClose(before.totalDelay, 1.0, "源 GIF 总时长 1.0 秒", tolerance: 0.02)

        let source = RecordingResult(url: gifURL, duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)

        // 区间 = 全程：原样返回，不生成新文件
        if case .success(let unchanged) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: .full(duration: 1.0), format: .gif) }) {
            tb.expectEqual(unchanged.url, gifURL, "全程裁剪原样返回原文件")
        } else {
            tb.expect(false, "全程裁剪不应失败")
        }

        // 裁剪 0.2...0.7（去头 0.2 秒、去尾 0.3 秒）：剩 5 帧 / 0.5 秒
        let trim = RecordingTrim(start: 0.2, end: 0.7)
        let trimmedResult = rteRun { try await RecordingTrimmer.trimmed(source, trim: trim, format: .gif) }
        switch trimmedResult {
        case .success(let result):
            tb.expect(result.url != gifURL, "裁剪后写到新文件")
            tb.expect(FileManager.default.fileExists(atPath: gifURL.path), "原 GIF 仍在（由调用方决定何时删）")
            tb.expect(FileManager.default.fileExists(atPath: result.url.path), "裁剪后的 GIF 已落盘")
            tb.expectEqual(result.frameCount, 5, "结果帧数按区间等比换算（10 帧 → 5 帧）")
            tb.expectClose(result.duration, 0.5, "结果时长 = 裁剪区间长度", tolerance: 0.001)
            tb.expectEqual(result.audioFrameCount, 0, "GIF 没有音轨")
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 5, "裁剪后的 GIF 只有区间内的 5 帧")
            tb.expectClose(after.totalDelay, 0.5, "裁剪后的 GIF 总时长 0.5 秒", tolerance: 0.02)
            tb.expectEqual(after.loopCount, 0, "循环次数沿用原 GIF（无限循环）")
        case .failure(let error):
            tb.expect(false, "GIF 裁剪不应失败：\(error)")
        }

        // 只去头（0.3...1.0）：剩 7 帧 / 0.7 秒
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.3, end: 1.0), format: .gif) }) {
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 7, "只去头：保留 7 帧")
            tb.expectClose(after.totalDelay, 0.7, "只去头：总时长 0.7 秒", tolerance: 0.02)
        } else {
            tb.expect(false, "GIF 只去头裁剪不应失败")
        }

        // 只去尾（0.0...0.6）：剩 6 帧 / 0.6 秒
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.0, end: 0.6), format: .gif) }) {
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 6, "只去尾：保留 6 帧")
            tb.expectClose(after.totalDelay, 0.6, "只去尾：总时长 0.6 秒", tolerance: 0.02)
        } else {
            tb.expect(false, "GIF 只去尾裁剪不应失败")
        }

        // 区间短于最短保留时长（0.5 秒）会被夹到最短时长，不会裁出空 GIF
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.0, end: 0.2), format: .gif) }) {
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 5, "太短的区间被夹到最短时长（5 帧）")
            tb.expectClose(after.totalDelay, 0.5, "太短的区间被夹到最短时长（0.5 秒）", tolerance: 0.02)
        } else {
            tb.expect(false, "太短区间的 GIF 裁剪不应失败")
        }

        // 越界区间会被夹回原片：超过片长的结束时间 → 全程 → 原样返回
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0, end: 99), format: .gif) }) {
            tb.expectEqual(result.url, gifURL, "区间超出片长夹成全程 → 不裁剪")
        } else {
            tb.expect(false, "越界区间不应失败")
        }

        // 两段都短于最短时长：各自补足到最后互相重叠 → 合并成一段（[0.1, 1.0]）
        let tooShortTrim = RecordingTrim(segments: [
            RecordingTrimSegment(start: 0.1, end: 0.3),
            RecordingTrimSegment(start: 0.9, end: 0.95)
        ])
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: tooShortTrim, format: .gif) }) {
            tb.expectClose(result.duration, 0.9, "太短的多段补足后重叠合并成一段（时长 0.9 秒）", tolerance: 0.001)
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 9, "合并后 GIF 保留 9 帧")
            tb.expectClose(after.totalDelay, 0.9, "合并后 GIF 总时长 0.9 秒", tolerance: 0.02)
        } else {
            tb.expect(false, "太短多段 GIF 裁剪不应失败")
        }

        // 多段裁剪 / 拼接（2 秒 GIF，每段不短于最短 0.5 秒）：[0.2,0.9) + [1.2,1.9) → 7 + 7 帧拼成 1.4 秒
        let longGIFURL = root.appendingPathComponent("source-long.gif")
        try rteMakeGIF(at: longGIFURL, frames: 20)
        let longBefore = rteReadGIF(longGIFURL)
        tb.expectEqual(longBefore.frames, 20, "长 GIF 有 20 帧")
        tb.expectClose(longBefore.totalDelay, 2.0, "长 GIF 总时长 2.0 秒", tolerance: 0.05)
        let longSource = RecordingResult(url: longGIFURL, duration: 2.0, frameCount: 20,
                                         pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
        let multiLong = RecordingTrim(segments: [
            RecordingTrimSegment(start: 0.2, end: 0.9),
            RecordingTrimSegment(start: 1.2, end: 1.9)
        ])
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(longSource, trim: multiLong, format: .gif) }) {
            tb.expect(result.url != longGIFURL, "多段裁剪写到新文件")
            tb.expectClose(result.duration, 1.4, "多段结果时长 = 各段时长之和（0.7 + 0.7）", tolerance: 0.001)
            tb.expectEqual(result.frameCount, 14, "多段结果帧数按保留总时长等比（20 帧 × 1.4/2.0）")
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 14, "多段 GIF 共 14 帧（7 + 7 拼接）")
            tb.expectClose(after.totalDelay, 1.4, "多段 GIF 总时长 1.4 秒", tolerance: 0.05)
            tb.expectEqual(after.loopCount, 0, "多段 GIF 循环次数沿用原动图")
        } else {
            tb.expect(false, "GIF 多段裁剪不应失败")
        }

        // 多段且边界切在帧中间：[0.25,0.85) + [1.15,1.75) → 14 帧 / 1.2 秒（边界帧按重叠时长截断）
        let partialMulti = RecordingTrim(segments: [
            RecordingTrimSegment(start: 0.25, end: 0.85),
            RecordingTrimSegment(start: 1.15, end: 1.75)
        ])
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(longSource, trim: partialMulti, format: .gif) }) {
            tb.expectClose(result.duration, 1.2, "多段边界帧裁剪：时长 = 1.2 秒", tolerance: 0.001)
            let after = rteReadGIF(result.url)
            tb.expectEqual(after.frames, 14, "多段边界帧裁剪：14 帧（7 + 7）")
            tb.expectClose(after.totalDelay, 1.2, "多段边界帧裁剪：总时长 1.2 秒", tolerance: 0.05)
        } else {
            tb.expect(false, "GIF 多段边界帧裁剪不应失败")
        }
    } catch {
        tb.expect(false, "GIF 裁剪测试不应抛错：\(error)")
    }

    // MARK: MP4 裁剪（AVFoundation 真实导出，保留音轨）
    do {
        let movieURL = root.appendingPathComponent("source.mp4")
        try rteMakeMovie(at: movieURL, duration: 2.0, includesAudio: true)
        let sourceInfo = rteInspectMovie(movieURL)
        tb.expectEqual(sourceInfo.videoTracks, 1, "源 mp4 有 1 条视频轨")
        tb.expectEqual(sourceInfo.audioTracks, 1, "源 mp4 有 1 条音轨")
        tb.expectClose(sourceInfo.duration, 2.0, "源 mp4 时长 2.0 秒", tolerance: 0.2)

        let source = RecordingResult(url: movieURL, duration: sourceInfo.duration, frameCount: 30,
                                     pixelSize: RecordingPixelSize(width: 64, height: 48), audioFrameCount: 60)

        // 区间 = 全程：不转码，原样返回
        if case .success(let unchanged) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: .full(duration: source.duration), format: .mp4) }) {
            tb.expectEqual(unchanged.url, movieURL, "全程裁剪不转码，原样返回")
        } else {
            tb.expect(false, "全程裁剪不应失败")
        }

        // 裁剪 0.4...1.4（留 1 秒）
        let trim = RecordingTrim(start: 0.4, end: 1.4)
        let trimResult = rteRun { try await RecordingTrimmer.trimmed(source, trim: trim, format: .mp4) }
        switch trimResult {
        case .success(let result):
            tb.expect(result.url != movieURL, "裁剪后写到新文件")
            tb.expectEqual(result.url.pathExtension, "mp4", "裁剪后的文件仍是 mp4")
            tb.expect(FileManager.default.fileExists(atPath: movieURL.path), "原 mp4 仍在（由调用方决定何时删）")
            tb.expect(FileManager.default.fileExists(atPath: result.url.path), "裁剪后的 mp4 已落盘")
            tb.expectClose(result.duration, 1.0, "结果时长 = 裁剪区间长度", tolerance: 0.001)
            let info = rteInspectMovie(result.url)
            tb.expectEqual(info.videoTracks, 1, "裁剪后的 mp4 有 1 条视频轨")
            tb.expectEqual(info.audioTracks, 1, "裁剪后的 mp4 保留音轨")
            tb.expectClose(info.duration, 1.0, "裁剪后的 mp4 时长 1.0 秒", tolerance: 0.25)
            tb.expect(info.duration > 0.6, "裁剪后时长明显短于原来的 2 秒（实际 \(info.duration)）")
        case .failure(let error):
            tb.expect(false, "MP4 裁剪不应失败：\(error)")
        }

        // 只去尾（0...1.0）
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0, end: 1.0), format: .mp4) }) {
            let info = rteInspectMovie(result.url)
            tb.expectEqual(info.videoTracks, 1, "只去尾：视频轨在")
            tb.expectEqual(info.audioTracks, 1, "只去尾：音轨在")
            tb.expectClose(info.duration, 1.0, "只去尾：时长约 1.0 秒", tolerance: 0.25)
        } else {
            tb.expect(false, "MP4 只去尾裁剪不应失败")
        }

        // 多段裁剪 / 拼接：[0.2,0.7) + [1.2,1.7) → 拼成 1.0 秒，保留视频轨与音轨
        let multiTrim = RecordingTrim(segments: [
            RecordingTrimSegment(start: 0.2, end: 0.7),
            RecordingTrimSegment(start: 1.2, end: 1.7)
        ])
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: multiTrim, format: .mp4) }) {
            tb.expect(result.url != movieURL, "多段裁剪写到新文件")
            tb.expectEqual(result.url.pathExtension, "mp4", "多段裁剪后的文件仍是 mp4")
            tb.expect(FileManager.default.fileExists(atPath: movieURL.path), "多段裁剪原 mp4 仍在（由调用方决定何时删）")
            tb.expectClose(result.duration, 1.0, "多段结果时长 = 各段时长之和（0.5 + 0.5）", tolerance: 0.001)
            tb.expectEqual(result.frameCount, 15, "多段结果帧数按保留总时长等比（30 帧 × 1.0/2.0）")
            let info = rteInspectMovie(result.url)
            tb.expectEqual(info.videoTracks, 1, "多段裁剪后的 mp4 有 1 条视频轨")
            tb.expectEqual(info.audioTracks, 1, "多段裁剪后的 mp4 保留音轨")
            tb.expectClose(info.duration, 1.0, "多段裁剪后的 mp4 时长约 1.0 秒（两段拼在一起）", tolerance: 0.3)
        } else {
            tb.expect(false, "MP4 多段裁剪不应失败")
        }

        // 没有音轨的 mp4 也能裁（旧录制 / 未开声音）
        let silentURL = root.appendingPathComponent("silent.mp4")
        try rteMakeMovie(at: silentURL, duration: 1.5, includesAudio: false)
        let silent = RecordingResult(url: silentURL, duration: 1.5, frameCount: 22,
                                     pixelSize: RecordingPixelSize(width: 64, height: 48), audioFrameCount: 0)
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(silent, trim: RecordingTrim(start: 0.5, end: 1.0), format: .mp4) }) {
            let info = rteInspectMovie(result.url)
            tb.expectEqual(info.videoTracks, 1, "无音轨源：视频轨在")
            tb.expectEqual(info.audioTracks, 0, "无音轨源：不会凭空多出音轨")
            tb.expectClose(info.duration, 0.5, "无音轨源：时长约 0.5 秒", tolerance: 0.25)
        } else {
            tb.expect(false, "无音轨 mp4 裁剪不应失败")
        }
    } catch {
        tb.expect(false, "MP4 裁剪测试不应抛错：\(error)")
    }

    // MARK: HEIC 动图裁剪（ImageIO 真实读写，延迟按 0.1 秒量化）
    do {
        let heicsURL = root.appendingPathComponent("source.heics")
        try rteMakeAnimation(at: heicsURL, format: .heics)
        let before = rteReadAnimation(heicsURL, format: .heics)
        tb.expectEqual(before.frames, 10, "源 HEIC 动图有 10 帧")
        tb.expectClose(before.totalDelay, 1.0, "源 HEIC 动图总时长 1.0 秒", tolerance: 0.02)

        let source = RecordingResult(url: heicsURL, duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
        let trim = RecordingTrim(start: 0.2, end: 0.7)
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: trim, format: .heics) }) {
            tb.expect(result.url != heicsURL, "HEIC 动图裁剪写到新文件")
            tb.expectEqual(result.url.pathExtension, "heics", "裁剪后的文件仍是 heics")
            tb.expectEqual(result.audioFrameCount, 0, "HEIC 动图没有音轨")
            let after = rteReadAnimation(result.url, format: .heics)
            tb.expectEqual(after.frames, 5, "裁剪后的 HEIC 动图只有区间内的 5 帧")
            tb.expectClose(after.totalDelay, 0.5, "裁剪后的 HEIC 动图总时长 0.5 秒", tolerance: 0.02)
            tb.expectEqual(after.loopCount, before.loopCount, "HEIC 动图循环次数沿用原动图（ImageIO 固定 1）")
        } else {
            tb.expect(false, "HEIC 动图裁剪不应失败")
        }
    } catch {
        tb.expect(false, "HEIC 动图裁剪测试不应抛错：\(error)")
    }

    // MARK: HEVC 裁剪（AVFoundation 真实导出，保持 HEVC 编码并保留音轨）
    do {
        let hevcURL = root.appendingPathComponent("source-hevc.mp4")
        try rteMakeMovie(at: hevcURL, duration: 1.0, includesAudio: true, codec: .hevc)
        tb.expectEqual(rteVideoSubtype(hevcURL), "hvc1", "源 mp4 视频轨是 HEVC（hvc1）")
        let source = RecordingResult(url: hevcURL, duration: 1.0, frameCount: 15,
                                     pixelSize: RecordingPixelSize(width: 64, height: 48), audioFrameCount: 10)
        let trim = RecordingTrim(start: 0.2, end: 0.8)
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: trim, format: .hevc) }) {
            tb.expect(result.url != hevcURL, "HEVC 裁剪写到新文件")
            tb.expectEqual(result.url.pathExtension, "mp4", "裁剪后的 HEVC 文件仍是 mp4")
            let info = rteInspectMovie(result.url)
            tb.expectEqual(info.videoTracks, 1, "裁剪后的 HEVC mp4 有 1 条视频轨")
            tb.expectEqual(info.audioTracks, 1, "裁剪后的 HEVC mp4 保留音轨")
            tb.expectClose(info.duration, 0.6, "裁剪后的 HEVC mp4 时长 0.6 秒", tolerance: 0.25)
            tb.expectEqual(rteVideoSubtype(result.url), "hvc1", "裁剪后视频轨仍是 HEVC（没被重编成 H.264）")
        } else {
            tb.expect(false, "HEVC 裁剪不应失败")
        }
    } catch {
        tb.expect(false, "HEVC 裁剪测试不应抛错：\(error)")
    }

    if tb.failures == 0 {
        print("✅ RecordingTrimExport \(tb.checks) 项断言全部通过")
    } else {
        print("❌ RecordingTrimExport \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
