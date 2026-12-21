import Cocoa

// 工具栏交互、属性/样式同步、色盘、撤销/重做（SelectionView 的样式与历史部分）
extension SelectionView {
    // MARK: - 工具栏布局 / 绘制

    func toolbarLayout() -> SelectionToolbarLayout? {
        SelectionToolbarLayout.make(
            selection: selection,
            bounds: bounds,
            showsAttributes: session.showsAttributes,
            styleKind: styleKind(),
            toolCount: annotationTools.count,
            colorCount: annotationColors.count
        )
    }

    // MARK: - 色盘

    func pickerLayout() -> SelectionPickerLayout? {
        guard session.isPickerOpen, let toolbar = toolbarLayout() else { return nil }
        return SelectionPickerLayout.make(toolbarFrame: toolbar.frame, bounds: bounds)
    }

    func openPicker() {
        // 从当前颜色（选中标注 / 当前工具自己的颜色）反推 HSV 作为起始位置
        if let rgb = currentStyle().color.usingColorSpace(.sRGB) {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            pickerHue = h
            pickerSaturation = s
            pickerValue = v
        }
        session.setPickerOpen(true)
        needsDisplay = true
    }

    func pickColorFromWheel(_ point: CGPoint, layout: SelectionPickerLayout) {
        let hs = AnnotationGeometry.hueSaturation(
            inWheelAt: point,
            center: layout.wheelCenter,
            radius: layout.wheelRadius
        )
        pickerHue = hs.hue
        pickerSaturation = hs.saturation
        applyPickerColor()
    }

    func pickValue(_ point: CGPoint, layout: SelectionPickerLayout) {
        pickerValue = AnnotationGeometry.brightness(inValueBarAt: point, rect: layout.valueRect)
        applyPickerColor()
    }

    func applyPickerColor() {
        let rgb = AnnotationGeometry.rgbFromHSV(h: pickerHue, s: pickerSaturation, v: pickerValue)
        let color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        applyColor(color)
    }

    // MARK: - 属性 / 选中

    /// 当前属性归属哪种工具：选中标注的类型优先，其次当前激活的工具，都没有就回退到「上次用的工具」
    /// （属性区已经展开但既无工具也无选中时，仍然显示并编辑上次那套属性）
    func styleKind() -> AnnotationTool {
        let selectedKind = selectedAnnotationIndex.map { ToolStyleStore.kind(of: annotations[$0].shape) }
        return styleStore.styleKind(selectedKind: selectedKind, activeTool: session.activeTool)
    }

    func style(for tool: AnnotationTool) -> ToolStyle {
        styleStore.style(for: tool)
    }

    /// 工具栏属性区当前展示的样式
    func currentStyle() -> ToolStyle {
        styleStore.style(for: styleKind())
    }

    /// 改颜色：选中标注时改它（并记为该类型的当前属性），否则改当前工具的默认
    func applyColor(_ color: NSColor) {
        if let index = selectedAnnotationIndex {
            annotations[index].color = color
        }
        styleStore.setColor(color, for: styleKind())
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 改线宽 / 字号 / 格子大小：同上（夹在该工具自己的滑块范围内）
    func applyLineWidth(_ width: CGFloat) {
        let kind = styleKind()
        let clamped = styleStore.setLineWidth(width, for: kind)
        if let index = selectedAnnotationIndex {
            annotations[index].lineWidth = clamped
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    func selectAnnotation(_ index: Int) {
        guard annotations.indices.contains(index) else { return }
        session.selectAnnotation(id: annotations[index].id)
        syncStyleFromSelectedAnnotation()
        needsDisplay = true
    }

    /// 让该类型自己的属性跟随选中的标注（切回另一种类型时还是它自己的属性）
    func syncStyleFromSelectedAnnotation() {
        guard let index = selectedAnnotationIndex else { return }
        styleStore.adopt(annotations[index])
        scheduleStyleSave()
    }

    // MARK: - 样式持久化（UserDefaults，去抖写盘）

    /// 属性改动后调它：拖粗细滑块 / 拖色盘会连续触发 applyLineWidth / applyColor，
    /// 每帧写一次 UserDefaults（JSON 编码 + 写盘）过于频繁，所以统一去抖 0.3s：
    /// 连续拖动期间只在停下后写一次；mouseUp 时立即 flush，保证松手就落盘。
    func scheduleStyleSave() {
        styleSavePending = true
        styleSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.styleSaveWorkItem = nil
            self?.saveStyleNow()
        }
        styleSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 立刻落盘（mouseUp / 视图销毁前调用；没有待保存改动时什么也不做）
    func flushStyleSave() {
        styleSaveWorkItem?.cancel()
        styleSaveWorkItem = nil
        guard styleSavePending else { return }
        saveStyleNow()
    }

    private func saveStyleNow() {
        styleSavePending = false
        styleStore.save()
    }

    /// 恢复默认工具样式（设置窗口「恢复默认工具样式」按钮 → AppDelegate → 这里）：
    /// 取消待执行的去抖任务，当前视图立即用回默认样式，并清掉 UserDefaults 里的快照。
    func resetStyleToDefault() {
        styleSaveWorkItem?.cancel()
        styleSaveWorkItem = nil
        styleSavePending = false
        styleStore = ToolStyleStore()
        ToolStyleStore.clearPersistence()
        needsDisplay = true
    }

    // MARK: - 撤销 / 重做（PS 式历史）

    func currentHistoryState() -> AnnotationDocument {
        AnnotationDocument(selection: selection, annotations: annotations)
    }

    /// 手势/拖动开始：记下操作前的文档快照，结束时用 `endEdit()` 提交（没变化会被历史栈忽略）
    func beginEdit() {
        changeStartState = currentHistoryState()
    }

    /// 手势/拖动结束：提交自 `beginEdit()` 以来的变更
    func endEdit() {
        guard let before = changeStartState else { return }
        changeStartState = nil
        commitChange(from: before)
    }

    /// 一次性编辑（点按钮改颜色、落成标注、方向键微调等）：前后各取一次快照提交
    func performEdit(_ body: () -> Void) {
        let before = currentHistoryState()
        body()
        commitChange(from: before)
    }

    /// 提交一次变更：before 为操作前状态；与当前相同则被历史栈忽略
    func commitChange(from before: AnnotationDocument) {
        history.commit(before: before, after: currentHistoryState())
        needsDisplay = true
    }

    func applyHistoryState(_ state: AnnotationDocument) {
        // 只替换文档内容；工具/选中/颜色线宽/色盘等工具栏状态一律不动
        selection = state.selection
        annotations = state.annotations
        // 唯一例外：选中的那个标注被撤没了 → 清掉选中（按稳定 id 判断，不受数组顺序影响）
        if let id = session.selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
            session.setSelectedAnnotation(nil)
        }
        draftAnnotation = nil
        annotationDragBase = nil
        mode = .none
        needsDisplay = true
    }

    func undo() {
        guard let previous = history.undo(current: currentHistoryState()) else { return }
        applyHistoryState(previous)
    }

    func redo() {
        guard let next = history.redo(current: currentHistoryState()) else { return }
        applyHistoryState(next)
    }

    func setLineWidth(from point: CGPoint, track: CGRect) {
        guard track.width > 0 else { return }
        let range = ToolStyleStore.sliderRange(for: styleKind())
        let t = min(max((point.x - track.minX) / track.width, 0), 1)
        let raw = range.lowerBound + t * (range.upperBound - range.lowerBound)
        // 按 0.5 取整，免得数值出现一长串小数
        applyLineWidth((raw * 2).rounded() / 2)
    }

    func handleToolbarClick(_ item: SelectionToolbarItem) {
        switch item {
        case .tool(let tool):
            styleStore.noteUsed(tool)
            scheduleStyleSave()
            session.clickTool(tool)
        case .color(let index):
            guard annotationColors.indices.contains(index) else { return }
            performEdit {
                applyColor(annotationColors[index])
                session.didPickPreset()
            }
        case .font:
            if let rect = toolbarLayout()?.fontButtonRect {
                showFontMenu(from: rect)
            }
        case .mosaicType:
            if let rect = toolbarLayout()?.typeButtonRect {
                showMosaicTypeMenu(from: rect)
            }
        case .customColor:
            if session.isPickerOpen {
                session.setPickerOpen(false)
            } else {
                openPicker()
            }
        case .undo:
            undo()
        case .redo:
            redo()
        case .ocr:
            triggerOCR()
        case .longCapture:
            longCapture()
        case .save:
            save()
        case .confirm:
            confirm()
        }
        needsDisplay = true
    }


    // MARK: - OCR 精度菜单（右键 OCR 按钮）

    /// 在 OCR 按钮处弹精度菜单：精确 / 快速（当前档位打勾）；选完存 UserDefaults，下次仍生效
    func showOCRLevelMenu(from rect: CGRect) {
        let current = OCROptionsStore.load()
        let menu = NSMenu()
        for level in OCROptionsStore.selectableLevels {
            let item = NSMenuItem(title: OCROptionsStore.shortTitle(for: level),
                                  action: #selector(selectOCRLevelFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = OCROptionsStore.string(from: level)
            item.state = level == current ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectOCRLevelFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let level = OCROptionsStore.level(from: raw) else { return }
        OCROptionsStore.save(level)
    }

}
