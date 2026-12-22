import Cocoa

// 键盘事件，以及确认 / 保存 / 识别文字 / 长截图 / 贴图这些选区出口
extension SelectionView {
    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        // ⌘Z 撤销 / ⇧⌘Z 重做
        if event.modifierFlags.contains(.command), event.keyCode == 6 {
            if event.modifierFlags.contains(.shift) {
                redo()
            } else {
                undo()
            }
            return
        }
        // 方向键：平移当前焦点（选中标注优先；否则移动选区）；按住 Shift 一次 10 点
        if let delta = AnnotationGeometry.nudgeDelta(keyCode: event.keyCode) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            nudgeFocused(dx: delta.width * step, dy: delta.height * step)
            return
        }
        switch event.keyCode {
        case 53:          // ESC
            onCancel?()
        case 36, 76:      // 回车 / 小键盘回车
            confirm()
        case 17:          // T：识别选区内的文字（带 ⌘/⌥/⌃ 的组合键仍交给系统/输入法）
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                triggerOCR()
            } else {
                super.keyDown(with: event)
            }
        case 8:           // C：复制光标下像素的颜色（#RRGGBB）到剪贴板（⌘C 仍交给系统）
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                copyColorHexUnderCursor()
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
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
        needsDisplay = true
    }

    // MARK: - 确认 / 保存 / 其它出口

    func confirm() {
        guard SelectionGeometry.isValid(selection) else { return }
        onConfirm?(selection, annotations)
    }

    /// 点「保存」：把选区 + 标注交出去（AppDelegate 负责落盘 PNG）
    func save() {
        guard SelectionGeometry.isValid(selection) else { return }
        onSave?(selection, annotations)
    }

    /// 按 `t`：识别选区内的文字 → 结果浮窗（只读可选中，「复制」写剪贴板）
    func triggerOCR() {
        guard !isRecordingPicker else { return }
        // 正在原地编辑文本：`t` 是在打字，不做识别
        guard textEditor == nil else { return }
        guard SelectionGeometry.isValid(selection) else {
            NSSound.beep()
            return
        }
        // 选区 → 全局屏幕坐标：给「正在识别文字…」进度提示定位用（贴选区上方）
        let windowRect = convert(selection, to: nil)
        let screenRect = window?.convertToScreen(windowRect)
        OCRSelectionService.shared.recognize(
            fullImage: screenshotCG,
            viewSize: bounds.size,
            selection: selection,
            screenRect: screenRect
        ) { [weak self] message in
            self?.showOCRFailure(message)
        }
    }

    /// OCR 失败 / 没识别到文字：弹提示（遮罩是 screenSaver 层级，提示窗要再高一档才看得见）
    private func showOCRFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        alert.runModal()
        // 提示关掉后把键盘还给遮罩，Esc / 回车 / 再按 t 继续可用
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
    }

    /// 点「长截图」：把选区交出去（控制器负责关遮罩、切到滚动监测 + 实时拼接模式）
    func longCapture() {
        guard SelectionGeometry.isValid(selection) else { return }
        onLongCapture?(selection)
    }

    /// 点「贴图」：把选区 + 标注交出去（控制器合成后钉在屏幕上，关遮罩）
    func pinToScreen() {
        guard SelectionGeometry.isValid(selection) else { return }
        onPin?(selection, annotations)
    }
}
