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

        self.writer = writer
        isRecording = true
    }

    /// 停止录制：先停出帧 → 等已排队的帧写完 → 收尾写文件，返回结果。
    /// - 没在录 → .notRecording
    /// - 一帧都没录到 → .emptyRecording（半成品文件会被删掉）
    func stop() async throws -> RecordingResult {
        guard isRecording, let writer else { throw RecordingError.notRecording }
        isRecording = false
        self.writer = nil
        await stream.stop()
        frameQueue.sync {}   // 等排队的帧都 append 完
        return try await writer.finish()
    }

    /// 放弃录制：停流 + 取消写入 + 删除半成品文件；没在录时调用也没事。
    func cancel() async {
        guard isRecording, let writer else { return }
        isRecording = false
        self.writer = nil
        await stream.stop()
        frameQueue.sync {}
        writer.cancel()
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        // 捕获当前 writer 强引用：stop() 先置空 self.writer 再等队列排空，
        // 已经进队的帧仍然要写进去（guard 只看入队那一刻是否在录）
        guard isRecording, let activeWriter = writer else { return }
        frameQueue.async {
            activeWriter.append(sampleBuffer)
        }
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording, let activeWriter = writer else { return }
        frameQueue.async {
            activeWriter.appendAudio(sampleBuffer)
        }
    }
}
