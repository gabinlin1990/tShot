import CoreGraphics
import CoreMedia
import Foundation

private let tb = TestBed("RecordingStartConcurrencyTests.swift")

// 录屏起步并发单测（mock 流 + mock 写入器，可卡闸门模拟 AVAssetWriter 冷启 / SCK 起流耗时）：
// ScreenRecorder.start 把写入器启动放进独立任务、与抓屏流 start 并发跑：
// - 两段确实同时在飞（写入器没完成时流已经进入 start，反之亦然），且 recording 只在两段都落地后才发布
// - 流失败 / 写入器失败 / 两者都失败：错误语义（写入器错误优先）、回滚（已起的流 stop、已起的写入器 cancel、不 finish）
// - 启动中 stop / cancel（两段都在飞）：等两边都落地后回滚、不发布 recording；回滚后可再次 start（重试）
// - 起步期间流来的帧在发布前丢弃，发布后照常写入
// - 非 RecordingError 的写入器 / 流错误被包成 writerFailed / streamFailed

// MARK: - 可控闸门（async 闸门 + 同步信号量）

/// 异步闸门：open 前 wait 挂起，open 后放行（不阻塞协作线程）
private final class StartAsyncGate {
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

// MARK: - Mock 写入器（start 可卡闸门 / 抛错）

private final class StartGateWriter: VideoFrameWriting {
    var isReadyForMoreMediaData: Bool { true }

    private let lock = NSLock()
    private var _frameCount = 0
    private var _audioFrameCount = 0
    private var _startCount = 0
    private var _appendCount = 0
    private var _finished = false
    private var _cancelled = false
    private var _startedURL: URL?
    private var _startedPixelSize: RecordingPixelSize?
    private var _startedFrameRate: Int?
    private var _startedIncludesAudio: Bool?

    var frameCount: Int { lock.withLock { _frameCount } }
    var audioFrameCount: Int { lock.withLock { _audioFrameCount } }
    var startCount: Int { lock.withLock { _startCount } }
    var appendCount: Int { lock.withLock { _appendCount } }
    var finished: Bool { lock.withLock { _finished } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    var startedURL: URL? { lock.withLock { _startedURL } }
    var startedPixelSize: RecordingPixelSize? { lock.withLock { _startedPixelSize } }
    var startedFrameRate: Int? { lock.withLock { _startedFrameRate } }
    var startedIncludesAudio: Bool? { lock.withLock { _startedIncludesAudio } }

    /// start 一进入就 signal（测试主线程用它确认写入器已在飞）
    let entered = DispatchSemaphore(value: 0)
    /// 非 nil：start 卡在这里等放行（模拟写入器冷启耗时）
    var gate: DispatchSemaphore?
    /// start 抛的错误（nil = 启动成功）
    var startError: Error?

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int,
               includesAudio: Bool, format: VideoFormat) throws {
        lock.withLock { _startCount += 1 }
        entered.signal()
        gate?.wait()
        if let startError { throw startError }
        lock.withLock {
            _startedURL = url
            _startedPixelSize = pixelSize
            _startedFrameRate = frameRate
            _startedIncludesAudio = includesAudio
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.withLock {
            _appendCount += 1
            _frameCount += 1
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.withLock { _audioFrameCount += 1 }
    }

    func finish() async throws -> RecordingResult {
        lock.withLock { _finished = true }
        return RecordingResult(url: startedURL ?? URL(fileURLWithPath: "/tmp/tShot-start-concurrency.mp4"),
                               duration: 1,
                               frameCount: appendCount,
                               pixelSize: startedPixelSize ?? RecordingPixelSize(width: 2, height: 2),
                               audioFrameCount: audioFrameCount)
    }

    func cancel() {
        lock.withLock { _cancelled = true }
    }
}

// MARK: - Mock 流（start 可卡闸门 / 抛错）

private final class StartGateStream: ScreenStreaming {
    private let lock = NSLock()
    private var _startCount = 0
    private var _stopCount = 0
    private var frameHandler: ((CMSampleBuffer) -> Void)?
    private var audioHandler: ((CMSampleBuffer) -> Void)?

    var startCount: Int { lock.withLock { _startCount } }
    var stopCount: Int { lock.withLock { _stopCount } }

    /// start 一进入就 signal（测试主线程用它确认流已在 start 里 await）
    let entered = DispatchSemaphore(value: 0)
    /// 默认关着：不测卡闸门的用例先 open()；要卡住就把闸门留着不放
    let gate = StartAsyncGate()
    var startError: Error?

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
        if let startError { throw startError }
    }

    func stop() async {
        lock.withLock {
            _stopCount += 1
            frameHandler = nil
            audioHandler = nil
        }
    }

    /// 模拟抓屏来了一帧视频
    func emit(_ sampleBuffer: CMSampleBuffer) {
        let handler = lock.withLock { frameHandler }
        handler?(sampleBuffer)
    }
}

// MARK: - 起步任务探针（异步 start 桥回同步测试代码）

private final class StartProbe {
    private let lock = NSLock()
    private var _result: Result<Void, Error>?
    /// start 结束时 signal
    let done = DispatchSemaphore(value: 0)

    var result: Result<Void, Error>? { lock.withLock { _result } }
    var finished: Bool { result != nil }

    func launch(_ recorder: ScreenRecorder, region: RecordingRegion, url: URL,
                options: RecordingOptions = .default) {
        Task {
            let outcome: Result<Void, Error>
            do {
                try await recorder.start(region: region, outputURL: url, options: options)
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            lock.withLock { _result = outcome }
            done.signal()
        }
    }

    /// 在给定时间内等 start 结束
    func waitDone(_ seconds: Double = 5) -> Bool {
        done.wait(timeout: .now() + seconds) == .success
    }

    /// 断言 start 还没结束（等一小段时间）
    func isPending() -> Bool {
        done.wait(timeout: .now() + 0.05) == .timedOut
    }
}

private func scRun<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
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

private func scSampleBuffer(ptsSeconds: Double) -> CMSampleBuffer? {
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

func runRecordingStartConcurrencyTests() -> Int {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let region = RecordingRegion(displayID: 1, selection: CGRect(x: 100, y: 200, width: 300, height: 150),
                                 screenFrame: screen, scale: 2)
    let outputURL = URL(fileURLWithPath: "/tmp/tShot-start-concurrency.mp4")

    // 1) 写入器与抓屏流并发起步：写入器卡在冷启闸门上时流已进入 start；两边都落地才发布 recording
    do {
        let stream = StartGateStream()
        let writer = StartGateWriter()
        let writerGate = DispatchSemaphore(value: 0)
        writer.gate = writerGate
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        // 写入器先进入 start（卡在闸门），流照样能进入 start → 两段重叠而不是串行
        tb.expect(writer.entered.wait(timeout: .now() + 5) == .success, "写入器进入 start")
        tb.expect(stream.entered.wait(timeout: .now() + 5) == .success, "写入器未完成时流已经进入 start（并发）")
        tb.expect(probe.isPending(), "两段都在飞时 start 还没返回")
        tb.expect(!recorder.isRecording, "两段都在飞时不发布 recording")

        // 流先放行：start 仍要等写入器落地才发布 recording
        stream.gate.open()
        tb.expect(probe.isPending(), "流已返回但写入器还在飞时 start 仍等待")
        tb.expect(!recorder.isRecording, "写入器未落地不发布 recording")
        tb.expectEqual(stream.stopCount, 0, "等待写入器期间不提前停流")

        writerGate.signal()
        tb.expect(probe.waitDone(), "写入器放行后 start 结束")
        if case .failure(let error) = probe.result {
            tb.expect(false, "并发起步应成功：\(error)")
        }
        tb.expect(recorder.isRecording, "两段都成功后 isRecording")
        tb.expectEqual(stream.startCount, 1, "流 start 一次")
        tb.expectEqual(writer.startCount, 1, "写入器 start 一次")
        tb.expectEqual(writer.startedURL?.path, outputURL.path, "写入器拿到的输出路径不变")
        tb.expectEqual(writer.startedPixelSize, RecordingPixelSize(width: 600, height: 300), "写入器像素尺寸不变")
        tb.expectEqual(writer.startedFrameRate, RecordingOptions.default.normalizedFrameRate, "写入器帧率不变")
        tb.expectEqual(writer.startedIncludesAudio, false, "无音频选项时写入器不含音频")
        tb.expect(!writer.cancelled && !writer.finished, "成功起步不取消 / 不 finish 写入器")

        if case .failure(let error) = scRun({ try await recorder.stop() }) {
            tb.expect(false, "并发起步后 stop 应成功：\(error)")
        }
        tb.expect(writer.finished, "stop 正常 finish 写入器")
        tb.expectEqual(stream.stopCount, 1, "stop 停流一次")
        tb.expect(!recorder.isRecording, "stop 后不在录制")
    }

    // 2) 流失败（立刻）→ 仍等写入器落地后取消它，返回 streamFailed，不发布 recording
    do {
        let stream = StartGateStream()
        stream.gate.open()
        stream.startError = RecordingError.streamFailed("没权限")
        let writer = StartGateWriter()
        let writerGate = DispatchSemaphore(value: 0)
        writer.gate = writerGate
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        tb.expect(writer.entered.wait(timeout: .now() + 5) == .success, "写入器进入 start")
        tb.expect(probe.isPending(), "流失败后仍等写入器落地（不半路返回）")
        writerGate.signal()
        tb.expect(probe.waitDone(), "写入器落地后 start 结束")
        if case .failure(let error) = probe.result {
            tb.expectEqual((error as? RecordingError), .streamFailed("没权限"), "流错误原样抛出")
        } else {
            tb.expect(false, "流失败应抛错")
        }
        tb.expect(writer.cancelled, "流失败 → 已启动的写入器被 cancel 清半成品")
        tb.expect(!writer.finished, "流失败回滚不 finish 写入器")
        tb.expectEqual(stream.stopCount, 0, "流自己没起来（start 抛错）不回滚停流")
        tb.expect(!recorder.isRecording, "流失败后不发布 recording")
    }

    // 3) 写入器失败（立刻）→ 仍等流落地后停掉已起的流，返回 writerFailed
    do {
        let stream = StartGateStream()
        let writer = StartGateWriter()
        writer.startError = RecordingError.writerFailed("磁盘满了")
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        tb.expect(stream.entered.wait(timeout: .now() + 5) == .success, "流进入 start")
        tb.expect(probe.isPending(), "写入器失败后仍等流落地（不半路返回）")
        stream.gate.open()
        tb.expect(probe.waitDone(), "流落地后 start 结束")
        if case .failure(let error) = probe.result {
            tb.expectEqual((error as? RecordingError), .writerFailed("磁盘满了"), "写入器错误原样抛出")
        } else {
            tb.expect(false, "写入器失败应抛错")
        }
        tb.expectEqual(stream.startCount, 1, "写入器失败时流可能已并发启动（不要求没碰过流）")
        tb.expectEqual(stream.stopCount, 1, "已启动的流回滚停掉")
        tb.expect(!writer.cancelled, "start 自己抛错的写入器不走 cancel（与串行时一致）")
        tb.expect(!writer.finished, "写入器失败不 finish")
        tb.expect(!recorder.isRecording, "写入器失败后不发布 recording")
    }

    // 4) 两者都失败（写入器立刻失败、流也立刻失败）→ 写入器错误优先（与串行顺序一致）
    do {
        let stream = StartGateStream()
        stream.gate.open()
        stream.startError = RecordingError.streamFailed("流坏了")
        let writer = StartGateWriter()
        writer.startError = RecordingError.writerFailed("写入器坏了")
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        if case .failure(let error) = scRun({ try await recorder.start(region: region, outputURL: outputURL) }) {
            tb.expectEqual((error as? RecordingError), .writerFailed("写入器坏了"), "两段都失败时写入器错误优先")
        } else {
            tb.expect(false, "两段都失败应抛错")
        }
        tb.expectEqual(stream.startCount, 1, "两段都并发起步过")
        tb.expectEqual(stream.stopCount, 0, "流没起来（抛错）不回滚停流")
        tb.expect(!recorder.isRecording, "两段都失败不发布 recording")
    }

    // 5) 启动中 cancel（两段都在飞）→ 等两边都落地后回滚：停流 + 取消写入器，不发布 recording
    do {
        let stream = StartGateStream()
        let writer = StartGateWriter()
        let writerGate = DispatchSemaphore(value: 0)
        writer.gate = writerGate
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        tb.expect(writer.entered.wait(timeout: .now() + 5) == .success, "写入器进入 start")
        tb.expect(stream.entered.wait(timeout: .now() + 5) == .success, "流进入 start")
        let cancelProbe = StartProbe()
        Task {
            await recorder.cancel()
            cancelProbe.done.signal()
        }
        tb.expect(cancelProbe.isPending(), "启动中 cancel 等 start 回滚")
        stream.gate.open()
        tb.expect(cancelProbe.isPending(), "写入器还在飞时 cancel 仍等")
        writerGate.signal()
        tb.expect(probe.waitDone(), "回滚后 start 结束")
        tb.expect(cancelProbe.waitDone(), "回滚后 cancel 结束")
        if case .failure(let error) = probe.result {
            tb.expect(ScreenRecorder.isCancellation(error), "被 cancel 打断的 start 是取消错误")
        } else {
            tb.expect(false, "被 cancel 打断的 start 不得成功")
        }
        tb.expect(!recorder.isRecording, "启动中 cancel 不发布 recording")
        tb.expectEqual(stream.stopCount, 1, "回滚停掉已启动的流")
        tb.expect(writer.cancelled, "回滚取消已启动的写入器")
        tb.expect(!writer.finished, "回滚不 finish")

        // 首次起步被取消后能再次起步（闸门已放行、没有残留状态）
        writer.gate = nil   // 闸门是一次性信号量：重试不再卡它
        if case .failure(let error) = scRun({ try await recorder.start(region: region, outputURL: outputURL) }) {
            tb.expect(false, "取消回滚后再次 start 不应失败：\(error)")
        }
        tb.expect(recorder.isRecording, "取消回滚后可再次 start 并进入录制")
        tb.expectEqual(writer.startCount, 2, "重试再次启动写入器")
        tb.expectEqual(stream.startCount, 2, "重试再次启动流")
    }

    // 6) 启动中 stop（两段都在飞）→ 等回滚后抛 notRecording（视为正常取消），回滚停流 + 取消写入器
    do {
        let stream = StartGateStream()
        let writer = StartGateWriter()
        let writerGate = DispatchSemaphore(value: 0)
        writer.gate = writerGate
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        tb.expect(writer.entered.wait(timeout: .now() + 5) == .success, "写入器进入 start")
        tb.expect(stream.entered.wait(timeout: .now() + 5) == .success, "流进入 start")
        let stopSemaphore = DispatchSemaphore(value: 0)
        var stopError: Error?
        Task {
            do {
                _ = try await recorder.stop()
            } catch {
                stopError = error
            }
            stopSemaphore.signal()
        }
        tb.expect(stopSemaphore.wait(timeout: .now() + 0.05) == .timedOut, "启动中 stop 等 start 回滚")
        stream.gate.open()
        tb.expect(stopSemaphore.wait(timeout: .now() + 0.05) == .timedOut, "写入器还在飞时 stop 仍等")
        writerGate.signal()
        tb.expect(probe.waitDone(), "回滚后 start 结束")
        tb.expect(stopSemaphore.wait(timeout: .now() + 5) == .success, "回滚后 stop 结束")
        if case .failure(let error) = probe.result {
            tb.expect(ScreenRecorder.isCancellation(error), "被 stop 打断的 start 是取消错误")
        } else {
            tb.expect(false, "被 stop 打断的 start 不得成功")
        }
        tb.expectEqual((stopError as? RecordingError), .notRecording, "启动中 stop → notRecording")
        if let stopError {
            tb.expect(ScreenRecorder.isCancellation(stopError), "启动中 stop 的 notRecording 视为正常取消")
        }
        tb.expect(!recorder.isRecording, "启动中 stop 不发布 recording")
        tb.expectEqual(stream.stopCount, 1, "回滚停掉已启动的流")
        tb.expect(writer.cancelled, "回滚取消已启动的写入器")
        tb.expect(!writer.finished, "回滚不 finish")
    }

    // 7) 起步期间流来的帧：发布（recording）前丢弃；写入器还在飞、流已开始的窗口里也不写入
    do {
        let stream = StartGateStream()
        let writer = StartGateWriter()
        let writerGate = DispatchSemaphore(value: 0)
        writer.gate = writerGate
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        let probe = StartProbe()
        probe.launch(recorder, region: region, url: outputURL)

        tb.expect(writer.entered.wait(timeout: .now() + 5) == .success, "写入器进入 start")
        stream.gate.open()
        tb.expect(stream.entered.wait(timeout: .now() + 5) == .success, "流进入 start")
        // 流已开始出帧、写入器还在飞：不能写进还没发布会话的写入器
        if let early = scSampleBuffer(ptsSeconds: 0) { stream.emit(early) }
        tb.expectEqual(writer.appendCount, 0, "写入器未落地时到达的帧不写入")

        writerGate.signal()
        tb.expect(probe.waitDone(), "写入器放行后 start 结束")
        tb.expect(recorder.isRecording, "并发起步成功进入录制")
        if let frame = scSampleBuffer(ptsSeconds: 0.1) { stream.emit(frame) }
        if case .failure(let error) = scRun({ try await recorder.stop() }) {
            tb.expect(false, "stop 应成功：\(error)")
        }
        tb.expectEqual(writer.appendCount, 1, "发布后到达的帧照常写入")
    }

    // 8) 非 RecordingError 的写入器 / 流错误：包成 writerFailed / streamFailed（保留原因）
    do {
        struct RawError: LocalizedError {
            let errorDescription: String? = "原始错误"
        }
        let writerStream = StartGateStream()
        writerStream.gate.open()
        let rawWriter = StartGateWriter()
        rawWriter.startError = RawError()
        let rawWriterRecorder = ScreenRecorder(stream: writerStream, makeWriter: { _ in rawWriter })
        if case .failure(let error) = scRun({ try await rawWriterRecorder.start(region: region, outputURL: outputURL) }) {
            tb.expectEqual((error as? RecordingError), .writerFailed("原始错误"), "写入器普通错误包成 writerFailed")
        } else {
            tb.expect(false, "写入器普通错误应抛错")
        }

        let rawStream = StartGateStream()
        rawStream.gate.open()
        rawStream.startError = RawError()
        let rawStreamRecorder = ScreenRecorder(stream: rawStream, makeWriter: { _ in StartGateWriter() })
        if case .failure(let error) = scRun({ try await rawStreamRecorder.start(region: region, outputURL: outputURL) }) {
            tb.expectEqual((error as? RecordingError), .streamFailed("原始错误"), "流普通错误包成 streamFailed")
        } else {
            tb.expect(false, "流普通错误应抛错")
        }
        tb.expect(!rawWriterRecorder.isRecording && !rawStreamRecorder.isRecording, "错误包装路径也不发布 recording")
    }

    if tb.failures == 0 {
        print("✅ 录屏起步并发 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 录屏起步并发 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
