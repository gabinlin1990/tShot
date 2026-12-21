import CoreGraphics

/// 标注坐标换算 / 箭头几何的纯函数（不依赖 AppKit），便于单测。
enum AnnotationGeometry {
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
}
