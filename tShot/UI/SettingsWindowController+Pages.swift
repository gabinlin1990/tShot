import Cocoa

// 设置窗口各分区的表单内容。
// 新功能要加配置：优先挂到已有分区的页里（追加一个 SettingsSectionSpec）；
// 独立成类再在 SettingsPage 加 case + 这里的 switch 接一页。
// 每页用「分区标题 + 细分隔线 + 若干行」的简洁排版，不做图标 / 插画 / 卡片。

private struct SettingsSectionSpec {
    let title: String
    let height: CGFloat
    let build: (SettingsSectionView, CGFloat) -> Void
}

extension SettingsWindowController {
    /// 重建当前分区的表单（切换分区 / 切换语言共用）
    func buildPage(_ page: SettingsPage) {
        cancelHotKeyRecording()
        documentView.subviews.forEach { $0.removeFromSuperview() }
        styleResetButton = nil
        autoSavePathLabel = nil
        autoSaveResetButton = nil
        imageFormatHelpButton = nil
        recordingPathLabel = nil
        recordingResetButton = nil
        videoFormatHelpButton = nil
        gifSampleRateLabel = nil
        gifSampleRateHelpButton = nil
        launchAtLoginHint = nil
        shortcutRecorders.removeAll()
        shortcutResetButtons.removeAll()

        switch page {
        case .general:
            renderPage(generalSections())
        case .shortcuts:
            renderPage(shortcutSections())
        case .capture:
            renderPage(captureSections())
        case .recording:
            renderPage(recordingOutputSections())
        case .annotate:
            renderPage(annotationSections())
        case .ocr:
            renderPage(ocrSections())
        }
        scrollToTop()
        fadeInPage()
    }

    /// 切页 / 换语言重建后轻微淡入（换页不再硬切；减弱动态效果时直接显示）
    private func fadeInPage() {
        let duration = PanelStyle.effectiveDuration(0.12)
        guard duration > 0 else {
            documentView.alphaValue = 1
            return
        }
        documentView.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            documentView.animator().alphaValue = 1
        }
    }

    // MARK: - 排版工具

    private func renderPage(_ specs: [SettingsSectionSpec]) {
        let clipSize = scrollView.contentSize
        let pageWidth = clipSize.width
        let sectionWidth = pageWidth - Self.sideMargin * 2
        let headerHeight: CGFloat = 44
        let headerGap: CGFloat = 14
        let sectionsHeight = specs.reduce(0) { $0 + $1.height }
            + Self.cardGap * CGFloat(max(specs.count - 1, 0))
        let totalHeight = Self.topMargin + headerHeight + headerGap + sectionsHeight + Self.bottomMargin
        let documentHeight = max(totalHeight, clipSize.height)
        documentView.frame = NSRect(x: 0, y: 0, width: pageWidth, height: documentHeight)

        let header = SettingsPageHeaderView(
            frame: NSRect(x: Self.sideMargin, y: documentHeight - Self.topMargin - headerHeight,
                          width: sectionWidth, height: headerHeight),
            title: selectedPage.title,
            subtitle: selectedPage.subtitle
        )
        documentView.addSubview(header)

        var cursorTop = documentHeight - Self.topMargin - headerHeight - headerGap
        for spec in specs {
            let section = SettingsSectionView(
                frame: NSRect(x: Self.sideMargin, y: cursorTop - spec.height,
                              width: sectionWidth, height: spec.height),
                title: spec.title
            )
            documentView.addSubview(section)
            spec.build(section, sectionWidth)
            cursorTop -= spec.height + Self.cardGap
        }
    }

    private func makeLabel(_ text: String, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: weight)
        return label
    }

    private func makeHint(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        return label
    }

    private func makeResetButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    /// 文件类型旁的国际化问号说明按钮（悬停显示 tooltip，读屏器也朗读同一段说明）
    private func makeHelpButton(_ helpText: String) -> NSButton {
        let button = NSButton(title: "", target: nil, action: nil)
        button.bezelStyle = .helpButton
        button.toolTip = helpText
        button.setAccessibilityLabel(helpText)
        button.setAccessibilityHelp(helpText)
        return button
    }

    // MARK: - 通用：语言 / 状态栏 / 启动

    private func generalSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("语言", "Language"), height: 70) { section, _ in
                let label = self.makeLabel(L10n.t("界面语言", "Interface language"))
                label.frame = NSRect(x: 0, y: 14, width: 110, height: 18)
                section.addSubview(label)

                self.languagePopup.frame = NSRect(x: 118, y: 10, width: 200, height: 26)
                self.languagePopup.removeAllItems()
                for lang in AppLanguage.allCases {
                    self.languagePopup.addItem(withTitle: lang.displayName)
                }
                if let index = AppLanguage.allCases.firstIndex(of: L10n.language) {
                    self.languagePopup.selectItem(at: index)
                }
                self.languagePopup.target = self
                self.languagePopup.action = #selector(self.languageChanged)
                section.addSubview(self.languagePopup)
            },
            SettingsSectionSpec(title: L10n.t("状态栏", "Menu Bar"), height: 102) { section, width in
                let checkbox = self.statusBarCheckbox
                checkbox.title = L10n.t("在状态栏显示 tShot 图标", "Show tShot icon in the menu bar")
                checkbox.frame = NSRect(x: 0, y: 44, width: width, height: 24)
                checkbox.state = StatusBarVisibility.showsIcon ? .on : .off
                checkbox.target = self
                checkbox.action = #selector(self.statusBarVisibilityChanged)
                section.addSubview(checkbox)

                let hint = self.makeHint(L10n.t(
                    "默认隐藏（用快捷键即可，双击 App 图标也能打开本设置）；录制时的红色停止按钮是独立状态项，不受这里影响。",
                    "Hidden by default (shortcuts still work; double-click the app icon to open Settings). The red stop button while recording is a separate item and is not affected."
                ))
                hint.frame = NSRect(x: 0, y: 8, width: width, height: 32)
                section.addSubview(hint)
            },
            SettingsSectionSpec(title: L10n.t("启动", "Startup"), height: 102) { section, width in
                let checkbox = self.launchAtLoginCheckbox
                checkbox.title = L10n.t("登录 macOS 后自动启动 tShot", "Launch tShot at login")
                checkbox.frame = NSRect(x: 0, y: 44, width: width, height: 24)
                checkbox.target = self
                checkbox.action = #selector(self.launchAtLoginToggled)
                section.addSubview(checkbox)

                let hint = self.makeHint("")
                hint.frame = NSRect(x: 0, y: 8, width: width, height: 32)
                section.addSubview(hint)
                self.launchAtLoginHint = hint
                self.refreshLaunchAtLogin()
            },
            SettingsSectionSpec(title: L10n.t("更新", "Updates"), height: 94) { section, width in
                let versionLabel = self.makeLabel(L10n.t("当前版本 \(self.appVersionText)",
                                                         "Current version \(self.appVersionText)"))
                versionLabel.frame = NSRect(x: 0, y: 34, width: 220, height: 18)
                section.addSubview(versionLabel)

                let checkButton = self.makeResetButton(title: L10n.t("检查更新…", "Check for Updates…"),
                                                       action: #selector(self.checkForUpdatesFromSettings))
                checkButton.frame = NSRect(x: 230, y: 30, width: 130, height: 26)
                section.addSubview(checkButton)

                let hint = self.makeHint(L10n.t(
                    "启动后 24 小时内最多自动检查一次；也可以随时在这里手动检查。",
                    "Checks automatically at most once every 24 hours after launch; you can also check manually here."
                ))
                hint.frame = NSRect(x: 0, y: 4, width: width, height: 20)
                section.addSubview(hint)
            }
        ]
    }

    // MARK: - 快捷键：截图 / 全屏截图 / 窗口截图 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色

    private func shortcutSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("全局快捷键", "Global Shortcuts"), height: 368) { section, width in
                let rows: [(title: String, recorder: HotKeyRecorderView, resetAction: Selector, resetTitle: String)] = [
                    (L10n.t("截图", "Capture"), self.captureRecorder, #selector(self.resetCaptureToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("全屏截图", "Full Screen"), self.fullScreenRecorder, #selector(self.resetFullScreenToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("窗口截图", "Window"), self.windowRecorder, #selector(self.resetWindowToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("录屏", "Recording"), self.recordingRecorder, #selector(self.resetRecordingToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("贴图", "Pin"), self.pinRecorder, #selector(self.resetPinToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("历史截图", "History"), self.historyRecorder, #selector(self.resetHistoryToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("文字识别", "OCR"), self.ocrRecorder, #selector(self.resetOCRToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("取色", "Color picker"), self.colorPickerRecorder, #selector(self.resetColorPickerToDefault), L10n.t("恢复默认", "Default"))
                ]
                for (index, row) in rows.enumerated() {
                    let y = 304 - CGFloat(index) * 36
                    let label = self.makeLabel(row.title)
                    label.frame = NSRect(x: 0, y: y + 6, width: 110, height: 18)
                    section.addSubview(label)

                    row.recorder.frame = NSRect(x: 118, y: y, width: 190, height: 30)
                    section.addSubview(row.recorder)

                    let reset = self.makeResetButton(title: row.resetTitle, action: row.resetAction)
                    reset.frame = NSRect(x: 320, y: y + 1, width: 100, height: 28)
                    section.addSubview(reset)
                }

                let hint = self.makeHint(L10n.t(
                    "点击录制框后按新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），Esc 取消；与其它槽位冲突会拒绝保存。",
                    "Click a box then press the new combination (must include ⌘ / ⌥ / ⌃); Esc cancels. Conflicts with another slot are rejected."
                ))
                hint.frame = NSRect(x: 0, y: 10, width: width, height: 34)
                section.addSubview(hint)
            }
        ]
    }

    // MARK: - 截图：输出（保存行为 / 目录 / 图片格式与质量） / 截图暂存

    private func captureSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("截图内容", "Capture Content"), height: 102) { section, width in
                let checkbox = self.showsCursorCheckbox
                checkbox.title = L10n.t("截图时把鼠标指针画进画面",
                                        "Include the mouse pointer in screenshots")
                checkbox.frame = NSRect(x: 0, y: 44, width: width, height: 24)
                checkbox.state = OutputPreferencesStore.load().showsCursorInCapture ? .on : .off
                checkbox.target = self
                checkbox.action = #selector(self.showsCursorToggled)
                section.addSubview(checkbox)

                let hint = self.makeHint(L10n.t(
                    "默认不拍光标（与旧版一致）。开启后选区 / 跨屏 / 全屏 / 窗口 / 延时 / 重复上次选区都会带上系统光标；长截图滚动拼接期间仍不拍（光标会被当成画面变化）。录屏的光标开关是独立设置。",
                    "Off by default (same as before). When on, selection, cross-screen, full screen, window, delayed and repeat-last captures include the system cursor; long scrolling captures still leave it out (the cursor would count as content change). The recording cursor toggle is separate."
                ))
                hint.frame = NSRect(x: 0, y: 8, width: width, height: 34)
                section.addSubview(hint)
            },
            SettingsSectionSpec(title: L10n.t("文件名模板", "File Name Template"), height: 122) { section, width in
                let templateLabel = self.makeLabel(L10n.t("模板", "Template"))
                templateLabel.frame = NSRect(x: 0, y: 78, width: 110, height: 18)
                section.addSubview(templateLabel)

                self.fileNameTemplateField.frame = NSRect(x: 118, y: 74, width: width - 118, height: 24)
                self.fileNameTemplateField.font = NSFont.systemFont(ofSize: 12)
                self.fileNameTemplateField.placeholderString = FileNameTemplate.defaultTemplate
                self.fileNameTemplateField.stringValue = OutputPreferencesStore.load().fileNameTemplate ?? ""
                self.fileNameTemplateField.delegate = self
                section.addSubview(self.fileNameTemplateField)

                let hint = self.makeHint(FileNameTemplate.placeholdersHint())
                hint.maximumNumberOfLines = 3
                hint.frame = NSRect(x: 0, y: 8, width: width, height: 56)
                section.addSubview(hint)
            },
            SettingsSectionSpec(title: L10n.t("输出", "Output"), height: 280) { section, width in
                let confirmLabel = self.makeLabel(L10n.t("默认保存行为", "Save behavior"))
                confirmLabel.frame = NSRect(x: 0, y: 220, width: 110, height: 18)
                section.addSubview(confirmLabel)

                self.confirmActionPopup.frame = NSRect(x: 118, y: 216, width: 230, height: 26)
                self.confirmActionPopup.removeAllItems()
                for action in ConfirmAction.allCases {
                    self.confirmActionPopup.addItem(withTitle: action.title)
                }
                let currentPreferences = OutputPreferencesStore.load()
                if let index = ConfirmAction.allCases.firstIndex(of: currentPreferences.confirmAction) {
                    self.confirmActionPopup.selectItem(at: index)
                }
                self.confirmActionPopup.target = self
                self.confirmActionPopup.action = #selector(self.confirmActionChanged)
                section.addSubview(self.confirmActionPopup)

                let autoSave = self.autoSaveCheckbox
                autoSave.title = L10n.t("每次确认（手动保存除外）额外自动保存一份到默认目录",
                                        "Also auto-save a copy to the default folder on every confirm (except manual save)")
                autoSave.frame = NSRect(x: 0, y: 182, width: width, height: 24)
                autoSave.state = currentPreferences.autoSaveEnabled ? .on : .off
                autoSave.target = self
                autoSave.action = #selector(self.autoSaveToggled)
                section.addSubview(autoSave)

                let pathLabel = PathTextField(labelWithString: "")
                pathLabel.frame = NSRect(x: 0, y: 164, width: width, height: 16)
                pathLabel.font = NSFont.systemFont(ofSize: 11)
                pathLabel.textColor = .secondaryLabelColor
                pathLabel.lineBreakMode = .byTruncatingMiddle
                section.addSubview(pathLabel)
                self.autoSavePathLabel = pathLabel

                let chooseDirectory = self.makeResetButton(title: L10n.t("选择目录…", "Choose Folder…"),
                                                          action: #selector(self.chooseAutoSaveDirectory))
                chooseDirectory.frame = NSRect(x: 0, y: 132, width: 130, height: 26)
                section.addSubview(chooseDirectory)

                let resetDirectory = self.makeResetButton(title: L10n.t("恢复默认目录", "Reset Folder"),
                                                         action: #selector(self.resetAutoSaveDirectory))
                resetDirectory.frame = NSRect(x: 138, y: 132, width: 130, height: 26)
                section.addSubview(resetDirectory)
                self.autoSaveResetButton = resetDirectory
                self.refreshAutoSavePathLabel()

                let formatLabel = self.makeLabel(L10n.t("图片格式", "Image format"))
                formatLabel.frame = NSRect(x: 0, y: 90, width: 110, height: 18)
                section.addSubview(formatLabel)

                self.imageFormatPopup.frame = NSRect(x: 118, y: 86, width: 120, height: 26)
                self.imageFormatPopup.removeAllItems()
                for format in ImageFormat.allCases {
                    self.imageFormatPopup.addItem(withTitle: format.displayName)
                }
                self.imageFormatPopup.target = self
                self.imageFormatPopup.action = #selector(self.imageFormatChanged)
                section.addSubview(self.imageFormatPopup)

                let helpButton = self.makeHelpButton(currentPreferences.imageFormat.helpText)
                helpButton.frame = NSRect(x: 246, y: 89, width: 20, height: 20)
                section.addSubview(helpButton)
                self.imageFormatHelpButton = helpButton

                let qualityLabel = self.makeLabel(L10n.t("图片质量", "Image quality"))
                qualityLabel.frame = NSRect(x: 0, y: 52, width: 110, height: 18)
                section.addSubview(qualityLabel)

                self.imageQualityPopup.frame = NSRect(x: 118, y: 48, width: 200, height: 26)
                self.imageQualityPopup.removeAllItems()
                for quality in ImageQuality.allCases {
                    self.imageQualityPopup.addItem(withTitle: quality.title)
                }
                self.imageQualityPopup.target = self
                self.imageQualityPopup.action = #selector(self.imageQualityChanged)
                section.addSubview(self.imageQualityPopup)
                self.refreshImageFormatControls()

                let qualityHint = self.makeHint(L10n.t(
                    "PNG / TIFF 固定为无损，不需要质量档位；JPEG / HEIC 使用质量档位。",
                    "PNG / TIFF are always lossless and ignore quality; JPEG / HEIC use the quality level."
                ))
                qualityHint.frame = NSRect(x: 0, y: 8, width: width, height: 32)
                section.addSubview(qualityHint)
            },
            SettingsSectionSpec(title: L10n.t("延时截图", "Capture Delay"), height: 96) { section, width in
                let delayLabel = self.makeLabel(L10n.t("按下后等待", "Wait before capture"))
                delayLabel.frame = NSRect(x: 0, y: 50, width: 110, height: 18)
                section.addSubview(delayLabel)

                self.captureDelayPopup.frame = NSRect(x: 118, y: 46, width: 150, height: 26)
                self.captureDelayPopup.removeAllItems()
                for option in CaptureDelay.allCases {
                    self.captureDelayPopup.addItem(withTitle: option.menuTitle)
                }
                if let index = CaptureDelay.allCases.firstIndex(of: CaptureDelay.load()) {
                    self.captureDelayPopup.selectItem(at: index)
                }
                self.captureDelayPopup.target = self
                self.captureDelayPopup.action = #selector(self.captureDelayChanged)
                section.addSubview(self.captureDelayPopup)

                let delayHint = self.makeHint(L10n.t(
                    "用于截 hover 菜单、下拉框等；倒计时浮窗期间再按一次截图热键或点击浮窗可取消。",
                    "Useful for hover menus and popovers; press the capture hotkey again during the countdown to cancel."
                ))
                delayHint.frame = NSRect(x: 0, y: 8, width: width, height: 34)
                section.addSubview(delayHint)
            },
            SettingsSectionSpec(title: L10n.t("取色", "Color Picker"), height: 96) { section, width in
                let formatLabel = self.makeLabel(L10n.t("取色格式", "Color format"))
                formatLabel.frame = NSRect(x: 0, y: 50, width: 110, height: 18)
                section.addSubview(formatLabel)

                self.colorFormatPopup.frame = NSRect(x: 118, y: 46, width: 200, height: 26)
                self.colorFormatPopup.removeAllItems()
                for format in ColorValueFormat.allCases {
                    self.colorFormatPopup.addItem(withTitle: format.title)
                }
                if let index = ColorValueFormat.allCases.firstIndex(of: ColorCopyFormatStore.load()) {
                    self.colorFormatPopup.selectItem(at: index)
                }
                self.colorFormatPopup.target = self
                self.colorFormatPopup.action = #selector(self.colorFormatChanged)
                section.addSubview(self.colorFormatPopup)

                let formatHint = self.makeHint(L10n.t(
                    "选区遮罩按 C 复制、放大镜信息行与全局取色（默认 ⌥⌘C）都按这个格式输出：HEX / RGB / HSL。",
                    "The C shortcut in the capture mask, the magnifier readout and the global color picker (⌥⌘C by default) all copy in this format: HEX / RGB / HSL."
                ))
                formatHint.frame = NSRect(x: 0, y: 8, width: width, height: 34)
                section.addSubview(formatHint)
            },
            SettingsSectionSpec(title: L10n.t("截图暂存", "Screenshot Shelf"), height: 106) { section, width in
                let shelfLabel = self.makeLabel(L10n.t("最多保存", "Keep at most"))
                shelfLabel.frame = NSRect(x: 0, y: 50, width: 110, height: 18)
                section.addSubview(shelfLabel)

                self.shelfMaxPopup.frame = NSRect(x: 118, y: 46, width: 150, height: 26)
                self.shelfMaxPopup.removeAllItems()
                for count in ShelfStore.minMaxCount...ShelfStore.maxMaxCount {
                    self.shelfMaxPopup.addItem(withTitle: L10n.t("\(count) 张", "\(count) images"))
                }
                let currentMax = ShelfStore.loadMaxCount()
                self.shelfMaxPopup.selectItem(at: currentMax - ShelfStore.minMaxCount)
                self.shelfMaxPopup.target = self
                self.shelfMaxPopup.action = #selector(self.shelfMaxChanged)
                section.addSubview(self.shelfMaxPopup)

                let hint = self.makeHint(L10n.t(
                    "每次截图成功自动存入，最新在前，超出丢最旧；快捷键贴图默认贴最新一张。",
                    "Every successful capture is shelved automatically, newest first; the oldest is dropped past the limit. The pin shortcut pins the newest one."
                ))
                hint.frame = NSRect(x: 0, y: 10, width: width, height: 30)
                section.addSubview(hint)
            },
        ]
    }

    // MARK: - 录屏：输出（保存行为 / 目录 / 视频格式 / GIF 采样率）

    private func recordingOutputSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("录屏输出", "Recording Output"), height: 260) { section, width in
                let currentPreferences = RecordingOutputPreferencesStore.load()
                let behaviorLabel = self.makeLabel(L10n.t("默认保存行为", "Save behavior"))
                behaviorLabel.frame = NSRect(x: 0, y: 200, width: 110, height: 18)
                section.addSubview(behaviorLabel)

                self.recordingSaveBehaviorPopup.frame = NSRect(x: 118, y: 196, width: 230, height: 26)
                self.recordingSaveBehaviorPopup.removeAllItems()
                for behavior in RecordingSaveBehavior.allCases {
                    self.recordingSaveBehaviorPopup.addItem(withTitle: behavior.title)
                }
                if let index = RecordingSaveBehavior.allCases.firstIndex(of: currentPreferences.saveBehavior) {
                    self.recordingSaveBehaviorPopup.selectItem(at: index)
                }
                self.recordingSaveBehaviorPopup.target = self
                self.recordingSaveBehaviorPopup.action = #selector(self.recordingSaveBehaviorChanged)
                section.addSubview(self.recordingSaveBehaviorPopup)

                let pathLabel = PathTextField(labelWithString: "")
                pathLabel.frame = NSRect(x: 0, y: 174, width: width, height: 16)
                pathLabel.font = NSFont.systemFont(ofSize: 11)
                pathLabel.textColor = .secondaryLabelColor
                pathLabel.lineBreakMode = .byTruncatingMiddle
                section.addSubview(pathLabel)
                self.recordingPathLabel = pathLabel

                let chooseDirectory = self.makeResetButton(title: L10n.t("选择目录…", "Choose Folder…"),
                                                          action: #selector(self.chooseRecordingDirectory))
                chooseDirectory.frame = NSRect(x: 0, y: 142, width: 130, height: 26)
                section.addSubview(chooseDirectory)

                let resetDirectory = self.makeResetButton(title: L10n.t("恢复默认目录", "Reset Folder"),
                                                         action: #selector(self.resetRecordingDirectory))
                resetDirectory.frame = NSRect(x: 138, y: 142, width: 130, height: 26)
                section.addSubview(resetDirectory)
                self.recordingResetButton = resetDirectory
                self.refreshRecordingPathLabel()

                let formatLabel = self.makeLabel(L10n.t("视频格式", "Video format"))
                formatLabel.frame = NSRect(x: 0, y: 98, width: 110, height: 18)
                section.addSubview(formatLabel)

                self.videoFormatPopup.frame = NSRect(x: 118, y: 94, width: 120, height: 26)
                self.videoFormatPopup.removeAllItems()
                for format in VideoFormat.allCases {
                    self.videoFormatPopup.addItem(withTitle: format.displayName)
                }
                self.videoFormatPopup.target = self
                self.videoFormatPopup.action = #selector(self.videoFormatChanged)
                section.addSubview(self.videoFormatPopup)

                let helpButton = self.makeHelpButton(currentPreferences.videoFormat.helpText)
                helpButton.frame = NSRect(x: 246, y: 97, width: 20, height: 20)
                section.addSubview(helpButton)
                self.videoFormatHelpButton = helpButton

                let samplingLabel = self.makeLabel(L10n.t("采样率", "Sampling rate"))
                samplingLabel.frame = NSRect(x: 0, y: 58, width: 110, height: 18)
                section.addSubview(samplingLabel)
                self.gifSampleRateLabel = samplingLabel

                self.gifSampleRatePopup.frame = NSRect(x: 118, y: 54, width: 120, height: 26)
                self.gifSampleRatePopup.target = self
                self.gifSampleRatePopup.action = #selector(self.gifSampleRateChanged)
                section.addSubview(self.gifSampleRatePopup)

                let samplingHelp = self.makeHelpButton(currentPreferences.videoFormat.samplingRateHelpText ?? "")
                samplingHelp.frame = NSRect(x: 246, y: 57, width: 20, height: 20)
                section.addSubview(samplingHelp)
                self.gifSampleRateHelpButton = samplingHelp
                self.refreshVideoFormatControls()

                let hint = self.makeHint(L10n.t(
                    "「直接保存到目录」不弹预览/保存面板；「自行选择保存路径」保留预览小窗。帧率 / 清晰度 / 音量等采集参数在开始录屏时的控制条上现选；GIF 不含声音。",
                    "Save to Folder skips preview and prompts; Choose Save Location keeps the preview window. Frame rate, quality and audio are picked on the control bar when starting a recording; GIF has no audio."
                ))
                hint.frame = NSRect(x: 0, y: 10, width: width, height: 32)
                section.addSubview(hint)
            }
        ]
    }

    // MARK: - 标注：工具样式 + 工具区快捷键

    private func annotationSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("工具样式", "Tool Styles"), height: 188) { section, width in
                let colorLabel = self.makeLabel(L10n.t("颜色", "Color"), weight: .medium)
                colorLabel.frame = NSRect(x: 0, y: 136, width: 60, height: 18)
                section.addSubview(colorLabel)

                let colorHint = self.makeHint(L10n.t(
                    "每个工具的颜色在截图工具栏点选，自动记住（下次启动仍生效）。",
                    "Pick each tool's color in the capture toolbar; it is remembered across launches."
                ))
                colorHint.frame = NSRect(x: 0, y: 104, width: width, height: 30)
                section.addSubview(colorHint)

                let sizeLabel = self.makeLabel(L10n.t("大小", "Size"), weight: .medium)
                sizeLabel.frame = NSRect(x: 0, y: 78, width: 60, height: 18)
                section.addSubview(sizeLabel)

                let sizeHint = self.makeHint(L10n.t(
                    "线宽 / 字号 / 马赛克格子大小同样自动记住，在工具属性区拖滑块调整。",
                    "Line width / font size / mosaic block size are remembered too; adjust with the slider in the tool options."
                ))
                sizeHint.frame = NSRect(x: 0, y: 46, width: width, height: 30)
                section.addSubview(sizeHint)

                let resetButton = self.makeResetButton(title: L10n.t("恢复默认工具样式", "Reset tool styles"),
                                                       action: #selector(self.resetToolStyles))
                resetButton.frame = NSRect(x: 0, y: 10, width: 150, height: 28)
                section.addSubview(resetButton)
                self.styleResetButton = resetButton
            },
            shortcutEditorSection(title: L10n.t("工具区快捷键 · 工具", "Tool Area Shortcuts · Tools"),
                                  commands: SelectionShortcuts.toolCommands),
            shortcutEditorSection(
                title: L10n.t("工具区快捷键 · 操作", "Tool Area Shortcuts · Actions"),
                commands: SelectionShortcuts.actionCommands,
                footer: L10n.t("点击键位后按下新快捷键（可无修饰键），Esc 取消；与其它命令冲突会拒绝保存。全局热键请在「快捷键」页录制。",
                               "Click a key to record a new shortcut (modifier optional); Esc cancels. Conflicts are rejected. Record global hotkeys on the Shortcuts page.")
            )
        ]
    }

    /// 可编辑快捷键表：键位来自 `SelectionShortcuts` 唯一事实源，这里只画键帽录制控件 + 重置按钮
    private func shortcutEditorSection(title: String,
                                       commands: [SelectionShortcuts.Command],
                                       footer: String? = nil) -> SettingsSectionSpec {
        let rowHeight: CGFloat = 32
        let topPadding: CGFloat = 10
        let bottomPadding: CGFloat = 10
        let footerHeight: CGFloat = footer == nil ? 0 : 40
        let height = SettingsSectionView.headerHeight + topPadding
            + CGFloat(commands.count) * rowHeight + bottomPadding + footerHeight
        return SettingsSectionSpec(title: title, height: height) { section, width in
            let contentTop = height - SettingsSectionView.headerHeight - topPadding
            let resetWidth: CGFloat = 64
            let recorderWidth: CGFloat = 160
            let titleWidth = max(width - resetWidth - recorderWidth - 16, 100)
            let resetX = width - resetWidth
            let recorderX = resetX - 8 - recorderWidth
            for (index, command) in commands.enumerated() {
                let rowY = contentTop - CGFloat(index + 1) * rowHeight + 3
                let titleLabel = self.makeLabel(SelectionShortcuts.title(for: command))
                titleLabel.lineBreakMode = .byTruncatingTail
                titleLabel.frame = NSRect(x: 0, y: rowY + 4, width: titleWidth, height: 18)
                section.addSubview(titleLabel)

                let recorder = SelectionShortcutRecorderView(command: command)
                recorder.frame = NSRect(x: recorderX, y: rowY, width: recorderWidth, height: 26)
                recorder.delegate = self
                section.addSubview(recorder)
                self.shortcutRecorders.append(recorder)

                let reset = self.makeResetButton(title: L10n.t("重置", "Reset"),
                                                 action: #selector(self.resetSelectionShortcut(_:)))
                reset.controlSize = .small
                reset.font = NSFont.systemFont(ofSize: 11)
                reset.frame = NSRect(x: resetX, y: rowY + 1, width: resetWidth, height: 24)
                reset.isEnabled = SelectionShortcuts.binding(for: command)
                    != SelectionShortcuts.defaultBindings[command]
                section.addSubview(reset)
                self.shortcutResetButtons.append((command, reset))
            }
            if let footer {
                let hint = self.makeHint(footer)
                hint.frame = NSRect(x: 0, y: 8, width: width - 124, height: 32)
                section.addSubview(hint)

                let resetAll = self.makeResetButton(title: L10n.t("全部恢复默认", "Reset All"),
                                                    action: #selector(self.resetAllSelectionShortcuts))
                resetAll.controlSize = .small
                resetAll.font = NSFont.systemFont(ofSize: 11)
                resetAll.frame = NSRect(x: width - 116, y: 10, width: 116, height: 24)
                section.addSubview(resetAll)
            }
        }
    }

    // MARK: - OCR：识别精度 / 运行依赖

    private func ocrSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("文字识别", "Text Recognition"), height: 108) { section, width in
                let levelLabel = self.makeLabel(L10n.t("识别精度", "Recognition accuracy"))
                levelLabel.frame = NSRect(x: 0, y: 52, width: 110, height: 18)
                section.addSubview(levelLabel)

                self.ocrLevelPopup.frame = NSRect(x: 118, y: 48, width: 210, height: 26)
                self.ocrLevelPopup.removeAllItems()
                for level in OCROptionsStore.selectableLevels {
                    self.ocrLevelPopup.addItem(withTitle: OCROptionsStore.title(for: level))
                }
                let currentLevel = OCROptionsStore.load()
                if let index = OCROptionsStore.selectableLevels.firstIndex(of: currentLevel) {
                    self.ocrLevelPopup.selectItem(at: index)
                }
                self.ocrLevelPopup.target = self
                self.ocrLevelPopup.action = #selector(self.ocrLevelChanged)
                section.addSubview(self.ocrLevelPopup)

                let ocrKey = SelectionShortcuts.displayString(for: .ocr)
                let hint = self.makeHint(L10n.t(
                    "截图选区后按 \(ocrKey) 或点工具栏按钮识别；全局 OCR 快捷键（默认 ⌥⌘O）直接框选识别。结果浮窗可复制。",
                    "Press \(ocrKey) or the toolbar button in a selection; the global OCR shortcut (⌥⌘O by default) captures and recognizes in one step. Copy from the result panel."
                ))
                hint.frame = NSRect(x: 0, y: 10, width: width, height: 30)
                section.addSubview(hint)
            },
            SettingsSectionSpec(title: L10n.t("运行依赖", "Runtime Dependency"), height: 176) { section, width in
                let current = ProcessInfo.processInfo.operatingSystemVersion
                let supported = OCRDependency.isSupported(current: current)
                let rows: [(label: String, value: String)] = [
                    (L10n.t("依赖库", "Library"), OCRDependency.libraryName),
                    (L10n.t("最低系统版本", "Minimum macOS"), "macOS \(OCRDependency.minimumOSVersionText)"),
                    (L10n.t("当前系统", "Current macOS"), "macOS \(OCRDependency.versionText(current))")
                ]
                for (index, row) in rows.enumerated() {
                    let y = 120 - CGFloat(index) * 24
                    let label = self.makeLabel(row.label)
                    label.frame = NSRect(x: 0, y: y, width: 110, height: 18)
                    section.addSubview(label)

                    let value = self.makeLabel(row.value)
                    value.frame = NSRect(x: 118, y: y, width: width - 118, height: 18)
                    section.addSubview(value)
                }

                let statusLabel = self.makeLabel(L10n.t("状态", "Status"))
                statusLabel.frame = NSRect(x: 0, y: 48, width: 110, height: 18)
                section.addSubview(statusLabel)

                let statusValue = self.makeLabel(
                    supported ? L10n.t("已满足", "Satisfied") : L10n.t("未满足：请升级 macOS", "Not satisfied: upgrade macOS"),
                    weight: .medium
                )
                statusValue.frame = NSRect(x: 118, y: 48, width: width - 118, height: 18)
                statusValue.textColor = supported ? .systemGreen : .systemOrange
                section.addSubview(statusValue)

                let hint = self.makeHint(L10n.t(
                    "使用系统自带 Vision.framework（本地离线，无需额外安装）。系统版本低于最低要求时，调用 OCR 会弹出升级提示。",
                    "Uses built-in Vision.framework (offline, no extra install). If macOS is older than the minimum, calling OCR shows an upgrade prompt."
                ))
                hint.frame = NSRect(x: 0, y: 4, width: width, height: 36)
                section.addSubview(hint)
            }
        ]
    }
}


/// 设置页顶部标题 + 副标题（区分当前分区，页面不再一上来只有分区小标题）
private final class SettingsPageHeaderView: NSView {
    private let title: String
    private let subtitle: String

    init(frame: NSRect, title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 20, weight: .bold),
            .foregroundColor: NSColor.labelColor,
            .kern: 0.2
        ]
        let titleSize = (title as NSString).size(withAttributes: titleAttrs)
        (title as NSString).draw(at: CGPoint(x: 0, y: bounds.maxY - titleSize.height),
                                 withAttributes: titleAttrs)
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let subSize = (subtitle as NSString).size(withAttributes: subAttrs)
        (subtitle as NSString).draw(at: CGPoint(x: 0, y: 2), withAttributes: subAttrs)
        _ = subSize
        // 页标题区底部分隔线（比下方分区线更淡）
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func accessibilityLabel() -> String? { title }
    override func accessibilityHelp() -> String? { subtitle }
}
