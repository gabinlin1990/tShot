import CoreMedia
import Foundation

/// 视频帧写入接口：把 CMSampleBuffer 帧流式写进文件。
/// 默认实现 AssetWriterVideoWriter（AVFoundation H.264 mp4）；
/// 单测或以后换封装（HEVC、不同码率策略）只换这一层，调用方不用动。
protocol VideoFrameWriting: AnyObject {
    /// 是否还能接帧（写入器背压时返回 false，调用方可以丢帧）
    var isReadyForMoreMediaData: Bool { get }
    /// 已成功写入的帧数
    var frameCount: Int { get }

    /// 准备写文件：创建编码器、清空可能存在的旧文件。
    /// 失败抛 RecordingError（.writerFailed 等）。
    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int) throws

    /// 追加一帧（sample buffer 自带 PTS）。不抛错：失败会记下来，在 finish 时抛出。
    func append(_ sampleBuffer: CMSampleBuffer)

    /// 收尾：写完文件容器并返回结果。
    /// 一帧都没收到 → 抛 .emptyRecording（半成品文件会被删掉）；编码失败 → .writerFailed。
    func finish() async throws -> RecordingResult

    /// 放弃：取消写入并删除半成品文件（幂等，没开始时调用也没事）
    func cancel()
}
