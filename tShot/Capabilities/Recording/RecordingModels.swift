import CoreGraphics
import Foundation

// 录屏能力层的数据模型：纯 Swift / CoreGraphics，不出现 ScreenCaptureKit、AVFoundation 类型。
// UI 和测试只跟这里的数据打交道；换底层（ScreenCaptureKit / 以后别的引擎 / 单测 mock）它们不用改。

/// 一块要录制的屏幕区域。
/// 坐标约定：selection 和 screenFrame 都在 Cocoa 全局屏幕坐标系（点，左下原点）。
struct RecordingRegion: Equatable, Sendable {
    /// 要录的那块屏幕（CGDirectDisplayID）
    var displayID: CGDirectDisplayID
    /// 选区矩形（Cocoa 屏幕坐标，左下原点）
    var selection: CGRect
    /// 这块屏幕在全局屏幕坐标系里的 frame
    var screenFrame: CGRect
    /// 屏幕的 backingScaleFactor（Retina 一般是 2）
    var scale: CGFloat
}

/// 录制参数
struct RecordingOptions: Equatable, Sendable {
    /// 帧率（最终会被 RecordingGeometry.normalizedFrameRate 夹到 1...60；默认 15：UI 演示够用、体积小）
    var frameRate: Int = 15
    /// 是否把鼠标光标录进去
    var showsCursor: Bool = true
    /// 是否采集系统声音（第一版只留字段，音频写入后续再做）
    var capturesAudio: Bool = false

    static let `default` = RecordingOptions()

    /// 校正后的帧率（1...60）
    var normalizedFrameRate: Int {
        RecordingGeometry.normalizedFrameRate(frameRate)
    }
}

/// 视频像素尺寸（H.264 要求宽高为偶数，几何层负责取偶）
struct RecordingPixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// 一次录制的结果
struct RecordingResult: Equatable, Sendable {
    /// 视频文件路径（.mp4）
    var url: URL
    /// 实际时长（秒）
    var duration: TimeInterval
    /// 实际写入的帧数
    var frameCount: Int
    /// 输出视频像素尺寸
    var pixelSize: RecordingPixelSize
}

/// 录屏能力层错误（面向用户的中文描述）
enum RecordingError: LocalizedError, Equatable, Sendable {
    /// 已经在录制中，重复 start
    case alreadyRecording
    /// 没在录制却 stop
    case notRecording
    /// 选区/屏幕参数不合法
    case invalidRegion
    /// 找不到对应 displayID 的屏幕
    case displayUnavailable(CGDirectDisplayID)
    /// 抓屏流失败（权限、ScreenCaptureKit 报错等）
    case streamFailed(String)
    /// 视频写入器失败（AVAssetWriter 报错、文件不可写等）
    case writerFailed(String)
    /// 一帧都没录到就 stop（半成品文件会被删掉）
    case emptyRecording

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return L10n.t("已经在录制中了", "Already recording")
        case .notRecording:
            return L10n.t("当前没有在录制", "Not recording")
        case .invalidRegion:
            return L10n.t("录制区域不合法", "Invalid recording region")
        case .displayUnavailable(let displayID):
            return L10n.t("找不到要录制的屏幕（displayID: \(displayID)）", "No display to record (displayID: \(displayID))")
        case .streamFailed(let message):
            return L10n.t("抓屏失败：\(message)", "Screen capture failed: \(message)")
        case .writerFailed(let message):
            return L10n.t("视频写入失败：\(message)", "Video writing failed: \(message)")
        case .emptyRecording:
            return L10n.t("没有录到任何画面", "No frames were recorded")
        }
    }
}
