import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 录后裁剪的真实导出单测：
// - GIF：用 GIFVideoWriter 造一段 1 秒动图 → RecordingTrimmer 裁区间 → 用 ImageIO 读回帧数与总时长
// - MP4：用 AVAssetWriter 造一段「视频 + 音轨」的 mp4 → RecordingTrimmer 裁区间 →
//        检查新文件时长、视频轨、**音轨仍在**（音轨保留是验收点）
// - 区间 = 全程时原样返回（不转码、不复制文件）
private var rteFailures = 0
private var rteChecks = 0

private func rteExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    rteChecks += 1
    if !condition {
        rteFailures += 1
        print("  ✗ RecordingTrimExportTests.swift:\(line)  \(message)")
    }
}

private func rteExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    rteExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func rteExpectClose(_ actual: Double, _ expected: Double, _ message: String, tolerance: Double, line: Int = #line) {
    rteExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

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

/// 带真实图像缓冲的测试帧（GIFVideoWriter 需要 CVPixelBuffer）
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

/// 造一段 10 帧 × 0.1 秒 = 1.0 秒的 GIF（10 fps）
private func rteMakeGIF(at url: URL) throws {
    let writer = GIFVideoWriter()
    try writer.start(writingTo: url, pixelSize: RecordingPixelSize(width: 8, height: 8),
                     frameRate: 10, includesAudio: false, format: .gif)
    for index in 0..<10 {
        guard let buffer = rteImageSampleBuffer(ptsSeconds: Double(index) / 10.0, gray: UInt8(index * 20)) else {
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

/// 造一段「H.264 视频 + AAC 音轨」的 mp4（视频 15 fps、音频 48kHz 立体声，音视频交替写入避免互等）
private func rteMakeMovie(at url: URL, duration: Double, includesAudio: Bool) throws {
    let width = 64
    let height = 48
    let fps = 15
    let audioChunkFrames = 4800        // 0.1 秒 @48kHz

    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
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
    rteExpect(writer.canAdd(videoInput), "可以加视频输入")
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
        rteExpect(writer.canAdd(input), "可以加音频输入")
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
    var nextVideo = 0
    var nextAudio = 0
    // 音视频按时间轴交替写入：任一路都不能把另一路饿死
    while nextVideo < totalVideoFrames || nextAudio < totalAudioChunks {
        let videoTime = Double(nextVideo) / Double(fps)
        let audioTime = Double(nextAudio) * 0.1
        let writeAudio = nextAudio < totalAudioChunks && (nextVideo >= totalVideoFrames || audioTime <= videoTime)
        if writeAudio, let audioInput {
            guard waitReady(audioInput) else { break }
            var samples = [Float](repeating: 0, count: audioChunkFrames)
            for index in 0..<audioChunkFrames {
                samples[index] = sinf(Float(index) * 0.05) * 0.2
            }
            let chunk = RecordingAudioChunk(left: samples, right: samples)
            let pts = CMTime(value: CMTimeValue(nextAudio * audioChunkFrames), timescale: 48_000)
            if let buffer = RecordingAudioPCM.makeSampleBuffer(chunk, pts: pts) {
                audioInput.append(buffer)
            }
            nextAudio += 1
        } else {
            guard waitReady(videoInput) else { break }
            guard let buffer = rtePixelBuffer(width: width, height: height, gray: UInt8((nextVideo * 8) % 256)) else {
                throw RecordingError.writerFailed("测试视频帧构造失败")
            }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(nextVideo), timescale: CMTimeScale(fps)))
            nextVideo += 1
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

func runRecordingTrimExportTests() -> Int {
    rteFailures = 0
    rteChecks = 0

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-trim-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    } catch {
        rteExpect(false, "创建测试临时目录失败：\(error)")
        print("❌ RecordingTrimExport \(rteFailures)/\(rteChecks) 项断言失败")
        return rteFailures
    }

    // MARK: GIF 裁剪（ImageIO 真实读写）
    do {
        let gifURL = root.appendingPathComponent("source.gif")
        try rteMakeGIF(at: gifURL)
        let before = rteReadGIF(gifURL)
        rteExpectEqual(before.frames, 10, "源 GIF 有 10 帧")
        rteExpectClose(before.totalDelay, 1.0, "源 GIF 总时长 1.0 秒", tolerance: 0.02)

        let source = RecordingResult(url: gifURL, duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)

        // 区间 = 全程：原样返回，不生成新文件
        if case .success(let unchanged) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: .full(duration: 1.0), format: .gif) }) {
            rteExpectEqual(unchanged.url, gifURL, "全程裁剪原样返回原文件")
        } else {
            rteExpect(false, "全程裁剪不应失败")
        }

        // 裁剪 0.2...0.7（去头 0.2 秒、去尾 0.3 秒）：剩 5 帧 / 0.5 秒
        let trim = RecordingTrim(start: 0.2, end: 0.7)
        let trimmedResult = rteRun { try await RecordingTrimmer.trimmed(source, trim: trim, format: .gif) }
        switch trimmedResult {
        case .success(let result):
            rteExpect(result.url != gifURL, "裁剪后写到新文件")
            rteExpect(FileManager.default.fileExists(atPath: gifURL.path), "原 GIF 仍在（由调用方决定何时删）")
            rteExpect(FileManager.default.fileExists(atPath: result.url.path), "裁剪后的 GIF 已落盘")
            rteExpectEqual(result.frameCount, 5, "结果帧数按区间等比换算（10 帧 → 5 帧）")
            rteExpectClose(result.duration, 0.5, "结果时长 = 裁剪区间长度", tolerance: 0.001)
            rteExpectEqual(result.audioFrameCount, 0, "GIF 没有音轨")
            let after = rteReadGIF(result.url)
            rteExpectEqual(after.frames, 5, "裁剪后的 GIF 只有区间内的 5 帧")
            rteExpectClose(after.totalDelay, 0.5, "裁剪后的 GIF 总时长 0.5 秒", tolerance: 0.02)
            rteExpectEqual(after.loopCount, 0, "循环次数沿用原 GIF（无限循环）")
        case .failure(let error):
            rteExpect(false, "GIF 裁剪不应失败：\(error)")
        }

        // 只去头（0.3...1.0）：剩 7 帧 / 0.7 秒
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.3, end: 1.0), format: .gif) }) {
            let after = rteReadGIF(result.url)
            rteExpectEqual(after.frames, 7, "只去头：保留 7 帧")
            rteExpectClose(after.totalDelay, 0.7, "只去头：总时长 0.7 秒", tolerance: 0.02)
        } else {
            rteExpect(false, "GIF 只去头裁剪不应失败")
        }

        // 只去尾（0.0...0.6）：剩 6 帧 / 0.6 秒
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.0, end: 0.6), format: .gif) }) {
            let after = rteReadGIF(result.url)
            rteExpectEqual(after.frames, 6, "只去尾：保留 6 帧")
            rteExpectClose(after.totalDelay, 0.6, "只去尾：总时长 0.6 秒", tolerance: 0.02)
        } else {
            rteExpect(false, "GIF 只去尾裁剪不应失败")
        }

        // 区间短于最短保留时长（0.5 秒）会被夹到最短时长，不会裁出空 GIF
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0.0, end: 0.2), format: .gif) }) {
            let after = rteReadGIF(result.url)
            rteExpectEqual(after.frames, 5, "太短的区间被夹到最短时长（5 帧）")
            rteExpectClose(after.totalDelay, 0.5, "太短的区间被夹到最短时长（0.5 秒）", tolerance: 0.02)
        } else {
            rteExpect(false, "太短区间的 GIF 裁剪不应失败")
        }

        // 越界区间会被夹回原片：超过片长的结束时间 → 全程 → 原样返回
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0, end: 99), format: .gif) }) {
            rteExpectEqual(result.url, gifURL, "区间超出片长夹成全程 → 不裁剪")
        } else {
            rteExpect(false, "越界区间不应失败")
        }
    } catch {
        rteExpect(false, "GIF 裁剪测试不应抛错：\(error)")
    }

    // MARK: MP4 裁剪（AVFoundation 真实导出，保留音轨）
    do {
        let movieURL = root.appendingPathComponent("source.mp4")
        try rteMakeMovie(at: movieURL, duration: 2.0, includesAudio: true)
        let sourceInfo = rteInspectMovie(movieURL)
        rteExpectEqual(sourceInfo.videoTracks, 1, "源 mp4 有 1 条视频轨")
        rteExpectEqual(sourceInfo.audioTracks, 1, "源 mp4 有 1 条音轨")
        rteExpectClose(sourceInfo.duration, 2.0, "源 mp4 时长 2.0 秒", tolerance: 0.2)

        let source = RecordingResult(url: movieURL, duration: sourceInfo.duration, frameCount: 30,
                                     pixelSize: RecordingPixelSize(width: 64, height: 48), audioFrameCount: 60)

        // 区间 = 全程：不转码，原样返回
        if case .success(let unchanged) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: .full(duration: source.duration), format: .mp4) }) {
            rteExpectEqual(unchanged.url, movieURL, "全程裁剪不转码，原样返回")
        } else {
            rteExpect(false, "全程裁剪不应失败")
        }

        // 裁剪 0.4...1.4（留 1 秒）
        let trim = RecordingTrim(start: 0.4, end: 1.4)
        let trimResult = rteRun { try await RecordingTrimmer.trimmed(source, trim: trim, format: .mp4) }
        switch trimResult {
        case .success(let result):
            rteExpect(result.url != movieURL, "裁剪后写到新文件")
            rteExpectEqual(result.url.pathExtension, "mp4", "裁剪后的文件仍是 mp4")
            rteExpect(FileManager.default.fileExists(atPath: movieURL.path), "原 mp4 仍在（由调用方决定何时删）")
            rteExpect(FileManager.default.fileExists(atPath: result.url.path), "裁剪后的 mp4 已落盘")
            rteExpectClose(result.duration, 1.0, "结果时长 = 裁剪区间长度", tolerance: 0.001)
            let info = rteInspectMovie(result.url)
            rteExpectEqual(info.videoTracks, 1, "裁剪后的 mp4 有 1 条视频轨")
            rteExpectEqual(info.audioTracks, 1, "裁剪后的 mp4 保留音轨")
            rteExpectClose(info.duration, 1.0, "裁剪后的 mp4 时长 1.0 秒", tolerance: 0.25)
            rteExpect(info.duration > 0.6, "裁剪后时长明显短于原来的 2 秒（实际 \(info.duration)）")
        case .failure(let error):
            rteExpect(false, "MP4 裁剪不应失败：\(error)")
        }

        // 只去尾（0...1.0）
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(source, trim: RecordingTrim(start: 0, end: 1.0), format: .mp4) }) {
            let info = rteInspectMovie(result.url)
            rteExpectEqual(info.videoTracks, 1, "只去尾：视频轨在")
            rteExpectEqual(info.audioTracks, 1, "只去尾：音轨在")
            rteExpectClose(info.duration, 1.0, "只去尾：时长约 1.0 秒", tolerance: 0.25)
        } else {
            rteExpect(false, "MP4 只去尾裁剪不应失败")
        }

        // 没有音轨的 mp4 也能裁（旧录制 / 未开声音）
        let silentURL = root.appendingPathComponent("silent.mp4")
        try rteMakeMovie(at: silentURL, duration: 1.5, includesAudio: false)
        let silent = RecordingResult(url: silentURL, duration: 1.5, frameCount: 22,
                                     pixelSize: RecordingPixelSize(width: 64, height: 48), audioFrameCount: 0)
        if case .success(let result) = rteRun({ try await RecordingTrimmer.trimmed(silent, trim: RecordingTrim(start: 0.5, end: 1.0), format: .mp4) }) {
            let info = rteInspectMovie(result.url)
            rteExpectEqual(info.videoTracks, 1, "无音轨源：视频轨在")
            rteExpectEqual(info.audioTracks, 0, "无音轨源：不会凭空多出音轨")
            rteExpectClose(info.duration, 0.5, "无音轨源：时长约 0.5 秒", tolerance: 0.25)
        } else {
            rteExpect(false, "无音轨 mp4 裁剪不应失败")
        }
    } catch {
        rteExpect(false, "MP4 裁剪测试不应抛错：\(error)")
    }

    if rteFailures == 0 {
        print("✅ RecordingTrimExport \(rteChecks) 项断言全部通过")
    } else {
        print("❌ RecordingTrimExport \(rteFailures)/\(rteChecks) 项断言失败")
    }
    return rteFailures
}
