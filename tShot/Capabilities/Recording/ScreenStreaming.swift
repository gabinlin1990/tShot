import CoreGraphics
import CoreMedia
import Foundation

/// 屏幕（+可选系统声音）帧流接口：按录制区域持续产出 CMSampleBuffer 画面帧 / 音频帧。
/// 默认实现 ScreenCaptureKitStream（ScreenCaptureKit SCStream）；
/// 单测 / 以后换引擎（比如别的抓屏方案）只换实现，ScreenRecorder 不用动。
protocol ScreenStreaming: AnyObject {
    /// 开始出帧：每来一帧视频回调 onFrame、每来一段系统声音回调 onAudio。
    /// （回调线程由实现决定，ScreenRecorder 自己会切队列；options.capturesSystemAudio 关闭时不会调 onAudio）
    /// - Parameter excludingWindowNumbers: 额外必须排除的自家窗口号（比如刚创建、CGWindowList 还没同步的浮窗），
    ///   实现要和自身「排除自家 App 窗口」的规则取并集。
    /// 启动失败抛 RecordingError（.displayUnavailable / .streamFailed 等）。
    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws

    /// 停止出帧（幂等：没开始时调用也不报错）
    func stop() async
}

/// 可选：抓屏流被系统意外停掉（权限收回 / 屏幕配置变化）或停流失败时上报原因。
/// `ScreenCaptureKitStream` 实现；mock / 其它实现可不实现（ScreenRecorder 只在流符合本协议时接线）。
protocol ScreenStreamReporting: AnyObject {
    /// 上报可读原因（可能在任意线程回调）；实现需忽略自身 `stop()` 之后迟到的系统回调
    var onStreamFailure: ((String) -> Void)? { get set }
}

/// ScreenCaptureKit 流错误的纯判读（不依赖框架类型，便于单测）：
/// 区分「流已经停了 / 还没启动」这类可忽略的重复停止错误与真正需要上报的停流失败。
enum ScreenStreamErrorClassification {
    /// `SCStreamErrorDomain` 的实际取值（避免测试二进制为了一个字符串常量链接 ScreenCaptureKit）
    static let streamErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
    /// AttemptToStopStreamState(-3808) / UserStopped(-3817) / SystemStoppedStream(-3821)：都表示流已经不在跑
    static let alreadyStoppedCodes: Set<Int> = [-3808, -3817, -3821]

    /// 是否是「流已经停止 / 尚未启动」的重复停止错误（可忽略，不算真失败）
    static func isAlreadyStopped(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == streamErrorDomain && alreadyStoppedCodes.contains(nsError.code)
    }

    /// 面向用户的错误描述（LocalizedError 优先）
    static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}
