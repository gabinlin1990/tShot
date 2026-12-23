import Cocoa

/// 美化导出：把截图按原像素贴进一张更大的画布，四周留白 + 圆角 + 柔和投影 + 渐变 / 纯色背景。
/// 全部是纯函数 / 纯几何，可离屏渲染单测：
/// - `layout(pixelSize:)`：画布尺寸、原图放置矩形、圆角与投影参数
/// - `render(_:layout:style:)`：实际绘制（CoreGraphics）
/// - `beautify(_:options:)`：给调用方用的入口（关闭时原样返回，保证现有输出逐字节不变）
enum ScreenshotBeautifier {
    /// 留白 = 原图长边 × 5%（约 4~6% 区间的中值）
    static let paddingRatio: CGFloat = 0.05
    /// 留白下限 / 上限（像素，按 2x 密度取，夹在合理范围）
    static let minPadding: CGFloat = 24
    static let maxPadding: CGFloat = 160
    /// 截图圆角半径（像素，2x 密度下 12~18px 区间取 14 = 7pt）
    static let cornerRadius: CGFloat = 14
    /// 柔和投影：模糊半径 / 向下偏移（像素，2x 密度）
    static let shadowBlur: CGFloat = 28
    static let shadowDrop: CGFloat = 12

    /// 一个背景色标（0~1 的 sRGB 分量）
    struct RGB: Equatable {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
    }

    /// 布局结果（全部像素；CG 坐标：左下原点、y 向上，与 `CGContext` 一致）
    struct Layout: Equatable {
        /// 输出画布像素尺寸（= 原图 + 四周留白）
        let canvasSize: CGSize
        /// 原截图在画布里的放置矩形（1:1 原像素，不缩放）
        let imageRect: CGRect
        /// 截图圆角半径（像素）
        let cornerRadius: CGFloat
        /// 投影模糊半径（像素）
        let shadowBlur: CGFloat
        /// 投影偏移（像素，y 负 = 向下）
        let shadowOffset: CGSize
    }

    // MARK: - 纯几何

    /// 四周留白像素：原图长边 × `paddingRatio`，夹在 [minPadding, maxPadding]；尺寸非法返回 0
    static func padding(forPixelSize pixelSize: CGSize) -> CGFloat {
        let longSide = max(pixelSize.width, pixelSize.height)
        guard longSide > 0 else { return 0 }
        return min(max((longSide * paddingRatio).rounded(), minPadding), maxPadding)
    }

    /// 画布布局：原图按原像素居中放置，四周留白；尺寸非法（≤ 0）返回 nil
    static func layout(pixelSize: CGSize) -> Layout? {
        let width = pixelSize.width.rounded()
        let height = pixelSize.height.rounded()
        guard width >= 1, height >= 1 else { return nil }
        let padding = padding(forPixelSize: CGSize(width: width, height: height))
        let imageRect = CGRect(x: padding, y: padding, width: width, height: height)
        return Layout(
            canvasSize: CGSize(width: imageRect.width + padding * 2,
                               height: imageRect.height + padding * 2),
            imageRect: imageRect,
            cornerRadius: cornerRadius,
            shadowBlur: shadowBlur,
            shadowOffset: CGSize(width: 0, height: -shadowDrop)
        )
    }

    /// 美化后画布相对原图的放大比例 → 屏幕占用尺寸（点）同步放大，
    /// 保证暂存 / 缩略通知里每点像素密度不变（不会显得别扭）。尺寸非法时原样返回。
    static func scaledPointSize(_ pointSize: CGSize, sourcePixelSize: CGSize) -> CGSize {
        guard let layout = layout(pixelSize: sourcePixelSize),
              layout.imageRect.width > 0, layout.imageRect.height > 0 else {
            return pointSize
        }
        return CGSize(
            width: pointSize.width * layout.canvasSize.width / layout.imageRect.width,
            height: pointSize.height * layout.canvasSize.height / layout.imageRect.height
        )
    }

    // MARK: - 背景色标（纯数据）

    /// 各风格的背景色标：1 个 = 纯色；2 个 = 从左上到右下的线性渐变
    static func backgroundStops(for style: BeautifyBackgroundStyle) -> [RGB] {
        switch style {
        case .gradientBluePurple:
            return [RGB(red: 0.24, green: 0.32, blue: 0.86),
                    RGB(red: 0.55, green: 0.27, blue: 0.85)]
        case .gradientWarmOrange:
            return [RGB(red: 0.98, green: 0.62, blue: 0.24),
                    RGB(red: 0.90, green: 0.28, blue: 0.36)]
        case .solidDark:
            return [RGB(red: 0.12, green: 0.13, blue: 0.16)]
        }
    }

    // MARK: - 绘制

    /// 给调用方用的入口：关闭时原样返回原图（输出逐字节不变）；
    /// 开启时返回美化后的图，尺寸非法 / 上下文创建失败返回 nil（调用方退回原图）。
    static func beautify(_ image: CGImage, options: BeautifyOptions) -> CGImage? {
        guard options.enabled else { return image }
        guard let layout = layout(pixelSize: CGSize(width: image.width, height: image.height)) else {
            return nil
        }
        return render(image, layout: layout, style: options.backgroundStyle)
    }

    /// 实际绘制：背景（渐变 / 纯色）→ 圆角矩形投影 → 圆角裁剪贴原图（1:1 原像素，不重采样）
    static func render(_ image: CGImage, layout: Layout, style: BeautifyBackgroundStyle) -> CGImage? {
        let canvasWidth = Int(layout.canvasSize.width)
        let canvasHeight = Int(layout.canvasSize.height)
        // 统一 sRGB：色标分量在任何显示器 / 色彩配置下都得到同一张图，分享出去颜色一致
        let colorSpace = sRGBColorSpace
        guard canvasWidth > 0, canvasHeight > 0,
              let ctx = CGContext(
                data: nil,
                width: canvasWidth,
                height: canvasHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // 1) 背景画布
        drawBackground(in: ctx, size: layout.canvasSize, style: style)

        let path = CGPath(roundedRect: layout.imageRect,
                          cornerWidth: layout.cornerRadius,
                          cornerHeight: layout.cornerRadius,
                          transform: nil)

        // 2) 柔和投影：先带阴影填充圆角矩形本体（随后被原图盖住）
        ctx.saveGState()
        ctx.setShadow(offset: layout.shadowOffset, blur: layout.shadowBlur,
                      color: makeColor(red: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.addPath(path)
        ctx.setFillColor(makeColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        // 3) 圆角裁剪后按原像素贴原图（不做缩放，清晰度不变）
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .none
        ctx.draw(image, in: layout.imageRect)
        ctx.restoreGState()

        return ctx.makeImage() ?? image
    }

    /// 统一 sRGB 色彩空间（拿不到就退回 device RGB，不会崩）
    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    private static func makeColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> CGColor {
        CGColor(colorSpace: sRGBColorSpace, components: [red, green, blue, alpha])
            ?? CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// 画背景：1 个色标 = 纯色填充；2 个色标 = 左上 → 右下的线性渐变（铺满整张画布）
    private static func drawBackground(in ctx: CGContext, size: CGSize, style: BeautifyBackgroundStyle) {
        let colors = backgroundStops(for: style).map {
            makeColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1)
        }
        guard let first = colors.first else { return }
        let fullRect = CGRect(origin: .zero, size: size)
        guard colors.count >= 2,
              let gradient = CGGradient(colorsSpace: sRGBColorSpace,
                                        colors: colors as CFArray,
                                        locations: [0, 1]) else {
            ctx.setFillColor(first)
            ctx.fill(fullRect)
            return
        }
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: 0, y: size.height),
                               end: CGPoint(x: size.width, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}
