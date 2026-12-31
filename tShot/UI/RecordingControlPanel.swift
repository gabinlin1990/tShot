import Cocoa

/// 录制控制条（无边框悬浮小面板）。
/// 两个状态：
/// - ready：选区选好后出现 ——「● 开始录制」+ 帧率 / 清晰度 / 倒计时（点开下拉选）+ 声音 / 麦克风 / 光标开关 +「✕」（也可以直接按回车开始）
/// - recording：录制中 —— 红点 + 计时 mm:ss +「■ 停止」
/// 各选项每次触发录屏时在这里现选，选完记进 UserDefaults；真正开录时由流程读出来用。
/// 它是自家 App 的窗口，录制时会被 ScreenCaptureKitStream 按 bundle 自动排除，不会录进去。
final class RecordingControlPanel {
    enum Mode {
        case ready
        case countdown
        case recording
    }

    /// 就绪态尺寸（含帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标选项控件）；录制态尺寸
    static let readySize = RecordingControlLayout.readySize
    static let recordingSize = RecordingControlLayout.recordingSize

    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    /// 面板上当前选中的采集选项（helper 回传「开始录制」事件时带上，主进程拿它开录）。
    /// 没检测到摄像头时 `showsCamera` 已按本次降级成 false（这次不叠画中画），但面板内部保留用户偏好。
    var currentOptions: RecordingOptions { controlView.effectiveOptions }

    private let panel: NSPanel
    private let controlView: ControlView
    /// 摄像头探测会话：每次打开就绪控制条（进入录屏选区 / 重新打开录屏选项）都重新探测一次设备
    private let cameraAvailability: RecordingCameraAvailabilityModel
    private var timer: Timer?
    private var startedAt: Date?

    /// - Parameter cameraProbe: 摄像头可用性探测（默认走 AVFoundation 设备枚举，不请求权限不弹窗；单测 / 调试可注入）
    init(cameraProbe: @escaping () -> Bool = { RecordingCameraProbe.isCameraAvailable() }) {
        cameraAvailability = RecordingCameraAvailabilityModel(probe: cameraProbe)
        controlView = ControlView(frame: NSRect(origin: .zero, size: Self.readySize))
        // 默认层级 = 遮罩之上（选区时也能点）
        // 非激活但可成为 key：点一下控制条 / Tab 进来后能用键盘操作，且不会把别的 App 激活
        panel = RecordingControlPanelWindow(contentRect: NSRect(origin: .zero, size: Self.readySize),
                                            contentView: controlView)
        panel.becomesKeyOnlyIfNeeded = false

        controlView.onStart = { [weak self] in self?.onStart?() }
        controlView.onStop = { [weak self] in self?.onStop?() }
        controlView.onCancel = { [weak self] in self?.onCancel?() }
    }

    /// 就绪态：贴在选区下方 8pt（放不下放上方），水平对齐选区并夹在屏幕可见范围内；
    /// `options` 是这次触发时要展示的帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标设置（改了会回调 `onOptionsChange`）
    func showReady(near screenRect: CGRect, in screen: NSScreen, options: RecordingOptions,
                   onOptionsChange: @escaping (RecordingOptions) -> Void) {
        showReady(near: screenRect, visibleFrame: screen.visibleFrame, options: options,
                  onOptionsChange: onOptionsChange)
    }

    /// 就绪态（helper 侧调用：屏幕可见区域直接给矩形，不必在子进程里按 NSScreen 回查）
    func showReady(near screenRect: CGRect, visibleFrame: CGRect, options: RecordingOptions,
                   onOptionsChange: @escaping (RecordingOptions) -> Void) {
        stopTimer()
        controlView.mode = .ready
        // 每次打开录屏选项（进入录屏选区后控制条首次出现）都重新探测摄像头；已打开时拖选区重新贴放沿用结果
        cameraAvailability.willShow()
        controlView.cameraAvailable = cameraAvailability.isCameraAvailable
        controlView.options = options
        controlView.onOptionsChange = onOptionsChange
        controlView.elapsedText = ""
        controlView.resetKeyboardFocus()
        controlView.needsDisplay = true
        refreshControlToolTips()
        resize(to: Self.readySize)
        place(near: screenRect, visibleFrame: visibleFrame)
        panel.orderFrontRegardless()
        controlView.postAccessibilityLayoutChanged()
    }

    /// 倒计时：显示「N 秒后开始录制」+ ✕ 取消（点开始后先倒数再真正开录）。
    /// `near` / `in` 非 nil 时按选区重新贴放（直达入口没有先经过就绪控制条的 `showReady` 定位）；
    /// 选区录屏仍传同一选区，位置不变。
    func showCountdown(seconds: Int, near screenRect: CGRect? = nil, in screen: NSScreen? = nil) {
        showCountdown(seconds: seconds, near: screenRect, visibleFrame: screen?.visibleFrame)
    }

    /// 倒计时（helper 侧调用：可见区域直接给矩形，nil = 不重新贴放）
    func showCountdown(seconds: Int, near screenRect: CGRect?, visibleFrame: CGRect?) {
        stopTimer()
        cameraAvailability.didClose()   // 就绪控制条收起：下次打开重新探测摄像头
        controlView.mode = .countdown
        controlView.resetKeyboardFocus()
        controlView.elapsedText = L10n.t("%@ 秒后开始录制", "Starting in %@s", String(describing: (seconds)))
        controlView.needsDisplay = true
        resize(to: Self.recordingSize)   // 倒计时/录制态都是窄条，✕ / 停止 贴右
        if let screenRect, let visibleFrame {
            place(near: screenRect, visibleFrame: visibleFrame)
        }
        panel.orderFrontRegardless()
        controlView.postAccessibilityLayoutChanged()
    }

    func updateCountdown(seconds: Int) {
        guard controlView.mode == .countdown else { return }
        controlView.elapsedText = L10n.t("%@ 秒后开始录制", "Starting in %@s", String(describing: (seconds)))
        controlView.needsDisplay = true
    }

    /// 录制中：红点 + 计时 + 停止
    func showRecording(startedAt: Date) {
        self.startedAt = startedAt
        cameraAvailability.didClose()
        controlView.mode = .recording
        updateElapsed()
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.updateElapsed()
        }
        resize(to: Self.recordingSize)
        panel.orderFrontRegardless()
        controlView.postAccessibilityLayoutChanged()
    }

    func close() {
        stopTimer()
        startedAt = nil
        cameraAvailability.didClose()   // 下一次打开（重新进入录屏选区 / 选项）重新探测摄像头
        panel.orderOut(nil)
        panel.close()
    }

    /// 摄像头可用性变化后重新挂悬停说明（灰掉的镜头也要能看到「未检测到摄像头」）
    private func refreshControlToolTips() {
        controlView.refreshToolTips()
    }

    private func resize(to size: CGSize) {
        let origin = panel.frame.origin
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        controlView.frame = NSRect(origin: .zero, size: size)
    }

    private func updateElapsed() {
        guard let startedAt else { return }
        controlView.elapsedText = RecordingGeometry.formatElapsed(Date().timeIntervalSince(startedAt))
        controlView.needsDisplay = true
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func place(near screenRect: CGRect, visibleFrame visible: CGRect) {
        let size = panel.frame.size
        var x = screenRect.minX
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        var y = screenRect.minY - 8 - size.height
        if y < visible.minY + 4 {
            y = screenRect.maxY + 8
        }
        if y + size.height > visible.maxY - 4 {
            y = visible.maxY - size.height - 4
        }
        panel.setFrameOrigin(CGPoint(x: x, y: y))
    }

    // MARK: - 内容视图

    private final class ControlView: NSView, NSViewToolTipOwner {
        var mode: Mode = .ready {
            didSet { if oldValue != mode { refreshToolTips() } }
        }
        var elapsedText: String = ""
        /// 当前选中的帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标（就绪态展示并可点选）。
        /// 这是**用户偏好**（镜头的 `showsCamera` 持久化值），不会因为本次没摄像头被改掉。
        var options = RecordingOptions()
        /// 本次打开控制条时探测到的摄像头可用性（false = 镜头开关置灰 + 悬停提示「未检测到摄像头」）
        var cameraAvailable: Bool = true {
            didSet {
                guard oldValue != cameraAvailable else { return }
                refreshToolTips()
                needsDisplay = true
            }
        }
        var onOptionsChange: ((RecordingOptions) -> Void)?
        var onStart: (() -> Void)?
        var onStop: (() -> Void)?
        var onCancel: (() -> Void)?

        /// 「镜头」开关当前呈现（没摄像头：置灰、按关显示、本次不叠画中画，偏好保留）
        var cameraOption: CameraOptionPresentation {
            RecordingCameraOption.presentation(preferredShowsCamera: options.showsCamera,
                                               cameraAvailable: cameraAvailable)
        }

        /// 本次录制实际要用的选项（没摄像头时 showsCamera 强制 false；偏好仍在 options 里）
        var effectiveOptions: RecordingOptions {
            RecordingCameraOption.effectiveOptions(from: options, cameraAvailable: cameraAvailable)
        }

        /// 当前阶段可按键盘 / Tab 聚焦的按钮（镜头置灰时跳过它）
        private var activeButtons: [RecordButton] {
            RecordingControlKeyboard.activeButtons(for: phase, cameraEnabled: cameraOption.isEnabled)
        }

        private func isButtonEnabled(_ button: RecordButton) -> Bool {
            button != .camera || cameraOption.isEnabled
        }

        /// 上一项选项在「就绪态」点开/切换后回调（由面板存进 UserDefaults）
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// 键盘焦点当前落在那颗按钮上（Tab / 方向键切换，绘制白色焦点环；VoiceOver 不受影响）
        var focusedButton: RecordButton? {
            didSet { if oldValue != focusedButton { needsDisplay = true } }
        }

        override func becomeFirstResponder() -> Bool {
            let buttons = activeButtons
            if focusedButton == nil || !buttons.contains(focusedButton!) {
                focusedButton = buttons.first
            }
            needsDisplay = true
            return true
        }

        override func resignFirstResponder() -> Bool {
            needsDisplay = true
            return true
        }

        /// 模式切换（就绪 ↔ 倒计时）后重新对齐焦点；面板本来就是 key 时保留焦点环
        func resetKeyboardFocus() {
            let buttons = activeButtons
            focusedButton = window?.firstResponder === self ? buttons.first : nil
            needsDisplay = true
        }

        private func handleKeyboard(_ command: RecordingControlKeyboard.Command) {
            let buttons = activeButtons
            switch command {
            case .next, .previous:
                focusedButton = RecordingControlKeyboard.nextFocus(current: focusedButton,
                                                                   buttons: buttons,
                                                                   forward: command == .next)
            case .activate:
                if let focusedButton {
                    perform(focusedButton)
                } else {
                    focusedButton = buttons.first
                }
            case .cancel:
                perform(.cancel)
            }
        }

        override func keyDown(with event: NSEvent) {
            if let command = RecordingControlKeyboard.command(keyCode: event.keyCode,
                                                               shift: event.modifierFlags.contains(.shift)) {
                handleKeyboard(command)
                return
            }
            super.keyDown(with: event)
        }

        override func cancelOperation(_ sender: Any?) {
            perform(.cancel)
        }

        /// 悬停位置（鼠标不动不重绘；进出/移动时更新高亮）
        private var hoveredPoint: CGPoint?
        private var hoverTrackingArea: NSTrackingArea?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refreshToolTips()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            refreshToolTips()
        }

        /// 每个按钮都挂上文字说明（悬停一两秒出现），不懂某个胶囊是干嘛的不用猜。
        /// 没摄像头时置灰的「镜头」也照样挂上（悬停能看到「未检测到摄像头」的原因）。
        func refreshToolTips() {
            removeAllToolTips()
            for button in RecordingControlKeyboard.activeButtons(for: phase, cameraEnabled: true) {
                if let rect = rect(for: button) {
                    addToolTip(rect, owner: self, userData: nil)
                }
            }
        }

        private func buttonHelp(_ button: RecordButton) -> String {
            switch button {
            case .start:
                return L10n.t("开始录制（回车也能开始）", "Start recording (Return also starts)")
            case .stop:
                return L10n.t("停止录制并保存", "Stop recording and save")
            case .cancel:
                return L10n.t("取消录制（Esc）", "Cancel recording (Esc)")
            case .frameRate:
                return L10n.t("帧率：每秒录多少帧（10 / 15 / 24 / 30 / 60）",
                              "Frame rate: frames per second (10 / 15 / 24 / 30 / 60)")
            case .quality:
                return L10n.t("清晰度：原画保持原分辨率，高清限 1080p，标清限 720p",
                              "Quality: Original keeps native resolution, HD caps at 1080p, SD at 720p")
            case .countdown:
                return L10n.t("倒计时：点开始后先倒数几秒再真正开录", "Countdown: wait a few seconds before recording starts")
            case .sound:
                return L10n.t("声音：是否录电脑正在播放的声音（开着带 ✓）",
                              "Sound: record the computer's audio (✓ when on)")
            case .microphone:
                return L10n.t("麦克风：是否录你的说话声（开着带 ✓）",
                              "Microphone: record your voice (✓ when on)")
            case .cursor:
                return L10n.t("光标：是否把鼠标指针录进视频（开着带 ✓）",
                              "Cursor: include the mouse pointer in the video (✓ when on)")
            case .liveAnnotation:
                return L10n.t("标注：录制时在录屏区旁显示工具栏，可边录边画箭头 / 方框等",
                              "Draw: show an annotation toolbar while recording (arrows, boxes, pen)")
            case .keystrokes:
                return L10n.t("按键：把键盘按键显示在画面底部（需输入监控权限）",
                              "Keys: show pressed keys at the bottom of the video (needs Input Monitoring)")
            case .camera:
                guard cameraOption.isEnabled else {
                    return AccessibilityLabels.recordingCameraUnavailableHelp()
                }
                return L10n.t("镜头：右下角叠加摄像头画中画（需摄像头权限）",
                              "Cam: overlay the camera picture-in-picture in the corner (needs Camera access)")
            }
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
                  point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
            guard let button = button(at: point) else { return "" }
            return buttonHelp(button)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
        }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if hoveredPoint != point {
                hoveredPoint = point
                needsDisplay = true
            }
        }

        override func mouseExited(with event: NSEvent) {
            if hoveredPoint != nil {
                hoveredPoint = nil
                needsDisplay = true
            }
        }

        private func isHovered(_ rect: CGRect) -> Bool {
            guard let hoveredPoint else { return false }
            return rect.contains(hoveredPoint)
        }

        // MARK: - 几何（与无障碍元素共用 RecordingControlLayout 这一份，绘制 / 命中 / AX 不会对不上）

        // 就绪态：宽 572 → [开始录制 122][帧率 62][清晰度 64][倒计时 64][声音 58][麦克风 58][光标 54][✕ 32]，间距 6，左右边距 8
        private var startRect: CGRect { RecordingControlLayout.startRect(in: bounds.size) }
        private var frameRateRect: CGRect { RecordingControlLayout.frameRateRect(in: bounds.size) }
        private var qualityRect: CGRect { RecordingControlLayout.qualityRect(in: bounds.size) }
        private var countdownRect: CGRect { RecordingControlLayout.countdownRect(in: bounds.size) }
        private var soundRect: CGRect { RecordingControlLayout.soundRect(in: bounds.size) }
        private var microphoneRect: CGRect { RecordingControlLayout.microphoneRect(in: bounds.size) }
        private var cursorRect: CGRect { RecordingControlLayout.cursorRect(in: bounds.size) }
        private var liveAnnotationRect: CGRect { RecordingControlLayout.liveAnnotationRect(in: bounds.size) }
        private var keystrokesRect: CGRect { RecordingControlLayout.keystrokesRect(in: bounds.size) }
        private var cameraRect: CGRect { RecordingControlLayout.cameraRect(in: bounds.size) }
        private var cancelRect: CGRect { RecordingControlLayout.cancelRect(in: bounds.size) }
        // 录制态：宽 176 → [计时][停止 60]
        private var stopRect: CGRect { RecordingControlLayout.stopRect(in: bounds.size) }

        // MARK: - 无障碍（VoiceOver）

        /// 当前状态映射到 Domain（无障碍元素清单用）
        var phase: RecordingControlPhase {
            switch mode {
            case .ready: return .ready
            case .countdown: return .countdown
            case .recording: return .recording
            }
        }

        override func isAccessibilityElement() -> Bool { false }

        override func accessibilityRole() -> NSAccessibility.Role? { .group }

        override func accessibilityLabel() -> String? { AccessibilityLabels.recordingGroup() }

        override func accessibilityHelp() -> String? { AccessibilityLabels.recordingGroupHelp() }

        override func accessibilityChildren() -> [Any]? {
            let items = AccessibilityItems.recordingItems(phase: phase,
                                                          size: bounds.size,
                                                          options: options,
                                                          elapsedText: elapsedText,
                                                          cameraAvailable: cameraOption.isEnabled)
            return AccessibilityElementFactory.make(items, in: self) { [weak self] action, _ in
                guard case .recording(let button) = action else { return }
                self?.perform(button)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            // 底板：统一面板外观（按 Increase Contrast / Reduce Transparency 自动调底色 / 边框）
            PanelStyle.fillPanel(in: bounds)

            switch mode {
            case .ready:
                drawReady()
            case .countdown:
                drawCountdown()
            case .recording:
                drawRecording()
            }

            // 键盘焦点环：只有本视图是第一响应者时显示（鼠标点击 / Tab 进来都能看到）
            if window?.firstResponder === self, let focusedButton,
               let rect = rect(for: focusedButton) {
                drawAccessibilityFocusRing(in: rect, cornerRadius: 6, palette: palette)
            }
        }

        private var palette: PanelStyle.Palette { PanelStyle.currentPalette }

        /// 每个按钮在视图坐标里的矩形（焦点环 / 命中共用）
        private func rect(for button: RecordButton) -> CGRect? {
            switch button {
            case .start: return startRect
            case .frameRate: return frameRateRect
            case .quality: return qualityRect
            case .countdown: return countdownRect
            case .sound: return soundRect
            case .microphone: return microphoneRect
            case .cursor: return cursorRect
            case .liveAnnotation: return liveAnnotationRect
            case .keystrokes: return keystrokesRect
            case .camera: return cameraRect
            case .cancel: return cancelRect
            case .stop: return stopRect
            }
        }

        /// 小胶囊底色：开启 / 常态 / 悬停 / 禁用都走统一调色板
        private func pillFill(hovered: Bool, enabled: Bool = true) -> NSColor {
            let palette = self.palette
            if !enabled { return palette.disabledFillColor }
            return hovered ? palette.buttonHoverFillColor : palette.buttonFillColor
        }

        private func drawCountdown() {
            let palette = self.palette
            drawText(elapsedText,
                     in: CGRect(x: 12, y: 0, width: 118, height: bounds.height),
                     color: palette.textPrimary, size: 12, weight: .medium, align: .left)
            let cancel = NSBezierPath(roundedRect: cancelRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(cancelRect)).setFill()
            cancel.fill()
            drawText("✕", in: cancelRect, color: palette.textPrimary, size: 12, weight: .medium)
        }

        private func drawReady() {
            let palette = self.palette
            // [● 开始录制]
            let button = NSBezierPath(roundedRect: startRect, xRadius: 6, yRadius: 6)
            if isHovered(startRect) {
                NSColor(srgbRed: 0.98, green: 0.33, blue: 0.28, alpha: 1).setFill()
            } else {
                NSColor(srgbRed: 0.90, green: 0.26, blue: 0.22, alpha: 1).setFill()
            }
            button.fill()
            if palette.options.increaseContrast {
                NSColor.white.setStroke()
                button.lineWidth = 1.5
                button.stroke()
            }
            let dot = NSBezierPath(ovalIn: CGRect(x: startRect.minX + 9, y: startRect.midY - 4, width: 8, height: 8))
            // 红底按钮上的圆点 / 文字固定白色（深浅主题都在红底上读得清）
            NSColor.white.setFill()
            dot.fill()
            drawText(L10n.t("开始录制", "Start Recording"),
                     in: CGRect(x: startRect.minX + 24, y: startRect.minY, width: startRect.width - 28, height: startRect.height),
                     color: NSColor.white, size: 13, weight: .medium, align: .left)

            // [15 fps ▾]
            let fpsPill = NSBezierPath(roundedRect: frameRateRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(frameRateRect)).setFill()
            fpsPill.fill()
            drawText("\(options.normalizedFrameRate) fps ▾", in: frameRateRect,
                     color: palette.textPrimary, size: 12, weight: .medium)

            // [原画 ▾]
            let qualityPill = NSBezierPath(roundedRect: qualityRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(qualityRect)).setFill()
            qualityPill.fill()
            drawText("\(options.quality.shortDisplayName) ▾", in: qualityRect,
                     color: palette.textPrimary, size: 12, weight: .medium)

            // [3 秒 ▾ / 不定时 ▾]
            let countdownPill = NSBezierPath(roundedRect: countdownRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(countdownRect)).setFill()
            countdownPill.fill()
            let countdownTitle = options.countdownSeconds == 0
                ? L10n.t("不定时 ▾", "Off ▾")
                : L10n.t("%@ 秒 ▾", "%@s ▾", String(describing: (options.countdownSeconds)))
            drawText(countdownTitle, in: countdownRect,
                     color: palette.textPrimary, size: 12, weight: .medium)

            // [✓ 声音 / 声音]（系统声音开关：开着带勾亮白，关着也看得清，用次要白）
            let soundPill = NSBezierPath(roundedRect: soundRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(soundRect)).setFill()
            soundPill.fill()
            drawText(options.capturesSystemAudio ? L10n.t("✓ 声音", "✓ Sound") : L10n.t("声音", "Sound"),
                     in: soundRect,
                     color: options.capturesSystemAudio ? palette.textPrimary : palette.textSecondary,
                     size: 12, weight: .medium)

            // [✓ 麦克风 / 麦克风]（麦克风旁白开关：开着带勾亮白，关着用次要白）
            let microphonePill = NSBezierPath(roundedRect: microphoneRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(microphoneRect)).setFill()
            microphonePill.fill()
            drawText(options.capturesMicrophone ? L10n.t("✓ 麦克风", "✓ Mic") : L10n.t("麦克风", "Mic"),
                     in: microphoneRect,
                     color: options.capturesMicrophone ? palette.textPrimary : palette.textSecondary,
                     size: 12, weight: .medium)

            // [✓ 光标]（开着带勾亮白，关着用次要白）
            let cursorPill = NSBezierPath(roundedRect: cursorRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(cursorRect)).setFill()
            cursorPill.fill()
            drawText(options.showsCursor ? L10n.t("✓ 光标", "✓ Cursor") : L10n.t("光标", "Cursor"), in: cursorRect,
                     color: options.showsCursor ? palette.textPrimary : palette.textSecondary,
                     size: 12, weight: .medium)

            // [✓ 标注 / 标注]（录制中实时标注工具条开关）
            drawTogglePill(options.liveAnnotation, rect: liveAnnotationRect,
                           on: L10n.t("✓ 标注", "✓ Draw"), off: L10n.t("标注", "Draw"))

            // [✓ 按键 / 按键]（键盘按键显示开关）
            drawTogglePill(options.displaysKeystrokes, rect: keystrokesRect,
                           on: L10n.t("✓ 按键", "✓ Keys"), off: L10n.t("按键", "Keys"))

            // [✓ 镜头 / 镜头]（摄像头画中画开关；没检测到摄像头时置灰显示为关，悬停提示原因）
            let camera = cameraOption
            drawTogglePill(camera.isOn, rect: cameraRect,
                           on: L10n.t("✓ 镜头", "✓ Cam"), off: L10n.t("镜头", "Cam"),
                           isEnabled: camera.isEnabled)

            // [✕]
            let cancel = NSBezierPath(roundedRect: cancelRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(cancelRect)).setFill()
            cancel.fill()
            drawText("✕", in: cancelRect, color: palette.textPrimary, size: 12, weight: .medium)
        }

        /// 画一个开关胶囊（开 / 关标签由调用方给）；关着时也是可点的按钮，用次要白保证看得清。
        /// `isEnabled == false`（如没检测到摄像头的「镜头」）→ 禁用底色 + 禁用文字色、不响应悬停高亮。
        private func drawTogglePill(_ isOn: Bool, rect: CGRect, on: String, off: String, isEnabled: Bool = true) {
            let palette = self.palette
            let pill = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(rect) && isEnabled, enabled: isEnabled).setFill()
            pill.fill()
            let color: NSColor
            if !isEnabled {
                color = palette.textDisabled
            } else {
                color = isOn ? palette.textPrimary : palette.textSecondary
            }
            drawText(isOn ? on : off, in: rect, color: color, size: 12, weight: .medium)
        }

        private func drawRecording() {
            let palette = self.palette
            // 红点
            let dot = NSBezierPath(ovalIn: CGRect(x: 12, y: bounds.midY - 5, width: 10, height: 10))
            NSColor(srgbRed: 0.95, green: 0.23, blue: 0.19, alpha: 1).setFill()
            dot.fill()
            // 计时
            drawText(elapsedText,
                     in: CGRect(x: 28, y: 0, width: 74, height: bounds.height),
                     color: palette.textPrimary, size: 13, weight: .semibold, align: .left, monospaced: true)
            // [■ 停止]
            let stop = NSBezierPath(roundedRect: stopRect, xRadius: 6, yRadius: 6)
            pillFill(hovered: isHovered(stopRect)).setFill()
            stop.fill()
            let square = NSBezierPath(rect: CGRect(x: stopRect.minX + 9, y: stopRect.midY - 4.5, width: 9, height: 9))
            palette.textPrimary.setFill()
            square.fill()
            drawText(L10n.t("停止", "Stop"),
                     in: CGRect(x: stopRect.minX + 24, y: stopRect.minY, width: stopRect.width - 26, height: stopRect.height),
                     color: palette.textPrimary, size: 12, weight: .medium, align: .left)
        }

        private func drawText(_ string: String, in rect: CGRect, color: NSColor, size: CGFloat,
                              weight: NSFont.Weight = .regular, align: NSTextAlignment = .center,
                              monospaced: Bool = false) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = align
            let font = monospaced
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
            let text = NSAttributedString(string: string, attributes: attributes)
            let height = text.size().height
            text.draw(in: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height))
        }

        private func button(at point: CGPoint) -> RecordButton? {
            switch mode {
            case .ready:
                if startRect.contains(point) { return .start }
                if frameRateRect.contains(point) { return .frameRate }
                if qualityRect.contains(point) { return .quality }
                if countdownRect.contains(point) { return .countdown }
                if soundRect.contains(point) { return .sound }
                if microphoneRect.contains(point) { return .microphone }
                if cursorRect.contains(point) { return .cursor }
                if liveAnnotationRect.contains(point) { return .liveAnnotation }
                if keystrokesRect.contains(point) { return .keystrokes }
                if cameraRect.contains(point) { return .camera }
                if cancelRect.contains(point) { return .cancel }
            case .countdown:
                if cancelRect.contains(point) { return .cancel }
            case .recording:
                if stopRect.contains(point) { return .stop }
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let target = button(at: point) else { return }
            // 置灰的按钮（没摄像头时的镜头）点不动：不接焦点、不触发
            guard isButtonEnabled(target) else { return }
            // 点一下同时接键盘焦点：后面可以用方向键 / Tab / 空格继续操作
            window?.makeKey()
            window?.makeFirstResponder(self)
            focusedButton = target
            perform(target)
        }

        /// 按钮 / 开关动作（鼠标点击与 VoiceOver 按下走同一份）
        func perform(_ button: RecordButton) {
            switch mode {
            case .ready:
                switch button {
                case .start:
                    onStart?()
                case .frameRate:
                    showFrameRateMenu(from: frameRateRect)
                case .quality:
                    showQualityMenu(from: qualityRect)
                case .countdown:
                    showCountdownMenu(from: countdownRect)
                case .sound:
                    options.capturesSystemAudio.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .microphone:
                    options.capturesMicrophone.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .cursor:
                    options.showsCursor.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .liveAnnotation:
                    options.liveAnnotation.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .keystrokes:
                    options.displaysKeystrokes.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .camera:
                    // 没检测到摄像头：开关置灰，点了也不改偏好 / 不发选项变化（偏好留到下次有摄像头恢复）
                    guard cameraOption.isEnabled else { return }
                    options.showsCamera.toggle()
                    onOptionsChange?(options)
                    needsDisplay = true
                    postAccessibilityLayoutChanged()
                case .cancel:
                    onCancel?()
                case .stop:
                    break     // 就绪态没有停止
                }
            case .countdown:
                if button == .cancel { onCancel?() }
            case .recording:
                if button == .stop { onStop?() }
            }
        }

        /// 帧率下拉：10 / 15 / 24 / 30 / 60 fps（当前档打勾）
        private func showFrameRateMenu(from rect: CGRect) {
            let menu = NSMenu()
            for rate in RecordingOptionsStore.selectableFrameRates {
                let item = NSMenuItem(title: "\(rate) fps",
                                      action: #selector(pickFrameRateFromMenu(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = rate
                item.state = rate == options.normalizedFrameRate ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 4), in: self)
        }

        @objc private func pickFrameRateFromMenu(_ sender: NSMenuItem) {
            guard let rate = sender.representedObject as? Int else { return }
            options.frameRate = rate
            onOptionsChange?(options)
            needsDisplay = true
            postAccessibilityLayoutChanged()   // 标签里的帧率变了
        }

        /// 清晰度下拉：原画 / 高清 1080p / 标清 720p（当前档打勾）
        private func showQualityMenu(from rect: CGRect) {
            let menu = NSMenu()
            for quality in RecordingQuality.allCases {
                let item = NSMenuItem(title: quality.displayName,
                                      action: #selector(pickQualityFromMenu(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = quality.rawValue
                item.state = quality == options.quality ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 4), in: self)
        }

        @objc private func pickQualityFromMenu(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String,
                  let quality = RecordingQuality(rawValue: raw) else { return }
            options.quality = quality
            onOptionsChange?(options)
            needsDisplay = true
            postAccessibilityLayoutChanged()   // 标签里的清晰度变了
        }

        /// 倒计时下拉：不定时 / 3 秒 / 5 秒（当前档打勾）
        private func showCountdownMenu(from rect: CGRect) {
            let menu = NSMenu()
            for seconds in RecordingOptionsStore.selectableCountdowns {
                let item = NSMenuItem(title: seconds == 0 ? L10n.t("不定时", "Off") : L10n.t("%@ 秒", "%@s", String(describing: (seconds))),
                                      action: #selector(pickCountdownFromMenu(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = seconds
                item.state = seconds == options.countdownSeconds ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 4), in: self)
        }

        @objc private func pickCountdownFromMenu(_ sender: NSMenuItem) {
            guard let seconds = sender.representedObject as? Int else { return }
            options.countdownSeconds = seconds
            onOptionsChange?(options)
            needsDisplay = true
            postAccessibilityLayoutChanged()   // 标签里的倒计时变了
        }
    }
}

/// 录制控制条面板：无边框非激活，但允许成为 key window（不激活 App），
/// 这样点一下 / Tab 进来后键盘方向键、空格、Esc 都能用。
private final class RecordingControlPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect, contentView: NSView) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        FloatingPanel.configure(self)
        self.contentView = contentView
    }
}
