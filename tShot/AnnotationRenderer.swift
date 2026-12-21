import Cocoa

/// 把选区里的标注"烧录"进裁剪后的截图。
enum AnnotationRenderer {
    /// - Parameters:
    ///   - image: 裁剪后的选区图（像素尺寸）
    ///   - selection: 选区在视图里的矩形（点，左下原点）——标注坐标与它同一坐标系
    ///   - annotations: 标注列表
    /// - Returns: 合成后的图；没有标注时原样返回
    static func render(on image: CGImage, selection: CGRect, annotations: [Annotation]) -> CGImage {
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
        let imageSize = CGSize(width: width, height: height)

        // 1. 底图（CGContext 默认 y 向上，整图方向正常）
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 2. 逐个画标注
        for annotation in annotations {
            let lineWidth = AnnotationGeometry.pixelLineWidth(
                annotation.lineWidth,
                selection: selection,
                imageSize: imageSize
            )

            switch annotation.shape {
            case .rectangle(let rect):
                // 视图坐标 → 像素（左上原点）→ 翻成 CG 的 y 向上
                let pixelRect = AnnotationGeometry.pixelRect(for: rect, selection: selection, imageSize: imageSize)
                let cgRect = CGRect(
                    x: pixelRect.minX,
                    y: height - pixelRect.maxY,
                    width: pixelRect.width,
                    height: pixelRect.height
                )
                ctx.setStrokeColor(annotation.color.cgColor)
                ctx.setLineWidth(lineWidth)
                // 线宽收在矩形内侧（和屏幕上画的一致）
                let inset = lineWidth / 2
                if cgRect.width > lineWidth, cgRect.height > lineWidth {
                    ctx.stroke(cgRect.insetBy(dx: inset, dy: inset))
                } else {
                    ctx.stroke(cgRect)
                }

            case .arrow(let tail, let tip):
                // pixelPoint 返回像素坐标（左上原点，y 向下）；CGContext 是 y 向上 → 翻转 Y
                let pixelTail = AnnotationGeometry.pixelPoint(for: tail, selection: selection, imageSize: imageSize)
                let pixelTip = AnnotationGeometry.pixelPoint(for: tip, selection: selection, imageSize: imageSize)
                let p = CGPoint(x: pixelTail.x, y: height - pixelTail.y)
                let q = CGPoint(x: pixelTip.x, y: height - pixelTip.y)
                guard p != q else { break }

                ctx.setStrokeColor(annotation.color.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                // 箭身
                ctx.move(to: p)
                ctx.addLine(to: q)
                ctx.strokePath()

                // 箭头
                if let head = AnnotationGeometry.arrowHeadPoints(from: p, to: q, lineWidth: lineWidth) {
                    ctx.move(to: head.left)
                    ctx.addLine(to: q)
                    ctx.addLine(to: head.right)
                    ctx.strokePath()
                }

            case .brush(let points):
                guard points.count >= 2 else { break }
                ctx.setStrokeColor(annotation.color.cgColor)
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                var isFirst = true
                for point in points {
                    let pixelPoint = AnnotationGeometry.pixelPoint(for: point, selection: selection, imageSize: imageSize)
                    let cgPoint = CGPoint(x: pixelPoint.x, y: height - pixelPoint.y)
                    if isFirst {
                        ctx.move(to: cgPoint)
                        isFirst = false
                    } else {
                        ctx.addLine(to: cgPoint)
                    }
                }
                ctx.strokePath()

            case .text(let rect, let text, let family):
                let pixelRect = AnnotationGeometry.pixelRect(for: rect, selection: selection, imageSize: imageSize)
                let cgRect = CGRect(
                    x: pixelRect.minX,
                    y: height - pixelRect.maxY,
                    width: pixelRect.width,
                    height: pixelRect.height
                )
                // lineWidth 对文本来说就是字号（已按像素比例换算）
                TextBoxRenderer.draw(
                    text: text,
                    family: family,
                    size: lineWidth,
                    color: annotation.color,
                    in: cgRect,
                    context: ctx
                )

            case .mosaic(let rect):
                let pixelRect = AnnotationGeometry.pixelRect(for: rect, selection: selection, imageSize: imageSize)
                let cgRect = CGRect(
                    x: pixelRect.minX,
                    y: height - pixelRect.maxY,
                    width: pixelRect.width,
                    height: pixelRect.height
                )
                // lineWidth 对马赛克来说就是格子大小（已按像素比例换算）
                drawMosaic(on: image, in: pixelRect, cgRect: cgRect, blockSize: lineWidth, context: ctx)
            }
        }

        return ctx.makeImage() ?? image
    }

    /// 像素化：把区域缩小到「格子数」大小，再以最近邻放大铺回原区域
    private static func drawMosaic(on image: CGImage, in pixelRect: CGRect, cgRect: CGRect,
                                   blockSize: CGFloat, context: CGContext) {
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clipped = pixelRect.integral.intersection(imageBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              let source = image.cropping(to: clipped) else { return }

        let block = max(2, blockSize)
        let smallWidth = max(1, Int((clipped.width / block).rounded(.up)))
        let smallHeight = max(1, Int((clipped.height / block).rounded(.up)))
        guard let smallContext = CGContext(
            data: nil,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        // 缩小取样（取平均色块）
        smallContext.interpolationQuality = .medium
        smallContext.draw(source, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return }

        context.saveGState()
        context.interpolationQuality = .none   // 最近邻放大 → 方块马赛克
        context.draw(smallImage, in: cgRect)
        context.restoreGState()
    }
}
