import Cocoa

// 设置窗口 / 首次启动引导 / 诊断信息 / 热键与工具样式的应用
extension AppDelegate {
    // MARK: - 设置 / 快捷键

    @objc func openSettings() {
        // 设置窗跑在按需拉起的 ui-helper 子进程里（主进程不付 AppKit 首窗缓存）；
        // 热键 / 状态栏 / 语言等副作用由 helper 发事件回来执行（见 AppDelegate+UIHelper）
        UIHelperClient.shared.openSettings()
    }

    /// 应用新全局热键：注册成功才落盘 + 刷新菜单；失败（被别的 App 占用等）由 HotKeyCenter 回滚到旧配置，
    /// 不保存，返回给录制框显示的失败状态（nil = 成功）。回滚注册旧键也失败时带上 `rollbackFailed`，
    /// 由设置页原样提示「原快捷键也未能重新注册」，不能再谎称已恢复。
    private func applyHotKeyConfig(_ config: HotKeyConfig,
                                   center: HotKeyCenter,
                                   slot: HotKeySlot,
                                   refreshMenu: () -> Void) -> HotKeyApplyFailure? {
        let outcome = center.update(config)
        guard outcome.result.isRegistered else {
            return HotKeyApplyFailure(message: HotKeyApply.failureMessage(for: config,
                                                                          rollbackFailed: outcome.rollbackFailed),
                                      rollbackFailed: outcome.rollbackFailed)
        }
        config.save(slot: slot)
        refreshMenu()
        return nil
    }

    func applyHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: hotKeyCenter, slot: .capture) { [weak self] in
            self?.updateCaptureMenuShortcut()
        }
    }

    /// 应用新全屏截图快捷键
    func applyFullScreenHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: fullScreenHotKeyCenter, slot: .fullScreen) { [weak self] in
            self?.updateFullScreenMenuShortcut()
        }
    }

    /// 应用新窗口截图快捷键
    func applyWindowHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: windowHotKeyCenter, slot: .window) { [weak self] in
            self?.updateWindowMenuShortcut()
        }
    }

    /// 应用新录屏快捷键
    func applyRecordingHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: recordingHotKeyCenter, slot: .recording) { [weak self] in
            self?.updateRecordingMenuShortcut()
        }
    }

    /// 应用新全屏录屏快捷键
    func applyFullScreenRecordingHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: fullScreenRecordingHotKeyCenter, slot: .fullScreenRecording) { [weak self] in
            self?.updateFullScreenRecordingMenuShortcut()
        }
    }

    /// 应用新窗口录屏快捷键
    func applyWindowRecordingHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: windowRecordingHotKeyCenter, slot: .windowRecording) { [weak self] in
            self?.updateWindowRecordingMenuShortcut()
        }
    }

    /// 应用新贴图快捷键
    func applyPinHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: pinHotKeyCenter, slot: .pin) { [weak self] in
            self?.updatePinMenuShortcut()
        }
    }

    /// 应用新历史截图快捷键
    func applyHistoryHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: historyHotKeyCenter, slot: .history) { [weak self] in
            self?.updateHistoryMenuShortcut()
        }
    }

    /// 应用新 OCR 快捷键
    func applyOCRHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: ocrHotKeyCenter, slot: .ocr) { [weak self] in
            self?.updateOCRMenuShortcut()
        }
    }

    /// 应用新取色快捷键
    func applyColorPickerHotKey(_ config: HotKeyConfig) -> HotKeyApplyFailure? {
        applyHotKeyConfig(config, center: colorPickerHotKeyCenter, slot: .colorPicker) { [weak self] in
            self?.updateColorPickerMenuShortcut()
        }
    }

    /// 恢复默认工具样式：清掉持久化，并让当前还开着的截图遮罩立即用回默认样式
    func resetToolStyles() {
        ToolStyleStore.clearPersistence()
        UsageHistoryStore.clearPersistence()
        captureFlow.resetToolStyles()
    }

    // MARK: - 首次启动引导 / 诊断信息

    /// 弹欢迎引导窗（首次启动自动弹；菜单「显示引导」手动弹）
    /// 窗口跑在 ui-helper 子进程里（同设置窗）；引导里的「打开设置…」也在 helper 内直接切到「通用」页
    func showFirstLaunchGuide() {
        UIHelperClient.shared.openGuide()
    }

    @objc func menuShowGuide() {
        DispatchQueue.main.async { [weak self] in
            self?.showFirstLaunchGuide()
        }
    }
}
