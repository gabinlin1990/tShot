import Cocoa
import Carbon.HIToolbox

// 快捷键方案（内置 2 套 + 用户保存）：
// - 手动改键（录制 / 单槽恢复默认）成功即记入方案状态（当前是内置方案时自动收进「我的快捷键」）；
// - 切换 / 另存方案前做冲突体检（方案内重复、macOS 系统保留、Carbon 注册探测被拒），有冲突先列清单让用户选；
// - 当前方案有冲突时在设置页逐行标红（红边 + 红字）。
extension SettingsWindowController {
    /// 十个槽位当前的生效配置（录制框已建就用手上的值，否则问 provider）
    func currentAllConfigs() -> [HotKeySlot: HotKeyConfig] {
        var all: [HotKeySlot: HotKeyConfig] = [:]
        for slot in HotKeySlot.allCases { all[slot] = currentConfig(for: slot) }
        return all
    }

    /// 手动改键（录制 / 单槽恢复默认）：注册成功才记入方案状态（自定义改动自动进「我的快捷键」）
    func applyManualHotKeyChange(_ config: HotKeyConfig, slot: HotKeySlot) -> String? {
        if let failure = applyHotKeyChange(config, slot: slot) {
            // 回滚注册原快捷键也失败：原样显示主进程给的回滚失败提示，不能谎称「已恢复原快捷键」
            if failure.rollbackFailed { return failure.message }
            // 注册失败：按当前整套绑定归类真实原因（与同方案某槽位撞键 / macOS 系统保留 /
            // Carbon 注册被拒才说「可能被其他 App 占用」），不再一律写「被其他 App 占用」
            return HotKeyConflict.changeFailureMessage(slot: slot, config: config, in: currentAllConfigs())
        }
        HotKeySchemeStore.recordManualEdit(slot: slot, config: config)
        refreshSchemeControls()
        refreshSchemeConflictMarks()
        return nil
    }

    /// 把设置窗前置、滚到对应槽位的录制框可见，并把键盘焦点（第一响应者）落到它上面。
    /// 「去改键」与方案切换失败回滚后调用。
    func focusHotKeyRecorder(slot: HotKeySlot) {
        guard let recorder = recorderStorage[slot] else { return }
        window?.makeKeyAndOrderFront(nil)
        recorder.scrollToVisible(recorder.bounds)
        window?.makeFirstResponder(recorder)
    }

    // MARK: - 冲突体检

    /// 候选方案的冲突体检：方案内重复 + macOS 保留 + Carbon 探测注册被拒。
    /// `probe` 为 true 时对候选键做临时注册探测（立刻注销）；和当前已生效键相同的跳过探测——那本来就是
    /// tShot 自己占着的，探测会撞到自己、误报「被占用」。
    private func issues(for bindings: [HotKeySlot: HotKeyConfig], probe: Bool) -> [HotKeyIssue] {
        guard probe else { return HotKeyConflict.issues(in: bindings, probe: nil) }
        let currentValues = currentAllConfigs().values.filter(\.isValid)
        return HotKeyConflict.issues(in: bindings) { config in
            if currentValues.contains(where: { HotKeyConflict.same($0, config) }) { return nil }
            return HotKeyRegistrationProbe.issueProbe(config)
        }
    }

    /// 让下拉框/重命名/删除按钮与当前方案状态同步（页面重建、改键、切换、增删改后调用）
    func refreshSchemeControls() {
        let schemes = HotKeySchemeStore.allSchemes()
        let activeID = HotKeySchemeStore.activeSchemeID()
        if let popup = _schemePopup {
            popup.removeAllItems()
            popup.addItems(withTitles: schemes.map { HotKeySchemeStore.displayName(of: $0) })
            if let index = schemes.firstIndex(where: { $0.id == activeID }) { popup.selectItem(at: index) }
        }
        let editable = !HotKeySchemeStore.isBuiltIn(id: activeID)
        schemeRenameButton?.isEnabled = editable
        schemeDeleteButton?.isEnabled = editable
    }

    /// 当前方案逐行标红（方案内重复 / 系统保留；注册探测只在切换前做，这里不再探测）
    func refreshSchemeConflictMarks() {
        let issues = HotKeyConflict.issues(in: currentAllConfigs(), probe: nil)
        var firstIssue: [HotKeySlot: HotKeyIssue] = [:]
        for issue in issues where firstIssue[issue.slot] == nil { firstIssue[issue.slot] = issue }
        for slot in HotKeySlot.allCases {
            if let issue = firstIssue[slot] {
                recorderStorage[slot]?.showConflict(HotKeyConflict.shortReason(for: issue))
            } else {
                recorderStorage[slot]?.showConflict(nil)
            }
        }
    }

    // MARK: - 切换方案

    /// 下拉选了另一套方案：先冲突体检，有冲突列清单确认（仍要切换 / 取消 / 去改键），无冲突直接切
    @objc func schemeSelectionChanged() {
        let schemes = HotKeySchemeStore.allSchemes()
        let index = schemePopup.indexOfSelectedItem
        guard schemes.indices.contains(index) else { return }
        let candidate = schemes[index]
        guard candidate.id != HotKeySchemeStore.activeSchemeID() else { return }
        cancelHotKeyRecording()

        let found = issues(for: candidate.bindings, probe: true)
        guard !found.isEmpty else {
            _ = activateScheme(candidate, focusFirstIssue: false)
            return
        }
        let summary = HotKeyConflict.confirmationSummary(for: found)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = HotKeyConflict.switchConflictTitle(
            schemeName: HotKeySchemeStore.displayName(of: candidate),
            conflictCount: summary.count)
        alert.informativeText = summary.lines.joined(separator: "\n")
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))            // 首个 = 默认按钮（最安全）
        alert.addButton(withTitle: L10n.t("仍要切换", "Switch Anyway"))
        alert.addButton(withTitle: L10n.t("去改键", "Edit Keys"))
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            _ = activateScheme(candidate, focusFirstIssue: false)
        case .alertThirdButtonReturn:
            _ = activateScheme(candidate, focusFirstIssue: true)
        default:
            // 取消 / 关闭：下拉框选回当前方案，什么都不动
            refreshSchemeControls()
            refreshSchemeConflictMarks()
        }
    }

    /// 整套应用某方案：逐槽注册（全部成功才切 active）；任一处注册失败自动回滚已改的槽位并提示。
    /// `focusFirstIssue`（「去改键」）：失败 → 把焦点落到失败槽位的录制框；成功 → 落到目标方案第一个冲突槽位。
    @discardableResult
    func activateScheme(_ scheme: HotKeyScheme, focusFirstIssue: Bool) -> Bool {
        cancelHotKeyRecording()
        let previous = currentAllConfigs()
        let outcome = HotKeySchemeApply.apply(target: scheme.bindings, current: previous) { [weak self] slot, config in
            self?.applyHotKeyChange(config, slot: slot)?.message
        }
        guard outcome.success else {
            refreshSchemeControls()
            refreshSchemeConflictMarks()
            let failedSlot = outcome.failedSlot
            let failedConfig = outcome.failedConfig ?? .defaultValue
            // 失败原因按目标方案归类（同方案撞键指明撞了哪个槽位 / macOS 系统保留 / 才是被其他 App 占用）
            var detail: String
            if let failedSlot {
                detail = HotKeyConflict.schemeSwitchFailureMessage(
                    schemeName: HotKeySchemeStore.displayName(of: scheme),
                    slot: failedSlot, config: failedConfig, in: scheme.bindings)
            } else {
                detail = HotKeyConflict.schemeSwitchFailureMessage(
                    schemeName: HotKeySchemeStore.displayName(of: scheme),
                    config: failedConfig,
                    reason: L10n.t("可能被其他 App 占用", "May be used by another app"))
            }
            // 回滚旧键也失败：在失败弹窗里明确列出「原快捷键未恢复」的槽位（不能悄悄当成已回滚）
            if let rollbackDetail = HotKeySchemeApply.rollbackFailureDetail(
                rollbackFailedSlots: outcome.rollbackFailedSlots, previous: previous) {
                detail += "\n\n" + rollbackDetail
            }
            presentSchemeAlert(title: L10n.t("方案切换失败", "Scheme Switch Failed"), detail: detail)
            if focusFirstIssue,
               let slot = HotKeySchemeApply.editFocusSlot(outcome: outcome,
                                                          targetIssues: issues(for: scheme.bindings, probe: false)) {
                focusHotKeyRecorder(slot: slot)
            }
            return false
        }
        for slot in HotKeySlot.allCases {
            if let target = scheme.bindings[slot] { recorderStorage[slot]?.config = target }
        }
        HotKeySchemeStore.setActive(id: scheme.id)
        refreshSchemeControls()
        refreshSchemeConflictMarks()
        if focusFirstIssue,
           let slot = HotKeySchemeApply.editFocusSlot(outcome: outcome,
                                                      targetIssues: issues(for: scheme.bindings, probe: false)) {
            focusHotKeyRecorder(slot: slot)
        }
        return true
    }

    // MARK: - 存为我的方案 / 重命名 / 删除

    @objc func saveCurrentSchemeTapped() {
        cancelHotKeyRecording()
        let bindings = currentAllConfigs()
        // 保存前同样体检（当前这套是已生效的，不做注册探测以免撞到自己）
        let found = issues(for: bindings, probe: false)
        if !found.isEmpty {
            let summary = HotKeyConflict.confirmationSummary(for: found)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = HotKeyConflict.saveConflictTitle(conflictCount: summary.count)
            alert.informativeText = summary.lines.joined(separator: "\n")
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            alert.addButton(withTitle: L10n.t("仍要保存", "Save Anyway"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        guard let name = promptSchemeName(
            title: L10n.t("存为我的方案", "Save as My Scheme"),
            message: L10n.t("给当前这套快捷键起个名字（会和内置方案一起出现在「方案」下拉里）：",
                            "Name this shortcut set (it will show up next to the built-in schemes):"),
            defaultName: L10n.t("我的方案", "My Scheme"),
            confirmTitle: L10n.t("保存", "Save"),
            isAcceptable: { candidate in
                let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty { return L10n.t("方案名称不能为空。", "Scheme name can't be empty.") }
                if HotKeySchemeStore.nameExists(clean) {
                    return L10n.t("已有名为「%@」的方案，请换个名字。",
                                  "A scheme named “%@” already exists. Try another name.", clean)
                }
                return nil
            }
        ) else { return }
        guard let scheme = HotKeySchemeStore.createUserScheme(name: name, bindings: bindings) else { return }
        HotKeySchemeStore.setActive(id: scheme.id)
        refreshSchemeControls()
        refreshSchemeConflictMarks()
    }

    @objc func renameSchemeTapped() {
        cancelHotKeyRecording()
        let activeID = HotKeySchemeStore.activeSchemeID()
        guard let target = HotKeySchemeStore.userSchemes().first(where: { $0.id == activeID }) else { return }
        guard let name = promptSchemeName(
            title: L10n.t("重命名方案", "Rename Scheme"),
            message: L10n.t("输入新的方案名称：", "Enter a new name:"),
            defaultName: target.name,
            confirmTitle: L10n.t("重命名", "Rename"),
            isAcceptable: { candidate in
                let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty { return L10n.t("方案名称不能为空。", "Scheme name can't be empty.") }
                if HotKeySchemeStore.nameExists(clean, excluding: target.id) {
                    return L10n.t("已有名为「%@」的方案，请换个名字。",
                                  "A scheme named “%@” already exists. Try another name.", clean)
                }
                return nil
            }
        ) else { return }
        _ = HotKeySchemeStore.renameUserScheme(id: target.id, to: name)
        refreshSchemeControls()
    }

    @objc func deleteSchemeTapped() {
        cancelHotKeyRecording()
        let active = HotKeySchemeStore.activeScheme()
        guard !active.isBuiltIn else { return }
        // 确认框：取消在前（默认 / 回车 / Esc），删除在后并标系统危险按钮（红）
        guard AlertPresentation.runDestructiveConfirmation(
            DestructiveConfirmations.deleteHotKeyScheme(name: active.name)
        ) else { return }
        // 先把键位切回内置两键（真的注册成功），再删方案
        guard activateScheme(HotKeySchemePreset.twoKey.scheme, focusFirstIssue: false) else { return }
        _ = HotKeySchemeStore.deleteUserScheme(id: active.id)
        refreshSchemeControls()
        refreshSchemeConflictMarks()
    }

    // MARK: - 提示框

    /// 带输入框的方案名对话框（回车 / 点确认返回名字；取消返回 nil）。
    /// `isAcceptable` 返回错误文案时弹提示后重新填写（不丢已输入内容）。
    private func promptSchemeName(title: String,
                                  message: String,
                                  defaultName: String,
                                  confirmTitle: String,
                                  isAcceptable: (String) -> String?) -> String? {
        var initial = defaultName
        while true {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: confirmTitle)
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            field.stringValue = initial
            field.placeholderString = L10n.t("方案名称", "Scheme name")
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let error = isAcceptable(name) {
                initial = name
                presentSchemeAlert(title: L10n.t("方案名称不可用", "Invalid Scheme Name"), detail: error)
                continue
            }
            return name
        }
    }

    private func presentSchemeAlert(title: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L10n.t("好", "OK"))
        alert.runModal()
    }
}
