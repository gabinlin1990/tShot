import CoreMedia
import Foundation

/// 屏幕（+可选系统声音）帧流接口：按录制区域持续产出 CMSampleBuffer 画面帧 / 音频帧。
/// 默认实现 ScreenCaptureKitStream（ScreenCaptureKit SCStream）；
/// 单测 / 以后换引擎（比如别的抓屏方案）只换实现，ScreenRecorder 不用动。
protocol ScreenStreaming: AnyObject {
    /// 开始出帧：每来一帧视频回调 onFrame、每来一段系统声音回调 onAudio。
    /// （回调线程由实现决定，ScreenRecorder 自己会切队列；options.capturesSystemAudio 关闭时不会调 onAudio）
    /// 启动失败抛 RecordingError（.displayUnavailable / .streamFailed 等）。
    func start(region: RecordingRegion,
               options: RecordingOptions,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws

    /// 停止出帧（幂等：没开始时调用也不报错）
    func stop() async
}
