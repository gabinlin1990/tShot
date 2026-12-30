import Cocoa

/// 工具栏布局缓存键：这些输入不变时 `SelectionToolbarLayout.make` 结果不变（一次事件内多处调用只算一次）
struct ToolbarLayoutCacheKey: Equatable {
    let selection: CGRect
    let bounds: CGRect
    let showsAttributes: Bool
    let styleKind: AnnotationTool
    let redactionStyle: RedactionStyle
    let hiddenByDrag: Bool
}

// 工具栏交互、属性/样式同步、色盘、撤销/重做（SelectionView 的样式与历史部分）
extension SelectionView {
    // MARK: - 工具栏布局 / 绘制

    /// 拖框 / 拉伸选区期间不算「定下来」：先不摆工具栏，免得它跟着光标一路飘（x 跟着移动的边、贴边来回翻）；
    /// Shift 多窗口点选期间也先不摆（松手定稿后再出现）。
    var toolbarHiddenByDrag: Bool {
        if isMultiWindowPicking { return true }
        switch drag.mode {
        case .creating, .resizing:
            return true
        default:
            return false
        }
    }

    func toolbarLayout() -> SelectionToolbarLayout? {
        let kind = styleKind()
        let redaction = currentRedactionStyle()
        let key = ToolbarLayoutCacheKey(selection: selection, bounds: bounds,
                                        showsAttributes: session.showsAttributes,
                                        styleKind: kind,
                                        redactionStyle: redaction,
                                        hiddenByDrag: toolbarHiddenByDrag)
        if let cachedKey = toolbarLayoutCacheKey, cachedKey == key {
            return toolbarLayoutCacheValue
        }
        // 松手定下来后再算一次，固定贴在选区下方（放不下才翻到上方）。
        let layout: SelectionToolbarLayout? = key.hiddenByDrag ? nil : SelectionToolbarLayout.make(
            selection: selection,
            bounds: bounds,
            showsAttributes: session.showsAttributes,
            styleKind: kind,
            toolCount: annotationTools.count,
            colorCount: annotationColors.count,
            redactionStyle: redaction
        )
        toolbarLayoutCacheKey = key
        toolbarLayoutCacheValue = layout
        return layout
    }

    // MARK: - 色盘

    /// 色盘底部要显示的常用色（由使用习惯历史里所有样式组合按颜色聚合得出；最多 6 个）
    func rankedPickerColors(now: Date = Date(),
                            preferences: UsageRankingPreferences = UsageRankingPreferencesStore.load()) -> [NSColor] {
        UsageHistoryStore.load().rankedColors(now: now, preferences: preferences)
    }

    /// 色盘里要显示的本工具常用样式胶囊（颜色 + 大小；最多 3 个）
    func rankedPickerStyleCombos(now: Date = Date(),
                                 preferences: UsageRankingPreferences = UsageRankingPreferencesStore.load()) -> [PickerComboSwatch] {
        UsageHistoryStore.load()
            .rankedStyleCombos(for: styleKind(), now: now, preferences: preferences)
            .map(PickerComboSwatch.init(key:))
    }

    func pickerLayout() -> SelectionPickerLayout? {
        guard session.isPickerOpen, let toolbar = toolbarLayout() else { return nil }
        return SelectionPickerLayout.make(toolbarFrame: toolbar.frame, bounds: bounds,
                                          recentCount: rankedPickerColors().count,
                                          comboCount: rankedPickerStyleCombos().count,
                                          presetCount: PickerPresetPalette.count)
    }

    func openPicker() {
        // 从当前颜色（选中标注 / 当前工具自己的颜色）反推 HSV 作为起始位置
        if let rgb = currentStyle().color.usingColorSpace(.sRGB) {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            picker.set(hue: h, saturation: s, value: v)
        }
        session.setPickerOpen(true)
        needsDisplay = true
    }

    func pickColorFromWheel(_ point: CGPoint, layout: SelectionPickerLayout) {
        picker.dragWheel(to: point, center: layout.wheelCenter, radius: layout.wheelRadius)
        applyPickerColor()
    }

    func pickValue(_ point: CGPoint, layout: SelectionPickerLayout) {
        picker.dragValueBar(to: point, in: layout.valueRect)
        applyPickerColor()
    }

    func applyPickerColor() {
        let rgb = picker.rgb
        let color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        // 拖动中间帧不记「上一色」，松手（或无障碍步进结束）再记
        applyColor(color, recordPreviousColor: false)
    }

    // MARK: - 属性 / 选中

    /// 当前属性归属哪种工具：选中标注的类型优先，其次当前激活的工具，都没有就回退到「上次用的工具」
    /// （属性区已经展开但既无工具也无选中时，仍然显示并编辑上次那套属性）
    func styleKind() -> AnnotationTool {
        let selectedKind = selectedAnnotationIndices.first.map { ToolStyleStore.kind(of: annotations[$0].shape) }
        return styleStore.styleKind(selectedKind: selectedKind, activeTool: session.activeTool)
    }

    func style(for tool: AnnotationTool) -> ToolStyle {
        styleStore.style(for: tool)
    }

    /// 当前选中的打码样式：选中打码标注时以它的样式为准，否则用打码工具记住的样式
    func currentRedactionStyle() -> RedactionStyle {
        for index in selectedAnnotationIndices {
            if case .redaction(_, let style) = annotations[index].shape {
                return style
            }
        }
        return styleStore.redactionStyle
    }

    /// 工具栏属性区当前展示的样式
    func currentStyle() -> ToolStyle {
        styleStore.style(for: styleKind())
    }

    /// 改颜色：选中标注时改所有选中的（并记为该类型的当前属性），否则改当前工具的默认
    /// - Parameter recordPreviousColor: 是否把旧色记成「上一色」（点当前色可换回）；色盘拖动中间帧传 false
    func applyColor(_ color: NSColor, recordPreviousColor: Bool = true) {
        let kind = styleKind()
        for index in selectedAnnotationIndices {
            annotations[index].color = color
        }
        styleStore.setColor(color, for: kind, recordingPrevious: recordPreviousColor)
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 点色盘里的常用色色块：套用该颜色并收起色盘（与点预设色一致，进撤销栈）
    func pickRecentColor(at index: Int) {
        let colors = rankedPickerColors()
        guard colors.indices.contains(index) else { return }
        let color = colors[index]
        performEdit {
            applyColor(color)
            session.didPickPreset()
        }
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 点色盘里的多彩预设色块：套用该颜色并收起色盘（进撤销栈；`applyColor` 记下「上一色」，
    /// 与常用色色块 / 工具栏色点走同一条规则，新标注落成时照常计入使用历史）
    func pickPresetColor(at index: Int) {
        guard let color = PickerPresetPalette.color(at: index) else { return }
        performEdit {
            applyColor(color)
            session.didPickPreset()
        }
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 点色盘里的常用样式胶囊：同时套用颜色 + 大小并收起色盘（进撤销栈）
    func pickStyleCombo(at index: Int) {
        let combos = rankedPickerStyleCombos()
        guard combos.indices.contains(index) else { return }
        let combo = combos[index]
        performEdit {
            applyLineWidth(combo.size)
            applyColor(combo.color)
            session.didPickPreset()
        }
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 色盘拖完松手：记下「上一色」（拖动开始前那色），立刻落盘
    /// （颜色 / 样式使用次数统一在新标注落成时记，调色盘本身不算一次使用）
    func finishPickerDrag() {
        let kind = styleKind()
        let color = currentStyle().color
        if let start = pickerDragStartColor, !ToolStyleStore.colorsEqual(start, color) {
            styleStore.rememberPreviousColor(start, for: kind)
        }
        pickerDragStartColor = nil
        scheduleStyleSave()
    }

    /// 新标注落成时记一次样式使用（工具 + 颜色 + 大小组合）
    func recordStyleUsage(_ annotation: Annotation) {
        let tool = ToolStyleStore.kind(of: annotation.shape)
        UsageHistoryStore.recordStyleUse(tool: tool, color: annotation.color,
                                         lineWidth: annotation.lineWidth)
    }

    /// 改整体不透明度（0.2–1）：选中标注时改所有选中的非打码标注，否则改当前工具默认
    func applyOpacity(_ opacity: CGFloat) {
        let kind = styleKind()
        let clamped = styleStore.setOpacity(opacity, for: kind)
        for index in selectedAnnotationIndices {
            if case .redaction = annotations[index].shape { continue }
            annotations[index].opacity = clamped
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 改文本装饰（背景 / 边框 / 阴影）：选中文本标注时改所有选中的文本，否则改文本工具默认
    func applyTextDecoration(_ decoration: TextDecoration) {
        performEdit {
            for index in selectedAnnotationIndices {
                if case .text = annotations[index].shape {
                    annotations[index].textDecoration = decoration
                }
            }
            styleStore.setTextDecoration(decoration)
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 改箭头 / 直线线型（实线 / 虚线 / 点线）：选中箭头或直线时改它们，否则改当前工具默认
    func applyLineDash(_ dash: LineDashStyle) {
        let kind = styleKind()
        performEdit {
            for index in selectedAnnotationIndices {
                switch annotations[index].shape {
                case .arrow, .line:
                    annotations[index].lineStyle.dash = dash
                default:
                    break
                }
            }
            styleStore.setLineDash(dash, for: kind)
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 「标尺」开关当前状态（开关绘制 / 点击切换用）：
    /// 选中的标注里有直线就跟着选中项走（多选取第一个选中的直线），否则跟直线工具的默认模式走
    func currentMeasureState() -> Bool {
        for index in selectedAnnotationIndices {
            if case .line = annotations[index].shape { return annotations[index].isMeasure }
        }
        return styleStore.style(for: .line).isMeasure
    }

    /// 切换「标尺」开关：把选中的全部直线统一改成 `on`（几何不变、不重画；一步撤销），
    /// 同时把直线工具的默认模式改成 `on` 并持久化（下次用直线工具拖出来就是测量线）
    func applyMeasureToggle(_ on: Bool) {
        performEdit {
            for index in selectedAnnotationIndices {
                guard case .line = annotations[index].shape else { continue }
                annotations[index].isMeasure = on
                // 切回普通直线就别把标签位置留在文档里（再切回测量时回到默认位置）
                if !on { annotations[index].measureLabel = nil }
            }
            styleStore.setMeasure(on, for: .line)
        }
        scheduleStyleSave()
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 改箭头端数（单向 / 双向）：选中箭头时改它，否则改箭头工具默认
    func applyArrowHead(_ arrowHead: ArrowHeadStyle) {
        let kind = styleKind()
        performEdit {
            for index in selectedAnnotationIndices {
                if case .arrow = annotations[index].shape {
                    annotations[index].lineStyle.arrowHead = arrowHead
                }
            }
            styleStore.setArrowHead(arrowHead, for: kind)
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 改线宽 / 字号 / 打码大小（格子或模糊半径）：对所有选中标注生效（各自夹在自己工具类型的范围）
    func applyLineWidth(_ width: CGFloat) {
        let kind = styleKind()
        let clamped = styleStore.setLineWidth(width, for: kind)
        for index in selectedAnnotationIndices {
            let annotationKind = ToolStyleStore.kind(of: annotations[index].shape)
            let range = ToolStyleStore.sliderRange(for: annotationKind)
            annotations[index].lineWidth = min(max(clamped, range.lowerBound), range.upperBound)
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

    /// 让该类型自己的属性跟随选中的标注（切回另一种类型时还是它自己的属性；多选取第一个选中）
    func syncStyleFromSelectedAnnotation() {
        guard let index = selectedAnnotationIndices.first else { return }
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
        UsageHistoryStore.clearPersistence()
        needsDisplay = true
    }

    // MARK: - 撤销 / 重做（PS 式历史）

    func currentHistoryState() -> AnnotationDocument {
        AnnotationDocument(selection: selection, annotations: annotations,
                           outputTransform: outputTransform, watermark: watermark)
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
        outputTransform = state.outputTransform
        // 水印是文档内容的一部分：撤销 / 重做会跟着恢复（面板开着时同步刷新它的控件）
        watermark = state.watermark
        watermarkPanel?.refresh(with: state.watermark)
        // 唯一例外：选中的标注被撤没了 → 从选中集合移除（按稳定 id 判断，不受数组顺序影响）
        session.retainSelection(in: Set(annotations.map(\.id)))
        drag.draftAnnotation = nil
        drag.annotationDragBase = nil
        drag.mode = .none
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
            // 点的就是当前色且记着上一色 → 换回上一色（在两种颜色间快速切换），否则用点的颜色
            let next = styleStore.colorAfterTapping(annotationColors[index], for: styleKind())
            performEdit {
                applyColor(next)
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
        case .opacity:
            if let rect = toolbarLayout()?.opacityButtonRect {
                showOpacityMenu(from: rect)
            }
        case .textBackground:
            var decoration = currentStyle().textDecoration
            decoration.background.toggle()
            applyTextDecoration(decoration)
        case .textBorder:
            var decoration = currentStyle().textDecoration
            decoration.border.toggle()
            applyTextDecoration(decoration)
        case .textShadow:
            var decoration = currentStyle().textDecoration
            decoration.shadow.toggle()
            applyTextDecoration(decoration)
        case .lineDash:
            if let rect = toolbarLayout()?.lineDashButtonRect {
                showLineDashMenu(from: rect)
            }
        case .arrowHead:
            let next: ArrowHeadStyle = currentStyle().lineStyle.arrowHead == .double ? .single : .double
            applyArrowHead(next)
        case .measureToggle:
            // 一步撤销（只改了工具默认模式时历史栈自己会忽略）+ 立即可见，所以直接切换
            applyMeasureToggle(!currentMeasureState())
        case .customColor:
            if session.isPickerOpen {
                session.setPickerOpen(false)
            } else {
                openPicker()
            }
        case .watermark:
            toggleWatermarkPanel()
        case .undo:
            undo()
        case .redo:
            redo()
        case .pin:
            pinToScreen()
        case .ocr:
            triggerOCR()
        case .liveText:
            triggerLiveText()
        case .longCapture:
            longCapture()
        case .save:
            save()
        case .confirm:
            confirm()
        }
        needsDisplay = true
        // 工具 / 属性区展开 / 颜色选中态 / 撤销重做可用状态可能都变了：让 VoiceOver 重新读一遍
        postAccessibilityLayoutChanged()
    }
}
