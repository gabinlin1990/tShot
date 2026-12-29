import Cocoa
import CoreText

/// 导出装饰模板（设置 → 截图 → 导出装饰）。
/// 默认 `.none`：与旧版导出完全一致（`decorate` 直接返回同一张图对象，不重编码、不额外占内存）。
/// 目前只有一套 `.paper`（纸感）：暖白点阵底 + 白色相框 + 柔和投影 + 右下角署名，全部程序绘制、不打包位图。
/// 只作用于「保存 / 自动保存成图片」路径；复制到剪贴板、贴图、暂存库保持原图。
enum ExportDecorationStyle: String, CaseIterable, Codable, Hashable {
    case none
    case paper

    var title: String {
        switch self {
        case .none: return L10n.t("无", "None")
        case .paper: return L10n.t("纸感", "Paper")
        }
    }
}

/// 「纸感」装饰的版面几何（纯计算、可单测）：给一张 w×h 的图，算出输出画布、白边相框、截图、署名区的像素位置。
/// 所有尺寸按短边比例推导，16:9 / 4:3 / 1:1 等任意长宽比都自适应；坐标是输出画布像素（左下原点，y 向上）。
struct PaperDecorationLayout: Equatable {
    /// 输出画布单边上限（超过不装饰，避免极端长图建出超大位图）
    static let maxOutputDimension = 32768
    /// 输出画布总像素上限（约 256MB RGBA；4K 屏 ~11M、很长的长截图 ~43M 都在上限内）
    static let maxOutputPixels = 64_000_000
    /// 太小的图不装饰（边距 / 圆角比例会失真）
    static let minimumImageSide = 8
    /// 右下角署名占位文案
    static let defaultSignature = "tShot"

    let outputWidth: Int
    let outputHeight: Int
    /// 源图在输出画布里的位置（与原图像素 1:1，不缩放、不重采样）
    let imageRect: CGRect
    /// 白边相框外框（= imageRect 外扩 frameWidth）
    let cardRect: CGRect
    /// 白边相框宽度
    let frameWidth: CGFloat
    /// 相框圆角 / 截图内圆角
    let cardCornerRadius: CGFloat
    let imageCornerRadius: CGFloat
    /// 柔和向下投影（y 向上坐标系里向下是负 y）
    let shadowOffset: CGSize
    let shadowBlur: CGFloat
    /// 背景轻点阵：间距 / 点半径
    let dotSpacing: CGFloat
    let dotRadius: CGFloat
    /// 右下角署名槽位（底边距内、与相框右边对齐）与字号
    let signatureRect: CGRect
    let signatureFontSize: CGFloat
    let signatureText: String

    static func make(imageWidth: Int, imageHeight: Int,
                     signature: String = defaultSignature) -> PaperDecorationLayout? {
        guard imageWidth >= minimumImageSide, imageHeight >= minimumImageSide else { return nil }
        let w = CGFloat(imageWidth)
        let h = CGFloat(imageHeight)
        let unit = min(w, h)

        // 留白 / 相框 / 圆角 / 投影 / 点阵都按短边比例取整（整数像素，避免半像素发虚）
        let frameWidth = max(6, (unit * 0.018).rounded())
        let padX = max(14, (unit * 0.060).rounded())
        let padTop = max(14, (unit * 0.060).rounded())
        // 底边距比上 / 左右宽一点，留给右下角署名
        let padBottom = max(26, (unit * 0.092).rounded())

        let outW = imageWidth + Int(padX + frameWidth) * 2
        let outH = imageHeight + Int(padTop + padBottom + frameWidth * 2)
        guard outW > 0, outH > 0,
              outW <= maxOutputDimension, outH <= maxOutputDimension,
              !outW.multipliedReportingOverflow(by: outH).overflow,
              outW * outH <= maxOutputPixels else { return nil }

        let imageRect = CGRect(x: padX + frameWidth, y: padBottom + frameWidth, width: w, height: h)
        let cardRect = imageRect.insetBy(dx: -frameWidth, dy: -frameWidth)
        let corner = max(8, (unit * 0.022).rounded())
        let innerCorner = max(3, (corner - frameWidth * 0.55).rounded())
        let shadowOffset = CGSize(width: 0, height: -max(4, (unit * 0.020).rounded()))
        let shadowBlur = max(8, (unit * 0.045).rounded())
        let dotSpacing = max(14, (unit * 0.042).rounded())
        let dotRadius = max(1, (unit * 0.0016).rounded())
        let fontSize = max(9, (unit * 0.022).rounded())
        let slotWidth = max(72, (unit * 0.30).rounded())
        let signatureRect = CGRect(x: cardRect.maxX - slotWidth, y: 0, width: slotWidth, height: padBottom)

        return PaperDecorationLayout(
            outputWidth: outW,
            outputHeight: outH,
            imageRect: imageRect,
            cardRect: cardRect,
            frameWidth: frameWidth,
            cardCornerRadius: corner,
            imageCornerRadius: innerCorner,
            shadowOffset: shadowOffset,
            shadowBlur: shadowBlur,
            dotSpacing: dotSpacing,
            dotRadius: dotRadius,
            signatureRect: signatureRect,
            signatureFontSize: fontSize,
            signatureText: signature
        )
    }
}

/// 导出装饰的唯一绘制实现（保存 / 自动保存 / 设置页小预览都走这里）：
/// - `.none` 直接返回原图对象（逐字节一致、零成本）；
/// - `.paper` 用 `CanvasBuffer.renderImage`（mmap 画布，建不出映射回退堆上下文）画好整张输出，
///   色域沿用源图的 RGB 色彩空间（`PixelColorSpace.output`，P3 源图保持 P3、截图像素不转换），
///   截图在相框里按原尺寸 1:1 贴合（`interpolationQuality = .none`），不放大缩小、不重采样。
enum ExportDecorator {
    /// 回退用的 sRGB 色彩空间（渐变 / 点阵 / 相框 / 署名这些装饰色的解释空间；
    /// 画进 P3 画布时由 CoreGraphics 自动换算，观感一致）
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// 按模板给图套装饰；`.none` 原样返回同一对象，`.paper` 建不出版面 / 映射失败时回退原图（绝不丢图）
    static func decorate(_ image: CGImage, style: ExportDecorationStyle) -> CGImage {
        switch style {
        case .none:
            return image
        case .paper:
            return paperDecorated(image) ?? image
        }
    }

    /// 按导出偏好里的模板套装饰（读 `OutputPreferences.exportDecoration`）
    static func decorate(_ image: CGImage, preferences: OutputPreferences) -> CGImage {
        decorate(image, style: preferences.exportDecoration)
    }

    /// 单独暴露纸感绘制（单测 / 诊断用）：版面不合法或渲染失败返回 nil
    static func paperDecorated(_ image: CGImage, signature: String = PaperDecorationLayout.defaultSignature) -> CGImage? {
        guard let layout = PaperDecorationLayout.make(imageWidth: image.width, imageHeight: image.height,
                                                      signature: signature) else { return nil }
        let space = PixelColorSpace.output(for: image)
        return CanvasBuffer.renderImage(width: layout.outputWidth, height: layout.outputHeight,
                                        colorSpace: space) { context in
            drawPaper(image, layout: layout, in: context)
        }
    }

    // MARK: - 纸感绘制

    private static func makeColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGB, components: [r, g, b, a]) ?? CGColor(gray: 1, alpha: 1)
    }

    /// 纸感底色：顶部暖白 → 底部米色
    static let paperTopColor = (r: 0.988, g: 0.977, b: 0.957)
    static let paperBottomColor = (r: 0.941, g: 0.902, b: 0.843)

    private static func drawPaper(_ image: CGImage, layout l: PaperDecorationLayout, in context: CGContext) {
        let width = CGFloat(l.outputWidth)
        let height = CGFloat(l.outputHeight)

        // 1. 暖白 / 米色竖向渐变底
        let top = makeColor(paperTopColor.r, paperTopColor.g, paperTopColor.b, 1)
        let bottom = makeColor(paperBottomColor.r, paperBottomColor.g, paperBottomColor.b, 1)
        let locations: [CGFloat] = [0, 1]
        if let gradient = CGGradient(colorsSpace: sRGB, colors: [top, bottom] as CFArray, locations: locations) {
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: 0, y: height),
                                       end: CGPoint(x: 0, y: 0),
                                       options: [])
        }

        // 2. 轻点阵底纹（程序画，不存位图）：均匀网格上的小圆点，被相框盖住的位置跳过
        context.setFillColor(makeColor(0.47, 0.38, 0.28, 0.16))
        let spacing = l.dotSpacing
        let radius = l.dotRadius
        let covered = l.cardRect.insetBy(dx: -radius - 1, dy: -radius - 1)
        let startX = width.truncatingRemainder(dividingBy: spacing) / 2
        let startY = height.truncatingRemainder(dividingBy: spacing) / 2
        var y = startY
        while y < height {
            var x = startX
            while x < width {
                if !covered.contains(CGPoint(x: x, y: y)) {
                    context.fillEllipse(in: CGRect(x: x - radius, y: y - radius,
                                                   width: radius * 2, height: radius * 2))
                }
                x += spacing
            }
            y += spacing
        }

        // 3. 白色相框卡片 + 柔和向下投影（阴影只作用在这次填充上）
        let cardPath = CGPath(roundedRect: l.cardRect, cornerWidth: l.cardCornerRadius,
                              cornerHeight: l.cardCornerRadius, transform: nil)
        context.saveGState()
        context.setShadow(offset: l.shadowOffset, blur: l.shadowBlur, color: makeColor(0.18, 0.13, 0.08, 0.30))
        context.addPath(cardPath)
        context.setFillColor(makeColor(1.0, 0.996, 0.988, 1))
        context.fillPath()
        context.restoreGState()
        // 相框极细描边：白框在浅色底上也有边界
        context.addPath(cardPath)
        context.setStrokeColor(makeColor(0.42, 0.34, 0.24, 0.16))
        context.setLineWidth(max(1, (l.frameWidth * 0.08).rounded()))
        context.strokePath()

        // 4. 截图：圆角裁剪，原尺寸 1:1 贴合（不缩放 / 不重采样，色域与上下文一致时像素原样）
        context.saveGState()
        let imagePath = CGPath(roundedRect: l.imageRect, cornerWidth: l.imageCornerRadius,
                               cornerHeight: l.imageCornerRadius, transform: nil)
        context.addPath(imagePath)
        context.clip()
        context.interpolationQuality = .none
        context.draw(image, in: l.imageRect)
        context.restoreGState()

        // 5. 右下角署名（CoreText 排版，按墨迹右对齐并垂直居中在底边距里）
        drawSignature(l.signatureText, layout: l, in: context)
    }

    private static func drawSignature(_ text: String, layout l: PaperDecorationLayout, in context: CGContext) {
        guard !text.isEmpty, l.signatureFontSize > 0 else { return }
        let font = NSFont.systemFont(ofSize: l.signatureFontSize, weight: .semibold)
        let inkColor = NSColor(srgbRed: 0.44, green: 0.36, blue: 0.27, alpha: 0.62)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: inkColor,
            .kern: l.signatureFontSize * 0.04
        ])
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        guard ink.width.isFinite, ink.height.isFinite, ink.width > 0, ink.height > 0 else { return }
        let slot = l.signatureRect
        let origin = CGPoint(x: slot.maxX - ink.maxX, y: slot.midY - ink.midY)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - 设置页示意小预览

    /// 示意截图（纯程序画的「一页截图」占位：浅底 + 蓝色标题条 + 几行文字 + 右下角橙色圆点）。
    /// 与最终导出一样走 mmap 画布，只在设置页画小预览时调用。
    static func previewSampleImage(width: Int = 320, height: Int = 200) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        return CanvasBuffer.renderImage(width: width, height: height, colorSpace: sRGB) { context in
            let w = CGFloat(width), h = CGFloat(height)
            context.setFillColor(makeColor(0.965, 0.972, 0.984, 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let barHeight = (h * 0.22).rounded()
            context.setFillColor(makeColor(0.18, 0.42, 0.92, 1))
            context.fill(CGRect(x: 0, y: h - barHeight, width: w, height: barHeight))
            context.setFillColor(makeColor(0.72, 0.76, 0.83, 1))
            let lineHeight = max(4, (h * 0.045).rounded())
            for index in 0..<4 {
                let lineWidth = w * (index == 3 ? 0.42 : 0.68)
                let top = h - barHeight - CGFloat(index + 1) * (lineHeight * 2.1)
                context.fill(CGRect(x: w * 0.08, y: top, width: lineWidth, height: lineHeight))
            }
            let dotSide = (w * 0.12).rounded()
            context.setFillColor(makeColor(0.98, 0.56, 0.20, 1))
            context.fillEllipse(in: CGRect(x: w * 0.76, y: h * 0.12, width: dotSide, height: dotSide))
        }
    }

    /// 设置页小预览用图：按模板给示意截图套装饰（`.none` = 示意截图原样）
    static func previewCGImage(style: ExportDecorationStyle) -> CGImage? {
        guard let sample = previewSampleImage() else { return nil }
        return decorate(sample, style: style)
    }
}
