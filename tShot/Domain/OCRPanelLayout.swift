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

    /// 主面板按钮条最小宽度：「关闭」「复制」「继续框选」常驻，翻译开关 / 精确识别 / 取消（两段式等精确档时可点）/ 打开链接按需显示
    static func mainPanelMinimumWidth(showsTranslateToggle: Bool,
                                      showsRefine: Bool,
                                      showsOpenLink: Bool,
                                      showsCancel: Bool = false,
                                      showsContinue: Bool = true) -> CGFloat {
        var count = 2
        if showsContinue { count += 1 }
        if showsTranslateToggle { count += 1 }
        if showsRefine { count += 1 }
        if showsCancel { count += 1 }
        if showsOpenLink { count += 1 }
        return minimumWidth(buttonCount: count)
    }

    /// 主面板常驻按钮数：关闭 + 复制 + 继续框选
    static let mainPanelPermanentButtonCount = 3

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

/// 结果面板右上角窗口控制（图钉置顶 / ⋯ 溢出菜单）的纯几何（可单测）。
enum OCRPanelHeaderLayout {
    /// 控件边长（正方形按钮）
    static let controlSize: CGFloat = 24
    /// 两控件之间的间距
    static let controlGap: CGFloat = 6
    /// 控件的垂直外边距（与左右边距一致）
    static let verticalInset: CGFloat = 6
    /// 整行高度（控件 + 上下留白）
    static let height: CGFloat = controlSize + verticalInset * 2

    /// 右上角两个控件的 frame（面板内容区坐标，原点左下；下标 0 = 图钉，下标 1 = ⋯ 最右）
    static func frames(panelWidth: CGFloat, topY: CGFloat) -> [CGRect] {
        let margin = OCRPanelButtonBar.margin
        let size = controlSize
        let y = topY - verticalInset - size
        let overflowX = panelWidth - margin - size
        let pinX = overflowX - controlGap - size
        return [
            CGRect(x: pinX, y: y, width: size, height: size),
            CGRect(x: overflowX, y: y, width: size, height: size)
        ]
    }

    /// 放得下两个控件的最小面板宽度（左右边距 + 两个控件 + 间距）
    static func minimumWidth() -> CGFloat {
        OCRPanelButtonBar.margin * 2 + controlSize * 2 + controlGap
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
