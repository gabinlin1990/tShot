import Cocoa

/// 把选区里的标注"烧录"进裁剪后的截图。
/// 绘制本身全部交给 `AnnotationPainter`（与屏幕预览共用同一份实现）：这里只负责建输出上下文、
/// 把「视图坐标」经 CTM 映射到输出像素、提供马赛克源图；
/// 水印（文字 / 图片）永远画在所有标注之上（最顶层），走 `WatermarkPainter`（与预览同一份实现）。
enum AnnotationRenderer {
    /// 默认的图片水印资产查找：从 app 自己的资产库（Application Support/tShot/watermarks）解码
    static let defaultWatermarkImages: WatermarkPainter.ImageLoader = { assetID in
        WatermarkAssetStore().image(for: assetID)
    }

    /// - Parameters:
    ///   - image: 裁剪后的选区图（像素尺寸）
    ///   - selection: 选区在视图里的矩形（点，左下原点）——标注坐标与它同一坐标系
    ///   - annotations: 标注列表
    ///   - watermark: 水印（nil = 不加；默认 nil，保持旧调用兼容）
    ///   - watermarkImages: 图片水印资产查找（测试可注入）
    ///   - now: 水印占位符（`{date}` / `{time}`）替换用的时间（可注入，测试固定日期）
    /// - Returns: 合成后的图；既没有标注也没有水印时原样返回
    static func render(on image: CGImage,
                       selection: CGRect,
                       annotations: [Annotation],
                       watermark: Watermark? = nil,
                       watermarkImages: WatermarkPainter.ImageLoader = AnnotationRenderer.defaultWatermarkImages,
                       now: Date = Date()) -> CGImage {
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
        return render(on: image, transform: transform, annotations: annotations,
                      watermark: watermark, watermarkImages: watermarkImages, now: now)
    }

    /// 跨屏拼图用：标注坐标（起始屏视图坐标，点、y 向上）到输出像素（y 向上）的映射不再是
    /// 「选区自身」的缩放平移，而是跨屏拼接方案算出来的仿射变换（见 `CrossScreenCompose.annotationTransform`）。
    /// - Parameters:
    ///   - image: 底图（单屏裁剪图，或跨屏拼出来的画布）
    ///   - transform: 标注坐标 → 输出像素（y 向上）
    ///   - annotations: 标注列表
    ///   - watermark: 水印（按输出图短边算百分比，永远画在标注之上）
    static func render(on image: CGImage,
                       transform: CGAffineTransform,
                       annotations: [Annotation],
                       watermark: Watermark? = nil,
                       watermarkImages: WatermarkPainter.ImageLoader = AnnotationRenderer.defaultWatermarkImages,
                       now: Date = Date()) -> CGImage {
        guard !annotations.isEmpty || watermark != nil else { return image }
        // 输出上下文沿用源图的 RGB 色彩空间（P3 源图保持 P3，像素不被转换）；非 RGB → DeviceRGB（旧行为）
        let space = PixelColorSpace.output(for: image)
        // 输出像素放进 CanvasBuffer（mmap 文件映射）：4K 一张约 31.7MB 不进堆 / phys_footprint，
        // 导出图释放后也不留 Malloc Large 块；建不出映射（极端尺寸）退回原来的堆上 CGContext，行为不变
        let mappedCanvas = CanvasBuffer(width: image.width, maxRows: image.height, colorSpace: space)
        let mappedContext = mappedCanvas.makeRenderContext()
        let ctx: CGContext
        if let mappedContext {
            ctx = mappedContext
        } else if let heapContext = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx = heapContext
        } else {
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
        if !annotations.isEmpty {
            let canvas = CGRect(x: 0, y: 0, width: width, height: height).applying(transform.inverted())
            AnnotationPainter.draw(annotations, mosaic: mosaic, bounds: canvas, in: ctx)
        }

        // 5. 水印：永远在最顶层。先把 CTM 还原成「输出像素（y 向上）」，按输出图短边算字号 / 间距，
        //    这样 1x / 2x 导出与屏幕预览的相对位置一致，也不受上面标注坐标系影响。
        if let watermark {
            ctx.saveGState()
            ctx.concatenate(transform.inverted())
            WatermarkPainter.draw(watermark,
                                  in: ctx,
                                  canvas: CGRect(x: 0, y: 0, width: width, height: height),
                                  now: now,
                                  images: watermarkImages)
            ctx.restoreGState()
        }

        // 映射画布：标有效并回写，再零拷贝导出（图像与画布共享文件映射存储）；堆上 context 走原路
        if mappedContext != nil {
            mappedCanvas.finishRender()
            return mappedCanvas.makeCGImage() ?? image
        }
        return ctx.makeImage() ?? image
    }
}
