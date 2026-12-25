import Cocoa
import CoreImage
import CoreText

/// 标注的**唯一绘制实现**：屏幕预览（SelectionView）和最终导出（AnnotationRenderer）都调这里，
/// 保证所见即所得——以前两边各画各的，新加画笔/文本/马赛克之后容易走样。
///
/// 约定：
/// - 所有几何都用「视图坐标」：单位点、y 向上、左下原点（和 `Annotation` 里存的一致）。
/// - 调用方负责把 context 的 CTM 设好：预览时就是视图坐标本身；导出时由 `AnnotationRenderer`
///   把视图坐标映射到输出像素。线宽、字号、箭头头部、马赛克格子 / 模糊半径都随 CTM 一起缩放，
///   所以这里不需要第二套「点 → 像素」换算。
/// - 马赛克 / 高斯模糊要读源图取样，源图和「视图坐标 → 源图像素（左上原点）」的映射由
///   `MosaicSource` 提供：预览传整屏冻结图，导出传裁剪后的图。
enum AnnotationPainter {
    /// 打码取样源（马赛克 / 高斯模糊）
    struct MosaicSource {
        /// 源图（像素）
        let image: CGImage
        /// 视图坐标（左下原点，点）→ 源图像素（左上原点）
        let viewToImage: CGAffineTransform
    }

    /// 高斯模糊复用同一个 CIContext（线程安全；避免每次重绘都重建）
    private static let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    // MARK: - 对外入口

    /// 逐个画一组标注（context 的 CTM 必须是「视图坐标」）
    static func draw(_ annotations: [Annotation], mosaic: MosaicSource?, in context: CGContext) {
        for annotation in annotations {
            draw(annotation, mosaic: mosaic, in: context)
        }
    }

    /// 画一条标注（context 的 CTM 必须是「视图坐标」）
    static func draw(_ annotation: Annotation, mosaic: MosaicSource?, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }

        // 整体不透明度：打码区域保持完全不透明（避免淡开露出被遮挡内容）
        if case .redaction = annotation.shape {
            // 不应用 opacity
        } else {
            context.setAlpha(Annotation.clampedOpacity(annotation.opacity))
        }

        let lineWidth = annotation.lineWidth
        switch annotation.shape {
        case .rectangle(let rect):
            drawRectangle(rect, color: annotation.color, lineWidth: lineWidth, in: context)

        case .ellipse(let rect):
            drawEllipse(rect, color: annotation.color, lineWidth: lineWidth, in: context)

        case .arrow(let tail, let tip):
            drawArrow(from: tail, to: tip, color: annotation.color, lineWidth: lineWidth,
                      lineStyle: annotation.lineStyle, in: context)

        case .line(let start, let end):
            drawLine(from: start, to: end, color: annotation.color, lineWidth: lineWidth,
                     dash: annotation.lineStyle.dash, in: context)

        case .brush(let points):
            drawBrush(points, color: annotation.color, lineWidth: lineWidth, in: context)

        case .highlighter(let points):
            drawHighlighter(points, color: annotation.color, lineWidth: lineWidth, in: context)

        case .text(let rect, let text, let family):
            // lineWidth 对文本 = 字号
            TextBoxRenderer.draw(text: text, family: family, size: lineWidth,
                                 color: annotation.color, decoration: annotation.textDecoration,
                                 in: rect, context: context)

        case .step(let center, let number):
            drawStep(center: center, number: number, color: annotation.color, lineWidth: lineWidth, in: context)

        case .redaction(let rect, let style):
            drawRedaction(rect, style: style, color: annotation.color, lineWidth: lineWidth,
                          mosaic: mosaic, in: context)
        }
    }

    // MARK: - 方框

    private static func drawRectangle(_ rect: CGRect, color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        // 线宽收在矩形内侧（和屏幕上画的一致）
        let half = lineWidth / 2
        let inner = (rect.width > lineWidth && rect.height > lineWidth)
            ? rect.insetBy(dx: half, dy: half)
            : rect
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(inner)
    }

    // MARK: - 椭圆

    /// 外接矩形内画椭圆描边（和方框一样，线宽收在矩形内侧）
    private static func drawEllipse(_ rect: CGRect, color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        let half = lineWidth / 2
        let inner = (rect.width > lineWidth && rect.height > lineWidth)
            ? rect.insetBy(dx: half, dy: half)
            : rect
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.strokeEllipse(in: inner)
    }

    // MARK: - 线型虚线

    /// 线型对应的 CGContext 虚线模式（空数组 = 实线）
    static func dashLengths(for dash: LineDashStyle, lineWidth: CGFloat) -> [CGFloat] {
        let width = max(lineWidth, 1)
        switch dash {
        case .solid: return []
        case .dashed: return [max(width * 2.5, 6), max(width * 2, 5)]
        case .dotted: return [max(width * 0.15, 0.5), max(width * 1.8, 4)]
        }
    }

    // MARK: - 直线

    /// 直线段（和箭头线身同一套：圆头圆角，可虚线 / 点线；没有箭头头部）
    private static func drawLine(from start: CGPoint, to end: CGPoint,
                                 color: NSColor, lineWidth: CGFloat,
                                 dash: LineDashStyle = .solid, in context: CGContext) {
        guard start != end else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineDash(phase: 0, lengths: dashLengths(for: dash, lineWidth: lineWidth))
        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.setLineDash(phase: 0, lengths: [])
    }

    // MARK: - 箭头

    private static func drawArrow(from tail: CGPoint, to tip: CGPoint,
                                  color: NSColor, lineWidth: CGFloat,
                                  lineStyle: LineStyle = .plain, in context: CGContext) {
        guard tail != tip else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // 箭身：按线型（实线 / 虚线 / 点线）
        context.setLineDash(phase: 0, lengths: dashLengths(for: lineStyle.dash, lineWidth: lineWidth))
        context.beginPath()
        context.move(to: tail)
        context.addLine(to: tip)
        context.strokePath()
        // 箭头头部始终实线（虚线箭身也不会把箭头切碎）；双向时尾端再加一个反向箭头
        context.setLineDash(phase: 0, lengths: [])
        let heads = AnnotationGeometry.arrowHeads(from: tail, to: tip, lineWidth: lineWidth,
                                                  style: lineStyle.arrowHead)
        context.beginPath()
        for head in heads {
            context.move(to: head.left)
            context.addLine(to: head.apex)
            context.addLine(to: head.right)
        }
        context.strokePath()
    }

    // MARK: - 画笔

    private static func drawBrush(_ points: [CGPoint], color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        guard let first = points.first, points.count >= 2 else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: first)
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.strokePath()
    }

    // MARK: - 高亮笔

    /// 半透明粗折线（荧光笔效果）；线宽就是笔粗，alpha 固定 0.35
    private static func drawHighlighter(_ points: [CGPoint], color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        guard let first = points.first, points.count >= 2 else { return }
        context.setStrokeColor(color.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: first)
        for point in points.dropFirst() { context.addLine(to: point) }
        context.strokePath()
    }

    // MARK: - 序号

    /// 实心圆 + 居中数字；底色亮时用黑字、暗时用白字
    private static func drawStep(center: CGPoint, number: Int, color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        let radius = AnnotationGeometry.stepRadius(lineWidth: lineWidth)
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: circle)

        let text = "\(number)"
        let fontSize = radius * (text.count > 1 ? 0.78 : 1.05)
        let font = NSFont.boldSystemFont(ofSize: fontSize)
        let textColor: NSColor = isLight(color) ? .black : .white
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: textColor
        ])
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: center.x - width / 2,
                                       y: center.y - (ascent - descent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func isLight(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        return (0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent) > 0.62
    }

    // MARK: - 隐私打码（马赛克 / 高斯模糊 / 纯色色块）

    /// lineWidth 对打码：马赛克 = 格子大小（点），高斯模糊 = 模糊半径（点）；纯色色块用 color 填充
    private static func drawRedaction(_ rect: CGRect, style: RedactionStyle, color: NSColor,
                                      lineWidth: CGFloat, mosaic: MosaicSource?, in context: CGContext) {
        guard rect.width >= 1, rect.height >= 1 else { return }
        switch style {
        case .mosaic:
            drawMosaic(rect, blockSize: lineWidth, mosaic: mosaic, in: context)
        case .gaussianBlur:
            drawGaussianBlur(rect, radius: lineWidth, mosaic: mosaic, in: context)
        case .solidFill:
            context.setFillColor(color.cgColor)
            context.fill(rect)
        }
    }

    /// 像素化：从源图裁出对应区域 → 缩小取样（取平均色块）→ 最近邻放大铺回标注矩形
    private static func drawMosaic(_ rect: CGRect, blockSize: CGFloat, mosaic: MosaicSource?,
                                   in context: CGContext) {
        guard let mosaic, rect.width >= 1, rect.height >= 1 else { return }
        let image = mosaic.image
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        // 视图坐标 → 源图像素区（左上原点）
        let pixelRect = rect.applying(mosaic.viewToImage).standardized.integral
        let clipped = pixelRect.intersection(imageBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              let source = image.cropping(to: clipped) else { return }

        // 源图每 1 点对应多少像素（viewToImage 只有缩放 + 平移，没有旋转）
        let scale = abs(mosaic.viewToImage.a)
        let blockPx = max(2, blockSize * scale)
        let smallWidth = max(1, Int((clipped.width / blockPx).rounded(.up)))
        let smallHeight = max(1, Int((clipped.height / blockPx).rounded(.up)))
        guard let smallContext = CGContext(
            data: nil,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        smallContext.interpolationQuality = .medium
        smallContext.draw(source, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return }

        context.saveGState()
        context.interpolationQuality = .none   // 最近邻放大 → 方块马赛克
        context.draw(smallImage, in: rect)
        context.restoreGState()
    }

    /// 高斯模糊：从源图裁出对应区域 → CoreImage CIGaussianBlur（先 clamp 扩展避免边缘透明）→ 画回标注矩形
    private static func drawGaussianBlur(_ rect: CGRect, radius: CGFloat, mosaic: MosaicSource?,
                                         in context: CGContext) {
        guard let mosaic, rect.width >= 1, rect.height >= 1 else { return }
        let image = mosaic.image
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        // 视图坐标 → 源图像素区（左上原点）
        let pixelRect = rect.applying(mosaic.viewToImage).standardized
        let clipped = pixelRect.intersection(imageBounds).integral
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              let source = image.cropping(to: clipped) else { return }

        // 模糊半径按「源图像素」算：视图点 × 源图每点像素数
        let scale = abs(mosaic.viewToImage.a)
        let pixelRadius = max(1, radius * scale)
        let input = CIImage(cgImage: source)
        let blurred = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: pixelRadius])
            .cropped(to: input.extent)
        guard let output = ciContext.createCGImage(blurred, from: input.extent) else { return }

        // 画回「被裁区域」在视图坐标里的位置（标注超出源图时只画交集，不拉伸）
        let viewRect = clipped.applying(mosaic.viewToImage.inverted()).standardized
        context.saveGState()
        context.clip(to: rect)
        context.interpolationQuality = .medium
        context.draw(output, in: viewRect)
        context.restoreGState()
    }
}
