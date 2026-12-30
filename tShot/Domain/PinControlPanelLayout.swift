import CoreGraphics
import Foundation

/// 贴图悬浮控制面板上的可交互部件（绘制命中 / 无障碍元素 / 测试共用）
enum PinControlPanelItem: Equatable, Hashable {
    /// 拖动柄（按住拖动整张贴图；选字模式下也能拖）
    case grip
    /// 缩放快捷档：0 = 50% / 1 = 100% / 2 = 200%
    case zoomPreset(Int)
    /// 50%–200% 缩放滑条
    case zoomSlider
    /// 当前缩放读数（只读）
    case zoomReadout
    case rotateLeft
    case rotateRight
    case flipHorizontal
    case flipVertical
    /// 八向方向盘（上/右上/右/右下/下/左下/左/左上）
    case pad(PinPadDirection)
    /// 选字模式开关
    case textSelection
    /// 收起 / 展开面板
    case collapse
    /// 关闭贴图
    case close
}

/// 悬浮控制面板的纯几何布局：固定尺寸、每颗按钮的矩形、命中、滑条位置换算、贴图角上的定位。
/// 展开面板 328×100（两行：上行缩放 / 收起关闭，下行方向盘 / 旋转翻转 / 选字）；
/// 收起后是一颗 112×28 的小胶囊（百分比 + 展开 + 关闭）。
enum PinControlPanelLayout {
    static let size = CGSize(width: 328, height: 100)
    static let collapsedSize = CGSize(width: 112, height: 28)
    static let cornerRadius: CGFloat = 10
    /// 面板与贴图之间的间距 / 图内边距
    static let margin: CGFloat = 8
    /// 与屏幕可见区的最小间距
    static let screenInset: CGFloat = 4
    /// 滑条轨道宽度
    static let sliderWidth: CGFloat = 76
    /// 滑条可拖动的 x 范围（面板坐标，左端 = 50%，右端 = 200%）
    static let sliderMinX: CGFloat = 124
    static var sliderMaxX: CGFloat { sliderMinX + sliderWidth }

    /// 展开状态下的全部可交互部件与矩形（面板左下原点坐标）
    static func items() -> [(item: PinControlPanelItem, rect: CGRect)] {
        var list: [(PinControlPanelItem, CGRect)] = []
        // 上行（y = 68...90）：[拖动柄][50%][100%][200%][滑条][读数][收起][关闭]
        list.append((.grip, CGRect(x: 10, y: 68, width: 8, height: 22)))
        list.append((.zoomPreset(0), CGRect(x: 24, y: 68, width: 30, height: 22)))
        list.append((.zoomPreset(1), CGRect(x: 56, y: 68, width: 30, height: 22)))
        list.append((.zoomPreset(2), CGRect(x: 88, y: 68, width: 30, height: 22)))
        list.append((.zoomSlider, CGRect(x: sliderMinX - 6, y: 68, width: sliderWidth + 12, height: 22)))
        list.append((.zoomReadout, CGRect(x: 208, y: 68, width: 46, height: 22)))
        list.append((.collapse, CGRect(x: 268, y: 68, width: 22, height: 22)))
        list.append((.close, CGRect(x: 296, y: 68, width: 22, height: 22)))
        // 下行（y = 8...62）：[方向盘 3×3 18pt][旋转 / 翻转 2×2][选字模式]
        let cell: CGFloat = 18
        let padOrigin = CGPoint(x: 10, y: 8)
        for direction in PinPadDirection.allCases {
            if let point = padGridPosition(direction) {
                let rect = CGRect(x: padOrigin.x + CGFloat(point.col) * cell,
                                  y: padOrigin.y + CGFloat(point.row) * cell,
                                  width: cell, height: cell)
                list.append((.pad(direction), rect))
            }
        }
        list.append((.rotateLeft, CGRect(x: 76, y: 36, width: 26, height: 26)))
        list.append((.rotateRight, CGRect(x: 104, y: 36, width: 26, height: 26)))
        list.append((.flipHorizontal, CGRect(x: 76, y: 8, width: 26, height: 26)))
        list.append((.flipVertical, CGRect(x: 104, y: 8, width: 26, height: 26)))
        list.append((.textSelection, CGRect(x: 142, y: 15, width: 96, height: 32)))
        // 拖动 / 放置等非按钮区（选字模式下提示「⌥ 拖动」画在 x=244...318, y=8...62）
        return list
    }

    /// 收起状态的部件：拖动柄 / 读数 / 展开（用 .collapse 表示）/ 关闭
    static func collapsedItems() -> [(item: PinControlPanelItem, rect: CGRect)] {
        [
            (.grip, CGRect(x: 8, y: 4, width: 8, height: 20)),
            (.zoomReadout, CGRect(x: 20, y: 4, width: 40, height: 20)),
            (.collapse, CGRect(x: 64, y: 4, width: 20, height: 20)),
            (.close, CGRect(x: 86, y: 4, width: 18, height: 20))
        ]
    }

    /// 方向盘方向在 3×3 网格里的位置（列 0...2 左→右，行 0...2 下→上；中心空着）
    static func padGridPosition(_ direction: PinPadDirection) -> (col: Int, row: Int)? {
        switch direction {
        case .upLeft: return (0, 2)
        case .up: return (1, 2)
        case .upRight: return (2, 2)
        case .left: return (0, 1)
        case .right: return (2, 1)
        case .downLeft: return (0, 0)
        case .down: return (1, 0)
        case .downRight: return (2, 0)
        }
    }

    /// 方向盘的 3×3 网格矩形（中心格也画出来，便于绘制）
    static func padCellRect(col: Int, row: Int) -> CGRect {
        let cell: CGFloat = 18
        return CGRect(x: 10 + CGFloat(col) * cell, y: 8 + CGFloat(row) * cell, width: cell, height: cell)
    }

    /// 给定面板尺寸 / 是否收起 → 某一部件的矩形（找不到 → nil）
    static func rect(for item: PinControlPanelItem, collapsed: Bool = false) -> CGRect? {
        let entries = collapsed ? collapsedItems() : items()
        return entries.first { $0.item == item }?.rect
    }

    /// 命中测试：点（面板左下原点）→ 部件（nil = 空白）
    static func hitTest(_ point: CGPoint, collapsed: Bool = false) -> PinControlPanelItem? {
        let entries = collapsed ? collapsedItems() : items()
        return entries.first { $0.rect.contains(point) }?.item
    }

    /// 滑条范围内的 x（面板坐标）→ 0...1（夹在两端；非有限 → 0）
    static func sliderFraction(forX x: CGFloat) -> CGFloat {
        guard x.isFinite else { return 0 }
        return min(max((x - sliderMinX) / sliderWidth, 0), 1)
    }

    /// 0...1 → 滑条上的 x（面板坐标）
    static func sliderX(forFraction fraction: CGFloat) -> CGFloat {
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return sliderMinX + f * sliderWidth
    }

    /// 当前缩放比 → 滑条 x（超过 200% 夹到右端）
    static func sliderX(forPercent percent: CGFloat) -> CGFloat {
        sliderX(forFraction: PinZoom.sliderFraction(forPercent: percent))
    }

    /// 滑条轨道绘制矩形（细线，位于上行垂直居中）
    static func sliderTrackRect() -> CGRect {
        CGRect(x: sliderMinX, y: 77, width: sliderWidth, height: 4)
    }

    /// 面板贴在贴图的哪一角：默认贴图内顶部居中（内缩 8pt、不挡图角缩放热区）；
    /// 图太小放不下 → 贴图下方 8pt；下方放不下 → 贴图上方 8pt；再不行就覆盖在图顶部并夹进屏幕可见区。
    static func frame(pinFrame: CGRect, panelSize: CGSize, visibleFrame: CGRect) -> CGRect {
        guard pinFrame.width > 0, pinFrame.height > 0,
              panelSize.width > 0, panelSize.height > 0 else { return pinFrame }
        let canFitInside = pinFrame.width >= panelSize.width + margin * 2
            && pinFrame.height >= panelSize.height + margin * 2
        if canFitInside {
            let origin = CGPoint(x: pinFrame.midX - panelSize.width / 2,
                                 y: pinFrame.maxY - panelSize.height - margin)
            return clamp(CGRect(origin: origin, size: panelSize), into: visibleFrame, pinFrame: pinFrame)
        }
        // 贴图下方（Cocoa 坐标：下方 = minY 更小）
        let belowY = pinFrame.minY - margin - panelSize.height
        if visibleFrame.isEmpty || belowY >= visibleFrame.minY + screenInset {
            let origin = CGPoint(x: pinFrame.midX - panelSize.width / 2, y: belowY)
            return clamp(CGRect(origin: origin, size: panelSize), into: visibleFrame, pinFrame: pinFrame)
        }
        // 贴图上方
        let aboveY = pinFrame.maxY + margin
        if visibleFrame.isEmpty || aboveY + panelSize.height <= visibleFrame.maxY - screenInset {
            let origin = CGPoint(x: pinFrame.midX - panelSize.width / 2, y: aboveY)
            return clamp(CGRect(origin: origin, size: panelSize), into: visibleFrame, pinFrame: pinFrame)
        }
        // 上下都放不下：覆盖在图顶部内侧
        let origin = CGPoint(x: pinFrame.midX - panelSize.width / 2,
                             y: pinFrame.maxY - panelSize.height - margin)
        return clamp(CGRect(origin: origin, size: panelSize), into: visibleFrame, pinFrame: pinFrame)
    }

    private static func clamp(_ rect: CGRect, into visible: CGRect, pinFrame: CGRect) -> CGRect {
        guard !visible.isEmpty, visible.width > 0, visible.height > 0 else { return rect }
        var result = rect
        let minX = visible.minX + screenInset
        let maxX = max(minX, visible.maxX - screenInset - result.width)
        result.origin.x = min(max(result.origin.x, minX), maxX)
        let minY = visible.minY + screenInset
        let maxY = max(minY, visible.maxY - screenInset - result.height)
        result.origin.y = min(max(result.origin.y, minY), maxY)
        return result
    }
}
