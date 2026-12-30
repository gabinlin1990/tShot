import Cocoa

// 键盘事件，以及确认 / 保存 / 识别文字 / 长截图 / 贴图这些选区出口
extension SelectionView {
    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        // 数值输入面板打开时：键盘归面板（输入框才是 first responder，这里只是焦点意外回到遮罩的兜底）
        if let editor = numericEditor {
            switch SelectionNumericEdit.editKey(charactersIgnoringModifiers: event.charactersIgnoringModifiers) {
            case .cancel: closeNumericEditor()
            case .apply: applyNumericEdit(editor.texts())
            case nil: break
            }
            return
        }
        // 方向键：平移当前焦点（选中标注优先；否则移动选区）；按住 Shift 一次 10 点
        if let delta = AnnotationGeometry.nudgeDelta(keyCode: event.keyCode) {
            if isShortcutHelpVisible {
                hideShortcutHelp()
                return
            }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            nudgeFocused(dx: delta.width * step, dy: delta.height * step)
            return
        }
        // 文本原地编辑中：快捷键全部让给输入框（Esc 由 TextEditorView 同源匹配取消键）
        guard textEditor == nil else {
            super.keyDown(with: event)
            return
        }
        // Tab：打开选区数值精确输入面板（选区已定下来 + 没有标注；有标注则数值输入锁定，要改大小请拖手柄）。
        // 键位被用户绑成别的命令时让位给快捷键表（唯一事实源）。
        if numericEditor == nil,
           SelectionNumericEdit.isOpenEditorKey(
               charactersIgnoringModifiers: event.charactersIgnoringModifiers,
               hasModifiers: !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty),
           SelectionShortcuts.command(for: event) == nil {
            if canOpenNumericEditor() {
                openNumericEditor()
                return
            }
            if !isPassiveCrossScreen, SelectionGeometry.isValid(selection),
               !annotations.isEmpty, !isDocumentEditor {
                NSSound.beep()
                showShortcutToast(L10n.t("已有标注时不能用数值输入改选区，先撤销或删除标注",
                                         "Can't edit the selection numerically while annotations exist — undo or delete them first"))
                return
            }
        }
        // 选中标注的编辑键：Delete / Backspace 删除、⌘D 复制（都可撤销，走同一套历史；多选对整组生效）
        if !selectedAnnotationIndices.isEmpty {
            if event.keyCode == 51 || event.keyCode == 117 {
                deleteSelectedAnnotation()
                return
            }
            if event.modifierFlags.contains(.command),
               event.modifierFlags.intersection([.option, .control, .shift]).isEmpty,
               event.charactersIgnoringModifiers?.lowercased() == "d" {
                duplicateSelectedAnnotation()
                return
            }
        }
        // 工具区快捷键：键位与匹配全部收在 `SelectionShortcuts`（唯一事实源），这里只做分发
        guard let command = SelectionShortcuts.command(for: event) else {
            if isShortcutHelpVisible {
                hideShortcutHelp()
                return
            }
            super.keyDown(with: event)
            return
        }
        if isShortcutHelpVisible {
            switch command {
            case .cancel, .help:
                hideShortcutHelp()
            default:
                // 其它快捷键：先收起速查浮层，再按正常流程执行
                hideShortcutHelp()
                performShortcut(command)
            }
            return
        }
        performShortcut(command)
    }

    /// Esc 的另一条系统路径（控件 / 焦点不在本视图时 AppKit 走 `cancelOperation:`）：
    /// 与 keyDown 里的取消键保持同一套优先级，避免提示弹窗抢焦点后按 Esc 没反应。
    override func cancelOperation(_ sender: Any?) {
        if numericEditor != nil {
            closeNumericEditor()
            return
        }
        if isShortcutHelpVisible {
            hideShortcutHelp()
            return
        }
        guard textEditor == nil else {
            super.cancelOperation(sender)
            return
        }
        onCancel?()
    }

    /// 工具区快捷键 → 现有操作（与点工具栏按钮 / 点 ✓ / 按方向键走同一批方法，不另起逻辑）。
    /// 行前先查 `SelectionShortcuts.blockReason`：录制选区只放行确认 / 取消，无有效选区 / 不可撤销等给轻提示。
    func performShortcut(_ command: SelectionShortcuts.Command) {
        // Shift 多窗口点选期间只放行取消；确认 / 标注工具 / 保存等都要等松开 Shift 定稿后再用。
        // 例外：?（默认 ⇧/）自己就带 Shift —— 还没画选区时按 Shift 会先进多窗口点选并闪烁窗口高亮，
        // 这里退出点选去开速查浮层；否则「按 ? 看速查」在多窗口点选下只会闪一下、什么也不发生
        if isMultiWindowPicking, command != .cancel {
            guard command == .help else { return }
            endMultiWindowPicking()
        }
        let hasValidSelection = SelectionGeometry.isValid(selection)
        if let reason = SelectionShortcuts.blockReason(for: command,
                                                       isRecordingPicker: isRecordingPicker,
                                                       hasValidSelection: hasValidSelection,
                                                       canUndo: history.canUndo,
                                                       canRedo: history.canRedo,
                                                       hasSelectedAnnotation: !selectedAnnotationIndices.isEmpty) {
            showShortcutFeedback(reason)
            return
        }
        switch command {
        case .tool(let tool):
            handleToolbarClick(.tool(tool))
            announceAccessibility(AccessibilityLabels.toolSelected(tool))
        case .pin:
            pinToScreen()
        case .undo:
            undo()
        case .redo:
            redo()
        case .ocr:
            triggerOCR()
        case .liveText:
            triggerLiveText()
        case .longCapture:
            longCapture()
        case .rotateClockwise:
            rotateOutputClockwise()
        case .flipHorizontal:
            flipOutputHorizontally()
        case .flipVertical:
            flipOutputVertically()
        case .bringForward:
            reorderSelectedAnnotations(.forward)
        case .sendBackward:
            reorderSelectedAnnotations(.backward)
        case .save:
            save()
        case .confirm:
            confirm()
        case .copy:
            copyToClipboard()
        case .copyColor:
            if !copyColorUnderCursor() {
                showShortcutFeedback(.noColorUnderCursor)
            }
        case .copyResolution:
            copySelectionResolution()
        case .help:
            showShortcutHelp()
        case .cancel:
            onCancel?()
        }
    }

    /// 方向键平移：选中标注 → 移动标注（多选整组一起移）；否则 → 移动选区（分别夹在选区 / 屏幕内）
    func nudgeFocused(dx: CGFloat, dy: CGFloat) {
        let indices = selectedAnnotationIndices
        if !indices.isEmpty {
            let shapes = indices.map { annotations[$0].shape }
            let delta = AnnotationGeometry.clampedDelta(
                for: shapes, delta: CGSize(width: dx, height: dy), within: selection
            )
            performEdit {
                for index in indices {
                    annotations[index].shape = AnnotationGeometry.movedShape(
                        annotations[index].shape, delta: delta, within: selection
                    )
                }
            }
            needsDisplay = true
            return
        }
        // 已经开始标注（有标注存在）→ 大选区锁定，方向键也不挪选区（历史编辑：改裁切框不清标注，允许移动）
        guard !selection.isNull, isDocumentEditor || annotations.isEmpty else { return }
        // 多窗口选区几何锁定：方向键不挪选区（选中标注已在上面单独处理）
        guard multiWindowSelection == nil else { return }
        performEdit {
            selection = SelectionGeometry.moved(rect: selection,
                                                to: CGPoint(x: selection.minX + dx, y: selection.minY + dy),
                                                grabOffset: .zero, bounds: bounds)
        }
        if isRecordingPicker, SelectionGeometry.isValid(selection) {
            onRecordingSelectionChanged?(selection)
        }
        needsDisplay = true
    }

    // MARK: - 整图变换（旋转 / 翻转）

    /// 顺时针旋转 90°（`R`）：只改导出图，选区 / 标注坐标不动；连点 4 次回到原样（进撤销栈）
    func rotateOutputClockwise() {
        performEdit { outputTransform.rotateClockwise() }
        announceOutputTransform()
    }

    /// 水平翻转（`H`）：左右镜像（进撤销栈）
    func flipOutputHorizontally() {
        performEdit { outputTransform.flipHorizontally() }
        announceOutputTransform()
    }

    /// 垂直翻转（`V`）：上下镜像（进撤销栈）
    func flipOutputVertically() {
        performEdit { outputTransform.flipVertically() }
        announceOutputTransform()
    }

    /// 变换变更后的反馈：重画（角标跟着变）+ 读屏器播报
    private func announceOutputTransform() {
        let text = outputTransform.badgeText ?? L10n.t("已恢复原始方向", "Orientation reset")
        announceAccessibility(text)
        needsDisplay = true
    }

    // MARK: - 确认 / 保存 / 其它出口

    func confirm() {
        guard SelectionGeometry.isValid(selection) else { return }
        onConfirm?(selection, annotations, outputTransform, watermark)
    }

    /// 点「保存」：把选区 + 标注 + 变换交出去（控制器负责落盘）
    func save() {
        guard SelectionGeometry.isValid(selection) else { return }
        onSave?(selection, annotations, outputTransform, watermark)
    }

    /// 按 `O`（或点工具栏 OCR 按钮）：识别选区内的文字 → 结果浮窗（只读可选中，「复制」写剪贴板）
    func triggerOCR() {
        guard !isRecordingPicker else { return }
        // 正在原地编辑文本：字母键是在打字，不做识别
        guard textEditor == nil else { return }
        guard SelectionGeometry.isValid(selection) else {
            NSSound.beep()
            return
        }
        // 多窗口选区：识别的是合成后的画布（由控制器逐窗抓取拼好再交给 OCR），不是冻结屏并集裁剪
        if multiWindowSelection != nil {
            guard let onMultiWindowOCR else {
                NSSound.beep()
                return
            }
            announceAccessibility(AccessibilityLabels.ocrStarted())
            onMultiWindowOCR(selection)
            return
        }
        announceAccessibility(AccessibilityLabels.ocrStarted())
        // 选区 → 全局屏幕坐标：给「正在识别文字…」进度提示定位用（贴选区上方）
        let windowRect = convert(selection, to: nil)
        let screenRect = window?.convertToScreen(windowRect)
        // 按选区裁剪原始分辨率快照
        let pixelRect = OCRCrop.pixelRect(selection: selection, viewSize: bounds.size,
                                          imageSize: snapshot.pixelSize)
        let cropped = pixelRect.flatMap { snapshot.croppedImage(pixelRect: $0) }
        OCRSelectionService.shared.recognize(
            croppedImage: cropped,
            screenRect: screenRect,
            screen: window?.screen,
            rememberAsFixedRegion: true,
            onSuccess: { [weak self] in
                self?.announceAccessibility(AccessibilityLabels.ocrFinished())
            },
            onError: { [weak self] message in
                self?.showOCRFailure(message)
            }
        )
    }

    /// 按 `L`（或点工具栏选字按钮）：把选区交给短命 Live Text helper 子进程直接拖选屏幕上的文字。
    /// 选区裁剪 / 屏幕坐标换算 / 拉起 helper 都由控制器做（与 OCR 同样的遮罩退场流程）。
    func triggerLiveText() {
        guard !isRecordingPicker else { return }
        guard textEditor == nil else { return }
        guard SelectionGeometry.isValid(selection) else {
            NSSound.beep()
            return
        }
        if multiWindowSelection != nil {
            showShortcutToast(L10n.t("多窗口截图不支持选字", "Live Text isn't available for multi-window capture"))
            return
        }
        if isDocumentEditor {
            showShortcutToast(L10n.t("编辑历史截图时不支持选字", "Live Text isn't available while editing a saved screenshot"))
            return
        }
        guard let onLiveText else {
            NSSound.beep()
            return
        }
        onLiveText(selection)
    }

    /// OCR 失败 / 没识别到文字：弹提示（遮罩是 screenSaver 层级，提示窗要再高一档才看得见）
    private func showOCRFailure(_ message: String) {
        announceAccessibility(AccessibilityLabels.ocrFailed(message), priority: .high)
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        alert.runModal()
        // 提示关掉后把键盘还给遮罩，Esc / 回车 / 再按 O 继续可用
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
    }

    /// 点「长截图」：把选区交出去（控制器负责关遮罩、切到滚动监测 + 实时拼接模式）
    func longCapture() {
        guard SelectionGeometry.isValid(selection) else { return }
        if isDocumentEditor {
            showShortcutToast(L10n.t("编辑历史截图时不支持长截图", "Long capture isn't available while editing a saved screenshot"))
            return
        }
        // 多窗口选区是多张独立窗口抓图拼出来的，没有可滚动的连续画面（iShot 同样不支持）
        if multiWindowSelection != nil {
            showShortcutToast(L10n.t("多窗口截图不支持长截图", "Long capture isn't available for multi-window capture"))
            return
        }
        onLongCapture?(selection)
    }

    /// 点「贴图」：把选区 + 标注 + 变换交出去（控制器合成后钉在屏幕上，关遮罩）
    func pinToScreen() {
        guard SelectionGeometry.isValid(selection) else { return }
        onPin?(selection, annotations, outputTransform, watermark)
    }

    /// 按 `⌘C`：强制复制到剪贴板（不受「确认动作」设置影响）
    func copyToClipboard() {
        guard SelectionGeometry.isValid(selection) else { return }
        onCopy?(selection, annotations, outputTransform, watermark)
    }
}
