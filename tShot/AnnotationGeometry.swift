import CoreGraphics

/// 标注可拖拽的手柄
enum AnnotationHandle: Equatable {
    case rectBottomLeft, rectBottomRight, rectTopLeft, rectTopRight
    case arrowTail, arrowTip
}

/// 标注坐标换算 / 箭头几何 / 命中判定 / 取色的纯函数（不依赖 AppKit），便于单测。
enum AnnotationGeometry {
    // MARK: - 换算

    /// 标注矩形（选区所在视图坐标，左下原点）→ 裁剪图上的像素矩形（左上原点）
    static func pixelRect(for rect: CGRect, selection: CGRect, imageSize: CGSize) -> CGRect {
        guard selection.width > 0, selection.height > 0 else { return .null }
        let factorX = imageSize.width / selection.width
        let factorY = imageSize.height / selection.height
        return CGRect(
            x: (rect.minX - selection.minX) * factorX,
            y: (selection.maxY - rect.maxY) * factorY,
            width: rect.width * factorX,
            height: rect.height * factorY
        )
    }

    /// 点（视图坐标，左下原点）→ 裁剪图像素点（左上原点）
    static func pixelPoint(for point: CGPoint, selection: CGRect, imageSize: CGSize) -> CGPoint {
        guard selection.width > 0, selection.height > 0 else { return point }
        let factorX = imageSize.width / selection.width
        let factorY = imageSize.height / selection.height
        return CGPoint(
            x: (point.x - selection.minX) * factorX,
            y: (selection.maxY - point.y) * factorY
        )
    }

    /// 线宽（点）→ 像素线宽
    static func pixelLineWidth(_ width: CGFloat, selection: CGRect, imageSize: CGSize) -> CGFloat {
        guard selection.width > 0 else { return width }
        return width * (imageSize.width / selection.width)
    }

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

    // MARK: - 标注编辑命中 / 变形

    /// 方框四角手柄命中（容差 8 点）
    static func rectHandle(at point: CGPoint, in rect: CGRect, tolerance: CGFloat = 8) -> AnnotationHandle? {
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

    // MARK: - 方向键平移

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
