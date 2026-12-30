import Cocoa

// 截图 / 录屏入口，以及录制中的红色停止按钮（独立状态项）+ 暂停 / 继续
extension AppDelegate {
    // MARK: - 截图 / 录屏入口

    /// 状态栏菜单点「截图」：等这一轮 runloop 把菜单/提示气泡完全收掉后再开始，
    /// 否则紧接着的 activate 会让 AppKit 对系统玻璃窗口（_NSGlassEffectWindow）调 makeKeyWindow 刷警告
    @objc func menuCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startCapture()
        }
    }

    /// 状态栏菜单点「全屏截图」：同 menuCapture，等这一轮菜单收掉再开始
    @objc func menuFullScreenCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startFullScreenCapture()
        }
    }

    @objc func menuWindowCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startWindowCapture()
        }
    }

    @objc func menuRecording() {
        // 同 menuCapture：等菜单/气泡这一轮收掉再开始，避免激活时刷系统玻璃窗警告
        DispatchQueue.main.async { [weak self] in
            self?.startRecording()
        }
    }

    @objc func menuFullScreenRecording() {
        DispatchQueue.main.async { [weak self] in
            self?.startFullScreenRecording()
        }
    }

    @objc func menuWindowRecording() {
        DispatchQueue.main.async { [weak self] in
            self?.startWindowRecording()
        }
    }

    @objc func menuOCR() {
        DispatchQueue.main.async { [weak self] in
            self?.startOCR()
        }
    }

    @objc func menuOCRRecaptureLastRegion() {
        DispatchQueue.main.async { [weak self] in
            self?.startOCRRecaptureLastRegion()
        }
    }

    @objc func menuColorPicker() {
        DispatchQueue.main.async { [weak self] in
            self?.startColorPicker()
        }
    }

    @objc func menuRepeatLastCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.repeatLastCapture()
        }
    }

    func repeatLastCapture() {
        if captureFlow.cancelPendingCountdownIfNeeded() { return }
        guard !recordingFlow.isBusy, !colorPickerFlow.isBusy else { return }
        captureFlow.startRepeatLastSelection()
    }

    @objc func menuSetCaptureDelay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let option = CaptureDelay(rawValue: raw) else { return }
        CaptureDelay.save(option)
        rebuildDelayMenu()
    }

    func startCapture() {
        // 延时倒计时中再按一次截图热键 = 取消这次待执行截图
        if captureFlow.cancelPendingCountdownIfNeeded() { return }
        guard !recordingFlow.isBusy, !colorPickerFlow.isBusy else { return }
        captureFlow.start()
    }

    /// 全屏截图直达入口（热键 / 菜单）：截鼠标所在屏幕整屏，不进选区遮罩。
    /// 录屏中忽略；截图流程是否忙 / 屏幕录制权限由 `CaptureFlowController` 再检查一次。
    func startFullScreenCapture() {
        guard !recordingFlow.isBusy, !colorPickerFlow.isBusy else { return }
        captureFlow.startFullScreenCapture()
    }

    /// 窗口截图直达入口（热键 / 菜单）：截鼠标下最前面的可见普通窗口，不进选区遮罩。
    func startWindowCapture() {
        guard !recordingFlow.isBusy, !colorPickerFlow.isBusy else { return }
        captureFlow.startWindowCapture()
    }

    func startRecording() {
        guard !captureFlow.isBusy, !colorPickerFlow.isBusy, !recordingFlow.isBusy else { return }
        recordingFlow.start()
    }

    /// 全屏录屏直达入口（热键 / 菜单）：不进选区遮罩，直接录鼠标所在屏整屏。
    /// 截图 / 取色 / 录屏流程进行中忽略；权限与互斥由 `RecordingFlowController` 再检查一次。
    func startFullScreenRecording() {
        guard !captureFlow.isBusy, !colorPickerFlow.isBusy else { return }
        recordingFlow.startFullScreenRecording()
    }

    /// 窗口录屏直达入口（热键 / 菜单）：不进选区遮罩，直接录鼠标下最前一个可见普通窗口。
    func startWindowRecording() {
        guard !captureFlow.isBusy, !colorPickerFlow.isBusy else { return }
        recordingFlow.startWindowRecording()
    }

    /// 全局取色入口（热键 / 菜单「取色」）：打开系统颜色采集器（`NSColorSampler`，不冻结、跨屏），
    /// 选到颜色后按当前取色格式写剪贴板 + 轻提示 + 记进最近取色；Esc / 右键取消。
    /// 不写截图暂存、不弹确认动作；截图 / 录屏占着时忽略。
    func startColorPicker() {
        guard !captureFlow.isBusy, !recordingFlow.isBusy else { return }
        colorPickerFlow.start()
    }

    /// OCR 入口共用守卫：录屏 / 取色没在跑、依赖版本与识别引擎可用、截图流程空闲
    private func ensureOCRReady() -> Bool {
        guard !recordingFlow.isBusy, !colorPickerFlow.isBusy else { return false }
        let service = OCRService.live
        if let message = service.dependencyFailure() {
            showOCRUnavailableAlert(message)
            return false
        }
        guard service.recognizer.isAvailable else {
            let fallback = OCRError.engineUnavailable(service.recognizer.name).errorDescription
                ?? L10n.t("文字识别引擎不可用。", "Text recognition engine is unavailable.")
            showOCRUnavailableAlert(fallback)
            return false
        }
        guard !captureFlow.isBusy else { return false }
        return true
    }

    /// 全局 OCR 入口（快捷键 / 菜单「文字 / 二维码识别…」）：永远正常进入截图选区，
    /// 框选松手后自动识别（无需再按 t）。「重识上次区域」是单独的动作入口。
    func startOCR() {
        guard ensureOCRReady() else { return }
        captureFlow.start(ocr: true)
    }

    /// 「重识上次区域」入口（状态栏菜单）：直接用上次选区矩形抓屏 + OCR（不显示选区遮罩）。
    /// 首次没有记录 → 走正常选区并记住；区域失效（屏断开 / 出屏 / 太小）→ 先提示重选再走正常选区。
    func startOCRRecaptureLastRegion() {
        guard ensureOCRReady() else { return }
        let region = OCRFixedRegionStore.load()
        let screens = NSScreen.screens.compactMap { screen in
            screen.displayID.map { OCRScreenGeometry(displayID: $0, frame: screen.frame) }
        }
        switch OCRFixedRegionPolicy.validate(region, screens: screens) {
        case .valid:
            guard let region else { return }
            MainActor.assumeIsolated {
                OCRSelectionService.shared.recognizeFixedRegionFromShortcut(region)
            }
        case .noRegion:
            captureFlow.start(ocr: true)
        case .displayDisconnected, .outOfScreen, .tooSmall:
            let alert = NSAlert()
            alert.messageText = AccessibilityLabels.ocrFixedRegionLostTitle()
            alert.informativeText = AccessibilityLabels.ocrFixedRegionLostMessage()
            alert.runModal()
            captureFlow.start(ocr: true)
        }
    }

    private func showOCRUnavailableAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别不可用", "Text recognition unavailable")
        alert.informativeText = message
        alert.runModal()
    }

    /// 授权后自动继续：`PermissionResumeCenter` 在屏幕录制授权生效后回调，
    /// 按被挡下的那个入口走现有方法重新触发（互斥 / 重复触发由各入口自己的 guard 兜住）
    func resumeAfterPermission(_ action: PermissionResumeAction) {
        switch action {
        case .capture: startCapture()
        case .ocr: startOCR()
        case .fullScreenCapture: startFullScreenCapture()
        case .windowCapture: startWindowCapture()
        case .repeatLastSelection: repeatLastCapture()
        case .recording: startRecording()
        case .fullScreenRecording: startFullScreenRecording()
        case .windowRecording: startWindowRecording()
        case .colorPicker: startColorPicker()
        }
    }

    // MARK: - 录制中的红色停止按钮（独立状态项）+ 暂停 / 继续

    func enterRecordingStatus(startedAt: Date) {
        recordingStatusItem.start(startedAt: startedAt)
        updateRecordingPause(false)
        pauseRecordingItem.isEnabled = true
    }

    func leaveRecordingStatus() {
        recordingStatusItem.stop()
        updateRecordingPause(false)
        pauseRecordingItem.isEnabled = false
    }

    /// 暂停 / 继续：状态栏红点的计时跟着冻结，文案变「已暂停」，菜单标题跟着翻
    func updateRecordingPause(_ paused: Bool) {
        recordingStatusItem.setPaused(paused)
        pauseRecordingItem.title = paused ? L10n.t("继续录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording")
    }

    @objc func menuStopRecording() {
        recordingFlow.stopFromMenuBar()
    }

    @objc func menuToggleRecordingPause() {
        recordingFlow.togglePauseFromMenuBar()
    }
}
