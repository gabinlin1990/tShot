import CoreGraphics

/// OCR 结果面板（原文主面板 / 旁边的译文浮窗）底部按钮条的尺寸与纯几何计算（可单测）。
/// 主面板与译文浮窗共用同一套边距 / 按钮宽高 / 间距，保证两个浮窗的按钮条看起来一致。
enum OCRPanelButtonBar {
    /// 内容区四周留白
    static let margin: CGFloat = 12
    /// 按钮高度
    static let buttonHeight: CGFloat = 28
    /// 按钮宽度（各按钮同宽）
    static let buttonWidth: CGFloat = 84
    /// 相邻按钮间距
    static let buttonGap: CGFloat = 8
    /// 译文浮窗里方向下拉的最小宽度（再窄就放不下「简体中文 → English」）
    static let directionPopUpMinWidth: CGFloat = 120

    /// 放得下 `buttonCount` 个可见按钮时按钮条所需的最小宽度：左右边距 + 各按钮宽 + 相邻间距
    static func minimumWidth(buttonCount: Int) -> CGFloat {
        guard buttonCount > 0 else { return margin * 2 }
        return margin * 2
            + CGFloat(buttonCount) * buttonWidth
            + CGFloat(buttonCount - 1) * buttonGap
    }

    /// 主面板按钮条最小宽度：「关闭」「复制」常驻，翻译开关 / 精确识别 / 取消（两段式等精确档时可点）/ 打开链接按需显示；
    /// 固定区域开启时按钮条上方多一行「重新识别 / 重选区域」两个动作按钮，最小宽度至少放得下它们
    static func mainPanelMinimumWidth(showsTranslateToggle: Bool,
                                      showsRefine: Bool,
                                      showsOpenLink: Bool,
                                      showsCancel: Bool = false,
                                      showsFixedRegionActions: Bool = false) -> CGFloat {
        var count = 2
        if showsTranslateToggle { count += 1 }
        if showsRefine { count += 1 }
        if showsCancel { count += 1 }
        if showsOpenLink { count += 1 }
        let barWidth = minimumWidth(buttonCount: count)
        guard showsFixedRegionActions else { return barWidth }
        return max(barWidth, minimumWidth(buttonCount: fixedRegionActionCount))
    }

    /// 固定区域动作行的按钮个数（「重新识别」+「重选区域」）
    static let fixedRegionActionCount = 2

    /// 译文浮窗按钮条最小宽度：「复制」常驻，方向下拉 / 「重试」按需显示
    static func translationPanelMinimumWidth(showsDirectionPopUp: Bool,
                                             showsRetry: Bool) -> CGFloat {
        var width = margin * 2 + buttonWidth
        if showsRetry { width += buttonGap + buttonWidth }
        if showsDirectionPopUp { width += buttonGap + directionPopUpMinWidth }
        return width
    }

    /// 按钮条的 x 坐标，**从右往左**排（下标 0 = 最右边那个按钮，贴右边距）。
    /// 面板宽度不小于 `minimumWidth(buttonCount:)` 时相邻按钮间距恒为 `buttonGap`（不会重叠，最左按钮贴左边距）。
    static func originsFromRight(buttonCount: Int, panelWidth: CGFloat) -> [CGFloat] {
        (0..<max(buttonCount, 0)).map { index in
            panelWidth - margin - buttonWidth - CGFloat(index) * (buttonWidth + buttonGap)
        }
    }
}

/// 结果面板顶部开关（复选框）网格的纯几何：2 列，按数量自动换行（6 个开关 = 3 行）
enum OCRPanelOptionsLayout {
    /// 每行几个开关
    static let columns = 2
    /// 单个开关（复选框）高度
    static let checkboxHeight: CGFloat = 20
    /// 行间距
    static let rowGap: CGFloat = 4
    /// 列间距
    static let columnGap: CGFloat = 8
    /// 每列最小宽度（再窄文字就放不下）
    static let minimumColumnWidth: CGFloat = 112

    /// 行数（0 个开关 = 0 行）
    static func rowCount(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (count + columns - 1) / columns
    }

    /// 网格总高度
    static func height(count: Int) -> CGFloat {
        let rows = rowCount(count: count)
        guard rows > 0 else { return 0 }
        return CGFloat(rows) * checkboxHeight + CGFloat(rows - 1) * rowGap
    }

    /// 网格所需最小面板宽度（左右边距 + 两列最小宽 + 列间距）
    static func minimumWidth() -> CGFloat {
        OCRPanelButtonBar.margin * 2
            + CGFloat(columns) * minimumColumnWidth
            + CGFloat(columns - 1) * columnGap
    }

    // MARK: 标点快捷按钮行（英文标点 / 中文标点）

    /// 标点快捷按钮高度（比底部主按钮矮一点，更紧凑）
    static let actionRowHeight: CGFloat = 24
    /// 标点快捷按钮行与上方开关网格的间距
    static let actionRowGap: CGFloat = 6
    /// 标点快捷按钮个数（英文标点 / 中文标点）
    static let actionButtonCount = 2

    /// 标点快捷按钮的 frame（与开关网格同一套列宽：2 列等宽）
    static func actionRowFrames(count: Int, panelWidth: CGFloat, topY: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let margin = OCRPanelButtonBar.margin
        let totalWidth = max(0, panelWidth - margin * 2)
        let cellWidth = max(0, (totalWidth - CGFloat(columns - 1) * columnGap) / CGFloat(columns))
        return (0..<count).map { index in
            let row = index / columns
            let column = index % columns
            let x = margin + CGFloat(column) * (cellWidth + columnGap)
            let y = topY - actionRowHeight - CGFloat(row) * (actionRowHeight + rowGap)
            return CGRect(x: x, y: y, width: cellWidth, height: actionRowHeight)
        }
    }

    /// 每个开关的 frame（面板内容区坐标，原点左下）；`topY` = 网格顶部 y
    static func frames(count: Int, panelWidth: CGFloat, topY: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let margin = OCRPanelButtonBar.margin
        let totalWidth = max(0, panelWidth - margin * 2)
        let cellWidth = max(0, (totalWidth - CGFloat(columns - 1) * columnGap) / CGFloat(columns))
        let rows = rowCount(count: count)
        let bottomY = topY - height(count: count)
        return (0..<count).map { index in
            let row = index / columns
            let column = index % columns
            let x = margin + CGFloat(column) * (cellWidth + columnGap)
            let y = bottomY + CGFloat(rows - 1 - row) * (checkboxHeight + rowGap)
            return CGRect(x: x, y: y, width: cellWidth, height: checkboxHeight)
        }
    }
}

/// 译文浮窗的定位（纯几何）：优先贴主面板右侧（间距 8pt、顶部对齐）；
/// 右侧放不下贴左侧；两侧都放不下就放主面板正下方左对齐。结果统一夹在屏幕可见范围内。
enum OCRTranslationPanelPlacement {
    /// 译文浮窗与主面板之间的间距
    static let gap: CGFloat = 8

    /// 按当前屏幕 / 主面板 frame 算译文浮窗的 frame
    static func frame(size: CGSize,
                      mainPanelFrame: CGRect,
                      visibleFrame: CGRect,
                      gap: CGFloat = OCRTranslationPanelPlacement.gap) -> CGRect {
        CGRect(origin: origin(size: size, mainPanelFrame: mainPanelFrame,
                              visibleFrame: visibleFrame, gap: gap),
               size: size)
    }

    /// 译文浮窗左下角原点（macOS 屏幕坐标，原点在左下）
    static func origin(size: CGSize,
                       mainPanelFrame: CGRect,
                       visibleFrame: CGRect,
                       gap: CGFloat = OCRTranslationPanelPlacement.gap) -> CGPoint {
        // 竖直方向与主面板顶部对齐，再夹进屏幕（主面板贴顶 / 浮窗比屏幕高都不会跑出去）
        let topAlignedY = clamp(mainPanelFrame.maxY - size.height,
                                lower: visibleFrame.minY,
                                upper: visibleFrame.maxY - size.height)

        // 优先贴右侧
        let rightX = mainPanelFrame.maxX + gap
        if rightX + size.width <= visibleFrame.maxX {
            return CGPoint(x: max(rightX, visibleFrame.minX), y: topAlignedY)
        }
        // 右侧放不下 → 贴左侧
        let leftX = mainPanelFrame.minX - gap - size.width
        if leftX >= visibleFrame.minX {
            return CGPoint(x: leftX, y: topAlignedY)
        }
        // 两侧都放不下 → 主面板正下方左对齐
        let belowY = mainPanelFrame.minY - gap - size.height
        return CGPoint(x: clamp(mainPanelFrame.minX,
                                lower: visibleFrame.minX,
                                upper: visibleFrame.maxX - size.width),
                       y: clamp(belowY,
                                lower: visibleFrame.minY,
                                upper: visibleFrame.maxY - size.height))
    }

    /// 把值夹在 [lower, upper]；upper < lower（浮窗比屏幕还大）时取 lower
    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard upper >= lower else { return lower }
        return min(max(value, lower), upper)
    }
}
