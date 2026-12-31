import Cocoa
import CoreGraphics

private let tb = TestBed("AccessibilityItemsTests.swift")

// 无障碍元素的数据模型单测：
// 标签中英切换 / 元素清单随状态变化 / 可用状态（灰掉）/ 滑块步进 / frame（视图 → 屏幕）换算。
// AppKit 侧只做「把 AccessibilityItem 包成 NSAccessibilityElement」这一层薄封装（见 UI/AccessibilitySupport.swift）。

private func aItem(_ items: [AccessibilityItem], id: String) -> AccessibilityItem? {
    items.first { $0.id == id }
}

func runAccessibilityItemsTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 语言切换用同一份偏好（结束恢复原值）
    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let selection = CGRect(x: 200, y: 300, width: 400, height: 250)
    let tools: [AnnotationTool] = [.rectangle, .arrow, .brush, .text, .mosaic]

    // MARK: 1) 选区视图的标签（中 / 英）

    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.selectionGroup(), "截图选区", "中文：选区组标签")
    tb.expectEqual(AccessibilityLabels.selectionSize(pixelWidth: 800, pixelHeight: 500), "选区 800 × 500 像素",
                 "中文：选区尺寸标签")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "↩ 确认", "中文：选区帮助提示提到 ↩ 确认")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "ESC 取消", "中文：选区帮助提示提到 ESC 取消")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "? 查看快捷键", "中文：选区帮助提示提到 ? 速查")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "O 识别文字", "中文：选区帮助提示提到 O 识别文字")
    tb.expectEqual(AccessibilityLabels.toolSelected(.rectangle), "已切换到方框工具", "中文：切工具播报")
    tb.expectEqual(AccessibilityLabels.colorCopied("#FF0000"), "已复制颜色 #FF0000", "中文：取色播报")
    tb.expectEqual(AccessibilityLabels.ocrStarted(), "正在识别选区文字", "中文：OCR 开始播报")
    tb.expectEqual(AccessibilityLabels.ocrFinished(), "文字识别完成", "中文：OCR 完成播报")
    tb.expectEqual(AccessibilityLabels.ocrFailed("没有识别到文字"), "文字识别失败：没有识别到文字", "中文：OCR 失败播报")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.recordingPickerOnly),
                 "录制选区时仅支持确认、取消和方向键", "中文：录制选区屏蔽提示")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.noValidSelection), "请先拖出有效选区", "中文：无选区提示")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.nothingToUndo), "没有可撤销的操作", "中文：无撤销提示")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.nothingToRedo), "没有可重做的操作", "中文：无重做提示")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.noColorUnderCursor), "光标下没有可取的颜色", "中文：无颜色提示")
    tb.expectEqual(AccessibilityLabels.shortcutHelpOpened(), "快捷键速查已打开，按 ESC 关闭", "中文：速查打开播报")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.selectionGroup(), "Screenshot selection", "英文：选区组标签")
    tb.expectEqual(AccessibilityLabels.selectionSize(pixelWidth: 800, pixelHeight: 500),
                 "Selection 800 × 500 pixels", "英文：选区尺寸标签")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "↩ confirms", "英文：选区帮助提示")
    tb.expectContains(AccessibilityLabels.selectionHelp(), "? shows shortcuts", "英文：选区帮助提示提到 ? 速查")
    tb.expectEqual(AccessibilityLabels.toolSelected(.rectangle), "Rectangle tool selected", "英文：切工具播报")
    tb.expectEqual(AccessibilityLabels.colorCopied("#FF0000"), "Copied color #FF0000", "英文：取色播报")
    tb.expectEqual(AccessibilityLabels.ocrStarted(), "Recognizing text in the selection", "英文：OCR 开始播报")
    tb.expectEqual(AccessibilityLabels.ocrFinished(), "Text recognition complete", "英文：OCR 完成播报")
    tb.expectEqual(AccessibilityLabels.ocrFailed("No text recognized"), "Text recognition failed: No text recognized",
                 "英文：OCR 失败播报")
    tb.expectEqual(AccessibilityLabels.shortcutBlockReason(.noValidSelection), "Drag a valid selection first",
                 "英文：无选区提示")
    tb.expectEqual(AccessibilityLabels.shortcutHelpOpened(), "Keyboard shortcuts opened, press ESC to close",
                 "英文：速查打开播报（关闭键来自唯一事实源）")
    for reason in [SelectionShortcuts.BlockReason.recordingPickerOnly, .noValidSelection,
                   .nothingToUndo, .nothingToRedo, .noColorUnderCursor] {
        let english = AccessibilityLabels.shortcutBlockReason(reason)
        let leaked = english.unicodeScalars.contains { (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
        tb.expect(!leaked, "英文：不可用提示无中文残留（\(english)）")
    }

    // MARK: 2) 工具栏元素清单：属性区没展开时只有工具 + 右侧按钮

    L10n.language = .simplifiedChinese
    let collapsed = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                                showsAttributes: false, styleKind: .rectangle,
                                                toolCount: tools.count, colorCount: 5)
    tb.expect(collapsed != nil, "选区合法 → 工具栏布局存在")
    guard let collapsed else { return tb.failures }

    let collapsedItems = AccessibilityItems.toolbarItems(
        layout: collapsed, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: nil, selectedColorIndex: nil, isPickerOpen: false)

    tb.expectEqual(collapsedItems.count, 14, "属性区收起：5 个工具 + 9 个右侧按钮 = 14 个元素")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.watermark")?.label, "水印", "中文：水印按钮标签")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.watermark")?.frame, collapsed.watermarkRect,
                 "水印按钮 frame = 布局里的水印矩形")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.watermark")?.isEnabled, true, "水印按钮始终可用")
    tb.expect(aItem(collapsedItems, id: "toolbar.slider") == nil, "属性区收起时没有滑块元素")
    tb.expect(aItem(collapsedItems, id: "toolbar.color.0") == nil, "属性区收起时没有颜色圆点元素")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.tool.0")?.label, "方框 (1)", "中文：第一个工具标签 = 方框 (1)")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.tool.0")?.help, "拖拽绘制矩形标注", "中文：工具元素带本地化工具说明")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.tool.4")?.label, "马赛克 (6)", "中文：第五个工具标签 = 马赛克 (6)")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.confirm")?.label, "确认并复制到剪贴板 (↩)",
                 "中文：确认按钮标签跟随确认动作（复制）")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.save")?.label, "保存为文件 (U)", "中文：保存按钮标签单键 U")

    // 确认按钮标签跟随确认动作设置
    let saveConfirmItems = AccessibilityItems.toolbarItems(
        layout: collapsed, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: nil, selectedColorIndex: nil, isPickerOpen: false,
        confirmAction: .save)
    tb.expectEqual(aItem(saveConfirmItems, id: "toolbar.confirm")?.label, "确认并保存到文件… (↩)",
                 "中文：确认动作 = 保存时标签跟着变")
    let pinConfirmItems = AccessibilityItems.toolbarItems(
        layout: collapsed, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: nil, selectedColorIndex: nil, isPickerOpen: false,
        confirmAction: .pin)
    tb.expectEqual(aItem(pinConfirmItems, id: "toolbar.confirm")?.label, "确认并贴到屏幕上 (↩)",
                 "中文：确认动作 = 贴图时标签跟着变")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.tool.0")?.frame, collapsed.toolRects[0],
                 "工具元素 frame = 布局里的工具矩形")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.confirm")?.frame, collapsed.confirmRect,
                 "确认按钮 frame = 布局里的确认矩形")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.tool.0")?.role, .button, "工具元素 role = button")

    // MARK: 3) 不可用状态：撤销 / 重做灰掉

    tb.expectEqual(aItem(collapsedItems, id: "toolbar.undo")?.isEnabled, false, "没得撤销 → 撤销元素 disabled")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.redo")?.isEnabled, false, "没得重做 → 重做元素 disabled")
    tb.expectEqual(aItem(collapsedItems, id: "toolbar.pin")?.isEnabled, true, "贴图按钮始终可用")

    let undoable = AccessibilityItems.toolbarItems(
        layout: collapsed, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: true, canRedo: true, activeTool: nil, selectedColorIndex: nil, isPickerOpen: false)
    tb.expectEqual(aItem(undoable, id: "toolbar.undo")?.isEnabled, true, "有得撤销 → 撤销元素可用")
    tb.expectEqual(aItem(undoable, id: "toolbar.redo")?.isEnabled, true, "有得重做 → 重做元素可用")

    // MARK: 4) 属性区展开（方框工具）：5 个颜色圆点 + 自定义颜色 + 滑块

    let expanded = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                               showsAttributes: true, styleKind: .rectangle,
                                               toolCount: tools.count, colorCount: 5)
    tb.expect(expanded != nil, "属性区展开 → 布局存在")
    guard let expanded else { return tb.failures }
    tb.expect(expanded.sliderTrackRect != nil, "属性区展开 → 有滑块轨道")

    let expandedItems = AccessibilityItems.toolbarItems(
        layout: expanded, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: .rectangle, selectedColorIndex: 2, isPickerOpen: false)

    tb.expectEqual(expandedItems.count, 14 + 5 + 1 + 1 + 1,
                   "展开：14 + 5 个颜色 + 自定义颜色 + 不透明度 + 滑块 = 22 个元素")
    let colorItems = expandedItems.filter { $0.id.hasPrefix("toolbar.color.") }
    tb.expectEqual(colorItems.count, 5, "5 个预设颜色圆点")
    tb.expectEqual(colorItems.map(\.label), ["颜色：红", "颜色：黄", "颜色：绿", "颜色：蓝", "颜色：白"],
                 "中文：颜色圆点标签按顺序")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.color.2")?.frame, expanded.colorRects[2],
                 "颜色圆点 frame = 布局里的圆点矩形")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.customColor")?.label, "自定义颜色（色盘）", "中文：自定义颜色标签")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.customColor")?.frame, expanded.customColorRect,
                 "自定义颜色 frame = 布局里的色盘按钮矩形")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.opacity")?.label, "不透明度", "中文：不透明度按钮标签")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.opacity")?.value, "100%", "匿名/默认不透明度 100%")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.opacity")?.frame, expanded.opacityButtonRect,
                 "不透明度 frame = 布局里的按钮矩形")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.opacity")?.action, .toolbar(.opacity), "不透明度按钮带点击动作")

    // 选中态：激活的工具是「方框」，选中的颜色是第 3 个（下标 2）
    tb.expectEqual(aItem(expandedItems, id: "toolbar.tool.0")?.value, "已选中", "激活的工具带「已选中」值")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.tool.1")?.value, nil, "未激活的工具没有选中值")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.color.2")?.value, "已选中", "当前颜色带「已选中」值")
    tb.expectEqual(aItem(expandedItems, id: "toolbar.color.0")?.value, nil, "其它颜色没有选中值")

    // 滑块：role = slider，标签用 sliderTip，value 是格式化后的数值，frame 用加宽的命中区
    let slider = aItem(expandedItems, id: "toolbar.slider")
    tb.expectEqual(slider?.role, .slider, "滑块元素 role = slider")
    tb.expectEqual(slider?.label, "线宽：4（拖动调整）", "中文：滑块标签用 sliderTip（线宽）")
    tb.expectEqual(slider?.value, "4", "滑块 value = 当前线宽")
    tb.expectEqual(slider?.frame, expanded.sliderHitRect(), "滑块 frame = 加宽后的命中区")
    tb.expectEqual(slider?.action, .sliderAdjust, "滑块元素带调节动作")

    // 文本工具：多一个字体按钮；滑块文案换成字号
    let textLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                                 showsAttributes: true, styleKind: .text,
                                                 toolCount: tools.count, colorCount: 5)
    tb.expect(textLayout?.fontButtonRect != nil, "文本工具：布局里有字体按钮")
    guard let textLayout else { return tb.failures }
    let textItems = AccessibilityItems.toolbarItems(
        layout: textLayout, tools: tools, styleKind: .text, lineWidth: 24,
        canUndo: false, canRedo: false, activeTool: .text, selectedColorIndex: nil, isPickerOpen: true,
        opacity: 0.5, textDecoration: TextDecoration(background: true, border: false, shadow: true))
    tb.expectEqual(aItem(textItems, id: "toolbar.font")?.label, "字体（点击选择系统字体）", "中文：字体按钮标签")
    tb.expectEqual(aItem(textItems, id: "toolbar.font")?.frame, textLayout.fontButtonRect, "字体按钮 frame 来自布局")
    tb.expectEqual(aItem(textItems, id: "toolbar.opacity")?.value, "50%", "文本不透明度值带百分比")
    tb.expectEqual(aItem(textItems, id: "toolbar.textBackground")?.label, "文本背景", "中文：文本背景标签")
    tb.expectEqual(aItem(textItems, id: "toolbar.textBackground")?.value, "已选中", "背景开着 → 已选中")
    tb.expectEqual(aItem(textItems, id: "toolbar.textBackground")?.frame, textLayout.textBackgroundRect,
                 "文本背景 frame 来自布局")
    tb.expectEqual(aItem(textItems, id: "toolbar.textBorder")?.value, nil, "边框关着 → 没有选中值")
    tb.expectEqual(aItem(textItems, id: "toolbar.textShadow")?.value, "已选中", "阴影开着 → 已选中")
    tb.expectEqual(aItem(textItems, id: "toolbar.textShadow")?.action, .toolbar(.textShadow), "阴影按钮带点击动作")
    tb.expectEqual(aItem(textItems, id: "toolbar.slider")?.label, "字号：24（拖动调整）", "中文：文本滑块标签 = 字号")
    tb.expectEqual(aItem(textItems, id: "toolbar.customColor")?.value, "已选中", "色盘打开时自定义颜色带选中值")

    // 打码工具：默认马赛克没有颜色圆点，多一个「打码类型」按钮
    let mosaicLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                                    showsAttributes: true, styleKind: .mosaic,
                                                    toolCount: tools.count, colorCount: 5)
    guard let mosaicLayout else {
        tb.expect(false, "打码工具布局应存在")
        return tb.failures
    }
    let mosaicItems = AccessibilityItems.toolbarItems(
        layout: mosaicLayout, tools: tools, styleKind: .mosaic, lineWidth: 12,
        canUndo: false, canRedo: false, activeTool: .mosaic, selectedColorIndex: nil, isPickerOpen: false)
    tb.expect(mosaicItems.filter { $0.id.hasPrefix("toolbar.color.") }.isEmpty, "马赛克样式：不暴露颜色圆点")
    tb.expect(aItem(mosaicItems, id: "toolbar.opacity") == nil, "打码不暴露不透明度按钮")
    tb.expectEqual(aItem(mosaicItems, id: "toolbar.mosaicType")?.label, "打码类型", "中文：打码类型按钮标签")
    tb.expectEqual(aItem(mosaicItems, id: "toolbar.mosaicType")?.value, "马赛克", "中文：类型按钮值 = 当前样式")
    tb.expectEqual(aItem(mosaicItems, id: "toolbar.slider")?.label, "马赛克格子大小：12（拖动调整）",
                 "中文：马赛克滑块标签 = 格子大小")

    // 高斯模糊：同样没有颜色圆点，滑块文案换成模糊半径
    let blurLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                                  showsAttributes: true, styleKind: .mosaic,
                                                  toolCount: tools.count, colorCount: 5,
                                                  redactionStyle: .gaussianBlur)
    guard let blurLayout else {
        tb.expect(false, "高斯模糊布局应存在")
        return tb.failures
    }
    let blurItems = AccessibilityItems.toolbarItems(
        layout: blurLayout, tools: tools, styleKind: .mosaic, lineWidth: 12,
        canUndo: false, canRedo: false, activeTool: .mosaic, selectedColorIndex: nil, isPickerOpen: false,
        redactionStyle: .gaussianBlur)
    tb.expect(blurItems.filter { $0.id.hasPrefix("toolbar.color.") }.isEmpty, "高斯模糊：不暴露颜色圆点")
    tb.expectEqual(aItem(blurItems, id: "toolbar.mosaicType")?.value, "高斯模糊", "中文：类型按钮值 = 高斯模糊")
    tb.expectEqual(aItem(blurItems, id: "toolbar.slider")?.label, "模糊半径：12（拖动调整）",
                 "中文：高斯模糊滑块标签 = 模糊半径")

    // 纯色色块：显示颜色圆点、不显示大小滑块，类型按钮值为「纯色色块」
    let solidLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds,
                                                   showsAttributes: true, styleKind: .mosaic,
                                                   toolCount: tools.count, colorCount: 5,
                                                   redactionStyle: .solidFill)
    guard let solidLayout else {
        tb.expect(false, "纯色色块布局应存在")
        return tb.failures
    }
    let solidItems = AccessibilityItems.toolbarItems(
        layout: solidLayout, tools: tools, styleKind: .mosaic, lineWidth: 12,
        canUndo: false, canRedo: false, activeTool: .mosaic, selectedColorIndex: nil, isPickerOpen: false,
        redactionStyle: .solidFill)
    tb.expectEqual(solidItems.filter { $0.id.hasPrefix("toolbar.color.") }.count, 5, "纯色色块：暴露 5 个颜色圆点")
    tb.expectEqual(aItem(solidItems, id: "toolbar.mosaicType")?.value, "纯色色块", "中文：类型按钮值 = 纯色色块")
    tb.expect(aItem(solidItems, id: "toolbar.slider") == nil, "纯色色块：不暴露大小滑块")

    // 箭头：线型 / 箭头方向按钮（值显示当前选项）
    let arrowLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                  styleKind: .arrow, toolCount: tools.count, colorCount: 5)
    guard let arrowLayout else { tb.expect(false, "箭头布局应存在"); return tb.failures }
    let arrowItems = AccessibilityItems.toolbarItems(
        layout: arrowLayout, tools: tools, styleKind: .arrow, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: .arrow, selectedColorIndex: nil, isPickerOpen: false,
        lineStyle: LineStyle(dash: .dashed, arrowHead: .double))
    tb.expectEqual(aItem(arrowItems, id: "toolbar.lineDash")?.label, "线型", "中文：线型按钮标签")
    tb.expectEqual(aItem(arrowItems, id: "toolbar.lineDash")?.value, "虚线", "线型值 = 虚线")
    tb.expectEqual(aItem(arrowItems, id: "toolbar.lineDash")?.frame, arrowLayout.lineDashButtonRect,
                   "线型按钮 frame 来自布局")
    tb.expectEqual(aItem(arrowItems, id: "toolbar.arrowHead")?.label, "箭头方向", "中文：箭头方向按钮标签")
    tb.expectEqual(aItem(arrowItems, id: "toolbar.arrowHead")?.value, "双向", "箭头方向值 = 双向")
    tb.expectEqual(aItem(arrowItems, id: "toolbar.arrowHead")?.action, .toolbar(.arrowHead),
                   "箭头方向按钮带点击动作")

    // 直线：标尺开关（VoiceOver 能读到固定标题「标尺」，开启时值为「已选中」）
    let lineLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                 styleKind: .line, toolCount: tools.count, colorCount: 5)
    guard let lineLayout else { tb.expect(false, "直线布局应存在"); return tb.failures }
    let measureOffItems = AccessibilityItems.toolbarItems(
        layout: lineLayout, tools: tools, styleKind: .line, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: .line, selectedColorIndex: nil, isPickerOpen: false)
    tb.expectEqual(aItem(measureOffItems, id: "toolbar.measureToggle")?.label, "标尺", "中文：标尺开关标签")
    tb.expectEqual(aItem(measureOffItems, id: "toolbar.measureToggle")?.frame, lineLayout.measureButtonRect,
                   "标尺开关 frame 来自布局")
    tb.expectEqual(aItem(measureOffItems, id: "toolbar.measureToggle")?.action, .toolbar(.measureToggle),
                   "标尺开关带点击动作")
    tb.expect(aItem(measureOffItems, id: "toolbar.measureToggle")?.value == nil, "标尺关闭时无选中值")
    let measureOnItems = AccessibilityItems.toolbarItems(
        layout: lineLayout, tools: tools, styleKind: .line, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: .line, selectedColorIndex: nil, isPickerOpen: false,
        isMeasure: true)
    tb.expectEqual(aItem(measureOnItems, id: "toolbar.measureToggle")?.value, "已选中", "标尺开启时值为已选中")

    // 元素 id 不重复（VoiceOver 靠它区分元素）
    let ids = expandedItems.map(\.id)
    tb.expectEqual(Set(ids).count, ids.count, "同一份元素清单里 id 不重复")

    // 英文标签
    L10n.language = .english
    let englishItems = AccessibilityItems.toolbarItems(
        layout: expanded, tools: tools, styleKind: .rectangle, lineWidth: 4,
        canUndo: false, canRedo: false, activeTool: .rectangle, selectedColorIndex: nil, isPickerOpen: false)
    tb.expectEqual(aItem(englishItems, id: "toolbar.tool.0")?.label, "Rectangle (1)", "英文：方框 → Rectangle (1)")
    tb.expectEqual(aItem(englishItems, id: "toolbar.tool.0")?.help, "Drag to draw a rectangle", "英文：工具元素带英文说明")
    tb.expectEqual(aItem(englishItems, id: "toolbar.confirm")?.label, "Confirm & Copy to Clipboard (↩)",
                 "英文：确认按钮标签跟随确认动作")
    tb.expectEqual(aItem(englishItems, id: "toolbar.tool.4")?.label, "Mosaic (6)", "英文：马赛克 → Mosaic (6)")
    tb.expectEqual(aItem(englishItems, id: "toolbar.color.3")?.label, "Color: Blue", "英文：颜色圆点标签")
    tb.expectEqual(aItem(englishItems, id: "toolbar.undo")?.label, "Undo (⌘Z)", "英文：撤销标签")
    tb.expectEqual(aItem(englishItems, id: "toolbar.slider")?.label, "Line width: 4 (drag)", "英文：滑块标签")
    tb.expectEqual(aItem(englishItems, id: "toolbar.opacity")?.label, "Opacity", "英文：不透明度标签")
    tb.expectEqual(aItem(englishItems, id: "toolbar.tool.0")?.value, "selected", "英文：选中值 = selected")
    tb.expectEqual(AccessibilityLabels.previewButton(.finish), "Done", "英文：长截图完成按钮")
    tb.expectEqual(AccessibilityLabels.previewButton(.cancel), "Cancel", "英文：长截图取消按钮")

    // MARK: 5) 长截图预览面板：文本 + 四个按钮（canFinish 控制可用状态）

    L10n.language = .simplifiedChinese
    let previewBounds = CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize)
    let previewRects = LongCapturePreviewLayout.rects(in: previewBounds)

    let waiting = AccessibilityItems.previewItems(bounds: previewBounds, canFinish: false,
                                                  statusText: "等待画面…", warningText: nil, direction: nil)
    tb.expectEqual(waiting.count, 7, "没警告时：标题 + 方向 + 状态 + 4 个按钮 = 7 个元素")
    tb.expectEqual(aItem(waiting, id: "preview.status")?.label, "等待画面…", "状态文本作为 staticText 暴露")
    tb.expectEqual(aItem(waiting, id: "preview.status")?.role, .staticText, "状态元素 role = staticText")
    tb.expectEqual(aItem(waiting, id: "preview.direction")?.label, "滚动方向：检测中…", "中文：方向检测中")
    tb.expectEqual(aItem(waiting, id: "preview.finish")?.isEnabled, false, "还没拼出图 → 完成 disabled")
    tb.expectEqual(aItem(waiting, id: "preview.pin")?.isEnabled, false, "还没拼出图 → 贴图 disabled")
    tb.expectEqual(aItem(waiting, id: "preview.save")?.isEnabled, false, "还没拼出图 → 保存 disabled")
    tb.expectEqual(aItem(waiting, id: "preview.cancel")?.isEnabled, true, "取消始终可用")
    tb.expect(aItem(waiting, id: "preview.warning") == nil, "没有警告时不暴露警告元素")
    tb.expectEqual(aItem(waiting, id: "preview.finish")?.frame, previewRects.finishButton, "完成按钮 frame 来自布局")
    tb.expectEqual(aItem(waiting, id: "preview.cancel")?.frame, previewRects.cancelButton, "取消按钮 frame 来自布局")
    tb.expectEqual(aItem(waiting, id: "preview.finish")?.action, .preview(.finish), "完成按钮带 .preview(.finish) 动作")

    let stitched = AccessibilityItems.previewItems(bounds: previewBounds, canFinish: true,
                                                   statusText: "已拼接 900 × 1680 px",
                                                   warningText: "滚动太快，已跳过一帧", direction: .down)
    tb.expectEqual(stitched.count, 8, "有警告时多一个 warning 元素 = 8 个")
    tb.expectEqual(aItem(stitched, id: "preview.warning")?.label, "滚动太快，已跳过一帧", "警告文本作为 staticText 暴露")
    tb.expectEqual(aItem(stitched, id: "preview.direction")?.label, "滚动方向：↓ 向下", "中文：方向向下")
    tb.expectEqual(aItem(stitched, id: "preview.finish")?.isEnabled, true, "拼出图后 → 完成可用")
    tb.expectEqual(aItem(stitched, id: "preview.pin")?.isEnabled, true, "拼出图后 → 贴图可用")
    tb.expectEqual(aItem(stitched, id: "preview.save")?.isEnabled, true, "拼出图后 → 保存可用")
    tb.expectEqual(AccessibilityLabels.previewTitle(), "长截图", "中文：预览面板标题")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.previewDirection(.down), "Direction: ↓ Down", "英文：方向向下")
    tb.expectEqual(AccessibilityLabels.previewDirection(nil), "Direction: detecting…", "英文：方向检测中")
    tb.expectEqual(AccessibilityLabels.previewTitle(), "Long Screenshot", "英文：预览面板标题")
    tb.expectEqual(AccessibilityLabels.previewButton(.save), "Save…", "英文：保存按钮")
    tb.expectEqual(AccessibilityLabels.previewButton(.pin), "Pin", "英文：贴图按钮")

    // MARK: 6) 录制控制条：就绪态 8 个按钮，标签含当前值

    L10n.language = .simplifiedChinese
    var options = RecordingOptions()
    options.frameRate = 15
    options.countdownSeconds = 3
    options.capturesSystemAudio = true
    options.capturesMicrophone = false
    options.showsCursor = true
    options.quality = .ultra

    let readySize = RecordingControlLayout.readySize
    let readyItems = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                       options: options, elapsedText: "")
    tb.expectEqual(readyItems.count, 11, "就绪态：开始 / 帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标 / 标注 / 按键 / 镜头 / 取消 = 11 个元素")
    tb.expectEqual(aItem(readyItems, id: "recording.start")?.label, "开始录制", "中文：开始录制")
    tb.expectEqual(aItem(readyItems, id: "recording.frameRate")?.label, "帧率：15 fps", "中文：帧率标签含当前值")
    tb.expectEqual(aItem(readyItems, id: "recording.quality")?.label, "清晰度：原画", "中文：清晰度标签")
    tb.expectEqual(aItem(readyItems, id: "recording.countdown")?.label, "倒计时：3 秒", "中文：倒计时标签")
    tb.expectEqual(aItem(readyItems, id: "recording.sound")?.label, "声音：开", "中文：系统声音开")
    tb.expectEqual(aItem(readyItems, id: "recording.microphone")?.label, "麦克风：关", "中文：麦克风关")
    tb.expectEqual(aItem(readyItems, id: "recording.cursor")?.label, "光标：开", "中文：光标开")
    tb.expectEqual(aItem(readyItems, id: "recording.cancel")?.label, "取消", "中文：取消")
    tb.expectEqual(aItem(readyItems, id: "recording.start")?.role, .button, "开始录制 role = button")
    tb.expectEqual(aItem(readyItems, id: "recording.start")?.action, .recording(.start), "开始录制带动作")
    tb.expectEqual(aItem(readyItems, id: "recording.cursor")?.frame, RecordingControlLayout.cursorRect(in: readySize),
                 "光标开关 frame 来自 RecordingControlLayout")
    tb.expectEqual(aItem(readyItems, id: "recording.liveAnnotation")?.label, "实时标注：关", "中文：实时标注关")
    tb.expectEqual(aItem(readyItems, id: "recording.keystrokes")?.label, "按键显示：关", "中文：按键显示关")
    tb.expectEqual(aItem(readyItems, id: "recording.camera")?.label, "摄像头画中画：关", "中文：摄像头画中画关")
    // 镜头开关：没检测到摄像头 → 置灰（AX 元素 isEnabled=false）+ help「未检测到摄像头」，偏好不因本次没摄像头被改掉
    var cameraPref = options
    cameraPref.showsCamera = true
    let cameraOffItems = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                           options: cameraPref, elapsedText: "",
                                                           cameraAvailable: false)
    let cameraOffItem = aItem(cameraOffItems, id: "recording.camera")
    tb.expectEqual(cameraOffItem?.isEnabled, false, "没摄像头：镜头开关 AX 元素禁用（置灰）")
    tb.expectEqual(cameraOffItem?.label, "摄像头画中画：关", "没摄像头：镜头按关朗读（本次不叠画中画）")
    tb.expectEqual(cameraOffItem?.help, "未检测到摄像头", "没摄像头：镜头 help 说明「未检测到摄像头」")
    tb.expectEqual(cameraOffItem?.action, .recording(.camera), "禁用镜头仍带动作（isEnabled=false 时 VoiceOver 不能按）")
    tb.expectEqual(aItem(cameraOffItems, id: "recording.cursor")?.isEnabled, true, "其它开关不受影响仍可用")
    tb.expectEqual(aItem(cameraOffItems, id: "recording.cursor")?.help, nil, "其它开关没有多的 help")
    let cameraOnItems = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                          options: cameraPref, elapsedText: "",
                                                          cameraAvailable: true)
    let cameraOnItem = aItem(cameraOnItems, id: "recording.camera")
    tb.expectEqual(cameraOnItem?.isEnabled, true, "有摄像头：镜头开关可用")
    tb.expectEqual(cameraOnItem?.label, "摄像头画中画：开", "有摄像头 + 偏好开：镜头朗读开")
    tb.expectEqual(cameraOnItem?.help, nil, "有摄像头：镜头没有「未检测到摄像头」提示")
    tb.expectEqual(AccessibilityLabels.recordingCameraUnavailableHelp(), "未检测到摄像头", "中文：未检测到摄像头共用文案")
    tb.expectEqual(aItem(readyItems, id: "recording.liveAnnotation")?.action, .recording(.liveAnnotation), "实时标注带动作")
    tb.expectEqual(aItem(readyItems, id: "recording.cancel")?.frame,
                 CGRect(x: 752 - 8 - 32, y: 6, width: 32, height: 24), "就绪态取消按钮贴右边缘")

    // 开关状态变了 → 标签跟着变（元素清单是现算的）
    options.showsCursor = false
    options.capturesMicrophone = true
    options.countdownSeconds = 0
    options.frameRate = 30
    let toggled = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                    options: options, elapsedText: "")
    tb.expectEqual(aItem(toggled, id: "recording.cursor")?.label, "光标：关", "光标关掉后标签变「光标：关」")
    tb.expectEqual(aItem(toggled, id: "recording.microphone")?.label, "麦克风：开", "麦克风打开后标签变「麦克风：开」")
    tb.expectEqual(aItem(toggled, id: "recording.countdown")?.label, "倒计时：不定时", "不倒计时 → 标签不定时")
    tb.expectEqual(aItem(toggled, id: "recording.frameRate")?.label, "帧率：30 fps", "帧率变了标签跟着变")

    // 录制态：计时文本 + 停止（没有开始 / 帧率等就绪态按钮）
    let recordingSize = RecordingControlLayout.recordingSize
    let recordingItems = AccessibilityItems.recordingItems(phase: .recording, size: recordingSize,
                                                           options: options, elapsedText: "00:12")
    tb.expectEqual(recordingItems.count, 2, "录制态：计时文本 + 停止 = 2 个元素")
    tb.expectEqual(aItem(recordingItems, id: "recording.elapsed")?.label, "00:12", "录制态计时文本作为标签")
    tb.expectEqual(aItem(recordingItems, id: "recording.elapsed")?.role, .staticText, "计时文本 role = staticText")
    tb.expectEqual(aItem(recordingItems, id: "recording.stop")?.label, "停止", "中文：停止")
    tb.expectEqual(aItem(recordingItems, id: "recording.stop")?.frame,
                 CGRect(x: 108, y: 6, width: 60, height: 24), "停止按钮 frame")
    tb.expect(aItem(recordingItems, id: "recording.start") == nil, "录制态不暴露开始按钮")
    tb.expectEqual(aItem(recordingItems, id: "recording.elapsed")?.frame,
                 CGRect(x: 28, y: 0, width: 74, height: 36), "计时文本 frame")

    // 倒计时态：倒计时文本 + 取消
    let countdownItems = AccessibilityItems.recordingItems(phase: .countdown, size: recordingSize,
                                                           options: options, elapsedText: "3 秒后开始录制")
    tb.expectEqual(countdownItems.count, 2, "倒计时态：文本 + 取消 = 2 个元素")
    tb.expectEqual(aItem(countdownItems, id: "recording.elapsed")?.label, "3 秒后开始录制", "倒计时文本")
    tb.expectEqual(aItem(countdownItems, id: "recording.cancel")?.frame,
                 CGRect(x: 176 - 8 - 32, y: 6, width: 32, height: 24), "倒计时态取消按钮贴右边缘")

    L10n.language = .english
    let englishRecording = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                             options: options, elapsedText: "")
    tb.expectEqual(aItem(englishRecording, id: "recording.start")?.label, "Start Recording", "英文：开始录制")
    tb.expectEqual(aItem(englishRecording, id: "recording.frameRate")?.label, "Frame rate: 30 fps", "英文：帧率")
    tb.expectEqual(aItem(englishRecording, id: "recording.cursor")?.label, "Cursor: off", "英文：光标关")
    tb.expectEqual(aItem(englishRecording, id: "recording.countdown")?.label, "Countdown: off", "英文：不定时")
    tb.expectEqual(AccessibilityLabels.recordingGroup(), "Recording controls", "英文：控制条组标签")
    tb.expectEqual(AccessibilityLabels.recordingButton(.stop, options: options), "Stop", "英文：停止")
    let englishCameraUnavailable = AccessibilityItems.recordingItems(phase: .ready, size: readySize,
                                                                     options: cameraPref, elapsedText: "",
                                                                     cameraAvailable: false)
    tb.expectEqual(aItem(englishCameraUnavailable, id: "recording.camera")?.help, "No camera detected",
                   "英文：镜头禁用 help")
    tb.expectEqual(AccessibilityLabels.recordingCameraUnavailableHelp(), "No camera detected",
                   "英文：未检测到摄像头共用文案（tooltip / help）")

    // MARK: 7) 录制控制条布局（绘制 / 命中 / 无障碍共用一份）

    tb.expectEqual(RecordingControlLayout.readySize, CGSize(width: 752, height: 36), "就绪态尺寸含标注 / 按键 / 镜头开关")
    tb.expectEqual(RecordingControlLayout.recordingSize, CGSize(width: 176, height: 36), "录制态尺寸不变")
    let readyRects = [
        RecordingControlLayout.startRect(in: readySize),
        RecordingControlLayout.frameRateRect(in: readySize),
        RecordingControlLayout.qualityRect(in: readySize),
        RecordingControlLayout.countdownRect(in: readySize),
        RecordingControlLayout.soundRect(in: readySize),
        RecordingControlLayout.microphoneRect(in: readySize),
        RecordingControlLayout.cursorRect(in: readySize),
        RecordingControlLayout.liveAnnotationRect(in: readySize),
        RecordingControlLayout.keystrokesRect(in: readySize),
        RecordingControlLayout.cameraRect(in: readySize),
        RecordingControlLayout.cancelRect(in: readySize)
    ]
    tb.expect(readyRects.allSatisfy { CGRect(origin: .zero, size: readySize).contains($0) },
            "就绪态所有按钮都在控制条内")
    for (index, rect) in readyRects.enumerated() where index > 0 {
        tb.expect(rect.minX >= readyRects[index - 1].maxX, "就绪态第 \(index) 个按钮不压住前一个")
    }
    tb.expectEqual(RecordingControlLayout.stopRect(in: recordingSize),
                 CGRect(x: 108, y: 6, width: 60, height: 24), "录制态停止按钮矩形")

    // MARK: 8) 贴图窗口

    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.pin(pixelWidth: 1200, pixelHeight: 800), "贴图：1200×800 像素", "中文：贴图标签")
    tb.expectContains(AccessibilityLabels.pinHelp(), "Esc 关闭", "中文：贴图帮助列出 Esc 关闭")
    tb.expectContains(AccessibilityLabels.pinHelp(), "⌘C 复制", "中文：贴图帮助列出 ⌘C 复制")
    tb.expectContains(AccessibilityLabels.pinHelp(), "⌘S 保存为…", "中文：贴图帮助列出 ⌘S 保存")
    tb.expectEqual(AccessibilityItems.pinActions(),
                 [.copy, .saveAs, .actualSize, .recognizeText, .openFile, .annotate,
                  .toggleShadow, .toggleTextSelection, .close],
                 "贴图自定义操作顺序：复制 / 保存为… / 实际大小 / 识别文字 / 从文件 / 标注 / 阴影 / 选字 / 关闭")
    tb.expectEqual(AccessibilityLabels.pinAction(.copy), "复制", "中文：复制")
    tb.expectEqual(AccessibilityLabels.pinAction(.actualSize), "实际大小（100%）", "中文：实际大小")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.pin(pixelWidth: 1200, pixelHeight: 800),
                 "Pinned image: 1200×800 pixels", "英文：贴图标签")
    tb.expectContains(AccessibilityLabels.pinHelp(), "Esc closes", "英文：贴图帮助列出 Esc")
    tb.expectEqual(AccessibilityLabels.pinAction(.close), "Close", "英文：关闭")

    // MARK: 9) 标注（只读描述）

    L10n.language = .simplifiedChinese
    let rect = Annotation(shape: .rectangle(CGRect(x: 10, y: 20, width: 100, height: 50)), color: .white, lineWidth: 4)
    let arrow = Annotation(shape: .arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 50)), color: .white, lineWidth: 4)
    let brush = Annotation(shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 10), CGPoint(x: 5, y: 30)]),
                           color: .white, lineWidth: 4)
    let text = Annotation(shape: .text(rect: CGRect(x: 0, y: 0, width: 80, height: 24), text: "你好", fontFamily: "PingFang SC"),
                          color: .white, lineWidth: 24)

    tb.expectEqual(AccessibilityLabels.annotation(rect, ordinal: 1, scale: 2), "方框 1，200 × 100 像素",
                 "中文：方框标注描述（按 2x 换算像素）")
    tb.expectEqual(AccessibilityLabels.annotation(arrow, ordinal: 2, scale: 2), "箭头 2", "中文：箭头标注描述")
    tb.expectEqual(AccessibilityLabels.annotation(brush, ordinal: 3, scale: 2), "画笔 3，3 个点", "中文：画笔标注描述")
    tb.expectEqual(AccessibilityLabels.annotation(text, ordinal: 4, scale: 2), "文本 4：你好", "中文：文本标注描述")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.annotation(rect, ordinal: 1, scale: 2), "Rectangle 1, 200 × 100 pixels",
                 "英文：方框标注描述")
    tb.expectEqual(AccessibilityLabels.annotation(text, ordinal: 4, scale: 2), "Text 4: 你好", "英文：文本标注描述")

    let annotationItems = AccessibilityItems.annotationItems(annotations: [rect, arrow, brush, text], scale: 2)
    tb.expectEqual(annotationItems.count, 4, "4 个标注 → 4 个只读元素")
    tb.expectEqual(annotationItems.map(\.role), [.staticText, .staticText, .staticText, .staticText],
                 "标注元素都是 staticText（只读）")
    tb.expect(annotationItems.allSatisfy { $0.action == nil }, "标注元素没有动作（只读）")
    tb.expectEqual(annotationItems[0].frame, CGRect(x: 10, y: 20, width: 100, height: 50), "方框标注 frame = 自身矩形")
    tb.expectEqual(annotationItems[1].frame, CGRect(x: 10, y: 10, width: 50, height: 40), "箭头标注 frame = 两点包围盒")
    tb.expectEqual(annotationItems[2].frame, CGRect(x: 0, y: 0, width: 20, height: 30), "画笔标注 frame = 点集包围盒")
    tb.expectEqual(AccessibilityItems.annotationFrame(Annotation(shape: .brush(points: []), color: .white, lineWidth: 1)),
                 .zero, "空画笔的包围盒是 .zero")

    // 椭圆 / 直线（新增标注）：描述与包围盒
    let ellipse = Annotation(shape: .ellipse(rect: CGRect(x: 10, y: 20, width: 100, height: 50)),
                             color: .white, lineWidth: 4)
    let line = Annotation(shape: .line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 50)),
                          color: .white, lineWidth: 4)
    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.annotation(ellipse, ordinal: 1, scale: 2), "椭圆 1，200 × 100 像素",
                 "中文：椭圆标注描述（按 2x 换算像素）")
    tb.expectEqual(AccessibilityLabels.annotation(line, ordinal: 2, scale: 2), "直线 2", "中文：直线标注描述")
    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.annotation(ellipse, ordinal: 1, scale: 2), "Ellipse 1, 200 × 100 pixels",
                 "英文：椭圆标注描述")
    tb.expectEqual(AccessibilityLabels.annotation(line, ordinal: 2, scale: 2), "Line 2", "英文：直线标注描述")
    tb.expectEqual(AccessibilityItems.annotationFrame(ellipse), CGRect(x: 10, y: 20, width: 100, height: 50),
                 "椭圆标注 frame = 外接矩形")
    tb.expectEqual(AccessibilityItems.annotationFrame(line), CGRect(x: 10, y: 10, width: 50, height: 40),
                 "直线标注 frame = 两端点包围盒")
    L10n.language = .simplifiedChinese

    // MARK: 9.5) 色盘（自定义颜色）通道滑块

    L10n.language = .simplifiedChinese
    let picker = SelectionPickerLayout.make(toolbarFrame: expanded.frame, bounds: bounds)
    let pickerItems = AccessibilityItems.pickerItems(layout: picker, hue: 0.5, saturation: 0.85, value: 1)
    tb.expectEqual(pickerItems.count, 3, "色盘：色相 / 饱和度 / 明度 三个滑块")
    tb.expectEqual(pickerItems.map(\.role), [.slider, .slider, .slider], "色盘通道都是 slider")
    tb.expectEqual(aItem(pickerItems, id: "picker.hue")?.label, "色相：180°", "中文：色相标签带角度")
    tb.expectEqual(aItem(pickerItems, id: "picker.saturation")?.label, "饱和度：85%", "中文：饱和度标签带百分比")
    tb.expectEqual(aItem(pickerItems, id: "picker.brightness")?.label, "明度：100%", "中文：明度标签带百分比")
    tb.expectEqual(aItem(pickerItems, id: "picker.hue")?.value, "180°", "色相值文本")
    tb.expectEqual(aItem(pickerItems, id: "picker.brightness")?.value, "100%", "明度值文本")
    tb.expectEqual(aItem(pickerItems, id: "picker.brightness")?.frame, picker.valueRect, "明度滑块 frame = 明度条")
    tb.expectEqual(aItem(pickerItems, id: "picker.saturation")?.frame, picker.wheelRect, "饱和度滑块 frame = 色轮")
    tb.expectEqual(aItem(pickerItems, id: "picker.brightness")?.action, .pickerAdjust(.brightness), "明度滑块带通道动作")

    // 色盘底部的最近用色色块：按钮项 + HEX 值 + 套用动作
    let recentRed = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let recentBlue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    let pickerWithRecent = SelectionPickerLayout.make(toolbarFrame: expanded.frame, bounds: bounds, recentCount: 2)
    let recentItems = AccessibilityItems.pickerRecentItems(layout: pickerWithRecent,
                                                           recentColors: [recentRed, recentBlue])
    tb.expectEqual(recentItems.count, 2, "色盘最近用色：2 个色块项")
    tb.expectEqual(recentItems.map(\.role), [.button, .button], "最近用色色块都是按钮")
    tb.expectEqual(aItem(recentItems, id: "picker.recent.0")?.label, "常用色 1", "中文：常用色色块标签")
    tb.expectEqual(aItem(recentItems, id: "picker.recent.0")?.value, "#FF0000", "最近用色色块 value = HEX 色值")
    tb.expectEqual(aItem(recentItems, id: "picker.recent.1")?.frame, pickerWithRecent.recentSwatchRects[1],
                   "最近用色色块 frame = 布局矩形")
    tb.expectEqual(aItem(recentItems, id: "picker.recent.1")?.action, .pickerPickRecentColor(1),
                   "最近用色色块带套用颜色动作")
    tb.expect(AccessibilityItems.pickerRecentItems(layout: picker, recentColors: []).isEmpty,
              "没有最近用色 → 没有色块项")

    // 色盘里的本工具常用样式胶囊：按钮项 + 颜色 HEX · 大小 + 套用动作
    let pickerWithCombos = SelectionPickerLayout.make(toolbarFrame: expanded.frame, bounds: bounds,
                                                      recentCount: 1, comboCount: 2)
    let comboItems = AccessibilityItems.pickerStyleComboItems(
        layout: pickerWithCombos,
        combos: [PickerComboSwatch(color: recentRed, size: 4),
                 PickerComboSwatch(color: recentBlue, size: 6.5)]
    )
    tb.expectEqual(comboItems.count, 2, "色盘常用样式：2 个胶囊项")
    tb.expectEqual(comboItems.map(\.role), [.button, .button], "常用样式胶囊都是按钮")
    tb.expectEqual(aItem(comboItems, id: "picker.styleCombo.0")?.label, "常用样式 1", "中文：常用样式标签")
    tb.expectEqual(aItem(comboItems, id: "picker.styleCombo.0")?.value, "#FF0000 · 4",
                   "常用样式 value = 颜色 HEX · 大小")
    tb.expectEqual(aItem(comboItems, id: "picker.styleCombo.1")?.value, "#0000FF · 6.5",
                   "常用样式大小 6.5 保留一位小数")
    tb.expectEqual(aItem(comboItems, id: "picker.styleCombo.1")?.frame, pickerWithCombos.styleComboRects[1],
                   "常用样式胶囊 frame = 布局矩形")
    tb.expectEqual(aItem(comboItems, id: "picker.styleCombo.1")?.action, .pickerPickStyleCombo(1),
                   "常用样式胶囊带同时套用动作")
    tb.expect(AccessibilityItems.pickerStyleComboItems(layout: picker, combos: []).isEmpty,
              "没有常用样式 → 没有胶囊项")

    tb.expectEqual(AccessibilityLabels.hueDegrees(0), 0, "色相 0 → 0°")
    tb.expectEqual(AccessibilityLabels.hueDegrees(1), 360, "色相 1 → 360°")
    tb.expectEqual(AccessibilityLabels.percent(0.855), 86, "0.855 → 86%")
    tb.expectEqual(AccessibilityItems.steppedChannelValue(current: 0.5, steps: 1), 0.55, "通道加一档 = +5%")
    tb.expectEqual(AccessibilityItems.steppedChannelValue(current: 1, steps: 1), 1, "通道加到上限夹住")
    tb.expectEqual(AccessibilityItems.steppedChannelValue(current: 0, steps: -1), 0, "通道减到下限夹住")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.pickerChannel(.hue, value: 0.5), "Hue: 180°", "英文：色相标签")
    tb.expectEqual(AccessibilityLabels.pickerChannel(.saturation, value: 0.85), "Saturation: 85%", "英文：饱和度标签")
    tb.expectEqual(AccessibilityLabels.pickerChannel(.brightness, value: 1), "Brightness: 100%", "英文：明度标签")

    // MARK: 10) 滑块步进（VoiceOver 增 / 减一档）

    let widthRange = ToolStyleStore.sliderRange(for: .rectangle)
    let span = widthRange.upperBound - widthRange.lowerBound
    tb.expectEqual(span, 19, "方框工具滑块范围 1...20（宽 19）")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: widthRange.lowerBound, range: widthRange, steps: 1), 2,
                 "加一档：1 → 2（19 / 20 = 0.95 → 按 0.5 取整 2）")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: widthRange.lowerBound, range: widthRange, steps: -1),
                 widthRange.lowerBound, "减到下限夹住：1 → 1")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: 20, range: widthRange, steps: 1), 20,
                 "加到上限夹住：20 → 20")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: 12, range: widthRange, steps: 1), 13,
                 "中间值加一档：12 → 13")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: 12, range: widthRange, steps: -1), 11,
                 "中间值减一档：12 → 11")
    let textRange = ToolStyleStore.sliderRange(for: .text)
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: 24, range: textRange, steps: 1), 27,
                 "字号范围 8...72（宽 64）→ 一档 3.2 → 24 + 3.2 = 27.2 → 按 0.5 取整 27")
    tb.expectEqual(AccessibilityItems.steppedSliderValue(current: 72, range: textRange, steps: 1), 72,
                 "字号加到上限夹住")
    tb.expect(AccessibilityItems.steppedSliderValue(current: 8, range: textRange, steps: -1) == 8,
            "字号减到下限夹住")
    // 步进结果一次只走一档（不会跳很多），且始终在范围内
    var value: CGFloat = 8
    var previous = value
    var monotonic = true
    var inRange = true
    for _ in 0..<12 {
        value = AccessibilityItems.steppedSliderValue(current: value, range: textRange, steps: 1)
        if value < previous { monotonic = false }
        if value < textRange.lowerBound || value > textRange.upperBound { inRange = false }
        previous = value
    }
    tb.expect(monotonic, "连续加档单调不减")
    tb.expect(inRange, "连续加档始终在滑块范围内")

    // MARK: 11) frame 换算（视图 → 窗口 → 屏幕）

    tb.expectEqual(AccessibilityItems.screenRect(windowRect: CGRect(x: 10, y: 20, width: 100, height: 24),
                                              windowOriginOnScreen: CGPoint(x: 500, y: 300)),
                 CGRect(x: 510, y: 320, width: 100, height: 24), "窗口原点 (500,300) + 窗口内矩形 → 屏幕矩形")
    tb.expectEqual(AccessibilityItems.screenRect(windowRect: .zero, windowOriginOnScreen: .zero), .zero,
                 "零矩形换算后仍是零")
    tb.expectEqual(AccessibilityItems.screenRect(windowRect: CGRect(x: -10, y: -5, width: 40, height: 40),
                                              windowOriginOnScreen: CGPoint(x: 0, y: -200)),
                 CGRect(x: -10, y: -205, width: 40, height: 40), "负坐标（副屏 / 下方屏）也能换算")

    // MARK: 12) 像素尺寸换算

    let pixel = AccessibilityItems.pixelSize(CGSize(width: 400, height: 250), scale: 2)
    tb.expectEqual(pixel.width, 800, "2x 屏：400pt → 800px")
    tb.expectEqual(pixel.height, 500, "2x 屏：250pt → 1000px 的一半 = 500px")
    let halfPixel = AccessibilityItems.pixelSize(CGSize(width: 10.3, height: 10.2), scale: 1)
    tb.expectEqual(halfPixel.width, 10, "1x 屏：四舍五入取整（10.3 → 10）")
    tb.expectEqual(halfPixel.height, 10, "1x 屏：四舍五入取整（10.2 → 10）")

    if tb.failures == 0 {
        print("✅ AccessibilityItems \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AccessibilityItems \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
