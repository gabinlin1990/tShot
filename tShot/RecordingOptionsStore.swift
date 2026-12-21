import Foundation

/// 录屏选项持久化：设置窗口读写，`RecordingFlowController` 每次开始录制时读取。
/// （保存在 UserDefaults，下次启动仍生效；键名与截图热键/工具样式互不干扰）
enum RecordingOptionsStore {
    private static let frameRateKey = "tShot.recording.frameRate"
    private static let showsCursorKey = "tShot.recording.showsCursor"

    /// 设置窗口「帧率」下拉里可选的档位（UI 演示默认 15 fps 足够、体积小）
    static let selectableFrameRates = [10, 15, 24, 30, 60]

    static func load() -> RecordingOptions {
        var options = RecordingOptions.default
        let defaults = UserDefaults.standard
        if defaults.object(forKey: frameRateKey) != nil {
            options.frameRate = defaults.integer(forKey: frameRateKey)
        }
        if defaults.object(forKey: showsCursorKey) != nil {
            options.showsCursor = defaults.bool(forKey: showsCursorKey)
        }
        return options
    }

    static func save(_ options: RecordingOptions) {
        let defaults = UserDefaults.standard
        defaults.set(options.frameRate, forKey: frameRateKey)
        defaults.set(options.showsCursor, forKey: showsCursorKey)
    }
}
