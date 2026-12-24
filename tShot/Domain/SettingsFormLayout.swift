import CoreGraphics

/// 设置页表单的纯排版模型（不碰 AppKit）：
/// 界面侧按真实字体测量每行内容需要的高度（文字换行越多行越高），这里负责
/// 「自上而下堆叠 → 分区高度 → 页面高度 → 各分区 / 各行的槽位」。
///
/// 目的：分区高度与 y 坐标不再手填常量——中英文文案长度不同、窄列换行、
/// 长说明变成三四行时，行 / 分区 / 页面自动长高，后面的内容整体下移，不会重叠或截断。
enum SettingsFormLayout {
    // MARK: - 页面级

    /// 内容区左右留白
    static let pageSideMargin: CGFloat = 24
    /// 文档顶边距
    static let pageTopMargin: CGFloat = 18
    /// 文档底边距
    static let pageBottomMargin: CGFloat = 16
    /// 页头（分区标题 + 副标题）高度
    static let pageHeaderHeight: CGFloat = 44
    /// 页头与首个分区的间距
    static let pageHeaderGap: CGFloat = 14
    /// 相邻分区的间距
    static let sectionGap: CGFloat = 20

    // MARK: - 分区级

    /// 分区标题区高度（顶部标题 + 分隔线；与 `SettingsSectionView` 绘制对齐）
    static let sectionHeaderHeight: CGFloat = 30
    /// 分区内容区上留白
    static let sectionTopPadding: CGFloat = 12
    /// 分区内容区下留白
    static let sectionBottomPadding: CGFloat = 12
    /// 相邻两行的默认间距
    static let rowSpacing: CGFloat = 10

    // MARK: - 槽位（top 均为「距上级顶边向下」的偏移，方便界面换算成 Cocoa 左下原点）

    /// 一行在分区里的占位
    struct RowSlot: Equatable {
        let top: CGFloat
        let height: CGFloat
        var bottom: CGFloat { top + height }
    }

    /// 一个分区在页面文档里的占位
    struct SectionSlot: Equatable {
        let top: CGFloat
        let height: CGFloat
        var bottom: CGFloat { top + height }
    }

    // MARK: - 计算

    /// 分区高度 = 标题区 + 上留白 + 各行高度 + 行间距 + 下留白（空分区也保留上下留白）。
    static func sectionHeight(rowHeights: [CGFloat],
                              rowSpacing: CGFloat = SettingsFormLayout.rowSpacing) -> CGFloat {
        let rowsHeight = rowHeights.reduce(0, +)
            + rowSpacing * CGFloat(max(rowHeights.count - 1, 0))
        return sectionHeaderHeight + sectionTopPadding + rowsHeight + sectionBottomPadding
    }

    /// 各行在分区内的槽位（首行顶边 = 标题区 + 上留白；每行之后留 `rowSpacing`）。
    static func rowSlots(rowHeights: [CGFloat],
                         rowSpacing: CGFloat = SettingsFormLayout.rowSpacing) -> [RowSlot] {
        var top = sectionHeaderHeight + sectionTopPadding
        return rowHeights.map { height in
            defer { top += height + rowSpacing }
            return RowSlot(top: top, height: height)
        }
    }

    /// 页面文档高度 = 顶边距 + 页头 + 页头间距 + 各分区 + 分区间距 + 底边距。
    static func pageHeight(sectionHeights: [CGFloat],
                           sectionGap: CGFloat = SettingsFormLayout.sectionGap) -> CGFloat {
        let sectionsHeight = sectionHeights.reduce(0, +)
            + sectionGap * CGFloat(max(sectionHeights.count - 1, 0))
        return pageTopMargin + pageHeaderHeight + pageHeaderGap + sectionsHeight + pageBottomMargin
    }

    /// 各分区在页面文档里的槽位（首分区顶边 = 顶边距 + 页头 + 页头间距；每分区之后留 `sectionGap`）。
    static func sectionSlots(sectionHeights: [CGFloat],
                             sectionGap: CGFloat = SettingsFormLayout.sectionGap) -> [SectionSlot] {
        var top = pageTopMargin + pageHeaderHeight + pageHeaderGap
        return sectionHeights.map { height in
            defer { top += height + sectionGap }
            return SectionSlot(top: top, height: height)
        }
    }
}
