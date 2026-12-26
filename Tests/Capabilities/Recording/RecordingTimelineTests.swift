import CoreGraphics
import CoreMedia
import Foundation

private let tb = TestBed("RecordingTimelineTests.swift")

// 录屏打磨侧单测：
// - RecordingTimeline：暂停/继续的时间轴（成片时长要扣掉暂停时长）
// - ScreenRecorder.pause()/resume()：暂停期间的帧和音频被丢弃，恢复后写进去（mock 流 + mock 写入器）
// - 录后预览 / 点击光圈的纯计算（文件大小文案、元信息行、光圈半径与透明度）

// MARK: - Mock 流 / Mock 写入器（暂停相关）

private final class PauseMockStream: ScreenStreaming {
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var stopCount = 0

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        self.onFrame = onFrame
        self.onAudio = onAudio
    }

    func stop() async {
        stopCount += 1
        onFrame = nil
        onAudio = nil
    }

    func emit(pts: Double) {
        if let buffer = rtlSampleBuffer(pts: pts) { onFrame?(buffer) }
    }

    func emitAudio(pts: Double) {
        if let buffer = rtlSampleBuffer(pts: pts) { onAudio?(buffer) }
    }
}

private final class PauseMockWriter: VideoFrameWriting {
    var isReadyForMoreMediaData = true
    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0

    /// 写进来的视频帧时间戳（秒），用来验证暂停后时间戳被平移过
    private(set) var videoPTS: [Double] = []
    private(set) var audioPTS: [Double] = []
    private(set) var firstPTS: Double?
    private(set) var lastPTS: Double?
    var finished = false
    var cancelled = false

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {}

    func append(_ sampleBuffer: CMSampleBuffer) {
        appendCount += 1
        frameCount += 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        videoPTS.append(pts)
        if firstPTS == nil { firstPTS = pts }
        lastPTS = pts
    }

    var appendCount = 0

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        audioFrameCount += 1
        audioPTS.append(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
    }

    func finish() async throws -> RecordingResult {
        finished = true
        let duration = RecordingGeometry.duration(firstPTS: firstPTS ?? 0, lastPTS: lastPTS ?? 0,
                                                  frameCount: frameCount, frameInterval: 1.0 / 15.0)
        return RecordingResult(url: URL(fileURLWithPath: "/tmp/pause-mock.mp4"), duration: duration,
                               frameCount: frameCount,
                               pixelSize: RecordingPixelSize(width: 600, height: 300),
                               audioFrameCount: audioFrameCount)
    }

    func cancel() {
        cancelled = true
    }
}

/// 写入器 append 卡在闸门上：模拟写盘队列被慢帧占住（测 pause()/resume() 不阻塞调用线程）
private final class BlockingPauseWriter: VideoFrameWriting {
    var isReadyForMoreMediaData = true
    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0
    private(set) var videoPTS: [Double] = []
    var finished = false
    var cancelled = false
    let appendEntered = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)

    func releaseAppend() { gate.signal() }

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {}

    func append(_ sampleBuffer: CMSampleBuffer) {
        frameCount += 1
        videoPTS.append(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
        appendEntered.signal()
        _ = gate.wait(timeout: .now() + 5)
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) { audioFrameCount += 1 }

    func finish() async throws -> RecordingResult {
        finished = true
        return RecordingResult(url: URL(fileURLWithPath: "/tmp/pause-blocking.mp4"), duration: 1,
                               frameCount: frameCount,
                               pixelSize: RecordingPixelSize(width: 600, height: 300),
                               audioFrameCount: audioFrameCount)
    }

    func cancel() { cancelled = true }
}

private func rtlRun<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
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

private func rtlSampleBuffer(pts: Double) -> CMSampleBuffer? {
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 60),
        presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 600),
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

func runRecordingTimelineTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let region = RecordingRegion(displayID: 1, selection: CGRect(x: 100, y: 200, width: 300, height: 150),
                                 screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    let outputURL = URL(fileURLWithPath: "/tmp/tShot-pause-test.mp4")

    // ============================================================
    // MARK: - RecordingTimeline（纯计算）
    // ============================================================

    var timeline = RecordingTimeline(frameInterval: 1.0 / 15.0)
    let frameInterval = 1.0 / 15.0
    tb.expectEqual(timeline.pausedTotal, 0, "初始没有暂停时长")
    tb.expect(!timeline.isPaused, "初始不在暂停")
    tb.expectClose(timeline.outputPTS(for: 3.5), 3.5, "没暂停过 → 成片 PTS = 源 PTS")

    // 写两帧（0s、1/15s）→ 暂停 → 过了 5 秒恢复（恢复后第一帧源 PTS = 1/15 + 5）
    timeline.note(sourcePTS: 0)
    timeline.note(sourcePTS: frameInterval)
    tb.expectClose(timeline.lastSourcePTS ?? -1, frameInterval, "记住最后一帧的源 PTS")
    timeline.pause()
    tb.expect(timeline.isPaused, "pause 后 isPaused")
    timeline.pause()
    tb.expect(timeline.isPaused, "重复 pause 幂等")
    let resumePTS = frameInterval + 5.0
    timeline.resume(sourcePTS: resumePTS)
    tb.expect(!timeline.isPaused, "resume 后不再暂停")
    tb.expectClose(timeline.pausedTotal, 5.0 - frameInterval, "扣掉的暂停时长 = 暂停跨度 - 一帧间隔（给恢复帧留位置）")
    tb.expectClose(timeline.outputPTS(for: resumePTS), frameInterval * 2,
                   "恢复后第一帧的成片 PTS 紧接上一帧（不重叠、不跳空）")
    tb.expectClose(timeline.outputPTS(for: resumePTS + frameInterval), frameInterval * 3, "恢复后第二帧继续按帧间隔递增")

    // 成片时长：首帧 0s、尾帧是恢复后的第 2 帧 → 只算「有效录制时间」
    tb.expectClose(timeline.outputDuration(firstSourcePTS: 0, lastSourcePTS: resumePTS + frameInterval, frameCount: 4),
                   frameInterval * 4, "成片时长 = 4 帧的有效时间（5 秒暂停被扣掉）")
    // 没暂停时的成片时长与 RecordingGeometry.duration 一致
    var plainTimeline = RecordingTimeline(frameInterval: 1.0 / 15.0)
    tb.expectClose(plainTimeline.outputDuration(firstSourcePTS: 10, lastSourcePTS: 12.5, frameCount: 30),
                   RecordingGeometry.duration(firstPTS: 10, lastPTS: 12.5, frameCount: 30, frameInterval: frameInterval),
                   "没暂停时成片时长与 duration() 一致")
    plainTimeline.note(sourcePTS: 1)
    tb.expectClose(plainTimeline.pausedTotal, 0, "没暂停过 pausedTotal 恒为 0")

    // 还没写过任何帧就暂停 → 量不出跨度，恢复时不乱扣
    var earlyTimeline = RecordingTimeline(frameInterval: frameInterval)
    earlyTimeline.pause()
    earlyTimeline.resume(sourcePTS: 8)
    tb.expectClose(earlyTimeline.pausedTotal, 0, "没有任何帧时暂停 → 不扣时长（量不出来）")
    tb.expectClose(earlyTimeline.outputPTS(for: 8), 8, "输出 PTS 不变")

    // 恢复时的时间戳倒退（异常输入）→ 不倒扣成负数
    var oddTimeline = RecordingTimeline(frameInterval: frameInterval)
    oddTimeline.note(sourcePTS: 10)
    oddTimeline.pause()
    oddTimeline.resume(sourcePTS: 9)
    tb.expectClose(oddTimeline.pausedTotal, 0, "时间戳倒退 → 不加暂停时长")
    tb.expect(oddTimeline.pausedTotal >= 0, "暂停时长不会是负数")

    // 两次暂停累加
    var twice = RecordingTimeline(frameInterval: frameInterval)
    twice.note(sourcePTS: 0)
    twice.pause()
    twice.resume(sourcePTS: 2.0)               // 暂停跨度 2s → 扣 2 - interval
    twice.note(sourcePTS: 2.0)
    twice.pause()
    twice.resume(sourcePTS: 2.0 + 3.0)         // 又暂停 3s → 再扣 3 - interval
    tb.expectClose(twice.pausedTotal, 5.0 - 2 * frameInterval, "两次暂停时长累加")

    // 暂停期间的 note 不更新 lastSourcePTS（暂停中不会写帧）
    var pausedNote = RecordingTimeline(frameInterval: frameInterval)
    pausedNote.note(sourcePTS: 1)
    pausedNote.pause()
    pausedNote.note(sourcePTS: 4)
    tb.expectClose(pausedNote.lastSourcePTS ?? -1, 1, "暂停期间不更新最后一帧 PTS")

    // ============================================================
    // MARK: - ScreenRecorder 暂停 / 继续（mock 生命周期）
    // ============================================================

    let stream = PauseMockStream()
    let writer = PauseMockWriter()
    let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
    // 合并麦克风/系统声音混音后：要写音频轨得开系统声音（单路直通），否则 mixer 为空、音频按设计丢弃
    var audioOptions = RecordingOptions.default
    audioOptions.capturesSystemAudio = true
    _ = rtlRun { try await recorder.start(region: region, outputURL: outputURL, options: audioOptions) }
    tb.expect(recorder.isRecording, "start 后在录制")
    tb.expect(!recorder.isPaused, "初始不在暂停")

    // 先来 2 帧 + 1 段音频
    stream.emit(pts: 0)
    stream.emit(pts: 1.0 / 15.0)
    stream.emitAudio(pts: 0)

    // 暂停：之后来的帧 / 音频都丢掉
    recorder.pause()
    tb.expect(recorder.isPaused, "pause 后 isPaused")
    stream.emit(pts: 5.0)
    stream.emit(pts: 5.0 + 1.0 / 15.0)
    stream.emitAudio(pts: 5.0)
    recorder.pause()   // 幂等
    tb.expect(recorder.isPaused, "重复 pause 幂等")

    // 继续：源 PTS 跳过 5 秒，成片时间轴要把这 5 秒扣掉
    recorder.resume()
    tb.expect(!recorder.isPaused, "resume 后不再暂停")
    stream.emit(pts: 10.0)
    stream.emitAudio(pts: 10.0)

    let stopResult = rtlRun { try await recorder.stop() }
    switch stopResult {
    case .success(let result):
        tb.expectEqual(result.frameCount, 3, "暂停期间的 2 帧被丢掉 → 只剩 3 帧")
        tb.expectEqual(result.audioFrameCount, 2, "暂停期间的音频被丢掉 → 只剩 2 段")
        // 暂停跨度 ≈ 5 秒（1/15 → 5.0 那批被丢；恢复帧 10.0 作为「恢复点」）
        tb.expect(result.duration < 1.0, "成片时长扣掉暂停：应该不到 1 秒（实际 \(result.duration)）")
    case .failure(let error):
        tb.expect(false, "带暂停的录制 stop 不该失败：\(error)")
    }
    tb.expect(writer.finished, "stop 收尾了写入器")
    tb.expectEqual(writer.videoPTS.count, 3, "写入器只收到 3 帧")
    tb.expectClose(writer.videoPTS.first ?? -1, 0, "首帧时间戳不变")
    if writer.videoPTS.count == 3 {
        // 恢复帧的成片 PTS 应该紧接前两帧（第 3 帧 ≈ 2 帧间隔），而不是 10.0
        tb.expect(writer.videoPTS[2] < 1.0, "恢复后的帧时间戳被往回平移过（实际 \(writer.videoPTS[2])）")
        tb.expectClose(writer.videoPTS[2], 2 * frameInterval, "恢复帧的成片 PTS 紧接上一帧", tolerance: 0.001)
    }
    tb.expectEqual(writer.audioPTS.count, 2, "写入器只收到 2 段音频")
    tb.expect(!recorder.isPaused, "stop 后暂停状态被清掉")
    tb.expectEqual(stream.stopCount, 1, "stop 停了流")

    // 暂停后再 cancel：一样收尾干净（不写文件）
    let cancelStream = PauseMockStream()
    let cancelWriter = PauseMockWriter()
    let cancelRecorder = ScreenRecorder(stream: cancelStream, makeWriter: { _ in cancelWriter })
    _ = rtlRun { try await cancelRecorder.start(region: region, outputURL: outputURL) }
    cancelRecorder.pause()
    cancelStream.emit(pts: 3.0)
    _ = rtlRun { await cancelRecorder.cancel() }
    tb.expect(cancelWriter.cancelled, "暂停状态下 cancel 也走写入器 cancel")
    tb.expectEqual(cancelWriter.frameCount, 0, "暂停期间的帧一帧都没写进写入器")
    tb.expect(!cancelRecorder.isPaused, "cancel 后暂停状态被清掉")

    // 没在录制 / 没开始 → pause/resume 不炸也不改状态
    let idleRecorder = ScreenRecorder(stream: PauseMockStream(), makeWriter: { _ in PauseMockWriter() })
    idleRecorder.pause()
    tb.expect(!idleRecorder.isPaused, "没在录制时 pause 无效")
    idleRecorder.resume()
    tb.expect(!idleRecorder.isPaused, "没在录制时 resume 无效")

    // pause()/resume() 不阻塞调用线程：写盘队列被慢帧占住时也说回就回（不在主线程 frameQueue.sync）
    do {
        let blockStream = PauseMockStream()
        let blockWriter = BlockingPauseWriter()
        let blockRecorder = ScreenRecorder(stream: blockStream, makeWriter: { _ in blockWriter })
        _ = rtlRun { try await blockRecorder.start(region: region, outputURL: outputURL) }
        blockStream.emit(pts: 0)
        tb.expect(blockWriter.appendEntered.wait(timeout: .now() + 5) == .success, "写盘队列被慢帧占住")

        let pauseReturned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            blockRecorder.pause()
            pauseReturned.signal()
        }
        tb.expect(pauseReturned.wait(timeout: .now() + 1) == .success, "写盘队列卡住时 pause() 仍立刻返回")
        tb.expect(blockRecorder.isPaused, "pause() 返回时已标记暂停")
        blockWriter.releaseAppend()
        blockStream.emit(pts: 1.0)
        tb.expectEqual(blockWriter.frameCount, 1, "暂停后到达的帧被丢弃（只写暂停前那 1 帧）")
        blockRecorder.resume()
        blockStream.emit(pts: 2.0)
        let blockStop = rtlRun { try await blockRecorder.stop() }
        if case .success(let result) = blockStop {
            tb.expectEqual(result.frameCount, 2, "暂停丢 1 帧：写入暂停前 + 恢复后共 2 帧")
        } else if case .failure(let error) = blockStop {
            tb.expect(false, "阻塞写盘后 stop 不应失败：\(error)")
        }
        tb.expectEqual(blockWriter.videoPTS.count, 2, "写入器收到 2 帧")
        if blockWriter.videoPTS.count == 2 {
            tb.expectClose(blockWriter.videoPTS[1], frameInterval,
                           "恢复帧时间戳扣掉暂停跨度（≈ 一帧间隔）", tolerance: 0.001)
        }
    }

    // 全程不暂停：所有帧都写进去，时间戳原样
    let plainStream = PauseMockStream()
    let plainWriter = PauseMockWriter()
    let plainRecorder = ScreenRecorder(stream: plainStream, makeWriter: { _ in plainWriter })
    _ = rtlRun { try await plainRecorder.start(region: region, outputURL: outputURL) }
    for index in 0..<5 { plainStream.emit(pts: Double(index) / 15.0) }
    _ = rtlRun { try await plainRecorder.stop() }
    tb.expectEqual(plainWriter.frameCount, 5, "没暂停时 5 帧全写进去")
    tb.expectClose(plainWriter.videoPTS.last ?? -1, 4.0 / 15.0, "没暂停时时间戳原样（不重打）")

    // ============================================================
    // MARK: - 录后预览 / 点击光圈的纯计算
    // ============================================================

    tb.expectEqual(RecordingGeometry.formatByteCount(0), "0 B", "0 字节")
    tb.expectEqual(RecordingGeometry.formatByteCount(999), "999 B", "999 字节")
    tb.expectEqual(RecordingGeometry.formatByteCount(2048), "2 KB", "2048 字节 → 2 KB")
    tb.expectEqual(RecordingGeometry.formatByteCount(1_572_864), "1.5 MB", "1.5MB")
    tb.expectEqual(RecordingGeometry.formatByteCount(3_221_225_472), "3.00 GB", "3GB")
    tb.expectEqual(RecordingGeometry.formatByteCount(-5), "0 B", "负数按 0")
    tb.expectEqual(RecordingGeometry.previewSummary(duration: 12, pixelSize: RecordingPixelSize(width: 600, height: 300),
                                                   fileSize: 1_572_864),
                   "00:12 · 600 × 300 · 1.5 MB", "录后预览元信息行")

    // 点击光圈：半径从起始线性扩散到结束、透明度 1 → 0
    tb.expectClose(Double(RecordingGeometry.rippleRadius(age: 0, duration: 0.45, startRadius: 6, endRadius: 26)), 6,
                   "光圈起始半径")
    tb.expectClose(Double(RecordingGeometry.rippleRadius(age: 0.45, duration: 0.45, startRadius: 6, endRadius: 26)), 26,
                   "光圈结束时到最大半径")
    tb.expectClose(Double(RecordingGeometry.rippleRadius(age: 2, duration: 0.45, startRadius: 6, endRadius: 26)), 26,
                   "超出时长停在最大半径")
    tb.expectClose(Double(RecordingGeometry.rippleRadius(age: 0.225, duration: 0.45, startRadius: 6, endRadius: 26)), 16,
                   "中点是首末半径的中点")
    tb.expectClose(Double(RecordingGeometry.rippleAlpha(age: 0, duration: 0.45)), 1, "光圈起始不透明")
    tb.expectClose(Double(RecordingGeometry.rippleAlpha(age: 0.45, duration: 0.45)), 0, "光圈结束全透明")
    tb.expectClose(Double(RecordingGeometry.rippleAlpha(age: 1, duration: 0.45)), 0, "超出时长不再透明回弹")
    tb.expectClose(Double(RecordingGeometry.rippleRadius(age: 0.1, duration: 0, startRadius: 6, endRadius: 26)), 26,
                   "时长为 0 时直接取结束半径（不除零）")
    tb.expectClose(Double(RecordingGeometry.rippleAlpha(age: 0.1, duration: 0)), 0, "时长为 0 时透明度 0（不除零）")

    if tb.failures == 0 {
        print("✅ 录屏时间轴/暂停 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 录屏时间轴/暂停 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
