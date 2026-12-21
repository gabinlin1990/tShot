import Cocoa

/// 把选区里的标注"烧录"进裁剪后的截图。
/// 绘制本身全部交给 `AnnotationPainter`（与屏幕预览共用同一份实现）：
/// 这里只负责建输出上下文、把「视图坐标」经 CTM 映射到输出像素、提供马赛克源图。
enum AnnotationRenderer {
    /// - Parameters:
    ///   - image: 裁剪后的选区图（像素尺寸）
    ///   - selection: 选区在视图里的矩形（点，左下原点）——标注坐标与它同一坐标系
    ///   - annotations: 标注列表
    /// - Returns: 合成后的图；没有标注时原样返回
    static func render(on image: CGImage, selection: CGRect, annotations: [Annotation]) -> CGImage {
        guard !annotations.isEmpty, selection.width > 0, selection.height > 0 else { return image }
        guard let ctx = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)

        // 1. 底图（CGContext 默认 y 向上，整图方向正常）
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 2. 把「视图坐标（点，y 向上）」映射到「输出像素（y 向上）」。
        //    线宽 / 字号 / 箭头头部 / 马赛克格子都随 CTM 统一缩放，AnnotationPainter 里不再做像素换算。
        let scaleX = width / selection.width
        let scaleY = height / selection.height
        ctx.concatenate(CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: scaleY,
            tx: -selection.minX * scaleX,
            ty: -selection.minY * scaleY
        ))

        // 3. 马赛克源 = 这张裁剪图；视图坐标 → 源图像素（左上原点）
        let mosaic = AnnotationPainter.MosaicSource(
            image: image,
            viewToImage: CGAffineTransform(
                a: scaleX, b: 0, c: 0, d: -scaleY,
                tx: -selection.minX * scaleX,
                ty: selection.maxY * scaleY
            )
        )

        // 4. 所有标注走统一画笔
        AnnotationPainter.draw(annotations, mosaic: mosaic, in: ctx)

        return ctx.makeImage() ?? image
    }
}
