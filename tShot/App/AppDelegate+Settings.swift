import Cocoa

// 设置窗口 / 首次启动引导 / 诊断信息 / 热键与工具样式的应用
extension AppDelegate {
    // MARK: - 设置 / 快捷键

    @objc func openSettings() {
        if settingsController == nil {
            let controller = SettingsWindowController(
                currentCaptureConfig: { [weak self] in self?.hotKeyCenter.config ?? .defaultValue },
                currentFullScreenConfig: { [weak self] in self?.fullScreenHotKeyCenter.config ?? .fullScreenDefaultValue },
                currentWindowConfig: { [weak self] in self?.windowHotKeyCenter.config ?? .windowDefaultValue },
                currentRecordingConfig: { [weak self] in self?.recordingHotKeyCenter.config ?? .recordingDefaultValue },
                currentFullScreenRecordingConfig: { [weak self] in self?.fullScreenRecordingHotKeyCenter.config ?? .fullScreenRecordingDefaultValue },
                currentWindowRecordingConfig: { [weak self] in self?.windowRecordingHotKeyCenter.config ?? .windowRecordingDefaultValue },
                currentPinConfig: { [weak self] in self?.pinHotKeyCenter.config ?? .pinDefaultValue },
                currentHistoryConfig: { [weak self] in self?.historyHotKeyCenter.config ?? .historyDefaultValue },
                currentOCRConfig: { [weak self] in self?.ocrHotKeyCenter.config ?? .ocrDefaultValue },
                currentColorPickerConfig: { [weak self] in self?.colorPickerHotKeyCenter.config ?? .colorPickerDefaultValue },
                onRecordingStateChange: { [weak self] recording in
                    guard let self else { return }
                    if recording {
                        // 录新快捷键时所有热键都先停用，避免按到旧组合直接触发截图/全屏/窗口/录屏/贴图/历史/OCR
                        self.hotKeyCenter.suspend()
                        self.fullScreenHotKeyCenter.suspend()
                        self.windowHotKeyCenter.suspend()
                        self.recordingHotKeyCenter.suspend()
                        self.fullScreenRecordingHotKeyCenter.suspend()
                        self.windowRecordingHotKeyCenter.suspend()
                        self.pinHotKeyCenter.suspend()
                        self.historyHotKeyCenter.suspend()
                        self.ocrHotKeyCenter.suspend()
                        self.colorPickerHotKeyCenter.suspend()
                    } else {
                        self.hotKeyCenter.register()
                        self.fullScreenHotKeyCenter.register()
                        self.windowHotKeyCenter.register()
                        self.recordingHotKeyCenter.register()
                        self.fullScreenRecordingHotKeyCenter.register()
                        self.windowRecordingHotKeyCenter.register()
                        self.pinHotKeyCenter.register()
                        self.historyHotKeyCenter.register()
                        self.ocrHotKeyCenter.register()
                        self.colorPickerHotKeyCenter.register()
                    }
                },
                onCaptureConfigChange: { [weak self] config in
                    self?.applyHotKey(config)
                },
                onFullScreenConfigChange: { [weak self] config in
                    self?.applyFullScreenHotKey(config)
                },
                onWindowConfigChange: { [weak self] config in
                    self?.applyWindowHotKey(config)
                },
                onRecordingConfigChange: { [weak self] config in
                    self?.applyRecordingHotKey(config)
                },
                onFullScreenRecordingConfigChange: { [weak self] config in
                    self?.applyFullScreenRecordingHotKey(config)
                },
                onWindowRecordingConfigChange: { [weak self] config in
                    self?.applyWindowRecordingHotKey(config)
                },
                onPinConfigChange: { [weak self] config in
                    self?.applyPinHotKey(config)
                },
                onHistoryConfigChange: { [weak self] config in
                    self?.applyHistoryHotKey(config)
                },
                onOCRConfigChange: { [weak self] config in
                    self?.applyOCRHotKey(config)
                },
                onColorPickerConfigChange: { [weak self] config in
                    self?.applyColorPickerHotKey(config)
                },
                onResetToolStyles: { [weak self] in
                    self?.resetToolStyles()
                }
            )
            settingsController = controller
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    /// 应用新全局热键：注册成功才落盘 + 刷新菜单；失败（被别的 App 占用等）由 HotKeyCenter 回滚到旧配置，
    /// 不保存，返回给录制框显示的红字提示（nil = 成功）
    private func applyHotKeyConfig(_ config: HotKeyConfig,
                                   center: HotKeyCenter,
                                   slot: HotKeySlot,
                                   refreshMenu: () -> Void) -> String? {
        guard center.update(config).isRegistered else {
            return HotKeyApply.failureMessage(for: config)
        }
        config.save(slot: slot)
        refreshMenu()
        return nil
    }

    func applyHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: hotKeyCenter, slot: .capture) { [weak self] in
            self?.updateCaptureMenuShortcut()
        }
    }

    /// 应用新全屏截图快捷键
    func applyFullScreenHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: fullScreenHotKeyCenter, slot: .fullScreen) { [weak self] in
            self?.updateFullScreenMenuShortcut()
        }
    }

    /// 应用新窗口截图快捷键
    func applyWindowHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: windowHotKeyCenter, slot: .window) { [weak self] in
            self?.updateWindowMenuShortcut()
        }
    }

    /// 应用新录屏快捷键
    func applyRecordingHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: recordingHotKeyCenter, slot: .recording) { [weak self] in
            self?.updateRecordingMenuShortcut()
        }
    }

    /// 应用新全屏录屏快捷键
    func applyFullScreenRecordingHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: fullScreenRecordingHotKeyCenter, slot: .fullScreenRecording) { [weak self] in
            self?.updateFullScreenRecordingMenuShortcut()
        }
    }

    /// 应用新窗口录屏快捷键
    func applyWindowRecordingHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: windowRecordingHotKeyCenter, slot: .windowRecording) { [weak self] in
            self?.updateWindowRecordingMenuShortcut()
        }
    }

    /// 应用新贴图快捷键
    func applyPinHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: pinHotKeyCenter, slot: .pin) { [weak self] in
            self?.updatePinMenuShortcut()
        }
    }

    /// 应用新历史截图快捷键
    func applyHistoryHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: historyHotKeyCenter, slot: .history) { [weak self] in
            self?.updateHistoryMenuShortcut()
        }
    }

    /// 应用新 OCR 快捷键
    func applyOCRHotKey(_ config: HotKeyConfig) -> String? {
        applyHotKeyConfig(config, center: ocrHotKeyCenter, slot: .ocr) { [weak self] in
            self?.updateOCRMenuShortcut()
        }
    }

    /// 应用新取色快捷键
    func applyColorPickerHotKey(_ config: HotKeyConfig) -> String? {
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
    func showFirstLaunchGuide() {
        if guideController == nil {
            let controller = FirstLaunchGuideWindowController(
                capture: hotKeyCenter.config,
                fullScreen: fullScreenHotKeyCenter.config,
                window: windowHotKeyCenter.config,
                recording: recordingHotKeyCenter.config,
                fullScreenRecording: fullScreenRecordingHotKeyCenter.config,
                windowRecording: windowRecordingHotKeyCenter.config,
                pin: pinHotKeyCenter.config,
                history: historyHotKeyCenter.config,
                ocr: ocrHotKeyCenter.config,
                colorPicker: colorPickerHotKeyCenter.config,
                onOpenSettings: { [weak self] in self?.openSettingsFromGuide() },
                onClose: { [weak self] in self?.guideController = nil }
            )
            guideController = controller
        }
        guideController?.present()
    }

    /// 首次引导里的「打开设置…」：打开设置窗口并定位到「通用」（状态栏图标开关所在页）
    func openSettingsFromGuide() {
        openSettings()
        settingsController?.switchPage(to: .general)
    }

    @objc func menuShowGuide() {
        DispatchQueue.main.async { [weak self] in
            self?.showFirstLaunchGuide()
        }
    }

    /// 「拷贝诊断信息」：把版本 / 系统 / 权限 / 热键 / 各项配置现状拼成纯文本拷到剪贴板
    @objc func menuCopyDiagnostics() {
        let text = DiagnosticsReport.text(diagnosticsInput())
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func diagnosticsInput() -> DiagnosticsReport.Input {
        let info = Bundle.main.infoDictionary
        let preferences = OutputPreferencesStore.load()
        var input = DiagnosticsReport.Input()
        input.appVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        input.build = info?["CFBundleVersion"] as? String ?? "1"
        input.macOSVersion = ProcessInfo.processInfo.operatingSystemVersionString
        input.language = L10n.languageName(for: L10n.effectiveLanguage)
        input.screenRecordingGranted = ScreenPermission.isGranted
        input.capture = hotKeyCenter.config
        input.fullScreen = fullScreenHotKeyCenter.config
        input.window = windowHotKeyCenter.config
        input.recording = recordingHotKeyCenter.config
        input.fullScreenRecording = fullScreenRecordingHotKeyCenter.config
        input.windowRecording = windowRecordingHotKeyCenter.config
        input.pin = pinHotKeyCenter.config
        input.history = historyHotKeyCenter.config
        input.ocr = ocrHotKeyCenter.config
        input.colorPicker = colorPickerHotKeyCenter.config
        input.ocrAccuracy = OCROptionsStore.title(for: OCROptionsStore.load())
        input.colorFormat = ColorCopyFormatStore.load().shortName
        input.shelfCount = ShelfStore().entries().count
        input.shelfMaxCount = ShelfStore.loadMaxCount()
        input.pinCount = PinManager.shared.count
        input.confirmAction = preferences.confirmAction
        input.autoSaveEnabled = preferences.autoSaveEnabled
        input.autoSaveDirectory = OutputPreferencesStore.displayPath(preferences)
        input.imageFormat = preferences.imageFormat.displayName
        input.imageQuality = preferences.imageQuality.title
        let recordingOutput = RecordingOutputPreferencesStore.load()
        input.recordingSaveBehavior = recordingOutput.saveBehavior.shortTitle
        input.recordingDirectory = RecordingOutputPreferencesStore.displayPath(recordingOutput)
        input.recordingVideoFormat = recordingOutput.formatSummary
        input.launchAtLogin = LaunchAtLoginService.state
        return input
    }
}
