import CoreGraphics

/// 全局取色遮罩上「最近取色」色块行的布局（纯逻辑，可单测）：
/// 屏幕底部居中一行小色块，点中哪个就复制哪个颜色。
enum ColorPickerOverlayLayout {
    /// 单个色块边长（点）
    static let swatchSide: CGFloat = 24
    /// 色块间距（点）
    static let swatchGap: CGFloat = 8
    /// 面板内边距（点）
    static let padding: CGFloat = 10
    /// 标题行高度（点）
    static let titleHeight: CGFloat = 14
    /// 标题与色块行的间距（点）
    static let titleGap: CGFloat = 4
    /// 面板距屏幕底边的距离（点）
    static let bottomMargin: CGFloat = 28
    /// 面板左右至少留出的边距（点）
    static let sideMargin: CGFloat = 24
    /// 最多显示几个色块（与历史条数上限一致）
    static let maxSwatches: Int = RecentColorStore.defaultMaxCount

    /// 一行「最近取色」的几何：面板 / 标题 / 各色块（视图坐标，y 向上）
    struct SwatchRow: Equatable {
        var panel: CGRect
        var title: CGRect
        var swatches: [CGRect]

        /// 点中第几个色块（nil = 没点中）
        func index(at point: CGPoint) -> Int? {
            swatches.firstIndex { $0.contains(point) }
        }
    }

    /// 底部居中的色块行；count = 0（没有历史）/ 视图无尺寸 → nil（不画）
    static func swatchRow(count: Int, in bounds: CGRect) -> SwatchRow? {
        guard count > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        // 屏幕太窄时按能放下的个数截断，保证面板不越出屏幕
        let available = max(bounds.width - sideMargin * 2, swatchSide)
        let fitting = max(Int((available + swatchGap) / (swatchSide + swatchGap)), 1)
        let visible = min(count, maxSwatches, fitting)

        let rowWidth = CGFloat(visible) * swatchSide + CGFloat(visible - 1) * swatchGap
        let panelWidth = min(rowWidth + padding * 2, max(bounds.width, 1))
        let panelHeight = padding + titleHeight + titleGap + swatchSide + padding
        let panel = CGRect(
            x: (bounds.midX - panelWidth / 2).rounded(),
            y: bounds.minY + bottomMargin,
            width: panelWidth,
            height: panelHeight
        )
        let title = CGRect(x: panel.minX + padding,
                           y: panel.maxY - padding - titleHeight,
                           width: max(panel.width - padding * 2, 0),
                           height: titleHeight)
        let swatchY = panel.minY + padding
        let startX = panel.minX + padding
        var swatches: [CGRect] = []
        swatches.reserveCapacity(visible)
        for index in 0..<visible {
            swatches.append(CGRect(x: startX + CGFloat(index) * (swatchSide + swatchGap),
                                   y: swatchY,
                                   width: swatchSide,
                                   height: swatchSide))
        }
        return SwatchRow(panel: panel, title: title, swatches: swatches)
    }
}
