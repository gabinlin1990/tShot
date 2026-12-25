import AVFoundation
import Cocoa
import UniformTypeIdentifiers
import os

let recordingFlowLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Recording")

/// 选区录屏流程编排：
/// 入口（录制快捷键 / 菜单）→ 屏幕录制权限检查 → 冻结整屏 + 遮罩选区（SelectionView 录制选区模式，复用截图那套选区交互）
/// → 选区旁控制条（● 开始录制 / 回车）→ 麦克风权限（仅开了麦克风开关时检查，拒绝则剔除麦克风继续）
/// → ScreenRecorder.live() 录选区 → ■ 停止 → 录后预览 → 保存面板写 mp4。
/// 录制中控制条不常驻：停止 / 暂停 / 继续都在状态栏（见 RecordingStatusItemController）。
///
/// 分文件：`RecordingFlowController+Preview.swift`（录后预览 / 保存面板）、
/// `RecordingFlowController+Alerts.swift`（权限与失败提示）。
final class RecordingFlowController {
    private var maskWindows: [MaskWindow] = []
    private var isPreparing = false
    var panel: RecordingControlPanel?
    private var framePanel: RecordingFramePanel?
    /// 录制中的点击光圈（点击穿透、不录进视频）
    private var clickHighlight: ClickHighlightController?
    /// 录制中叠加层状态（实时标注 / 键盘按键 / 摄像头画中画），录制器与界面共用
    private var overlay: RecordingOverlayState?
    /// 实时标注工具条 + 画布
    private var annotationController: RecordingAnnotationController?
    /// 键盘按键监听
    private var keystrokeMonitor: RecordingKeystrokeMonitor?
    /// 输入音量表
    private var audioMeter: RecordingAudioMeterController?
    /// 录后预览小窗
    var previewController: RecordingPreviewWindowController?
    private var recorder: ScreenRecorder?
    private var pendingRegion: RecordingRegion?
    private var recordingURL: URL?
    /// 本次录屏开始时固定的输出偏好（格式 / 采样率 / 保存行为 / 目录），录制期间改设置不影响本次
    private var activeOutputPreferences: RecordingOutputPreferences?
    private var countdownTask: Task<Void, Never>?
    private var isFinishing = false
    /// 正在等麦克风权限结果（.notDetermined 的异步 requestAccess）：期间忽略重复点「开始录制」
    private var isResolvingMicrophone = false
    /// 正在等摄像头权限结果（同上）
    private var isResolvingCamera = false

    /// 录制开始 / 结束（停止、出错、取消）时回调：AppDelegate 用来把停止按钮放到状态栏
    var onRecordingDidStart: ((Date) -> Void)?
    var onRecordingDidEnd: (() -> Void)?
    /// 暂停 / 继续时回调：AppDelegate 用来更新状态栏（冻结计时、文案「已暂停」）
    var onRecordingPauseDidChange: ((Bool) -> Void)?

    /// 当前是否暂停
    var isRecordingPaused: Bool { recorder?.isPaused ?? false }

    /// 是否正在选区 / 录制 / 收尾 / 等麦克风权限 / 看录后预览（供截图入口互斥）
    var isBusy: Bool {
        maskWindows.contains { $0.isVisible } || isPreparing || isResolvingMicrophone || isResolvingCamera
            || recorder != nil || panel != nil || framePanel != nil || previewController != nil
    }

    /// 开始一次选区录屏（录制快捷键 / 菜单都走这里）；已有流程在进行时忽略
    func start() {
        maskWindows.removeAll { !$0.isVisible }
        guard maskWindows.isEmpty, !isPreparing, recorder == nil, panel == nil, !isFinishing else { return }

        guard ScreenPermission.isGranted else {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            // 系统授权弹窗只弹一次：用户拒绝过就不再调 request（否则 macOS 15+ 每次按热键都重弹），只给自家提示
            if ScreenPermission.shouldRequest {
                ScreenPermission.request()
            }
            showPermissionAlert()
            return
        }
        ScreenPermission.noteGranted()

        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 先把每块屏截成冻结画面（铺遮罩前，用户看到的原始画面）：
                // 共享可共享内容只列一次、各屏并发抓，每屏立刻生成原始分辨率快照
                let frozen = try await ScreenCapturer.captureFrozenScreens()
                self.presentMask(frozen: frozen)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 用冻结快照铺遮罩，SelectionView 进入「录制选区」模式（不画标注、没有工具栏）
    private func presentMask(frozen: [(screen: NSScreen, snapshot: ScreenSnapshot)]) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        for (index, item) in frozen.enumerated() {
            let window = MaskWindow(screen: item.screen, snapshot: item.snapshot)
            guard let view = window.contentView as? SelectionView else { continue }
            view.isRecordingPicker = true
            // isRecordingPicker 会影响候选窗口是否含自家窗口；属性改完后重抓一次（录屏选区排除自家）
            view.refreshWindowCandidates()

            view.onCancel = { [weak self] in
                self?.cancelAll()
            }
            view.onConfirm = { [weak self, weak view, weak window] viewRect, _, _ in
                guard let self, let view, let window else { return }
                let screenRect = Self.screenRect(for: viewRect, view: view, window: window)
                self.updatePendingRegion(screenRect: screenRect, screen: item.screen)
                self.startRecording()
            }
            view.onRecordingSelectionChanged = { [weak self, weak view, weak window] viewRect in
                guard let self, let view, let window else { return }
                let screenRect = Self.screenRect(for: viewRect, view: view, window: window)
                self.updatePendingRegion(screenRect: screenRect, screen: item.screen)
            }

            if index == 0 {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
            } else {
                window.orderFrontRegardless()
            }
            maskWindows.append(window)
        }
        MaskEscapeMonitor.shared.start { [weak self] in
            self?.cancelAll()
        }
    }

    /// 视图坐标 → 全局屏幕坐标（Cocoa，左下原点）
    private static func screenRect(for viewRect: CGRect, view: SelectionView, window: NSWindow) -> CGRect {
        window.convertToScreen(view.convert(viewRect, to: nil))
    }

    /// 选区变了：记下录制区域；首次出现选区时弹出控制条（就绪态）
    private func updatePendingRegion(screenRect: CGRect, screen: NSScreen) {
        guard let displayID = screen.displayID else { return }
        let region = RecordingRegion(
            displayID: displayID,
            selection: screenRect,
            screenFrame: screen.frame,
            scale: screen.backingScaleFactor
        )
        guard RecordingGeometry.isValid(region: region) else { return }
        pendingRegion = region

        let control = controlPanel()
        if recorder == nil {
            // 每次触发都在控制条上现选帧率 / 光标（默认读上次的选择）
            control.showReady(near: screenRect, in: screen, options: RecordingOptionsStore.load()) { options in
                RecordingOptionsStore.save(options)
            }
        }
    }

    private func controlPanel() -> RecordingControlPanel {
        if let panel { return panel }
        let control = RecordingControlPanel()
        control.onStart = { [weak self] in self?.startRecording() }
        control.onStop = { [weak self] in self?.requestStopWithConfirmation() }
        control.onCancel = { [weak self] in
            if self?.recorder != nil {
                self?.stopRecording()
            } else {
                self?.cancelAll()
            }
        }
        panel = control
        return control
    }

    /// 开始录制当前选区：关掉遮罩 → 麦克风权限决策（仅开了麦克风开关时）
    /// → 有倒计时先倒数（红框常驻、控制条逐秒显示），否则直接开录
    private func startRecording() {
        guard pendingRegion != nil, recorder == nil, !isFinishing,
              !isResolvingMicrophone, !isResolvingCamera else { return }
        closeMaskWindows()

        let outputPreferences = RecordingOutputPreferencesStore.load()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tShot-recording-\(UUID().uuidString).\(outputPreferences.videoFormat.fileExtension)")
        let options = RecordingOptionsStore.load()
        recordingURL = url
        activeOutputPreferences = outputPreferences

        resolveMicrophoneOption(from: options) { [weak self] resolved in
            guard let self else { return }
            self.resolveCameraOption(from: resolved) { [weak self] finalOptions in
                guard let self, let region = self.pendingRegion, self.recorder == nil, !self.isFinishing else { return }
                self.recordingURL = url
                if finalOptions.countdownSeconds > 0 {
                    // 倒计时阶段：录屏区红框常驻不闪 + 控制条「N 秒后开始录制 / ✕」
                    let frame = self.framePanel ?? RecordingFramePanel()
                    frame.showSteady(around: region.selection)
                    self.framePanel = frame
                    self.controlPanel().showCountdown(seconds: finalOptions.countdownSeconds)
                    self.beginCountdown(remaining: finalOptions.countdownSeconds, region: region, url: url,
                                        options: finalOptions, preferences: outputPreferences)
                } else {
                    self.beginCapture(region: region, url: url, options: finalOptions, preferences: outputPreferences)
                }
            }
        }
    }

    /// 摄像头权限决策（只有 options.showsCamera 开时才查）：
    /// 已授权 → 照常叠画中画；未询问 → 异步 requestAccess；拒绝 / 受限 → 弹提示并本次关掉画中画继续。
    private func resolveCameraOption(from options: RecordingOptions, completion: @escaping (RecordingOptions) -> Void) {
        guard options.showsCamera else {
            completion(options)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            completion(options)
        case .notDetermined:
            isResolvingCamera = true
            recordingFlowLogger.info("请求摄像头权限（异步等结果再决定是否叠画中画）")
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isResolvingCamera = false
                    var resolved = options
                    if granted {
                        recordingFlowLogger.info("摄像头权限已授权")
                    } else {
                        resolved.showsCamera = false
                        self.showCameraPermissionAlert()
                    }
                    completion(resolved)
                }
            }
        case .denied, .restricted:
            var resolved = options
            resolved.showsCamera = false
            recordingFlowLogger.info("摄像头权限被拒绝 / 受限，本次录制不叠画中画")
            showCameraPermissionAlert()
            completion(resolved)
        @unknown default:
            var resolved = options
            resolved.showsCamera = false
            completion(resolved)
        }
    }

    /// 麦克风权限决策（只有 options.capturesMicrophone 开时才查）：
    /// 已授权 → 照常带麦克风；未询问 → 异步 requestAccess 等结果；
    /// 拒绝 / 受限 → 弹提示引导去系统设置，并且本次录制剔除麦克风继续（不中止录制）。
    private func resolveMicrophoneOption(from options: RecordingOptions, completion: @escaping (RecordingOptions) -> Void) {
        let action = MicrophoneCapturePolicy.action(capturesMicrophone: options.capturesMicrophone,
                                                    authorization: MicrophoneAuthorizationStatus.current())
        switch action {
        case .capture:
            completion(options)
        case .skip:
            var resolved = options
            resolved.capturesMicrophone = false
            completion(resolved)
        case .skipWithAlert:
            var resolved = options
            resolved.capturesMicrophone = false
            recordingFlowLogger.info("麦克风权限被拒绝 / 受限，本次录制剔除麦克风继续")
            showMicrophonePermissionAlert()
            completion(resolved)
        case .requestAccess:
            isResolvingMicrophone = true
            recordingFlowLogger.info("请求麦克风权限（异步等结果再决定是否带麦克风）")
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isResolvingMicrophone = false
                    var resolved = options
                    if granted {
                        recordingFlowLogger.info("麦克风权限已授权")
                    } else {
                        resolved.capturesMicrophone = false
                        recordingFlowLogger.info("麦克风权限未授权，本次录制剔除麦克风继续")
                        self.showMicrophonePermissionAlert()
                    }
                    completion(resolved)
                }
            }
        }
    }

    /// 倒计时：每秒减一，减到 0 真正开录；期间点控制条 ✕ 走 cancelAll（清理红框与临时文件）
    private func beginCountdown(remaining: Int, region: RecordingRegion, url: URL, options: RecordingOptions,
                                preferences: RecordingOutputPreferences) {
        countdownTask?.cancel()
        guard remaining > 0, !isFinishing else { return }
        countdownTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return   // 倒计时被取消
            }
            guard let self, !Task.isCancelled, self.recorder == nil, !self.isFinishing else { return }
            if remaining - 1 > 0 {
                self.controlPanel().updateCountdown(seconds: remaining - 1)
                self.beginCountdown(remaining: remaining - 1, region: region, url: url,
                                    options: options, preferences: preferences)
            } else {
                self.countdownTask = nil
                self.beginCapture(region: region, url: url, options: options, preferences: preferences)
            }
        }
    }

    /// 真正开录：ScreenRecorder 开录 + 红框每 5 秒闪一下 + 停止按钮交给状态栏
    private func beginCapture(region: RecordingRegion, url: URL, options: RecordingOptions,
                              preferences: RecordingOutputPreferences) {
        guard recorder == nil, !isFinishing else { return }
        activeOutputPreferences = preferences
        let overlayState = RecordingOverlayState()
        overlay = overlayState
        let screenRecorder = ScreenRecorder.live(overlay: overlayState)
        recorder = screenRecorder

        // 页面上不留控制条：停止按钮交给状态栏；只留录屏区边框每 5 秒闪一下（点击穿透、不录进视频）
        let beganAt = Date()
        let frame = framePanel ?? RecordingFramePanel()
        frame.startFlashing(around: region.selection)
        framePanel = frame
        // 点击光圈：点击处画一个扩散圆，方便看教程时知道点了哪里（点击穿透、自家窗口不入画）
        let highlight = ClickHighlightController(around: region.selection)
        highlight.start()
        clickHighlight = highlight
        panel?.close()
        panel = nil
        onRecordingDidStart?(beganAt)
        recordingFlowLogger.info("开始录屏：\(region.selection.width, format: .fixed(precision: 0))×\(region.selection.height, format: .fixed(precision: 0)) @\(region.scale, format: .fixed(precision: 0))x fps=\(options.normalizedFrameRate) quality=\(options.quality.rawValue, privacy: .public) countdown=\(options.countdownSeconds) cursor=\(options.showsCursor) systemAudio=\(options.capturesSystemAudio) microphone=\(options.capturesMicrophone) format=\(preferences.videoFormat.rawValue, privacy: .public) output=\(preferences.formatSummary, privacy: .public)")

        Task { @MainActor in
            do {
                try await screenRecorder.start(region: region, outputURL: url, options: options,
                                                format: preferences.videoFormat,
                                                gifSampleRate: preferences.gifSampleRate)
                self.startAuxiliaryOverlays(region: region, options: options,
                                            preferences: preferences, recorder: screenRecorder)
            } catch {
                self.recorder = nil
                self.recordingURL = nil
                self.activeOutputPreferences = nil
                self.stopAuxiliaryOverlays()
                try? FileManager.default.removeItem(at: url)
                self.panel?.close()
                self.panel = nil
                self.framePanel?.close()
                self.framePanel = nil
                self.clickHighlight?.stop()
                self.clickHighlight = nil
                self.onRecordingDidEnd?()
                self.showError(error)
            }
        }
    }

    // MARK: - 录制中叠加辅助（实时标注 / 按键显示 / 音量表）

    /// 录制真正开始后拉起叠加辅助：实时标注工具条、键盘按键监听、输入音量表
    private func startAuxiliaryOverlays(region: RecordingRegion, options: RecordingOptions,
                                        preferences: RecordingOutputPreferences, recorder: ScreenRecorder) {
        // 开录是异步的：启动期间用户可能已经点了停止 / 取消，这时别再拉起叠加层
        guard let overlay, !isFinishing, self.recorder === recorder else { return }
        if options.liveAnnotation {
            let controller = RecordingAnnotationController(around: region.selection, overlay: overlay)
            controller.start()
            annotationController = controller
        }
        if options.displaysKeystrokes {
            let monitor = RecordingKeystrokeMonitor(overlay: overlay)
            monitor.start()
            keystrokeMonitor = monitor
        }
        // 音量表：录制格式有声音且开了系统声音 / 麦克风任一路才显示
        if preferences.videoFormat.supportsAudio,
           options.capturesSystemAudio || options.capturesMicrophone {
            let meter = RecordingAudioMeterController(around: region.selection)
            meter.start()
            recorder.onAudioLevel = { [weak meter] peak in
                meter?.update(peakAmplitude: peak)
            }
            audioMeter = meter
        }
    }

    /// 收起全部叠加辅助并清空叠加层状态（停止 / 取消 / 出错共用）
    private func stopAuxiliaryOverlays() {
        annotationController?.stop()
        annotationController = nil
        keystrokeMonitor?.stop()
        keystrokeMonitor = nil
        audioMeter?.stop()
        audioMeter = nil
        recorder?.onAudioLevel = nil
        overlay?.reset()
        overlay = nil
    }

    /// 停止录制：ScreenRecorder 收尾写文件 → 录后预览 → 保存面板
    private func stopRecording() {
        guard let screenRecorder = recorder, !isFinishing else { return }
        let preferences = activeOutputPreferences ?? RecordingOutputPreferencesStore.load()
        isFinishing = true
        panel?.close()
        panel = nil
        framePanel?.close()
        framePanel = nil
        clickHighlight?.stop()
        clickHighlight = nil
        stopAuxiliaryOverlays()
        onRecordingDidEnd?()

        Task { @MainActor in
            defer {
                self.isFinishing = false
                self.recorder = nil
                self.recordingURL = nil
                self.activeOutputPreferences = nil
            }
            do {
                let result = try await screenRecorder.stop()
                recordingFlowLogger.info("录屏完成：\(preferences.formatSummary) \(result.frameCount) 帧、\(result.audioFrameCount) 帧音频，\(result.duration, format: .fixed(precision: 2))s")
                if let failure = screenRecorder.microphoneStartFailureDescription {
                    recordingFlowLogger.info("本次录制不带麦克风：\(failure, privacy: .public)")
                }
                self.showPreview(result, preferences: preferences)
            } catch {
                if let url = self.recordingURL {
                    try? FileManager.default.removeItem(at: url)
                }
                self.showError(error)
            }
        }
    }

    /// 暂停 / 继续录制（状态栏菜单调用）：暂停期间不写帧和音频，恢复后成片时长扣掉暂停时长
    func togglePauseFromMenuBar() {
        guard let recorder, recorder.isRecording, !isFinishing else { return }
        if recorder.isPaused {
            recorder.resume()
        } else {
            recorder.pause()
        }
        let paused = recorder.isPaused
        recordingFlowLogger.info("录屏\(paused ? "暂停" : "继续", privacy: .public)")
        onRecordingPauseDidChange?(paused)
    }

    /// 放弃这次录屏（选区阶段 ESC / 右键 / 倒计时点 ✕ / 出错）
    private func cancelAll() {
        closeMaskWindows()
        countdownTask?.cancel()
        countdownTask = nil
        panel?.close()
        panel = nil
        framePanel?.close()
        framePanel = nil
        clickHighlight?.stop()
        clickHighlight = nil
        stopAuxiliaryOverlays()
        previewController?.close()
        previewController = nil
        pendingRegion = nil
        activeOutputPreferences = nil
        if let screenRecorder = recorder {
            recorder = nil
            isFinishing = true
            onRecordingDidEnd?()
            let url = recordingURL
            recordingURL = nil
            Task { @MainActor in
                await screenRecorder.cancel()
                if let url {
                    try? FileManager.default.removeItem(at: url)
                }
                self.isFinishing = false
            }
        } else {
            // 倒计时阶段取消：还没开始录，删掉预分配的临时路径占位
            recordingURL = nil
        }
    }

    /// 状态栏红色停止按钮 / 菜单「停止录制」：先弹确认（防误点），确认后才收尾
    func stopFromMenuBar() {
        requestStopWithConfirmation()
    }

    /// 停止前确认框：安全默认是「继续录制」（回车 / Esc 都是继续），只有点「停止并保存」才真的停。
    /// 录制中红框面板在 screenSaver+1 层级 → 确认框抬到 +2 保证盖得住。
    private func requestStopWithConfirmation() {
        guard recorder != nil, !isFinishing else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let outputPreferences = activeOutputPreferences ?? RecordingOutputPreferencesStore.load()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RecordingStopConfirmation.title
        alert.informativeText = RecordingStopConfirmation.message(behavior: outputPreferences.saveBehavior,
                                                                   format: outputPreferences.videoFormat)
        alert.addButton(withTitle: RecordingStopConfirmation.keepTitle)
        alert.addButton(withTitle: RecordingStopConfirmation.stopTitle)
        if alert.buttons.count > RecordingStopConfirmation.stopButtonIndex {
            alert.buttons[RecordingStopConfirmation.stopButtonIndex].hasDestructiveAction = true
        }
        alert.buttons[0].keyEquivalent = "\u{1b}"      // Esc = 继续录制（安全项）
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        let response = alert.runModal()
        guard response == .alertSecondButtonReturn else { return }   // 继续录制：什么都不做
        stopRecording()
    }

    private func closeMaskWindows() {
        MaskEscapeMonitor.shared.stop()
        for window in maskWindows {
            window.close()
            // 立刻断开窗口对 SelectionView（快照）的引用，不等 AppKit 释放窗口（与截图流程一致）
            window.contentView = nil
        }
        maskWindows.removeAll()
    }

}
