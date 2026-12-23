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

    private let panel: NSPanel
    private let controlView: ControlView
    private var timer: Timer?
    private var startedAt: Date?

    init() {
        controlView = ControlView(frame: NSRect(origin: .zero, size: Self.readySize))
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.readySize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = controlView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // 选区遮罩是 screenSaver 层级 → 控制条比它再高一档，选区时也能点
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true

        controlView.onStart = { [weak self] in self?.onStart?() }
        controlView.onStop = { [weak self] in self?.onStop?() }
        controlView.onCancel = { [weak self] in self?.onCancel?() }
    }

    /// 就绪态：贴在选区下方 8pt（放不下放上方），水平对齐选区并夹在屏幕可见范围内；
    /// `options` 是这次触发时要展示的帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标设置（改了会回调 `onOptionsChange`）
    func showReady(near screenRect: CGRect, in screen: NSScreen, options: RecordingOptions,
                   onOptionsChange: @escaping (RecordingOptions) -> Void) {
        stopTimer()
        controlView.mode = .ready
        controlView.options = options
        controlView.onOptionsChange = onOptionsChange
        controlView.elapsedText = ""
        controlView.needsDisplay = true
        resize(to: Self.readySize)
        place(near: screenRect, in: screen)
        panel.orderFrontRegardless()
        controlView.postAccessibilityLayoutChanged()
    }

    /// 倒计时：显示「N 秒后开始录制」+ ✕ 取消（点开始后先倒数再真正开录）
    func showCountdown(seconds: Int) {
        stopTimer()
        controlView.mode = .countdown
        controlView.elapsedText = L10n.t("\(seconds) 秒后开始录制", "Starting in \(seconds)s")
        controlView.needsDisplay = true
        resize(to: Self.recordingSize)   // 倒计时/录制态都是窄条，✕ / 停止 贴右
        panel.orderFrontRegardless()
        controlView.postAccessibilityLayoutChanged()
    }

    func updateCountdown(seconds: Int) {
        guard controlView.mode == .countdown else { return }
        controlView.elapsedText = L10n.t("\(seconds) 秒后开始录制", "Starting in \(seconds)s")
        controlView.needsDisplay = true
    }

    /// 录制中：红点 + 计时 + 停止
    func showRecording(startedAt: Date) {
        self.startedAt = startedAt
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
        panel.orderOut(nil)
        panel.close()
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

    private func place(near screenRect: CGRect, in screen: NSScreen) {
        let size = panel.frame.size
        let visible = screen.visibleFrame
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

    private final class ControlView: NSView {
        var mode: Mode = .ready
        var elapsedText: String = ""
        /// 当前选中的帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标（就绪态展示并可点选）
        var options = RecordingOptions()
        var onOptionsChange: ((RecordingOptions) -> Void)?
        var onStart: (() -> Void)?
        var onStop: (() -> Void)?
        var onCancel: (() -> Void)?

        /// 上一项选项在「就绪态」点开/切换后回调（由面板存进 UserDefaults）
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// 悬停位置（鼠标不动不重绘；进出/移动时更新高亮）
        private var hoveredPoint: CGPoint?
        private var hoverTrackingArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
            let area = NSTrackingArea(rect: .zero,
                                      options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverTrackingArea = area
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

        override func accessibilityChildren() -> [Any]? {
            let items = AccessibilityItems.recordingItems(phase: phase,
                                                          size: bounds.size,
                                                          options: options,
                                                          elapsedText: elapsedText)
            return AccessibilityElementFactory.make(items, in: self) { [weak self] action, _ in
                guard case .recording(let button) = action else { return }
                self?.perform(button)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            // 底板：统一面板外观（圆角 10 / 底 white 0.11 @ 0.94 / 边 white 0.18）
            PanelStyle.fillPanel(in: bounds)

            switch mode {
            case .ready:
                drawReady()
            case .countdown:
                drawCountdown()
            case .recording:
                drawRecording()
            }
        }

        private func drawCountdown() {
            drawText(elapsedText,
                     in: CGRect(x: 12, y: 0, width: 118, height: bounds.height),
                     color: .white, size: 12, weight: .medium, align: .left)
            let cancel = NSBezierPath(roundedRect: cancelRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(cancelRect) ? 0.26 : 0.14).setFill()
            cancel.fill()
            drawText("✕", in: cancelRect, color: NSColor(calibratedWhite: 1, alpha: 0.9), size: 12, weight: .medium)
        }

        private func drawReady() {
            // [● 开始录制]
            let button = NSBezierPath(roundedRect: startRect, xRadius: 6, yRadius: 6)
            if isHovered(startRect) {
                NSColor(srgbRed: 0.98, green: 0.33, blue: 0.28, alpha: 1).setFill()
            } else {
                NSColor(srgbRed: 0.90, green: 0.26, blue: 0.22, alpha: 1).setFill()
            }
            button.fill()
            let dot = NSBezierPath(ovalIn: CGRect(x: startRect.minX + 9, y: startRect.midY - 4, width: 8, height: 8))
            NSColor.white.setFill()
            dot.fill()
            drawText(L10n.t("开始录制", "Start Recording"),
                     in: CGRect(x: startRect.minX + 24, y: startRect.minY, width: startRect.width - 28, height: startRect.height),
                     color: .white, size: 12, weight: .medium, align: .left)

            // [15 fps ▾]
            let fpsPill = NSBezierPath(roundedRect: frameRateRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(frameRateRect) ? 0.26 : 0.14).setFill()
            fpsPill.fill()
            drawText("\(options.normalizedFrameRate) fps ▾", in: frameRateRect,
                     color: NSColor(calibratedWhite: 1, alpha: 0.92), size: 11, weight: .medium)

            // [原画 ▾]
            let qualityPill = NSBezierPath(roundedRect: qualityRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(qualityRect) ? 0.26 : 0.14).setFill()
            qualityPill.fill()
            drawText("\(options.quality.shortDisplayName) ▾", in: qualityRect,
                     color: NSColor(calibratedWhite: 1, alpha: 0.92), size: 11, weight: .medium)

            // [3 秒 ▾ / 不定时 ▾]
            let countdownPill = NSBezierPath(roundedRect: countdownRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(countdownRect) ? 0.26 : 0.14).setFill()
            countdownPill.fill()
            let countdownTitle = options.countdownSeconds == 0
                ? L10n.t("不定时 ▾", "Off ▾")
                : L10n.t("\(options.countdownSeconds) 秒 ▾", "\(options.countdownSeconds)s ▾")
            drawText(countdownTitle, in: countdownRect,
                     color: NSColor(calibratedWhite: 1, alpha: 0.92), size: 11, weight: .medium)

            // [✓ 声音 / 声音]（系统声音开关：关掉时暗一点，不带勾）
            let soundPill = NSBezierPath(roundedRect: soundRect, xRadius: 6, yRadius: 6)
            let soundAlpha: CGFloat = options.capturesSystemAudio
                ? (isHovered(soundRect) ? 0.26 : 0.18)
                : (isHovered(soundRect) ? 0.14 : 0.06)
            NSColor(calibratedWhite: 1, alpha: soundAlpha).setFill()
            soundPill.fill()
            drawText(options.capturesSystemAudio ? L10n.t("✓ 声音", "✓ Sound") : L10n.t("声音", "Sound"),
                     in: soundRect,
                     color: options.capturesSystemAudio ? .white : NSColor(calibratedWhite: 1, alpha: 0.4),
                     size: 11, weight: .medium)

            // [✓ 麦克风 / 麦克风]（麦克风旁白开关：关掉时暗一点，不带勾）
            let microphonePill = NSBezierPath(roundedRect: microphoneRect, xRadius: 6, yRadius: 6)
            let micAlpha: CGFloat = options.capturesMicrophone
                ? (isHovered(microphoneRect) ? 0.26 : 0.18)
                : (isHovered(microphoneRect) ? 0.14 : 0.06)
            NSColor(calibratedWhite: 1, alpha: micAlpha).setFill()
            microphonePill.fill()
            drawText(options.capturesMicrophone ? L10n.t("✓ 麦克风", "✓ Mic") : L10n.t("麦克风", "Mic"),
                     in: microphoneRect,
                     color: options.capturesMicrophone ? .white : NSColor(calibratedWhite: 1, alpha: 0.4),
                     size: 11, weight: .medium)

            // [✓ 光标]（关掉时暗一点，不带勾）
            let cursorPill = NSBezierPath(roundedRect: cursorRect, xRadius: 6, yRadius: 6)
            let cursorAlpha: CGFloat = options.showsCursor
                ? (isHovered(cursorRect) ? 0.26 : 0.18)
                : (isHovered(cursorRect) ? 0.14 : 0.06)
            NSColor(calibratedWhite: 1, alpha: cursorAlpha).setFill()
            cursorPill.fill()
            drawText(options.showsCursor ? L10n.t("✓ 光标", "✓ Cursor") : L10n.t("光标", "Cursor"), in: cursorRect,
                     color: options.showsCursor ? .white : NSColor(calibratedWhite: 1, alpha: 0.4),
                     size: 11, weight: .medium)

            // [✕]
            let cancel = NSBezierPath(roundedRect: cancelRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(cancelRect) ? 0.26 : 0.14).setFill()
            cancel.fill()
            drawText("✕", in: cancelRect, color: NSColor(calibratedWhite: 1, alpha: 0.9), size: 12, weight: .medium)
        }

        private func drawRecording() {
            // 红点
            let dot = NSBezierPath(ovalIn: CGRect(x: 12, y: bounds.midY - 5, width: 10, height: 10))
            NSColor(srgbRed: 0.95, green: 0.23, blue: 0.19, alpha: 1).setFill()
            dot.fill()
            // 计时
            drawText(elapsedText,
                     in: CGRect(x: 28, y: 0, width: 74, height: bounds.height),
                     color: .white, size: 13, weight: .semibold, align: .left, monospaced: true)
            // [■ 停止]
            let stop = NSBezierPath(roundedRect: stopRect, xRadius: 6, yRadius: 6)
            NSColor(calibratedWhite: 1, alpha: isHovered(stopRect) ? 0.28 : 0.16).setFill()
            stop.fill()
            let square = NSBezierPath(rect: CGRect(x: stopRect.minX + 9, y: stopRect.midY - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            square.fill()
            drawText(L10n.t("停止", "Stop"),
                     in: CGRect(x: stopRect.minX + 24, y: stopRect.minY, width: stopRect.width - 26, height: stopRect.height),
                     color: .white, size: 12, weight: .medium, align: .left)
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

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            switch mode {
            case .ready:
                if startRect.contains(point) {
                    perform(.start)
                } else if frameRateRect.contains(point) {
                    perform(.frameRate)
                } else if qualityRect.contains(point) {
                    perform(.quality)
                } else if countdownRect.contains(point) {
                    perform(.countdown)
                } else if soundRect.contains(point) {
                    perform(.sound)
                } else if microphoneRect.contains(point) {
                    perform(.microphone)
                } else if cursorRect.contains(point) {
                    perform(.cursor)
                } else if cancelRect.contains(point) {
                    perform(.cancel)
                }
            case .countdown:
                if cancelRect.contains(point) {
                    perform(.cancel)
                }
            case .recording:
                if stopRect.contains(point) {
                    perform(.stop)
                }
            }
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
                let item = NSMenuItem(title: seconds == 0 ? L10n.t("不定时", "Off") : L10n.t("\(seconds) 秒", "\(seconds)s"),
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
