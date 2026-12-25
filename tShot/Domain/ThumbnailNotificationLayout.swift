import CoreGraphics

/// 缩略通知浮窗的尺寸与堆叠布局（纯几何，不依赖 AppKit / 视图状态，可单测）。
/// 贴屏幕**右上角**（主屏可见区域 = 扣掉菜单栏/Dock 的 visibleFrame），
/// 第 0 条在最上面（最新），后续逐条向下排，互不重叠；屏幕放不下就不显示。
struct ThumbnailNotificationLayout {
    /// 单条通知的尺寸
    static let size = CGSize(width: 320, height: 76)
    /// 与屏幕边缘的距离
    static let margin: CGFloat = 12
    /// 两条之间的间距
    static let gap: CGFloat = 8
    /// 缩略图最大尺寸（左侧）
    static let thumbnailSize = CGSize(width: 64, height: 52)
    /// 内容内边距
    static let padding: CGFloat = 10
    /// 同屏最多同时显示几条（更早的挤掉）
    static let maxVisible = 4
    /// 标题行高度 / 标题与细节的间距
    static let titleHeight: CGFloat = 18
    static let titleDetailGap: CGFloat = 2

    /// 可见区域里能放几条（至少 1 条放得下才返回非 0）
    static func capacity(visibleFrame: CGRect, size: CGSize = size) -> Int {
        let usable = visibleFrame.height - margin * 2
        guard usable >= size.height, size.height > 0 else { return 0 }
        let fit = Int((usable + gap) / (size.height + gap))
        return min(max(fit, 0), maxVisible)
    }

    /// 第 index 条（0 = 最上、最新）的 frame（全局屏幕坐标，左下原点）。
    /// index 会被夹到「放得下」的范围里，保证不越出可见区域。
    static func frame(index: Int, visibleFrame: CGRect, size: CGSize = size) -> CGRect {
        let limit = max(capacity(visibleFrame: visibleFrame, size: size) - 1, 0)
        let clampedIndex = min(max(index, 0), limit)
        let x = max(visibleFrame.maxX - margin - size.width, visibleFrame.minX + margin)
        let y = visibleFrame.maxY - margin - size.height - CGFloat(clampedIndex) * (size.height + gap)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// 同时显示 count 条时的全部 frame（顺序 = index，互不重叠）
    static func frames(count: Int, visibleFrame: CGRect, size: CGSize = size) -> [CGRect] {
        let fit = min(max(count, 0), capacity(visibleFrame: visibleFrame, size: size))
        return (0..<fit).map { frame(index: $0, visibleFrame: visibleFrame, size: size) }
    }

    // MARK: - 内容分区（局部坐标，左下原点；bounds = 整条通知）

    /// 左侧缩略图区（等比缩放后居中）
    static func thumbnailRect(in bounds: CGRect) -> CGRect {
        let height = max(min(thumbnailSize.height, bounds.height - padding * 2), 0)
        let width = max(min(thumbnailSize.width, bounds.width - padding * 2), 0)
        return CGRect(x: bounds.minX + padding, y: bounds.midY - height / 2, width: width, height: height)
    }

    /// 右侧文字区（标题 + 细节都在里面）
    static func textRect(in bounds: CGRect) -> CGRect {
        let x = bounds.minX + padding + thumbnailSize.width + padding
        let width = max(bounds.maxX - padding - x, 0)
        return CGRect(x: x, y: bounds.minY + padding, width: width, height: max(bounds.height - padding * 2, 0))
    }

    /// 标题行（文字区上半）
    static func titleRect(in bounds: CGRect) -> CGRect {
        let text = textRect(in: bounds)
        let height = min(titleHeight, text.height)
        return CGRect(x: text.minX, y: text.maxY - height, width: text.width, height: height)
    }

    /// 细节行（标题下面）
    static func detailRect(in bounds: CGRect) -> CGRect {
        let text = textRect(in: bounds)
        let height = max(text.maxY - titleDetailGap - titleHeight - text.minY, 0)
        return CGRect(x: text.minX, y: text.minY, width: text.width, height: height)
    }

    // MARK: - 通知上的「编辑」按钮（有可编辑文档时显示）

    /// 编辑按钮尺寸 / 与细节文案的间距
    static let editButtonSize = CGSize(width: 46, height: 20)
    static let editButtonGap: CGFloat = 6

    /// 「编辑」按钮矩形：贴在文字区右下角（与缩略图 / 标题不重叠）
    static func editButtonRect(in bounds: CGRect) -> CGRect {
        let text = textRect(in: bounds)
        let width = min(editButtonSize.width, max(text.width, 0))
        let height = min(editButtonSize.height, max(text.height, 0))
        return CGRect(x: text.maxX - width, y: text.minY, width: width, height: height)
    }

    /// 细节文案绘制区：显示「编辑」按钮时右侧让出按钮宽度 + 间距（不压字）
    static func detailTextRect(in bounds: CGRect, reservesEditButton: Bool) -> CGRect {
        let detail = detailRect(in: bounds)
        guard reservesEditButton else { return detail }
        let button = editButtonRect(in: bounds)
        let width = max(button.minX - editButtonGap - detail.minX, 0)
        return CGRect(x: detail.minX, y: detail.minY, width: width, height: detail.height)
    }
}
