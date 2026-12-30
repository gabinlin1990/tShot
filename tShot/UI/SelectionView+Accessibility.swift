import Cocoa

// 选区遮罩的无障碍支持（VoiceOver / 键盘辅助技术）：
// 把自绘工具栏（5 个工具 / 右侧按钮 / 属性区颜色圆点·字体·打码类型·大小滑块）与
// 选区、已落标注暴露成 accessibility children。
// 元素清单（纯数据）由 `AccessibilityItems` 每次按当前状态现算；
// `NSAccessibilityElement` 包装对象由视图的无障碍元素缓存按 `item.id` 强引用复用（原地更新字段），
// 保证外部 AX 客户端拿到的元素身份稳定、不会因一次性对象被释放而读属性失败，按下时走和鼠标点击完全相同的处理。
extension SelectionView {
    // MARK: - 当前状态

    /// 遮罩所在屏的缩放（视图点 → 像素）
    var accessibilityScale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// 选区尺寸（像素）
    func selectionPixelSize() -> (width: Int, height: Int) {
        AccessibilityItems.pixelSize(selection.size, scale: accessibilityScale)
    }

    /// 视图本体的标签：有合法选区时报尺寸，否则报「截图选区」/「录制区域选区」
    func accessibilityLabelText() -> String? {
        guard !selection.isNull, SelectionGeometry.isValid(selection) else {
            return isRecordingPicker
                ? L10n.t("录制区域选区", "Recording region selection")
                : AccessibilityLabels.selectionGroup()
        }
        let size = selectionPixelSize()
        return AccessibilityLabels.selectionSize(pixelWidth: size.width, pixelHeight: size.height)
    }

    // MARK: - 元素清单（清单现算；AppKit 元素按 id 缓存复用）

    /// VoiceOver 看到的子元素：已落标注（只读描述）+ 工具栏（工具 / 右侧按钮 / 属性区）
    func accessibilityElementChildren() -> [Any] {
        var items: [AccessibilityItem] = []

        // 已落标注的只读描述（被动跨屏高亮视图自己不接交互，也不暴露）
        if !isPassiveCrossScreen, !selection.isNull, SelectionGeometry.isValid(selection) {
            items += AccessibilityItems.annotationItems(annotations: annotations, scale: accessibilityScale)
        }

        // 工具栏：录制选区模式没有工具栏；选区无效时 toolbarLayout() 为 nil，也就没有元素。
        // 属性区展开与否由 layout 决定（没展开时 colorRects 为空、sliderTrackRect 为 nil）
        if !isRecordingPicker, let layout = toolbarLayout() {
            let style = currentStyle()
            items += AccessibilityItems.toolbarItems(
                layout: layout,
                tools: annotationTools,
                styleKind: styleKind(),
                lineWidth: style.lineWidth,
                canUndo: history.canUndo,
                canRedo: history.canRedo,
                activeTool: session.activeTool,
                selectedColorIndex: annotationColors.firstIndex { $0.isEqual(style.color) },
                isPickerOpen: session.isPickerOpen,
                confirmAction: OutputPreferencesStore.load().confirmAction,
                redactionStyle: currentRedactionStyle(),
                opacity: style.opacity,
                textDecoration: style.textDecoration,
                lineStyle: style.lineStyle,
                isMeasure: currentMeasureState()
            )
        }

        // 色盘（属性区「自定义颜色」打开时）：色相 / 饱和度 / 明度三个可调滑块 + 一排多彩预设色块 + 常用样式胶囊 + 底部常用色色块
        if !isRecordingPicker, let layout = pickerLayout() {
            items += AccessibilityItems.pickerItems(layout: layout,
                                                    hue: picker.hue,
                                                    saturation: picker.saturation,
                                                    value: picker.value)
            items += AccessibilityItems.pickerPresetItems(layout: layout,
                                                          presets: PickerPresetPalette.colors)
            items += AccessibilityItems.pickerStyleComboItems(layout: layout,
                                                             combos: rankedPickerStyleCombos())
            items += AccessibilityItems.pickerRecentItems(layout: layout,
                                                          recentColors: rankedPickerColors())
        }

        var children: [Any] = AccessibilityElementFactory.make(items, in: self) { [weak self] action, invocation in
            self?.performAccessibilityAction(action, invocation: invocation)
        }

        // 原位文字编辑时的 NSTextView 是真实子视图：覆盖 accessibilityChildren 后要把它带回来，
        // 否则正在输入的文字框对 VoiceOver 就「消失」了（用户在打字却读不到也写不进去）
        if let editor = textEditor {
            children.append(editor)
        }
        // 数值精确输入面板同理（面板里是真实的 NSTextField）
        if let editor = numericEditor {
            children.append(editor)
        }
        return children
    }

    // MARK: - 动作

    /// 无障碍动作 → 现有处理（和鼠标点击走同一条路径，不另立逻辑）
    func performAccessibilityAction(_ action: AccessibilityItem.Action, invocation: AccessibilityItem.Invocation) {
        switch action {
        case .toolbar(let item):
            handleToolbarClick(item)
        case .sliderAdjust:
            adjustLineWidth(bySteps: invocation == .increment ? 1 : -1)
        case .pickerAdjust(let channel):
            adjustPickerChannel(channel, bySteps: invocation == .increment ? 1 : -1)
        case .pickerPickRecentColor(let index):
            pickRecentColor(at: index)
        case .pickerPickPresetColor(let index):
            pickPresetColor(at: index)
        case .pickerPickStyleCombo(let index):
            pickStyleCombo(at: index)
        case .preview, .recording, .recordingTrim, .pin, .pinPopover, .pinMove, .pinZoomSlider:
            break   // 不属于选区视图的元素
        }
    }

    /// VoiceOver 调色盘（增 / 减一档）：和拖色轮 / 拖明度条写同一份样式、同样进撤销栈
    func adjustPickerChannel(_ channel: PickerChannel, bySteps steps: Int) {
        let before = currentStyle().color
        picker.step(channel, bySteps: steps)
        performEdit {
            applyPickerColor()
        }
        let after = currentStyle().color
        if !ToolStyleStore.colorsEqual(before, after) {
            styleStore.rememberPreviousColor(before, for: styleKind())
            scheduleStyleSave()
        }
        needsDisplay = true
        if !ToolStyleStore.colorsEqual(before, after) {
            postAccessibilityLayoutChanged()   // 滑块标签里的角度 / 百分比变了
        }
    }

    /// VoiceOver 调滑块（增 / 减一档）：与拖滑块写同一份样式、同样进撤销栈
    func adjustLineWidth(bySteps steps: Int) {
        let kind = styleKind()
        let current = currentStyle().lineWidth
        let next = AccessibilityItems.steppedSliderValue(current: current,
                                                        range: ToolStyleStore.sliderRange(for: kind),
                                                        steps: steps)
        guard next != current else { return }
        performEdit {
            applyLineWidth(next)
        }
        needsDisplay = true
    }
}
