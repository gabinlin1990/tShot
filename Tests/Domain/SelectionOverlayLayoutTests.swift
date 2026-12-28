import CoreGraphics

private let tb = TestBed("SelectionOverlayLayoutTests.swift")

// 尺寸角标布局单测：默认贴选区下方居中、边缘翻转、避开工具栏、绝不越界

func runSelectionOverlayLayoutTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let selection = CGRect(x: 300, y: 400, width: 400, height: 200)     // 300..700, 400..600
    let textSize = CGSize(width: 80, height: 13)

    // MARK: 1) 默认：选区下方居中

    let below = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection, bounds: bounds)
    tb.expectEqual(below.width, 80 + SelectionOverlayLayout.badgePaddingH * 2, "宽度 = 文字宽 + 左右内边距")
    tb.expectEqual(below.height, SelectionOverlayLayout.badgeHeight, "高度固定")
    tb.expectEqual(below.midX, selection.midX, "水平居中于选区")
    tb.expect(below.maxY <= selection.minY, "贴在选区下方，不压住选区")

    // MARK: 2) 贴近屏幕下边 → 翻到选区上方

    let lowSelection = CGRect(x: 300, y: 4, width: 400, height: 200)
    let flipped = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: lowSelection, bounds: bounds)
    tb.expectEqual(flipped.minY, lowSelection.maxY + SelectionOverlayLayout.badgeGap, "下方放不下 → 放到选区上方")
    tb.expect(flipped.minY >= bounds.minY, "翻转后不越出下边界")

    // MARK: 3) 避开工具栏

    let toolbar = CGRect(x: 300, y: 300, width: 400, height: 90)        // 正好占住选区下方的位置
    let avoided = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection,
                                                       bounds: bounds, avoiding: toolbar)
    tb.expect(!avoided.intersects(toolbar), "会盖住工具栏 → 换到不打架的另一侧")
    tb.expectEqual(avoided.minX, below.minX, "只是上下换位，水平位置不变")

    // MARK: 4) 贴边夹取

    let leftEdge = CGRect(x: 2, y: 400, width: 30, height: 100)
    let clampedLeft = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: leftEdge, bounds: bounds)
    tb.expect(clampedLeft.minX >= bounds.minX + SelectionOverlayLayout.badgeEdge, "选区贴左边 → 角标夹回屏幕内")
    let rightEdge = CGRect(x: 1430, y: 400, width: 8, height: 100)
    let clampedRight = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: rightEdge, bounds: bounds)
    tb.expect(clampedRight.maxX <= bounds.maxX - SelectionOverlayLayout.badgeEdge + 0.001, "选区贴右边 → 角标夹回屏幕内")
    let topEdge = CGRect(x: 300, y: 890, width: 400, height: 10)
    let clampedTop = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: topEdge, bounds: bounds)
    tb.expect(clampedTop.maxY <= bounds.maxY, "选区贴顶边 → 角标不越出上边界")

    // MARK: 4.5) 数值输入面板：与尺寸角标同源定位（不遮挡选区 / 避开工具栏 / 夹在屏幕内）+ 四字段横排

    let panelSize = SelectionNumericEditLayout.preferredSize
    let numericPanel = SelectionOverlayLayout.numericPanelFrame(size: panelSize, selection: selection,
                                                                bounds: bounds)
    tb.expectEqual(numericPanel.size, panelSize, "数值面板尺寸 = 首选尺寸")
    tb.expectEqual(numericPanel.midX, selection.midX, "数值面板水平居中于选区")
    tb.expect(numericPanel.maxY <= selection.minY, "数值面板贴在选区下方，不遮挡选区")
    tb.expect(bounds.contains(numericPanel), "数值面板夹在屏幕内")
    let numericAvoiding = SelectionOverlayLayout.numericPanelFrame(size: panelSize, selection: selection,
                                                                   bounds: bounds, avoiding: toolbar)
    tb.expect(!numericAvoiding.intersects(toolbar), "会盖住工具栏 → 换到另一侧")
    let numericFlipped = SelectionOverlayLayout.numericPanelFrame(size: panelSize, selection: lowSelection,
                                                                  bounds: bounds)
    tb.expect(numericFlipped.minY >= lowSelection.maxY, "选区贴屏幕下边 → 数值面板翻到选区上方")
    tb.expect(bounds.contains(numericFlipped), "翻转后仍夹在屏幕内")

    let numericLayout = SelectionNumericEditLayout.make(selection: selection, bounds: bounds, avoiding: toolbar)
    tb.expectEqual(numericLayout.items.count, 4, "数值面板四个字段")
    tb.expectEqual(numericLayout.items.map(\.field), SelectionNumericEdit.Field.allCases, "字段顺序 = 宽 高 X Y")
    tb.expectEqual(numericLayout.panel.size, panelSize, "布局里的面板尺寸 = 首选尺寸")
    tb.expect(!numericLayout.panel.intersects(selection), "数值面板不遮挡选区")
    tb.expect(!numericLayout.panel.intersects(toolbar), "数值面板不遮挡工具栏")
    for item in numericLayout.items {
        tb.expect(numericLayout.panel.contains(item.labelRect), "标签在面板内（\(item.field)）")
        tb.expect(numericLayout.panel.contains(item.fieldRect), "输入框在面板内（\(item.field)）")
        tb.expect(item.labelRect.maxX <= item.fieldRect.minX, "标签在输入框左边（\(item.field)）")
        tb.expectEqual(item.fieldRect.height, SelectionNumericEditLayout.fieldHeight, "输入框等高（\(item.field)）")
        tb.expectEqual(item.fieldRect.width, SelectionNumericEditLayout.fieldWidth, "输入框等宽（\(item.field)）")
    }
    for (left, right) in zip(numericLayout.items, numericLayout.items.dropFirst()) {
        tb.expect(left.fieldRect.maxX <= right.labelRect.minX, "相邻字段不重叠（\(left.field) → \(right.field)）")
    }
    tb.expect(numericLayout.item(for: .x)?.field == .x, "按字段取输入框")

    // MARK: 4.7) 遮罩常驻操作提示：底部居中、不越界、超宽夹回屏幕内

    let hint = SelectionOverlayLayout.operationHintFrame(textSize: CGSize(width: 300, height: 14), bounds: bounds)
    tb.expectEqual(hint.width, 300 + SelectionOverlayLayout.operationHintPaddingH * 2,
                   "操作提示宽度 = 文字宽 + 左右内边距")
    tb.expectEqual(hint.height, SelectionOverlayLayout.operationHintHeight, "操作提示高度固定")
    tb.expectEqual(hint.midX, bounds.midX, "操作提示水平居中")
    tb.expectEqual(hint.minY, bounds.minY + SelectionOverlayLayout.operationHintBottomGap, "操作提示贴屏幕底部留间距")
    let wideHint = SelectionOverlayLayout.operationHintFrame(textSize: CGSize(width: 2000, height: 14), bounds: bounds)
    tb.expect(wideHint.minX >= bounds.minX + SelectionOverlayLayout.operationHintEdge - 0.001
              && wideHint.maxX <= bounds.maxX - SelectionOverlayLayout.operationHintEdge + 0.001,
              "超宽操作提示夹回屏幕内不越界")
    let smallBounds = CGRect(x: 0, y: 0, width: 200, height: 120)
    let smallHint = SelectionOverlayLayout.operationHintFrame(textSize: CGSize(width: 500, height: 14), bounds: smallBounds)
    tb.expect(smallBounds.contains(smallHint), "小屏下操作提示仍完整落在屏幕内")

    // MARK: 5) 不可用轻提示 toast：顶部居中、宽度随文字、不越界

    let toast = SelectionOverlayLayout.toastFrame(textSize: CGSize(width: 160, height: 14), bounds: bounds)
    tb.expectEqual(toast.width, 160 + SelectionOverlayLayout.toastPaddingH * 2, "toast 宽度 = 文字宽 + 左右内边距")
    tb.expectEqual(toast.height, SelectionOverlayLayout.toastHeight, "toast 高度固定")
    tb.expectEqual(toast.midX, bounds.midX, "toast 水平居中")
    tb.expect(toast.maxY <= bounds.maxY - SelectionOverlayLayout.toastTopGap + 0.001, "toast 距顶部留出间距")
    let wideToast = SelectionOverlayLayout.toastFrame(textSize: CGSize(width: 2000, height: 14), bounds: bounds)
    tb.expect(wideToast.minX >= bounds.minX && wideToast.maxX <= bounds.maxX, "超宽 toast 夹回屏幕内不越界")

    // MARK: 4.8) 选区分辨率文本（尺寸角标 / 分辨率角标 / 复制分辨率共用口径）
    tb.expectEqual(SelectionResolution.text(width: 960, height: 540, scale: 2), "1920 × 1080", "2x 屏：960×540 点 → 1920 × 1080")
    tb.expectEqual(SelectionResolution.text(width: 333.5, height: 100, scale: 2), "667 × 200", "像素向下取整（与尺寸角标一致）")
    tb.expect(SelectionResolution.text(width: 0, height: 100, scale: 2) == nil, "零宽 → nil")
    tb.expect(SelectionResolution.text(width: .nan, height: 100, scale: 2) == nil, "NaN → nil")
    tb.expect(SelectionResolution.text(width: 100, height: 100, scale: 0) == nil, "scale 0 → nil")
    tb.expectEqual(SelectionResolution.text(width: 100, height: 200, scale: 1), "100 × 200", "1x 屏原样")
    let resolutionBadge = SelectionOverlayLayout.sizeBadgeFrame(textSize: CGSize(width: 220, height: 14),
                                                               selection: selection, bounds: bounds)
    tb.expect(bounds.contains(resolutionBadge), "分辨率角标（文字更长）仍夹在屏幕内")

    // MARK: 6) 快捷键速查浮层：卡片式分组（每个页面一张卡）、两列排布、键帽条目都在面板内不重叠

    let catalogCards = ShortcutHelpCatalog.cards()
    let help = ShortcutHelpLayoutBuilder.layout(in: bounds)
    tb.expectEqual(help.panel.midX, bounds.midX, "速查面板水平居中")
    tb.expectEqual(help.panel.midY, bounds.midY, "速查面板垂直居中")
    tb.expect(help.panel.width <= ShortcutHelpLayoutBuilder.panelWidth, "速查面板不超过最大宽度")
    tb.expectEqual(help.cards.count, catalogCards.count, "速查卡片数 = 内容目录卡片数")
    tb.expect(help.cards.allSatisfy { help.panel.contains($0.frame) }, "所有卡片都在面板内")
    for (i, a) in help.cards.enumerated() {
        for b in help.cards[(i + 1)...] {
            tb.expect(!a.frame.intersects(b.frame), "速查卡片互不重叠（\(a.card.id) / \(b.card.id)）")
        }
    }
    let helpEntries = help.cards.flatMap { $0.items.map(\.entry) }
    tb.expectEqual(helpEntries.count, catalogCards.reduce(0) { $0 + $1.entries.count }, "速查条目数 = 目录条目总数")
    for card in help.cards {
        tb.expect(help.panel.contains(card.titleRect), "卡片标题在面板内（\(card.card.id)）")
        tb.expect(help.panel.contains(card.iconRect), "卡片图标在面板内（\(card.card.id)）")
        tb.expect(!card.titleRect.intersects(card.iconRect), "卡片图标与标题不重叠（\(card.card.id)）")
        for item in card.items {
            tb.expect(card.frame.contains(item.chipRect), "条目在卡片内（\(card.card.id) / \(item.entry.title)）")
            tb.expect(!item.keyRect.intersects(item.titleRect), "键帽与说明不重叠（\(item.entry.title)）")
            tb.expect(item.titleRect.width > 0, "说明有可用宽度（\(item.entry.title)）")
        }
        for (i, a) in card.items.enumerated() {
            for b in card.items[(i + 1)...] {
                tb.expect(!a.chipRect.intersects(b.chipRect), "条目互不重叠（\(a.entry.title) / \(b.entry.title)）")
            }
        }
    }
    // 每个页面都要给出：遮罩工具 / 遮罩操作 / 遮罩微调 / 数值输入 / 文字编辑 / 贴图 / 历史 / 录制控制条 / 录屏预览与裁剪 / OCR / 取色
    let cardIDs = Set(catalogCards.map(\.id))
    for required in ["tools", "actions", "mask", "numeric", "text", "pin", "history", "record", "preview", "ocr", "color"] {
        tb.expect(cardIDs.contains(required), "速查目录包含页面分组：\(required)")
    }
    tb.expect(Set(catalogCards.map(\.id)).count == catalogCards.count, "速查卡片 id 不重复")
    tb.expect(catalogCards.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty && !$0.entries.isEmpty }, "卡片有标题 / 图标 / 条目")
    tb.expect(catalogCards.flatMap(\.entries).allSatisfy { !$0.title.isEmpty && !$0.keys.isEmpty }, "每条都有说明和键位")
    // 遮罩的工具 / 操作两条卡片必须把全部命令都列出来（不重不漏）
    let toolCard = catalogCards.first { $0.id == "tools" }
    let actionCard = catalogCards.first { $0.id == "actions" }
    tb.expectEqual(toolCard?.entries.count, SelectionShortcuts.toolCommands.count, "速查列出全部工具命令")
    tb.expectEqual(actionCard?.entries.count, SelectionShortcuts.actionCommands.count, "速查列出全部操作命令")
    tb.expectEqual(Set((toolCard?.entries ?? []).map(\.keys)).count, SelectionShortcuts.toolCommands.count, "工具键位不重复")
    tb.expectEqual(Set((actionCard?.entries ?? []).map(\.keys)).count, SelectionShortcuts.actionCommands.count, "操作键位不重复")
    tb.expect(help.panel.contains(help.titleRect), "速查标题在面板内")
    tb.expect(help.panel.contains(help.footerRect), "速查底部提示在面板内")
    let compact = ShortcutHelpLayoutBuilder.layout(in: CGRect(x: 0, y: 0, width: 320, height: 260))
    tb.expect(compact.panel.width <= 320 && compact.panel.height <= 260, "小窗口下速查面板不超出屏幕")
    tb.expect(compact.panel.width > 0 && compact.panel.height > 0, "小窗口下速查面板尺寸仍为正")

    // MARK: 7) 工具栏悬停说明气泡：默认贴按钮上方、放不下翻下方、左右 / 上下夹在屏幕内

    let anchor = CGRect(x: 400, y: 300, width: 44, height: 24)
    let bubble = SelectionToolbarHoverLayout.bubbleFrame(
        textSize: CGSize(width: 120, height: 30), anchor: anchor, bounds: bounds)
    tb.expectEqual(bubble.width, 120 + SelectionToolbarHoverLayout.paddingH * 2,
                 "气泡宽度 = 文本宽 + 左右内边距")
    tb.expectEqual(bubble.height, 30 + SelectionToolbarHoverLayout.paddingV * 2,
                 "气泡高度 = 文本高 + 上下内边距")
    tb.expect(abs(bubble.midX - anchor.midX) < 0.001, "气泡水平居中于悬停按钮")
    tb.expect(bubble.minY >= anchor.maxY + SelectionToolbarHoverLayout.gap - 0.001,
            "默认贴在按钮上方（留 gap）")
    tb.expect(bubble.minY >= bounds.minY + SelectionToolbarHoverLayout.edge - 0.001
            && bubble.maxY <= bounds.maxY - SelectionToolbarHoverLayout.edge + 0.001,
            "气泡在屏幕上下边缘内")

    let topAnchor = CGRect(x: 400, y: 876, width: 44, height: 24)
    let topBubble = SelectionToolbarHoverLayout.bubbleFrame(
        textSize: CGSize(width: 120, height: 30), anchor: topAnchor, bounds: bounds)
    tb.expect(topBubble.maxY <= topAnchor.minY - SelectionToolbarHoverLayout.gap + 0.001,
            "上方放不下 → 翻到按钮下方")
    tb.expect(topBubble.maxY <= bounds.maxY - SelectionToolbarHoverLayout.edge + 0.001,
            "翻到下方后不越出上边界")

    let leftAnchor = CGRect(x: 2, y: 300, width: 44, height: 24)
    let leftBubble = SelectionToolbarHoverLayout.bubbleFrame(
        textSize: CGSize(width: 120, height: 30), anchor: leftAnchor, bounds: bounds)
    tb.expect(leftBubble.minX >= bounds.minX + SelectionToolbarHoverLayout.edge - 0.001,
            "锚点贴左 → 气泡夹回屏幕内")
    let rightAnchor = CGRect(x: 1420, y: 300, width: 16, height: 24)
    let rightBubble = SelectionToolbarHoverLayout.bubbleFrame(
        textSize: CGSize(width: 120, height: 30), anchor: rightAnchor, bounds: bounds)
    tb.expect(rightBubble.maxX <= bounds.maxX - SelectionToolbarHoverLayout.edge + 0.001,
            "锚点贴右 → 气泡夹回屏幕内")
    let wideBubble = SelectionToolbarHoverLayout.bubbleFrame(
        textSize: CGSize(width: 2000, height: 30), anchor: anchor, bounds: bounds)
    tb.expect(wideBubble.width <= bounds.width - SelectionToolbarHoverLayout.edge * 2,
            "超宽文本气泡被夹在屏幕内")
    tb.expect(wideBubble.minX >= bounds.minX && wideBubble.maxX <= bounds.maxX, "超宽气泡不越界")

    if tb.failures == 0 {
        print("✅ SelectionOverlayLayout \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionOverlayLayout \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
