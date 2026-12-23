import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 录屏能力层单测：几何/文件名（纯函数）+ ScreenRecorder 生命周期（mock 流 + mock 写入器）
private var recFailures = 0
private var recChecks = 0

private func rExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    recChecks += 1
    if !condition {
        recFailures += 1
        print("  ✗ RecordingTests.swift:\(line)  \(message)")
    }
}

private func rExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    rExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func rExpectClose(_ actual: Double, _ expected: Double, _ message: String, tolerance: Double = 0.0001, line: Int = #line) {
    rExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

// MARK: - Mock 流 / Mock 写入器

private final class MockStream: ScreenStreaming {
    var startCount = 0
    var stopCount = 0
    var startError: Error?
    var lastRegion: RecordingRegion?
    var lastOptions: RecordingOptions?
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        startCount += 1
        if let startError { throw startError }
        lastRegion = region
        lastOptions = options
        self.onFrame = onFrame
        self.onAudio = onAudio
    }

    func stop() async {
        stopCount += 1
        onFrame = nil
        onAudio = nil
    }

    /// 模拟抓屏来了一帧视频
    func emit(_ sampleBuffer: CMSampleBuffer) {
        onFrame?(sampleBuffer)
    }

    /// 模拟系统声音来了一帧音频
    func emitAudio(_ sampleBuffer: CMSampleBuffer) {
        onAudio?(sampleBuffer)
    }
}

private final class MockWriter: VideoFrameWriting {
    var isReadyForMoreMediaData = true
    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    var startError: Error?
    var finishError: Error?
    var startedURL: URL?
    var startedPixelSize: RecordingPixelSize?
    var startedFrameRate: Int?
    var startedIncludesAudio: Bool?
    var startedFormat: VideoFormat?
    var appendCount = 0
    var appendAudioCount = 0
    var finished = false
    var cancelled = false
    var finishResult: RecordingResult?

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        if let startError { throw startError }
        startedURL = url
        startedPixelSize = pixelSize
        startedFrameRate = frameRate
        startedIncludesAudio = includesAudio
        startedFormat = format
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        appendCount += 1
        frameCount += 1
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        appendAudioCount += 1
        audioFrameCount += 1
    }

    func finish() async throws -> RecordingResult {
        finished = true
        if let finishError { throw finishError }
        if let finishResult { return finishResult }
        return RecordingResult(url: startedURL ?? URL(fileURLWithPath: "/tmp/mock.mp4"),
                               duration: 1,
                               frameCount: appendCount,
                               pixelSize: startedPixelSize ?? RecordingPixelSize(width: 2, height: 2),
                               audioFrameCount: appendAudioCount)
    }

    func cancel() {
        cancelled = true
    }
}

private final class RecordingMicMock: MicrophoneCapturing {
    var onSample: ((CMSampleBuffer) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() throws { startCount += 1 }
    func stop() { stopCount += 1 }
}

/// 把一个 async 操作跑完并拿回结果（单测入口是同步顶层代码，用信号量桥接）
private func rRun<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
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

private func rMockSampleBuffer(ptsSeconds: Double) -> CMSampleBuffer? {
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 60),
        presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreate(
        allocator: kCFAllocatorDefault,
        dataBuffer: nil,
        dataReady: false,
        makeDataReadyCallback: nil,
        refcon: nil,
        formatDescription: nil,
        sampleCount: 1,
        sampleTimingEntryCount: 1,
        sampleTimingArray: &timing,
        sampleSizeEntryCount: 0,
        sampleSizeArray: nil,
        sampleBufferOut: &sampleBuffer
    )
    return status == noErr ? sampleBuffer : nil
}

private func rMakePixelBuffer(width: Int, height: Int, gray: UInt8) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferCGImageCompatibilityKey: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey: true
    ]
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32BGRA,
                                     attributes as CFDictionary, &pixelBuffer)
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
private func rImageSampleBuffer(ptsSeconds: Double, width: Int = 8, height: Int = 8, gray: UInt8 = 128) -> CMSampleBuffer? {
    guard let pixelBuffer = rMakePixelBuffer(width: width, height: height, gray: gray) else { return nil }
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

func runRecordingTests() -> Int {
    recFailures = 0
    recChecks = 0

    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let region = RecordingRegion(displayID: 1, selection: CGRect(x: 100, y: 200, width: 300, height: 150),
                                 screenFrame: screen, scale: 2)
    let outputURL = URL(fileURLWithPath: "/tmp/tShot-test.mp4")

    // MARK: 帧率归一化
    rExpectEqual(RecordingGeometry.normalizedFrameRate(0), 1, "0 → 1")
    rExpectEqual(RecordingGeometry.normalizedFrameRate(-5), 1, "负数 → 1")
    rExpectEqual(RecordingGeometry.normalizedFrameRate(15), 15, "15 不变")
    rExpectEqual(RecordingGeometry.normalizedFrameRate(60), 60, "60 不变")
    rExpectEqual(RecordingGeometry.normalizedFrameRate(120), 60, "120 → 60")
    rExpectEqual(RecordingOptions(frameRate: 240).normalizedFrameRate, 60, "options 里的帧率也归一化")

    // MARK: 选区合法性
    rExpect(RecordingGeometry.isValid(region: region), "正常选区有效")
    rExpect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 0, height: 100),
                                                              screenFrame: screen, scale: 2)), "零宽选区无效")
    rExpect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 100, height: 100),
                                                              screenFrame: screen, scale: 0)), "scale=0 无效")
    rExpect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 0.5, height: 100),
                                                              screenFrame: screen, scale: 2)), "亚 1 点选区无效")

    // MARK: sourceRect（Cocoa 左下原点 → 屏幕左上原点）
    let src = RecordingGeometry.sourceRect(for: region)
    rExpectEqual(src, CGRect(x: 100, y: 900 - 350, width: 300, height: 150), "主屏上选区翻 Y")
    let secondScreen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let region2 = RecordingRegion(displayID: 2, selection: CGRect(x: 1540, y: 200, width: 400, height: 300),
                                  screenFrame: secondScreen, scale: 1)
    rExpectEqual(RecordingGeometry.sourceRect(for: region2), CGRect(x: 100, y: 1080 - 500, width: 400, height: 300),
                 "副屏（屏幕原点不为 0）相对坐标 + 翻 Y")

    // MARK: 像素尺寸（× scale，取偶，最小 2）
    rExpectEqual(RecordingGeometry.pixelSize(for: region), RecordingPixelSize(width: 600, height: 300), "300×150 @2x → 600×300")
    rExpectEqual(RecordingGeometry.pixelSize(for: region2), RecordingPixelSize(width: 400, height: 300), "400×300 @1x → 400×300")
    let oddRegion = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 101, height: 51),
                                    screenFrame: screen, scale: 1)
    rExpectEqual(RecordingGeometry.pixelSize(for: oddRegion), RecordingPixelSize(width: 100, height: 50), "101×51 → 向下取偶 100×50")
    let oddScaled = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 101, height: 51),
                                    screenFrame: screen, scale: 2)
    rExpectEqual(RecordingGeometry.pixelSize(for: oddScaled), RecordingPixelSize(width: 202, height: 102), "101×51 @2x → 202×102")
    let tinyRegion = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     screenFrame: screen, scale: 1)
    rExpectEqual(RecordingGeometry.pixelSize(for: tinyRegion), RecordingPixelSize(width: 2, height: 2), "最小 2×2")

    // MARK: 帧间隔 / 时长
    rExpectClose(RecordingGeometry.frameInterval(forFrameRate: 15), 1.0 / 15.0, "15fps 帧间隔")
    rExpectClose(RecordingGeometry.frameInterval(forFrameRate: 0), 1.0, "0fps 归一化成 1fps 帧间隔 1s")
    rExpectClose(RecordingGeometry.duration(firstPTS: 10, lastPTS: 12.5, frameCount: 30, frameInterval: 1.0 / 15.0),
                 2.5 + 1.0 / 15.0, "时长 = 尾-首 + 一帧")
    rExpectEqual(RecordingGeometry.duration(firstPTS: 10, lastPTS: 12.5, frameCount: 0, frameInterval: 1.0 / 15.0), 0, "0 帧时长 0")
    rExpectEqual(RecordingGeometry.duration(firstPTS: 5, lastPTS: 4, frameCount: 1, frameInterval: 0.1), 0.1, "时间戳倒退只算一帧不出现负数")

    // MARK: 清晰度（按高度上限等比缩，不放大）+ 倒计时默认值
    rExpectEqual(RecordingOptions.default.quality, .ultra, "默认清晰度 原画")
    rExpectEqual(RecordingOptions.default.countdownSeconds, 0, "默认不倒计时")
    rExpectEqual(RecordingOptions.default.capturesSystemAudio, false, "默认不录系统声音")
    rExpectEqual(RecordingResult(url: URL(fileURLWithPath: "/tmp/a.mp4"), duration: 1, frameCount: 1,
                                 pixelSize: RecordingPixelSize(width: 2, height: 2)).audioFrameCount, 0,
                 "RecordingResult 默认 audioFrameCount = 0")
    let tall = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 100, height: 2000),
                               screenFrame: screen, scale: 1)
    rExpectEqual(RecordingGeometry.pixelSize(for: tall), RecordingPixelSize(width: 100, height: 2000), "原画不缩")
    rExpectEqual(RecordingGeometry.pixelSize(for: tall, quality: .hd), RecordingPixelSize(width: 54, height: 1080),
                 "高清压到高 1080（宽等比 54）")
    rExpectEqual(RecordingGeometry.pixelSize(for: tall, quality: .sd), RecordingPixelSize(width: 36, height: 720),
                 "标清压到高 720（宽等比 36）")
    let wide = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 2000, height: 100),
                               screenFrame: screen, scale: 1)
    rExpectEqual(RecordingGeometry.pixelSize(for: wide, quality: .hd), RecordingPixelSize(width: 2000, height: 100),
                 "不超过上限时清晰度不改变尺寸（不放大）")
    let oddTall = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 999, height: 2000),
                                  screenFrame: screen, scale: 1)
    rExpectEqual(RecordingGeometry.pixelSize(for: oddTall, quality: .hd), RecordingPixelSize(width: 538, height: 1080),
                 "等比后宽度 539.46 四舍五入到偶数 538")
    rExpectEqual(RecordingGeometry.evenPixelValue(3), 2, "3 取偶 → 2")
    rExpectEqual(RecordingGeometry.evenPixelValue(4.4), 4, "4.4 → 4")
    rExpectEqual(RecordingGeometry.evenPixelValue(0.1), 2, "最小 2")
    rExpectEqual(RecordingQuality.hd.displayName, L10n.t("高清 1080p", "HD 1080p"), "高清显示名")
    rExpectEqual(RecordingQuality.sd.maxPixelHeight, 720, "标清上限 720")

    // MARK: 计时显示
    rExpectEqual(RecordingGeometry.formatElapsed(0), "00:00", "0 秒")
    rExpectEqual(RecordingGeometry.formatElapsed(5.9), "00:05", "5.9 秒向下取整")
    rExpectEqual(RecordingGeometry.formatElapsed(65), "01:05", "1 分 05 秒")
    rExpectEqual(RecordingGeometry.formatElapsed(3599), "59:59", "59:59")
    rExpectEqual(RecordingGeometry.formatElapsed(3661), "61:01", "分钟超过 99 不进位成小时")
    rExpectEqual(RecordingGeometry.formatElapsed(-3), "00:00", "负数按 0")

    // MARK: 默认文件名 / 输出路径
    let utc = TimeZone(identifier: "UTC")!
    let epoch = Date(timeIntervalSince1970: 0)
    rExpectEqual(RecordingGeometry.defaultOutputFileName(date: epoch, timeZone: utc), "tShot 1970-01-01 00.00.00.mp4", "Unix 纪元文件名")
    var components = DateComponents()
    components.year = 2026; components.month = 12; components.day = 21
    components.hour = 18; components.minute = 20; components.second = 5
    components.timeZone = utc
    if let date = Calendar(identifier: .gregorian).date(from: components) {
        rExpectEqual(RecordingGeometry.defaultOutputFileName(date: date, timeZone: utc), "tShot 2026-12-21 18.20.05.mp4",
                     "普通日期文件名格式与截图一致")
    } else {
        rExpect(false, "构造测试日期失败")
    }
    let dir = URL(fileURLWithPath: "/tmp/recordings")
    rExpectEqual(RecordingGeometry.defaultOutputURL(date: epoch, timeZone: utc, directory: dir).path,
                 "/tmp/recordings/tShot 1970-01-01 00.00.00.mp4", "默认输出路径 = 目录 + 文件名")
    rExpect(RecordingGeometry.defaultOutputFileName().hasSuffix(".mp4"), "默认文件名以 .mp4 结尾")

    // MARK: 错误文案
    rExpect(RecordingError.alreadyRecording.errorDescription?.contains(L10n.t("已经在录制", "Already recording")) == true, "alreadyRecording 描述")
    rExpect(RecordingError.notRecording.errorDescription?.contains(L10n.t("没有在录制", "Not recording")) == true, "notRecording 描述")
    rExpect(RecordingError.invalidRegion.errorDescription?.contains(L10n.t("不合法", "Invalid recording region")) == true, "invalidRegion 描述")
    rExpect(RecordingError.displayUnavailable(7).errorDescription?.contains("7") == true, "displayUnavailable 带 displayID")
    rExpect(RecordingError.streamFailed("abc").errorDescription?.contains("abc") == true, "streamFailed 带原因")
    rExpect(RecordingError.writerFailed("xyz").errorDescription?.contains("xyz") == true, "writerFailed 带原因")
    rExpect(RecordingError.emptyRecording.errorDescription?.contains(L10n.t("没有录到", "No frames were recorded")) == true, "emptyRecording 描述")

    // MARK: ScreenRecorder 生命周期（mock）
    // 1) 正常录制：start 参数传递 → 来帧 → stop 收尾（先停流，再等队列，再 finish）
    let stream = MockStream()
    let writer = MockWriter()
    let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
    rExpect(!recorder.isRecording, "初始未录制")

    let startResult = rRun { try await recorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = startResult {
        rExpect(false, "start 不应失败：\(error)")
    }
    rExpect(recorder.isRecording, "start 后 isRecording")
    rExpectEqual(stream.startCount, 1, "流 start 一次")
    rExpectEqual(stream.lastRegion, region, "流收到同一个 region")
    rExpectEqual(stream.lastOptions, .default, "流收到默认 options")
    rExpectEqual(writer.startedURL, outputURL, "写入器收到输出路径")
    rExpectEqual(writer.startedPixelSize, RecordingPixelSize(width: 600, height: 300), "写入器收到像素尺寸")
    rExpectEqual(writer.startedFrameRate, 15, "写入器收到帧率 15")

    // 重复 start → .alreadyRecording，不改状态
    let doubleStart = rRun { try await recorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = doubleStart {
        rExpectEqual((error as? RecordingError), .alreadyRecording, "重复 start → alreadyRecording")
    } else {
        rExpect(false, "重复 start 应该抛错")
    }
    rExpectEqual(stream.startCount, 1, "重复 start 不再启动流")

    // 来 3 帧
    for index in 0..<3 {
        if let buffer = rMockSampleBuffer(ptsSeconds: Double(index) / 15.0) {
            stream.emit(buffer)
        } else {
            rExpect(false, "构造测试 CMSampleBuffer 失败（帧 \(index)）")
        }
    }
    let stopResult = rRun { try await recorder.stop() }
    switch stopResult {
    case .success(let result):
        rExpectEqual(result.frameCount, 3, "stop 结果包含 3 帧")
        rExpectEqual(result.url, outputURL, "stop 结果 url 正确")
    case .failure(let error):
        rExpect(false, "stop 不应失败：\(error)")
    }
    rExpect(writer.appendCount >= 1, "帧经队列送进写入器（实际 \(writer.appendCount)）")
    rExpectEqual(writer.appendCount, 3, "3 帧都写进写入器")
    rExpect(writer.finished, "stop 调用了 writer.finish")
    rExpectEqual(stream.stopCount, 1, "stop 调用了流 stop")
    rExpect(!recorder.isRecording, "stop 后 isRecording 为 false")

    // stop 之后再 stop → .notRecording
    let stopAgain = rRun { try await recorder.stop() }
    if case .failure(let error) = stopAgain {
        rExpectEqual((error as? RecordingError), .notRecording, "重复 stop → notRecording")
    } else {
        rExpect(false, "重复 stop 应该抛错")
    }

    // 未开始就 stop → .notRecording
    let freshStream = MockStream()
    let freshRecorder = ScreenRecorder(stream: freshStream, makeWriter: { _ in MockWriter() })
    if case .failure(let error) = rRun({ try await freshRecorder.stop() }) {
        rExpectEqual((error as? RecordingError), .notRecording, "没开始就 stop → notRecording")
    } else {
        rExpect(false, "没开始 stop 应该抛错")
    }

    // 2) 无效 region → .invalidRegion，不碰流和写入器
    let invalidStream = MockStream()
    let invalidWriter = MockWriter()
    let invalidRecorder = ScreenRecorder(stream: invalidStream, makeWriter: { _ in invalidWriter })
    let badRegion = RecordingRegion(displayID: 1, selection: .zero, screenFrame: screen, scale: 2)
    if case .failure(let error) = rRun({ try await invalidRecorder.start(region: badRegion, outputURL: outputURL) }) {
        rExpectEqual((error as? RecordingError), .invalidRegion, "无效 region → invalidRegion")
    } else {
        rExpect(false, "无效 region 应该抛错")
    }
    rExpectEqual(invalidStream.startCount, 0, "无效 region 不启动流")
    rExpect(invalidWriter.startedURL == nil, "无效 region 不启动写入器")
    rExpect(!invalidRecorder.isRecording, "无效 region 后仍未录制")

    // 3) 写入器启动失败 → 原样抛出，状态保持未录制、流不启动
    let wFailWriter = MockWriter()
    wFailWriter.startError = RecordingError.writerFailed("磁盘满了")
    let wFailStream = MockStream()
    let wFailRecorder = ScreenRecorder(stream: wFailStream, makeWriter: { _ in wFailWriter })
    if case .failure(let error) = rRun({ try await wFailRecorder.start(region: region, outputURL: outputURL) }) {
        rExpectEqual((error as? RecordingError), .writerFailed("磁盘满了"), "写入器失败原样抛出")
    } else {
        rExpect(false, "写入器失败应该抛错")
    }
    rExpectEqual(wFailStream.startCount, 0, "写入器失败不启动流")
    rExpect(!wFailRecorder.isRecording, "写入器失败后仍未录制")

    // 4) 流启动失败 → 写入器被 cancel，状态回到未录制
    let sFailStream = MockStream()
    sFailStream.startError = RecordingError.streamFailed("没权限")
    let sFailWriter = MockWriter()
    let sFailRecorder = ScreenRecorder(stream: sFailStream, makeWriter: { _ in sFailWriter })
    if case .failure(let error) = rRun({ try await sFailRecorder.start(region: region, outputURL: outputURL) }) {
        rExpectEqual((error as? RecordingError), .streamFailed("没权限"), "流失败原样抛出")
    } else {
        rExpect(false, "流失败应该抛错")
    }
    rExpect(sFailWriter.cancelled, "流启动失败 → 写入器 cancel 清掉半成品")
    rExpect(!sFailRecorder.isRecording, "流失败后仍未录制")

    // 5) cancel：停流 + cancel 写入器，之后不能再 stop
    let cStream = MockStream()
    let cWriter = MockWriter()
    let cRecorder = ScreenRecorder(stream: cStream, makeWriter: { _ in cWriter })
    _ = rRun { try await cRecorder.start(region: region, outputURL: outputURL) }
    _ = rRun { await cRecorder.cancel() }
    rExpect(cWriter.cancelled, "cancel 调用了 writer.cancel")
    rExpectEqual(cStream.stopCount, 1, "cancel 停了流")
    rExpect(!cRecorder.isRecording, "cancel 后 isRecording 为 false")
    rExpect(!cWriter.finished, "cancel 不调用 finish")
    if case .failure(let error) = rRun({ try await cRecorder.stop() }) {
        rExpectEqual((error as? RecordingError), .notRecording, "cancel 后 stop → notRecording")
    } else {
        rExpect(false, "cancel 后 stop 应该抛错")
    }

    // 6) options 帧率归一化后传给写入器
    let optStream = MockStream()
    let optWriter = MockWriter()
    let optRecorder = ScreenRecorder(stream: optStream, makeWriter: { _ in optWriter })
    _ = rRun { try await optRecorder.start(region: region, outputURL: outputURL,
                                            options: RecordingOptions(frameRate: 240, showsCursor: false, capturesSystemAudio: false)) }
    rExpectEqual(optWriter.startedFrameRate, 60, "帧率 240 归一化成 60 传给写入器")
    rExpectEqual(optStream.lastOptions?.frameRate, 240, "流收到原始 options（由实现自己归一化）")
    rExpectEqual(optStream.lastOptions?.showsCursor, false, "showsCursor 传给流")

    // 6.5) 系统声音：options 打开音频 → 写入器收到 includesAudio=true，音频帧经队列写入并计入结果
    let audioStream = MockStream()
    let audioWriter = MockWriter()
    let audioRecorder = ScreenRecorder(stream: audioStream, makeWriter: { _ in audioWriter })
    var audioOptions = RecordingOptions.default
    audioOptions.capturesSystemAudio = true
    _ = rRun { try await audioRecorder.start(region: region, outputURL: outputURL, options: audioOptions) }
    rExpectEqual(audioWriter.startedIncludesAudio, true, "开声音时写入器收到 includesAudio=true")
    rExpectEqual(audioStream.lastOptions?.capturesSystemAudio, true, "流收到 capturesSystemAudio=true")
    if let videoBuffer = rMockSampleBuffer(ptsSeconds: 0) { audioStream.emit(videoBuffer) }
    if let a1 = rMockSampleBuffer(ptsSeconds: 0.0) { audioStream.emitAudio(a1) }
    if let a2 = rMockSampleBuffer(ptsSeconds: 0.02) { audioStream.emitAudio(a2) }
    let audioStop = rRun { try await audioRecorder.stop() }
    switch audioStop {
    case .success(let result):
        rExpectEqual(result.audioFrameCount, 2, "结果包含 2 帧音频")
        rExpectEqual(result.frameCount, 1, "结果仍包含 1 帧视频")
    case .failure(let error):
        rExpect(false, "带音频录制 stop 不应失败：\(error)")
    }
    rExpectEqual(audioWriter.appendAudioCount, 2, "2 帧音频都送进写入器")

    // 默认（不开声音）时 includesAudio=false
    let silentStream = MockStream()
    let silentWriter = MockWriter()
    let silentRecorder = ScreenRecorder(stream: silentStream, makeWriter: { _ in silentWriter })
    _ = rRun { try await silentRecorder.start(region: region, outputURL: outputURL) }
    rExpectEqual(silentWriter.startedIncludesAudio, false, "默认 includesAudio=false")

    // 6.6) GIF：按格式选写入器、采样率传给写入器、不启动麦克风、流强制关闭音频
    let gifStream = MockStream()
    let gifMockWriter = MockWriter()
    var gifFactoryFormats: [VideoFormat] = []
    var gifMicCreated = 0
    let gifRecorder = ScreenRecorder(stream: gifStream,
                                     makeWriter: { format in
                                         gifFactoryFormats.append(format)
                                         return gifMockWriter
                                     },
                                     makeMicrophone: {
                                         gifMicCreated += 1
                                         return RecordingMicMock()
                                     })
    var gifOptions = RecordingOptions(frameRate: 60, showsCursor: true)
    gifOptions.capturesSystemAudio = true
    gifOptions.capturesMicrophone = true
    let gifStart = rRun {
        try await gifRecorder.start(region: region, outputURL: outputURL, options: gifOptions,
                                    format: .gif, gifSampleRate: 24)
    }
    if case .failure(let error) = gifStart { rExpect(false, "GIF start 不应失败：\(error)") }
    rExpectEqual(gifFactoryFormats, [.gif], "写入器工厂收到 GIF 格式")
    rExpectEqual(gifMockWriter.startedFormat, .gif, "写入器收到 GIF 格式")
    rExpectEqual(gifMockWriter.startedFrameRate, 24, "GIF 采样率 24 传给写入器")
    rExpectEqual(gifMockWriter.startedIncludesAudio, false, "GIF 不写音轨")
    rExpectEqual(gifStream.lastOptions?.capturesSystemAudio, false, "GIF 强制关闭系统声音采集")
    rExpectEqual(gifStream.lastOptions?.capturesMicrophone, false, "GIF 强制关闭麦克风选项")
    rExpectEqual(gifStream.lastOptions?.frameRate, 60, "其它采集选项原样传给流")
    rExpectEqual(gifMicCreated, 0, "GIF 不创建麦克风采集")
    if let gifFrame = rMockSampleBuffer(ptsSeconds: 0) { gifStream.emit(gifFrame) }
    if let gifAudio = rMockSampleBuffer(ptsSeconds: 0.0) { gifStream.emitAudio(gifAudio) }
    let gifStop = rRun { try await gifRecorder.stop() }
    switch gifStop {
    case .success(let result):
        rExpectEqual(result.frameCount, 1, "GIF 视频帧照常写入")
        rExpectEqual(result.audioFrameCount, 0, "GIF 结果没有音频帧")
    case .failure(let error):
        rExpect(false, "GIF stop 不应失败：\(error)")
    }
    rExpectEqual(gifMockWriter.appendAudioCount, 0, "GIF 不向写入器送音频帧")

    // GIF 采样率越界归一化；默认采样率 15
    let gifClampStream = MockStream()
    let gifClampWriter = MockWriter()
    let gifClampRecorder = ScreenRecorder(stream: gifClampStream, makeWriter: { _ in gifClampWriter })
    _ = rRun { try await gifClampRecorder.start(region: region, outputURL: outputURL,
                                                 format: .gif, gifSampleRate: 999) }
    rExpectEqual(gifClampWriter.startedFrameRate, 30, "GIF 采样率 999 归一化成 30 传给写入器")
    _ = rRun { try await gifClampRecorder.stop() }
    let gifDefaultStream = MockStream()
    let gifDefaultWriter = MockWriter()
    let gifDefaultRecorder = ScreenRecorder(stream: gifDefaultStream, makeWriter: { _ in gifDefaultWriter })
    _ = rRun { try await gifDefaultRecorder.start(region: region, outputURL: outputURL, format: .gif) }
    rExpectEqual(gifDefaultWriter.startedFrameRate, 15, "GIF 默认采样率 15 传给写入器")
    _ = rRun { try await gifDefaultRecorder.stop() }

    // 7) finish 失败（例如空录制）向上抛
    let eStream = MockStream()
    let eWriter = MockWriter()
    eWriter.finishError = RecordingError.emptyRecording
    let eRecorder = ScreenRecorder(stream: eStream, makeWriter: { _ in eWriter })
    _ = rRun { try await eRecorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = rRun({ try await eRecorder.stop() }) {
        rExpectEqual((error as? RecordingError), .emptyRecording, "finish 的 emptyRecording 向上抛")
    } else {
        rExpect(false, "finish 失败应该抛错")
    }
    rExpect(!eRecorder.isRecording, "finish 失败后 isRecording 也为 false")

    // MARK: GIF 写入器（ImageIO 真实编码：抽帧 / 延迟量化 / 循环 / 无音频）
    let gifRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-gif-writer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: gifRoot) }
    do {
        try FileManager.default.createDirectory(at: gifRoot, withIntermediateDirectories: true)

        // 60 fps 源帧 0...0.9 秒，按 10 fps 采样 → 应有 10 帧、总时长 1.0 秒
        let gifURL = gifRoot.appendingPathComponent("sample.gif")
        let gifWriter = GIFVideoWriter()
        try gifWriter.start(writingTo: gifURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                            frameRate: 10, includesAudio: true, format: .gif)
        rExpect(gifWriter.isReadyForMoreMediaData, "GIF 写入器 start 后可接帧")
        for index in 0..<55 {
            let gray = UInt8((index * 4) % 256)
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 60.0, gray: gray) {
                gifWriter.append(buffer)
            } else {
                rExpect(false, "构造 GIF 测试帧失败（\(index)）")
                break
            }
        }
        if let audioBuffer = rMockSampleBuffer(ptsSeconds: 0.0) {
            gifWriter.appendAudio(audioBuffer)
        }
        rExpectEqual(gifWriter.audioFrameCount, 0, "GIF 忽略音频帧")

        let gifFinish = rRun { try await gifWriter.finish() }
        switch gifFinish {
        case .success(let result):
            rExpectEqual(result.frameCount, 10, "60 fps 源按 10 fps 采样出 10 帧")
            rExpectEqual(result.audioFrameCount, 0, "GIF 结果没有音频帧")
            rExpectEqual(result.pixelSize, RecordingPixelSize(width: 8, height: 8), "GIF 结果尺寸")
            rExpectEqual(result.url, gifURL, "GIF 结果路径")
            rExpectClose(result.duration, 1.0, "GIF 总时长 1.0 秒（10 帧 × 0.1s）", tolerance: 0.0001)
        case .failure(let error):
            rExpect(false, "GIF finish 不应失败：\(error)")
        }
        rExpect(!gifWriter.isReadyForMoreMediaData, "GIF finish 后不可再接帧")

        let gifData = try Data(contentsOf: gifURL)
        rExpect(Array(gifData.prefix(3)) == Array("GIF".utf8), "写出的是 GIF 文件（GIF 魔数）")
        if let source = CGImageSourceCreateWithURL(gifURL as CFURL, nil) {
            rExpectEqual(CGImageSourceGetCount(source), 10, "GIF 容器里也是 10 帧")
            let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            let containerGIF = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            rExpectEqual(containerGIF?[kCGImagePropertyGIFLoopCount] as? Int, 0, "GIF 循环次数 0（无限循环）")
            var delaySum = 0.0
            var delays: [Double] = []
            for index in 0..<10 {
                let frameProps = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let gifProps = frameProps?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay = (gifProps?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                    ?? (gifProps?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0
                delays.append(delay)
                delaySum += delay
            }
            rExpect(delays.allSatisfy { abs($0 - 0.1) < 0.001 }, "10 fps 每帧延迟 0.1 秒（实际 \(delays)）")
            rExpectClose(delaySum, 1.0, "GIF 各帧延迟累计 1.0 秒", tolerance: 0.001)
        } else {
            rExpect(false, "GIF 文件应能被 ImageIO 读取")
        }

        // 帧率非法格式 / 空录制 / cancel
        let badWriter = GIFVideoWriter()
        do {
            try badWriter.start(writingTo: gifRoot.appendingPathComponent("bad.gif"),
                                pixelSize: RecordingPixelSize(width: 8, height: 8),
                                frameRate: 15, includesAudio: false, format: .mp4)
            rExpect(false, "GIF 写入器应拒绝 MP4 格式")
        } catch {
            rExpect(error is RecordingError, "拒绝非 GIF 格式抛 RecordingError")
        }

        let emptyURL = gifRoot.appendingPathComponent("empty.gif")
        let emptyWriter = GIFVideoWriter()
        try emptyWriter.start(writingTo: emptyURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                              frameRate: 15, includesAudio: false, format: .gif)
        if case .failure(let error) = rRun({ try await emptyWriter.finish() }) {
            rExpectEqual(error as? RecordingError, .emptyRecording, "GIF 无帧收尾 → emptyRecording")
        } else {
            rExpect(false, "GIF 无帧收尾应失败")
        }
        rExpect(!FileManager.default.fileExists(atPath: emptyURL.path), "空 GIF 不留半成品")

        let cancelledURL = gifRoot.appendingPathComponent("cancelled.gif")
        let cancelledWriter = GIFVideoWriter()
        try cancelledWriter.start(writingTo: cancelledURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                  frameRate: 15, includesAudio: false, format: .gif)
        if let buffer = rImageSampleBuffer(ptsSeconds: 0) { cancelledWriter.append(buffer) }
        cancelledWriter.cancel()
        rExpect(!FileManager.default.fileExists(atPath: cancelledURL.path), "GIF cancel 删除半成品")
        rExpectEqual(cancelledWriter.frameCount, 0, "GIF cancel 重置帧数")
    } catch {
        rExpect(false, "GIF 写入器测试不应抛错：\(error)")
    }

    if recFailures == 0 {
        print("✅ Recording \(recChecks) 项断言全部通过")
    } else {
        print("❌ Recording \(recFailures)/\(recChecks) 项断言失败")
    }
    return recFailures
}
