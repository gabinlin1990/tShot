import Cocoa

/// 遮罩上的小挂件布局（纯几何，可单测）：实时尺寸角标的位置。
enum SelectionOverlayLayout {
    /// 尺寸角标高度
    static let badgeHeight: CGFloat = 18
    /// 尺寸角标左右内边距
    static let badgePaddingH: CGFloat = 6
    /// 角标与选区之间的距离
    static let badgeGap: CGFloat = 6
    /// 角标与屏幕边缘的最小距离
    static let badgeEdge: CGFloat = 4

    /// 尺寸角标 frame：
    /// 1. 默认在选区**下方**居中；下边放不下就换到选区**上方**；
    /// 2. 会盖住 `avoiding`（一般是工具栏）时在上下两个候选里挑不打架的那个；
    /// 3. 最后夹在 bounds 内，绝不越界。
    static func sizeBadgeFrame(textSize: CGSize,
                               selection: CGRect,
                               bounds: CGRect,
                               avoiding: CGRect? = nil) -> CGRect {
        let size = CGSize(width: textSize.width + badgePaddingH * 2, height: badgeHeight)
        return floatingFrame(size: size, selection: selection, bounds: bounds, avoiding: avoiding)
    }

    /// 选区数值输入面板的定位：与尺寸角标同一套规则（选区下方居中 → 放不下翻上方 → 避开 `avoiding`
    /// 一般是工具栏 → 最后夹在 bounds 内），所以面板不会盖住选区，也不遮挡工具栏。
    static func numericPanelFrame(size: CGSize,
                                  selection: CGRect,
                                  bounds: CGRect,
                                  avoiding: CGRect? = nil) -> CGRect {
        floatingFrame(size: size, selection: selection, bounds: bounds, avoiding: avoiding)
    }

    /// 贴选区上 / 下方居中的浮层（尺寸角标、数值输入面板共用）
    private static func floatingFrame(size: CGSize,
                                      selection: CGRect,
                                      bounds: CGRect,
                                      avoiding: CGRect?) -> CGRect {
        let width = size.width
        let height = size.height
        let x = min(max(selection.midX - width / 2, bounds.minX + badgeEdge),
                    max(bounds.maxX - badgeEdge - width, bounds.minX + badgeEdge))

        let below = selection.minY - badgeGap - height
        let above = selection.maxY + badgeGap
        // 下方到底了就先放上方
        let order: [CGFloat] = below >= bounds.minY + badgeEdge ? [below, above] : [above, below]

        var y = order[0]
        if let avoid = avoiding, !avoid.isNull {
            for candidate in order
            where !CGRect(x: x, y: candidate, width: width, height: height).intersects(avoid) {
                y = candidate
                break
            }
        }
        y = min(max(y, bounds.minY + badgeEdge), max(bounds.maxY - badgeEdge - height, bounds.minY + badgeEdge))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - 整图变换状态角标（旋转 / 翻转）

    /// 变换角标 frame：贴选区**左上角内侧**（一眼看出「这张导出会转 / 会翻」），夹在视图内。
    static func transformBadgeFrame(textSize: CGSize,
                                    selection: CGRect,
                                    bounds: CGRect) -> CGRect {
        let width = textSize.width + badgePaddingH * 2
        let height = badgeHeight
        let maxX = max(bounds.maxX - badgeEdge - width, bounds.minX + badgeEdge)
        let minY = bounds.minY + badgeEdge
        let maxY = max(bounds.maxY - badgeEdge - height, minY)
        let x = min(max(selection.minX + badgeGap, bounds.minX + badgeEdge), maxX)
        let y = min(max(selection.maxY - badgeGap - height, minY), maxY)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - 遮罩常驻操作提示（底部居中小胶囊）

    static let operationHintHeight: CGFloat = 32
    static let operationHintPaddingH: CGFloat = 16
    static let operationHintBottomGap: CGFloat = 24
    static let operationHintEdge: CGFloat = 12
    /// 键帽内边距 / 圆角（键名画成小圆角块，比纯文字更显眼）
    static let operationHintKeyPaddingH: CGFloat = 5
    static let operationHintKeyPaddingV: CGFloat = 3
    static let operationHintKeyCornerRadius: CGFloat = 5

    /// 常驻操作提示 frame：屏幕底部居中、距底边留 `operationHintBottomGap`，超宽夹回屏幕内
    static func operationHintFrame(textSize: CGSize, bounds: CGRect) -> CGRect {
        let maxWidth = max(bounds.width - operationHintEdge * 2, 0)
        let width = min(textSize.width + operationHintPaddingH * 2, maxWidth)
        let height = operationHintHeight
        let x = min(max(bounds.midX - width / 2, bounds.minX + operationHintEdge),
                    max(bounds.maxX - operationHintEdge - width, bounds.minX + operationHintEdge))
        let y = min(max(bounds.minY + operationHintBottomGap, bounds.minY + badgeEdge),
                    max(bounds.maxY - badgeEdge - height, bounds.minY + badgeEdge))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - 快捷键不可用轻提示（顶部居中小胶囊）

    static let toastHeight: CGFloat = 28
    static let toastPaddingH: CGFloat = 12
    static let toastTopGap: CGFloat = 24

    static func toastFrame(textSize: CGSize, bounds: CGRect) -> CGRect {
        let maxWidth = max(bounds.width - badgeEdge * 2, 0)
        let width = min(textSize.width + toastPaddingH * 2, maxWidth)
        let height = toastHeight
        let x = min(max(bounds.midX - width / 2, bounds.minX + badgeEdge),
                    max(bounds.maxX - badgeEdge - width, bounds.minX + badgeEdge))
        let y = min(max(bounds.maxY - toastTopGap - height, bounds.minY + badgeEdge),
                    max(bounds.maxY - badgeEdge - height, bounds.minY + badgeEdge))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 选区数值输入面板的布局（纯几何，可单测）：
/// 一行四个「标签 + 输入框」（宽 / 高 / X / Y），面板复用尺寸角标那套定位（贴选区下方、
/// 放不下翻上方、避开工具栏、夹在屏幕内）→ 不遮挡选区。
struct SelectionNumericEditLayout {
    struct Item: Equatable {
        let field: SelectionNumericEdit.Field
        let labelRect: CGRect
        let fieldRect: CGRect
    }

    static let paddingH: CGFloat = 8
    static let paddingV: CGFloat = 5
    static let labelWidth: CGFloat = 14
    static let labelFieldGap: CGFloat = 2
    static let fieldWidth: CGFloat = 52
    static let fieldHeight: CGFloat = 20
    static let itemGap: CGFloat = 8

    let panel: CGRect
    let items: [Item]

    /// 面板首选尺寸（内容刚好放下；位置交给 `SelectionOverlayLayout.numericPanelFrame`）
    static var preferredSize: CGSize {
        let count = CGFloat(SelectionNumericEdit.Field.allCases.count)
        let itemWidth = labelWidth + labelFieldGap + fieldWidth
        let width = paddingH * 2 + count * itemWidth + max(count - 1, 0) * itemGap
        return CGSize(width: width, height: paddingV * 2 + fieldHeight)
    }

    static func make(selection: CGRect,
                     bounds: CGRect,
                     avoiding: CGRect? = nil) -> SelectionNumericEditLayout {
        let panel = SelectionOverlayLayout.numericPanelFrame(size: preferredSize,
                                                             selection: selection,
                                                             bounds: bounds,
                                                             avoiding: avoiding)
        var items: [Item] = []
        var x = panel.minX + paddingH
        let y = panel.minY + paddingV
        for field in SelectionNumericEdit.Field.allCases {
            let labelRect = CGRect(x: x, y: y, width: labelWidth, height: fieldHeight)
            let fieldRect = CGRect(x: labelRect.maxX + labelFieldGap, y: y,
                                   width: fieldWidth, height: fieldHeight)
            items.append(Item(field: field, labelRect: labelRect, fieldRect: fieldRect))
            x = fieldRect.maxX + itemGap
        }
        return SelectionNumericEditLayout(panel: panel, items: items)
    }

    /// 某个字段的输入框（编辑 / 焦点定位用）
    func item(for field: SelectionNumericEdit.Field) -> Item? {
        items.first { $0.field == field }
    }
}

/// 工具栏悬停说明气泡的布局（纯几何，可单测）：
/// 贴在悬停按钮上方居中；上方放不下翻到下方；左右 / 上下都夹在屏幕内。
/// 遮罩是 screenSaver 层级，系统 NSView.toolTip 会被压在下面看不见，所以改由遮罩自绘气泡。
enum SelectionToolbarHoverLayout {
    static let paddingH: CGFloat = 8
    static let paddingV: CGFloat = 6
    static let gap: CGFloat = 6
    static let edge: CGFloat = 8
    /// 文本最大排版宽度（超出自动换行，气泡宽度不超过此值 + 内边距）
    static let maxTextWidth: CGFloat = 260
    static let maxLines: Int = 3

    static func bubbleFrame(textSize: CGSize, anchor: CGRect, bounds: CGRect) -> CGRect {
        let maxWidth = max(bounds.width - edge * 2, 0)
        let width = min(max(textSize.width, 0) + paddingH * 2, maxWidth)
        let height = max(textSize.height, 0) + paddingV * 2
        let centeredX = anchor.midX - width / 2
        let x = min(max(centeredX, bounds.minX + edge),
                    max(bounds.maxX - edge - width, bounds.minX + edge))

        let above = anchor.maxY + gap
        let below = anchor.minY - gap - height
        let y: CGFloat
        if above + height <= bounds.maxY - edge {
            y = above
        } else if below >= bounds.minY + edge {
            y = below
        } else {
            y = min(max(above, bounds.minY + edge),
                    max(bounds.maxY - edge - height, bounds.minY + edge))
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 选区像素分辨率（尺寸角标 / 分辨率角标 / 复制分辨率共用同一口径）：
/// 像素 = 视图点 × backingScaleFactor，向下取整；非有限 / 非正输入 → nil。
enum SelectionResolution {
    static func pixelSize(width: CGFloat, height: CGFloat, scale: CGFloat) -> (width: Int, height: Int)? {
        guard width.isFinite, height.isFinite, scale.isFinite, width > 0, height > 0, scale > 0 else { return nil }
        let w = Int(width * scale)
        let h = Int(height * scale)
        return w > 0 && h > 0 ? (w, h) : nil
    }

    /// 「1920 × 1080」；非法输入 → nil
    static func text(width: CGFloat, height: CGFloat, scale: CGFloat) -> String? {
        guard let size = pixelSize(width: width, height: height, scale: scale) else { return nil }
        return "\(size.width) × \(size.height)"
    }
}

/// 快捷键速查浮层布局（纯几何，可单测）：卡片式分组（每个「页面 / 场景」一张圆角卡片，
/// 卡片内两列「键帽 + 说明」条目），两列等高排布 + 顶部标题 + 底部关闭提示。
struct ShortcutHelpLayout {
    struct Item {
        let entry: ShortcutHelpEntry
        /// 整个条目（键帽 + 说明）可占的格子
        let chipRect: CGRect
        /// 键帽（白色圆角块）
        let keyRect: CGRect
        /// 说明文字
        let titleRect: CGRect
    }

    struct Card {
        let card: ShortcutHelpCard
        let frame: CGRect
        let iconRect: CGRect
        let titleRect: CGRect
        let items: [Item]
    }

    let panel: CGRect
    let titleRect: CGRect
    let cards: [Card]
    let footerRect: CGRect
}

enum ShortcutHelpLayoutBuilder {
    static let panelWidth: CGFloat = 840
    static let padding: CGFloat = 18
    static let titleHeight: CGFloat = 24
    static let footerHeight: CGFloat = 16
    static let edge: CGFloat = 24
    static let columnGap: CGFloat = 12
    static let cardGap: CGFloat = 10
    static let cardPadding: CGFloat = 10
    static let cardTitleHeight: CGFloat = 18
    static let cardTitleGap: CGFloat = 4
    static let rowHeight: CGFloat = 22
    static let chipGap: CGFloat = 8
    static let entriesPerRow = 2
    static let keyHeight: CGFloat = 18
    static let keyPaddingH: CGFloat = 6
    static let keyMinWidth: CGFloat = 22
    static let keyTitleGap: CGFloat = 6
    static let iconSize: CGFloat = 13
    static let iconTitleGap: CGFloat = 5

    static let keyFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
    static let entryFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    static let cardTitleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let helpTitleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let helpFooterFont = NSFont.systemFont(ofSize: 11, weight: .regular)

    /// 一张卡片的高度：上下内边距 + 标题行 + 间距 + 条目行数（每行两个）× 行高
    static func cardHeight(entriesCount: Int) -> CGFloat {
        let rows = (entriesCount + entriesPerRow - 1) / entriesPerRow
        return cardPadding * 2 + cardTitleHeight + cardTitleGap + CGFloat(rows) * rowHeight
    }

    static func layout(in bounds: CGRect,
                       cards: [ShortcutHelpCard] = ShortcutHelpCatalog.cards()) -> ShortcutHelpLayout {
        let width = min(panelWidth, max(bounds.width - edge * 2, 240))
        let contentWidth = max(width - padding * 2, 0)
        let cardWidth = max((contentWidth - columnGap) / 2, 0)

        // 两列等高排布：每张卡放进当前较矮的那一列（保持目录顺序）
        var columnHeights: [CGFloat] = [0, 0]
        var assignments: [(index: Int, column: Int, offset: CGFloat)] = []
        for (index, card) in cards.enumerated() {
            let column = columnHeights[0] <= columnHeights[1] ? 0 : 1
            assignments.append((index, column, columnHeights[column]))
            columnHeights[column] += cardHeight(entriesCount: card.entries.count) + cardGap
        }
        let cardsHeight = max((columnHeights.max() ?? 0) - (cards.isEmpty ? 0 : cardGap), 0)
        let desiredHeight = padding * 2 + titleHeight + 8 + cardsHeight + 10 + footerHeight
        let height = min(desiredHeight, max(bounds.height - edge * 2, 120))
        let panel = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                           width: width, height: height)

        let contentX = panel.minX + padding
        let top = panel.maxY - padding
        let titleRect = CGRect(x: contentX, y: top - titleHeight, width: contentWidth, height: titleHeight)
        let cardsTop = titleRect.minY - 8
        let footerRect = CGRect(x: contentX, y: panel.minY + padding,
                                width: contentWidth, height: footerHeight)

        var outCards: [ShortcutHelpLayout.Card] = []
        for assignment in assignments {
            let card = cards[assignment.index]
            let cardX = contentX + CGFloat(assignment.column) * (cardWidth + columnGap)
            let cardHeight = Self.cardHeight(entriesCount: card.entries.count)
            let frame = CGRect(x: cardX, y: cardsTop - assignment.offset - cardHeight,
                               width: cardWidth, height: cardHeight)
            let titleTop = frame.maxY - cardPadding - cardTitleHeight
            let iconRect = CGRect(x: frame.minX + cardPadding,
                                  y: titleTop + (cardTitleHeight - iconSize) / 2,
                                  width: iconSize, height: iconSize)
            let titleRect = CGRect(x: iconRect.maxX + iconTitleGap, y: titleTop,
                                   width: max(frame.width - cardPadding * 2 - iconSize - iconTitleGap, 0),
                                   height: cardTitleHeight)
            let chipWidth = max((frame.width - cardPadding * 2 - chipGap) / CGFloat(entriesPerRow), 0)
            var items: [ShortcutHelpLayout.Item] = []
            for (i, entry) in card.entries.enumerated() {
                let row = i / entriesPerRow
                let column = i % entriesPerRow
                let chipX = frame.minX + cardPadding + CGFloat(column) * (chipWidth + chipGap)
                let chipTop = titleRect.minY - cardTitleGap - CGFloat(row) * rowHeight
                let chipRect = CGRect(x: chipX, y: chipTop - rowHeight, width: chipWidth, height: rowHeight)
                let keySize = (entry.keys as NSString).size(withAttributes: [.font: keyFont])
                let keyWidth = min(max(ceil(keySize.width) + keyPaddingH * 2, keyMinWidth), chipWidth)
                let keyRect = CGRect(x: chipRect.minX, y: chipRect.midY - keyHeight / 2,
                                     width: keyWidth, height: keyHeight)
                let titleX = keyRect.maxX + keyTitleGap
                let titleRect = CGRect(x: titleX, y: chipRect.minY,
                                       width: max(chipRect.maxX - titleX, 0), height: chipRect.height)
                items.append(ShortcutHelpLayout.Item(entry: entry, chipRect: chipRect,
                                                     keyRect: keyRect, titleRect: titleRect))
            }
            outCards.append(ShortcutHelpLayout.Card(card: card, frame: frame, iconRect: iconRect,
                                                    titleRect: titleRect, items: items))
        }
        return ShortcutHelpLayout(panel: panel, titleRect: titleRect, cards: outCards, footerRect: footerRect)
    }
}
