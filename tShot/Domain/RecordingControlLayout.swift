import CoreGraphics

/// 录制控制条的内容布局（纯几何，不依赖 AppKit，可单测）。
/// 绘制、鼠标命中与无障碍元素（`AccessibilityItems.recordingItems`）共用这一份矩形，不会对不上。
/// 坐标：控制条视图坐标（左下原点）。
enum RecordingControlLayout {
    /// 就绪态尺寸（含帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标选项控件）
    static let readySize = CGSize(width: 572, height: 36)
    /// 录制态 / 倒计时态尺寸（窄条）
    static let recordingSize = CGSize(width: 176, height: 36)

    // MARK: - 就绪态（宽 572）
    // [开始录制 122][帧率 62][清晰度 64][倒计时 64][声音 58][麦克风 58][光标 54][✕ 32]，间距 6，左右边距 8

    static func startRect(in size: CGSize) -> CGRect {
        CGRect(x: 8, y: 6, width: 122, height: 24)
    }

    static func frameRateRect(in size: CGSize) -> CGRect {
        CGRect(x: 136, y: 6, width: 62, height: 24)
    }

    static func qualityRect(in size: CGSize) -> CGRect {
        CGRect(x: 204, y: 6, width: 64, height: 24)
    }

    static func countdownRect(in size: CGSize) -> CGRect {
        CGRect(x: 274, y: 6, width: 64, height: 24)
    }

    static func soundRect(in size: CGSize) -> CGRect {
        CGRect(x: 344, y: 6, width: 58, height: 24)
    }

    static func microphoneRect(in size: CGSize) -> CGRect {
        CGRect(x: 408, y: 6, width: 58, height: 24)
    }

    static func cursorRect(in size: CGSize) -> CGRect {
        CGRect(x: 472, y: 6, width: 54, height: 24)
    }

    /// ✕ 取消按钮：贴着右边缘（就绪态 / 倒计时态共用）
    static func cancelRect(in size: CGSize) -> CGRect {
        CGRect(x: size.width - 8 - 32, y: 6, width: 32, height: 24)
    }

    // MARK: - 录制态 / 倒计时态

    /// 录制态的「■ 停止」按钮：贴右
    static func stopRect(in size: CGSize) -> CGRect {
        CGRect(x: 108, y: 6, width: 60, height: 24)
    }

    /// 倒计时态的计时文本区
    static func countdownLabelRect(in size: CGSize) -> CGRect {
        CGRect(x: 12, y: 0, width: 118, height: size.height)
    }

    /// 录制态的计时文本区
    static func elapsedLabelRect(in size: CGSize) -> CGRect {
        CGRect(x: 28, y: 0, width: 74, height: size.height)
    }
}
