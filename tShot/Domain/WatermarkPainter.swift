import Cocoa
import CoreText

/// 水印的**唯一绘制实现**：屏幕预览（`SelectionView` 水印层）与最终导出（`AnnotationRenderer`）都调这里，
/// 保证所见即所得。
///
/// 约定：
/// - 调用方负责把 context 的 CTM 设成「当前绘制坐标系」并给出水印画布 `canvas`（同一坐标系里的整幅图矩形）：
///   预览传选区（视图坐标，点），导出传整幅输出像素矩形（0,0,w,h，像素）。
/// - 百分比（字号 / 间距 / 偏移）一律按 `canvas` 短边换算，所以预览与 1x/2x 导出的相对位置完全一致。
/// - 画布矩形之外的像素会被 context 自身裁掉（CGContext 已经按输出尺寸建好）。
enum WatermarkPainter {
    /// 图片水印的资产查找（assetID → 解码好的位图）；渲染器 / 预览各自注入
    typealias ImageLoader = (String) -> CGImage?

    /// 把一份水印画到 `canvas` 上（不改变 context 的 CTM / 裁剪，内部 save / restore GState）
    static func draw(_ watermark: Watermark,
                     in context: CGContext,
                     canvas: CGRect,
                     now: Date = Date(),
                     images: ImageLoader) {
        guard canvas.width > 0, canvas.height > 0 else { return }
        let opacity = Watermark.clampedOpacity(watermark.opacity)
        guard opacity > 0 else { return }

        // 图片水印：先取图（取不到 / 没有 assetID → 当没水印，不画任何东西）
        var image: CGImage?
        if watermark.kind == .image {
            guard !watermark.assetID.isEmpty,
                  let loaded = images(watermark.assetID),
                  loaded.width > 0, loaded.height > 0 else { return }
            image = loaded
        }

        guard let itemSize = WatermarkLayout.itemSize(
            for: watermark, canvasSize: canvas.size, now: now,
            imagePixelSize: { _ in image.map { CGSize(width: $0.width, height: $0.height) } }
        ) else { return }

        let centers = WatermarkLayout.centers(for: watermark, canvas: canvas, itemSize: itemSize, now: now)
        guard !centers.isEmpty else { return }
        let radians = Watermark.clampedAngle(watermark.angle) * .pi / 180

        // 文字：排版 / 量墨迹只做一次，每个格子复用同一条 CTLine
        var textArt: TextArt?
        if watermark.kind == .text {
            let text = WatermarkLayout.singleLine(WatermarkLayout.resolvedText(watermark.text, now: now))
            let fontSize = WatermarkLayout.fontSize(for: watermark, canvasSize: canvas.size)
            textArt = makeTextArt(text: text, fontFamily: watermark.fontFamily, fontSize: fontSize,
                                  color: watermark.color, opacity: opacity, stroke: watermark.stroke)
        }
        guard textArt != nil || image != nil else { return }

        for center in centers {
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: radians)
            if let textArt {
                draw(textArt, in: context)
            } else if let image {
                context.setAlpha(opacity)
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: -itemSize.width / 2, y: -itemSize.height / 2,
                                               width: itemSize.width, height: itemSize.height))
            }
            context.restoreGState()
        }
    }

    // MARK: - 文字

    private struct TextArt {
        /// 填充（文字色）
        let fillLine: CTLine
        /// 描边（与文字色相反；关掉描边时为 nil）
        let strokeLine: CTLine?
        /// 墨迹紧包围盒（相对排版原点，用来把文字居中对齐到格子中心）
        let inkBounds: CGRect
    }

    private static func makeTextArt(text: String, fontFamily: String, fontSize: CGFloat,
                                    color: NSColor, opacity: CGFloat, stroke: Bool) -> TextArt? {
        guard !text.isEmpty, fontSize > 0 else { return nil }
        let font = TextBoxRenderer.font(family: fontFamily, size: fontSize)
        let fillAlpha = min(max(opacity * color.alphaComponent, 0), 1)
        let fillAttributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color.withAlphaComponent(fillAlpha)
        ])
        let fillLine = CTLineCreateWithAttributedString(fillAttributed as CFAttributedString)
        let inkBounds = CTLineGetBoundsWithOptions(fillLine, [.useGlyphPathBounds])
        guard inkBounds.width.isFinite, inkBounds.height.isFinite,
              inkBounds.width > 0, inkBounds.height > 0 else { return nil }

        var strokeLine: CTLine?
        if stroke {
            // 描边色自动取与文字色相反的一侧（亮字深描边 / 暗字浅描边）；
            // strokeWidth 单位是字号百分比（正数 = 只描边），所以线宽跟着字号一起缩放
            let strokeColor = Watermark.strokeColor(for: color).withAlphaComponent(opacity)
            let strokeAttributed = NSAttributedString(string: text, attributes: [
                .font: font,
                .strokeColor: strokeColor,
                .strokeWidth: Watermark.strokeWidthPercent
            ])
            strokeLine = CTLineCreateWithAttributedString(strokeAttributed as CFAttributedString)
        }
        return TextArt(fillLine: fillLine, strokeLine: strokeLine, inkBounds: inkBounds)
    }

    /// 以墨迹中心为原点画一条水印文字（先描边、后填充，填充盖住描边内半 → 边缘干净）
    private static func draw(_ art: TextArt, in context: CGContext) {
        context.textMatrix = .identity
        let origin = CGPoint(x: -art.inkBounds.midX, y: -art.inkBounds.midY)
        if let strokeLine = art.strokeLine {
            context.textPosition = origin
            CTLineDraw(strokeLine, context)
        }
        context.textPosition = origin
        CTLineDraw(art.fillLine, context)
    }
}
