import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let tb = TestBed("RecordingTests.swift")

// 录屏能力层单测：几何/文件名（纯函数）+ ScreenRecorder 生命周期（mock 流 + mock 写入器）

// MARK: - Mock 流 / Mock 写入器

private final class MockStream: ScreenStreaming {
    var startCount = 0
    var stopCount = 0
    var startError: Error?
    var lastRegion: RecordingRegion?
    var lastOptions: RecordingOptions?
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// 可选：stop 卡在闸门上（测「停止过程中到达的帧被丢弃」）
    var stopDelay: AsyncGate?
    var onStopStart: (() -> Void)?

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
        onStopStart?()
        if let stopDelay { await stopDelay.wait() }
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
    var onCancel: (() -> Void)?
    var finishResult: RecordingResult?
    /// start 成功跑完后 signal（写入器与抓屏流并发起步：流进入 start 时写入器可能还在后台任务里，
    /// 测试要查「启动中」的写入器状态先等这一下）
    private let startedSemaphore = DispatchSemaphore(value: 0)

    /// 等写入器 start 成功跑完（最多 5 秒）
    func waitUntilStarted() -> Bool {
        startedSemaphore.wait(timeout: .now() + 5) == .success
    }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        if let startError { throw startError }
        startedURL = url
        startedPixelSize = pixelSize
        startedFrameRate = frameRate
        startedIncludesAudio = includesAudio
        startedFormat = format
        startedSemaphore.signal()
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
        onCancel?()
    }
}

/// 异步闸门：open 前 wait 挂起，open 后放行（不阻塞协作线程）
private final class AsyncGate {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }
}

/// 启动卡在 await stream.start 上的流：测启动期间 stop/cancel 的等待与回滚
private final class GatedStartStream: ScreenStreaming, ScreenStreamReporting {
    private let lock = NSLock()
    private let entered = DispatchSemaphore(value: 0)
    private let gate = AsyncGate()
    private var _startCount = 0
    private var _stopCount = 0
    private var frameHandler: ((CMSampleBuffer) -> Void)?
    private var audioHandler: ((CMSampleBuffer) -> Void)?
    /// 支持上报系统停流（ScreenStreamReporting）
    var onStreamFailure: ((String) -> Void)?
    /// 模拟 stopCapture 抛真失败：stop() 时上报这条原因
    var stopFailureMessage: String?

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _startCount
    }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stopCount
    }

    func waitUntilStartEntered() -> Bool {
        entered.wait(timeout: .now() + 5) == .success
    }

    func releaseStart() {
        gate.open()
    }

    func emit(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let handler = frameHandler
        lock.unlock()
        handler?(sampleBuffer)
    }

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        lock.withLock {
            _startCount += 1
            frameHandler = onFrame
            audioHandler = onAudio
        }
        entered.signal()
        await gate.wait()
    }

    func stop() async {
        lock.withLock {
            _stopCount += 1
            frameHandler = nil
            audioHandler = nil
        }
        if let stopFailureMessage {
            onStreamFailure?(stopFailureMessage)
        }
    }
}

private final class RecordingCameraMock: CameraCapturing {
    var onFrame: ((CGImage) -> Void)?
    var onFailure: ((String) -> Void)?
    var startError: Error?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() throws {
        startCount += 1
        if let startError { throw startError }
    }
    func stop() { stopCount += 1 }
    /// 模拟录制中摄像头断开 / 会话出错
    func emitFailure(_ message: String) { onFailure?(message) }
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

/// 带真实图像缓冲的测试帧（AnimatedImageVideoWriter 需要 CVPixelBuffer）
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
    tb.failures = 0
    tb.checks = 0

    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let region = RecordingRegion(displayID: 1, selection: CGRect(x: 100, y: 200, width: 300, height: 150),
                                 screenFrame: screen, scale: 2)
    let outputURL = URL(fileURLWithPath: "/tmp/tShot-test.mp4")

    // MARK: 帧率归一化
    tb.expectEqual(RecordingGeometry.normalizedFrameRate(0), 1, "0 → 1")
    tb.expectEqual(RecordingGeometry.normalizedFrameRate(-5), 1, "负数 → 1")
    tb.expectEqual(RecordingGeometry.normalizedFrameRate(15), 15, "15 不变")
    tb.expectEqual(RecordingGeometry.normalizedFrameRate(60), 60, "60 不变")
    tb.expectEqual(RecordingGeometry.normalizedFrameRate(120), 60, "120 → 60")
    tb.expectEqual(RecordingOptions(frameRate: 240).normalizedFrameRate, 60, "options 里的帧率也归一化")

    // MARK: 选区合法性
    tb.expect(RecordingGeometry.isValid(region: region), "正常选区有效")
    tb.expect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 0, height: 100),
                                                              screenFrame: screen, scale: 2)), "零宽选区无效")
    tb.expect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 100, height: 100),
                                                              screenFrame: screen, scale: 0)), "scale=0 无效")
    tb.expect(!RecordingGeometry.isValid(region: RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 0.5, height: 100),
                                                              screenFrame: screen, scale: 2)), "亚 1 点选区无效")

    // MARK: 直达录屏区域（全屏 / 窗口）
    tb.expectEqual(RecordingGeometry.fullScreenRegion(screenFrame: screen, displayID: 1, scale: 2),
                   RecordingRegion(displayID: 1, selection: screen, screenFrame: screen, scale: 2),
                   "全屏录屏区域 = 该屏整屏")
    tb.expect(RecordingGeometry.fullScreenRegion(screenFrame: .zero, displayID: 1, scale: 2) == nil,
              "零尺寸全屏区域返回 nil")
    tb.expect(RecordingGeometry.fullScreenRegion(screenFrame: screen, displayID: 1, scale: 0) == nil,
              "scale=0 全屏区域返回 nil")
    let windowInside = CGRect(x: 100, y: 120, width: 400, height: 300)
    tb.expectEqual(RecordingGeometry.windowRegion(windowFrame: windowInside, screenFrame: screen,
                                                  displayID: 1, scale: 2),
                   RecordingRegion(displayID: 1, selection: windowInside, screenFrame: screen, scale: 2),
                   "完整在屏内的窗口 → 录窗口 frame")
    let windowCrossing = CGRect(x: 1300, y: 800, width: 400, height: 300)
    tb.expectEqual(RecordingGeometry.windowRegion(windowFrame: windowCrossing, screenFrame: screen,
                                                  displayID: 1, scale: 2)?.selection,
                   CGRect(x: 1300, y: 800, width: 140, height: 100),
                   "部分出屏的窗口 → 只录该屏上的可见交集")
    tb.expect(RecordingGeometry.windowRegion(windowFrame: CGRect(x: 2000, y: 100, width: 300, height: 200),
                                             screenFrame: screen, displayID: 1, scale: 2) == nil,
              "完全在屏外 → nil")
    tb.expect(RecordingGeometry.windowRegion(windowFrame: CGRect(x: 100, y: 100, width: 0, height: 100),
                                             screenFrame: screen, displayID: 1, scale: 2) == nil,
              "零宽窗口 → nil")
    tb.expect(RecordingGeometry.windowRegion(windowFrame: CGRect(x: 100, y: 100, width: 200, height: 200),
                                             screenFrame: screen, displayID: 1, scale: 0) == nil,
              "scale=0 窗口区域 → nil")

    // MARK: sourceRect（Cocoa 左下原点 → 屏幕左上原点）
    let src = RecordingGeometry.sourceRect(for: region)
    tb.expectEqual(src, CGRect(x: 100, y: 900 - 350, width: 300, height: 150), "主屏上选区翻 Y")
    let secondScreen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let region2 = RecordingRegion(displayID: 2, selection: CGRect(x: 1540, y: 200, width: 400, height: 300),
                                  screenFrame: secondScreen, scale: 1)
    tb.expectEqual(RecordingGeometry.sourceRect(for: region2), CGRect(x: 100, y: 1080 - 500, width: 400, height: 300),
                 "副屏（屏幕原点不为 0）相对坐标 + 翻 Y")

    // MARK: 像素尺寸（× scale，取偶，最小 2）
    tb.expectEqual(RecordingGeometry.pixelSize(for: region), RecordingPixelSize(width: 600, height: 300), "300×150 @2x → 600×300")
    tb.expectEqual(RecordingGeometry.pixelSize(for: region2), RecordingPixelSize(width: 400, height: 300), "400×300 @1x → 400×300")
    let oddRegion = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 101, height: 51),
                                    screenFrame: screen, scale: 1)
    tb.expectEqual(RecordingGeometry.pixelSize(for: oddRegion), RecordingPixelSize(width: 100, height: 50), "101×51 → 向下取偶 100×50")
    let oddScaled = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 101, height: 51),
                                    screenFrame: screen, scale: 2)
    tb.expectEqual(RecordingGeometry.pixelSize(for: oddScaled), RecordingPixelSize(width: 202, height: 102), "101×51 @2x → 202×102")
    let tinyRegion = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     screenFrame: screen, scale: 1)
    tb.expectEqual(RecordingGeometry.pixelSize(for: tinyRegion), RecordingPixelSize(width: 2, height: 2), "最小 2×2")

    // MARK: 帧间隔 / 时长
    tb.expectClose(RecordingGeometry.frameInterval(forFrameRate: 15), 1.0 / 15.0, "15fps 帧间隔")
    tb.expectClose(RecordingGeometry.frameInterval(forFrameRate: 0), 1.0, "0fps 归一化成 1fps 帧间隔 1s")
    tb.expectClose(RecordingGeometry.duration(firstPTS: 10, lastPTS: 12.5, frameCount: 30, frameInterval: 1.0 / 15.0),
                 2.5 + 1.0 / 15.0, "时长 = 尾-首 + 一帧")
    tb.expectEqual(RecordingGeometry.duration(firstPTS: 10, lastPTS: 12.5, frameCount: 0, frameInterval: 1.0 / 15.0), 0, "0 帧时长 0")
    tb.expectEqual(RecordingGeometry.duration(firstPTS: 5, lastPTS: 4, frameCount: 1, frameInterval: 0.1), 0.1, "时间戳倒退只算一帧不出现负数")

    // MARK: 清晰度（按高度上限等比缩，不放大）+ 倒计时默认值
    tb.expectEqual(RecordingOptions.default.quality, .ultra, "默认清晰度 原画")
    tb.expectEqual(RecordingOptions.default.countdownSeconds, 0, "默认不倒计时")
    tb.expectEqual(RecordingOptions.default.capturesSystemAudio, false, "默认不录系统声音")
    tb.expectEqual(RecordingResult(url: URL(fileURLWithPath: "/tmp/a.mp4"), duration: 1, frameCount: 1,
                                 pixelSize: RecordingPixelSize(width: 2, height: 2)).audioFrameCount, 0,
                 "RecordingResult 默认 audioFrameCount = 0")
    let tall = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 100, height: 2000),
                               screenFrame: screen, scale: 1)
    tb.expectEqual(RecordingGeometry.pixelSize(for: tall), RecordingPixelSize(width: 100, height: 2000), "原画不缩")
    tb.expectEqual(RecordingGeometry.pixelSize(for: tall, quality: .hd), RecordingPixelSize(width: 54, height: 1080),
                 "高清压到高 1080（宽等比 54）")
    tb.expectEqual(RecordingGeometry.pixelSize(for: tall, quality: .sd), RecordingPixelSize(width: 36, height: 720),
                 "标清压到高 720（宽等比 36）")
    let wide = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 2000, height: 100),
                               screenFrame: screen, scale: 1)
    tb.expectEqual(RecordingGeometry.pixelSize(for: wide, quality: .hd), RecordingPixelSize(width: 2000, height: 100),
                 "不超过上限时清晰度不改变尺寸（不放大）")
    let oddTall = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 999, height: 2000),
                                  screenFrame: screen, scale: 1)
    tb.expectEqual(RecordingGeometry.pixelSize(for: oddTall, quality: .hd), RecordingPixelSize(width: 538, height: 1080),
                 "等比后宽度 539.46 四舍五入到偶数 538")
    tb.expectEqual(RecordingGeometry.evenPixelValue(3), 2, "3 取偶 → 2")
    tb.expectEqual(RecordingGeometry.evenPixelValue(4.4), 4, "4.4 → 4")
    tb.expectEqual(RecordingGeometry.evenPixelValue(0.1), 2, "最小 2")
    tb.expectEqual(RecordingGeometry.evenPixelValue(.nan), 2, "NaN → 2（不 trap）")
    tb.expectEqual(RecordingGeometry.evenPixelValue(CGFloat.infinity), 2, "+inf → 2（不 trap）")
    tb.expectEqual(RecordingGeometry.evenPixelValue(-CGFloat.infinity), 2, "-inf → 2（不 trap）")
    tb.expectEqual(RecordingGeometry.evenPixelValue(1e18), 1_000_000, "极大值被夹到上限（不 trap）")
    tb.expectEqual(RecordingQuality.hd.displayName, L10n.t("高清 1080p", "HD 1080p"), "高清显示名")
    tb.expectEqual(RecordingQuality.sd.maxPixelHeight, 720, "标清上限 720")

    // MARK: 计时显示
    tb.expectEqual(RecordingGeometry.formatElapsed(0), "00:00", "0 秒")
    tb.expectEqual(RecordingGeometry.formatElapsed(5.9), "00:05", "5.9 秒向下取整")
    tb.expectEqual(RecordingGeometry.formatElapsed(65), "01:05", "1 分 05 秒")
    tb.expectEqual(RecordingGeometry.formatElapsed(3599), "59:59", "59:59")
    tb.expectEqual(RecordingGeometry.formatElapsed(3661), "61:01", "分钟超过 99 不进位成小时")
    tb.expectEqual(RecordingGeometry.formatElapsed(-3), "00:00", "负数按 0")

    // MARK: 默认文件名 / 输出路径
    let utc = TimeZone(identifier: "UTC")!
    let epoch = Date(timeIntervalSince1970: 0)
    tb.expectEqual(RecordingGeometry.defaultOutputFileName(date: epoch, timeZone: utc), "tShot 1970-01-01 00.00.00.mp4", "Unix 纪元文件名")
    var components = DateComponents()
    components.year = 2026; components.month = 12; components.day = 21
    components.hour = 18; components.minute = 20; components.second = 5
    components.timeZone = utc
    if let date = Calendar(identifier: .gregorian).date(from: components) {
        tb.expectEqual(RecordingGeometry.defaultOutputFileName(date: date, timeZone: utc), "tShot 2026-12-21 18.20.05.mp4",
                     "普通日期文件名格式与截图一致")
    } else {
        tb.expect(false, "构造测试日期失败")
    }
    let dir = URL(fileURLWithPath: "/tmp/recordings")
    tb.expectEqual(RecordingGeometry.defaultOutputURL(date: epoch, timeZone: utc, directory: dir).path,
                 "/tmp/recordings/tShot 1970-01-01 00.00.00.mp4", "默认输出路径 = 目录 + 文件名")
    tb.expect(RecordingGeometry.defaultOutputFileName().hasSuffix(".mp4"), "默认文件名以 .mp4 结尾")

    // MARK: 错误文案
    tb.expect(RecordingError.alreadyRecording.errorDescription?.contains(L10n.t("已经在录制", "Already recording")) == true, "alreadyRecording 描述")
    tb.expect(RecordingError.notRecording.errorDescription?.contains(L10n.t("没有在录制", "Not recording")) == true, "notRecording 描述")
    tb.expect(RecordingError.invalidRegion.errorDescription?.contains(L10n.t("不合法", "Invalid recording region")) == true, "invalidRegion 描述")
    tb.expect(RecordingError.displayUnavailable(7).errorDescription?.contains("7") == true, "displayUnavailable 带 displayID")
    tb.expect(RecordingError.streamFailed("abc").errorDescription?.contains("abc") == true, "streamFailed 带原因")
    tb.expect(RecordingError.writerFailed("xyz").errorDescription?.contains("xyz") == true, "writerFailed 带原因")
    tb.expect(RecordingError.emptyRecording.errorDescription?.contains(L10n.t("没有录到", "No frames were recorded")) == true, "emptyRecording 描述")

    // MARK: ScreenRecorder 生命周期（mock）
    // 1) 正常录制：start 参数传递 → 来帧 → stop 收尾（先停流，再等队列，再 finish）
    let stream = MockStream()
    let writer = MockWriter()
    let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
    tb.expect(!recorder.isRecording, "初始未录制")

    let startResult = rRun { try await recorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = startResult {
        tb.expect(false, "start 不应失败：\(error)")
    }
    tb.expect(recorder.isRecording, "start 后 isRecording")
    tb.expectEqual(stream.startCount, 1, "流 start 一次")
    tb.expectEqual(stream.lastRegion, region, "流收到同一个 region")
    tb.expectEqual(stream.lastOptions, .default, "流收到默认 options")
    tb.expectEqual(writer.startedURL, outputURL, "写入器收到输出路径")
    tb.expectEqual(writer.startedPixelSize, RecordingPixelSize(width: 600, height: 300), "写入器收到像素尺寸")
    tb.expectEqual(writer.startedFrameRate, 15, "写入器收到帧率 15")

    // 重复 start → .alreadyRecording，不改状态
    let doubleStart = rRun { try await recorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = doubleStart {
        tb.expectEqual((error as? RecordingError), .alreadyRecording, "重复 start → alreadyRecording")
    } else {
        tb.expect(false, "重复 start 应该抛错")
    }
    tb.expectEqual(stream.startCount, 1, "重复 start 不再启动流")

    // 来 3 帧
    for index in 0..<3 {
        if let buffer = rMockSampleBuffer(ptsSeconds: Double(index) / 15.0) {
            stream.emit(buffer)
        } else {
            tb.expect(false, "构造测试 CMSampleBuffer 失败（帧 \(index)）")
        }
    }
    let stopResult = rRun { try await recorder.stop() }
    switch stopResult {
    case .success(let result):
        tb.expectEqual(result.frameCount, 3, "stop 结果包含 3 帧")
        tb.expectEqual(result.url, outputURL, "stop 结果 url 正确")
    case .failure(let error):
        tb.expect(false, "stop 不应失败：\(error)")
    }
    tb.expect(writer.appendCount >= 1, "帧经队列送进写入器（实际 \(writer.appendCount)）")
    tb.expectEqual(writer.appendCount, 3, "3 帧都写进写入器")
    tb.expect(writer.finished, "stop 调用了 writer.finish")
    tb.expectEqual(stream.stopCount, 1, "stop 调用了流 stop")
    tb.expect(!recorder.isRecording, "stop 后 isRecording 为 false")

    // stop 之后再 stop → .notRecording
    let stopAgain = rRun { try await recorder.stop() }
    if case .failure(let error) = stopAgain {
        tb.expectEqual((error as? RecordingError), .notRecording, "重复 stop → notRecording")
    } else {
        tb.expect(false, "重复 stop 应该抛错")
    }

    // 未开始就 stop → .notRecording
    let freshStream = MockStream()
    let freshRecorder = ScreenRecorder(stream: freshStream, makeWriter: { _ in MockWriter() })
    if case .failure(let error) = rRun({ try await freshRecorder.stop() }) {
        tb.expectEqual((error as? RecordingError), .notRecording, "没开始就 stop → notRecording")
    } else {
        tb.expect(false, "没开始 stop 应该抛错")
    }

    // 2) 无效 region → .invalidRegion，不碰流和写入器
    let invalidStream = MockStream()
    let invalidWriter = MockWriter()
    let invalidRecorder = ScreenRecorder(stream: invalidStream, makeWriter: { _ in invalidWriter })
    let badRegion = RecordingRegion(displayID: 1, selection: .zero, screenFrame: screen, scale: 2)
    if case .failure(let error) = rRun({ try await invalidRecorder.start(region: badRegion, outputURL: outputURL) }) {
        tb.expectEqual((error as? RecordingError), .invalidRegion, "无效 region → invalidRegion")
    } else {
        tb.expect(false, "无效 region 应该抛错")
    }
    tb.expectEqual(invalidStream.startCount, 0, "无效 region 不启动流")
    tb.expect(invalidWriter.startedURL == nil, "无效 region 不启动写入器")
    tb.expect(!invalidRecorder.isRecording, "无效 region 后仍未录制")

    // 3) 写入器启动失败 → 原样抛出，状态保持未录制；流与写入器并发起步，已起的流要回滚停掉
    let wFailWriter = MockWriter()
    wFailWriter.startError = RecordingError.writerFailed("磁盘满了")
    let wFailStream = MockStream()
    let wFailRecorder = ScreenRecorder(stream: wFailStream, makeWriter: { _ in wFailWriter })
    if case .failure(let error) = rRun({ try await wFailRecorder.start(region: region, outputURL: outputURL) }) {
        tb.expectEqual((error as? RecordingError), .writerFailed("磁盘满了"), "写入器失败原样抛出")
    } else {
        tb.expect(false, "写入器失败应该抛错")
    }
    tb.expect(wFailStream.startCount <= 1, "写入器失败时流最多并发起步一次")
    tb.expectEqual(wFailStream.stopCount, wFailStream.startCount, "写入器失败：已并发启动的流回滚停掉（start/stop 配对）")
    tb.expect(!wFailRecorder.isRecording, "写入器失败后仍未录制")

    // 4) 流启动失败 → 写入器被 cancel，状态回到未录制
    let sFailStream = MockStream()
    sFailStream.startError = RecordingError.streamFailed("没权限")
    let sFailWriter = MockWriter()
    let sFailRecorder = ScreenRecorder(stream: sFailStream, makeWriter: { _ in sFailWriter })
    if case .failure(let error) = rRun({ try await sFailRecorder.start(region: region, outputURL: outputURL) }) {
        tb.expectEqual((error as? RecordingError), .streamFailed("没权限"), "流失败原样抛出")
    } else {
        tb.expect(false, "流失败应该抛错")
    }
    tb.expect(sFailWriter.cancelled, "流启动失败 → 写入器 cancel 清掉半成品")
    tb.expect(!sFailRecorder.isRecording, "流失败后仍未录制")

    // 5) cancel：停流 + cancel 写入器，之后不能再 stop
    let cStream = MockStream()
    let cWriter = MockWriter()
    let cRecorder = ScreenRecorder(stream: cStream, makeWriter: { _ in cWriter })
    _ = rRun { try await cRecorder.start(region: region, outputURL: outputURL) }
    _ = rRun { await cRecorder.cancel() }
    tb.expect(cWriter.cancelled, "cancel 调用了 writer.cancel")
    tb.expectEqual(cStream.stopCount, 1, "cancel 停了流")
    tb.expect(!cRecorder.isRecording, "cancel 后 isRecording 为 false")
    tb.expect(!cWriter.finished, "cancel 不调用 finish")
    if case .failure(let error) = rRun({ try await cRecorder.stop() }) {
        tb.expectEqual((error as? RecordingError), .notRecording, "cancel 后 stop → notRecording")
    } else {
        tb.expect(false, "cancel 后 stop 应该抛错")
    }

    // 6) options 帧率归一化后传给写入器
    let optStream = MockStream()
    let optWriter = MockWriter()
    let optRecorder = ScreenRecorder(stream: optStream, makeWriter: { _ in optWriter })
    _ = rRun { try await optRecorder.start(region: region, outputURL: outputURL,
                                            options: RecordingOptions(frameRate: 240, showsCursor: false, capturesSystemAudio: false)) }
    tb.expectEqual(optWriter.startedFrameRate, 60, "帧率 240 归一化成 60 传给写入器")
    tb.expectEqual(optStream.lastOptions?.frameRate, 240, "流收到原始 options（由实现自己归一化）")
    tb.expectEqual(optStream.lastOptions?.showsCursor, false, "showsCursor 传给流")

    // 6.5) 系统声音：options 打开音频 → 写入器收到 includesAudio=true，音频帧经队列写入并计入结果
    let audioStream = MockStream()
    let audioWriter = MockWriter()
    let audioRecorder = ScreenRecorder(stream: audioStream, makeWriter: { _ in audioWriter })
    var audioOptions = RecordingOptions.default
    audioOptions.capturesSystemAudio = true
    _ = rRun { try await audioRecorder.start(region: region, outputURL: outputURL, options: audioOptions) }
    tb.expectEqual(audioWriter.startedIncludesAudio, true, "开声音时写入器收到 includesAudio=true")
    tb.expectEqual(audioStream.lastOptions?.capturesSystemAudio, true, "流收到 capturesSystemAudio=true")
    if let videoBuffer = rMockSampleBuffer(ptsSeconds: 0) { audioStream.emit(videoBuffer) }
    if let a1 = rMockSampleBuffer(ptsSeconds: 0.0) { audioStream.emitAudio(a1) }
    if let a2 = rMockSampleBuffer(ptsSeconds: 0.02) { audioStream.emitAudio(a2) }
    let audioStop = rRun { try await audioRecorder.stop() }
    switch audioStop {
    case .success(let result):
        tb.expectEqual(result.audioFrameCount, 2, "结果包含 2 帧音频")
        tb.expectEqual(result.frameCount, 1, "结果仍包含 1 帧视频")
    case .failure(let error):
        tb.expect(false, "带音频录制 stop 不应失败：\(error)")
    }
    tb.expectEqual(audioWriter.appendAudioCount, 2, "2 帧音频都送进写入器")

    // 默认（不开声音）时 includesAudio=false
    let silentStream = MockStream()
    let silentWriter = MockWriter()
    let silentRecorder = ScreenRecorder(stream: silentStream, makeWriter: { _ in silentWriter })
    _ = rRun { try await silentRecorder.start(region: region, outputURL: outputURL) }
    tb.expectEqual(silentWriter.startedIncludesAudio, false, "默认 includesAudio=false")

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
                                     makeMicrophone: { _ in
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
    if case .failure(let error) = gifStart { tb.expect(false, "GIF start 不应失败：\(error)") }
    tb.expectEqual(gifFactoryFormats, [.gif], "写入器工厂收到 GIF 格式")
    tb.expectEqual(gifMockWriter.startedFormat, .gif, "写入器收到 GIF 格式")
    tb.expectEqual(gifMockWriter.startedFrameRate, 24, "GIF 采样率 24 传给写入器")
    tb.expectEqual(gifMockWriter.startedIncludesAudio, false, "GIF 不写音轨")
    tb.expectEqual(gifStream.lastOptions?.capturesSystemAudio, false, "GIF 强制关闭系统声音采集")
    tb.expectEqual(gifStream.lastOptions?.capturesMicrophone, false, "GIF 强制关闭麦克风选项")
    tb.expectEqual(gifStream.lastOptions?.frameRate, 60, "其它采集选项原样传给流")
    tb.expectEqual(gifMicCreated, 0, "GIF 不创建麦克风采集")
    if let gifFrame = rMockSampleBuffer(ptsSeconds: 0) { gifStream.emit(gifFrame) }
    if let gifAudio = rMockSampleBuffer(ptsSeconds: 0.0) { gifStream.emitAudio(gifAudio) }
    let gifStop = rRun { try await gifRecorder.stop() }
    switch gifStop {
    case .success(let result):
        tb.expectEqual(result.frameCount, 1, "GIF 视频帧照常写入")
        tb.expectEqual(result.audioFrameCount, 0, "GIF 结果没有音频帧")
    case .failure(let error):
        tb.expect(false, "GIF stop 不应失败：\(error)")
    }
    tb.expectEqual(gifMockWriter.appendAudioCount, 0, "GIF 不向写入器送音频帧")

    // GIF 采样率越界归一化；默认采样率 15
    let gifClampStream = MockStream()
    let gifClampWriter = MockWriter()
    let gifClampRecorder = ScreenRecorder(stream: gifClampStream, makeWriter: { _ in gifClampWriter })
    _ = rRun { try await gifClampRecorder.start(region: region, outputURL: outputURL,
                                                 format: .gif, gifSampleRate: 999) }
    tb.expectEqual(gifClampWriter.startedFrameRate, 30, "GIF 采样率 999 归一化成 30 传给写入器")
    _ = rRun { try await gifClampRecorder.stop() }
    let gifDefaultStream = MockStream()
    let gifDefaultWriter = MockWriter()
    let gifDefaultRecorder = ScreenRecorder(stream: gifDefaultStream, makeWriter: { _ in gifDefaultWriter })
    _ = rRun { try await gifDefaultRecorder.start(region: region, outputURL: outputURL, format: .gif) }
    tb.expectEqual(gifDefaultWriter.startedFrameRate, 15, "GIF 默认采样率 15 传给写入器")
    _ = rRun { try await gifDefaultRecorder.stop() }

    // HEIC 动图：采样率上限 10 fps（HEIF 每帧最短 0.1 秒），同样不写音轨 / 不启动麦克风
    let heicsStream = MockStream()
    let heicsWriter = MockWriter()
    var heicsMicCreated = 0
    let heicsRecorder = ScreenRecorder(stream: heicsStream,
                                       makeWriter: { _ in heicsWriter },
                                       makeMicrophone: { _ in
                                           heicsMicCreated += 1
                                           return RecordingMicMock()
                                       })
    var heicsOptions = RecordingOptions(frameRate: 60)
    heicsOptions.capturesSystemAudio = true
    heicsOptions.capturesMicrophone = true
    _ = rRun { try await heicsRecorder.start(region: region, outputURL: outputURL, options: heicsOptions,
                                             format: .heics, gifSampleRate: 999) }
    tb.expectEqual(heicsWriter.startedFormat, .heics, "写入器收到 HEIC 动图格式")
    tb.expectEqual(heicsWriter.startedFrameRate, 10, "HEIC 动图采样率 999 归一化成 10 传给写入器")
    tb.expectEqual(heicsWriter.startedIncludesAudio, false, "HEIC 动图不写音轨")
    tb.expectEqual(heicsStream.lastOptions?.capturesSystemAudio, false, "HEIC 动图强制关闭系统声音采集")
    tb.expectEqual(heicsMicCreated, 0, "HEIC 动图不创建麦克风采集")
    _ = rRun { try await heicsRecorder.stop() }

    // HEVC：走 AVFoundation 写入器，支持音轨，帧率走录制帧率（不归一化成采样率）
    let hevcStream = MockStream()
    let hevcWriter = MockWriter()
    let hevcRecorder = ScreenRecorder(stream: hevcStream, makeWriter: { _ in hevcWriter })
    _ = rRun { try await hevcRecorder.start(region: region, outputURL: outputURL, format: .hevc, gifSampleRate: 999) }
    tb.expectEqual(hevcWriter.startedFormat, .hevc, "写入器收到 HEVC 格式")
    tb.expectEqual(hevcWriter.startedFrameRate, 15, "HEVC 用录制帧率（默认 15），不吃动图采样率")
    _ = rRun { try await hevcRecorder.stop() }

    // 7) finish 失败（例如空录制）向上抛
    let eStream = MockStream()
    let eWriter = MockWriter()
    eWriter.finishError = RecordingError.emptyRecording
    let eRecorder = ScreenRecorder(stream: eStream, makeWriter: { _ in eWriter })
    _ = rRun { try await eRecorder.start(region: region, outputURL: outputURL) }
    if case .failure(let error) = rRun({ try await eRecorder.stop() }) {
        tb.expectEqual((error as? RecordingError), .emptyRecording, "finish 的 emptyRecording 向上抛")
    } else {
        tb.expect(false, "finish 失败应该抛错")
    }
    tb.expect(!eRecorder.isRecording, "finish 失败后 isRecording 也为 false")

    // MARK: 生命周期并发（启动中 stop/cancel / 重复 start / deinit 兜底 / 停止中到达的帧）

    // 8) 启动中重复 start → alreadyRecording；启动中 stop 等待该次 start 回滚，不发布 recording=true
    do {
        let gatedStream = GatedStartStream()
        let gatedWriter = MockWriter()
        let gatedMic = RecordingMicMock()
        let gatedCamera = RecordingCameraMock()
        let gatedRecorder = ScreenRecorder(stream: gatedStream,
                                           makeWriter: { _ in gatedWriter },
                                           makeMicrophone: { _ in gatedMic },
                                           makeCamera: { gatedCamera })
        var gatedOptions = RecordingOptions.default
        gatedOptions.capturesMicrophone = true
        gatedOptions.showsCamera = true

        let startSemaphore = DispatchSemaphore(value: 0)
        var startError: Error?
        var startSucceeded = false
        Task {
            do {
                try await gatedRecorder.start(region: region, outputURL: outputURL, options: gatedOptions)
                startSucceeded = true
            } catch {
                startError = error
            }
            startSemaphore.signal()
        }
        tb.expect(gatedStream.waitUntilStartEntered(), "启动中：start 卡在 await stream.start")
        tb.expect(gatedMic.startCount == 1, "启动中：麦克风已启动")
        tb.expect(gatedCamera.startCount == 1, "启动中：摄像头已启动")
        tb.expect(gatedWriter.waitUntilStarted(), "启动中：写入器并发起步已完成（与卡住的流同时在飞）")
        tb.expect(gatedWriter.startedURL == outputURL, "启动中：写入器已启动")
        tb.expect(!gatedRecorder.isRecording, "启动中：isRecording 仍为 false")

        // 并发 start 不能双双通过 guard
        let gatedDuplicate = rRun { try await gatedRecorder.start(region: region, outputURL: outputURL) }
        if case .failure(let error) = gatedDuplicate {
            tb.expectEqual(error as? RecordingError, .alreadyRecording, "启动中重复 start → alreadyRecording")
        } else {
            tb.expect(false, "启动中重复 start 应抛错")
        }
        tb.expectEqual(gatedStream.startCount, 1, "重复 start 不再启动流")

        // 启动中点停止：stop 必须等 start 回滚，期间不结束
        let stopSemaphore = DispatchSemaphore(value: 0)
        var stopError: Error?
        Task {
            do {
                _ = try await gatedRecorder.stop()
            } catch {
                stopError = error
            }
            stopSemaphore.signal()
        }
        tb.expect(stopSemaphore.wait(timeout: .now() + 0.05) == .timedOut, "启动中 stop 等该次 start 结束（未提前返回）")
        gatedStream.releaseStart()
        tb.expect(startSemaphore.wait(timeout: .now() + 5) == .success, "释放开始闸门后 start 结束")
        tb.expect(stopSemaphore.wait(timeout: .now() + 5) == .success, "回滚后 stop 结束")
        tb.expect(!startSucceeded, "被停止打断的 start 不得成功返回")
        tb.expect(startError != nil, "被停止打断的 start 抛错")
        if let stopError {
            tb.expectEqual(stopError as? RecordingError, .notRecording, "启动中 stop → notRecording")
            tb.expect(ScreenRecorder.isCancellation(stopError), "启动中 stop 的 notRecording 识别为正常取消")
        } else {
            tb.expect(false, "启动中 stop 应以 notRecording 失败")
        }
        if let startError {
            tb.expect(ScreenRecorder.isCancellation(startError), "启动被停止打断的 start 错误识别为正常取消")
        }
        tb.expect(!gatedRecorder.isRecording, "启动被取消后不发布 recording=true（无幽灵录制）")
        tb.expectEqual(gatedStream.stopCount, 1, "回滚停止已启动的抓屏流")
        tb.expect(gatedMic.stopCount == 1, "回滚停止已启动的麦克风")
        tb.expect(gatedCamera.stopCount == 1, "回滚停止已启动的摄像头")
        tb.expect(gatedWriter.cancelled, "回滚取消已启动的写入器")
        tb.expect(!gatedWriter.finished, "回滚不调用 finish")

        // 回滚后状态回到 idle：可以重新开始并正常停止
        gatedStream.releaseStart()
        if case .failure(let error) = rRun({ try await gatedRecorder.start(region: region, outputURL: outputURL) }) {
            tb.expect(false, "回滚后再次 start 不应失败：\(error)")
        }
        tb.expect(gatedRecorder.isRecording, "回滚后可再次 start 并进入录制")
        if case .failure(let error) = rRun({ try await gatedRecorder.stop() }) {
            tb.expect(false, "回滚后再次 stop 不应失败：\(error)")
        }
        tb.expect(!gatedRecorder.isRecording, "再次 stop 后结束录制")
    }

    // 9) 启动中 cancel：同样取消并等待 start 回滚，不发布 recording=true
    do {
        let cancelStream = GatedStartStream()
        let cancelWriter = MockWriter()
        let cancelMic = RecordingMicMock()
        let cancelRecorder = ScreenRecorder(stream: cancelStream,
                                            makeWriter: { _ in cancelWriter },
                                            makeMicrophone: { _ in cancelMic })
        var cancelOptions = RecordingOptions.default
        cancelOptions.capturesMicrophone = true
        let startSemaphore = DispatchSemaphore(value: 0)
        var startSucceeded = false
        Task {
            do {
                try await cancelRecorder.start(region: region, outputURL: outputURL, options: cancelOptions)
                startSucceeded = true
            } catch {
                // 被取消抛错
            }
            startSemaphore.signal()
        }
        tb.expect(cancelStream.waitUntilStartEntered(), "启动中 cancel：start 卡在 await stream.start")
        let cancelSemaphore = DispatchSemaphore(value: 0)
        Task {
            await cancelRecorder.cancel()
            cancelSemaphore.signal()
        }
        tb.expect(cancelSemaphore.wait(timeout: .now() + 0.05) == .timedOut, "启动中 cancel 等该次 start 回滚")
        cancelStream.releaseStart()
        tb.expect(startSemaphore.wait(timeout: .now() + 5) == .success, "cancel 后 start 结束")
        tb.expect(cancelSemaphore.wait(timeout: .now() + 5) == .success, "回滚后 cancel 结束")
        tb.expect(!startSucceeded, "被 cancel 打断的 start 不得成功返回")
        tb.expect(!cancelRecorder.isRecording, "启动中 cancel 后不发布 recording=true")
        tb.expectEqual(cancelStream.stopCount, 1, "cancel 回滚停止抓屏流")
        tb.expect(cancelMic.stopCount == 1, "cancel 回滚停止麦克风")
        tb.expect(cancelWriter.cancelled, "cancel 回滚取消写入器")
        tb.expect(!cancelWriter.finished, "cancel 回滚不调用 finish")
    }

    // 10) 启动回滚后到达的帧不再写入（无主对象也不写文件）
    do {
        let orphanStream = GatedStartStream()
        let orphanWriter = MockWriter()
        let orphanRecorder = ScreenRecorder(stream: orphanStream, makeWriter: { _ in orphanWriter })
        let startSemaphore = DispatchSemaphore(value: 0)
        Task {
            _ = try? await orphanRecorder.start(region: region, outputURL: outputURL)
            startSemaphore.signal()
        }
        tb.expect(orphanStream.waitUntilStartEntered(), "无主 start：卡在 await stream.start")
        let cancelSemaphore = DispatchSemaphore(value: 0)
        Task {
            await orphanRecorder.cancel()
            cancelSemaphore.signal()
        }
        orphanStream.releaseStart()
        _ = startSemaphore.wait(timeout: .now() + 5)
        _ = cancelSemaphore.wait(timeout: .now() + 5)
        if let lateFrame = rMockSampleBuffer(ptsSeconds: 0) { orphanStream.emit(lateFrame) }
        tb.expectEqual(orphanWriter.appendCount, 0, "被取消的启动对象之后到达的帧不写入")
        tb.expect(!orphanRecorder.isRecording, "被取消的启动对象保持未录制")
    }

    // 11) 停止过程中到达的帧：生命周期已置 stopping，直接丢弃（不进收尾中的文件）
    do {
        let slowStream = MockStream()
        let stopGate = AsyncGate()
        slowStream.stopDelay = stopGate
        let stopEntered = DispatchSemaphore(value: 0)
        slowStream.onStopStart = { stopEntered.signal() }
        let slowWriter = MockWriter()
        let slowRecorder = ScreenRecorder(stream: slowStream, makeWriter: { _ in slowWriter })
        _ = rRun { try await slowRecorder.start(region: region, outputURL: outputURL) }
        let stopSemaphore = DispatchSemaphore(value: 0)
        var stopResult: RecordingResult?
        Task {
            stopResult = try? await slowRecorder.stop()
            stopSemaphore.signal()
        }
        tb.expect(stopEntered.wait(timeout: .now() + 5) == .success, "停止已进入 stream.stop（等待期间）")
        if let lateFrame = rMockSampleBuffer(ptsSeconds: 0.2) { slowStream.emit(lateFrame) }
        stopGate.open()
        tb.expect(stopSemaphore.wait(timeout: .now() + 5) == .success, "停止完成")
        tb.expect(stopResult != nil, "停止返回结果")
        tb.expectEqual(slowWriter.appendCount, 0, "停止开始后到达的帧不写入收尾中的文件")
        tb.expect(slowWriter.finished, "停止最终调用 finish")
    }

    // 12) deinit 兜底：未 stop/cancel 直接释放也停流 + 取消写入器
    do {
        let deinitStream = MockStream()
        let deinitStopSemaphore = DispatchSemaphore(value: 0)
        deinitStream.onStopStart = { deinitStopSemaphore.signal() }
        let deinitWriter = MockWriter()
        let deinitCancelSemaphore = DispatchSemaphore(value: 0)
        deinitWriter.onCancel = { deinitCancelSemaphore.signal() }
        do {
            let deinitRecorder = ScreenRecorder(stream: deinitStream, makeWriter: { _ in deinitWriter })
            _ = rRun { try await deinitRecorder.start(region: region, outputURL: outputURL) }
            tb.expect(deinitRecorder.isRecording, "deinit 前在录制")
        }
        tb.expect(deinitStopSemaphore.wait(timeout: .now() + 3) == .success, "deinit 兜底停止抓屏流")
        tb.expect(deinitCancelSemaphore.wait(timeout: .now() + 3) == .success, "deinit 兜底取消写入器")
        tb.expect(!deinitWriter.finished, "deinit 兜底不调用 finish")
    }

    // MARK: 流错误判读 / 取消识别（ScreenCaptureKit 停流错误不静默吞掉）
    do {
        let domain = ScreenStreamErrorClassification.streamErrorDomain
        tb.expectEqual(domain, "com.apple.ScreenCaptureKit.SCStreamErrorDomain", "SCStreamErrorDomain 常量值")
        tb.expect(ScreenStreamErrorClassification.isAlreadyStopped(NSError(domain: domain, code: -3808)),
                  "AttemptToStopStreamState(-3808) 视为已停")
        tb.expect(ScreenStreamErrorClassification.isAlreadyStopped(NSError(domain: domain, code: -3817)),
                  "UserStopped(-3817) 视为已停")
        tb.expect(ScreenStreamErrorClassification.isAlreadyStopped(NSError(domain: domain, code: -3821)),
                  "SystemStoppedStream(-3821) 视为已停")
        tb.expect(!ScreenStreamErrorClassification.isAlreadyStopped(NSError(domain: domain, code: -3811)),
                  "InternalError(-3811) 不算已停")
        tb.expect(!ScreenStreamErrorClassification.isAlreadyStopped(NSError(domain: NSPOSIXErrorDomain, code: -3808)),
                  "别的错误域同码不算已停")
        tb.expect(!ScreenStreamErrorClassification.isAlreadyStopped(RecordingError.streamFailed("x")),
                  "RecordingError 不算已停")
        tb.expectEqual(ScreenStreamErrorClassification.message(for: RecordingError.streamFailed("abc")),
                       "抓屏失败：abc", "错误描述优先取 LocalizedError")
        let rawError = NSError(domain: "TestDomain", code: 7,
                               userInfo: [NSLocalizedDescriptionKey: "模拟系统错误"])
        tb.expectEqual(ScreenStreamErrorClassification.message(for: rawError), "模拟系统错误", "普通 NSError 取 localizedDescription")

        tb.expect(ScreenRecorder.isCancellation(RecordingError.notRecording), "notRecording 识别为正常取消")
        tb.expect(!ScreenRecorder.isCancellation(RecordingError.streamFailed("x")), "streamFailed 不算正常取消")
        tb.expect(!ScreenRecorder.isCancellation(RecordingError.emptyRecording), "emptyRecording 不算正常取消")
        tb.expect(!ScreenRecorder.isCancellation(RecordingError.writerFailed("x")), "writerFailed 不算正常取消")
    }

    // MARK: 流被系统停掉 / 停流失败：错误传给上层，stop() 抛错不静默截断
    do {
        // 1) 录制中系统停流（didStopWithError）：回调上层 + stop() 抛 streamFailed
        let failStream = GatedStartStream()
        let failWriter = MockWriter()
        let failRecorder = ScreenRecorder(stream: failStream, makeWriter: { _ in failWriter })
        var reported: [RecordingError] = []
        failRecorder.onStreamFailure = { reported.append($0) }
        let startSemaphore = DispatchSemaphore(value: 0)
        var startFailure: Error?
        Task {
            do {
                try await failRecorder.start(region: region, outputURL: outputURL)
            } catch {
                startFailure = error
            }
            startSemaphore.signal()
        }
        tb.expect(failStream.waitUntilStartEntered(), "流失败测试：start 卡在等流启动")
        failStream.releaseStart()
        tb.expect(startSemaphore.wait(timeout: .now() + 5) == .success, "流失败测试：start 完成")
        tb.expect(startFailure == nil, "流失败测试：正常进入录制")
        tb.expect(failRecorder.isRecording, "流失败测试：首轮进入录制")
        tb.expect(reported.isEmpty, "流失败测试：正常启动不上报")
        if let frame = rMockSampleBuffer(ptsSeconds: 0) { failStream.emit(frame) }
        tb.expect(failRecorder.streamFailureDescription == nil, "流失败测试：初始没有流失败")
        failStream.onStreamFailure?("屏幕录制权限被收回")
        tb.expectEqual(failRecorder.streamFailureDescription, "屏幕录制权限被收回", "录制中流失败记下原因")
        tb.expectEqual(reported, [.streamFailed("屏幕录制权限被收回")], "录制中流失败立刻回调上层")
        if case .failure(let error) = rRun({ try await failRecorder.stop() }) {
            tb.expectEqual(error as? RecordingError, .streamFailed("屏幕录制权限被收回"), "流失败后 stop() 抛 streamFailed")
        } else {
            tb.expect(false, "流失败后 stop() 应抛错而不是静默返回截断成片")
        }
        tb.expect(failWriter.finished, "流失败后 stop() 仍会收尾写入器（保留已有帧）")
        tb.expect(!failRecorder.isRecording, "流失败 stop 后回到未录制")
        tb.expectEqual(failStream.stopCount, 1, "流失败 stop 调用了流 stop")

        // 2) stop() 进行中 stopCapture 抛真错误（流在 stop() 里上报）：记下原因并在收尾后抛 streamFailed
        let stopErrStream = GatedStartStream()
        let stopErrWriter = MockWriter()
        let stopErrRecorder = ScreenRecorder(stream: stopErrStream, makeWriter: { _ in stopErrWriter })
        let seStart = DispatchSemaphore(value: 0)
        Task {
            _ = try? await stopErrRecorder.start(region: region, outputURL: outputURL)
            seStart.signal()
        }
        tb.expect(stopErrStream.waitUntilStartEntered(), "停流失败：start 卡在等流启动")
        stopErrStream.releaseStart()
        tb.expect(seStart.wait(timeout: .now() + 5) == .success, "停流失败：start 完成")
        if let frame = rMockSampleBuffer(ptsSeconds: 0) { stopErrStream.emit(frame) }
        stopErrStream.stopFailureMessage = "停流失败：模拟错误"
        if case .failure(let error) = rRun({ try await stopErrRecorder.stop() }) {
            tb.expectEqual(error as? RecordingError, .streamFailed("停流失败：模拟错误"), "停流失败后 stop() 抛 streamFailed")
        } else {
            tb.expect(false, "停流失败后 stop() 应抛错")
        }
        tb.expect(stopErrWriter.finished, "停流失败后仍收尾写入器（不丢已有帧）")
        tb.expectEqual(stopErrRecorder.streamFailureDescription, "停流失败：模拟错误", "停流失败原因留在 streamFailureDescription")

        // 4) 启动中系统停流：start 抛 streamFailed（不当成「启动已取消」），回滚取消写入器
        let startPhaseStream = GatedStartStream()
        let startPhaseWriter = MockWriter()
        let startPhaseRecorder = ScreenRecorder(stream: startPhaseStream, makeWriter: { _ in startPhaseWriter })
        let spStart = DispatchSemaphore(value: 0)
        var spError: Error?
        Task {
            do {
                try await startPhaseRecorder.start(region: region, outputURL: outputURL)
            } catch {
                spError = error
            }
            spStart.signal()
        }
        tb.expect(startPhaseStream.waitUntilStartEntered(), "启动中停流：start 卡在等流启动")
        startPhaseStream.onStreamFailure?("启动中系统停流")
        tb.expectEqual(startPhaseRecorder.streamFailureDescription, "启动中系统停流", "启动中流失败也记下原因")
        startPhaseStream.releaseStart()
        tb.expect(spStart.wait(timeout: .now() + 5) == .success, "启动中停流：start 结束")
        if let spError {
            tb.expectEqual(spError as? RecordingError, .streamFailed("启动中系统停流"),
                           "启动中系统停流 → start 抛 streamFailed")
            tb.expect(!ScreenRecorder.isCancellation(spError), "流失败不被当成正常取消")
        } else {
            tb.expect(false, "启动中系统停流应抛错")
        }
        tb.expect(!startPhaseRecorder.isRecording, "启动中系统停流不发布录制")
        tb.expect(startPhaseWriter.cancelled, "启动中系统停流回滚取消写入器")
        tb.expectEqual(startPhaseStream.stopCount, 1, "启动中系统停流回滚停流")

        // 5) 流已停止之后迟到的上报不覆盖 / 不再回调
        let lateStream = GatedStartStream()
        let lateWriter = MockWriter()
        let lateRecorder = ScreenRecorder(stream: lateStream, makeWriter: { _ in lateWriter })
        var lateReported: [RecordingError] = []
        lateRecorder.onStreamFailure = { lateReported.append($0) }
        lateStream.onStreamFailure?("空闲时的上报")
        tb.expect(lateRecorder.streamFailureDescription == nil, "空闲时流上报被忽略")
        tb.expect(lateReported.isEmpty, "空闲时流上报不回调上层")
    }

    // MARK: GIF 写入器（ImageIO 真实编码：抽帧 / 延迟量化 / 循环 / 无音频）
    let gifRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-gif-writer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: gifRoot) }
    do {
        try FileManager.default.createDirectory(at: gifRoot, withIntermediateDirectories: true)

        // 60 fps 源帧 0...0.9 秒，按 10 fps 采样 → 应有 10 帧、总时长 1.0 秒
        let gifURL = gifRoot.appendingPathComponent("sample.gif")
        let gifWriter = AnimatedImageVideoWriter()
        try gifWriter.start(writingTo: gifURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                            frameRate: 10, includesAudio: true, format: .gif)
        tb.expect(gifWriter.isReadyForMoreMediaData, "GIF 写入器 start 后可接帧")
        for index in 0..<55 {
            let gray = UInt8((index * 4) % 256)
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 60.0, gray: gray) {
                gifWriter.append(buffer)
            } else {
                tb.expect(false, "构造 GIF 测试帧失败（\(index)）")
                break
            }
        }
        if let audioBuffer = rMockSampleBuffer(ptsSeconds: 0.0) {
            gifWriter.appendAudio(audioBuffer)
        }
        tb.expectEqual(gifWriter.audioFrameCount, 0, "GIF 忽略音频帧")

        let gifFinish = rRun { try await gifWriter.finish() }
        switch gifFinish {
        case .success(let result):
            tb.expectEqual(result.frameCount, 10, "60 fps 源按 10 fps 采样出 10 帧")
            tb.expectEqual(result.audioFrameCount, 0, "GIF 结果没有音频帧")
            tb.expectEqual(result.pixelSize, RecordingPixelSize(width: 8, height: 8), "GIF 结果尺寸")
            tb.expectEqual(result.url, gifURL, "GIF 结果路径")
            tb.expectClose(result.duration, 1.0, "GIF 总时长 1.0 秒（10 帧 × 0.1s）", tolerance: 0.0001)
        case .failure(let error):
            tb.expect(false, "GIF finish 不应失败：\(error)")
        }
        tb.expect(!gifWriter.isReadyForMoreMediaData, "GIF finish 后不可再接帧")

        let gifData = try Data(contentsOf: gifURL)
        tb.expect(Array(gifData.prefix(3)) == Array("GIF".utf8), "写出的是 GIF 文件（GIF 魔数）")
        if let source = CGImageSourceCreateWithURL(gifURL as CFURL, nil) {
            tb.expectEqual(CGImageSourceGetCount(source), 10, "GIF 容器里也是 10 帧")
            let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            let containerGIF = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            tb.expectEqual(containerGIF?[kCGImagePropertyGIFLoopCount] as? Int, 0, "GIF 循环次数 0（无限循环）")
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
            tb.expect(delays.allSatisfy { abs($0 - 0.1) < 0.001 }, "10 fps 每帧延迟 0.1 秒（实际 \(delays)）")
            tb.expectClose(delaySum, 1.0, "GIF 各帧延迟累计 1.0 秒", tolerance: 0.001)
        } else {
            tb.expect(false, "GIF 文件应能被 ImageIO 读取")
        }

        // 帧率非法格式 / 空录制 / cancel
        let badWriter = AnimatedImageVideoWriter()
        do {
            try badWriter.start(writingTo: gifRoot.appendingPathComponent("bad.gif"),
                                pixelSize: RecordingPixelSize(width: 8, height: 8),
                                frameRate: 15, includesAudio: false, format: .mp4)
            tb.expect(false, "GIF 写入器应拒绝 MP4 格式")
        } catch {
            tb.expect(error is RecordingError, "拒绝非 GIF 格式抛 RecordingError")
        }

        let emptyURL = gifRoot.appendingPathComponent("empty.gif")
        let emptyWriter = AnimatedImageVideoWriter()
        try emptyWriter.start(writingTo: emptyURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                              frameRate: 15, includesAudio: false, format: .gif)
        if case .failure(let error) = rRun({ try await emptyWriter.finish() }) {
            tb.expectEqual(error as? RecordingError, .emptyRecording, "GIF 无帧收尾 → emptyRecording")
        } else {
            tb.expect(false, "GIF 无帧收尾应失败")
        }
        tb.expect(!FileManager.default.fileExists(atPath: emptyURL.path), "空 GIF 不留半成品")

        let cancelledURL = gifRoot.appendingPathComponent("cancelled.gif")
        let cancelledWriter = AnimatedImageVideoWriter()
        try cancelledWriter.start(writingTo: cancelledURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                  frameRate: 15, includesAudio: false, format: .gif)
        if let buffer = rImageSampleBuffer(ptsSeconds: 0) { cancelledWriter.append(buffer) }
        cancelledWriter.cancel()
        tb.expect(!FileManager.default.fileExists(atPath: cancelledURL.path), "GIF cancel 删除半成品")
        tb.expectEqual(cancelledWriter.frameCount, 0, "GIF cancel 重置帧数")
    } catch {
        tb.expect(false, "GIF 写入器测试不应抛错：\(error)")
    }

    // MARK: HEIC 动图写入器（ImageIO 真实编码 HEIF 图像序列：抽帧 / 0.1 秒延迟 / 循环 / 无音频）
    let heicsRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-heics-writer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: heicsRoot) }
    do {
        try FileManager.default.createDirectory(at: heicsRoot, withIntermediateDirectories: true)

        // 60 fps 源帧 0...0.9 秒，按 10 fps 采样 → 10 帧、每帧 0.1 秒、总时长 1.0 秒
        let heicsURL = heicsRoot.appendingPathComponent("sample.heics")
        let heicsImageWriter = AnimatedImageVideoWriter()
        try heicsImageWriter.start(writingTo: heicsURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                   frameRate: 10, includesAudio: true, format: .heics)
        for index in 0..<55 {
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 60.0, gray: UInt8((index * 4) % 256)) {
                heicsImageWriter.append(buffer)
            } else {
                tb.expect(false, "构造 HEIC 动图测试帧失败（\(index)）")
                break
            }
        }
        let heicsFinish = rRun { try await heicsImageWriter.finish() }
        switch heicsFinish {
        case .success(let result):
            tb.expectEqual(result.frameCount, 10, "HEIC 动图 60 fps 源按 10 fps 采样出 10 帧")
            tb.expectEqual(result.audioFrameCount, 0, "HEIC 动图结果没有音频帧")
            tb.expectClose(result.duration, 1.0, "HEIC 动图总时长 1.0 秒（10 帧 × 0.1s）", tolerance: 0.0001)
        case .failure(let error):
            tb.expect(false, "HEIC 动图 finish 不应失败：\(error)")
        }
        if let source = CGImageSourceCreateWithURL(heicsURL as CFURL, nil) {
            tb.expectEqual(CGImageSourceGetCount(source), 10, "HEIC 动图容器里也是 10 帧")
            let container = CGImageSourceCopyProperties(source, nil) as? [String: Any]
            let containerHeics = container?[kCGImagePropertyHEICSDictionary as String] as? [String: Any]
            tb.expect(containerHeics?[kCGImagePropertyHEICSLoopCount as String] != nil,
                      "HEIC 动图容器带 LoopCount（ImageIO 固定写 1，不随写入值变）")
            var delays: [Double] = []
            for index in 0..<10 {
                let frameProps = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
                let heicsProps = frameProps?[kCGImagePropertyHEICSDictionary as String] as? [String: Any]
                let delay = (heicsProps?[kCGImagePropertyHEICSUnclampedDelayTime as String] as? NSNumber)?.doubleValue
                    ?? (heicsProps?[kCGImagePropertyHEICSDelayTime as String] as? NSNumber)?.doubleValue ?? 0
                delays.append(delay)
            }
            tb.expect(delays.allSatisfy { abs($0 - 0.1) < 0.001 }, "HEIC 动图每帧延迟 0.1 秒（实际 \(delays)）")
        } else {
            tb.expect(false, "HEIC 动图文件应能被 ImageIO 读取")
        }

        // 采样率超上限（24 fps）按 10 fps 归一化；空录制 → emptyRecording 且不留半成品
        let clampedURL = heicsRoot.appendingPathComponent("clamped.heics")
        let clampedWriter = AnimatedImageVideoWriter()
        try clampedWriter.start(writingTo: clampedURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                frameRate: 24, includesAudio: false, format: .heics)
        for index in 0..<25 {
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 24.0, gray: UInt8((index * 9) % 256)) {
                clampedWriter.append(buffer)
            }
        }
        if case .success(let result) = rRun({ try await clampedWriter.finish() }) {
            tb.expect(result.frameCount <= 11, "HEIC 动图采样率 24 fps 被归一化为 10 fps（实际 \(result.frameCount) 帧）")
        } else {
            tb.expect(false, "HEIC 动图采样率归一化后收尾不应失败")
        }

        let emptyHeicsURL = heicsRoot.appendingPathComponent("empty.heics")
        let emptyHeicsWriter = AnimatedImageVideoWriter()
        try emptyHeicsWriter.start(writingTo: emptyHeicsURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                   frameRate: 15, includesAudio: false, format: .heics)
        if case .failure(let error) = rRun({ try await emptyHeicsWriter.finish() }) {
            tb.expectEqual(error as? RecordingError, .emptyRecording, "HEIC 动图无帧收尾 → emptyRecording")
        } else {
            tb.expect(false, "HEIC 动图无帧收尾应失败")
        }
        tb.expect(!FileManager.default.fileExists(atPath: emptyHeicsURL.path), "空 HEIC 动图不留半成品")

        // HEIC 暂存上限：帧数 / 字节超限都停止收帧、清空暂存，finish 抛 writerFailed 且不落半成品
        tb.expect(AnimatedImageVideoWriter.maxBufferedHEICSFrameCount > 0
                    && AnimatedImageVideoWriter.maxBufferedHEICSByteCount > 0,
                  "HEIC 暂存默认帧数 / 字节上限为正")

        let frameLimitURL = heicsRoot.appendingPathComponent("frame-limit.heics")
        let frameLimitWriter = AnimatedImageVideoWriter(maxBufferedHEICSFrames: 2,
                                                        maxBufferedHEICSBytes: 16 * 1024 * 1024)
        try frameLimitWriter.start(writingTo: frameLimitURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                   frameRate: 10, includesAudio: false, format: .heics)
        for index in 0..<5 {
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 10.0, gray: UInt8((index * 20) % 256)) {
                frameLimitWriter.append(buffer)
            } else {
                tb.expect(false, "构造 HEIC 帧数上限测试帧失败（\(index)）")
                break
            }
        }
        tb.expect(!frameLimitWriter.isReadyForMoreMediaData, "HEIC 暂存超过帧数上限后不再接帧")
        if case .failure(let error) = rRun({ try await frameLimitWriter.finish() }) {
            if let recordingError = error as? RecordingError,
               case .writerFailed(let message) = recordingError {
                tb.expectEqual(message, L10n.t("写入帧失败", "Failed to write frame"), "HEIC 帧数超限报写入帧失败")
            } else {
                tb.expect(false, "HEIC 帧数超限应抛 writerFailed（实际 \(error)）")
            }
        } else {
            tb.expect(false, "HEIC 帧数超限 finish 应失败")
        }
        tb.expect(!FileManager.default.fileExists(atPath: frameLimitURL.path), "HEIC 帧数超限不留半成品")

        let byteLimitURL = heicsRoot.appendingPathComponent("byte-limit.heics")
        let byteLimitWriter = AnimatedImageVideoWriter(maxBufferedHEICSFrames: 100, maxBufferedHEICSBytes: 1)
        try byteLimitWriter.start(writingTo: byteLimitURL, pixelSize: RecordingPixelSize(width: 8, height: 8),
                                  frameRate: 10, includesAudio: false, format: .heics)
        for index in 0..<3 {
            if let buffer = rImageSampleBuffer(ptsSeconds: Double(index) / 10.0, gray: UInt8((index * 30) % 256)) {
                byteLimitWriter.append(buffer)
            } else {
                tb.expect(false, "构造 HEIC 字节上限测试帧失败（\(index)）")
                break
            }
        }
        tb.expect(!byteLimitWriter.isReadyForMoreMediaData, "HEIC 暂存超过字节上限后不再接帧")
        if case .failure(let error) = rRun({ try await byteLimitWriter.finish() }) {
            if let recordingError = error as? RecordingError,
               case .writerFailed = recordingError {
                tb.expect(true, "HEIC 字节超限 finish 抛 writerFailed")
            } else {
                tb.expect(false, "HEIC 字节超限应抛 writerFailed（实际 \(error)）")
            }
        } else {
            tb.expect(false, "HEIC 字节超限 finish 应失败")
        }
        tb.expect(!FileManager.default.fileExists(atPath: byteLimitURL.path), "HEIC 字节超限不留半成品")
    } catch {
        tb.expect(false, "HEIC 动图写入器测试不应抛错：\(error)")
    }

    // MARK: 按键显示 + 输入监控权限纯决策（未授权：提示一次、关闭按键显示、继续录制）
    do {
        // 选项没开：不管有没有授权都不碰权限 / 不提示
        tb.expectEqual(KeystrokeRecordingPolicy.action(displaysKeystrokes: false, inputMonitoringAuthorized: false),
                       KeystrokeRecordingAction.skip, "按键显示关 + 未授权 → 不提示")
        tb.expectEqual(KeystrokeRecordingPolicy.action(displaysKeystrokes: false, inputMonitoringAuthorized: true),
                       KeystrokeRecordingAction.skip, "按键显示关 + 已授权 → 仍无事可做")
        // 开了且已授权：照常显示按键
        tb.expectEqual(KeystrokeRecordingPolicy.action(displaysKeystrokes: true, inputMonitoringAuthorized: true),
                       KeystrokeRecordingAction.recordWithKeystrokes, "按键显示开 + 已授权 → 照常显示按键")
        // 开了但未授权：提示一次，本次关闭按键显示（不能因此让录制失败）
        tb.expectEqual(KeystrokeRecordingPolicy.action(displaysKeystrokes: true, inputMonitoringAuthorized: false),
                       KeystrokeRecordingAction.promptAndDisableKeystrokes, "按键显示开 + 未授权 → 提示并关闭按键显示")

        var keystrokeOptions = RecordingOptions.default
        keystrokeOptions.frameRate = 24
        keystrokeOptions.quality = .hd
        keystrokeOptions.liveAnnotation = true
        keystrokeOptions.displaysKeystrokes = true
        keystrokeOptions.showsCamera = true
        keystrokeOptions.capturesSystemAudio = true
        // 非提示分支：选项原样保留
        let kept = KeystrokeRecordingPolicy.resolvedOptions(keystrokeOptions, action: .recordWithKeystrokes)
        tb.expectEqual(kept, keystrokeOptions, "已授权：选项不动（按键显示照常开）")
        let skipped = KeystrokeRecordingPolicy.resolvedOptions(keystrokeOptions, action: .skip)
        tb.expectEqual(skipped, keystrokeOptions, "跳过分支持：选项原样保留")
        // 未授权提示分支：只关按键显示，其它字段全部保留
        let disabled = KeystrokeRecordingPolicy.resolvedOptions(keystrokeOptions, action: .promptAndDisableKeystrokes)
        tb.expect(!disabled.displaysKeystrokes, "未授权提示分支：本次录制关闭按键显示")
        tb.expectEqual(disabled.frameRate, 24, "关闭按键显示不影响帧率")
        tb.expectEqual(disabled.quality, .hd, "关闭按键显示不影响清晰度")
        tb.expect(disabled.liveAnnotation && disabled.showsCamera && disabled.capturesSystemAudio,
                  "关闭按键显示不影响其它叠加 / 采集选项")
        // 原本关着按键显示：resolvedOptions 不改任何字段
        var offOptions = RecordingOptions.default
        offOptions.displaysKeystrokes = false
        tb.expectEqual(KeystrokeRecordingPolicy.resolvedOptions(offOptions, action: .promptAndDisableKeystrokes),
                       offOptions, "按键显示本来就关：resolvedOptions 幂等")
    }

    // MARK: 摄像头画中画降级（本机没摄像头 / 设备失效 / 录制中断开）
    do {
        // 纯决策：选项关 → 完全不碰摄像头与权限
        tb.expectEqual(CameraRecordingPolicy.action(showsCamera: false, cameraAvailable: false, authorization: .notDetermined),
                       CameraRecordingAction.skip, "摄像头关：没设备也不查权限不提示")
        // 本机没摄像头 → 不等权限结果、不请求权限，只做非阻塞提示（哪怕权限 rejected/notDetermined 都先看设备）
        for auth in [CameraRecordingAuthorization.authorized, .notDetermined, .denied, .restricted] {
            tb.expectEqual(CameraRecordingPolicy.action(showsCamera: true, cameraAvailable: false, authorization: auth),
                           CameraRecordingAction.skipNoCameraNotice, "没摄像头（权限 \(auth)）→ 跳过画中画 + 轻提示")
        }
        // 有摄像头才看权限
        tb.expectEqual(CameraRecordingPolicy.action(showsCamera: true, cameraAvailable: true, authorization: .authorized),
                       CameraRecordingAction.capture, "有摄像头 + 已授权 → 叠画中画")
        tb.expectEqual(CameraRecordingPolicy.action(showsCamera: true, cameraAvailable: true, authorization: .notDetermined),
                       CameraRecordingAction.requestAccess, "有摄像头 + 未询问 → 请求权限")
        tb.expectEqual(CameraRecordingPolicy.action(showsCamera: true, cameraAvailable: true, authorization: .denied),
                       CameraRecordingAction.skipPermissionAlert, "有摄像头 + 拒绝 → 提示 + 跳过画中画")
        tb.expectEqual(CameraRecordingPolicy.action(showsCamera: true, cameraAvailable: true, authorization: .restricted),
                       CameraRecordingAction.skipPermissionAlert, "有摄像头 + 受限 → 提示 + 跳过画中画")
        tb.expect(!CameraRecordingPolicy.effectiveShowsCamera(showsCamera: true, cameraAvailable: false, authorization: .authorized),
                  "没摄像头时本次不叠画中画（画面 / 声音照录）")
        tb.expect(CameraRecordingPolicy.effectiveShowsCamera(showsCamera: true, cameraAvailable: true, authorization: .notDetermined),
                  "有摄像头等权限结果期间仍按会尝试叠画中画处理")

        // 控制条「镜头」开关置灰 + 每次打开重新探测（纯逻辑，可注入探针）
        tb.expectEqual(RecordingCameraOption.presentation(preferredShowsCamera: true, cameraAvailable: true),
                       CameraOptionPresentation(isEnabled: true, isOn: true, effectiveShowsCamera: true, preferredShowsCamera: true),
                       "有摄像头 + 偏好开 → 可点、开着、本次叠画中画")
        tb.expectEqual(RecordingCameraOption.presentation(preferredShowsCamera: false, cameraAvailable: true),
                       CameraOptionPresentation(isEnabled: true, isOn: false, effectiveShowsCamera: false, preferredShowsCamera: false),
                       "有摄像头 + 偏好关 → 可点、关着")
        tb.expectEqual(RecordingCameraOption.presentation(preferredShowsCamera: true, cameraAvailable: false),
                       CameraOptionPresentation(isEnabled: false, isOn: false, effectiveShowsCamera: false, preferredShowsCamera: true),
                       "没摄像头 + 偏好开 → 置灰、显示关、本次不叠画中画、偏好保留 true")
        tb.expectEqual(RecordingCameraOption.presentation(preferredShowsCamera: false, cameraAvailable: false),
                       CameraOptionPresentation(isEnabled: false, isOn: false, effectiveShowsCamera: false, preferredShowsCamera: false),
                       "没摄像头 + 偏好关 → 置灰、关着")

        var preferredOn = RecordingOptions.default
        preferredOn.showsCamera = true
        preferredOn.frameRate = 30
        let effectiveNoCam = RecordingCameraOption.effectiveOptions(from: preferredOn, cameraAvailable: false)
        tb.expect(!effectiveNoCam.showsCamera, "本次有效选项：没摄像头时 showsCamera=false")
        tb.expectEqual(effectiveNoCam.frameRate, 30, "本次有效选项：其它选项原样保留")
        tb.expect(RecordingCameraOption.effectiveOptions(from: preferredOn, cameraAvailable: true).showsCamera,
                  "有摄像头：本次有效选项按偏好 true")

        // 开始录制存盘：本次降级 false，但存盘偏好保留用户上次的 true
        var degradedStart = preferredOn
        degradedStart.showsCamera = false
        degradedStart.capturesSystemAudio = true
        var savedPref = RecordingOptions.default
        savedPref.showsCamera = true
        let persisted = RecordingCameraOption.optionsToPersistOnStart(startOptions: degradedStart, savedPreference: savedPref)
        tb.expect(persisted.showsCamera, "开始录制后存盘偏好仍是 true（没摄像头不改偏好）")
        tb.expect(persisted.capturesSystemAudio, "开始录制时本次改的其它选项照常存盘")
        var savedOff = RecordingOptions.default
        savedOff.showsCamera = false
        tb.expect(!RecordingCameraOption.optionsToPersistOnStart(startOptions: preferredOn, savedPreference: savedOff).showsCamera,
                  "用户上次偏好关：存盘保持 false")

        // 每次打开重新探测：可计次注入探针（不缓存上次结果；已打开时拖选区重新贴放不重探）
        var probeResult = false
        var probeCalls = 0
        let availability = RecordingCameraAvailabilityModel(probe: {
            probeCalls += 1
            return probeResult
        })
        tb.expectEqual(availability.probeCount, 0, "还没打开选项：不探测")
        tb.expect(!availability.willShow(), "首次打开：探测到没摄像头")
        tb.expectEqual(availability.probeCount, 1, "首次打开探测一次")
        tb.expectEqual(availability.presentation(preferredShowsCamera: true),
                       CameraOptionPresentation(isEnabled: false, isOn: false, effectiveShowsCamera: false, preferredShowsCamera: true),
                       "没摄像头：镜头开关置灰 + 偏好保留")
        probeResult = true
        _ = availability.willShow()
        tb.expectEqual(availability.probeCount, 1, "已打开时拖选区重新贴放不重复探测")
        tb.expect(!availability.isCameraAvailable, "已打开期间沿用本次结果（不会被拖动触发重探）")
        availability.didClose()
        tb.expect(availability.willShow(), "收起后再次打开：重新探测（这次有摄像头）")
        tb.expectEqual(availability.probeCount, 2, "每次重新打开都探测一次")
        tb.expectEqual(availability.presentation(preferredShowsCamera: true),
                       CameraOptionPresentation(isEnabled: true, isOn: true, effectiveShowsCamera: true, preferredShowsCamera: true),
                       "插上摄像头再打开：恢复原偏好（可点、开着）")
        probeResult = false
        availability.didClose()
        tb.expect(!availability.willShow(), "再次进入录屏选区：重新探测到摄像头没了")
        tb.expectEqual(availability.probeCount, 3, "第三次打开第三次探测")
        tb.expectEqual(availability.presentation(preferredShowsCamera: true).isEnabled, false, "摄像头没了立刻置灰")

        // 摄像头启动失败（无设备 / 会话起不来 / 没接线）→ 录制照常，只记降级原因，不拖挂整次录制
        var cameraOptions = RecordingOptions.default
        cameraOptions.showsCamera = true
        cameraOptions.showsCursor = true
        cameraOptions.liveAnnotation = true
        cameraOptions.displaysKeystrokes = true

        // 1) 无摄像头设备：抛 cameraUnavailable
        let noCamStream = MockStream()
        let noCamWriter = MockWriter()
        let unavailableCamera = RecordingCameraMock()
        unavailableCamera.startError = RecordingError.cameraUnavailable
        let unavailableRecorder = ScreenRecorder(stream: noCamStream,
                                                 makeWriter: { _ in noCamWriter },
                                                 makeCamera: { unavailableCamera })
        if case .failure(let error) = rRun({ try await unavailableRecorder.start(region: region, outputURL: outputURL,
                                                                                   options: cameraOptions) }) {
            tb.expect(false, "没摄像头不应让录制启动失败：\(error)")
        }
        tb.expect(unavailableRecorder.isRecording, "没摄像头：录制照常进入 recording")
        tb.expectEqual(unavailableRecorder.cameraStartFailureDescription,
                       RecordingError.cameraUnavailable.errorDescription, "没摄像头：记下降级原因（找不到可用的摄像头）")
        tb.expectEqual(unavailableCamera.startCount, 1, "尝试启动过一次摄像头")
        tb.expectEqual(unavailableCamera.stopCount, 1, "启动失败的摄像头被停掉清理")
        tb.expectEqual(noCamStream.startCount, 1, "抓屏流照常启动（光标 / 标注 / 按键/画中画开关不影响）")
        tb.expect(noCamWriter.startedURL == outputURL, "写入器照常启动")
        if let frame = rMockSampleBuffer(ptsSeconds: 0) { noCamStream.emit(frame) }
        if case .failure(let error) = rRun({ try await unavailableRecorder.stop() }) {
            tb.expect(false, "没摄像头：停止不应失败：\(error)")
        } else {
            tb.expectEqual(noCamWriter.frameCount, 1, "没摄像头：画面帧照常写入")
        }

        // 2) 设备存在但采集会话启动失败（被占用 / 权限被撤等）：抛 cameraFailed
        let failedStream = MockStream()
        let failedWriter = MockWriter()
        let failedCamera = RecordingCameraMock()
        failedCamera.startError = RecordingError.cameraFailed("设备被占用")
        let failedRecorder = ScreenRecorder(stream: failedStream,
                                            makeWriter: { _ in failedWriter },
                                            makeCamera: { failedCamera })
        _ = rRun { try await failedRecorder.start(region: region, outputURL: outputURL, options: cameraOptions) }
        tb.expect(failedRecorder.isRecording, "摄像头会话启动失败：录制照常进入 recording")
        tb.expectEqual(failedRecorder.cameraStartFailureDescription,
                       RecordingError.cameraFailed("设备被占用").errorDescription,
                       "摄像头会话启动失败：降级原因带具体错误")
        tb.expectEqual(failedCamera.stopCount, 1, "启动失败的摄像头会话被停掉")
        _ = rRun { try await failedRecorder.stop() }

        // 3) 没接摄像头采集（makeCamera == nil）：同样只降级不失败
        let unwiredStream = MockStream()
        let unwiredWriter = MockWriter()
        let unwiredRecorder = ScreenRecorder(stream: unwiredStream, makeWriter: { _ in unwiredWriter })
        _ = rRun { try await unwiredRecorder.start(region: region, outputURL: outputURL, options: cameraOptions) }
        tb.expect(unwiredRecorder.isRecording, "没接摄像头采集：录制照常")
        tb.expectEqual(unwiredRecorder.cameraStartFailureDescription,
                       L10n.t("没有接上摄像头采集", "Camera capture is not available"),
                       "没接摄像头采集：降级原因说明未接线")
        _ = rRun { try await unwiredRecorder.stop() }

        // 4) 录制中摄像头断开 / 出错：立刻清画中画帧（不冻结旧帧），录制继续，通知上层；不再重复回调
        let liveStream = MockStream()
        let liveWriter = MockWriter()
        let liveCamera = RecordingCameraMock()
        let liveRecorder = ScreenRecorder(stream: liveStream,
                                          makeWriter: { _ in liveWriter },
                                          makeCamera: { liveCamera })
        var cameraFailureCallbacks: [String] = []
        liveRecorder.onCameraFailure = { cameraFailureCallbacks.append($0) }
        _ = rRun { try await liveRecorder.start(region: region, outputURL: outputURL, options: cameraOptions) }
        tb.expect(liveRecorder.isRecording, "画中画正常启动：进入录制")
        tb.expectEqual(liveRecorder.cameraStartFailureDescription, nil, "画中画正常启动：没有降级原因")
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let cameraPixel = context?.makeImage()
        if let cameraPixel { liveCamera.onFrame?(cameraPixel) }
        tb.expect(liveRecorder.overlay.snapshot(now: Date()).cameraFrame != nil, "已有摄像头帧：画中画有内容")
        liveCamera.emitFailure(L10n.t("摄像头已断开连接或不可用", "Camera disconnected or unavailable"))
        tb.expectEqual(liveRecorder.overlay.snapshot(now: Date()).cameraFrame, nil, "录制中断开：清掉画中画旧帧不再冻结")
        tb.expect(liveRecorder.isRecording, "录制中断开：录制照常继续")
        tb.expectEqual(liveRecorder.cameraStartFailureDescription,
                       L10n.t("摄像头已断开连接或不可用", "Camera disconnected or unavailable"),
                       "录制中断开：降级原因记下")
        tb.expectEqual(cameraFailureCallbacks.count, 1, "录制中断开：通知上层一次")
        tb.expect(liveCamera.onFailure == nil, "断开后摘掉摄像头失败回调（不重复通知）")
        liveCamera.emitFailure("第二次")
        tb.expectEqual(cameraFailureCallbacks.count, 1, "断开后第二次上报被忽略")
        if let frame = rMockSampleBuffer(ptsSeconds: 0) { liveStream.emit(frame) }
        if case .success(let result) = rRun({ try await liveRecorder.stop() }) {
            tb.expectEqual(result.frameCount, 1, "录制中断开后录制照常持续到停止")
        } else {
            tb.expect(false, "录制中断开后 stop 应正常完成")
        }
        tb.expectEqual(liveCamera.stopCount, 1, "停止录制时摄像头照常收尾一次")
    }

    // MARK: 摄像头采集生命周期状态机（串行化启动/停止/失败；失败只记一次、onFailure 只回调一次）
    do {
        // 启动中失败：记录原因但不回调 onFailure（由 start() 抛出），失败只记第一次，finishStartRunning 不再成功
        var sm = CameraCaptureLifecycle()
        tb.expectEqual(sm.phase, .idle, "初始 idle")
        tb.expect(sm.beginStart(), "idle → starting")
        tb.expect(!sm.beginStart(), "starting 期间重复 start 被拒（不会并发配置同一会话）")
        tb.expect(sm.finishStartRunning(), "starting 时 finishStartRunning 成功进入 running")
        tb.expectEqual(sm.phase, .running, "进入 running 后 phase = running")
        var sm2 = CameraCaptureLifecycle()
        _ = sm2.beginStart()
        let duringStart = sm2.recordFailure("启动中断开")
        tb.expectEqual(duringStart, CameraCaptureLifecycle.Failure(message: "启动中断开", notify: false),
                       "starting 期间失败：记下但不回调 onFailure")
        tb.expectEqual(sm2.recordFailure("第二次"), nil, "失败只处理一次（第二次忽略）")
        tb.expectEqual(sm2.failureMessage, "启动中断开", "保留第一条失败原因")
        tb.expectEqual(sm2.phase, .failed, "starting 失败后 phase = failed")
        tb.expect(!sm2.finishStartRunning(), "启动中已失败：startRunning 返回后不能再算成功")
        sm2.resetAfterStartFailure()
        tb.expectEqual(sm2.phase, .idle, "启动失败收尾后回到 idle")
        tb.expectEqual(sm2.failureMessage, nil, "reset 清掉失败原因")
        tb.expect(sm2.beginStart(), "reset 后可重新尝试 start")

        // 运行中失败：只回调一次；stop 幂等；停止后不再接受失败
        var running = CameraCaptureLifecycle()
        _ = running.beginStart()
        tb.expect(running.finishStartRunning(), "starting → running")
        let whileRunning = running.recordFailure("运行中断开")
        tb.expectEqual(whileRunning, CameraCaptureLifecycle.Failure(message: "运行中断开", notify: true),
                       "running 期间失败：通知 onFailure 一次")
        tb.expectEqual(running.recordFailure("第二次"), nil, "运行中第二次失败被忽略（onFailure 只回调一次）")
        tb.expect(running.stop(), "failed 状态 stop() 返回活动过（需要收尾会话）")
        tb.expect(!running.stop(), "stop() 幂等：第二次返回 false")
        tb.expectEqual(running.recordFailure("停止后通知"), nil, "停止后到达的失败通知忽略")

        // startRunning 返回但会话没跑起来：记启动失败（保留已有第一条原因）
        var notStarted = CameraCaptureLifecycle()
        _ = notStarted.beginStart()
        notStarted.recordStartFailure("会话启动失败")
        tb.expectEqual(notStarted.phase, .failed, "启动没跑起来 → failed")
        tb.expectEqual(notStarted.failureMessage, "会话启动失败", "记下启动失败原因")
        notStarted.resetAfterStartFailure()
        tb.expectEqual(notStarted.phase, .idle, "启动失败 reset 回 idle")

        // 并发 stop 落在 starting 期间：stop 先置 idle，后续 start 判定不再成功
        var stoppedDuringStart = CameraCaptureLifecycle()
        _ = stoppedDuringStart.beginStart()
        tb.expect(stoppedDuringStart.stop(), "starting 期间 stop() 视为活动过")
        tb.expect(!stoppedDuringStart.finishStartRunning(), "已被 stop 的启动不能再进入 running")
        tb.expectEqual(stoppedDuringStart.recordFailure("迟到通知"), nil, "停止后迟到通知忽略")
        tb.expectEqual(stoppedDuringStart.stop(), false, "再次 stop 幂等")
    }

    if tb.failures == 0 {
        print("✅ Recording \(tb.checks) 项断言全部通过")
    } else {
        print("❌ Recording \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
