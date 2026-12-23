import Cocoa

// 键盘事件，以及确认 / 保存 / 识别文字 / 长截图 / 贴图这些选区出口
extension SelectionView {
    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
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
        // 选中标注的编辑键：Delete / Backspace 删除、⌘D 复制（都可撤销，走同一套历史）
        if selectedAnnotationIndex != nil {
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

    /// 工具区快捷键 → 现有操作（与点工具栏按钮 / 点 ✓ / 按方向键走同一批方法，不另起逻辑）。
    /// 行前先查 `SelectionShortcuts.blockReason`：录制选区只放行确认 / 取消，无有效选区 / 不可撤销等给轻提示。
    func performShortcut(_ command: SelectionShortcuts.Command) {
        let hasValidSelection = SelectionGeometry.isValid(selection)
        if let reason = SelectionShortcuts.blockReason(for: command,
                                                       isRecordingPicker: isRecordingPicker,
                                                       hasValidSelection: hasValidSelection,
                                                       canUndo: history.canUndo,
                                                       canRedo: history.canRedo) {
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
        case .longCapture:
            longCapture()
        case .rotateClockwise:
            rotateOutputClockwise()
        case .flipHorizontal:
            flipOutputHorizontally()
        case .flipVertical:
            flipOutputVertically()
        case .save:
            save()
        case .confirm:
            confirm()
        case .copy:
            copyToClipboard()
        case .copyColor:
            if !copyColorHexUnderCursor() {
                showShortcutFeedback(.noColorUnderCursor)
            }
        case .help:
            showShortcutHelp()
        case .cancel:
            onCancel?()
        }
    }

    /// 方向键平移：选中标注 → 移动标注；否则 → 移动选区（分别夹在选区 / 屏幕内）
    func nudgeFocused(dx: CGFloat, dy: CGFloat) {
        if let index = selectedAnnotationIndex {
            performEdit {
                switch annotations[index].shape {
                case .rectangle(let rect):
                    let moved = SelectionGeometry.moved(rect: rect,
                                                        to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                        grabOffset: .zero, bounds: selection)
                    annotations[index].shape = .rectangle(moved)
                case .text(let rect, let text, let family):
                    let moved = SelectionGeometry.moved(rect: rect,
                                                        to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                        grabOffset: .zero, bounds: selection)
                    annotations[index].shape = .text(rect: moved, text: text, fontFamily: family)
                case .mosaic(let rect):
                    let moved = SelectionGeometry.moved(rect: rect,
                                                        to: CGPoint(x: rect.minX + dx, y: rect.minY + dy),
                                                        grabOffset: .zero, bounds: selection)
                    annotations[index].shape = .mosaic(rect: moved)
                case .arrow(let tail, let tip):
                    let moved = AnnotationGeometry.movedArrow(tail: tail, tip: tip,
                                                              delta: CGSize(width: dx, height: dy),
                                                              within: selection)
                    annotations[index].shape = .arrow(from: moved.tail, to: moved.tip)
                case .brush(let points):
                    annotations[index].shape = .brush(points: AnnotationGeometry.movedPoints(
                        points, delta: CGSize(width: dx, height: dy), within: selection
                    ))
                case .highlighter(let points):
                    annotations[index].shape = .highlighter(points: AnnotationGeometry.movedPoints(
                        points, delta: CGSize(width: dx, height: dy), within: selection
                    ))
                case .step(let center, let number):
                    let moved = CGPoint(x: min(max(center.x + dx, selection.minX), selection.maxX),
                                        y: min(max(center.y + dy, selection.minY), selection.maxY))
                    annotations[index].shape = .step(center: moved, number: number)
                }
            }
            needsDisplay = true
            return
        }
        // 已经开始标注（有标注存在）→ 大选区锁定，方向键也不挪选区
        guard !selection.isNull, annotations.isEmpty else { return }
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

    /// 顺时针旋转 90°（`R`）：只改导出图，选区 / 标注坐标不动；连点 4 次回到原样
    func rotateOutputClockwise() {
        outputTransform.rotateClockwise()
        announceOutputTransform()
    }

    /// 水平翻转（`H`）：左右镜像
    func flipOutputHorizontally() {
        outputTransform.flipHorizontally()
        announceOutputTransform()
    }

    /// 垂直翻转（`V`）：上下镜像
    func flipOutputVertically() {
        outputTransform.flipVertically()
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
        onConfirm?(selection, annotations, outputTransform)
    }

    /// 点「保存」：把选区 + 标注 + 变换交出去（控制器负责落盘）
    func save() {
        guard SelectionGeometry.isValid(selection) else { return }
        onSave?(selection, annotations, outputTransform)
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
        announceAccessibility(AccessibilityLabels.ocrStarted())
        // 选区 → 全局屏幕坐标：给「正在识别文字…」进度提示定位用（贴选区上方）
        let windowRect = convert(selection, to: nil)
        let screenRect = window?.convertToScreen(windowRect)
        // 只按选区解码快照方块，不把整屏原图解码进内存
        let pixelRect = OCRCrop.pixelRect(selection: selection, viewSize: bounds.size,
                                          imageSize: snapshot.pixelSize)
        let cropped = pixelRect.flatMap { snapshot.croppedImage(pixelRect: $0) }
        OCRSelectionService.shared.recognize(
            croppedImage: cropped,
            screenRect: screenRect,
            screen: window?.screen,
            onSuccess: { [weak self] in
                self?.announceAccessibility(AccessibilityLabels.ocrFinished())
            },
            onError: { [weak self] message in
                self?.showOCRFailure(message)
            }
        )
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
        onLongCapture?(selection)
    }

    /// 点「贴图」：把选区 + 标注 + 变换交出去（控制器合成后钉在屏幕上，关遮罩）
    func pinToScreen() {
        guard SelectionGeometry.isValid(selection) else { return }
        onPin?(selection, annotations, outputTransform)
    }

    /// 按 `⌘C`：强制复制到剪贴板（不受「确认动作」设置影响）
    func copyToClipboard() {
        guard SelectionGeometry.isValid(selection) else { return }
        onCopy?(selection, annotations, outputTransform)
    }
}
