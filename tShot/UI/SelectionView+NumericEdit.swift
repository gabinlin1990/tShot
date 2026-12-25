import Cocoa

// 选区数值精确输入（AppKit 侧）：Tab / 双击选区内部打开内联面板，
// 回车应用、Esc 取消、非法输入还原；只改选区、不清标注（有标注时大选区锁定，不允许改几何）。
// 解析 / 像素↔点换算 / 夹取 / 面板布局全部在 Domain（`SelectionNumericEdit` / `SelectionNumericEditLayout`，有单测）。
extension SelectionView {
    /// 选区像素换算比例（与尺寸角标 / 放大镜同一口径）
    var numericScale: CGFloat {
        max(window?.backingScaleFactor ?? 2, 1)
    }

    /// 能不能打开数值编辑：选区已定下来（不在拖框 / 移动 / 拉伸 / 文本编辑）+ 没有标注（有标注则大选区锁定）；
    /// 历史编辑窗口里选区只是导出裁切框，有标注也允许数值改选区（不清标注）
    func canOpenNumericEditor() -> Bool {
        guard !isPassiveCrossScreen, !isShortcutHelpVisible, textEditor == nil,
              numericEditor == nil, SelectionGeometry.isValid(selection),
              isDocumentEditor || annotations.isEmpty, multiWindowSelection == nil else { return false }
        if case .none = drag.mode { return true }
        return false
    }

    /// 打开内联数值编辑面板：预填当前 W / H（像素）与 X / Y（相对屏幕左上角的像素）
    @discardableResult
    func openNumericEditor() -> Bool {
        guard canOpenNumericEditor() else { return false }
        let layout = SelectionNumericEditLayout.make(selection: selection, bounds: bounds,
                                                     avoiding: isRecordingPicker ? nil : toolbarLayout()?.frame)
        let values = SelectionNumericEdit.values(for: selection, in: bounds, scale: numericScale)
        let editor = SelectionNumericEditorView(layout: layout, values: values)
        editor.setAccessibilityLabel(L10n.t("选区数值", "Selection values"))
        editor.setAccessibilityHelp(SelectionNumericEdit.hint)
        editor.onApply = { [weak self] texts in self?.applyNumericEdit(texts) }
        editor.onCancel = { [weak self] in self?.closeNumericEditor() }
        clearHoverTooltip()
        addSubview(editor)
        numericEditor = editor
        needsDisplay = true
        editor.focus(.width)
        announceAccessibility(L10n.t("选区数值输入：宽 高 X Y（像素），回车应用，Esc 取消",
                                     "Selection numeric input: W H X Y (pixels), Return to apply, Esc to cancel"))
        return true
    }

    /// 应用输入文本：
    /// - 全部合法 → 像素换算成点、夹在屏幕内、最小 `minPixels` 后写回选区（进撤销历史），关闭面板；
    /// - 有非法字段 → beep，不改选区，把那个字段还原成当前选区的值并重新聚焦（可继续改或按 Esc 放弃）。
    func applyNumericEdit(_ texts: [String]) {
        guard let editor = numericEditor else { return }
        switch SelectionNumericEdit.apply(texts: texts, in: bounds, scale: numericScale) {
        case .applied(let rect):
            closeNumericEditor()
            guard rect != selection else { return }
            performEdit { selection = rect }
            notifySelectionEdited()
        case .invalid(let field):
            NSSound.beep()
            let current = SelectionNumericEdit.values(for: selection, in: bounds, scale: numericScale)
            editor.restore(current[field], at: field)
        }
    }

    /// 关闭面板（Esc / 应用完成 / 右键）并把键盘还给遮罩
    func closeNumericEditor() {
        guard let editor = numericEditor else { return }
        editor.removeFromSuperview()
        numericEditor = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 数值改了选区：录屏选区 / 跨屏广播跟其它改选区的路径保持一致
    private func notifySelectionEdited() {
        if isRecordingPicker, SelectionGeometry.isValid(selection) {
            onRecordingSelectionChanged?(selection)
        }
        if allowsCrossScreenSelection {
            onSelectionChanged?(selection.isNull ? nil : selection)
        }
    }
}
