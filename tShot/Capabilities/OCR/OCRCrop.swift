import CoreGraphics

/// 选区裁剪的纯几何：选区视图坐标（左下原点、点）→ 整屏截图（左上原点、像素）。
/// 比例按「图像像素 ÷ 视图点」实际换算，1x / 2x / 缩放模式都走同一套公式。
enum OCRCrop {
    /// 视图坐标的选区 → 图像像素矩形（左上原点、整数像素、夹在图像内）。
    /// 映射后宽或高不足 1 像素（选区太小 / 落在画面外）→ nil：没有可裁剪的像素。
    static func pixelRect(selection: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0,
              imageSize.width >= 1, imageSize.height >= 1,
              !selection.isNull, selection.width > 0, selection.height > 0 else { return nil }

        let scaleX = imageSize.width / viewSize.width
        let scaleY = imageSize.height / viewSize.height

        // 视图 y 向上、图像 y 向下：视图里选区的上边（maxY）对应图像的上边
        let mapped = CGRect(
            x: selection.minX * scaleX,
            y: (viewSize.height - selection.maxY) * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        )
        guard mapped.width >= 1, mapped.height >= 1 else { return nil }

        // 取包含全部像素的整数矩形，再夹回图像内部
        let clipped = mapped.integral.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped
    }

    /// 从整屏冻结截图裁出选区对应的那一块；选区没有有效像素 → nil
    static func crop(from fullImage: CGImage, viewSize: CGSize, selection: CGRect) -> CGImage? {
        let imageSize = CGSize(width: fullImage.width, height: fullImage.height)
        guard let rect = pixelRect(selection: selection, viewSize: viewSize, imageSize: imageSize) else {
            return nil
        }
        return fullImage.cropping(to: rect)
    }
}
