import AVFoundation
import Cocoa
import UniformTypeIdentifiers
import os

private let recordingFlowLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Recording")

/// 选区录屏流程编排：
/// 入口（录制快捷键 / 菜单）→ 屏幕录制权限检查 → 冻结整屏 + 遮罩选区（SelectionView 录制选区模式，复用截图那套选区交互）
/// → 选区旁控制条（● 开始录制 / 回车）→ 麦克风权限（仅开了麦克风开关时检查，拒绝则剔除麦克风继续）
/// → ScreenRecorder.live() 录选区 → ■ 停止 → 录后预览 → 保存面板写 mp4。
/// 录制中控制条不常驻：停止 / 暂停 / 继续都在状态栏（见 RecordingStatusItemController）。
final class RecordingFlowController {
    private var maskWindows: [MaskWindow] = []
    private var isPreparing = false
    private var panel: RecordingControlPanel?
    private var framePanel: RecordingFramePanel?
    /// 录制中的点击光圈（点击穿透、不录进视频）
    private var clickHighlight: ClickHighlightController?
    /// 录后预览小窗
    private var previewController: RecordingPreviewWindowController?
    private var recorder: ScreenRecorder?
    private var pendingRegion: RecordingRegion?
    private var recordingURL: URL?
    private var countdownTask: Task<Void, Never>?
    private var isFinishing = false
    /// 正在等麦克风权限结果（.notDetermined 的异步 requestAccess）：期间忽略重复点「开始录制」
    private var isResolvingMicrophone = false

    /// 录制开始 / 结束（停止、出错、取消）时回调：AppDelegate 用来把停止按钮放到状态栏
    var onRecordingDidStart: ((Date) -> Void)?
    var onRecordingDidEnd: (() -> Void)?
    /// 暂停 / 继续时回调：AppDelegate 用来更新状态栏（冻结计时、文案「已暂停」）
    var onRecordingPauseDidChange: ((Bool) -> Void)?

    /// 当前是否暂停
    var isRecordingPaused: Bool { recorder?.isPaused ?? false }

    /// 是否正在选区 / 录制 / 收尾 / 等麦克风权限 / 看录后预览（供截图入口互斥）
    var isBusy: Bool {
        maskWindows.contains { $0.isVisible } || isPreparing || isResolvingMicrophone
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
            ScreenPermission.request()
            showPermissionAlert()
            return
        }

        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 先把每块屏截成冻结画面（铺遮罩前，用户看到的原始画面）
                var frozen: [(screen: NSScreen, image: CGImage)] = []
                for screen in NSScreen.screens {
                    let image = try await ScreenCapturer.captureFullScreen(screen)
                    frozen.append((screen: screen, image: image))
                }
                self.presentMask(frozen: frozen)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 用冻结的截图铺遮罩，SelectionView 进入「录制选区」模式（不画标注、没有工具栏）
    private func presentMask(frozen: [(screen: NSScreen, image: CGImage)]) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        for (index, item) in frozen.enumerated() {
            let window = MaskWindow(screen: item.screen, screenshot: item.image)
            guard let view = window.contentView as? SelectionView else { continue }
            view.isRecordingPicker = true

            view.onCancel = { [weak self] in
                self?.cancelAll()
            }
            view.onConfirm = { [weak self, weak view, weak window] viewRect, _ in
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
        guard pendingRegion != nil, recorder == nil, !isFinishing, !isResolvingMicrophone else { return }
        closeMaskWindows()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tShot-recording-\(UUID().uuidString).mp4")
        let options = RecordingOptionsStore.load()
        recordingURL = url

        resolveMicrophoneOption(from: options) { [weak self] resolved in
            guard let self, let region = self.pendingRegion, self.recorder == nil, !self.isFinishing else { return }
            self.recordingURL = url
            if resolved.countdownSeconds > 0 {
                // 倒计时阶段：录屏区红框常驻不闪 + 控制条「N 秒后开始录制 / ✕」
                let frame = self.framePanel ?? RecordingFramePanel()
                frame.showSteady(around: region.selection)
                self.framePanel = frame
                self.controlPanel().showCountdown(seconds: resolved.countdownSeconds)
                self.beginCountdown(remaining: resolved.countdownSeconds, region: region, url: url, options: resolved)
            } else {
                self.beginCapture(region: region, url: url, options: resolved)
            }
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
    private func beginCountdown(remaining: Int, region: RecordingRegion, url: URL, options: RecordingOptions) {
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
                self.beginCountdown(remaining: remaining - 1, region: region, url: url, options: options)
            } else {
                self.countdownTask = nil
                self.beginCapture(region: region, url: url, options: options)
            }
        }
    }

    /// 真正开录：ScreenRecorder 开录 + 红框每 5 秒闪一下 + 停止按钮交给状态栏
    private func beginCapture(region: RecordingRegion, url: URL, options: RecordingOptions) {
        guard recorder == nil, !isFinishing else { return }
        let screenRecorder = ScreenRecorder.live()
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
        recordingFlowLogger.info("开始录屏：\(region.selection.width, format: .fixed(precision: 0))×\(region.selection.height, format: .fixed(precision: 0)) @\(region.scale, format: .fixed(precision: 0))x fps=\(options.normalizedFrameRate) quality=\(options.quality.rawValue, privacy: .public) countdown=\(options.countdownSeconds) cursor=\(options.showsCursor) systemAudio=\(options.capturesSystemAudio) microphone=\(options.capturesMicrophone)")

        Task { @MainActor in
            do {
                try await screenRecorder.start(region: region, outputURL: url, options: options)
            } catch {
                self.recorder = nil
                self.recordingURL = nil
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

    /// 停止录制：ScreenRecorder 收尾写文件 → 录后预览 → 保存面板
    private func stopRecording() {
        guard let screenRecorder = recorder, !isFinishing else { return }
        isFinishing = true
        panel?.close()
        panel = nil
        framePanel?.close()
        framePanel = nil
        clickHighlight?.stop()
        clickHighlight = nil
        onRecordingDidEnd?()

        Task { @MainActor in
            defer {
                self.isFinishing = false
                self.recorder = nil
                self.recordingURL = nil
            }
            do {
                let result = try await screenRecorder.stop()
                recordingFlowLogger.info("录屏完成：\(result.frameCount) 帧、\(result.audioFrameCount) 帧音频，\(result.duration, format: .fixed(precision: 2))s")
                if let failure = screenRecorder.microphoneStartFailureDescription {
                    recordingFlowLogger.info("本次录制不带麦克风：\(failure, privacy: .public)")
                }
                self.showPreview(result)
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
        previewController?.close()
        previewController = nil
        pendingRegion = nil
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
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = RecordingStopConfirmation.title
        alert.informativeText = RecordingStopConfirmation.message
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

    /// 录后预览：先让你看一眼（临时 mp4 + 时长 / 尺寸 / 文件大小），再决定「保存…」还是「丢弃」
    private func showPreview(_ result: RecordingResult) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: result.url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let controller = RecordingPreviewWindowController(result: result, fileSize: fileSize)
        controller.onSave = { [weak self] in
            self?.previewController = nil
            self?.promptSave(result)
        }
        controller.onDiscard = { [weak self] in
            self?.previewController = nil
            try? FileManager.default.removeItem(at: result.url)
            recordingFlowLogger.info("录屏已丢弃")
        }
        previewController = controller
        controller.showWindow(nil)
    }

    private func closeMaskWindows() {
        for window in maskWindows {
            window.close()
        }
        maskWindows.removeAll()
    }

    /// 录完弹系统保存面板：把临时 mp4 移到用户选的位置；取消就删掉临时文件
    private func promptSave(_ result: RecordingResult) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存录屏", "Save Recording")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = RecordingGeometry.defaultOutputFileName()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try FileManager.default.moveItem(at: result.url, to: url)
                recordingFlowLogger.info("录屏已保存：\(url.path, privacy: .public)")
            } catch {
                try? FileManager.default.removeItem(at: result.url)
                showError(error)
            }
        } else {
            try? FileManager.default.removeItem(at: result.url)
        }
    }

    // MARK: - 提示

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“屏幕录制”权限", "Screen Recording permission needed")
        alert.informativeText = L10n.t("""
            tShot 需要屏幕录制权限才能录制屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，然后重新打开 tShot。
            """, """
            tShot needs Screen Recording permission to record the screen.

            Please enable tShot in System Settings → Privacy & Security → Screen Recording, then reopen tShot.
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
        }
    }

    /// 麦克风权限被拒绝 / 受限：提示去系统设置；本次录制已经剔除麦克风继续录
    private func showMicrophonePermissionAlert() {
        // 控制条是 screenSaver+1 层级，会盖住普通弹窗：先收起（倒计时 / 开录时会重新建）
        panel?.close()
        panel = nil
        let alert = NSAlert()
        alert.messageText = L10n.t("没有麦克风权限", "Microphone permission needed")
        alert.informativeText = L10n.t("""
            tShot 没有访问麦克风的权限，本次录制不会采集旁白声音（画面和系统声音照常录制）。

            如需录制麦克风，请在 系统设置 → 隐私与安全性 → 麦克风 中勾选 tShot。
            """, """
            tShot can't access the microphone, so this recording continues without voice narration (screen and system audio are still recorded).

            To record the microphone, enable tShot in System Settings → Privacy & Security → Microphone.
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("继续录制", "Continue"))
        if alert.runModal() == .alertFirstButtonReturn {
            openMicrophoneSettings()
        }
    }

    private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("录屏失败", "Recording failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}
