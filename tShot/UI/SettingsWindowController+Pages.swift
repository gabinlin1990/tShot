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
        case .annotate:
            renderPage(annotationSections())
        case .ocr:
            renderPage(ocrSections())
        }
        scrollToTop()
    }

    // MARK: - 排版工具

    private func renderPage(_ specs: [SettingsSectionSpec]) {
        let clipSize = scrollView.contentSize
        let pageWidth = clipSize.width
        let sectionWidth = pageWidth - Self.sideMargin * 2
        let sectionsHeight = specs.reduce(0) { $0 + $1.height }
            + Self.cardGap * CGFloat(max(specs.count - 1, 0))
        let totalHeight = Self.topMargin + sectionsHeight + Self.bottomMargin
        let documentHeight = max(totalHeight, clipSize.height)
        documentView.frame = NSRect(x: 0, y: 0, width: pageWidth, height: documentHeight)

        var cursorTop = documentHeight - Self.topMargin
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
            }
        ]
    }

    // MARK: - 快捷键：截图 / 录屏 / 贴图

    private func shortcutSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("全局快捷键", "Global Shortcuts"), height: 188) { section, width in
                let rows: [(title: String, recorder: HotKeyRecorderView, resetAction: Selector, resetTitle: String)] = [
                    (L10n.t("截图", "Capture"), self.captureRecorder, #selector(self.resetCaptureToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("录屏", "Recording"), self.recordingRecorder, #selector(self.resetRecordingToDefault), L10n.t("恢复默认", "Default")),
                    (L10n.t("贴图", "Pin"), self.pinRecorder, #selector(self.resetPinToDefault), L10n.t("恢复默认", "Default"))
                ]
                for (index, row) in rows.enumerated() {
                    let y = 124 - CGFloat(index) * 36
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

    // MARK: - 截图：输出 / 截图暂存

    private func captureSections() -> [SettingsSectionSpec] {
        [
            SettingsSectionSpec(title: L10n.t("输出", "Output"), height: 150) { section, width in
                let confirmLabel = self.makeLabel(L10n.t("确认动作", "Confirm action"))
                confirmLabel.frame = NSRect(x: 0, y: 94, width: 110, height: 18)
                section.addSubview(confirmLabel)

                self.confirmActionPopup.frame = NSRect(x: 118, y: 90, width: 200, height: 26)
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
                autoSave.title = L10n.t("每次确认（手动保存除外）额外自动保存一份 PNG",
                                        "Also auto-save a PNG on every confirm (except manual save)")
                autoSave.frame = NSRect(x: 0, y: 60, width: width, height: 24)
                autoSave.state = currentPreferences.autoSaveEnabled ? .on : .off
                autoSave.target = self
                autoSave.action = #selector(self.autoSaveToggled)
                section.addSubview(autoSave)

                let pathLabel = NSTextField(labelWithString: "")
                pathLabel.frame = NSRect(x: 0, y: 40, width: width, height: 16)
                pathLabel.font = NSFont.systemFont(ofSize: 11)
                pathLabel.textColor = .secondaryLabelColor
                pathLabel.lineBreakMode = .byTruncatingMiddle
                section.addSubview(pathLabel)
                self.autoSavePathLabel = pathLabel

                let chooseDirectory = self.makeResetButton(title: L10n.t("选择目录…", "Choose Folder…"),
                                                          action: #selector(self.chooseAutoSaveDirectory))
                chooseDirectory.frame = NSRect(x: 0, y: 10, width: 130, height: 26)
                section.addSubview(chooseDirectory)

                let resetDirectory = self.makeResetButton(title: L10n.t("恢复默认目录", "Reset Folder"),
                                                         action: #selector(self.resetAutoSaveDirectory))
                resetDirectory.frame = NSRect(x: 138, y: 10, width: 130, height: 26)
                section.addSubview(resetDirectory)
                self.autoSaveResetButton = resetDirectory
                self.refreshAutoSavePathLabel()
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

    // MARK: - OCR：识别精度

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
                    "截图选区后按 \(ocrKey) 或点工具栏 OCR 按钮识别；结果浮窗可复制。",
                    "In a capture selection press \(ocrKey) or click the OCR toolbar button; copy from the result panel."
                ))
                hint.frame = NSRect(x: 0, y: 10, width: width, height: 30)
                section.addSubview(hint)
            }
        ]
    }
}
