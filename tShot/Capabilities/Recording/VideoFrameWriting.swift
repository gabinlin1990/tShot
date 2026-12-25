import CoreMedia
import Foundation

/// 视频（+ 可选音频）帧写入接口：把 CMSampleBuffer 帧流式写进文件。
/// 默认实现：AssetWriterVideoWriter（AVFoundation H.264 / HEVC 视频 + AAC 音频 → mp4）与
/// AnimatedImageVideoWriter（ImageIO 增量写 GIF / HEIC 动图，按 frameRate 抽帧、无音频）。
/// 单测或换封装（如不同码率策略）只换这一层，调用方不用动。
protocol VideoFrameWriting: AnyObject {
    /// 是否还能接帧（写入器背压时返回 false，调用方可以丢帧）
    var isReadyForMoreMediaData: Bool { get }
    /// 已成功写入的视频帧数
    var frameCount: Int { get }
    /// 已成功写入的音频帧数（0 = 没写音频）
    var audioFrameCount: Int { get }

    /// 准备写文件：创建编码器（includesAudio 时再加一条 AAC 音频输入）、清空可能存在的旧文件。
    /// `format` 决定容器 / 编码（.mp4 → H.264、.hevc → HEVC、.gif / .heics → ImageIO 动图）；
    /// 动图格式时 `frameRate` 是采样率（fps），includesAudio 被忽略。
    /// 失败抛 RecordingError（.writerFailed 等）。
    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws

    /// 追加一帧视频（sample buffer 自带 PTS）。不抛错：失败会记下来，在 finish 时抛出。
    func append(_ sampleBuffer: CMSampleBuffer)

    /// 追加一帧音频（LPCM/AAC sample buffer，自带 PTS）；没开 includesAudio 时忽略。
    func appendAudio(_ sampleBuffer: CMSampleBuffer)

    /// 收尾：写完文件容器并返回结果。
    /// 一帧都没收到 → 抛 .emptyRecording（半成品文件会被删掉）；编码失败 → .writerFailed。
    func finish() async throws -> RecordingResult

    /// 放弃：取消写入并删除半成品文件（幂等，没开始时调用也没事）
    func cancel()
}
