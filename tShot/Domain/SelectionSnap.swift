import CoreGraphics

/// 窗口 / 屏幕边缘吸附的纯逻辑（不依赖 AppKit，可单测）。
///
/// 全部在视图坐标系（y 向上）里算：候选边拆成两组——垂直线（x 坐标）与水平线（y 坐标），
/// 吸附就是"把某个坐标换成阈值内最近的候选值"。建框 / 移动 / 拉伸都复用这一套判定。
enum SelectionSnap {
    /// 吸附阈值（点）：光标离候选边 8pt 以内就吸过去
    static let threshold: CGFloat = 8

    /// 吸附候选：窗口边、屏幕边（以及任何值得吸的矩形的边）
    struct Candidates: Equatable {
        var verticals: [CGFloat] = []
        var horizontals: [CGFloat] = []

        static let empty = Candidates()

        /// 候选矩形（窗口 frame / 屏幕 bounds）→ 四条边（无效矩形忽略）
        static func make(fromRects rects: [CGRect]) -> Candidates {
            var verticals: [CGFloat] = []
            var horizontals: [CGFloat] = []
            for rect in rects where !rect.isNull && !rect.isEmpty {
                verticals.append(rect.minX)
                verticals.append(rect.maxX)
                horizontals.append(rect.minY)
                horizontals.append(rect.maxY)
            }
            return Candidates(verticals: verticals, horizontals: horizontals)
        }

        var isEmpty: Bool { verticals.isEmpty && horizontals.isEmpty }
    }

    // MARK: - 单轴

    /// 阈值内最近的候选值；一个都没有 → nil。
    /// 等距时取较小者（结果确定，不受候选顺序影响）。
    static func nearest(_ value: CGFloat, in candidates: [CGFloat],
                        threshold: CGFloat = SelectionSnap.threshold) -> CGFloat? {
        var best: CGFloat?
        var bestDistance = threshold + 1
        for candidate in candidates {
            let distance = abs(candidate - value)
            guard distance <= threshold else { continue }
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            } else if distance == bestDistance, let current = best, candidate < current {
                best = candidate
            }
        }
        return best
    }

    /// 单轴吸附：阈值内有候选就换成它，否则保持原值
    static func snap(_ value: CGFloat, to candidates: [CGFloat],
                     threshold: CGFloat = SelectionSnap.threshold) -> CGFloat {
        nearest(value, in: candidates, threshold: threshold) ?? value
    }

    // MARK: - 点 / 建框

    /// 点吸附（x / y 各自吸附 → 窗口角 + 屏幕角自然就吸到了）
    static func snapPoint(_ point: CGPoint, candidates: Candidates,
                          threshold: CGFloat = SelectionSnap.threshold) -> CGPoint {
        CGPoint(x: snap(point.x, to: candidates.verticals, threshold: threshold),
                y: snap(point.y, to: candidates.horizontals, threshold: threshold))
    }

    /// 建框：起点（anchor）与当前鼠标点都吸附，再按老规则归一化成矩形
    static func rect(from anchor: CGPoint, to point: CGPoint, candidates: Candidates,
                     threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let a = snapPoint(anchor, candidates: candidates, threshold: threshold)
        let b = snapPoint(point, candidates: candidates, threshold: threshold)
        return SelectionGeometry.rect(from: a, to: b)
    }

    /// 矩形四条边各自吸附（左右边按 x 吸、上下边按 y 吸；吸到交叉也归一化，不会出现负宽高）
    static func snapRect(_ rect: CGRect, candidates: Candidates,
                         threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let x0 = snap(rect.minX, to: candidates.verticals, threshold: threshold)
        let x1 = snap(rect.maxX, to: candidates.verticals, threshold: threshold)
        let y0 = snap(rect.minY, to: candidates.horizontals, threshold: threshold)
        let y1 = snap(rect.maxY, to: candidates.horizontals, threshold: threshold)
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    // MARK: - 单击窗口 / 建框松手判定

    /// 单击容差（点）：松手时相对按下点位移不超过这个值，视为单击而不是拖框
    static let clickSlop: CGFloat = 3

    /// 位移是否在单击容差内
    static func isClick(from anchor: CGPoint, to point: CGPoint,
                        slop: CGFloat = SelectionSnap.clickSlop) -> Bool {
        hypot(point.x - anchor.x, point.y - anchor.y) <= slop
    }

    /// 光标下的候选窗口：包含该点且面积最小（落在小窗口里就选小窗口，不越级到大窗口）
    static func topmostWindow(at point: CGPoint, in frames: [CGRect]) -> CGRect? {
        frames
            .filter { $0.contains(point) }
            .min { $0.width * $0.height < $1.width * $1.height }
    }

    /// 建框松手结果（iShot 式）：
    /// - 单击（没拖出框）→ 光标下的窗口整体作为选区；没命中窗口 → .null（清掉选区）
    /// - 拖拽 → 起止点都吸附后建框
    static func finishedCreating(from anchor: CGPoint, to point: CGPoint,
                                 windowFrames: [CGRect], candidates: Candidates,
                                 clickSlop: CGFloat = SelectionSnap.clickSlop) -> CGRect {
        if isClick(from: anchor, to: point, slop: clickSlop) {
            return topmostWindow(at: point, in: windowFrames) ?? .null
        }
        return rect(from: anchor, to: point, candidates: candidates)
    }

    // MARK: - 拉伸 / 移动

    /// 拉伸时手柄动到的轴：角手柄两个轴都吸，边中点手柄只吸一个轴
    static func snapDraggedPoint(_ point: CGPoint, handle: SelectionGeometry.Handle, candidates: Candidates,
                                 threshold: CGFloat = SelectionSnap.threshold) -> CGPoint {
        switch handle {
        case .bottomLeft, .bottomRight, .topLeft, .topRight:
            return snapPoint(point, candidates: candidates, threshold: threshold)
        case .left, .right:
            return CGPoint(x: snap(point.x, to: candidates.verticals, threshold: threshold), y: point.y)
        case .top, .bottom:
            return CGPoint(x: point.x, y: snap(point.y, to: candidates.horizontals, threshold: threshold))
        }
    }

    /// 拉伸吸附：只吸附被拖动的边，其余边保持 base 不变；结果夹在 bounds 内
    static func resized(base: CGRect, handle: SelectionGeometry.Handle, to point: CGPoint,
                        candidates: Candidates, bounds: CGRect,
                        threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let snapped = snapDraggedPoint(point, handle: handle, candidates: candidates, threshold: threshold)
        return SelectionGeometry.resized(base: base, handle: handle, to: clamped(snapped, in: bounds))
    }

    /// 整体移动时的吸附偏移：矩形的两条平行边里离候选最近且阈值内的那个（没有 → 0）
    static func moveDelta(forEdges edges: [CGFloat], to candidates: [CGFloat],
                          threshold: CGFloat = SelectionSnap.threshold) -> CGFloat {
        var best: CGFloat = 0
        var bestDistance = threshold + 1
        for edge in edges {
            guard let target = nearest(edge, in: candidates, threshold: threshold) else { continue }
            let distance = abs(target - edge)
            if distance < bestDistance {
                bestDistance = distance
                best = target - edge
            }
        }
        return best
    }

    /// 移动吸附：先按老规则夹在 bounds 内，再整块吸到最近的候选边（任一条边命中就对齐），最后再夹一次
    static func moved(rect: CGRect, to point: CGPoint, grabOffset: CGPoint, bounds: CGRect,
                      candidates: Candidates, threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let moved = SelectionGeometry.moved(rect: rect, to: point, grabOffset: grabOffset, bounds: bounds)
        let dx = moveDelta(forEdges: [moved.minX, moved.maxX], to: candidates.verticals, threshold: threshold)
        let dy = moveDelta(forEdges: [moved.minY, moved.maxY], to: candidates.horizontals, threshold: threshold)
        guard dx != 0 || dy != 0 else { return moved }
        return clamped(CGRect(x: moved.minX + dx, y: moved.minY + dy,
                              width: moved.width, height: moved.height), in: bounds)
    }

    // MARK: - 夹取

    /// 点夹在 bounds 内
    static func clamped(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    /// 矩形整体夹在 bounds 内（尺寸不变；bounds 比矩形还小就贴 bounds 原点）
    static func clamped(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let x = min(max(rect.minX, bounds.minX), max(bounds.maxX - rect.width, bounds.minX))
        let y = min(max(rect.minY, bounds.minY), max(bounds.maxY - rect.height, bounds.minY))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }
}
