import CoreMedia
import Foundation

/// 录屏能力层入口：App 只碰它，不直接碰 ScreenCaptureKit / AVAssetWriter。
/// 组合「屏幕帧流（ScreenStreaming）」+「视频写入器（VideoFrameWriting）」，
/// 管理 未录制 → 录制中 → 收尾 的生命周期。
/// 这个文件本身只依赖 CoreMedia / Foundation（系统实现在 ScreenRecorder+Live.swift 里接上），所以可单测。
final class ScreenRecorder {
    private let stream: any ScreenStreaming
    private let makeWriter: () -> any VideoFrameWriting
    /// 帧写入串行队列：抓屏回调线程 → 写入器 append 全部排队在这里
    private let frameQueue = DispatchQueue(label: "tShot.recording.writer")

    private var writer: (any VideoFrameWriting)?
    private(set) var isRecording = false
    /// 是否处于暂停（暂停期间进来的帧 / 音频全部丢弃，不写进文件）
    private(set) var isPaused = false
    /// 时间轴（只在 frameQueue 上读写）：累计暂停时长，并给恢复后的帧重新打时间戳
    private var timeline = RecordingTimeline()

    init(stream: any ScreenStreaming, makeWriter: @escaping () -> any VideoFrameWriting) {
        self.stream = stream
        self.makeWriter = makeWriter
    }

    /// 开始录制到 outputURL。
    /// - 已经在录 → .alreadyRecording
    /// - region 不合法 → .invalidRegion
    /// - 写入器/抓屏启动失败 → 对应 RecordingError，状态回到未录制（不留半成品）
    func start(region: RecordingRegion, outputURL: URL, options: RecordingOptions = .default) async throws {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        guard RecordingGeometry.isValid(region: region) else { throw RecordingError.invalidRegion }

        let writer = makeWriter()
        let pixelSize = RecordingGeometry.pixelSize(for: region, quality: options.quality)
        do {
            try writer.start(writingTo: outputURL, pixelSize: pixelSize, frameRate: options.normalizedFrameRate,
                             includesAudio: options.capturesSystemAudio)
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.writerFailed(error.localizedDescription)
        }

        do {
            try await stream.start(region: region, options: options,
                                   onFrame: { [weak self] sampleBuffer in
                                       self?.handleFrame(sampleBuffer)
                                   },
                                   onAudio: { [weak self] sampleBuffer in
                                       self?.handleAudio(sampleBuffer)
                                   })
        } catch {
            writer.cancel()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.streamFailed(error.localizedDescription)
        }

        isPaused = false
        timeline = RecordingTimeline(frameInterval: RecordingGeometry.frameInterval(forFrameRate: options.normalizedFrameRate))
        self.writer = writer
        isRecording = true
    }

    /// 暂停录制：暂停期间进来的帧 / 音频全部丢弃；恢复时把暂停时长从成片时间轴上扣掉。
    /// 没在录 / 已经在暂停 → 什么都不做。
    func pause() {
        guard isRecording else { return }
        frameQueue.sync {
            guard !isPaused else { return }
            isPaused = true
            timeline.pause()
        }
    }

    /// 继续录制：之后进来的帧照常写；第一帧的 PTS 会被用来量出暂停了多久
    func resume() {
        guard isRecording else { return }
        frameQueue.sync {
            isPaused = false
        }
    }

    /// 停止录制：先停出帧 → 等已排队的帧写完 → 收尾写文件，返回结果。
    /// - 没在录 → .notRecording
    /// - 一帧都没录到 → .emptyRecording（半成品文件会被删掉）
    func stop() async throws -> RecordingResult {
        guard isRecording, let writer else { throw RecordingError.notRecording }
        isRecording = false
        self.writer = nil
        await stream.stop()
        frameQueue.sync {}   // 等排队的帧都 append 完（暂停期间排队的帧照样被丢掉）
        isPaused = false
        return try await writer.finish()
    }

    /// 放弃录制：停流 + 取消写入 + 删除半成品文件；没在录时调用也没事。
    func cancel() async {
        guard isRecording, let writer else { return }
        isRecording = false
        self.writer = nil
        await stream.stop()
        frameQueue.sync {}
        isPaused = false
        writer.cancel()
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        // 捕获当前 writer 强引用：stop() 先置空 self.writer 再等队列排空，
        // 已经进队的帧仍然要写进去（guard 只看入队那一刻是否在录）
        guard isRecording, let activeWriter = writer else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                activeWriter.append(sampleBuffer)
                return
            }
            // 暂停期间抓到的帧直接丢掉（不写进文件，也不占时间轴）
            guard !self.isPaused else { return }
            if let ready = self.retimed(sampleBuffer) {
                activeWriter.append(ready)
            }
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording, let activeWriter = writer else { return }
        frameQueue.async { [weak self] in
            guard let self else {
                activeWriter.appendAudio(sampleBuffer)
                return
            }
            guard !self.isPaused else { return }
            if let ready = self.retimed(sampleBuffer) {
                activeWriter.appendAudio(ready)
            }
        }
    }

    // MARK: - 暂停 / 时间轴（只在 frameQueue 上调用）

    /// 更新时间轴并把这一帧的时间戳平移回「成片时间轴」：
    /// 暂停后恢复的第一帧会顺带量出这次暂停了多久，后面所有帧都往前平移这么多。
    /// 返回 nil = 这一帧没法（或不必）重打时间戳（重打失败就丢掉，不写时间戳错乱的帧）。
    private func retimed(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        let sourcePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard sourcePTS.isValid else { return sampleBuffer }
        if timeline.isPaused {
            timeline.resume(sourcePTS: sourcePTS.seconds)
        }
        timeline.note(sourcePTS: sourcePTS.seconds)
        let shift = timeline.pausedTotal
        guard shift > 0 else { return sampleBuffer }
        return Self.sampleBuffer(sampleBuffer, shiftedBy: -shift)
    }

    /// 复制一份 sample buffer，把所有时间戳平移 `delta` 秒（暂停时长扣减用）。
    /// 失败返回 nil。
    private static func sampleBuffer(_ sampleBuffer: CMSampleBuffer, shiftedBy delta: Double) -> CMSampleBuffer? {
        var count = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil,
                                                     entriesNeededOut: &count) == noErr, count > 0 else { return nil }
        var entries = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &entries,
                                                     entriesNeededOut: &count) == noErr else { return nil }
        for index in 0..<count {
            if entries[index].presentationTimeStamp.isValid {
                entries[index].presentationTimeStamp = shifted(entries[index].presentationTimeStamp, by: delta)
            }
            if entries[index].decodeTimeStamp.isValid {
                entries[index].decodeTimeStamp = shifted(entries[index].decodeTimeStamp, by: delta)
            }
        }
        var output: CMSampleBuffer?
        let status = entries.withUnsafeMutableBufferPointer { buffer in
            CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                                  sampleTimingEntryCount: count,
                                                  sampleTimingArray: buffer.baseAddress,
                                                  sampleBufferOut: &output)
        }
        return status == noErr ? output : nil
    }

    private static func shifted(_ time: CMTime, by delta: Double) -> CMTime {
        let timescale = time.timescale > 0 ? time.timescale : CMTimeScale(600)
        return CMTimeAdd(time, CMTime(seconds: delta, preferredTimescale: timescale))
    }
}
