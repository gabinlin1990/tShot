import Cocoa

// 鼠标 / 键盘事件：选区与标注的交互分发
extension SelectionView {
    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        cursorPoint = point                       // 十字线 / 放大镜跟着光标
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        toolTip = nil                             // 按下后收起悬停说明

        // 文本框正在编辑：点到外面 = 收下文字结束编辑，这一下先不干别的
        if textEditor != nil {
            endTextEditing(commit: true)
            return
        }

        // ⓪ 色盘优先（录制选区模式没有色盘/工具栏）
        if !isRecordingPicker, session.isPickerOpen, let picker = pickerLayout() {
            let center = picker.wheelCenter
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= picker.wheelRadius + 2 {
                mode = .pickerWheel
                beginEdit()
                pickColorFromWheel(point, layout: picker)
                return
            }
            if picker.valueRect.insetBy(dx: -4, dy: 0).contains(point) {
                mode = .pickerValue
                beginEdit()
                pickValue(point, layout: picker)
                return
            }
            if picker.frame.contains(point) {
                return   // 面板空白处：吞掉
            }
            // 点在面板外：色盘收起；点在「＋」按钮上只收起并消耗这次点击（避免又 toggle 打开）
            let onCustomColorButton = toolbarLayout()?.customColorRect?.contains(point) ?? false
            let consumed = session.consumeOutsideClickWhilePickerOpen(onCustomColorButton: onCustomColorButton)
            needsDisplay = true
            if consumed { return }
            // 其余情况继续按正常流程处理这次点击
        }

        // ① 工具栏按钮 / 粗细滑块
        if !isRecordingPicker, let layout = toolbarLayout() {
            if let item = layout.item(at: point, tools: annotationTools) {
                handleToolbarClick(item)
                return
            }
            if let hit = layout.sliderHitRect(), hit.contains(point), let track = layout.sliderTrackRect {
                session.didPickPreset()          // 拖滑块也收起色盘
                mode = .widthSlider
                beginEdit()
                setLineWidth(from: point, track: track)
                return
            }
        }

        // ①.5 双击已有文本标注 → 重新进入原位文字编辑（预填原文；工具激活时也能双击）
        if !isRecordingPicker, event.clickCount == 2, textEditor == nil,
           let index = SelectionInteraction.textAnnotationIndex(at: point, annotations: annotations) {
            selectAnnotation(index)
            beginTextEditing(existing: annotations[index])
            return
        }

        // ②–⑦ 交互判定（纯函数 SelectionInteraction）→ 进入对应模式
        switch SelectionInteraction.press(at: point, selection: selection, annotations: annotations,
                                          selectedAnnotationIndex: selectedAnnotationIndex,
                                          activeTool: session.activeTool) {
        case .resizeSelectedAnnotation(let handle):
            guard let index = selectedAnnotationIndex else { return }
            beginEdit()
            mode = .resizingAnnotation(handle)
            annotationDragBase = annotations[index]

        case .drawNew(let tool):
            styleStore.noteUsed(tool)
            scheduleStyleSave()
            if tool == .text {
                // 文本工具（iShot 式）：点一下直接出现输入区（不用拖框），随字数向右/向下扩，不自动换行
                let origin = clampedToSelection(point)
                let textStyle = style(for: .text)
                let placeholder = TextBoxRenderer.boundingRect(
                    originTopLeft: origin, text: "", family: styleStore.textFontFamily, size: textStyle.lineWidth
                )
                beginTextEditing(in: clampedTextRect(placeholder))
                return
            }
            mode = .drawingAnnotation
            anchor = point
            let shape: Annotation.Shape
            switch tool {
            case .rectangle:
                shape = .rectangle(CGRect(origin: point, size: .zero))
            case .arrow:
                shape = .arrow(from: point, to: point)
            case .brush:
                shape = .brush(points: [point])
            case .text, .mosaic:
                shape = .rectangle(CGRect(origin: point, size: .zero))   // 拖出框（马赛克）
            }
            let style = style(for: tool)
            draftAnnotation = Annotation(
                shape: shape,
                color: style.color,
                lineWidth: style.lineWidth
            )

        case .moveAnnotation(let index):
            selectAnnotation(index)
            beginEdit()
            mode = .movingAnnotation
            annotationDragBase = annotations[index]
            annotationDragStart = point

        case .lockedSelection:
            // 已有标注 → 大选区锁定：只取消选中，不允许移动 / 拉伸 / 重新框选
            session.deselectAnnotation()
            needsDisplay = true

        case .movingSelection:
            session.deselectAnnotation()
            beginEdit()
            mode = .moving
            moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            annotations.removeAll()
            draftAnnotation = nil

        case .resizingSelection(let handle):
            session.deselectAnnotation()
            beginEdit()
            mode = .resizing(handle)
            resizeBaseRect = selection
            annotations.removeAll()
            draftAnnotation = nil

        case .creatingSelection:
            session.deselectAnnotation()
            mode = .creating
            anchor = point
            selection = CGRect(origin: point, size: .zero)
            annotations.removeAll()
            draftAnnotation = nil
            session.resetAll()
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let rawPoint = convert(event.locationInWindow, from: nil)
        let point = clamped(rawPoint)
        cursorPoint = point                       // 十字线跟着光标（拖框 / 移动 / 标注时照常显示）
        // 跨屏选区：拖框用「没夹回本屏」的原始点，选区才能越过本屏边缘延伸到相邻屏
        let freePoint = allowsCrossScreenSelection ? rawPoint : point
        switch mode {
        case .creating:
            // 建框：起止点都吸附到窗口边 / 屏幕边 / 角（跨屏时允许越过本屏边缘）
            selection = snappedCreateRect(from: anchor, to: freePoint)
            updateSnapGuides(for: selection)
        case .moving:
            // 移动选区：整块吸附
            selection = snappedMovedRect(to: point, grabOffset: moveGrabOffset)
            updateSnapGuides(for: selection)
        case .resizing(let handle):
            // 拉伸选区：只吸附被拖的边（跨屏时允许越过本屏边缘）
            selection = allowsCrossScreenSelection
                ? snappedResizedRectCrossScreen(handle, to: freePoint)
                : snappedResizedRect(handle, to: point)
            updateSnapGuides(for: selection)
        case .drawingAnnotation:
            updateDraft(to: point)
        case .movingAnnotation:
            moveAnnotation(to: point)
        case .resizingAnnotation(let handle):
            resizeAnnotation(handle: handle, to: point)
        case .pickerWheel:
            if let picker = pickerLayout() { pickColorFromWheel(point, layout: picker) }
        case .pickerValue:
            if let picker = pickerLayout() { pickValue(point, layout: picker) }
        case .widthSlider:
            if let track = toolbarLayout()?.sliderTrackRect { setLineWidth(from: point, track: track) }
        case .none:
            return
        }
        // 拖动中的光标：拉框 / 画标注 → 十字准星；移动 → 闭手；手柄 → 对应方向的拉伸光标
        applyDraggingCursor(for: mode)
        updateHighlightedWindow(at: point)         // 拖动时不显示窗口候选高亮
        // 选区变了：通知外部（跨屏选区要广播到其它屏的遮罩上）
        switch mode {
        case .creating, .moving, .resizing:
            onSelectionChanged?(selection.isNull ? nil : selection)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let rawPoint = convert(event.locationInWindow, from: nil)
        let point = clamped(rawPoint)
        cursorPoint = point
        // 跨屏选区：松手时也按未夹取的原始点算，选区才停得住（不回弹到本屏边缘）
        let freePoint = allowsCrossScreenSelection ? rawPoint : point
        switch mode {
        case .creating:
            selection = snappedCreateRect(from: anchor, to: freePoint)
        case .moving:
            selection = snappedMovedRect(to: point, grabOffset: moveGrabOffset)
        case .resizing(let handle):
            selection = allowsCrossScreenSelection
                ? snappedResizedRectCrossScreen(handle, to: freePoint)
                : snappedResizedRect(handle, to: point)
        case .drawingAnnotation:
            updateDraft(to: point)
            finishDraft()
        case .movingAnnotation:
            moveAnnotation(to: point)
        case .resizingAnnotation(let handle):
            resizeAnnotation(handle: handle, to: point)
            // 拖得太小就退回按下前的样子
            if let index = selectedAnnotationIndex,
               let base = annotationDragBase, !isAnnotationUsable(annotations[index]) {
                annotations[index] = base
            }
        case .pickerWheel, .pickerValue, .widthSlider:
            break
        case .none:
            break
        }
        let finishedMode = mode
        mode = .none
        clearSnapGuides()                       // 松手：吸附参考线收起来

        // 太小的（只是点了一下）不算选区，清掉
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            selection = .null
            annotations.removeAll()
            session.resetAll()
            history.reset()
            changeStartState = nil
        }

        if case .creating = finishedMode {
            // 重新拉了选区：作为新历史的起点（旧历史清空）
            history.reset()
            changeStartState = nil
        } else {
            endEdit()                           // 没实际变化会自动忽略
        }
        flushStyleSave()                        // 松手：去抖中的样式改动立即落盘
        needsDisplay = true

        // 松手后把最终选区（或"选区没了"）同步给外部：跨屏选区结束时要把其它屏的高亮收掉
        if allowsCrossScreenSelection {
            switch finishedMode {
            case .creating, .moving, .resizing:
                onSelectionChanged?(selection.isNull ? nil : selection)
            default:
                break
            }
        }

        // 录制选区模式：选区变化（拖选 / 移动 / 拉伸完）通知外部更新录制区域与控制条
        if isRecordingPicker, SelectionGeometry.isValid(selection) {
            onRecordingSelectionChanged?(selection)
        }
        // 松手后按当前落点恢复光标（闭合抓手 → 张开 / 箭头 / 十字准星）
        updateHoverCursor(at: point)
        updateHighlightedWindow(at: point)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    // MARK: - 标注草稿 / 编辑

    func updateDraft(to point: CGPoint) {
        guard var draft = draftAnnotation else { return }
        let inner = clampedToSelection(point)
        switch draft.shape {
        case .rectangle:
            draft.shape = .rectangle(SelectionGeometry.rect(from: anchor, to: inner))
        case .arrow:
            draft.shape = .arrow(from: anchor, to: inner)
        case .brush(let points):
            var updated = points
            if let last = updated.last, hypot(inner.x - last.x, inner.y - last.y) >= 1.5 {
                updated.append(inner)
            }
            draft.shape = .brush(points: updated)
        case .text, .mosaic:
            break
        }
        draftAnnotation = draft
    }

    /// 松手：够大才落成正式标注，并让它保持选中（焦点留在刚画的标注上）
    func finishDraft() {
        guard let draft = draftAnnotation else { return }
        draftAnnotation = nil

        // 马赛克工具：拖动时是矩形预览，落成马赛克区域
        var finalDraft = draft
        if session.activeTool == .mosaic, case .rectangle(let rect) = draft.shape {
            finalDraft.shape = .mosaic(rect: rect)
        }

        guard isAnnotationUsable(finalDraft) else { return }
        performEdit {
            annotations.append(finalDraft)
            session.didAddAnnotation(id: finalDraft.id)
            syncStyleFromSelectedAnnotation()
        }
    }

    func isAnnotationUsable(_ annotation: Annotation) -> Bool {
        switch annotation.shape {
        case .rectangle(let rect):
            return rect.width >= 3 && rect.height >= 3
        case .arrow(let tail, let tip):
            return hypot(tip.x - tail.x, tip.y - tail.y) >= 5
        case .brush(let points):
            guard points.count >= 2 else { return false }
            var length: CGFloat = 0
            for index in 0..<(points.count - 1) {
                length += hypot(points[index + 1].x - points[index].x, points[index + 1].y - points[index].y)
            }
            return length >= 3
        case .text(let rect, let text, _):
            return rect.width >= 8 && rect.height >= 8 && !text.isEmpty
        case .mosaic(let rect):
            return rect.width >= 3 && rect.height >= 3
        }
    }

    /// 平移选中标注（坐标夹在选区内）
    func moveAnnotation(to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              let base = annotationDragBase else { return }
        let dx = point.x - annotationDragStart.x
        let dy = point.y - annotationDragStart.y

        switch base.shape {
        case .rectangle(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .rectangle(moved)
        case .text(let rect, let text, let family):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
            annotations[index].shape = .text(rect: moved, text: text, fontFamily: family)
        case .mosaic(let rect):
            let grabOffset = CGPoint(x: annotationDragStart.x - rect.minX, y: annotationDragStart.y - rect.minY)
            let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: selection)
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

    /// 拖标注手柄：方框改角（改大小/坐标）、箭头改两端（拖尖端 = 像钟针一样转指向，同时可改长度）
    func resizeAnnotation(handle: AnnotationHandle, to point: CGPoint) {
        guard let index = selectedAnnotationIndex,
              let base = annotationDragBase else { return }
        let p = clampedToSelection(point)

        switch (base.shape, handle) {
        case (.rectangle(let rect), _):
            annotations[index].shape = .rectangle(AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.mosaic(let rect), _):
            annotations[index].shape = .mosaic(rect: AnnotationGeometry.resizedRect(rect, handle: handle, to: p))
        case (.arrow(_, let tip), .arrowTail):
            annotations[index].shape = .arrow(from: p, to: tip)
        case (.arrow(let tail, _), .arrowTip):
            annotations[index].shape = .arrow(from: tail, to: p)
        default:
            break
        }
    }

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
