import CoreGraphics

/// 窗口 / 屏幕边缘吸附的纯逻辑（不依赖 AppKit，可单测）。
///
/// 全部在视图坐标系（y 向上）里算：候选边拆成两组——垂直线（x 坐标 + 有效 y 范围）与
/// 水平线（y 坐标 + 有效 x 范围），吸附就是"把某个坐标换成阈值内最近、且垂向范围够得着的候选值"。
/// 建框 / 移动 / 拉伸都复用这一套判定。
enum SelectionSnap {
    /// 吸附阈值（点）：光标离候选边 6pt 以内就吸过去
    static let threshold: CGFloat = 6

    /// 一条候选边：坐标 + 有效范围（窗口边只在窗口自己的跨度内算数，不做无限延长线）。
    /// 垂直线的 `span` 是 y 范围，水平线的 `span` 是 x 范围。
    struct Line: Equatable {
        var coordinate: CGFloat
        var span: ClosedRange<CGFloat>

        /// 这条边的有效范围与 `other`（含阈值容差）是否有交叠
        func covers(_ other: ClosedRange<CGFloat>, tolerance: CGFloat) -> Bool {
            span.upperBound >= other.lowerBound - tolerance && span.lowerBound <= other.upperBound + tolerance
        }
    }

    /// 吸附候选：窗口边、屏幕边（以及任何值得吸的矩形的边）
    struct Candidates: Equatable {
        var verticals: [Line] = []
        var horizontals: [Line] = []

        static let empty = Candidates()

        /// 候选矩形（窗口 frame / 屏幕 bounds）→ 四条边（无效矩形忽略）
        static func make(fromRects rects: [CGRect]) -> Candidates {
            var verticals: [Line] = []
            var horizontals: [Line] = []
            for rect in rects where !rect.isNull && !rect.isEmpty {
                let ySpan = rect.minY...rect.maxY
                let xSpan = rect.minX...rect.maxX
                verticals.append(Line(coordinate: rect.minX, span: ySpan))
                verticals.append(Line(coordinate: rect.maxX, span: ySpan))
                horizontals.append(Line(coordinate: rect.minY, span: xSpan))
                horizontals.append(Line(coordinate: rect.maxY, span: xSpan))
            }
            return Candidates(verticals: verticals, horizontals: horizontals)
        }

        var isEmpty: Bool { verticals.isEmpty && horizontals.isEmpty }
    }

    // MARK: - 遮挡剔除（候选窗口来源）

    /// 屏幕上的一个窗口（按前后顺序传入：前 → 后）。
    /// `obscures` = 不透明到足以把后面窗口完全盖住（半透明 / 淡出中的窗口不算遮挡）。
    struct OrderedWindow: Equatable {
        var frame: CGRect
        var obscures: Bool
    }

    /// 按前后顺序剔除被完全遮住的窗口：
    /// 用前面的不透明窗口一块块扣掉后面窗口的可见部分，扣完没有余量就不再作为候选
    /// （被盖住的窗口边不再干扰吸附 / 悬停高亮 / 单击选窗）。
    static func visibleWindows(from windows: [OrderedWindow]) -> [CGRect] {
        var covering: [CGRect] = []
        var visible: [CGRect] = []
        for window in windows {
            let pieces = visiblePieces(of: window.frame, minus: covering)
            guard !pieces.isEmpty else { continue }
            visible.append(window.frame)
            if window.obscures { covering.append(window.frame) }
        }
        return visible
    }

    /// 从 `rect` 里扣掉所有 `holes`，返回剩下的碎块（空 = 完全被盖住）
    private static func visiblePieces(of rect: CGRect, minus holes: [CGRect]) -> [CGRect] {
        var pieces = [rect]
        for hole in holes {
            var remaining: [CGRect] = []
            for piece in pieces {
                remaining.append(contentsOf: subtracting(hole, from: piece))
            }
            pieces = remaining
            if pieces.isEmpty { return [] }
            // 碎片过多就不再细分：当作还有可见部分，避免指数膨胀
            if pieces.count > 64 { break }
        }
        return pieces.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
    }

    /// 矩形减去一个矩形（最多拆成上 / 下 / 左 / 右四块）
    private static func subtracting(_ hole: CGRect, from rect: CGRect) -> [CGRect] {
        let cut = rect.intersection(hole)
        guard !cut.isNull, !cut.isEmpty else { return [rect] }
        var out: [CGRect] = []
        if cut.minY > rect.minY {
            out.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY))
        }
        if cut.maxY < rect.maxY {
            out.append(CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY))
        }
        if cut.minX > rect.minX {
            out.append(CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height))
        }
        if cut.maxX < rect.maxX {
            out.append(CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height))
        }
        return out
    }

    // MARK: - 单轴

    /// 阈值内最近、且垂向范围够得着的候选值；一个都没有 → nil。
    /// `span` 是被吸附对象的垂向跨度（点吸附传 `value...value`，矩形吸附传整条边）。
    /// 等距时取较小者（结果确定，不受候选顺序影响）。
    static func nearest(_ value: CGFloat, in lines: [Line], span: ClosedRange<CGFloat>,
                        threshold: CGFloat = SelectionSnap.threshold) -> CGFloat? {
        var best: CGFloat?
        var bestDistance = threshold + 1
        for line in lines {
            guard line.covers(span, tolerance: threshold) else { continue }
            let distance = abs(line.coordinate - value)
            guard distance <= threshold else { continue }
            if distance < bestDistance {
                best = line.coordinate
                bestDistance = distance
            } else if distance == bestDistance, let current = best, line.coordinate < current {
                best = line.coordinate
            }
        }
        return best
    }

    /// 单轴吸附：阈值内、垂向够得着有候选就换成它，否则保持原值
    static func snap(_ value: CGFloat, to lines: [Line], span: ClosedRange<CGFloat>,
                     threshold: CGFloat = SelectionSnap.threshold) -> CGFloat {
        nearest(value, in: lines, span: span, threshold: threshold) ?? value
    }

    // MARK: - 点 / 建框

    /// 点吸附（x / y 各自吸附，且另一轴要落在候选边的有效范围内 → 只吸真正挨着的边 / 角）
    static func snapPoint(_ point: CGPoint, candidates: Candidates,
                          threshold: CGFloat = SelectionSnap.threshold) -> CGPoint {
        CGPoint(x: snap(point.x, to: candidates.verticals, span: point.y...point.y, threshold: threshold),
                y: snap(point.y, to: candidates.horizontals, span: point.x...point.x, threshold: threshold))
    }

    /// 建框：只吸附拖动中的点；起点（按下位置）保持原样，不会被边缘"拽走"。
    /// `constrainSquare`（按住 Shift）：吸附后把拖动点按长边拉到正方形角（约束在吸附之后，不破坏吸附）
    /// `centered`（按住 Control）：以起点为圆心向两侧等量扩展（半宽/半高 = 拖动点到起点的距离）。
    /// 与 Shift 可叠加：先按长边拉正再以起点为中心 → 与"先中心再正方形"结果一致（都是中心对称的正方形）。
    static func rect(from anchor: CGPoint, to point: CGPoint, candidates: Candidates,
                     constrainSquare: Bool = false, centered: Bool = false,
                     threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        var b = snapPoint(point, candidates: candidates, threshold: threshold)
        if constrainSquare { b = SelectionGeometry.squarePoint(from: anchor, to: b) }
        return centered
            ? SelectionGeometry.centeredRect(from: anchor, to: b)
            : SelectionGeometry.rect(from: anchor, to: b)
    }

    /// 矩形四条边各自吸附（左右边按 x 吸、上下边按 y 吸；只考虑与矩形垂向跨度有交叠的候选边，
    /// 吸到交叉也归一化，不会出现负宽高）
    static func snapRect(_ rect: CGRect, candidates: Candidates,
                         threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let ySpan = rect.minY...rect.maxY
        let xSpan = rect.minX...rect.maxX
        let x0 = snap(rect.minX, to: candidates.verticals, span: ySpan, threshold: threshold)
        let x1 = snap(rect.maxX, to: candidates.verticals, span: ySpan, threshold: threshold)
        let y0 = snap(rect.minY, to: candidates.horizontals, span: xSpan, threshold: threshold)
        let y1 = snap(rect.maxY, to: candidates.horizontals, span: xSpan, threshold: threshold)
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

    /// 光标下的候选窗口：按前后顺序（front → back，`visibleWindows` 的输出）第一个包含该点的窗口。
    /// 前面的窗口优先（大窗盖住小窗时不会越级选到后面被盖住的），部分遮挡也按可见先后判定。
    static func topmostWindow(at point: CGPoint, in frames: [CGRect]) -> CGRect? {
        frames.first { $0.contains(point) }
    }

    /// 建框松手结果（iShot 式）：
    /// - 单击（没拖出框）→ 光标下的窗口整体作为选区；没命中窗口 → .null（清掉选区）
    /// - 拖拽 → 起点保持按下位置，当前点吸附后建框
    static func finishedCreating(from anchor: CGPoint, to point: CGPoint,
                                 windowFrames: [CGRect], candidates: Candidates,
                                 constrainSquare: Bool = false, centered: Bool = false,
                                 clickSlop: CGFloat = SelectionSnap.clickSlop) -> CGRect {
        if isClick(from: anchor, to: point, slop: clickSlop) {
            return topmostWindow(at: point, in: windowFrames) ?? .null
        }
        return rect(from: anchor, to: point, candidates: candidates,
                    constrainSquare: constrainSquare, centered: centered)
    }

    // MARK: - 拉伸 / 移动

    /// 拉伸时手柄动到的轴：角手柄两个轴都吸，边中点手柄只吸一个轴。
    /// `base` 是按下那刻的矩形：边中点手柄的垂向跨度取 base 的那条边（鼠标纵坐标漂了也不影响），
    /// 角手柄取 base 与鼠标点合起来的跨度；不传 `base` 时就按点本身算。
    static func snapDraggedPoint(_ point: CGPoint, handle: SelectionGeometry.Handle, candidates: Candidates,
                                 base: CGRect? = nil, threshold: CGFloat = SelectionSnap.threshold) -> CGPoint {
        switch handle {
        case .bottomLeft, .bottomRight, .topLeft, .topRight:
            let ySpan = base.map { min($0.minY, point.y)...max($0.maxY, point.y) } ?? (point.y...point.y)
            let xSpan = base.map { min($0.minX, point.x)...max($0.maxX, point.x) } ?? (point.x...point.x)
            return CGPoint(x: snap(point.x, to: candidates.verticals, span: ySpan, threshold: threshold),
                           y: snap(point.y, to: candidates.horizontals, span: xSpan, threshold: threshold))
        case .left, .right:
            let span = base.map { $0.minY...$0.maxY } ?? (point.y...point.y)
            return CGPoint(x: snap(point.x, to: candidates.verticals, span: span, threshold: threshold), y: point.y)
        case .top, .bottom:
            let span = base.map { $0.minX...$0.maxX } ?? (point.x...point.x)
            return CGPoint(x: point.x,
                           y: snap(point.y, to: candidates.horizontals, span: span, threshold: threshold))
        }
    }

    /// 拉伸吸附：只吸附被拖动的边，其余边保持 base 不变；结果夹在 bounds 内
    /// `proportional`（按住 Shift）：吸附后按 base 宽高比等比缩放，等比结果同样不越出 bounds
    static func resized(base: CGRect, handle: SelectionGeometry.Handle, to point: CGPoint,
                        candidates: Candidates, bounds: CGRect,
                        proportional: Bool = false,
                        threshold: CGFloat = SelectionSnap.threshold) -> CGRect {
        let snapped = snapDraggedPoint(point, handle: handle, candidates: candidates, base: base,
                                       threshold: threshold)
        return SelectionGeometry.resized(base: base, handle: handle,
                                         to: clamped(snapped, in: bounds),
                                         proportional: proportional, bounds: bounds)
    }

    /// 整体移动时的吸附偏移：矩形的两条平行边里离候选最近、且候选边与矩形垂向跨度有交叠的那个（没有 → 0）
    static func moveDelta(forEdges edges: [CGFloat], to lines: [Line], span: ClosedRange<CGFloat>,
                          threshold: CGFloat = SelectionSnap.threshold) -> CGFloat {
        var best: CGFloat = 0
        var bestDistance = threshold + 1
        for edge in edges {
            guard let target = nearest(edge, in: lines, span: span, threshold: threshold) else { continue }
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
        let dx = moveDelta(forEdges: [moved.minX, moved.maxX], to: candidates.verticals,
                           span: moved.minY...moved.maxY, threshold: threshold)
        let dy = moveDelta(forEdges: [moved.minY, moved.maxY], to: candidates.horizontals,
                           span: moved.minX...moved.maxX, threshold: threshold)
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
