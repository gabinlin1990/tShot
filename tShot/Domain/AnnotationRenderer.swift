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
        guard selection.width > 0, selection.height > 0 else { return image }
        let scaleX = CGFloat(image.width) / selection.width
        let scaleY = CGFloat(image.height) / selection.height
        // 单选区：视图坐标 → 输出像素（y 向上）。线宽 / 字号 / 箭头头部 / 马赛克格子
        // 都随 CTM 统一缩放，AnnotationPainter 里不再做像素换算。
        let transform = CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: scaleY,
            tx: -selection.minX * scaleX,
            ty: -selection.minY * scaleY
        )
        return render(on: image, transform: transform, annotations: annotations)
    }

    /// 跨屏拼图用：标注坐标（起始屏视图坐标，点、y 向上）到输出像素（y 向上）的映射不再是
    /// 「选区自身」的缩放平移，而是跨屏拼接方案算出来的仿射变换（见 `CrossScreenCompose.annotationTransform`）。
    /// - Parameters:
    ///   - image: 底图（单屏裁剪图，或跨屏拼出来的画布）
    ///   - transform: 标注坐标 → 输出像素（y 向上）
    ///   - annotations: 标注列表
    static func render(on image: CGImage, transform: CGAffineTransform, annotations: [Annotation]) -> CGImage {
        guard !annotations.isEmpty else { return image }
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

        // 2. 把「标注坐标（点，y 向上）」映射到「输出像素（y 向上）」
        ctx.concatenate(transform)

        // 3. 马赛克源 = 这张底图；标注坐标 → 源图像素（左上原点，y 向下 = 图像高 - y 向上）
        let mosaic = AnnotationPainter.MosaicSource(
            image: image,
            viewToImage: CGAffineTransform(
                a: transform.a, b: 0, c: 0, d: -transform.d,
                tx: transform.tx, ty: height - transform.ty
            )
        )

        // 4. 所有标注走统一画笔（画布范围 = 输出图在标注坐标系里覆盖的区域，测量标签贴边翻转用）
        let canvas = CGRect(x: 0, y: 0, width: width, height: height).applying(transform.inverted())
        AnnotationPainter.draw(annotations, mosaic: mosaic, bounds: canvas, in: ctx)

        return ctx.makeImage() ?? image
    }
}
