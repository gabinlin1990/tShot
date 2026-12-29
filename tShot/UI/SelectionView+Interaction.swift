import Cocoa

// 鼠标 / 键盘事件：选区与标注的交互分发
// 键盘事件见 `SelectionView+Keyboard.swift`，标注草稿的生成 / 编辑见 `SelectionView+AnnotationEditing.swift`。
extension SelectionView {
    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        // 遮罩刚开出时 Shift 已经按着（热键前就按住 Shift）：补进多窗口点选，不依赖 flagsChanged
        if event.modifierFlags.contains(.shift), !isMultiWindowPicking, !isDocumentEditor {
            beginMultiWindowPicking()
        }
        handleMouseDown(atPoint: clamped(convert(event.locationInWindow, from: nil)),
                        clickCount: event.clickCount,
                        modifiers: event.modifierFlags)
    }

    /// 按下处理（左键；以及按住 ⌃ 拖动时由右键事件转进来的那一路，起点用按下那一刻的位置）
    /// - Parameter modifiers: 当前修饰键（⌘/⇧ 点标注 = 多选切换；其它路径默认空）
    func handleMouseDown(atPoint point: CGPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags = []) {
        // 跨屏截图已选满两块屏：其它屏暂时不响应新框选（避免第三块屏也起选区）
        if crossScreenSelectionBlocked { return }
        cursorPoint = point                       // 十字线 / 放大镜跟着光标
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        clearHoverTooltip()                       // 按下后收起悬停说明

        // 快捷键速查浮层打开时：点任意处只关闭浮层
        if isShortcutHelpVisible {
            hideShortcutHelp()
            return
        }

        // 文本框正在编辑：点到外面 = 收下文字结束编辑，这一下先不干别的
        if textEditor != nil {
            endTextEditing(commit: true)
            return
        }

        // 数值输入面板打开时：点到面板外 = 应用（非法输入留在面板里改）；面板内的空白处吞掉
        if let editor = numericEditor {
            if editor.frame.contains(point) { return }
            applyNumericEdit(editor.texts())
            return
        }

        // 多窗口出图方式选择条（独立截图 / 按实际遮罩出图）：优先于选区 / 点窗口交互
        if let layout = multiWindowModeControlLayout(), let mode = layout.hitTest(point) {
            setMultiWindowOutputMode(mode)
            return
        }

        // ⓪ 色盘优先（录制选区模式没有色盘/工具栏）
        if !isRecordingPicker, session.isPickerOpen, let picker = pickerLayout() {
            // 多彩预设色块：点一下套用并收起色盘（命中区外扩 2pt，12pt 色块也好点）
            if let presetIndex = picker.presetIndex(at: point) {
                pickPresetColor(at: presetIndex)
                return
            }
            // 本工具常用样式胶囊：点一下同时套颜色 + 大小并收起色盘
            for (index, rect) in picker.styleComboRects.enumerated()
            where rect.insetBy(dx: -1, dy: -1).contains(point) {
                pickStyleCombo(at: index)
                return
            }
            // 常用色色块：点一下套用并收起色盘（与点预设色一致）
            for (index, rect) in picker.recentSwatchRects.enumerated()
            where rect.insetBy(dx: -2, dy: -2).contains(point) {
                pickRecentColor(at: index)
                return
            }
            let center = picker.wheelCenter
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= picker.wheelRadius + 2 {
                drag.mode = .pickerWheel
                pickerDragStartColor = currentStyle().color
                beginEdit()
                pickColorFromWheel(point, layout: picker)
                return
            }
            if picker.valueRect.insetBy(dx: -4, dy: 0).contains(point) {
                drag.mode = .pickerValue
                pickerDragStartColor = currentStyle().color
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

        // ⓪.5 分辨率角标（选区定下来后常驻）：点一下复制分辨率；不抢选区的点击
        if showsResolutionBadge, let badge = sizeBadgePayload(),
           badge.frame.insetBy(dx: -2, dy: -2).contains(point) {
            copySelectionResolution()
            return
        }

        // ① 工具栏按钮 / 粗细滑块
        if !isRecordingPicker, let layout = toolbarLayout() {
            if let item = layout.item(at: point, tools: annotationTools) {
                handleToolbarClick(item)
                return
            }
            if let hit = layout.sliderHitRect(), hit.contains(point), let track = layout.sliderTrackRect {
                session.didPickPreset()          // 拖滑块也收起色盘
                drag.mode = .widthSlider
                beginEdit()
                setLineWidth(from: point, track: track)
                return
            }
        }

        // 多窗口截图：按住 Shift 时点窗口 / 点桌面空白切换选中（不进入普通拖框 / 双击编辑）
        if isMultiWindowPicking {
            // 别的屏已经开始多窗口选区：本屏在 Shift 松开前吞掉点击（避免又起一个普通选区）
            guard acceptsMultiWindowPicking else { return }
            drag.mode = .creating
            drag.anchor = point
            drag.draftAnnotation = nil
            return
        }

        // ①.4 ⌘ / ⇧ 点已有标注 → 多选切换（加入 / 移出选中集合；不进入拖动，避免误移整组）
        if !isRecordingPicker, !isMultiWindowPicking,
           modifiers.intersection([.command, .shift]).isEmpty == false,
           modifiers.intersection([.option, .control]).isEmpty,
           let index = SelectionInteraction.annotationIndex(at: point, annotations: annotations,
                                                            measure: measureHitContext()) {
            session.toggleAnnotationSelection(id: annotations[index].id)
            syncStyleFromSelectedAnnotation()
            needsDisplay = true
            postAccessibilityLayoutChanged()
            return
        }

        // ①.45 双击测量线的数字标签 → 标签归位（回到默认「贴线中点 + 法线偏移」，可撤销）
        if !isRecordingPicker, clickCount == 2, textEditor == nil,
           let index = measureLabelIndex(at: point) {
            resetMeasureLabel(at: index)
            needsDisplay = true
            postAccessibilityLayoutChanged()
            return
        }

        // ①.5 双击已有文本标注 → 重新进入原位文字编辑（预填原文；工具激活时也能双击）
        if !isRecordingPicker, clickCount == 2, textEditor == nil,
           let index = SelectionInteraction.textAnnotationIndex(at: point, annotations: annotations) {
            selectAnnotation(index)
            beginTextEditing(existing: annotations[index])
            return
        }

        // ①.6 双击选区内部（没工具、没标注；历史编辑里有标注也行）→ 打开数值精确输入面板（Tab 键同效）
        if clickCount == 2, session.activeTool == nil, isDocumentEditor || annotations.isEmpty,
           SelectionGeometry.isValid(selection), selection.contains(point),
           multiWindowSelection == nil, canOpenNumericEditor() {
            openNumericEditor()
            return
        }

        // ②–⑦ 交互判定（纯函数 SelectionInteraction）→ 进入对应模式。
        // 多窗口选区已定稿时几何锁死：只放行标注交互，选区手柄 / 移动 / 重新框选一律忽略。
        let press = SelectionInteraction.press(at: point, selection: selection, annotations: annotations,
                                               selectedAnnotationIndex: selectedAnnotationIndex,
                                               activeTool: session.activeTool,
                                               allowsMovingSelectionWithAnnotations: isDocumentEditor,
                                               measure: measureHitContext())
        if multiWindowSelection != nil {
            switch press {
            case .movingSelection, .resizingSelection:
                // 多窗口选区不能整体移动 / 拉伸
                session.deselectAnnotation()
                needsDisplay = true
                return
            case .creatingSelection:
                // 点选区外（暗区）：清掉多窗口选区，按普通流程重新拉框（与普通选区点外面一致）
                multiWindowSelection = nil
                highlightedWindow = nil
                onMultiWindowSelectionChanged?(nil)
            case .resizeSelectedAnnotation, .drawNew, .moveAnnotation, .lockedSelection:
                break
            }
        }
        switch press {
        case .resizeSelectedAnnotation(let handle):
            guard let index = selectedAnnotationIndex else { return }
            beginEdit()
            drag.mode = .resizingAnnotation(handle)
            drag.annotationDragBase = annotations[index]

        case .drawNew(let tool):
            styleStore.noteUsed(tool)
            scheduleStyleSave()
            if tool == .step {
                // 序号工具：点一下直接放一个递增序号圆标（不用拖框；号 = 现有最大号 + 1）
                let style = style(for: tool)
                let number = AnnotationGeometry.nextStepNumber(in: annotations)
                let step = Annotation(shape: .step(center: clampedToSelection(point), number: number),
                                      color: style.color, lineWidth: style.lineWidth,
                                      opacity: style.opacity)
                performEdit {
                    annotations.append(step)
                    session.didAddAnnotation(id: step.id)
                }
                recordStyleUsage(step)
                needsDisplay = true
                return
            }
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
            if tool == .eraser {
                // 橡皮擦：从按下点开始累积擦除路径；每次拖动从按下前快照重算（擦断的笔迹拆成多段），松手整体进历史
                beginEdit()
                drag.mode = .erasing
                drag.anchor = point
                drag.eraserPath = []
                drag.eraseBaseAnnotations = annotations
                updateEraser(to: point)
                return
            }
            drag.mode = .drawingAnnotation
            drag.anchor = point
            let shape: Annotation.Shape
            switch tool {
            case .rectangle:
                shape = .rectangle(CGRect(origin: point, size: .zero))
            case .ellipse:
                shape = .ellipse(rect: CGRect(origin: point, size: .zero))
            case .arrow:
                shape = .arrow(from: point, to: point)
            case .line:
                shape = .line(from: point, to: point)
            case .brush:
                shape = .brush(points: [point])
            case .highlighter:
                shape = .highlighter(points: [point])
            case .step, .text, .mosaic, .eraser:
                shape = .rectangle(CGRect(origin: point, size: .zero))   // 拖出框（打码区域；擦除不落形状）
            }
            let style = style(for: tool)
            drag.draftAnnotation = Annotation(
                shape: shape,
                color: style.color,
                lineWidth: style.lineWidth,
                opacity: tool == .mosaic ? 1 : style.opacity,
                lineStyle: style.lineStyle,
                // 直线工具的「标尺」开关：上次的开关状态决定这次拖出来是什么
                isMeasure: tool == .line && style.isMeasure
            )

        case .moveAnnotation(let index):
            // 点在已选中的成员上 → 保持多选并整组拖动；点在未选中的标注上 → 切成只选它
            if !session.isSelected(annotations[index].id) {
                selectAnnotation(index)
            }
            beginEdit()
            drag.mode = .movingAnnotation
            drag.annotationDragBase = annotations[index]
            drag.annotationDragBases = selectedAnnotationIndices.map { annotations[$0] }
            drag.annotationDragStart = point

        case .lockedSelection:
            // 已有标注 + 没点手柄 → 大选区锁定：只取消选中，不允许移动 / 重新框选（拉伸走手柄，上面已是 resizingSelection）
            session.deselectAnnotation()
            needsDisplay = true

        case .movingSelection:
            session.deselectAnnotation()
            beginEdit()
            drag.mode = .moving
            drag.moveGrabOffset = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            // 标注锚在画布上不动，移动的只是选区（已有标注时新截图流程是 lockedSelection，走不到这里）
            drag.draftAnnotation = nil

        case .resizingSelection(let handle):
            // 已有标注也照拉：标注原样留着（超出选区的部分不裁剪、不缩放）
            session.deselectAnnotation()
            beginEdit()
            drag.mode = .resizing(handle)
            drag.resizeBaseRect = selection
            drag.draftAnnotation = nil

        case .creatingSelection:
            session.deselectAnnotation()
            // 重新框选也进撤销历史：新截图流程仍清空旧标注 / 整图变换作新文档起点，
            // 但按下前的选区 + 标注 + 变换留在撤销栈里，误框选可按 ⌘Z 恢复
            beginEdit()
            drag.mode = .creating
            drag.anchor = point
            selection = CGRect(origin: point, size: .zero)
            if !isDocumentEditor {
                annotations.removeAll()
                outputTransform = .identity      // 重新框选：整图变换（旋转 / 翻转）退回默认
                session.resetAll()
            }
            drag.draftAnnotation = nil
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        // ⌃+左键 被系统拆成「右键按下 + 左键拖动」时的兜底：按按下那一刻的起点转入拖框流程
        beginControlDragIfNeeded(at: clamped(convert(event.locationInWindow, from: nil)))
        let rawPoint = convert(event.locationInWindow, from: nil)
        let point = clamped(rawPoint)
        cursorPoint = point                       // 十字线跟着光标（拖框 / 移动 / 标注时照常显示）
        // 跨屏选区：拖框用「没夹回本屏」的原始点，选区才能越过本屏边缘延伸到相邻屏
        let freePoint = allowsCrossScreenSelection ? rawPoint : point
        let snapping = !event.modifierFlags.contains(.option)   // 按住 Option 临时关吸附
        let square = event.modifierFlags.contains(.shift)       // 按住 Shift 建框约束正方形 / 拉伸锁宽高比
        let centered = event.modifierFlags.contains(.control)   // 按住 Control 从中心缩放
        switch drag.mode {
        case .creating:
            // Shift 多窗口点选模式下拖动：退出多窗口点选，按原行为拉正方形框
            if isMultiWindowPicking { cancelMultiWindowForRegionDrag() }
            // 建框：拖动点吸附到窗口边 / 屏幕边 / 角（起点保持按下位置；跨屏时允许越过本屏边缘）
            selection = snappedCreateRect(from: drag.anchor, to: freePoint, snapping: snapping,
                                          constrainSquare: square, centered: centered)
            updateSnapGuides(for: selection, snapping: snapping)
        case .moving:
            // 移动选区：整块吸附
            selection = snappedMovedRect(to: point, grabOffset: drag.moveGrabOffset, snapping: snapping)
            updateSnapGuides(for: selection, snapping: snapping)
        case .resizing(let handle):
            // 拉伸选区：只吸附被拖的边；与建框松手保持同一语义（文档：松手后选区裁回起始屏，
            // 之后只能在本屏内移动 / 拉伸），拉伸过程同样夹在本屏 bounds 内，不越过本屏边缘
            selection = snappedResizedRect(handle, to: point, snapping: snapping,
                                           proportional: square)
            updateSnapGuides(for: selection, snapping: snapping)
        case .drawingAnnotation:
            updateDraft(to: point)
        case .erasing:
            updateEraser(to: point)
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
        applyDraggingCursor(for: drag.mode)
        updateHighlightedWindow(at: point)         // 拖动时不显示窗口候选高亮
        // 选区变了：通知外部（跨屏选区要广播到其它屏的遮罩上）
        switch drag.mode {
        case .creating, .moving, .resizing:
            onSelectionChanged?(selection.isNull ? nil : selection)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // ⌃+左键 的收尾（右键按下 + 左键松开 / 拖动的混合投递）：没拖动就仍当右键取消
        if drag.controlDragStarted || drag.controlDragAnchor != nil {
            let started = drag.controlDragStarted
            drag.controlDragStarted = false
            drag.controlDragAnchor = nil
            guard started else {
                onCancel?()
                return
            }
        }
        let rawPoint = convert(event.locationInWindow, from: nil)
        let point = clamped(rawPoint)
        cursorPoint = point
        // 跨屏选区：松手时也按未夹取的原始点算，选区才停得住（不回弹到本屏边缘）
        let freePoint = allowsCrossScreenSelection ? rawPoint : point
        let snapping = !event.modifierFlags.contains(.option)   // 按住 Option 临时关吸附
        let square = event.modifierFlags.contains(.shift)       // 按住 Shift 建框约束正方形 / 拉伸锁宽高比
        let centered = event.modifierFlags.contains(.control)   // 按住 Control 从中心缩放
        switch drag.mode {
        case .creating:
            // Shift 多窗口点选：单击（没拖出框）→ 切换光标下的窗口 / 桌面底板选中；当选完松开 Shift 才定稿
            if isMultiWindowPicking, SelectionSnap.isClick(from: drag.anchor, to: freePoint) {
                drag.mode = .none
                clearSnapGuides()
                toggleMultiWindow(at: point)
                updateHighlightedWindow(at: point)
                updateHoverCursor(at: point)
                postAccessibilityLayoutChanged()
                return
            }
            // 单击（没拖出框）→ 光标下的窗口整体做选区（iShot 式）；拖拽 → 拖动点吸附后建框（起点不吸）
            selection = SelectionSnap.finishedCreating(from: drag.anchor, to: freePoint,
                                                       windowFrames: windowFrames,
                                                       candidates: snapping ? snapCandidates() : .empty,
                                                       constrainSquare: square, centered: centered)
        case .moving:
            selection = snappedMovedRect(to: point, grabOffset: drag.moveGrabOffset, snapping: snapping)
        case .resizing(let handle):
            // 与建框松手一致：拉伸结果夹在本屏 bounds 内（之后选区只能在本屏内移动 / 拉伸）
            selection = snappedResizedRect(handle, to: point, snapping: snapping,
                                           proportional: square)
        case .drawingAnnotation:
            updateDraft(to: point)
            finishDraft()
        case .erasing:
            updateEraser(to: point)
        case .movingAnnotation:
            moveAnnotation(to: point)
        case .resizingAnnotation(let handle):
            resizeAnnotation(handle: handle, to: point)
            // 拖得太小就退回按下前的样子
            if let index = selectedAnnotationIndex,
               let base = drag.annotationDragBase, !isAnnotationUsable(annotations[index]) {
                annotations[index] = base
            }
        case .pickerWheel, .pickerValue, .widthSlider:
            break
        case .none:
            break
        }
        let finishedMode = drag.mode
        drag.mode = .none
        clearSnapGuides()                       // 松手：吸附参考线收起来

        // 色盘拖动结束：记下「上一色」和最近用色（拖动中间帧不算）
        if finishedMode == .pickerWheel || finishedMode == .pickerValue {
            finishPickerDrag()
        }

        // 太小的（只是点了一下）不算选区：还原按下前的选区 / 标注 / 整图变换，历史不动
        // （以前误触一下会把标注和撤销历史一起清掉，连 ⌘Z 都救不回来）
        if !selection.isNull, !SelectionGeometry.isValid(selection) {
            if let start = changeStartState {
                applyHistoryState(start)
            } else {
                selection = .null
                annotations.removeAll()
                outputTransform = .identity
                session.resetAll()
            }
            changeStartState = nil
            drag.mode = .none
            clearSnapGuides()
            needsDisplay = true
            updateHoverCursor(at: point)
            updateHighlightedWindow(at: point)
            return
        }

        // 重新框选 / 改裁剪框同样进撤销历史（新截图流程旧历史不再清空，撤销可回到框选前的整份文档）
        endEdit()                           // 没实际变化会自动忽略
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

        // 选区定下来了（拖框松手）：裁到本屏内，之后选区只能在本屏里移动 / 拉伸；
        // 是否保留其它屏遮罩（跨屏截图：设置开启，或松手时按住 ⌘）交给控制器决定。
        if case .creating = finishedMode {
            if clampSelectionToBoundsOnRelease() {
                allowsCrossScreenSelection = false
                let keepOtherScreens = !isRecordingPicker && !autoOCROnRelease
                    && (OutputPreferencesStore.load().crossScreenCaptureEnabled
                        || event.modifierFlags.contains(.command))
                onSelectionSettled?(true, keepOtherScreens)
            } else {
                onSelectionSettled?(false, false)
            }
        }
        // 拉伸松手与建框松手一致：即使之前允许跨屏，松手后也裁回本屏并关闭跨屏延伸
        if case .resizing = finishedMode, clampSelectionToBoundsOnRelease() {
            allowsCrossScreenSelection = false
        }

        // 全局 OCR 选区模式：框选松手且选区有效 → 交给控制器收遮罩并自动识别（一次性）
        if autoOCROnRelease, case .creating = finishedMode, SelectionGeometry.isValid(selection) {
            onAutoOCRSelection?(selection)
            return
        }

        // 录制选区模式：选区变化（拖选 / 移动 / 拉伸完）通知外部更新录制区域与控制条
        if isRecordingPicker, SelectionGeometry.isValid(selection) {
            onRecordingSelectionChanged?(selection)
        }
        // 松手后按当前落点恢复光标（闭合抓手 → 张开 / 箭头 / 十字准星）
        updateHoverCursor(at: point)
        updateHighlightedWindow(at: point)
        // 选区 / 工具栏显隐 / 标注列表可能都变了：让 VoiceOver 重新读一遍
        postAccessibilityLayoutChanged()
    }

    override func rightMouseDown(with event: NSEvent) {
        if isShortcutHelpVisible {
            hideShortcutHelp()
            return
        }
        // 数值编辑面板打开时：右键只收起面板（不退出本次截图）
        if numericEditor != nil {
            closeNumericEditor()
            return
        }
        // macOS 把 ⌃+左键 当右键事件送来；而按住 ⌃ 拖框是「从中心缩放」。
        // 这里先记下起点：真拖动了（超出单击容差）再转进左键拖框流程，纯 ⌃ 单击仍当右键取消。
        guard event.modifierFlags.contains(.control), !isPassiveCrossScreen else {
            onCancel?()
            return
        }
        let point = clamped(convert(event.locationInWindow, from: nil))
        // 落在工具栏 / 色盘上不做 ⌃ 拖框（否则一按下就会点到按钮）
        if let layout = toolbarLayout(), layout.frame.contains(point) {
            onCancel?()
            return
        }
        if let picker = pickerLayout(), picker.frame.contains(point) {
            onCancel?()
            return
        }
        drag.controlDragAnchor = point
        drag.controlDragStarted = false
    }

    /// ⌃ 拖动：越过单击容差后按按下那一刻的起点进入正常拖框流程（建框时 ⌃ 生效 → 从中心缩放）
    override func rightMouseDragged(with event: NSEvent) {
        beginControlDragIfNeeded(at: clamped(convert(event.locationInWindow, from: nil)))
        guard drag.controlDragStarted else { return }
        mouseDragged(with: event)
    }

    /// ⌃ 松手：拖过 → 走正常鼠标松手流程；没拖（纯 ⌃ 单击）→ 照旧当右键取消
    override func rightMouseUp(with event: NSEvent) {
        if drag.controlDragStarted {
            drag.controlDragStarted = false
            drag.controlDragAnchor = nil
            mouseUp(with: event)
            return
        }
        guard drag.controlDragAnchor != nil else { return }
        drag.controlDragAnchor = nil
        onCancel?()
    }

    /// ⌃ 拖动起步：还没越过单击容差就只更新光标；越过之后按按下那一刻的起点进入正常按下 / 拖动流程。
    /// 起点清掉就不再有 pending 状态，避免左右键事件混投时重复进入。
    private func beginControlDragIfNeeded(at point: CGPoint) {
        guard let anchorPoint = drag.controlDragAnchor else { return }
        guard hypot(point.x - anchorPoint.x, point.y - anchorPoint.y) > SelectionSnap.clickSlop else { return }
        drag.controlDragAnchor = nil
        drag.controlDragStarted = true
        handleMouseDown(atPoint: anchorPoint, clickCount: 1)
    }

    /// 建框 / 拉伸松手时把选区裁回本屏 bounds（跨屏拖框只在拖动期间高亮其它屏；
    /// 文档语义：松手后默认裁回起始屏，之后选区只能在本屏内移动 / 拉伸）。返回是否仍为有效选区。
    private func clampSelectionToBoundsOnRelease() -> Bool {
        guard SelectionGeometry.isValid(selection) else { return false }
        let clamped = selection.intersection(bounds)
        guard SelectionGeometry.isValid(clamped) else {
            selection = .null
            return false
        }
        selection = clamped
        return true
    }
}
