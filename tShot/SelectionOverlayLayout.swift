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
        let width = textSize.width + badgePaddingH * 2
        let height = badgeHeight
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
}
