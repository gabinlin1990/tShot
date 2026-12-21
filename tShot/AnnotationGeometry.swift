import CoreGraphics

/// 标注坐标换算的纯函数（不依赖 AppKit），便于单测。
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

    /// 线宽（点）→ 像素线宽
    static func pixelLineWidth(_ width: CGFloat, selection: CGRect, imageSize: CGSize) -> CGFloat {
        guard selection.width > 0 else { return width }
        return width * (imageSize.width / selection.width)
    }
}
