import Foundation

/// 录屏选项持久化：设置窗口读写，`RecordingFlowController` 每次开始录制时读取。
/// （保存在 UserDefaults，下次启动仍生效；键名与截图热键/工具样式互不干扰）
enum RecordingOptionsStore {
    static let frameRateKey = "tShot.recording.frameRate"
    static let showsCursorKey = "tShot.recording.showsCursor"
    static let qualityKey = "tShot.recording.quality"
    static let countdownKey = "tShot.recording.countdownSeconds"
    static let audioKey = "tShot.recording.capturesSystemAudio"
    static let microphoneKey = "tShot.recording.capturesMicrophone"

    /// 设置窗口「帧率」下拉里可选的档位（UI 演示默认 15 fps 足够、体积小）
    static let selectableFrameRates = [10, 15, 24, 30, 60]
    /// 设置窗口「倒计时」下拉里可选的秒数（0 = 不用倒计时）
    static let selectableCountdowns = [0, 3, 5]

    /// 读取录屏选项（缺省键沿用 RecordingOptions 默认值；`defaults` 可注入独立 suite 便于单测）
    static func load(from defaults: UserDefaults = .standard) -> RecordingOptions {
        var options = RecordingOptions.default
        if defaults.object(forKey: frameRateKey) != nil {
            options.frameRate = defaults.integer(forKey: frameRateKey)
        }
        if defaults.object(forKey: showsCursorKey) != nil {
            options.showsCursor = defaults.bool(forKey: showsCursorKey)
        }
        if let rawQuality = defaults.string(forKey: qualityKey), let quality = RecordingQuality(rawValue: rawQuality) {
            options.quality = quality
        }
        if defaults.object(forKey: countdownKey) != nil {
            options.countdownSeconds = max(0, defaults.integer(forKey: countdownKey))
        }
        if defaults.object(forKey: audioKey) != nil {
            options.capturesSystemAudio = defaults.bool(forKey: audioKey)
        }
        if defaults.object(forKey: microphoneKey) != nil {
            options.capturesMicrophone = defaults.bool(forKey: microphoneKey)
        }
        return options
    }

    static func save(_ options: RecordingOptions, to defaults: UserDefaults = .standard) {
        defaults.set(options.frameRate, forKey: frameRateKey)
        defaults.set(options.showsCursor, forKey: showsCursorKey)
        defaults.set(options.quality.rawValue, forKey: qualityKey)
        defaults.set(options.countdownSeconds, forKey: countdownKey)
        defaults.set(options.capturesSystemAudio, forKey: audioKey)
        defaults.set(options.capturesMicrophone, forKey: microphoneKey)
    }
}
