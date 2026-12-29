import AVFoundation
import Cocoa
import UniformTypeIdentifiers
import os

let recordingFlowLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Recording")

/// 选区录屏流程编排：
/// 入口（录制快捷键 / 菜单）→ 屏幕录制权限检查 → 冻结整屏 + 遮罩选区（SelectionView 录制选区模式，复用截图那套选区交互）
/// → 选区旁控制条（● 开始录制 / 回车）→ 麦克风权限（仅开了麦克风开关时检查，拒绝则剔除麦克风继续）
/// → 录屏 helper 子进程（RecordHelperClient：ScreenRecorder 跑在子进程）录选区 → ■ 停止 → 录后预览 → 保存面板写 mp4。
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
    /// 录屏主体跑在 helper 子进程里（`RecordHelperClient`）；控制条 / 状态栏 / 录后预览留在主进程
    private var recorder: RecordHelperClient?
    private var pendingRegion: RecordingRegion?
    private var recordingURL: URL?
    /// 本次录屏开始时固定的输出偏好（格式 / 采样率 / 保存行为 / 目录），录制期间改设置不影响本次
    private var activeOutputPreferences: RecordingOutputPreferences?
    private var countdownTask: Task<Void, Never>?
    private var isFinishing = false
    /// 本次录制是否已经发过 onRecordingDidEnd（幂等：开录失败 / 停止 / 取消共用，一次录制只通知一次）
    private var didNotifyRecordingDidEnd = false
    /// 本次录制是否已经弹过录制失败弹窗（开录失败 / 收尾失败只弹一次，不双弹窗）
    private var didShowRecordingError = false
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

    /// 是否正在选区 / 录制 / 收尾 / 等麦克风或摄像头权限 / 看录后预览（供截图入口互斥）
    var isBusy: Bool {
        maskWindows.contains { $0.isVisible } || isPreparing || isFinishing
            || isResolvingMicrophone || isResolvingCamera
            || recorder != nil || panel != nil || framePanel != nil || previewController != nil
    }

    /// 开始一次选区录屏（录制快捷键 / 菜单都走这里）；已有流程在进行时忽略
    func start() {
        maskWindows.removeAll { !$0.isVisible }
        // 统一用 isBusy 守卫：previewController / framePanel / isResolvingCamera / isFinishing 都算占用中，
        // 避免录后预览还开着时再起一次录屏把旧 controller 与临时文件覆盖丢掉。
        guard !isBusy else { return }

        // 没授权：统一权限引导（首次系统弹窗 / 之后打开系统设置）；点了「打开系统设置」时
        // 记下这次录制入口，授权完回到 tShot 自动继续（见 `ensureScreenRecordingPermission`）
        guard ensureScreenRecordingPermission(.recording, presentAlert: showPermissionAlert) else { return }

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

    // MARK: - 直达入口（全屏录屏 / 窗口录屏：不进选区遮罩）

    /// 全屏录屏直达入口：直接录鼠标所在屏整屏（不进选区遮罩），沿用上次控制条保存的采集选项
    /// （开了倒计时会先倒数、可点 ✕ 取消）。已有选区 / 录制 / 预览进行中时忽略；权限提示与选区录屏一致。
    func startFullScreenRecording() {
        guard canStartDirectEntry(),
              ensureScreenRecordingPermission(.fullScreenRecording, presentAlert: showPermissionAlert) else { return }
        let point = NSEvent.mouseLocation
        guard let screen = screen(containing: point),
              let displayID = screen.displayID,
              let region = RecordingGeometry.fullScreenRegion(screenFrame: screen.frame,
                                                              displayID: displayID,
                                                              scale: screen.backingScaleFactor) else {
            NSSound.beep()
            return
        }
        recordingFlowLogger.info("全屏录屏直达：display=\(displayID) size=\(Int(screen.frame.width))×\(Int(screen.frame.height))")
        beginDirectRecording(region: region)
    }

    /// 窗口录屏直达入口：直接录鼠标下最前面的可见普通窗口所在区域（不进选区遮罩；
    /// 排除自家窗口，因为录屏流会排除自家 App；跨屏 / 部分屏外只录所在屏上的可见部分）。
    /// 找不到窗口 / 区域无效只轻提示（beep），权限提示与选区录屏一致。
    func startWindowRecording() {
        guard canStartDirectEntry(),
              ensureScreenRecordingPermission(.windowRecording, presentAlert: showPermissionAlert) else { return }
        let point = NSEvent.mouseLocation
        guard let target = WindowCandidateProvider.topmostWindow(at: point, includeOwnWindows: false),
              let screen = hostScreen(for: target.frame),
              let displayID = screen.displayID,
              let region = RecordingGeometry.windowRegion(windowFrame: target.frame,
                                                          screenFrame: screen.frame,
                                                          displayID: displayID,
                                                          scale: screen.backingScaleFactor) else {
            recordingFlowLogger.info("窗口录屏: 鼠标下没有可用窗口")
            NSSound.beep()
            return
        }
        recordingFlowLogger.info("窗口录屏直达：windowID=\(target.windowID) display=\(displayID) size=\(Int(region.selection.width))×\(Int(region.selection.height))")
        beginDirectRecording(region: region)
    }

    /// 直达入口互斥判定：与选区录屏同样走统一 isBusy（选区 / 准备 / 录制 / 收尾 / 等权限 / 录后预览 / 红框）
    private func canStartDirectEntry() -> Bool {
        maskWindows.removeAll { !$0.isVisible }
        return !isBusy
    }

    /// 直达入口确定录制区域后：跳过选区遮罩，直接进麦克风权限决策 → 倒计时（若设置）→ 开录
    private func beginDirectRecording(region: RecordingRegion) {
        guard RecordingGeometry.isValid(region: region) else {
            NSSound.beep()
            return
        }
        pendingRegion = region
        startRecording()
    }

    /// 包含某个全局屏幕坐标（Cocoa 点）的屏幕；不在任何屏上时退回主屏 / 第一块屏
    private func screen(containing point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let index = WindowCapturePicker.screenIndex(containing: point, in: screens.map(\.frame)) {
            return screens[index]
        }
        return NSScreen.main ?? screens.first
    }

    /// 窗口所在屏：取与该窗口可见交集面积最大的屏幕（跨屏窗口录交集最大的那块）
    private func hostScreen(for windowFrame: CGRect) -> NSScreen? {
        let target = windowFrame.standardized
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in NSScreen.screens {
            let clipped = screen.frame.standardized.intersection(target)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            let area = clipped.width * clipped.height
            if best == nil || area > (best?.area ?? 0) {
                best = (screen, area)
            }
        }
        return best?.screen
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
            // isRecordingPicker 会影响候选窗口是否含自家窗口；属性改完后重新排期（仍然延后一拍抓，不阻塞遮罩上屏）
            view.scheduleWindowCandidatesReload()

            view.onCancel = { [weak self] in
                self?.cancelAll()
            }
            view.onConfirm = { [weak self, weak view, weak window] viewRect, _, _, _ in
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
        // 焦点看门狗：遮罩存续期间 App 被抢走激活时自动拉回前台，Esc 始终能退出
        MaskFocusKeeper.shared.start()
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
        // 开了「按键显示」但还没拿到输入监控权限：开始录制前提示一次（整个 App 进程只提示一次），
        // 本次仍会继续录制（只记录 tShot 自己的窗口内按键）。
        if options.displaysKeystrokes, !RecordingKeystrokeMonitor.isInputMonitoringAuthorized {
            // 控制条是 screenSaver+1 层级，会盖住普通弹窗：先收起，开录 / 倒计时会按需重建
            panel?.close()
            panel = nil
            RecordingKeystrokeMonitor.presentAuthorizationNoticeOnce()
        }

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
                    let hostScreen = NSScreen.screens.first { $0.displayID == region.displayID } ?? NSScreen.main
                    self.controlPanel().showCountdown(seconds: finalOptions.countdownSeconds,
                                                      near: region.selection, in: hostScreen)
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
        didNotifyRecordingDidEnd = false
        didShowRecordingError = false
        let overlayState = RecordingOverlayState()
        overlay = overlayState
        let screenRecorder = RecordHelperClient.live(overlay: overlayState)
        recorder = screenRecorder
        // 录制中抓屏流被系统停掉 / 停流失败：立刻收尾报错，不让计时和状态栏继续假装在录
        screenRecorder.onStreamFailure = { [weak self, weak screenRecorder] error in
            DispatchQueue.main.async {
                guard let self, let screenRecorder else { return }
                self.handleStreamFailure(error, from: screenRecorder)
            }
        }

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
        notifyRecordingDidStart(beganAt)
        recordingFlowLogger.info("开始录屏：\(region.selection.width, format: .fixed(precision: 0))×\(region.selection.height, format: .fixed(precision: 0)) @\(region.scale, format: .fixed(precision: 0))x fps=\(options.normalizedFrameRate) quality=\(options.quality.rawValue, privacy: .public) countdown=\(options.countdownSeconds) cursor=\(options.showsCursor) systemAudio=\(options.capturesSystemAudio) microphone=\(options.capturesMicrophone) format=\(preferences.videoFormat.rawValue, privacy: .public) output=\(preferences.formatSummary, privacy: .public)")

        Task { @MainActor in
            do {
                try await screenRecorder.start(region: region, outputURL: url, options: options,
                                                format: preferences.videoFormat,
                                                gifSampleRate: preferences.gifSampleRate)
                self.startAuxiliaryOverlays(region: region, options: options,
                                            preferences: preferences, recorder: screenRecorder)
            } catch {
                screenRecorder.onStreamFailure = nil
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
                self.notifyRecordingDidEndIfNeeded()
                // 开录途中被点停止（正常取消）：不弹错误框，停止那边也只按取消收尾
                if !ScreenRecorder.isCancellation(error) {
                    self.reportRecordingErrorOnce(error)
                }
            }
        }
    }

    // MARK: - 开始 / 结束通知与错误上报（幂等）

    /// 录制真正开始：通知上层（状态栏停止按钮出现），并复位本次录制的「已通知结束」标记
    private func notifyRecordingDidStart(_ date: Date) {
        didNotifyRecordingDidEnd = false
        onRecordingDidStart?(date)
    }

    /// 通知本次录制结束（幂等）：开录失败 / 停止 / 取消任一先到先发，后到的直接忽略
    private func notifyRecordingDidEndIfNeeded() {
        guard !didNotifyRecordingDidEnd else { return }
        didNotifyRecordingDidEnd = true
        onRecordingDidEnd?()
    }

    /// 录制失败弹窗（每次录制只弹一次）：开录失败与停止收尾失败可能同时被 catch 到，避免双弹窗
    private func reportRecordingErrorOnce(_ error: Error) {
        guard !didShowRecordingError else { return }
        didShowRecordingError = true
        showError(error)
    }

    /// 录制中抓屏流被系统停掉 / 停流失败（权限被收回、屏幕配置变化等）：
    /// 立即走停止收尾 → 收尾时把流错误抛给上层并弹一次错，而不是计时照跑、文件悄悄截断
    private func handleStreamFailure(_ error: Error, from screenRecorder: RecordHelperClient) {
        guard recorder === screenRecorder, !isFinishing else { return }
        recordingFlowLogger.error("录制中抓屏流异常结束，立即停止收尾：\(error.localizedDescription, privacy: .private)")
        stopRecording()
    }

    // MARK: - 录制中叠加辅助（实时标注 / 按键显示 / 音量表）

    /// 录制真正开始后拉起叠加辅助：实时标注工具条、键盘按键监听、输入音量表
    private func startAuxiliaryOverlays(region: RecordingRegion, options: RecordingOptions,
                                        preferences: RecordingOutputPreferences, recorder: RecordHelperClient) {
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
        notifyRecordingDidEndIfNeeded()

        Task { @MainActor in
            defer {
                screenRecorder.onStreamFailure = nil
                self.isFinishing = false
                self.recorder = nil
                self.recordingURL = nil
                self.activeOutputPreferences = nil
            }
            do {
                let result = try await screenRecorder.stop()
                recordingFlowLogger.info("录屏完成：\(preferences.formatSummary) \(result.frameCount) 帧、\(result.audioFrameCount) 帧音频，\(result.duration, format: .fixed(precision: 2))s")
                if let failure = screenRecorder.microphoneStartFailureDescription {
                    recordingFlowLogger.info("本次录制不带麦克风：\(failure, privacy: .private)")
                }
                self.showPreview(result, preferences: preferences)
            } catch {
                // 走到这里说明 ScreenRecorder.stop() 自己抛了错：出片成功后不再有可抛错步骤，
                // 抛错只可能是「写入器失败 / 一帧都没录到（写入器已自行删掉半成品）」「抓屏流被系统停掉」
                // 「开录还没完成就点了停止（正常取消，不是失败）」。
                if ScreenRecorder.isCancellation(error) {
                    // 开录途中点停止：start 已回滚（清理在 beginCapture 的 catch 里），不弹错误框
                    recordingFlowLogger.info("停止录制：开录尚未完成，按取消收尾（不弹错）")
                    return
                }
                // 清理的只是空占位或半成品，不会误删唯一成品
                if let url = self.recordingURL {
                    try? FileManager.default.removeItem(at: url)
                }
                self.reportRecordingErrorOnce(error)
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
        // 停止收尾在飞（stopRecording 的 Task 还在 finish 写文件）：不能再 cancel() 并删它正在写的文件，
        // 交给那次停止收尾统一决定（成功进预览、失败才删半成品）
        guard !isFinishing else {
            recordingFlowLogger.info("取消录屏：停止收尾正在进行，忽略本次取消")
            return
        }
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
            screenRecorder.onStreamFailure = nil
            notifyRecordingDidEndIfNeeded()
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

    /// 主进程退出收尾（`applicationWillTerminate`）：正在录的 helper 直接收掉（关 stdin → EOF 退），
    /// 未 finalize 的临时录像由 `RecordingOutput.cleanupStaleTemporaryFiles` 一并清理
    func shutdownHelper() {
        recorder?.shutdown()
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
        // 回车与 Esc 都落到第一个按钮「继续录制」（安全项）；弹窗层级抬到遮罩之上
        let response = AlertPresentation.runSafeConfirmation(alert)
        guard response == .alertSecondButtonReturn else { return }   // 继续录制：什么都不做
        stopRecording()
    }

    private func closeMaskWindows() {
        MaskFocusKeeper.shared.stop()
        for window in maskWindows {
            // 断开视图上的全部回调，帮整屏快照（mmap 位图）尽快释放（与截图流程一致）
            if let view = window.contentView as? SelectionView {
                view.cancelWindowCandidatesLoad()
                view.closeWatermarkPanel()
                // 关窗前摘掉各图层挂的位图（底图 = 整屏冻结图 / 标注 / 水印 / 叠加层），立刻少一份引用
                view.releaseLayerContents()
                view.onConfirm = nil
                view.onSave = nil
                view.onLongCapture = nil
                view.onPin = nil
                view.onCopy = nil
                view.onRecordingSelectionChanged = nil
                view.onAutoOCRSelection = nil
                view.onCancel = nil
                view.onSelectionChanged = nil
                view.onSelectionSettled = nil
                view.onMultiWindowSelectionChanged = nil
                view.onMultiWindowFinalized = nil
                view.onMultiWindowOCR = nil
            }
            window.makeFirstResponder(nil)
            window.close()
            // 立刻断开窗口对 SelectionView（快照）的引用，不等 AppKit 释放窗口
            window.contentView = nil
        }
        maskWindows.removeAll()
    }

}
