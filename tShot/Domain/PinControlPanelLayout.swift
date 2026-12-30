import CoreGraphics
import Foundation

/// 贴图悬浮控制条上的可交互部件（绘制命中 / 无障碍元素 / 测试共用）
enum PinControlPanelItem: Equatable, Hashable {
    /// 拖动柄：按住拖动整张贴图（选字模式下也能拖）；单击（不拖动）开 / 关八向移动弹层
    case grip
    /// 缩小一档（10%）
    case zoomOut
    /// 放大一档（10%）
    case zoomIn
    /// 当前缩放读数按钮：点击开 / 关缩放弹层（50% / 100% / 200% 预设 + 50%–200% 滑条）
    case zoomReadout
    /// 缩放快捷档（弹层内）：0 = 50% / 1 = 100% / 2 = 200%
    case zoomPreset(Int)
    /// 50%–200% 缩放滑条（弹层内）
    case zoomSlider
    /// 旋转按钮：点击右转 90°；右键 / ⌥ 点击弹旋转翻转菜单
    case rotateRight
    /// 旋转翻转菜单里的动作（只在菜单 / 无障碍标签里出现，不在胶囊条上常驻）
    case rotateLeft
    case flipHorizontal
    case flipVertical
    /// 八向方向盘（折叠在移动弹层里：上/右上/右/右下/下/左下/左/左上）
    case pad(PinPadDirection)
    /// 选字模式开关
    case textSelection
    /// 关闭贴图
    case close
}

/// 胶囊条开着的弹层（互斥；同一时刻最多一个，默认无）
enum PinControlPopover: Equatable {
    case none
    /// 缩放弹层：50% / 100% / 200% 预设 + 50%–200% 滑条
    case zoom
    /// 移动弹层：八向方向盘（折叠隐藏，默认不出现）
    case move

    /// 点击某部件后弹层应切到的状态：点百分比开 / 关缩放弹层；点手柄开 / 关移动弹层；
    /// 点弹层外空白（`item == nil`）关闭；点其它部件保持当前弹层不变
    static func afterToggling(_ current: PinControlPopover, item: PinControlPanelItem?) -> PinControlPopover {
        guard let item else { return .none }
        switch item {
        case .zoomReadout: return current == .zoom ? .none : .zoom
        case .grip: return current == .move ? .none : .move
        default: return current
        }
    }
}

/// 贴图悬浮胶囊条的纯几何布局：固定尺寸、每颗按钮的矩形、命中、弹层、滑条位置换算、贴角定位。
/// 静止时只有一条紧凑胶囊 188×28（从左到右：拖动柄 / − / 当前百分比 / + / ↻ / 选字 / ×）；
/// 缩放弹层 216×72（预设行 + 滑条），移动弹层 80×80（3×3 八向盘）——都从胶囊向左下展开、胶囊位置不动。
enum PinControlPanelLayout {
    /// 胶囊条尺寸
    static let size = CGSize(width: 188, height: 28)
    /// 胶囊条圆角（= 高度的一半，整条是胶囊）
    static let cornerRadius: CGFloat = 14
    /// 弹层圆角
    static let popoverCornerRadius: CGFloat = 10
    /// 弹层与胶囊之间的间隙
    static let popoverGap: CGFloat = 6
    /// 弹层尺寸
    static let zoomPopoverSize = CGSize(width: 216, height: 72)
    static let movePopoverSize = CGSize(width: 80, height: 80)
    /// 胶囊与贴图之间的间距 / 图内边距
    static let margin: CGFloat = 8
    /// 与屏幕可见区的最小间距
    static let screenInset: CGFloat = 4
    /// 缩放弹层里滑条轨道宽度
    static let sliderWidth: CGFloat = 192
    /// 滑条可拖动的 x 范围（弹层局部坐标，左端 = 50%，右端 = 200%）
    static let sliderMinX: CGFloat = 12
    static var sliderMaxX: CGFloat { sliderMinX + sliderWidth }
    /// 移动弹层里方向盘格子边长 / 内边距
    static let padCell: CGFloat = 22
    static let padInset: CGFloat = 7

    /// 胶囊条上的全部可交互部件与矩形（胶囊局部坐标，左下原点）
    static func items() -> [(item: PinControlPanelItem, rect: CGRect)] {
        [
            (.grip, CGRect(x: 8, y: 4, width: 8, height: 20)),
            (.zoomOut, CGRect(x: 20, y: 4, width: 20, height: 20)),
            (.zoomReadout, CGRect(x: 40, y: 4, width: 38, height: 20)),
            (.zoomIn, CGRect(x: 78, y: 4, width: 20, height: 20)),
            (.rotateRight, CGRect(x: 104, y: 4, width: 22, height: 20)),
            (.textSelection, CGRect(x: 130, y: 4, width: 28, height: 20)),
            (.close, CGRect(x: 162, y: 4, width: 20, height: 20))
        ]
    }

    /// 缩放弹层里的部件（弹层局部坐标，左下原点）：上行 50/100/200 预设，下行 50%–200% 滑条
    static func zoomPopoverItems() -> [(item: PinControlPanelItem, rect: CGRect)] {
        [
            (.zoomPreset(0), CGRect(x: 10, y: 40, width: 60, height: 24)),
            (.zoomPreset(1), CGRect(x: 78, y: 40, width: 60, height: 24)),
            (.zoomPreset(2), CGRect(x: 146, y: 40, width: 60, height: 24)),
            (.zoomSlider, CGRect(x: 6, y: 6, width: 204, height: 26))
        ]
    }

    /// 移动弹层里的部件（弹层局部坐标）：八向盘 3×3 网格（中心空着）
    static func movePopoverItems() -> [(item: PinControlPanelItem, rect: CGRect)] {
        var list: [(item: PinControlPanelItem, rect: CGRect)] = []
        for direction in PinPadDirection.allCases {
            if let point = padGridPosition(direction) {
                list.append((.pad(direction), padCellRect(col: point.col, row: point.row)))
            }
        }
        return list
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

    /// 移动弹层里方向盘的 3×3 网格矩形（弹层局部坐标；中心格也画出来，便于绘制）
    static func padCellRect(col: Int, row: Int) -> CGRect {
        CGRect(x: padInset + CGFloat(col) * padCell, y: padInset + CGFloat(row) * padCell,
               width: padCell, height: padCell)
    }

    // MARK: - 弹层与窗口几何

    /// 某个弹层状态下的窗口尺寸：无弹层 = 胶囊；有弹层 = 胶囊 + 间隙 + 弹层
    static func windowSize(for popover: PinControlPopover) -> CGSize {
        switch popover {
        case .none:
            return size
        case .zoom:
            return CGSize(width: max(size.width, zoomPopoverSize.width),
                          height: size.height + popoverGap + zoomPopoverSize.height)
        case .move:
            return CGSize(width: max(size.width, movePopoverSize.width),
                          height: size.height + popoverGap + movePopoverSize.height)
        }
    }

    /// 胶囊在窗口里的矩形（窗口坐标，左下原点）：贴窗口顶部、右边对齐（弹层向左下展开）
    static func capsuleRect(for popover: PinControlPopover) -> CGRect {
        let ws = windowSize(for: popover)
        return CGRect(x: ws.width - size.width, y: ws.height - size.height, width: size.width, height: size.height)
    }

    /// 弹层在窗口里的矩形（窗口坐标；无弹层 → nil）：贴窗口底部、右边对齐
    static func popoverRect(for popover: PinControlPopover) -> CGRect? {
        let popSize: CGSize
        switch popover {
        case .none: return nil
        case .zoom: popSize = zoomPopoverSize
        case .move: popSize = movePopoverSize
        }
        let ws = windowSize(for: popover)
        return CGRect(x: ws.width - popSize.width, y: 0, width: popSize.width, height: popSize.height)
    }

    /// 某弹层状态下的全部可交互部件与矩形（窗口坐标，左下原点）
    static func entries(popover: PinControlPopover) -> [(item: PinControlPanelItem, rect: CGRect)] {
        let capsuleOrigin = capsuleRect(for: popover).origin
        var list = items().map { (item: $0.item, rect: $0.rect.offsetBy(dx: capsuleOrigin.x, dy: capsuleOrigin.y)) }
        if let popRect = popoverRect(for: popover) {
            let popItems = popover == .zoom ? zoomPopoverItems() : movePopoverItems()
            for entry in popItems {
                list.append((entry.item, entry.rect.offsetBy(dx: popRect.minX, dy: popRect.minY)))
            }
        }
        return list
    }

    /// 给定弹层状态 → 某一部件的矩形（窗口坐标；找不到 → nil）
    static func rect(for item: PinControlPanelItem, popover: PinControlPopover = .none) -> CGRect? {
        entries(popover: popover).first { $0.item == item }?.rect
    }

    /// 命中测试：点（窗口坐标，左下原点）→ 部件（nil = 空白）
    static func hitTest(_ point: CGPoint, popover: PinControlPopover = .none) -> PinControlPanelItem? {
        entries(popover: popover).first { $0.rect.contains(point) }?.item
    }

    /// 窗口坐标 → 弹层局部坐标（滑条 / 方向盘换算用；无弹层返回原点）
    static func popoverLocalPoint(_ point: CGPoint, popover: PinControlPopover) -> CGPoint {
        guard let rect = popoverRect(for: popover) else { return point }
        return CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
    }

    // MARK: - 滑条换算（弹层局部坐标）

    /// 滑条范围内的 x（弹层局部坐标）→ 0...1（夹在两端；非有限 → 0）
    static func sliderFraction(forX x: CGFloat) -> CGFloat {
        guard x.isFinite else { return 0 }
        return min(max((x - sliderMinX) / sliderWidth, 0), 1)
    }

    /// 0...1 → 滑条上的 x（弹层局部坐标）
    static func sliderX(forFraction fraction: CGFloat) -> CGFloat {
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return sliderMinX + f * sliderWidth
    }

    /// 当前缩放比 → 滑条 x（超过 200% 夹到右端）
    static func sliderX(forPercent percent: CGFloat) -> CGFloat {
        sliderX(forFraction: PinZoom.sliderFraction(forPercent: percent))
    }

    /// 滑条轨道绘制矩形（弹层局部坐标，细线，垂直居中）
    static func sliderTrackRect() -> CGRect {
        CGRect(x: sliderMinX, y: 17, width: sliderWidth, height: 4)
    }

    // MARK: - 定位

    /// 胶囊贴图右上角（内缩 8pt、不挡图角缩放热区）；图太小放不下 → 贴图下方右对齐 8pt；
    /// 下方放不下 → 贴图上方右对齐 8pt；再不行就覆盖在图内右上角。
    /// 有弹层时窗口从胶囊向左 / 向下扩展（胶囊位置不变），最后整体夹进屏幕可见区。
    static func frame(pinFrame: CGRect, popover: PinControlPopover = .none, visibleFrame: CGRect) -> CGRect {
        guard pinFrame.width > 0, pinFrame.height > 0 else { return pinFrame }
        let capSize = size
        var capOrigin: CGPoint
        let canFitInside = pinFrame.width >= capSize.width + margin * 2
            && pinFrame.height >= capSize.height + margin * 2
        if canFitInside {
            capOrigin = CGPoint(x: pinFrame.maxX - capSize.width - margin,
                                y: pinFrame.maxY - capSize.height - margin)
        } else {
            let belowY = pinFrame.minY - margin - capSize.height
            if visibleFrame.isEmpty || belowY >= visibleFrame.minY + screenInset {
                capOrigin = CGPoint(x: pinFrame.maxX - capSize.width - margin, y: belowY)
            } else {
                let aboveY = pinFrame.maxY + margin
                if visibleFrame.isEmpty || aboveY + capSize.height <= visibleFrame.maxY - screenInset {
                    capOrigin = CGPoint(x: pinFrame.maxX - capSize.width - margin, y: aboveY)
                } else {
                    capOrigin = CGPoint(x: pinFrame.maxX - capSize.width - margin,
                                        y: pinFrame.maxY - capSize.height - margin)
                }
            }
        }
        let ws = windowSize(for: popover)
        let windowOrigin = CGPoint(x: capOrigin.x + capSize.width - ws.width,
                                   y: capOrigin.y + capSize.height - ws.height)
        let rect = CGRect(origin: windowOrigin, size: ws)
        return clamp(rect, into: visibleFrame)
    }

    private static func clamp(_ rect: CGRect, into visible: CGRect) -> CGRect {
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
