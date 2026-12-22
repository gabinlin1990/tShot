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

    @objc func menuRecording() {
        // 同 menuCapture：等菜单/气泡这一轮收掉再开始，避免激活时刷系统玻璃窗警告
        DispatchQueue.main.async { [weak self] in
            self?.startRecording()
        }
    }

    func startCapture() {
        guard !recordingFlow.isBusy else { return }
        captureFlow.start()
    }

    func startRecording() {
        guard !captureFlow.isBusy else { return }
        recordingFlow.start()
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
