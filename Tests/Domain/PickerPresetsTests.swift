import Cocoa
import CoreGraphics

private let tb = TestBed("PickerPresetsTests.swift")

// 色盘小装饰单测：
// - 12 个多彩预设色块常量表（名字 / 颜色唯一、不透明、可本地化）
// - 彩虹环颜色（用现有 rgbFromHSV，48 段闭环、红→绿→蓝按色相走）
// - 主题强调色 / 自适应前景（亮底深字、暗底白字）
// - 色盘布局：12 个预设色块的 rect / 面板撑宽 / 行序 / 命中区（外扩 2pt）
// - 无障碍元素：预设色块的标签 / HEX 值 / frame / 套用动作
// - 套色规则：ToolStyleStore 记「上一色」、HistoryStack 进撤销栈、UsageHistory 计入常用色
// - 新增颜色名 / 预设色文案 9 种语言译文

private func ppHex(_ color: NSColor) -> String {
    guard let rgb = color.usingColorSpace(.sRGB) else { return "" }
    func byte(_ value: CGFloat) -> Int { Int(max(0, min(255, (value * 255).rounded()))) }
    return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
}

private func ppLuminance(_ color: NSColor) -> CGFloat {
    guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
    return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
}

func runPickerPresetsTests() -> Int {
    L10n.language = .simplifiedChinese
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let toolbar = CGRect(x: 100, y: 100, width: 400, height: 40)

    // MARK: 1) 预设色表（12 个）

    tb.expectEqual(PickerPresetPalette.count, 12, "预设色块 12 个")
    tb.expectEqual(PickerPresetPalette.entries.count, 12, "entries 12 项")
    tb.expectEqual(PickerPresetPalette.colors.count, 12, "colors 12 个")
    var uniqueColors = true
    for i in 0..<PickerPresetPalette.count {
        guard let color = PickerPresetPalette.color(at: i) else { uniqueColors = false; continue }
        if color.alphaComponent < 0.999 { uniqueColors = false }
        for j in (i + 1)..<PickerPresetPalette.count {
            guard let other = PickerPresetPalette.color(at: j) else { continue }
            if ToolStyleStore.colorsEqual(color, other) { uniqueColors = false }
        }
    }
    tb.expect(uniqueColors, "12 个预设色互不重复且不透明")
    let namesZh = PickerPresetPalette.entries.map(\.name)
    tb.expectEqual(Set(namesZh).count, 12, "中文颜色名互不重复")
    L10n.language = .english
    let namesEn = PickerPresetPalette.entries.map(\.name)
    tb.expectEqual(Set(namesEn).count, 12, "英文颜色名互不重复")
    tb.expectEqual(PickerPresetPalette.entries[0].name, "Red", "英文：第 1 个 = Red")
    tb.expectEqual(PickerPresetPalette.entries[1].name, "Orange", "英文：第 2 个 = Orange")
    L10n.language = .simplifiedChinese
    tb.expectEqual(PickerPresetPalette.entries[0].name, "红", "中文：第 1 个 = 红")
    tb.expectEqual(PickerPresetPalette.entries[1].name, "橙", "中文：第 2 个 = 橙")
    tb.expectEqual(PickerPresetPalette.name(at: 5), "天蓝", "name(at:) 取第 6 个名字")
    tb.expect(PickerPresetPalette.color(at: -1) == nil && PickerPresetPalette.color(at: 12) == nil,
              "越界下标 → nil")
    tb.expect(PickerPresetPalette.name(at: 12) == nil, "越界名字 → nil")
    tb.expectEqual(ppHex(PickerPresetPalette.colors[0]), "#FF3B30", "预设红 = #FF3B30（与工具栏红点一致）")
    tb.expectEqual(ppHex(PickerPresetPalette.colors[6]), "#0A85FF", "预设蓝 = 0.04/0.52/1.0（与工具栏蓝点一致，取整 #0A85FF）")

    // MARK: 2) 彩虹环 / 强调色 / 自适应前景

    let segments = SelectionAccentColor.rainbowSegmentCount
    tb.expectEqual(segments, 48, "彩虹环分 48 段")
    tb.expectEqual(ppHex(SelectionAccentColor.rainbowColor(at: 0)),
                   ppHex(SelectionAccentColor.rainbowColor(at: segments)),
                   "彩虹环第 0 段与第 48 段同色（闭环）")
    var rainbowHexes = Set<String>()
    for index in 0..<segments {
        let color = SelectionAccentColor.rainbowColor(at: index)
        rainbowHexes.insert(ppHex(color))
        if color.alphaComponent < 0.999 { tb.expect(false, "彩虹环颜色应不透明") }
    }
    tb.expect(rainbowHexes.count >= 40, "48 段里至少 40 种不同颜色（\(rainbowHexes.count)）")
    let red = SelectionAccentColor.rainbowColor(at: 0)
    let green = SelectionAccentColor.rainbowColor(at: 16)
    let blue = SelectionAccentColor.rainbowColor(at: 32)
    tb.expect(red.redComponent > red.greenComponent && red.redComponent > red.blueComponent, "第 0 段偏红")
    tb.expect(green.greenComponent > green.redComponent && green.greenComponent > green.blueComponent, "第 16 段偏绿")
    tb.expect(blue.blueComponent > blue.redComponent && blue.blueComponent > blue.greenComponent, "第 32 段偏蓝")
    tb.expect(SelectionAccentColor.rainbowColor(at: -1).isEqual(
        SelectionAccentColor.rainbowColor(at: segments - 1)), "负下标按环绕取最后一段")

    tb.expect(ToolStyleStore.colorsEqual(SelectionAccentColor.accent,
                                         NSColor(srgbRed: 0x0E / 255.0, green: 0x7A / 255.0, blue: 0x70 / 255.0, alpha: 1)),
              "主题强调色 = 墨青 #0E7A70")
    tb.expect(ToolStyleStore.colorsEqual(SelectionAccentColor.accent, PanelStyle.themeAccentColor),
              "选区强调色与面板主题强调色同一支")
    tb.expect(!ToolStyleStore.colorsEqual(SelectionAccentColor.accent,
                                          NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)),
              "主题强调色不再是旧应用蓝 #0A84FF")
    tb.expect(SelectionAccentColor.ringWidth > 0 && SelectionAccentColor.contrastRingWidth > SelectionAccentColor.ringWidth,
              "选中圈 / 高对比圈宽度递增")

    let darkTint = SelectionAccentColor.contrastTint(for: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    let lightTint = SelectionAccentColor.contrastTint(for: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    tb.expect(ppLuminance(darkTint) < 0.2, "亮色块 → 深墨「＋」")
    tb.expect(ppLuminance(lightTint) > 0.8, "暗色块 → 白色「＋」")
    tb.expect(ppLuminance(SelectionAccentColor.contrastTint(for: PickerPresetPalette.colors[2])) < 0.2,
              "亮黄块 → 深墨「＋」")
    tb.expect(ppLuminance(SelectionAccentColor.contrastTint(for: PickerPresetPalette.colors[6])) > 0.8,
              "蓝块 → 白色「＋」")

    // MARK: 3) 色盘布局：预设色块行

    tb.expectEqual(SelectionPickerLayout.panelWidth(presetCount: 0), 144, "无预设色时面板宽 144")
    tb.expectEqual(SelectionPickerLayout.panelWidth(presetCount: 12), 197, "12 个预设色 → 面板撑宽到 197")
    let presetPicker = SelectionPickerLayout.make(toolbarFrame: toolbar, bounds: bounds, presetCount: 12)
    tb.expectEqual(presetPicker.presetSwatchRects.count, 12, "布局给出 12 个预设色块 rect")
    tb.expectEqual(presetPicker.frame.width, 197, "带预设色面板宽 197")
    tb.expectEqual(presetPicker.frame.height, 138, "带预设色面板高 120 + 18 = 138")
    tb.expectEqual(presetPicker.frame.minX, 100, "面板仍左对齐工具栏（空间够）")
    tb.expectEqual(presetPicker.frame.minY, 146, "面板仍贴工具栏上方 6 点")
    tb.expect(presetPicker.wheelCenter.x == presetPicker.frame.midX - 12,
              "色轮 + 明度条块在撑宽后的面板里水平居中")
    tb.expect(presetPicker.valueRect.minX > presetPicker.wheelRect.maxX, "明度条仍在色轮右边")
    tb.expect(presetPicker.presetSwatchRects.allSatisfy {
        $0.width == SelectionPickerLayout.presetSwatchSize
            && $0.height == SelectionPickerLayout.presetSwatchSize
    }, "预设色块 12×12")
    tb.expect(presetPicker.presetSwatchRects.allSatisfy { presetPicker.frame.contains($0) },
              "预设色块都在面板内")
    tb.expect(presetPicker.presetSwatchRects.allSatisfy { $0.maxY < presetPicker.wheelRect.minY },
              "预设色块在色轮下方")
    tb.expectClose(presetPicker.presetSwatchRects[1].minX - presetPicker.presetSwatchRects[0].maxX, 3,
                   "相邻预设色块间距 3")
    tb.expectClose((presetPicker.presetSwatchRects[0].minX + presetPicker.presetSwatchRects[11].maxX) / 2,
                   presetPicker.frame.midX, "12 个色块整行水平居中")
    tb.expectClose(presetPicker.wheelRect.minY - presetPicker.presetSwatchRects[0].maxY, 8,
                   "预设色行与色轮间距 8")

    // 无预设色时与原布局完全兼容（默认参数不改变旧行为）
    let noPreset = SelectionPickerLayout.make(toolbarFrame: toolbar, bounds: bounds)
    tb.expectEqual(noPreset.frame.size, CGSize(width: 144, height: 120), "presetCount 默认 0 → 旧面板 144×120")
    tb.expect(noPreset.presetSwatchRects.isEmpty, "presetCount 0 → 没有预设色块")
    tb.expectClose(noPreset.wheelCenter.x, noPreset.frame.minX + 60, "presetCount 0 → 色轮仍在左边距 10")

    // 预设色 + 常用样式 + 常用色三行共存：行序 色轮 > 预设色 > 常用样式 > 常用色
    let allRows = SelectionPickerLayout.make(toolbarFrame: toolbar, bounds: bounds,
                                             recentCount: 3, comboCount: 2, presetCount: 12)
    tb.expectEqual(allRows.frame.height, 184, "三行附加（预设 12 + 样式 18 + 常用色 16 + 间距）→ 高 184")
    tb.expectEqual(allRows.presetSwatchRects.count, 12, "三行共存：预设色块 12 个")
    tb.expect(allRows.presetSwatchRects.allSatisfy { $0.maxY < allRows.wheelRect.minY },
              "三行共存：预设色在色轮下方")
    tb.expect(allRows.presetSwatchRects.allSatisfy { $0.minY > allRows.styleComboRects[0].maxY },
              "三行共存：预设色在常用样式上方")
    tb.expect(allRows.styleComboRects.allSatisfy { $0.minY > allRows.recentSwatchRects[0].maxY },
              "三行共存：常用样式在常用色上方")
    tb.expect(allRows.recentSwatchRects.allSatisfy { allRows.frame.contains($0) }
                && allRows.styleComboRects.allSatisfy { allRows.frame.contains($0) }
                && allRows.presetSwatchRects.allSatisfy { allRows.frame.contains($0) },
              "三行共存：所有行都在面板内")

    // 靠右时整块夹回视图内（按 197 宽算）
    let nearRight = SelectionPickerLayout.make(
        toolbarFrame: CGRect(x: 900, y: 100, width: 190, height: 30), bounds: bounds, presetCount: 12
    )
    tb.expectClose(nearRight.frame.maxX, bounds.width - 8, "面板撑宽后贴右仍被夹回视图内")
    tb.expect(nearRight.presetSwatchRects.allSatisfy { $0.maxX <= bounds.width - 8 }, "预设色块不溢出视图")

    // MARK: 4) 预设色块命中（外扩 2pt；重叠区归左边的）

    let first = presetPicker.presetSwatchRects[0]
    let last = presetPicker.presetSwatchRects[11]
    tb.expectEqual(presetPicker.presetIndex(at: CGPoint(x: first.midX, y: first.midY)), 0, "点第 1 个色块中心 → 0")
    tb.expectEqual(presetPicker.presetIndex(at: CGPoint(x: 7 * 15 + first.midX, y: first.midY)), 7,
                   "点第 8 个色块中心 → 7")
    tb.expectEqual(presetPicker.presetIndex(at: CGPoint(x: first.minX - 1.5, y: first.midY)), 0,
                   "外扩 2pt 内仍命中第 1 个")
    tb.expect(presetPicker.presetIndex(at: CGPoint(x: first.minX - 2.5, y: first.midY)) == nil,
              "外扩 2pt 之外不命中")
    tb.expect(presetPicker.presetIndex(at: CGPoint(x: first.maxX + 1.0, y: first.midY)) == 0,
              "相邻色块重叠区归左边那个")
    tb.expect(presetPicker.presetIndex(at: CGPoint(x: first.maxX + 2.5, y: first.midY)) == 1,
              "重叠区右侧归右边那个")
    tb.expect(presetPicker.presetIndex(at: CGPoint(x: last.maxX + 2.5, y: last.midY)) == nil,
              "最右色块外侧 2.5pt 不命中")
    tb.expect(presetPicker.presetIndex(at: CGPoint(x: first.midX, y: presetPicker.wheelRect.midY)) == nil,
              "色轮区域不误判为预设色块")
    tb.expect(noPreset.presetIndex(at: CGPoint(x: noPreset.frame.midX, y: noPreset.frame.minY + 12)) == nil,
              "没有预设色行时命中恒为 nil")

    // MARK: 5) 无障碍：预设色块元素

    let presetItems = AccessibilityItems.pickerPresetItems(layout: presetPicker,
                                                           presets: PickerPresetPalette.colors)
    tb.expectEqual(presetItems.count, 12, "无障碍：12 个预设色块按钮")
    tb.expectEqual(presetItems.map(\.role), Array(repeating: AccessibilityItem.Role.button, count: 12),
                   "无障碍：预设色块都是 button")
    tb.expectEqual(presetItems[0].id, "picker.preset.0", "无障碍：id picker.preset.0")
    tb.expectEqual(presetItems[0].label, "预设色：红", "中文标签：预设色：红")
    tb.expectEqual(presetItems[0].value, "#FF3B30", "无障碍：value = HEX 色值")
    tb.expectEqual(presetItems[0].frame, presetPicker.presetSwatchRects[0], "无障碍：frame = 布局矩形")
    tb.expectEqual(presetItems[0].action, .pickerPickPresetColor(0), "无障碍：套用动作 index 0")
    tb.expectEqual(presetItems[1].action, .pickerPickPresetColor(1), "无障碍：套用动作 index 1")
    tb.expectEqual(presetItems[11].action, .pickerPickPresetColor(11), "无障碍：套用动作 index 11")
    L10n.language = .english
    let presetItemsEn = AccessibilityItems.pickerPresetItems(layout: presetPicker,
                                                             presets: PickerPresetPalette.colors)
    tb.expectEqual(presetItemsEn[0].label, "Preset color: Red", "英文标签：Preset color: Red")
    tb.expectEqual(presetItemsEn[1].label, "Preset color: Orange", "英文标签：Preset color: Orange")
    L10n.language = .simplifiedChinese
    tb.expect(AccessibilityItems.pickerPresetItems(layout: noPreset,
                                                   presets: PickerPresetPalette.colors).isEmpty,
              "没有预设色行 → 没有预设色块元素")
    let shortPresets = AccessibilityItems.pickerPresetItems(layout: presetPicker,
                                                            presets: Array(PickerPresetPalette.colors.prefix(3)))
    tb.expectEqual(shortPresets.count, 3, "预设色列表短于布局槽位 → 只出对应数量的元素")

    // MARK: 6) 套色规则：上一色 / 撤销栈 / 常用色计入

    let presetGreen = PickerPresetPalette.colors[3]
    let presetPurple = PickerPresetPalette.colors[8]
    var styleStore = ToolStyleStore()
    let originalColor = styleStore.style(for: .rectangle).color
    styleStore.setColor(presetGreen, for: .rectangle)
    tb.expect(ToolStyleStore.colorsEqual(styleStore.style(for: .rectangle).color, presetGreen),
              "套用预设绿：当前工具颜色 = 预设绿")
    tb.expect(ToolStyleStore.colorsEqual(styleStore.colorAfterTapping(presetGreen, for: .rectangle), originalColor),
              "再点同一个色块 → 换回上一色（记了 previousColor）")
    styleStore.setColor(presetPurple, for: .rectangle)
    tb.expect(ToolStyleStore.colorsEqual(styleStore.style(for: .rectangle).color, presetPurple),
              "换套预设紫：当前颜色 = 预设紫")
    styleStore.setColor(presetPurple, for: .rectangle)
    tb.expect(ToolStyleStore.colorsEqual(styleStore.style(for: .rectangle).color, presetPurple),
              "重复套同一色不报错、颜色稳定")

    // 撤销栈：选中标注改色的前后文档快照进 HistoryStack，可撤销 / 重做
    let selection = CGRect(x: 0, y: 0, width: 200, height: 100)
    let annotation = Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 50, height: 40)),
                                color: originalColor, lineWidth: 4)
    var document = AnnotationDocument(selection: selection, annotations: [annotation], outputTransform: .identity)
    var history = HistoryStack<AnnotationDocument>()
    let before = document
    document.annotations[0].color = presetGreen
    history.commit(before: before, after: document)
    tb.expect(history.canUndo, "套用预设色进撤销栈（可撤销）")
    if let undone = history.undo(current: document) {
        tb.expect(ToolStyleStore.colorsEqual(undone.annotations[0].color, originalColor),
                  "撤销后标注颜色回到原色")
        tb.expect(!history.canUndo && history.canRedo, "撤销后可重做")
        if let redone = history.redo(current: undone) {
            tb.expect(ToolStyleStore.colorsEqual(redone.annotations[0].color, presetGreen),
                      "重做后标注颜色回到预设绿")
        } else {
            tb.expect(false, "应能重做")
        }
    } else {
        tb.expect(false, "应能撤销")
    }
    // 点当前同色不产生历史（before == after 被忽略）
    var sameHistory = HistoryStack<AnnotationDocument>()
    sameHistory.commit(before: document, after: document)
    tb.expect(!sameHistory.canUndo, "颜色没变的提交不进撤销栈")

    // 使用历史：预设色作为新标注落成时的颜色 → 计入常用色排行
    let usageDate = Date(timeIntervalSince1970: 1_800_000_000)
    var usage = UsageHistory()
    usage.recordStyleUse(tool: .rectangle, color: presetPurple, lineWidth: 4, at: usageDate)
    usage.recordStyleUse(tool: .ellipse, color: presetPurple, lineWidth: 4, at: usageDate.addingTimeInterval(10))
    usage.recordStyleUse(tool: .rectangle, color: presetGreen, lineWidth: 4, at: usageDate.addingTimeInterval(20))
    let ranked = usage.rankedColors(now: usageDate.addingTimeInterval(30), preferences: .default)
    tb.expect(ranked.count >= 2, "常用色排行列出预设色")
    if ranked.count >= 2 {
        tb.expect(ToolStyleStore.colorsEqual(ranked[0], presetPurple), "用 2 次的预设紫排第 1")
        tb.expect(ToolStyleStore.colorsEqual(ranked[1], presetGreen), "用 1 次的预设绿排第 2")
    }
    let combos = usage.rankedStyleCombos(for: .rectangle, now: usageDate.addingTimeInterval(30),
                                         preferences: .default)
    tb.expect(combos.contains(where: { ToolStyleStore.colorsEqual($0.nsColor, presetPurple) }),
              "常用样式组合也记下了预设色")

    // MARK: 7) 新增颜色名 / 预设色文案 9 种语言译文

    let newKeys = ["橙\u{1F}Orange", "青\u{1F}Teal", "天蓝\u{1F}Sky", "靛蓝\u{1F}Indigo",
                   "紫\u{1F}Purple", "粉\u{1F}Pink", "棕\u{1F}Brown", "灰\u{1F}Gray",
                   "预设色：%@\u{1F}Preset color: %@", "预设色\u{1F}Preset color"]
    for lang in L10nCatalog.languages {
        var allTranslated = true
        for key in newKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang), !value.isEmpty else {
                allTranslated = false
                break
            }
        }
        tb.expect(allTranslated, "\(lang) 预设色名字 / 预设色文案都有译文")
        tb.expect(L10nCatalog.translation(for: "青\u{1F}Teal", language: lang) != "Teal",
                  "\(lang) 「青」不是英文回退")
    }

    if tb.failures == 0 {
        print("✅ 色盘预设色与强调色 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 色盘预设色与强调色 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
