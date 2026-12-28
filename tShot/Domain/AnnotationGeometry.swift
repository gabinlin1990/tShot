import CoreGraphics

/// 标注可拖拽的手柄
enum AnnotationHandle: Equatable {
    case rectBottomLeft, rectBottomRight, rectTopLeft, rectTopRight
    case arrowTail, arrowTip
    /// 测量线数字标签上的手柄（拖动标签位置；只对测量线有意义）
    case measureLabel
}

/// 标注几何 / 命中判定 / 取色的纯函数（不依赖 AppKit），便于单测。
/// 注意：标注的坐标换算不再在这里做——统一渲染后一切按「视图坐标」画，由 `AnnotationRenderer`
/// 通过 CTM 映射到输出像素（见 AnnotationPainter）。
enum AnnotationGeometry {
    // MARK: - 箭头头部

    /// 箭头头部两条短边的端点（tail → tip 方向）。返回与输入同一坐标系下的 left / right。
    /// 头部长度与线宽成比例（线越粗头越大），并限制在箭身长度的 60% 内（短箭头不超长）。
    static func arrowHeadPoints(from tail: CGPoint, to tip: CGPoint, lineWidth: CGFloat) -> (left: CGPoint, right: CGPoint)? {
        let dx = tip.x - tail.x
        let dy = tip.y - tail.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0 else { return nil }

        let headLength = min(max(lineWidth * 3.5, 6), length * 0.6)
        let angle: CGFloat = 25 * .pi / 180

        // 从 tip 指回 tail 的单位向量
        let backX = -dx / length
        let backY = -dy / length
        let cosA = cos(angle)
        let sinA = sin(angle)

        // 旋转 ±angle 得到两条头边方向
        let leftDir = CGPoint(x: backX * cosA - backY * sinA, y: backX * sinA + backY * cosA)
        let rightDir = CGPoint(x: backX * cosA + backY * sinA, y: -backX * sinA + backY * cosA)

        return (
            left: CGPoint(x: tip.x + leftDir.x * headLength, y: tip.y + leftDir.y * headLength),
            right: CGPoint(x: tip.x + rightDir.x * headLength, y: tip.y + rightDir.y * headLength)
        )
    }

    /// 一条箭头头部的三个点（左翼 / 尖 / 右翼）
    struct ArrowHeadGeometry: Equatable {
        let apex: CGPoint
        let left: CGPoint
        let right: CGPoint
    }

    /// 箭头头部列表：单向只有尖端；双向再加尾端一个反向箭头（两翼绕尾端展开）
    static func arrowHeads(from tail: CGPoint, to tip: CGPoint, lineWidth: CGFloat,
                           style: ArrowHeadStyle) -> [ArrowHeadGeometry] {
        var heads: [ArrowHeadGeometry] = []
        if let tipHead = arrowHeadPoints(from: tail, to: tip, lineWidth: lineWidth) {
            heads.append(ArrowHeadGeometry(apex: tip, left: tipHead.left, right: tipHead.right))
        }
        if style == .double, let tailHead = arrowHeadPoints(from: tip, to: tail, lineWidth: lineWidth) {
            heads.append(ArrowHeadGeometry(apex: tail, left: tailHead.left, right: tailHead.right))
        }
        return heads
    }

    // MARK: - 标注编辑命中 / 变形

    /// 方框四角手柄命中（容差 8 点；小框按短边 1/4 缩小，中心留出能拖动主体的区域）
    static func rectHandle(at point: CGPoint, in rect: CGRect, tolerance: CGFloat = 8) -> AnnotationHandle? {
        let tolerance = min(tolerance, min(rect.width, rect.height) / 4)
        let corners: [(AnnotationHandle, CGPoint)] = [
            (.rectBottomLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.rectBottomRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.rectTopLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.rectTopRight, CGPoint(x: rect.maxX, y: rect.maxY))
        ]
        for (handle, corner) in corners
        where abs(point.x - corner.x) <= tolerance && abs(point.y - corner.y) <= tolerance {
            return handle
        }
        return nil
    }

    // MARK: - 序号标注

    /// 序号圆半径（lineWidth 当作圆的直径）
    static func stepRadius(lineWidth: CGFloat) -> CGFloat {
        max(6, lineWidth / 2)
    }

    /// 序号圆的外接矩形（命中 / 无障碍 frame 用）
    static func stepRect(center: CGPoint, lineWidth: CGFloat) -> CGRect {
        let radius = stepRadius(lineWidth: lineWidth)
        return CGRect(x: center.x - radius, y: center.y - radius,
                      width: radius * 2, height: radius * 2)
    }

    /// 点是否落在序号圆内（带容差）
    static func hitTestStep(at point: CGPoint, center: CGPoint, lineWidth: CGFloat,
                            tolerance: CGFloat = 4) -> Bool {
        hypot(point.x - center.x, point.y - center.y) <= stepRadius(lineWidth: lineWidth) + tolerance
    }

    /// 下一个序号 = 已有里最大的 + 1（没有 → 1；撤销掉最后一个后最大号跟着回退）
    static func nextStepNumber(in annotations: [Annotation]) -> Int {
        var maxNumber = 0
        for annotation in annotations {
            if case .step(_, let number) = annotation.shape { maxNumber = max(maxNumber, number) }
        }
        return maxNumber + 1
    }

    /// 箭头端点手柄命中（先判尖端，容差 8 点）
    static func arrowHandle(at point: CGPoint, from tail: CGPoint, to tip: CGPoint, tolerance: CGFloat = 8) -> AnnotationHandle? {
        if hypot(point.x - tip.x, point.y - tip.y) <= tolerance { return .arrowTip }
        if hypot(point.x - tail.x, point.y - tail.y) <= tolerance { return .arrowTail }
        return nil
    }

    /// 拖动方框某个角 → 新的矩形（拖过对边自动归一化翻转；非角手柄传入原样返回）
    static func resizedRect(_ rect: CGRect, handle: AnnotationHandle, to point: CGPoint) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        switch handle {
        case .rectBottomLeft:  minX = point.x; minY = point.y
        case .rectBottomRight: maxX = point.x; minY = point.y
        case .rectTopLeft:     minX = point.x; maxY = point.y
        case .rectTopRight:    maxX = point.x; maxY = point.y
        default:               return rect
        }

        return CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: abs(maxX - minX),
            height: abs(maxY - minY)
        )
    }

    /// 点在方框内（带容差）
    static func hitTestRect(at point: CGPoint, in rect: CGRect, tolerance: CGFloat = 4) -> Bool {
        rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }

    /// 点在椭圆内（外接矩形定为椭圆，容差为正外扩、为负内缩）
    static func hitTestEllipse(at point: CGPoint, in rect: CGRect, tolerance: CGFloat = 0) -> Bool {
        let expanded = rect.insetBy(dx: -tolerance, dy: -tolerance)
        guard expanded.width > 0, expanded.height > 0 else { return false }
        let nx = (point.x - expanded.midX) / (expanded.width / 2)
        let ny = (point.y - expanded.midY) / (expanded.height / 2)
        return nx * nx + ny * ny <= 1
    }

    /// 点在椭圆描边带内：外扩 tolerance 的椭圆内、内缩 tolerance 的椭圆外（与方框 `isNearBorder` 同思路）
    static func hitTestEllipseBorder(at point: CGPoint, in rect: CGRect, tolerance: CGFloat = 5) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        guard hitTestEllipse(at: point, in: rect, tolerance: tolerance) else { return false }
        if rect.width > tolerance * 2, rect.height > tolerance * 2,
           hitTestEllipse(at: point, in: rect, tolerance: -tolerance) {
            return false
        }
        return true
    }

    /// 点到线段的距离
    static func distanceToSegment(_ p: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        let projX = a.x + dx * t
        let projY = a.y + dy * t
        return hypot(p.x - projX, p.y - projY)
    }

    /// 点在箭头身上（线段距离 + 线宽/2 + 容差）
    static func hitTestArrow(at point: CGPoint, from tail: CGPoint, to tip: CGPoint,
                             lineWidth: CGFloat, tolerance: CGFloat = 5) -> Bool {
        let threshold = max(lineWidth / 2 + tolerance, tolerance + 3)
        return distanceToSegment(point, from: tail, to: tip) <= threshold
    }

    /// 点在直线段上（和箭头线身同一套规则：线段距离 + 线宽/2 + 容差，只是没有箭头头部）
    static func hitTestLine(at point: CGPoint, from start: CGPoint, to end: CGPoint,
                            lineWidth: CGFloat, tolerance: CGFloat = 5) -> Bool {
        hitTestArrow(at: point, from: start, to: end, lineWidth: lineWidth, tolerance: tolerance)
    }

    /// 点在画笔笔迹上（沿折线逐段求距离 + 线宽/2 + 容差）
    static func hitTestBrush(at point: CGPoint, points: [CGPoint], lineWidth: CGFloat, tolerance: CGFloat = 5) -> Bool {
        guard let first = points.first else { return false }
        let threshold = max(lineWidth / 2 + tolerance, tolerance + 3)
        if points.count == 1 {
            return hypot(point.x - first.x, point.y - first.y) <= threshold
        }
        for index in 0..<(points.count - 1) {
            if distanceToSegment(point, from: points[index], to: points[index + 1]) <= threshold {
                return true
            }
        }
        return false
    }

    /// 画笔整体平移：所有点一起移，并夹在 bounds 内
    static func movedPoints(_ points: [CGPoint], delta: CGSize, within bounds: CGRect) -> [CGPoint] {
        guard let minX = points.map({ $0.x }).min(),
              let maxX = points.map({ $0.x }).max(),
              let minY = points.map({ $0.y }).min(),
              let maxY = points.map({ $0.y }).max() else { return points }
        let dx = min(max(delta.width, bounds.minX - minX), bounds.maxX - maxX)
        let dy = min(max(delta.height, bounds.minY - minY), bounds.maxY - maxY)
        return points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    // MARK: - 橡皮擦（擦除画笔 / 高亮笔笔迹）

    /// 沿擦除路径 `path` 擦掉画笔 / 高亮笔笔迹里落在半径 `radius` 内的点；
    /// 笔迹被擦断时按连续保留点拆成多段（每段 >= 2 点），没被擦到的标注原样保留（id 不变）。
    /// 其它形态（方框 / 箭头 / 文本等）不参与像素擦除（整条删除走选中后 Delete）。
    static func erasing(_ annotations: [Annotation], along path: [CGPoint], radius: CGFloat) -> [Annotation] {
        guard !path.isEmpty, radius > 0 else { return annotations }
        var result: [Annotation] = []
        result.reserveCapacity(annotations.count)
        for annotation in annotations {
            switch annotation.shape {
            case .brush(let points):
                let runs = remainingRuns(points, erasingAlong: path, radius: radius)
                if runs.count == 1, runs[0].count == points.count {
                    result.append(annotation)
                } else {
                    for run in runs where run.count >= 2 {
                        result.append(Annotation(shape: .brush(points: run),
                                                 color: annotation.color, lineWidth: annotation.lineWidth,
                                                 opacity: annotation.opacity, lineStyle: annotation.lineStyle))
                    }
                }
            case .highlighter(let points):
                let runs = remainingRuns(points, erasingAlong: path, radius: radius)
                if runs.count == 1, runs[0].count == points.count {
                    result.append(annotation)
                } else {
                    for run in runs where run.count >= 2 {
                        result.append(Annotation(shape: .highlighter(points: run),
                                                 color: annotation.color, lineWidth: annotation.lineWidth,
                                                 opacity: annotation.opacity, lineStyle: annotation.lineStyle))
                    }
                }
            default:
                result.append(annotation)
            }
        }
        return result
    }

    /// 一串点里剔除落到擦除路径 radius 内的点，返回剩下的连续段
    static func remainingRuns(_ points: [CGPoint], erasingAlong path: [CGPoint], radius: CGFloat) -> [[CGPoint]] {
        guard !points.isEmpty else { return [] }
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        for point in points {
            if distanceToPolyline(point, path: path) <= radius {
                if !current.isEmpty {
                    runs.append(current)
                    current = []
                }
            } else {
                current.append(point)
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// 点到折线的最近距离（单点路径退化为点到点）
    static func distanceToPolyline(_ point: CGPoint, path: [CGPoint]) -> CGFloat {
        guard let first = path.first else { return .greatestFiniteMagnitude }
        if path.count == 1 { return hypot(point.x - first.x, point.y - first.y) }
        var best = CGFloat.greatestFiniteMagnitude
        for index in 0..<(path.count - 1) {
            best = min(best, distanceToSegment(point, from: path[index], to: path[index + 1]))
        }
        return best
    }

    /// 箭头整体平移，两端夹在 bounds 内
    static func movedArrow(tail: CGPoint, tip: CGPoint, delta: CGSize, within bounds: CGRect) -> (tail: CGPoint, tip: CGPoint) {
        let minDx = bounds.minX - min(tail.x, tip.x)
        let maxDx = bounds.maxX - max(tail.x, tip.x)
        let minDy = bounds.minY - min(tail.y, tip.y)
        let maxDy = bounds.maxY - max(tail.y, tip.y)
        let dx = min(max(delta.width, minDx), maxDx)
        let dy = min(max(delta.height, minDy), maxDy)
        return (
            tail: CGPoint(x: tail.x + dx, y: tail.y + dy),
            tip: CGPoint(x: tip.x + dx, y: tip.y + dy)
        )
    }

    /// 标注形状的几何包围盒（不含线宽；用于整组移动 / 多选边框计算）
    static func shapeBounds(_ shape: Annotation.Shape) -> CGRect {
        switch shape {
        case .rectangle(let rect), .ellipse(let rect), .redaction(let rect, _), .text(let rect, _, _):
            return rect
        case .arrow(let tail, let tip), .line(let tail, let tip):
            return CGRect(x: min(tail.x, tip.x), y: min(tail.y, tip.y),
                          width: abs(tip.x - tail.x), height: abs(tip.y - tail.y))
        case .brush(let points), .highlighter(let points):
            return pointsBounds(points)
        case .step(let center, _):
            return CGRect(origin: center, size: .zero)
        }
    }

    /// 点集包围盒（空点集 → .null）
    static func pointsBounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 多选整组平移的夹取增量：用所有形状包围盒的并集一起夹，保持组内相对位置不被边缘挤变形
    static func clampedDelta(for shapes: [Annotation.Shape], delta: CGSize, within bounds: CGRect) -> CGSize {
        guard !shapes.isEmpty else { return .zero }
        var union = CGRect.null
        for shape in shapes {
            let box = shapeBounds(shape)
            guard !box.isNull else { continue }
            union = union.isNull ? box : union.union(box)
        }
        guard !union.isNull else { return delta }
        let minDx = bounds.minX - union.minX
        let maxDx = bounds.maxX - union.maxX
        let minDy = bounds.minY - union.minY
        let maxDy = bounds.maxY - union.maxY
        let dx = min(max(delta.width, min(minDx, maxDx)), max(minDx, maxDx))
        let dy = min(max(delta.height, min(minDy, maxDy)), max(minDy, maxDy))
        return CGSize(width: dx, height: dy)
    }

    // MARK: - 方向键平移

    /// 整体平移一个标注形状（拖拽 / 方向键共用）：
    /// 方框类 / 箭头 / 画笔 / 序号点都按 `delta` 平移并夹在 `bounds` 内。
    static func movedShape(_ shape: Annotation.Shape, delta: CGSize, within bounds: CGRect) -> Annotation.Shape {
        func movedRect(_ rect: CGRect) -> CGRect {
            SelectionGeometry.moved(rect: rect,
                                    to: CGPoint(x: rect.minX + delta.width, y: rect.minY + delta.height),
                                    grabOffset: .zero, bounds: bounds)
        }
        switch shape {
        case .rectangle(let rect):
            return .rectangle(movedRect(rect))
        case .ellipse(let rect):
            return .ellipse(rect: movedRect(rect))
        case .text(let rect, let text, let family):
            return .text(rect: movedRect(rect), text: text, fontFamily: family)
        case .redaction(let rect, let style):
            return .redaction(rect: movedRect(rect), style: style)
        case .arrow(let tail, let tip):
            let moved = movedArrow(tail: tail, tip: tip, delta: delta, within: bounds)
            return .arrow(from: moved.tail, to: moved.tip)
        case .line(let start, let end):
            let moved = movedArrow(tail: start, tip: end, delta: delta, within: bounds)
            return .line(from: moved.tail, to: moved.tip)
        case .brush(let points):
            return .brush(points: movedPoints(points, delta: delta, within: bounds))
        case .highlighter(let points):
            return .highlighter(points: movedPoints(points, delta: delta, within: bounds))
        case .step(let center, let number):
            let moved = CGPoint(x: min(max(center.x + delta.width, bounds.minX), bounds.maxX),
                                y: min(max(center.y + delta.height, bounds.minY), bounds.maxY))
            return .step(center: moved, number: number)
        }
    }

    /// 方向键键码 → 平移量（左右上下，单位点；Shift 倍率由调用方乘）。
    /// 左 123 / 右 124 / 下 125 / 上 126，其它键返回 nil。
    static func nudgeDelta(keyCode: UInt16) -> CGSize? {
        switch keyCode {
        case 123: return CGSize(width: -1, height: 0)
        case 124: return CGSize(width: 1, height: 0)
        case 125: return CGSize(width: 0, height: -1)
        case 126: return CGSize(width: 0, height: 1)
        default: return nil
        }
    }

    // MARK: - 取色（HSV ↔ 色盘坐标）

    /// 色盘圆盘上的点 →（色相, 饱和度）。角度 = 色相（0 在右，逆时针增大），到圆心距离 = 饱和度；
    /// 点在圆外按圆周算（饱和度夹在 1）。
    static func hueSaturation(inWheelAt point: CGPoint, center: CGPoint, radius: CGFloat) -> (hue: CGFloat, saturation: CGFloat) {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let dist = min(hypot(dx, dy), radius)
        var hue = atan2(dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return (hue: hue, saturation: radius > 0 ? dist / radius : 0)
    }

    /// 明度条上的点 → 明度 0..1（底部 0，顶部 1，超出夹紧）
    static func brightness(inValueBarAt point: CGPoint, rect: CGRect) -> CGFloat {
        guard rect.height > 0 else { return 0 }
        return min(max((point.y - rect.minY) / rect.height, 0), 1)
    }

    // MARK: - 取色（HSV → RGB）

    /// h: 0..1（1 = 一整圈），s: 0..1，v: 0..1 → 各分量 0..1
    static func rgbFromHSV(h: CGFloat, s: CGFloat, v: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let hue = h - h.rounded(.down)              // 归一化到 [0,1)
        let hh = hue * 6
        let c = v * s
        let x = c * (1 - abs(hh.truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c

        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        switch Int(hh) {
        case 0: r = c; g = x; b = 0
        case 1: r = x; g = c; b = 0
        case 2: r = 0; g = c; b = x
        case 3: r = 0; g = x; b = c
        case 4: r = x; g = 0; b = c
        default: r = c; g = 0; b = x
        }
        return (r + m, g + m, b + m)
    }
}
