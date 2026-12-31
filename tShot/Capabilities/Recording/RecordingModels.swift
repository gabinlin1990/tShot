import CoreGraphics
import Foundation

// 录屏能力层的数据模型：纯 Swift / CoreGraphics，不出现 ScreenCaptureKit、AVFoundation 类型。
// UI 和测试只跟这里的数据打交道；换底层（ScreenCaptureKit / 以后别的引擎 / 单测 mock）它们不用改。

/// 一块要录制的屏幕区域。
/// 坐标约定：selection 和 screenFrame 都在 Cocoa 全局屏幕坐标系（点，左下原点）。
/// Codable：主进程把录制参数经 JSON Lines 发给录屏 helper（见 `RecordHelperMessages`）。
struct RecordingRegion: Codable, Equatable, Sendable {
    /// 要录的那块屏幕（CGDirectDisplayID）
    var displayID: CGDirectDisplayID
    /// 选区矩形（Cocoa 屏幕坐标，左下原点）
    var selection: CGRect
    /// 这块屏幕在全局屏幕坐标系里的 frame
    var screenFrame: CGRect
    /// 屏幕的 backingScaleFactor（Retina 一般是 2）
    var scale: CGFloat
}

/// 录制清晰度：按「输出高度上限」压像素（小区域不放大，原样保留）
enum RecordingQuality: String, CaseIterable, Codable, Equatable, Sendable {
    case ultra   // 原画：选区点数 × scale（Retina 2x），不设上限
    case hd      // 高清：最高 1080p
    case sd      // 标清：最高 720p

    /// 输出视频高度上限（像素）；nil = 不限制
    var maxPixelHeight: Int? {
        switch self {
        case .ultra: return nil
        case .hd: return 1080
        case .sd: return 720
        }
    }

    var displayName: String {
        switch self {
        case .ultra: return L10n.t("原画", "Original")
        case .hd: return L10n.t("高清 1080p", "HD 1080p")
        case .sd: return L10n.t("标清 720p", "SD 720p")
        }
    }

    /// 控制条小胶囊上用的短名
    var shortDisplayName: String {
        switch self {
        case .ultra: return L10n.t("原画", "Original")
        case .hd: return L10n.t("高清", "HD")
        case .sd: return L10n.t("标清", "SD")
        }
    }
}

/// 录制参数
struct RecordingOptions: Codable, Equatable, Sendable {
    /// 帧率（最终会被 RecordingGeometry.normalizedFrameRate 夹到 1...60；默认 15：UI 演示够用、体积小）
    var frameRate: Int = 15
    /// 是否把鼠标光标录进去
    var showsCursor: Bool = true
    /// 是否采集系统声音（录制 App 播放出来的声音；走 ScreenCaptureKit 音频流，不需要麦克风权限）
    var capturesSystemAudio: Bool = false
    /// 是否采集麦克风（录旁白；默认关，需要麦克风权限）
    /// 与系统声音可同时开：同一条 AAC 音轨里把两路混音（见 RecordingAudioMixer）
    var capturesMicrophone: Bool = false
    /// 清晰度（默认原画：不压分辨率）
    var quality: RecordingQuality = .ultra
    /// 倒计时秒数（0 = 立刻开始；>0 时控制条先倒数再开录）
    var countdownSeconds: Int = 0
    /// 麦克风设备唯一 ID（nil = 系统默认输入设备；设备不在了自动回退默认）
    var microphoneDeviceID: String?
    /// 录制中是否显示实时标注工具条（默认关）
    var liveAnnotation: Bool = false
    /// 录制中是否把键盘按键显示烧进画面（默认关；全局监听需辅助功能权限）
    var displaysKeystrokes: Bool = false
    /// 录制中是否叠加摄像头画中画（默认关；右下角，需要摄像头权限）
    var showsCamera: Bool = false

    static let `default` = RecordingOptions()

    /// 校正后的帧率（1...60）
    var normalizedFrameRate: Int {
        RecordingGeometry.normalizedFrameRate(frameRate)
    }
}

/// 视频像素尺寸（H.264 要求宽高为偶数，几何层负责取偶）
struct RecordingPixelSize: Codable, Equatable, Sendable {
    var width: Int
    var height: Int
}

/// 一次录制的结果
struct RecordingResult: Codable, Equatable, Sendable {
    /// 视频文件路径（按当前视频格式，默认 .mp4）
    var url: URL
    /// 实际时长（秒）
    var duration: TimeInterval
    /// 实际写入的帧数
    var frameCount: Int
    /// 输出视频像素尺寸
    var pixelSize: RecordingPixelSize
    /// 写入的音频帧数（0 = 无音轨）
    var audioFrameCount: Int = 0
}

/// 启动阶段的正常取消（不是失败）：上层不该为它弹错误框。
/// `ScreenRecorder` 里启动被 stop/cancel 打断时抛它；录屏 helper 也用它把同一种取消跨进程传回主进程。
struct RecordingCancelledError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? { L10n.t("录制已取消", "Recording canceled") }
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
    /// 找不到可用的麦克风输入设备
    case microphoneUnavailable
    /// 麦克风采集启动 / 运行失败
    case microphoneFailed(String)
    /// 找不到可用的摄像头
    case cameraUnavailable
    /// 摄像头采集启动 / 运行失败
    case cameraFailed(String)
    /// 录后裁剪失败（导出新文件 / 重写 GIF 出错）
    case trimFailed(String)
    /// 录屏辅助进程（RecordHelper）意外退出 / 起不来
    case helperUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return L10n.t("已经在录制中了", "Already recording")
        case .notRecording:
            return L10n.t("当前没有在录制", "Not recording")
        case .invalidRegion:
            return L10n.t("录制区域不合法", "Invalid recording region")
        case .displayUnavailable(let displayID):
            return L10n.t("找不到要录制的屏幕（displayID: %@）", "No display to record (displayID: %@)", String(describing: (displayID)))
        case .streamFailed(let message):
            return L10n.t("抓屏失败：%@", "Screen capture failed: %@", String(describing: (message)))
        case .writerFailed(let message):
            return L10n.t("视频写入失败：%@", "Video writing failed: %@", String(describing: (message)))
        case .emptyRecording:
            return L10n.t("没有录到任何画面", "No frames were recorded")
        case .microphoneUnavailable:
            return L10n.t("找不到可用的麦克风", "No microphone available")
        case .microphoneFailed(let message):
            return L10n.t("麦克风采集失败：%@", "Microphone capture failed: %@", String(describing: (message)))
        case .cameraUnavailable:
            return L10n.t("找不到可用的摄像头", "No camera available")
        case .cameraFailed(let message):
            return L10n.t("摄像头采集失败：%@", "Camera capture failed: %@", String(describing: (message)))
        case .trimFailed(let message):
            return L10n.t("裁剪失败：%@", "Trim failed: %@", String(describing: (message)))
        case .helperUnavailable(let message):
            return L10n.t("录屏进程意外退出：%@", "Recording process exited unexpectedly: %@", String(describing: (message)))
        }
    }
}

/// 停止录屏确认框的文案与按钮顺序（纯数据，可单测）：
/// 第一个按钮是安全项「继续录制」（默认按钮 + Esc），第二个才是「停止并保存」。
enum RecordingStopConfirmation {
    static var title: String { L10n.t("结束录制？", "Stop recording?") }

    /// 按当前默认保存行为 / 视频格式拼说明文案
    static func message(behavior: RecordingSaveBehavior = .chooseSaveLocation,
                        format: VideoFormat = .mp4) -> String {
        switch behavior {
        case .chooseSaveLocation:
            return L10n.t("当前这段录制会停止并弹出保存面板（存为 %@）。", "The current recording will stop and you'll be asked where to save the %@.", String(describing: (format.displayName)))
        case .saveToDirectory:
            return L10n.t("当前这段录制会停止并直接保存到默认目录（存为 %@）。", "The current recording will stop and be saved directly to the default folder (%@).", String(describing: (format.displayName)))
        case .copyToClipboard:
            return L10n.t("当前这段录制会停止并复制到剪贴板（%@）。", "The current recording will stop and be copied to the clipboard (%@).", String(describing: (format.displayName)))
        }
    }

    /// 默认文案（保持旧调用兼容）
    static var message: String { message() }
    static var keepTitle: String { L10n.t("继续录制", "Keep Recording") }
    static var stopTitle: String { L10n.t("停止并保存", "Stop & Save") }
    /// 「停止并保存」按钮的下标（0 = 继续录制）
    static let stopButtonIndex = 1
}

/// 开始录制前对「按键显示」选项 + 输入监控权限的纯决策（可单测）：
/// - 选项没开 → 不碰权限、不提示；
/// - 开了且已授权 → 照常显示按键；
/// - 开了但未授权 → 开始录制前提示一次（整个进程一次），本次录制继续但关闭按键显示
///   （未授权时全局监听根本收不到其它 App 的按键，只记 tShot 窗口内按键没有意义；
///   也不能因为未授权就让录制失败 / 中止）。
enum KeystrokeRecordingPolicy {
    enum Action: Equatable, Sendable {
        /// 选项没开：什么都不做
        case skip
        /// 已授权：照常显示按键
        case recordWithKeystrokes
        /// 未授权：提示一次，本次录制关闭按键显示继续
        case promptAndDisableKeystrokes
    }

    static func action(displaysKeystrokes: Bool, inputMonitoringAuthorized: Bool) -> Action {
        guard displaysKeystrokes else { return .skip }
        return inputMonitoringAuthorized ? .recordWithKeystrokes : .promptAndDisableKeystrokes
    }

    /// 应用决策后的录制选项：只有「未授权提示」分支把 displaysKeystrokes 关掉，其它字段原样保留
    static func resolvedOptions(_ options: RecordingOptions, action: Action) -> RecordingOptions {
        guard action == .promptAndDisableKeystrokes else { return options }
        var resolved = options
        resolved.displaysKeystrokes = false
        return resolved
    }
}

/// 兼容测试里更短的引用名
typealias KeystrokeRecordingAction = KeystrokeRecordingPolicy.Action
