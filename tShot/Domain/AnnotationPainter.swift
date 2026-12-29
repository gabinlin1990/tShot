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
    /// - Parameter bounds: 画布 / 选区范围（视图坐标）：只用于测量线标签贴边时的自动翻转；nil = 不判断
    static func draw(_ annotations: [Annotation], mosaic: MosaicSource?,
                     bounds: CGRect? = nil, in context: CGContext) {
        for annotation in annotations {
            draw(annotation, mosaic: mosaic, bounds: bounds, in: context)
        }
    }

    /// 画一条标注（context 的 CTM 必须是「视图坐标」）
    static func draw(_ annotation: Annotation, mosaic: MosaicSource?,
                     bounds: CGRect? = nil, in context: CGContext) {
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
            if annotation.isMeasure {
                // 测量线：线身 + 两端刻度 + 实时像素数值标签（数值从几何现算，不落文档）
                drawMeasureLine(from: start, to: end, annotation: annotation,
                                pixelScale: pixelScale(for: mosaic), bounds: bounds ?? .null, in: context)
            } else {
                drawLine(from: start, to: end, color: annotation.color, lineWidth: lineWidth,
                         dash: annotation.lineStyle.dash, in: context)
            }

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

    // MARK: - 直线 / 测量

    /// 每点像素数（「数值标签的 px 口径」唯一来源）：
    /// 直接从马赛克源的「视图坐标 → 源图像素」映射取缩放，所以
    /// - 选区遮罩预览 = 屏幕 backingScaleFactor（底图按原始像素显示）；
    /// - 历史编辑窗口 = 源图像素 ÷ 画布点；
    /// - 导出 = 输出像素 ÷ 点（跟 `AnnotationRenderer` 的 CTM 同一口径）。
    /// 没有马赛克源（录屏实时标注等）时按 1:1 计。
    static func pixelScale(for mosaic: MosaicSource?) -> CGFloat {
        guard let transform = mosaic?.viewToImage else { return 1 }
        let determinant = transform.a * transform.d - transform.b * transform.c
        guard determinant.isFinite, determinant != 0 else { return 1 }
        let scale = abs(determinant).squareRoot()
        return scale.isFinite && scale > 0 ? scale : 1
    }

    /// 测量线：线身（线型照生效）+ 两端短竖刻度 + 水平数值标签（无底块，标注色文字 + 反差色描边）。
    /// 数值 = 两端视图坐标距离 × 每点像素数，四舍五入取整；永远现算，不存进文档。
    private static func drawMeasureLine(from start: CGPoint, to end: CGPoint, annotation: Annotation,
                                        pixelScale: CGFloat, bounds: CGRect, in context: CGContext) {
        guard start != end else { return }
        let color = annotation.color
        let lineWidth = annotation.lineWidth
        // 线身（测量线没有箭头头部；实线 / 虚线 / 点线照旧生效）
        drawLine(from: start, to: end, color: color, lineWidth: lineWidth,
                 dash: annotation.lineStyle.dash, in: context)
        // 两端短竖刻度：垂直平分端点，长度随线宽（刻度始终实线，虚线的线身也看得清端点）
        let ticks = MeasureAnnotation.tickSegments(from: start, to: end, lineWidth: lineWidth)
        if !ticks.isEmpty {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: [])
            context.beginPath()
            for tick in ticks {
                context.move(to: tick.start)
                context.addLine(to: tick.end)
            }
            context.strokePath()
        }
        // 数值标签
        let layout = MeasureAnnotation.labelLayout(from: start, to: end, lineWidth: lineWidth,
                                                   pixelScale: pixelScale,
                                                   placement: annotation.measureLabel, bounds: bounds)
        drawMeasureLabel(layout, color: color, in: context)
    }

    /// 测量数值标签：**背景透明**（不铺底块），标注色文字 + 反差色描边（halo）保证深浅底图都能读。
    /// **文字始终水平**：先把当前 CTM 的旋转 / 翻转 / 非等比缩放抵掉（只留一个统一缩放，
    /// 所以导出放大与画布旋转 / 翻转都不会把数字带歪）。
    private static func drawMeasureLabel(_ layout: MeasureAnnotation.LabelLayout, color: NSColor,
                                         in context: CGContext) {
        let metrics = layout.metrics
        let size = metrics.size
        guard size.width >= 1, size.height >= 1,
              layout.center.x.isFinite, layout.center.y.isFinite else { return }
        let ctm = context.ctm
        let determinant = ctm.a * ctm.d - ctm.b * ctm.c
        let deviceScale = (determinant.isFinite && determinant != 0) ? abs(determinant).squareRoot() : 1
        let center = layout.center.applying(ctm)
        guard deviceScale.isFinite, deviceScale > 0, center.x.isFinite, center.y.isFinite else { return }

        context.saveGState()
        defer { context.restoreGState() }
        // 换到设备空间（抵消 CTM 的旋转 / 翻转 / 非等比缩放），再按统一缩放在标签中心作画
        context.concatenate(ctm.inverted())
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: deviceScale, y: deviceScale)

        // 文字（等宽数字，数值变化时不抖）：标注色字 + 反差色描边（halo）。
        // halo 用 8 向偏移画反差色文字垫底，再叠标注色文字——比 CoreText strokeWidth 更可控、深浅底图都看得清。
        let outlined = NSAttributedString(string: metrics.text, attributes: [
            .font: MeasureAnnotation.labelFont(size: metrics.fontSize),
            .foregroundColor: color
        ])
        let halo = NSAttributedString(string: metrics.text, attributes: [
            .font: MeasureAnnotation.labelFont(size: metrics.fontSize),
            .foregroundColor: TextBoxRenderer.contrastColor(for: color)
        ])
        let haloLine = CTLineCreateWithAttributedString(halo as CFAttributedString)
        let line = CTLineCreateWithAttributedString(outlined as CFAttributedString)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let origin = CGPoint(x: -width / 2, y: -(ascent - descent) / 2)
        let haloRadius = MeasureAnnotation.labelOutlineWidth
        context.textMatrix = .identity
        for angle in stride(from: 0.0, to: Double.pi * 2, by: Double.pi / 4) {
            context.textPosition = CGPoint(x: origin.x + haloRadius * CGFloat(cos(angle)),
                                           y: origin.y + haloRadius * CGFloat(sin(angle)))
            CTLineDraw(haloLine, context)
        }
        context.textPosition = origin
        CTLineDraw(line, context)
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
        // 取样小图用父上下文的色彩空间（没有就跟随源图；都拿不到才回退 DeviceRGB）：
        // 与父上下文同色域时画回去不做色彩转换，马赛克色块与周围像素色值一致
        guard let smallContext = CGContext(
            data: nil,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: context.colorSpace ?? PixelColorSpace.output(for: image),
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
