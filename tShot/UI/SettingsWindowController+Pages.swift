import Cocoa

// 设置窗口各分区的表单内容。
// 新功能要加配置：优先挂到已有分区的页里（往该分区的 builder 里 add 行）；
// 独立成类再在 SettingsPage 加 case + 这里的 switch 接一页。
// 版式：分区 = 标题（30pt）+ 自上而下自动堆叠的行；行高由 AppKit cell 按真实字体测量（文字换行越多行越高），
// 分区高度与页面高度统一交给 Domain/SettingsFormLayout 计算，不再手填 y 坐标 / 高度常量。
// 加行一律走 addPopupRow / addCheckboxRow / addHint / addLabelRow 等 helper。

/// 分区里的一行：测量好的高度 + 安装闭包（拿到该行的 Cocoa 矩形后摆控件）。
private struct SettingsSectionRow {
    let height: CGFloat
    let install: (SettingsSectionView, NSRect) -> Void
}

/// 一个分区：标题 + 已排好的行；高度 = SettingsFormLayout 按行高相加。
private struct SettingsSectionSpec {
    let title: String
    let rows: [SettingsSectionRow]

    var height: CGFloat {
        SettingsFormLayout.sectionHeight(rowHeights: rows.map(\.height))
    }

    /// 把行按槽位装进分区视图（槽位是「距分区顶边向下」，AppKit 是左下原点 → 翻 y）。
    func install(in section: SettingsSectionView) {
        let totalHeight = height
        let slots = SettingsFormLayout.rowSlots(rowHeights: rows.map(\.height))
        for (row, slot) in zip(rows, slots) {
            let rect = NSRect(x: 0, y: totalHeight - slot.bottom,
                              width: section.bounds.width, height: slot.height)
            row.install(section, rect)
        }
    }
}

/// 收集分区里的行（引用类型：页构建闭包里直接 append，行序即自上而下顺序）。
private final class SettingsSectionBuilder {
    let width: CGFloat
    private(set) var rows: [SettingsSectionRow] = []

    init(width: CGFloat) {
        self.width = width
    }

    func add(height: CGFloat, install: @escaping (SettingsSectionView, NSRect) -> Void) {
        rows.append(SettingsSectionRow(height: height, install: install))
    }
}

extension SettingsWindowController {
    /// 重建当前分区的表单（切换分区 / 切换语言共用）
    func buildPage(_ page: SettingsPage) {
        cancelHotKeyRecording()
        // 换页 / 重建 / 换语言：上一页在途的麦克风设备枚举结果作废（代次 +1），回来后直接丢弃
        invalidateMicrophoneLoad()
        documentView.subviews.forEach { $0.removeFromSuperview() }
        styleResetButton = nil
        usageRankingWindowLabel = nil
        autoSavePathLabel = nil
        autoSaveResetButton = nil
        exportDecorationPreview = nil
        imageFormatHelpButton = nil
        recordingPathLabel = nil
        recordingResetButton = nil
        videoFormatHelpButton = nil
        gifSampleRateLabel = nil
        gifSampleRateHelpButton = nil
        launchAtLoginHint = nil
        schemeRenameButton = nil
        schemeDeleteButton = nil
        shortcutRecorders.removeAll()
        shortcutResetButtons.removeAll()
        ocrLanguageCheckboxes.removeAll()

        let formWidth = max(scrollView.contentSize.width - SettingsFormLayout.pageSideMargin * 2, 200)
        let specs: [SettingsSectionSpec]
        switch page {
        case .general:
            specs = generalSections(width: formWidth)
        case .shortcuts:
            specs = shortcutSections(width: formWidth)
        case .capture:
            specs = captureSections(width: formWidth)
        case .recording:
            specs = recordingOutputSections(width: formWidth)
        case .annotate:
            specs = annotationSections(width: formWidth)
        case .ocr:
            specs = ocrSections(width: formWidth)
        }
        renderPage(specs, page: page)
        if page == .shortcuts {
            // 方案下拉当前项 / 按钮可用态 / 逐行冲突标红（页面刚重建，按最新状态刷新）
            refreshSchemeControls()
            refreshSchemeConflictMarks()
        }
        if page == .recording {
            // 页面已用已知/占位条目画完，再发起后台麦克风设备枚举（首次冷调用 ~100–140ms，不占切页时间）
            startMicrophoneDeviceLoad()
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

    private func renderPage(_ specs: [SettingsSectionSpec], page: SettingsPage) {
        let clipSize = scrollView.contentSize
        let pageWidth = clipSize.width
        let sectionWidth = pageWidth - SettingsFormLayout.pageSideMargin * 2

        let sectionHeights = specs.map(\.height)
        let documentHeight = max(SettingsFormLayout.pageHeight(sectionHeights: sectionHeights), clipSize.height)
        documentView.frame = NSRect(x: 0, y: 0, width: pageWidth, height: documentHeight)

        let header = SettingsPageHeaderView(
            frame: NSRect(x: SettingsFormLayout.pageSideMargin,
                          y: documentHeight - SettingsFormLayout.pageTopMargin - SettingsFormLayout.pageHeaderHeight,
                          width: sectionWidth, height: SettingsFormLayout.pageHeaderHeight),
            title: page.title
        )
        documentView.addSubview(header)

        let slots = SettingsFormLayout.sectionSlots(sectionHeights: sectionHeights)
        for (spec, slot) in zip(specs, slots) {
            let section = SettingsSectionView(
                frame: NSRect(x: SettingsFormLayout.pageSideMargin,
                              y: documentHeight - slot.bottom,
                              width: sectionWidth, height: slot.height),
                title: spec.title
            )
            documentView.addSubview(section)
            spec.install(in: section)
        }
    }

    /// 新建一个分区：宽度 = 内容区宽度，行由 build 闭包按顺序添加。
    private func makeSection(_ title: String, width: CGFloat,
                             _ build: (SettingsSectionBuilder) -> Void) -> SettingsSectionSpec {
        let builder = SettingsSectionBuilder(width: width)
        build(builder)
        return SettingsSectionSpec(title: title, rows: builder.rows)
    }

    /// 控件按给定宽度排版需要的高度（交给 AppKit cell 实测，字体 / 换行 / 内边距与真实绘制一致）。
    private static func measuredHeight(of control: NSControl, width: CGFloat) -> CGFloat {
        guard let cell = control.cell else { return 0 }
        let bounds = NSRect(x: 0, y: 0, width: max(width, 1), height: .greatestFiniteMagnitude)
        return ceil(cell.cellSize(forBounds: bounds).height)
    }

    /// 普通标签（12pt）；默认允许按宽度换行（popup / 依赖行等窄列英文长词不再被裁掉）。
    private func makeLabel(_ text: String, weight: NSFont.Weight = .regular, wrapping: Bool = true) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: weight)
        if wrapping {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.cell?.wraps = true
        }
        return label
    }

    /// 说明小字（11pt 次级色）：不限行数，完整显示（长英文说明 3–4 行也不会被截断）。
    private func makeHint(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        return label
    }

    private func makeResetButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    /// 文件类型旁的国际化问号说明按钮（悬停显示 tooltip，点击弹出气泡，读屏器也朗读同一段说明）
    private func makeHelpButton(_ helpText: String) -> HelpButton {
        HelpButton(helpText: helpText)
    }

    // MARK: - 表单行 helper（只声明内容与对齐口径，y / 行高由布局自动算）

    /// 标签 + 下拉框一行：标签列 110pt、控件列 118pt 起；标签换行时行自动长高、控件垂直居中。
    /// 填选项 + 初始选中（nil = 留给 refresh 函数补选）+ 绑 target/action；
    /// `helpText` 非 nil 时在控件右侧 8pt 放 20×20 的 ? 说明按钮。
    @discardableResult
    private func addPopupRow(to builder: SettingsSectionBuilder,
                             label: String,
                             popup: NSPopUpButton,
                             popupWidth: CGFloat,
                             titles: [String],
                             selectedIndex: Int? = nil,
                             helpText: String? = nil,
                             action: Selector) -> (label: NSTextField, helpButton: HelpButton?) {
        popup.removeAllItems()
        popup.addItems(withTitles: titles)
        if let selectedIndex { popup.selectItem(at: selectedIndex) }
        popup.target = self
        popup.action = action

        let labelView = makeLabel(label)
        let labelWidth: CGFloat = 110
        let labelHeight = max(18, Self.measuredHeight(of: labelView, width: labelWidth))
        let rowHeight = max(26, labelHeight)
        if let helpText {
            let helpButton = makeHelpButton(helpText)
            builder.add(height: rowHeight) { section, rect in
                labelView.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                         width: labelWidth, height: labelHeight)
                popup.frame = NSRect(x: rect.minX + 118, y: rect.midY - 13, width: popupWidth, height: 26)
                helpButton.frame = NSRect(x: rect.minX + 118 + popupWidth + 8, y: rect.midY - 10,
                                          width: 20, height: 20)
                section.addSubview(labelView)
                section.addSubview(popup)
                section.addSubview(helpButton)
            }
            return (labelView, helpButton)
        }
        builder.add(height: rowHeight) { section, rect in
            labelView.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                     width: labelWidth, height: labelHeight)
            popup.frame = NSRect(x: rect.minX + 118, y: rect.midY - 13, width: popupWidth, height: 26)
            section.addSubview(labelView)
            section.addSubview(popup)
        }
        return (labelView, nil)
    }

    /// 复选框一行：标题按可用宽度换行（按钮 cell 实测高度），英文长句不会被单行裁掉。
    private func addCheckboxRow(to builder: SettingsSectionBuilder,
                                checkbox: NSButton,
                                title: String,
                                isOn: Bool,
                                action: Selector) {
        checkbox.title = title
        checkbox.state = isOn ? .on : .off
        checkbox.target = self
        checkbox.action = action
        checkbox.cell?.wraps = true
        checkbox.cell?.lineBreakMode = .byWordWrapping
        let rowWidth = builder.width
        let titleHeight = Self.measuredHeight(of: checkbox, width: rowWidth)
        let rowHeight = max(24, titleHeight + 8)
        builder.add(height: rowHeight) { section, rect in
            checkbox.frame = NSRect(x: rect.minX, y: rect.midY - rowHeight / 2, width: rowWidth, height: rowHeight)
            section.addSubview(checkbox)
        }
    }

    /// 复选框网格一行：多列排布、每格高度相同；返回按传入顺序创建的复选框（供接线 tag / 读取勾选状态）
    @discardableResult
    private func addCheckboxGridRow(to builder: SettingsSectionBuilder,
                                    items: [(title: String, isOn: Bool)],
                                    columns: Int = 2,
                                    action: Selector) -> [NSButton] {
        guard !items.isEmpty else { return [] }
        let columnCount = max(columns, 1)
        let gap: CGFloat = 10
        let cellWidth = max((builder.width - gap * CGFloat(columnCount - 1)) / CGFloat(columnCount), 80)
        let cellHeight: CGFloat = 24
        let rows = Int(ceil(Double(items.count) / Double(columnCount)))
        let totalHeight = CGFloat(rows) * cellHeight
        var buttons: [NSButton] = []
        for (index, item) in items.enumerated() {
            let checkbox = NSButton(checkboxWithTitle: item.title, target: self, action: action)
            checkbox.font = NSFont.systemFont(ofSize: 12)
            checkbox.state = item.isOn ? .on : .off
            checkbox.tag = index
            checkbox.cell?.lineBreakMode = .byTruncatingTail
            buttons.append(checkbox)
        }
        builder.add(height: totalHeight) { section, rect in
            for (index, checkbox) in buttons.enumerated() {
                let row = index / columnCount
                let column = index % columnCount
                let x = rect.minX + CGFloat(column) * (cellWidth + gap)
                let y = rect.maxY - CGFloat(row + 1) * cellHeight + (cellHeight - 18) / 2
                checkbox.frame = NSRect(x: x, y: y, width: cellWidth, height: 18)
                section.addSubview(checkbox)
            }
        }
        return buttons
    }

    /// 说明小字一行：通栏、按实际换行测高（中英文行数不同各自撑高自己的分区）。
    @discardableResult
    private func addHint(to builder: SettingsSectionBuilder, _ text: String) -> NSTextField {
        let hint = makeHint(text)
        let hintWidth = builder.width
        let hintHeight = max(16, Self.measuredHeight(of: hint, width: hintWidth))
        builder.add(height: hintHeight) { section, rect in
            hint.frame = NSRect(x: rect.minX, y: rect.midY - hintHeight / 2, width: hintWidth, height: hintHeight)
            section.addSubview(hint)
        }
        return hint
    }

    /// 并排多个按钮一行（按各自标题自适应宽度、左对齐、间距 8pt）；返回总宽度供参考
    @discardableResult
    private func addButtonsRow(to builder: SettingsSectionBuilder, buttons: [NSButton]) -> CGFloat {
        let gap: CGFloat = 8
        let total = buttons.reduce(0) { $0 + $1.fittingSize.width } + gap * CGFloat(max(buttons.count - 1, 0))
        builder.add(height: 28) { section, rect in
            var x = rect.minX
            for button in buttons {
                let width = button.fittingSize.width
                button.frame = NSRect(x: x, y: rect.midY - 13, width: width, height: 26)
                section.addSubview(button)
                x += width + gap
            }
        }
        return total
    }

    /// 普通标签一行：默认通栏可换行，返回标签供改字色 / 字重。
    @discardableResult
    private func addLabelRow(to builder: SettingsSectionBuilder,
                             _ text: String,
                             width: CGFloat? = nil,
                             weight: NSFont.Weight = .regular) -> NSTextField {
        let label = makeLabel(text, weight: weight)
        let columnWidth = width ?? builder.width
        let height = max(18, Self.measuredHeight(of: label, width: columnWidth))
        builder.add(height: height) { section, rect in
            label.frame = NSRect(x: rect.minX, y: rect.midY - height / 2, width: columnWidth, height: height)
            section.addSubview(label)
        }
        return label
    }

    /// 圆角按钮一行（左对齐，固定尺寸）。`destructive` = 危险样式（红色文字，不抢主按钮）。
    @discardableResult
    private func addButtonRow(to builder: SettingsSectionBuilder,
                              title: String,
                              action: Selector,
                              width: CGFloat,
                              height: CGFloat = 26,
                              destructive: Bool = false) -> NSButton {
        let button = makeResetButton(title: title, action: action)
        if destructive {
            DestructiveUI.styleButton(button, destructive: true, title: title)
        }
        builder.add(height: height) { section, rect in
            button.frame = NSRect(x: rect.minX, y: rect.midY - height / 2, width: width, height: height)
            section.addSubview(button)
        }
        return button
    }

    /// 「标签列 110pt + 值列（118pt 起）」两列文本行：两边都按列宽换行测高，行高取较大者（OCR 依赖 / 状态）。
    private func addPairRow(to builder: SettingsSectionBuilder,
                            label: String,
                            value: String,
                            valueWeight: NSFont.Weight = .regular,
                            valueColor: NSColor? = nil) {
        let labelView = makeLabel(label)
        let valueView = makeLabel(value, weight: valueWeight)
        if let valueColor { valueView.textColor = valueColor }
        let labelWidth: CGFloat = 110
        let valueWidth = max(builder.width - 118, 120)
        let labelHeight = max(18, Self.measuredHeight(of: labelView, width: labelWidth))
        let valueHeight = max(18, Self.measuredHeight(of: valueView, width: valueWidth))
        let rowHeight = max(labelHeight, valueHeight)
        builder.add(height: rowHeight) { section, rect in
            labelView.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                     width: labelWidth, height: labelHeight)
            valueView.frame = NSRect(x: rect.minX + 118, y: rect.midY - valueHeight / 2,
                                     width: valueWidth, height: valueHeight)
            section.addSubview(labelView)
            section.addSubview(valueView)
        }
    }

    /// 保存目录：路径标签（单行截断，路径再长也不撑破）+「选择目录… / 恢复默认目录」按钮行。
    private func addDirectoryControls(to builder: SettingsSectionBuilder,
                                      chooseAction: Selector,
                                      resetAction: Selector) -> (label: PathTextField, resetButton: NSButton) {
        let pathLabel = PathTextField(labelWithString: "")
        pathLabel.font = NSFont.systemFont(ofSize: 11)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        builder.add(height: 18) { section, rect in
            pathLabel.frame = rect
            section.addSubview(pathLabel)
        }

        let chooseButton = makeResetButton(title: L10n.t("选择目录…", "Choose Folder…"), action: chooseAction)
        let resetButton = makeResetButton(title: L10n.t("恢复默认目录", "Reset Folder"), action: resetAction)
        builder.add(height: 26) { section, rect in
            chooseButton.frame = NSRect(x: rect.minX, y: rect.minY, width: 130, height: 26)
            resetButton.frame = NSRect(x: rect.minX + 138, y: rect.minY, width: 130, height: 26)
            section.addSubview(chooseButton)
            section.addSubview(resetButton)
        }
        return (pathLabel, resetButton)
    }

    // MARK: - 通用：语言 / 状态栏 / 启动

    private func generalSections(width: CGFloat) -> [SettingsSectionSpec] {
        var sections: [SettingsSectionSpec] = [
            makeSection(L10n.t("语言", "Language"), width: width) { b in
                self.addPopupRow(to: b, label: L10n.t("界面语言", "Interface language"),
                                 popup: self.languagePopup, popupWidth: 200,
                                 titles: AppLanguage.allCases.map(\.displayName),
                                 selectedIndex: AppLanguage.allCases.firstIndex(of: L10n.language),
                                 action: #selector(self.languageChanged))
            },
            makeSection(L10n.t("外观", "Appearance"), width: width) { b in
                let label = L10n.t("外观", "Appearance")
                self.addPopupRow(to: b, label: label,
                                 popup: self.appearancePopup, popupWidth: 160,
                                 titles: AppearanceMode.allCases.map(\.displayName),
                                 selectedIndex: AppearanceMode.allCases.firstIndex(of: AppearanceSetting.mode),
                                 action: #selector(self.appearanceChanged))
                self.appearancePopup.setAccessibilityLabel(label)
                self.addHint(to: b, L10n.t(
                    "浮层面板（工具栏 / 色盘 / 长截图预览 / 贴图 / 通知等）按这里选择的外观显示；「跟随系统」随 macOS 深浅色自动切换。",
                    "Floating panels (toolbar, color picker, long-screenshot preview, pins, notifications, etc.) use this appearance. \"Follow System\" tracks the macOS light or dark mode automatically."
                ))
            },
            makeSection(L10n.t("状态栏", "Menu Bar"), width: width) { b in
                self.addCheckboxRow(to: b, checkbox: self.statusBarCheckbox,
                                    title: StatusBarVisibility.checkboxTitle(),
                                    isOn: StatusBarVisibility.showsIcon,
                                    action: #selector(self.statusBarVisibilityChanged))
                self.addHint(to: b, L10n.t(
                    "默认隐藏（用快捷键即可，双击 App 图标也能打开本设置）；录制时的红色停止按钮是独立状态项，不受这里影响。",
                    "Hidden by default (shortcuts still work; double-click the app icon to open Settings). The red stop button while recording is a separate item and is not affected."
                ))
            },
            makeSection(L10n.t("权限", "Permissions"), width: width) { b in
                self.addCheckboxRow(to: b, checkbox: self.permissionResumeCheckbox,
                                    title: L10n.t("授权后自动继续刚才的操作",
                                                  "Continue the previous action after granting permission"),
                                    isOn: PermissionResumePreferencesStore.load().autoContinueAfterGrant,
                                    action: #selector(self.permissionResumeToggled))
                self.addHint(to: b, L10n.t(
                    "截图、录屏、取色缺「屏幕录制」权限时会引导到系统设置；开启后，授权完回到 tShot 会自动继续刚才被挡下的操作，不用再按一次快捷键。",
                    "Capture, recording and the color picker guide you to System Settings when Screen Recording permission is missing. When on, returning to tShot after granting permission automatically continues the action that was blocked — no need to press the shortcut again."
                ))
            },
            makeSection(L10n.t("启动", "Startup"), width: width) { b in
                self.addCheckboxRow(to: b, checkbox: self.launchAtLoginCheckbox,
                                    title: L10n.t("登录 macOS 后自动启动 tShot", "Launch tShot at login"),
                                    isOn: LaunchAtLoginService.state.isOn,
                                    action: #selector(self.launchAtLoginToggled))
                // 用当前状态的真实文案测高（切开关后文案长度接近，不会溢出）
                self.launchAtLoginHint = self.addHint(
                    to: b,
                    LaunchAtLoginStore.hintText(for: LaunchAtLoginService.state)
                )
                self.refreshLaunchAtLogin()
            },
        ]
#if !TSHOT_STORE
        sections.append(makeSection(L10n.t("更新", "Updates"), width: width) { b in
                // 版本号（单行截断）左，检查更新按钮贴右；窄宽度 / 长版本号也不会叠在一起
                let versionLabel = self.makeLabel(
                    L10n.t("当前版本 %@", "Current version %@", String(describing: (self.appVersionText))),
                    wrapping: false
                )
                versionLabel.lineBreakMode = .byTruncatingTail
                let buttonWidth: CGFloat = 130
                let labelWidth = max(b.width - buttonWidth - 12, 80)
                let labelHeight = max(18, Self.measuredHeight(of: versionLabel, width: labelWidth))
                let rowHeight = max(26, labelHeight)
                let checkButton = self.makeResetButton(title: L10n.t("检查更新…", "Check for Updates…"),
                                                       action: #selector(self.checkForUpdatesFromSettings))
                b.add(height: rowHeight) { section, rect in
                    versionLabel.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                                width: labelWidth, height: labelHeight)
                    checkButton.frame = NSRect(x: rect.maxX - buttonWidth, y: rect.midY - 13,
                                               width: buttonWidth, height: 26)
                    section.addSubview(versionLabel)
                    section.addSubview(checkButton)
                }
                self.addCheckboxRow(to: b, checkbox: self.updateReminderCheckbox,
                                    title: L10n.t("自动检查并提醒更新", "Check for Updates Automatically"),
                                    isOn: UpdateSupport.autoRemindersEnabled,
                                    action: #selector(self.updateReminderToggled))
                self.addHint(to: b, L10n.t(
                    "启动后 24 小时内最多自动检查一次；发现新版本时可选择跳过该版本或不再提醒（关掉上面的开关）。手动检查始终可用。",
                    "Checks automatically at most once every 24 hours after launch. When an update is found you can skip that version or turn reminders off (the switch above). Manual checks always work."
                ))
            })
#endif
        return sections
    }

    // MARK: - 快捷键：截图 / 全屏截图 / 窗口截图 / 录屏 / 全屏录屏 / 窗口录屏 / 贴图 / 历史截图 / 文字识别 / 取色

    private func shortcutSections(width: CGFloat) -> [SettingsSectionSpec] {
        let resetTitle = L10n.t("恢复默认", "Default")
        let captureRow = captureRecorder
        let fullScreenRow = fullScreenRecorder
        let windowRow = windowRecorder
        let recordingRow = recordingRecorder
        let fullScreenRecordingRow = fullScreenRecordingRecorder
        let windowRecordingRow = windowRecordingRecorder
        let pinRow = pinRecorder
        let historyRow = historyRecorder
        let ocrRow = ocrRecorder
        let colorPickerRow = colorPickerRecorder
        let rows: [(title: String, recorder: HotKeyRecorderView, resetAction: Selector, resetTitle: String)] = [
            (L10n.t("截图", "Capture"), captureRow, #selector(resetCaptureToDefault), resetTitle),
            (L10n.t("全屏截图", "Full Screen"), fullScreenRow, #selector(resetFullScreenToDefault), resetTitle),
            (L10n.t("窗口截图", "Window"), windowRow, #selector(resetWindowToDefault), resetTitle),
            (L10n.t("录屏", "Recording"), recordingRow, #selector(resetRecordingToDefault), resetTitle),
            (L10n.t("全屏录屏", "Full Screen Recording"), fullScreenRecordingRow, #selector(resetFullScreenRecordingToDefault), resetTitle),
            (L10n.t("窗口录屏", "Window Recording"), windowRecordingRow, #selector(resetWindowRecordingToDefault), resetTitle),
            (L10n.t("贴图", "Pin"), pinRow, #selector(resetPinToDefault), resetTitle),
            (L10n.t("历史截图", "History"), historyRow, #selector(resetHistoryToDefault), resetTitle),
            (L10n.t("文字 / 二维码识别", "Text / QR Recognition"), ocrRow, #selector(resetOCRToDefault), resetTitle),
            (L10n.t("取色", "Color picker"), colorPickerRow, #selector(resetColorPickerToDefault), resetTitle)
        ]
        let schemes = HotKeySchemeStore.allSchemes()
        let activeID = HotKeySchemeStore.activeSchemeID()
        let saveButton = self.makeResetButton(title: L10n.t("存为我的方案…", "Save as My Scheme…"),
                                               action: #selector(self.saveCurrentSchemeTapped))
        let renameButton = self.makeResetButton(title: L10n.t("重命名…", "Rename…"),
                                                action: #selector(self.renameSchemeTapped))
        let deleteButton = self.makeResetButton(title: L10n.t("删除", "Delete"),
                                                action: #selector(self.deleteSchemeTapped))
        for button in [saveButton, renameButton, deleteButton] {
            button.font = NSFont.systemFont(ofSize: 12)
        }
        // 删除方案是破坏性操作：危险红字（放在行末，与「存为 / 重命名」普通按钮区分）
        DestructiveUI.styleButton(deleteButton, destructive: true, title: L10n.t("删除", "Delete"),
                                  font: NSFont.systemFont(ofSize: 12))
        renameButton.isEnabled = !HotKeySchemeStore.isBuiltIn(id: activeID)
        deleteButton.isEnabled = !HotKeySchemeStore.isBuiltIn(id: activeID)
        self.schemeRenameButton = renameButton
        self.schemeDeleteButton = deleteButton
        let schemeSection = makeSection(L10n.t("快捷键方案", "Shortcut Schemes"), width: width) { b in
            self.addPopupRow(to: b,
                             label: L10n.t("方案", "Scheme"),
                             popup: self.schemePopup,
                             popupWidth: 190,
                             titles: schemes.map { HotKeySchemeStore.displayName(of: $0) },
                             selectedIndex: schemes.firstIndex { $0.id == activeID },
                             action: #selector(self.schemeSelectionChanged))
            self.addButtonsRow(to: b, buttons: [saveButton, renameButton, deleteButton])
            self.addHint(to: b, L10n.t(
                "「轻快两键」= ⌃ + 字母（默认；截图 / 录屏 / OCR 对齐 iShot 默认键位）；「稳妥三键」= 原来的 ⌥⌘ 组合，更不易和其它 App 撞键。手动改任一键会自动存入「我的快捷键」方案；切换或保存前会先检测冲突（方案内重复 / 系统保留 / 可能被占用）。",
                "Quick Two-Key = ⌃ + letter (default; capture, recording and OCR match iShot's defaults). Classic Three-Key = the original ⌥⌘ set, less likely to clash with other apps. Editing any key saves into My Shortcuts automatically; conflicts (duplicates, system-reserved, possibly in use) are checked before switching or saving."
            ))
        }
        return [
            schemeSection,
            makeSection(L10n.t("全局快捷键", "Global Shortcuts"), width: width) { b in
                for row in rows {
                    let label = self.makeLabel(row.title, wrapping: false)
                    label.lineBreakMode = .byTruncatingTail
                    let labelWidth: CGFloat = 110
                    let labelHeight = max(18, Self.measuredHeight(of: label, width: labelWidth))
                    let recorder = row.recorder
                    let reset = self.makeResetButton(title: row.resetTitle, action: row.resetAction)
                    let rowHeight = max(30, labelHeight)
                    b.add(height: rowHeight) { section, rect in
                        label.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                             width: labelWidth, height: labelHeight)
                        recorder.frame = NSRect(x: rect.minX + 118, y: rect.midY - 15, width: 190, height: 30)
                        reset.frame = NSRect(x: rect.minX + 320, y: rect.midY - 14, width: 100, height: 28)
                        section.addSubview(label)
                        section.addSubview(recorder)
                        section.addSubview(reset)
                    }
                }
                self.addHint(to: b, L10n.t(
                    "点击录制框后按新组合键（需包含 ⌘ / ⌥ / ⌃ 之一），Esc 取消；与其它槽位冲突会拒绝保存。",
                    "Click a box then press the new combination (must include ⌘ / ⌥ / ⌃); Esc cancels. Conflicts with another slot are rejected."
                ))
            }
        ]
    }

    // MARK: - 截图：输出（保存行为 / 目录 / 图片格式与质量） / 截图暂存

    private func captureSections(width: CGFloat) -> [SettingsSectionSpec] {
        [
            makeSection(L10n.t("截图内容", "Capture Content"), width: width) { b in
                self.addCheckboxRow(to: b, checkbox: self.showsCursorCheckbox,
                                    title: L10n.t("截图时把鼠标指针画进画面",
                                                  "Include the mouse pointer in screenshots"),
                                    isOn: OutputPreferencesStore.load().showsCursorInCapture,
                                    action: #selector(self.showsCursorToggled))
                self.addHint(to: b, L10n.t(
                    "默认不拍光标（与旧版一致）。开启后选区 / 跨屏 / 全屏 / 窗口 / 延时 / 重复上次选区都会带上系统光标；长截图滚动拼接期间仍不拍（光标会被当成画面变化）。录屏的光标开关是独立设置。",
                    "Off by default (same as before). When on, selection, cross-screen, full screen, window, delayed and repeat-last captures include the system cursor; long scrolling captures still leave it out (the cursor would count as content change). The recording cursor toggle is separate."
                ))
            },
            makeSection(L10n.t("跨屏截图", "Cross-Screen Capture"), width: width) { b in
                let crossScreenPreferences = OutputPreferencesStore.load()
                self.addCheckboxRow(to: b, checkbox: self.crossScreenEnabledCheckbox,
                                    title: L10n.t("启用跨屏截图（松手后保留其它屏，可再到另一块屏拖一个选区）",
                                                  "Enable cross-screen capture (keep other screens on release; drag a second region on another display)"),
                                    isOn: crossScreenPreferences.crossScreenCaptureEnabled,
                                    action: #selector(self.crossScreenEnabledToggled))
                self.addPopupRow(to: b, label: L10n.t("拼接方式", "Result"),
                                 popup: self.crossScreenOutputModePopup, popupWidth: 200,
                                 titles: CrossScreenOutputMode.allCases.map(\.title),
                                 selectedIndex: CrossScreenOutputMode.allCases.firstIndex(of: crossScreenPreferences.crossScreenOutputMode),
                                 action: #selector(self.crossScreenOutputModeChanged))
                self.addPopupRow(to: b, label: L10n.t("拼接顺序", "Order"),
                                 popup: self.crossScreenOrderPopup, popupWidth: 200,
                                 titles: CrossScreenOrderMode.allCases.map(\.title),
                                 selectedIndex: CrossScreenOrderMode.allCases.firstIndex(of: crossScreenPreferences.crossScreenOrderMode),
                                 action: #selector(self.crossScreenOrderChanged))
                self.addHint(to: b, L10n.t(
                    "默认关闭：跨屏拖框松手仍裁回起始屏并释放其它屏；关闭时松手时按住 ⌘ 可临时保留。开启后松手自动保留，可到另一块屏再拖一个选区（最多两块屏、每屏一个选区）；回车 / 复制 / 贴图 / 保存对两块屏生效。「拼成一张图」按屏幕位置（左→右 / 上→下）或选择顺序拼接；「分别当两次截图」相当于触发两次截图。",
                    "Off by default: releasing still trims to the starting screen and frees the others; hold ⌘ while releasing to keep them once. When on, releasing keeps the other screens so you can drag a second region there (up to two screens, one selection each); Return, copy, pin and save then apply to both. \"Combine into one image\" stitches by screen position (left-to-right / top-to-bottom) or selection order; \"Treat as two captures\" acts like triggering two screenshots."
                ))
            },
            makeSection(L10n.t("文件名模板", "File Name Template"), width: width) { b in
                let templateLabel = self.makeLabel(L10n.t("模板", "Template"))
                let labelWidth: CGFloat = 110
                let labelHeight = max(18, Self.measuredHeight(of: templateLabel, width: labelWidth))
                let rowHeight = max(24, labelHeight)
                let field = self.fileNameTemplateField
                field.font = NSFont.systemFont(ofSize: 12)
                field.placeholderString = FileNameTemplate.defaultTemplate
                field.stringValue = OutputPreferencesStore.load().fileNameTemplate ?? ""
                field.delegate = self
                let fieldWidth = max(b.width - 118, 120)
                b.add(height: rowHeight) { section, rect in
                    templateLabel.frame = NSRect(x: rect.minX, y: rect.midY - labelHeight / 2,
                                                 width: labelWidth, height: labelHeight)
                    field.frame = NSRect(x: rect.minX + 118, y: rect.midY - 12, width: fieldWidth, height: 24)
                    section.addSubview(templateLabel)
                    section.addSubview(field)
                }
                self.addHint(to: b, FileNameTemplate.placeholdersHint())
            },
            makeSection(L10n.t("输出", "Output"), width: width) { b in
                let currentPreferences = OutputPreferencesStore.load()
                self.addPopupRow(to: b, label: L10n.t("默认保存行为", "Save behavior"),
                                 popup: self.confirmActionPopup, popupWidth: 230,
                                 titles: ConfirmAction.allCases.map(\.title),
                                 selectedIndex: ConfirmAction.allCases.firstIndex(of: currentPreferences.confirmAction),
                                 action: #selector(self.confirmActionChanged))

                self.addCheckboxRow(to: b, checkbox: self.autoSaveCheckbox,
                                    title: L10n.t("每次确认（手动保存除外）额外自动保存一份到默认目录",
                                                  "Also auto-save a copy to the default folder on every confirm (except manual save)"),
                                    isOn: currentPreferences.autoSaveEnabled,
                                    action: #selector(self.autoSaveToggled))

                let directory = self.addDirectoryControls(to: b,
                                                          chooseAction: #selector(self.chooseAutoSaveDirectory),
                                                          resetAction: #selector(self.resetAutoSaveDirectory))
                self.autoSavePathLabel = directory.label
                self.autoSaveResetButton = directory.resetButton
                self.refreshAutoSavePathLabel()

                let formatRow = self.addPopupRow(to: b, label: L10n.t("图片格式", "Image format"),
                                                 popup: self.imageFormatPopup, popupWidth: 120,
                                                 titles: ImageFormat.allCases.map(\.displayName),
                                                 helpText: currentPreferences.imageFormat.helpText,
                                                 action: #selector(self.imageFormatChanged))
                self.imageFormatHelpButton = formatRow.helpButton

                self.addPopupRow(to: b, label: L10n.t("图片质量", "Image quality"),
                                 popup: self.imageQualityPopup, popupWidth: 200,
                                 titles: ImageQuality.allCases.map(\.title),
                                 action: #selector(self.imageQualityChanged))
                self.refreshImageFormatControls()

                self.addHint(to: b, L10n.t(
                    "PNG / TIFF 固定为无损，不需要质量档位；JPEG / HEIC 使用质量档位。",
                    "PNG / TIFF are always lossless and ignore quality; JPEG / HEIC use the quality level."
                ))
            },
            makeSection(L10n.t("导出装饰", "Export Decoration"), width: width) { b in
                let current = OutputPreferencesStore.load()
                self.addPopupRow(to: b, label: L10n.t("样式", "Style"),
                                 popup: self.exportDecorationPopup, popupWidth: 160,
                                 titles: ExportDecorationStyle.allCases.map(\.title),
                                 selectedIndex: ExportDecorationStyle.allCases.firstIndex(of: current.exportDecoration),
                                 action: #selector(self.exportDecorationChanged))
                let preview = ExportDecorationPreviewView(style: current.exportDecoration)
                self.exportDecorationPreview = preview
                let previewSize = ExportDecorationPreviewView.preferredSize
                b.add(height: previewSize.height) { section, rect in
                    preview.frame = NSRect(x: rect.minX, y: rect.midY - previewSize.height / 2,
                                           width: previewSize.width, height: previewSize.height)
                    section.addSubview(preview)
                }
                self.addHint(to: b, L10n.t(
                    "只作用于保存 / 自动保存成图片的文件（复制到剪贴板、贴图、暂存库保持原图）。「纸感」：暖白点阵底、白色相框、柔和投影与右下角署名。",
                    "Applies only to files saved or auto-saved (clipboard copy, pin and the shelf keep the untouched image). Paper: warm dotted backdrop, white frame, soft shadow and a bottom-right signature."
                ))
            },
            makeSection(L10n.t("延时截图", "Capture Delay"), width: width) { b in
                self.addPopupRow(to: b, label: L10n.t("按下后等待", "Wait before capture"),
                                 popup: self.captureDelayPopup, popupWidth: 150,
                                 titles: CaptureDelay.allCases.map(\.menuTitle),
                                 selectedIndex: CaptureDelay.allCases.firstIndex(of: CaptureDelay.load()),
                                 action: #selector(self.captureDelayChanged))
                self.addHint(to: b, L10n.t(
                    "用于截 hover 菜单、下拉框等；倒计时浮窗期间再按一次截图热键或点击浮窗可取消。",
                    "Useful for hover menus and popovers; press the capture hotkey again during the countdown to cancel."
                ))
            },
            makeSection(L10n.t("取色", "Color Picker"), width: width) { b in
                self.addPopupRow(to: b, label: L10n.t("取色格式", "Color format"),
                                 popup: self.colorFormatPopup, popupWidth: 200,
                                 titles: ColorValueFormat.allCases.map(\.title),
                                 selectedIndex: ColorValueFormat.allCases.firstIndex(of: ColorCopyFormatStore.load()),
                                 action: #selector(self.colorFormatChanged))
                self.addHint(to: b, L10n.t(
                    "选区遮罩按 C 复制、放大镜信息行与全局取色（默认 ⌃L）都按这个格式输出：HEX / RGB / HSL。",
                    "The C shortcut in the capture mask, the magnifier readout and the global color picker (⌃L by default) all copy in this format: HEX / RGB / HSL."
                ))
            },
            makeSection(L10n.t("截图暂存", "Screenshot Shelf"), width: width) { b in
                let counts = Array(ShelfStore.minMaxCount...ShelfStore.maxMaxCount)
                self.addPopupRow(to: b, label: L10n.t("最多保存", "Keep at most"),
                                 popup: self.shelfMaxPopup, popupWidth: 150,
                                 titles: counts.map { L10n.t("%@ 张", "%@ images", String(describing: ($0))) },
                                 selectedIndex: ShelfStore.loadMaxCount() - ShelfStore.minMaxCount,
                                 action: #selector(self.shelfMaxChanged))
                self.addHint(to: b, L10n.t(
                    "每次截图成功自动存入，最新在前，超出丢最旧；快捷键贴图默认贴最新一张。",
                    "Every successful capture is shelved automatically, newest first; the oldest is dropped past the limit. The pin shortcut pins the newest one."
                ))

                let budgets = ShelfStore.sourceBudgetOptionsBytes
                let currentBudget = ShelfStore.loadSourceBudgetBytes()
                let budgetIndex = budgets.enumerated().min { lhs, rhs in
                    abs(lhs.element - currentBudget) < abs(rhs.element - currentBudget)
                }?.offset ?? 1
                self.addPopupRow(to: b, label: L10n.t("源图容量上限", "Source image budget"),
                                 popup: self.sourceBudgetPopup, popupWidth: 110,
                                 titles: budgets.map { ShelfStore.sourceBudgetLabel($0) },
                                 selectedIndex: budgetIndex,
                                 action: #selector(self.sourceBudgetChanged))
                self.addHint(to: b, L10n.t(
                    "可编辑文档的源图 / 合成底图总占用超过上限时，从最旧开始清理（成品保留、对应条目变只读；最新一张源图保留）。",
                    "When editable source images exceed this budget, the oldest are cleared first (final images stay; those items become read-only; the newest source is kept)."
                ))
            }
        ]
    }

    // MARK: - 录屏：输出（保存行为 / 目录 / 视频格式 / GIF 采样率）

    private func recordingOutputSections(width: CGFloat) -> [SettingsSectionSpec] {
        [
            makeSection(L10n.t("录屏输出", "Recording Output"), width: width) { b in
                let currentPreferences = RecordingOutputPreferencesStore.load()
                self.addPopupRow(to: b, label: L10n.t("默认保存行为", "Save behavior"),
                                 popup: self.recordingSaveBehaviorPopup, popupWidth: 230,
                                 titles: RecordingSaveBehavior.allCases.map(\.title),
                                 selectedIndex: RecordingSaveBehavior.allCases.firstIndex(of: currentPreferences.saveBehavior),
                                 action: #selector(self.recordingSaveBehaviorChanged))

                let directory = self.addDirectoryControls(to: b,
                                                          chooseAction: #selector(self.chooseRecordingDirectory),
                                                          resetAction: #selector(self.resetRecordingDirectory))
                self.recordingPathLabel = directory.label
                self.recordingResetButton = directory.resetButton
                self.refreshRecordingPathLabel()

                let formatRow = self.addPopupRow(to: b, label: L10n.t("视频格式", "Video format"),
                                                 popup: self.videoFormatPopup, popupWidth: 170,
                                                 titles: VideoFormat.allCases.map(\.displayName),
                                                 helpText: currentPreferences.videoFormat.helpText,
                                                 action: #selector(self.videoFormatChanged))
                self.videoFormatHelpButton = formatRow.helpButton

                let sampleRow = self.addPopupRow(
                    to: b, label: L10n.t("采样率", "Sampling rate"),
                    popup: self.gifSampleRatePopup, popupWidth: 120,
                    titles: [],
                    helpText: currentPreferences.videoFormat.samplingRateHelpText ?? "",
                    action: #selector(self.gifSampleRateChanged)
                )
                self.gifSampleRateLabel = sampleRow.label
                self.gifSampleRateHelpButton = sampleRow.helpButton
                self.refreshVideoFormatControls()

                self.addHint(to: b, L10n.t(
                    "「直接保存到目录」不弹预览/保存面板；「自行选择保存路径」保留预览小窗。帧率 / 清晰度 / 音量等采集参数在开始录屏时的控制条上现选；GIF / HEIC 动图不含声音。",
                    "Save to Folder skips preview and prompts; Choose Save Location keeps the preview window. Frame rate, quality and audio are picked on the control bar when starting a recording; GIF and animated HEIC have no audio."
                ))
            },
            makeSection(L10n.t("音频输入", "Audio Input"), width: width) { b in
                // 列当前可用麦克风；已选设备不在了也保留一条，避免下拉悄悄跳回默认。
                // 设备枚举（AVFoundation 冷初始化 + XPC 媒体服务 ~100–140ms）放后台：
                // 这里先用进程内上次已知列表（没有就只用「当前已选」占位）立即画下拉，枚举完回填（见 startMicrophoneDeviceLoad）。
                let current = RecordingOptionsStore.load()
                self.microphonePicker.reset(selectedID: current.microphoneDeviceID,
                                            devices: MicrophoneDeviceCatalog.cachedDevices())
                let entries = self.microphonePicker.entries
                self.recordingMicrophoneEntries = Self.microphonePopupEntries(entries)
                self.addPopupRow(to: b, label: L10n.t("麦克风设备", "Microphone"),
                                 popup: self.recordingMicrophonePopup, popupWidth: 260,
                                 titles: entries.map(\.title),
                                 selectedIndex: self.microphonePicker.selectedIndex,
                                 action: #selector(self.recordingMicrophoneChanged))
                self.installMicrophoneMenuObserversIfNeeded()
                self.addHint(to: b, L10n.t(
                    "录屏时采集旁白用的输入设备（控制条上打开「✓ 麦克风」才会采集）；选的设备拔掉后自动回退系统默认。",
                    "Input device used for narration while recording (turn on “✓ Mic” on the control bar to capture). If the chosen device is unplugged, the system default is used."
                ))
            }
        ]
    }

    // MARK: - 录屏：麦克风设备异步枚举

    /// 状态机条目 → 下拉条目表（action 里按 index 查回设备 ID）
    private static func microphonePopupEntries(_ entries: [MicrophoneDevicePickerState.Entry]) -> [(id: String?, title: String)] {
        entries.map { ($0.id, $0.title) }
    }

    /// 发起一轮后台设备枚举（首次 AVCaptureDevice.DiscoverySession 会冷启动 AVFoundation，~100–140ms）。
    /// 结果回主线程后按代次 token 采纳；切页 / 重建 / 关窗时代次已 +1，旧结果直接丢弃。
    private func startMicrophoneDeviceLoad() {
        let token = microphonePicker.beginLoad()
        MicrophoneDeviceCatalog.loadDevicesAsync { [weak self] devices in
            self?.receiveMicrophoneDevices(devices, token: token)
        }
    }

    /// 后台枚举结果（主线程）：代次过期 → 丢弃；下拉菜单正展开 → 先存着，菜单收起后再填（追踪中不改菜单项）
    private func receiveMicrophoneDevices(_ devices: [MicrophoneDevice], token: Int) {
        guard token == microphonePicker.generation else { return }
        guard !isMicrophoneMenuTracking else {
            pendingMicrophoneResult = (devices, token)
            return
        }
        applyMicrophoneDevices(devices, token: token)
    }

    /// 采纳结果并重填下拉（条目没变化就不动 UI；选中项按状态机里最新的用户选择，不覆盖）
    private func applyMicrophoneDevices(_ devices: [MicrophoneDevice], token: Int) {
        guard case .applied(let changed) = microphonePicker.apply(devices: devices, token: token),
              changed else { return }
        let entries = microphonePicker.entries
        recordingMicrophoneEntries = Self.microphonePopupEntries(entries)
        recordingMicrophonePopup.removeAllItems()
        recordingMicrophonePopup.addItems(withTitles: entries.map(\.title))
        recordingMicrophonePopup.selectItem(at: microphonePicker.selectedIndex)
    }

    /// 观察麦克风下拉菜单展开 / 收起（只在第一次建麦克风分区时装一次；关窗时摘掉）
    func installMicrophoneMenuObserversIfNeeded() {
        guard microphoneMenuObservers.isEmpty, let menu = recordingMicrophonePopup.menu else { return }
        let center = NotificationCenter.default
        microphoneMenuObservers.append(center.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
        ) { [weak self] _ in
            self?.isMicrophoneMenuTracking = true
        })
        microphoneMenuObservers.append(center.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: menu, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isMicrophoneMenuTracking = false
            guard let pending = self.pendingMicrophoneResult else { return }
            self.pendingMicrophoneResult = nil
            // 下一拍再回填：先让这次菜单选择触发的 action 走完（它会记下用户的新选择）
            DispatchQueue.main.async { [weak self] in
                self?.applyMicrophoneDevices(pending.devices, token: pending.token)
            }
        })
    }

    private func removeMicrophoneMenuObservers() {
        let center = NotificationCenter.default
        microphoneMenuObservers.forEach { center.removeObserver($0) }
        microphoneMenuObservers.removeAll()
    }

    /// 换页 / 重建 / 关窗：在途枚举结果作废（代次 +1）并清掉暂存；关窗时顺带摘掉菜单观察者
    func invalidateMicrophoneLoad(removeObservers: Bool = false) {
        microphonePicker.invalidate()
        pendingMicrophoneResult = nil
        if removeObservers { removeMicrophoneMenuObservers() }
    }

    // MARK: - 标注：工具样式 + 工具区快捷键

    private func annotationSections(width: CGFloat) -> [SettingsSectionSpec] {
        [
            makeSection(L10n.t("工具样式", "Tool Styles"), width: width) { b in
                self.addLabelRow(to: b, L10n.t("颜色", "Color"), width: 60, weight: .medium)
                self.addHint(to: b, L10n.t(
                    "每个工具的颜色在截图工具栏点选，自动记住（下次启动仍生效）。",
                    "Pick each tool's color in the capture toolbar; it is remembered across launches."
                ))

                self.addLabelRow(to: b, L10n.t("大小", "Size"), width: 60, weight: .medium)
                self.addHint(to: b, L10n.t(
                    "线宽 / 字号 / 打码大小同样自动记住，在工具属性区拖滑块调整；打码类型（马赛克 / 高斯模糊 / 纯色色块）也会记住。",
                    "Line width / font size / redaction size and type (mosaic / Gaussian blur / solid fill) are remembered too; adjust in the tool options."
                ))

                let ranking = UsageRankingPreferencesStore.load()
                self.addPopupRow(to: b, label: L10n.t("常用项排序", "Usage ranking"),
                                 popup: self.usageRankingPopup, popupWidth: 170,
                                 titles: UsageRankingMode.allCases.map(\.title),
                                 selectedIndex: UsageRankingMode.allCases.firstIndex(of: ranking.mode),
                                 action: #selector(self.usageRankingChanged))
                let windowRow = self.addPopupRow(
                    to: b, label: L10n.t("趋势统计窗口", "Trend window"),
                    popup: self.usageRankingWindowPopup, popupWidth: 110,
                    titles: UsageRankingPreferences.trendWindowOptions.map { UsageRankingPreferences.windowTitle(days: $0) },
                    selectedIndex: UsageRankingPreferences.trendWindowOptions.firstIndex(of: ranking.trendWindowDays),
                    action: #selector(self.usageRankingWindowChanged)
                )
                self.usageRankingWindowLabel = windowRow.label
                self.refreshUsageRankingControls()
                self.addHint(to: b, L10n.t(
                    "色盘会显示本工具的常用样式（颜色 + 大小，点一下同时套用）和常用颜色（最多 6 个），都在新标注落成时计数。「常用优先」按总使用次数排，次数相同按最近使用时间排；「近期趋势」按统计窗口内的使用次数排，再按总次数和最近使用时间排。",
                    "The color picker shows this tool's frequent styles (color + size; click to apply both) and frequent colors (up to 6), both counted when a new annotation is created. “Frequent first” sorts by total uses, then most recent; “Recent trend” sorts by uses inside the stats window, then total uses and most recent."
                ))

                self.styleResetButton = self.addButtonRow(
                    to: b, title: L10n.t("恢复默认工具样式", "Reset tool styles"),
                    action: #selector(self.resetToolStyles),
                    width: 150, height: 28, destructive: true
                )
            },
            shortcutEditorSection(title: L10n.t("工具区快捷键 · 工具", "Tool Area Shortcuts · Tools"),
                                  commands: SelectionShortcuts.toolCommands,
                                  width: width),
            shortcutEditorSection(
                title: L10n.t("工具区快捷键 · 操作", "Tool Area Shortcuts · Actions"),
                commands: SelectionShortcuts.actionCommands,
                footer: L10n.t("点击键位后按下新快捷键（可无修饰键），Esc 取消；与其它命令冲突会拒绝保存。全局热键请在「快捷键」页录制。",
                               "Click a key to record a new shortcut (modifier optional); Esc cancels. Conflicts are rejected. Record global hotkeys on the Shortcuts page."),
                width: width
            )
        ]
    }

    /// 可编辑快捷键表：键位来自 `SelectionShortcuts` 唯一事实源，这里只画键帽录制控件 + 重置按钮
    private func shortcutEditorSection(title: String,
                                       commands: [SelectionShortcuts.Command],
                                       footer: String? = nil,
                                       width: CGFloat) -> SettingsSectionSpec {
        makeSection(title, width: width) { b in
            let rowHeight: CGFloat = 32
            let resetWidth: CGFloat = 64
            let recorderWidth: CGFloat = 160
            let titleWidth = max(b.width - resetWidth - recorderWidth - 16, 100)
            let resetX = b.width - resetWidth
            let recorderX = resetX - 8 - recorderWidth
            for command in commands {
                let titleLabel = self.makeLabel(SelectionShortcuts.title(for: command), wrapping: false)
                titleLabel.lineBreakMode = .byTruncatingTail
                let recorder = SelectionShortcutRecorderView(command: command)
                recorder.delegate = self
                let reset = self.makeResetButton(title: L10n.t("重置", "Reset"),
                                                 action: #selector(self.resetSelectionShortcut(_:)))
                reset.controlSize = .small
                reset.font = NSFont.systemFont(ofSize: 11)
                reset.isEnabled = SelectionShortcuts.binding(for: command)
                    != SelectionShortcuts.defaultBindings[command]
                b.add(height: rowHeight) { section, rect in
                    titleLabel.frame = NSRect(x: rect.minX, y: rect.midY - 9, width: titleWidth, height: 18)
                    recorder.frame = NSRect(x: rect.minX + recorderX, y: rect.midY - 13,
                                            width: recorderWidth, height: 26)
                    reset.frame = NSRect(x: rect.minX + resetX, y: rect.midY - 12,
                                         width: resetWidth, height: 24)
                    section.addSubview(titleLabel)
                    section.addSubview(recorder)
                    section.addSubview(reset)
                }
                self.shortcutRecorders.append(recorder)
                self.shortcutResetButtons.append((command, reset))
            }
            if let footer {
                // 说明在左（宽度让出右侧按钮），「全部恢复默认」贴右；说明换行变高时整行跟着长高
                let hint = self.makeHint(footer)
                let hintWidth = max(b.width - 124, 120)
                let hintHeight = max(16, Self.measuredHeight(of: hint, width: hintWidth))
                let rowHeight = max(hintHeight, 24)
                let resetAll = self.makeResetButton(title: L10n.t("全部恢复默认", "Reset All"),
                                                    action: #selector(self.resetAllSelectionShortcuts))
                resetAll.controlSize = .small
                resetAll.font = NSFont.systemFont(ofSize: 11)
                DestructiveUI.styleButton(resetAll, destructive: true,
                                          title: L10n.t("全部恢复默认", "Reset All"),
                                          font: NSFont.systemFont(ofSize: 11))
                b.add(height: rowHeight) { section, rect in
                    hint.frame = NSRect(x: rect.minX, y: rect.midY - hintHeight / 2,
                                        width: hintWidth, height: hintHeight)
                    resetAll.frame = NSRect(x: rect.maxX - 116, y: rect.midY - 12, width: 116, height: 24)
                    section.addSubview(hint)
                    section.addSubview(resetAll)
                }
            }
        }
    }

    // MARK: - OCR：识别精度 / 运行依赖

    private func ocrSections(width: CGFloat) -> [SettingsSectionSpec] {
        [
            makeSection(L10n.t("文字 / 二维码识别", "Text / QR Recognition"), width: width) { b in
                self.addPopupRow(to: b, label: L10n.t("识别精度", "Recognition accuracy"),
                                 popup: self.ocrLevelPopup, popupWidth: 210,
                                 titles: OCROptionsStore.selectableLevels.map { OCROptionsStore.title(for: $0) },
                                 selectedIndex: OCROptionsStore.selectableLevels.firstIndex(of: OCROptionsStore.load()),
                                 action: #selector(self.ocrLevelChanged))

                let ocrKey = SelectionShortcuts.displayString(for: .ocr)
                self.addHint(to: b, L10n.t("截图选区后按 %@ 或点工具栏按钮识别；全局 OCR 快捷键（默认 ⌃O）直接框选识别。会顺带识别图中的二维码 / 条形码（结果排在文字前面，链接可一键打开）；结果浮窗可复制。", "Press %@ or the toolbar button in a selection; the global OCR shortcut (⌃O by default) captures and recognizes in one step. QR codes and barcodes are recognized too (shown before the text; links can be opened in one click). Copy from the result panel.", String(describing: (ocrKey))))
            },
            makeSection(L10n.t("识别语言", "Recognition Languages"), width: width) { b in
                let saved = Set(OCROptionsStore.loadLanguages())
                let items = OCRLanguage.allCases.map { language in
                    (title: language.displayName, isOn: saved.contains(language.rawValue))
                }
                let buttons = self.addCheckboxGridRow(to: b, items: items, columns: 2,
                                                      action: #selector(self.ocrLanguageToggled))
                self.ocrLanguageCheckboxes = zip(OCRLanguage.allCases, buttons).map {
                    (language: $0, checkbox: $1)
                }
                self.addHint(to: b, L10n.t(
                    "默认全选主流语言；只识别固定语种时可取消不需要的（至少保留一种）。所选语言会按当前系统 Vision 支持范围自动过滤。",
                    "All major languages are selected by default; uncheck languages you don't need (keep at least one). Selections are filtered by what Vision supports on this macOS version."
                ))
            },
            makeSection(L10n.t("运行依赖", "Runtime Dependency"), width: width) { b in
                let current = ProcessInfo.processInfo.operatingSystemVersion
                let supported = OCRDependency.isSupported(current: current)
                let rows: [(label: String, value: String)] = [
                    (L10n.t("依赖库", "Library"), OCRDependency.libraryName),
                    (L10n.t("最低系统版本", "Minimum macOS"), "macOS \(OCRDependency.minimumOSVersionText)"),
                    (L10n.t("当前系统", "Current macOS"), "macOS \(OCRDependency.versionText(current))")
                ]
                for row in rows {
                    self.addPairRow(to: b, label: row.label, value: row.value)
                }
                self.addPairRow(
                    to: b,
                    label: L10n.t("状态", "Status"),
                    value: supported ? L10n.t("已满足", "Satisfied") : L10n.t("未满足：请升级 macOS", "Not satisfied: upgrade macOS"),
                    valueWeight: .medium,
                    valueColor: supported ? .systemGreen : .systemOrange
                )
                self.addHint(to: b, L10n.t(
                    "使用系统自带 Vision.framework（本地离线，无需额外安装）。系统版本低于最低要求时，调用 OCR 会弹出升级提示。",
                    "Uses built-in Vision.framework (offline, no extra install). If macOS is older than the minimum, calling OCR shows an upgrade prompt."
                ))
            }
        ]
    }
}


/// 设置页顶部标题（只保留大标题，不再放副标题说明）
private final class SettingsPageHeaderView: NSView {
    private let title: String

    init(frame: NSRect, title: String) {
        self.title = title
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
        // 页标题区底部分隔线（比下方分区线更淡）
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func accessibilityLabel() -> String? { title }
}
