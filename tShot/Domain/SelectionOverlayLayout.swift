import CoreGraphics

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

/// 快捷键速查浮层布局（纯几何，可单测）：居中两列（左工具 / 右操作）+ 标题 + 底部关闭提示。
struct ShortcutHelpLayout {
    struct Row {
        let command: SelectionShortcuts.Command
        let titleRect: CGRect
        let keyRect: CGRect
    }

    let panel: CGRect
    let titleRect: CGRect
    let leftHeaderRect: CGRect
    let rightHeaderRect: CGRect
    let rows: [Row]
    let footerRect: CGRect
}

enum ShortcutHelpLayoutBuilder {
    static let panelWidth: CGFloat = 620
    static let padding: CGFloat = 20
    static let titleHeight: CGFloat = 24
    static let headerHeight: CGFloat = 18
    static let rowHeight: CGFloat = 24
    static let columnGap: CGFloat = 28
    static let footerHeight: CGFloat = 18
    static let edge: CGFloat = 24
    static let keyColumnWidth: CGFloat = 86
    static let titleKeyGap: CGFloat = 8

    static let leftCommands: [SelectionShortcuts.Command] = SelectionShortcuts.toolCommands
    static let rightCommands: [SelectionShortcuts.Command] = SelectionShortcuts.actionCommands

    static func layout(in bounds: CGRect) -> ShortcutHelpLayout {
        let maxRows = max(leftCommands.count, rightCommands.count)
        let contentHeight = titleHeight + 6 + headerHeight + 4 + CGFloat(maxRows) * rowHeight + 12 + footerHeight
        let desiredHeight = padding * 2 + contentHeight
        let width = min(panelWidth, max(bounds.width - edge * 2, 240))
        let height = min(desiredHeight, max(bounds.height - edge * 2, 120))
        let panel = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                           width: width, height: height)

        let contentX = panel.minX + padding
        let contentWidth = max(panel.width - padding * 2, 0)
        let columnWidth = max((contentWidth - columnGap) / 2, 0)
        let top = panel.maxY - padding
        let titleRect = CGRect(x: contentX, y: top - titleHeight, width: contentWidth, height: titleHeight)
        let headerY = titleRect.minY - 6 - headerHeight
        let leftHeaderRect = CGRect(x: contentX, y: headerY, width: columnWidth, height: headerHeight)
        let rightX = contentX + columnWidth + columnGap
        let rightHeaderRect = CGRect(x: rightX, y: headerY, width: columnWidth, height: headerHeight)

        let rowsTop = headerY - 4
        var rows: [ShortcutHelpLayout.Row] = []
        func appendRows(_ commands: [SelectionShortcuts.Command], columnX: CGFloat) {
            for (index, command) in commands.enumerated() {
                let rowRect = CGRect(x: columnX,
                                     y: rowsTop - CGFloat(index + 1) * rowHeight,
                                     width: columnWidth, height: rowHeight)
                let keyWidth = min(keyColumnWidth, columnWidth)
                let keyRect = CGRect(x: rowRect.maxX - keyWidth, y: rowRect.minY,
                                     width: keyWidth, height: rowRect.height)
                let titleWidth = max(columnWidth - keyWidth - titleKeyGap, 0)
                let titleRect = CGRect(x: rowRect.minX, y: rowRect.minY, width: titleWidth, height: rowRect.height)
                rows.append(ShortcutHelpLayout.Row(command: command, titleRect: titleRect, keyRect: keyRect))
            }
        }
        appendRows(leftCommands, columnX: contentX)
        appendRows(rightCommands, columnX: rightX)

        let footerRect = CGRect(x: contentX, y: panel.minY + padding,
                                width: contentWidth, height: footerHeight)
        return ShortcutHelpLayout(panel: panel, titleRect: titleRect,
                                  leftHeaderRect: leftHeaderRect, rightHeaderRect: rightHeaderRect,
                                  rows: rows, footerRect: footerRect)
    }
}
