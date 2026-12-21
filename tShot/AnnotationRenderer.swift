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
            }
        }

        return ctx.makeImage() ?? image
    }
}
