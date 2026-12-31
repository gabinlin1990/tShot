import CoreGraphics

/// 录制控制条的内容布局（纯几何，不依赖 AppKit，可单测）。
/// 绘制、鼠标命中与无障碍元素（`AccessibilityItems.recordingItems`）共用这一份矩形，不会对不上。
/// 坐标：控制条视图坐标（左下原点）。
enum RecordingControlLayout {
    /// 就绪态尺寸（含帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标 / 标注 / 按键 / 镜头选项控件）
    static let readySize = CGSize(width: 752, height: 36)
    /// 录制态 / 倒计时态尺寸（窄条）
    static let recordingSize = CGSize(width: 176, height: 36)

    // MARK: - 就绪态（宽 752）
    // [开始录制 122][帧率 62][清晰度 64][倒计时 64][声音 58][麦克风 58][光标 54][标注 54][按键 54][镜头 54][✕ 32]，间距 6，左右边距 8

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

    /// 录制中实时标注工具条开关
    static func liveAnnotationRect(in size: CGSize) -> CGRect {
        CGRect(x: 532, y: 6, width: 54, height: 24)
    }

    /// 键盘按键显示开关
    static func keystrokesRect(in size: CGSize) -> CGRect {
        CGRect(x: 592, y: 6, width: 54, height: 24)
    }

    /// 摄像头画中画开关
    static func cameraRect(in size: CGSize) -> CGRect {
        CGRect(x: 652, y: 6, width: 54, height: 24)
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

/// 录制控制条的键盘焦点顺序（Tab / 方向键切换，空格 / 回车触发，Esc 取消）。
/// 纯逻辑：键位与焦点循环规则都在这里，UI 侧只把命令落到现有 `perform(_:)`。
enum RecordingControlKeyboard {
    enum Command: Equatable {
        case next
        case previous
        case activate
        case cancel
    }

    /// 当前阶段可按顺序聚焦的按钮（与视觉从左到右一致）。
    /// `cameraEnabled == false`（本机没检测到摄像头，镜头开关置灰）时跳过「镜头」，键盘 / Tab 不会停在灰掉的开关上。
    static func activeButtons(for phase: RecordingControlPhase, cameraEnabled: Bool = true) -> [RecordButton] {
        switch phase {
        case .ready:
            var buttons: [RecordButton] = [.start, .frameRate, .quality, .countdown, .sound, .microphone, .cursor,
                                           .liveAnnotation, .keystrokes, .camera, .cancel]
            if !cameraEnabled {
                buttons.removeAll { $0 == .camera }
            }
            return buttons
        case .countdown:
            return [.cancel]
        case .recording:
            return [.stop]
        }
    }

    /// 按键 → 命令（keyCode：Tab 48 / Space 49 / Return 36,76 / Esc 53 / 方向键 123...126）
    static func command(keyCode: UInt16, shift: Bool) -> Command? {
        switch keyCode {
        case 48: return shift ? .previous : .next
        case 123, 126: return .previous
        case 124, 125: return .next
        case 49, 36, 76: return .activate
        case 53: return .cancel
        default: return nil
        }
    }

    /// 下一个 / 上一个焦点（循环；当前 nil 时正向取第一个、反向取最后一个）
    static func nextFocus(current: RecordButton?, buttons: [RecordButton], forward: Bool) -> RecordButton? {
        guard !buttons.isEmpty else { return nil }
        guard let current, let index = buttons.firstIndex(of: current) else {
            return forward ? buttons.first : buttons.last
        }
        let step = forward ? 1 : -1
        let nextIndex = ((index + step) % buttons.count + buttons.count) % buttons.count
        return buttons[nextIndex]
    }
}
