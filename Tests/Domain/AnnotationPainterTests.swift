import Cocoa

private let tb = TestBed("AnnotationPainterTests.swift")

// 统一渲染（AnnotationPainter）单测：
// - 同一组标注在「预览路径」和「导出路径」下逐像素一致（1:1）
// - 导出时 CTM 的缩放/平移正确（2x 缩放下的线宽与位置）
// - 马赛克确实按块取样（同块像素被抹平）

/// 生成一张位图（白底 + 自定义绘制），返回像素尺寸的 CGImage
private func paintMakeImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(ctx)
    return ctx.makeImage()!
}

/// 把 CGImage 重新画进自己的缓冲区再取像素（CGImage 不保证是 RGBA 布局）
private func paintPixels(of image: CGImage) -> [UInt8] {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    data.withUnsafeMutableBytes { raw in
        let ctx = CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return data
}

/// 取像素（颜色分量 0–255）。y 用「从下往上」（与 CGContext 用户坐标一致）
private func paintPixel(_ data: [UInt8], width: Int, height: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    let row = height - 1 - y          // bitmap 内存第 0 行 = 图像最上面一行
    let index = (row * width + x) * 4
    return (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]))
}

private func paintIsRed(_ p: (r: Int, g: Int, b: Int)) -> Bool {
    p.r > 180 && p.g < 110 && p.b < 110
}

private func paintIsWhite(_ p: (r: Int, g: Int, b: Int)) -> Bool {
    p.r > 230 && p.g > 230 && p.b > 230
}

private func paintIsBlue(_ p: (r: Int, g: Int, b: Int)) -> Bool {
    p.b > 180 && p.r < 120 && p.g < 200
}

func runAnnotationPainterTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let red = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    let green = NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)

    // MARK: 1) 预览 == 导出（1:1，同一个 48×48 画布 / 底图 / 选区）

    let size = 48
    // 底图带条纹，便于测马赛克取样
    let base = paintMakeImage(width: size, height: size) { ctx in
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        for x in stride(from: 0, to: size, by: 8) {
            ctx.fill(CGRect(x: x, y: 0, width: 4, height: size))
        }
    }

    let sample: [Annotation] = [
        Annotation(shape: .rectangle(CGRect(x: 4, y: 4, width: 16, height: 12)), color: red, lineWidth: 2),
        Annotation(shape: .ellipse(rect: CGRect(x: 22, y: 2, width: 14, height: 10)), color: red, lineWidth: 2),
        Annotation(shape: .arrow(from: CGPoint(x: 24, y: 6), to: CGPoint(x: 40, y: 20)), color: blue, lineWidth: 2),
        Annotation(shape: .line(from: CGPoint(x: 26, y: 22), to: CGPoint(x: 42, y: 34)), color: blue, lineWidth: 2),
        Annotation(shape: .brush(points: [CGPoint(x: 6, y: 30), CGPoint(x: 12, y: 38), CGPoint(x: 20, y: 30)]),
                   color: green, lineWidth: 3),
        Annotation(shape: .text(rect: CGRect(x: 22, y: 26, width: 24, height: 16), text: "tShot", fontFamily: ""),
                   color: red, lineWidth: 10),
        Annotation(shape: .redaction(rect: CGRect(x: 30, y: 34, width: 14, height: 12), style: .mosaic),
                   color: .white, lineWidth: 4),
        Annotation(shape: .redaction(rect: CGRect(x: 30, y: 2, width: 14, height: 12), style: .gaussianBlur),
                   color: .white, lineWidth: 4),
        Annotation(shape: .redaction(rect: CGRect(x: 1, y: 1, width: 7, height: 7), style: .solidFill),
                   color: green, lineWidth: 4)
    ]

    // 预览路径：context 直接就是视图坐标（底图先画好）
    let previewImage: CGImage = {
        let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: size, height: size))
        let mosaic = AnnotationPainter.MosaicSource(
            image: base,
            viewToImage: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(size))
        )
        AnnotationPainter.draw(sample, mosaic: mosaic, in: ctx)
        return ctx.makeImage()!
    }()

    // 导出路径：AnnotationRenderer.render（selected 与图等大 → CTM 为恒等）
    let exportImage = AnnotationRenderer.render(
        on: base,
        selection: CGRect(x: 0, y: 0, width: size, height: size),
        annotations: sample
    )

    let previewPixels = paintPixels(of: previewImage)
    let exportPixels = paintPixels(of: exportImage)
    tb.expect(previewPixels == exportPixels, "预览与导出逐像素一致（5 种标注都参与）")
    tb.expect(previewPixels == exportPixels, "预览与导出逐像素一致（椭圆 / 直线等所有标注都参与）")

    // MARK: 1.5) 椭圆描边 / 直线描边：画的是椭圆轮廓（不是方框），直线没有箭头头部

    let shapeImage = paintMakeImage(width: 48, height: 48) { ctx in
        AnnotationPainter.draw([
            Annotation(shape: .ellipse(rect: CGRect(x: 4, y: 4, width: 20, height: 16)), color: red, lineWidth: 2),
            Annotation(shape: .line(from: CGPoint(x: 28, y: 6), to: CGPoint(x: 44, y: 22)),
                       color: blue, lineWidth: 2)
        ], mosaic: nil, in: ctx)
    }
    let shapePixels = paintPixels(of: shapeImage)
    // 椭圆外接矩形 (4,4,20,16)，线宽 2 收进矩形内侧 → 描边路径 (5,5,18,14)，中心 (14,12)
    tb.expect(paintIsRed(paintPixel(shapePixels, width: 48, height: 48, x: 5, y: 12)),
                "椭圆左边线落在 (5,12)")
    tb.expect(paintIsRed(paintPixel(shapePixels, width: 48, height: 48, x: 14, y: 19)),
                "椭圆上边线落在 (14,19)")
    tb.expect(paintIsWhite(paintPixel(shapePixels, width: 48, height: 48, x: 14, y: 12)),
                "椭圆中心保持空白（只有描边，不填充）")
    tb.expect(paintIsWhite(paintPixel(shapePixels, width: 48, height: 48, x: 5, y: 5)),
                "外接矩形角落不画（椭圆轮廓，不是方框）")
    // 直线 (28,6) → (44,22)，中点 (36,14) 在线上
    tb.expect(paintIsBlue(paintPixel(shapePixels, width: 48, height: 48, x: 36, y: 14)),
                "直线中点落在 (36,14)")
    tb.expect(paintIsWhite(paintPixel(shapePixels, width: 48, height: 48, x: 28, y: 22)),
                "直线外的点保持空白（没有箭头头部）")

    // MARK: 2) 导出 2x：视图 24 点 → 图 48 像素，线宽/位置随 CTM 缩放

    let white24 = paintMakeImage(width: 48, height: 48) { _ in }
    let scaled = AnnotationRenderer.render(
        on: white24,
        selection: CGRect(x: 0, y: 0, width: 24, height: 24),
        annotations: [
            Annotation(shape: .rectangle(CGRect(x: 4, y: 4, width: 10, height: 10)), color: red, lineWidth: 2)
        ]
    )
    let scaledPixels = paintPixels(of: scaled)
    // 方框路径（收进半个线宽）= 视图 (5,5)-(13,13)，线宽 2 点 = 4 像素；中点在 (5, 9) → 像素 (10, 18)
    tb.expect(paintIsRed(paintPixel(scaledPixels, width: 48, height: 48, x: 10, y: 18)),
                "2x 导出：方框左边线落在像素 x=10, y=18")
    tb.expect(paintIsRed(paintPixel(scaledPixels, width: 48, height: 48, x: 18, y: 26)),
                "2x 导出：方框上边线落在像素 x=18, y=26（y 翻转正确）")
    tb.expect(paintIsWhite(paintPixel(scaledPixels, width: 48, height: 48, x: 18, y: 18)),
                "2x 导出：方框内部保持白色")
    tb.expect(paintIsWhite(paintPixel(scaledPixels, width: 48, height: 48, x: 4, y: 4)),
                "2x 导出：方框外部保持白色")

    // MARK: 3) 马赛克按块取样：源图 40×40 竖条纹（周期 8：白 4 黑 4），格子 8 → 同块内被抹平

    let stripes = paintMakeImage(width: 40, height: 40) { ctx in
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        for x in stride(from: 0, to: 40, by: 8) {
            ctx.fill(CGRect(x: x, y: 0, width: 4, height: 40))
        }
    }
    let rawStripes = paintPixels(of: stripes)
    let sourcA = paintPixel(rawStripes, width: 40, height: 40, x: 1, y: 20)   // 原来白
    let sourcB = paintPixel(rawStripes, width: 40, height: 40, x: 6, y: 20)   // 原来黑
    tb.expect(sourcA.r > 230 && sourcB.r < 30, "条纹源图：x=1 白、x=6 黑（对照组）")

    let mosaiced = AnnotationRenderer.render(
        on: stripes,
        selection: CGRect(x: 0, y: 0, width: 40, height: 40),
        annotations: [
            Annotation(shape: .redaction(rect: CGRect(x: 0, y: 0, width: 40, height: 40), style: .mosaic),
                       color: .white, lineWidth: 8)
        ]
    )
    let mosaicPixels = paintPixels(of: mosaiced)
    let blockA = paintPixel(mosaicPixels, width: 40, height: 40, x: 1, y: 20)
    let blockB = paintPixel(mosaicPixels, width: 40, height: 40, x: 6, y: 20)
    tb.expect(blockA == blockB, "马赛克：同一格子内 x=1 与 x=6 被抹成同色（\(blockA) vs \(blockB)）")
    tb.expect(blockA.r > 40 && blockA.r < 220, "马赛克：格子颜色是黑白混合的中间值（\(blockA.r)）")

    // MARK: 4) 纯色色块：按颜色实心填充（矩形内盖住原图，外部不变）

    let filled = paintMakeImage(width: 24, height: 24) { ctx in
        AnnotationPainter.draw([
            Annotation(shape: .redaction(rect: CGRect(x: 4, y: 4, width: 10, height: 10), style: .solidFill),
                       color: red, lineWidth: 12)
        ], mosaic: nil, in: ctx)
    }
    let filledPixels = paintPixels(of: filled)
    tb.expect(paintIsRed(paintPixel(filledPixels, width: 24, height: 24, x: 8, y: 8)),
              "纯色色块：矩形内部被填充为指定颜色")
    tb.expect(paintIsRed(paintPixel(filledPixels, width: 24, height: 24, x: 13, y: 13)),
              "纯色色块：矩形右下角同样填充")
    tb.expect(paintIsWhite(paintPixel(filledPixels, width: 24, height: 24, x: 2, y: 2)),
              "纯色色块：矩形外部保持原样")
    tb.expect(paintIsWhite(paintPixel(filledPixels, width: 24, height: 24, x: 15, y: 15)),
              "纯色色块：矩形边界外不渗色")

    // MARK: 5) 高斯模糊：源图条纹被平滑（高对比被抹开，边缘不透明）

    let blurred = AnnotationRenderer.render(
        on: stripes,
        selection: CGRect(x: 0, y: 0, width: 40, height: 40),
        annotations: [
            Annotation(shape: .redaction(rect: CGRect(x: 0, y: 0, width: 40, height: 40), style: .gaussianBlur),
                       color: .white, lineWidth: 8)
        ]
    )
    let blurPixels = paintPixels(of: blurred)
    let blurWhiteSource = paintPixel(rawStripes, width: 40, height: 40, x: 1, y: 20)
    let blurBlackSource = paintPixel(rawStripes, width: 40, height: 40, x: 6, y: 20)
    let blurA = paintPixel(blurPixels, width: 40, height: 40, x: 1, y: 20)
    let blurB = paintPixel(blurPixels, width: 40, height: 40, x: 6, y: 20)
    tb.expect(blurWhiteSource.r - blurBlackSource.r > 200, "高斯模糊：源图条纹高对比（对照组）")
    tb.expect(blurA.r < 230 && blurB.r > 20, "高斯模糊：原本纯白/纯黑的点都被抹成中间灰（\(blurA.r) / \(blurB.r)）")
    tb.expect(abs(blurA.r - blurB.r) < 120, "高斯模糊：相邻明暗条纹被平滑（差 \(abs(blurA.r - blurB.r)) < 120）")
    let blurCorner = paintPixel(blurPixels, width: 40, height: 40, x: 0, y: 0)
    tb.expect(blurCorner.r > 20 && blurCorner.r < 230, "高斯模糊：边缘经 clamp 扩展后不透明（\(blurCorner.r)）")

    // MARK: 6) 不透明度：整体 alpha 生效，但隐私打码固定不透明
    let fadeDraw: (CGFloat, Bool) -> [UInt8] = { opacity, redaction in
        let image = paintMakeImage(width: 24, height: 24) { ctx in
            let annotation: Annotation
            if redaction {
                annotation = Annotation(shape: .redaction(rect: CGRect(x: 4, y: 4, width: 12, height: 12), style: .solidFill),
                                        color: red, lineWidth: 12, opacity: opacity)
            } else {
                annotation = Annotation(shape: .rectangle(CGRect(x: 4, y: 4, width: 12, height: 12)),
                                        color: red, lineWidth: 4, opacity: opacity)
            }
            AnnotationPainter.draw([annotation], mosaic: nil, in: ctx)
        }
        return paintPixels(of: image)
    }
    let fullStroke = paintPixel(fadeDraw(1, false), width: 24, height: 24, x: 5, y: 10)
    let halfStroke = paintPixel(fadeDraw(0.5, false), width: 24, height: 24, x: 5, y: 10)
    tb.expect(paintIsRed(fullStroke), "不透明度 1：方框边线是纯红")
    tb.expect(!paintIsRed(halfStroke), "不透明度 0.5：方框边线变淡（不再是纯红）")
    tb.expect(halfStroke.r > 230 && halfStroke.g > 120 && halfStroke.b > 110,
              "不透明度 0.5：与白底混合成浅红（\(halfStroke)）")
    let clippedOpacity = paintPixel(fadeDraw(0.01, false), width: 24, height: 24, x: 5, y: 10)
    tb.expect(clippedOpacity.g < 240, "不透明度下限 0.2：仍看得见（不会淡到几乎全白）")
    let solidRedaction = paintPixel(fadeDraw(0.2, true), width: 24, height: 24, x: 8, y: 8)
    tb.expect(paintIsRed(solidRedaction), "纯色打码忽略不透明度（避免露底），仍为纯红")

    // MARK: 7) 文本装饰：背景填充 / 边框描边 / 投影（统一走 TextBoxRenderer）
    let textRect = CGRect(x: 4, y: 10, width: 40, height: 24)
    func drawDecoratedText(_ decoration: TextDecoration) -> [UInt8] {
        let image = paintMakeImage(width: 48, height: 44) { ctx in
            AnnotationPainter.draw([
                Annotation(shape: .text(rect: textRect, text: "T", fontFamily: ""),
                           color: red, lineWidth: 16, textDecoration: decoration)
            ], mosaic: nil, in: ctx)
        }
        return paintPixels(of: image)
    }
    let noDeco = drawDecoratedText(.none)
    tb.expect(paintIsWhite(paintPixel(noDeco, width: 48, height: 44, x: 36, y: 14)),
              "无背景：文本右侧空白保持白色")
    let withBackground = drawDecoratedText(TextDecoration(background: true))
    tb.expect(paintIsRed(paintPixel(withBackground, width: 48, height: 44, x: 36, y: 14)),
              "背景开关：文本底色填充为标注色（右侧空白变红）")

    let withBorder = drawDecoratedText(TextDecoration(border: true))
    let borderPixel = paintPixel(withBorder, width: 48, height: 44, x: 4, y: 22)
    tb.expect(paintIsRed(borderPixel), "边框开关：左边缘描出边框（\(borderPixel)）")
    tb.expect(paintIsWhite(paintPixel(withBorder, width: 48, height: 44, x: 36, y: 14)),
              "只有边框：内部不铺背景色")
    tb.expect(paintIsWhite(paintPixel(noDeco, width: 48, height: 44, x: 4, y: 22)),
              "对照：无边框时左边缘为白")

    let withShadow = drawDecoratedText(TextDecoration(background: true, shadow: true))
    let shadowPixel = paintPixel(withShadow, width: 48, height: 44, x: 24, y: 7)
    tb.expect(!paintIsWhite(shadowPixel),
              "阴影开关：底色块下方出现投影（\(shadowPixel)）")
    let noShadowPixel = paintPixel(withBackground, width: 48, height: 44, x: 24, y: 7)
    tb.expect(paintIsWhite(noShadowPixel), "对照：未开阴影时底块下方仍为白")

    // MARK: 8) 线条线型（实线 / 虚线 / 点线）与双向箭头
    func drawRowLine(_ style: LineStyle) -> [UInt8] {
        let image = paintMakeImage(width: 48, height: 24) { ctx in
            AnnotationPainter.draw([
                Annotation(shape: .line(from: CGPoint(x: 4, y: 12), to: CGPoint(x: 44, y: 12)),
                           color: red, lineWidth: 2, lineStyle: style)
            ], mosaic: nil, in: ctx)
        }
        return paintPixels(of: image)
    }
    let solidLinePixels = drawRowLine(LineStyle(dash: .solid))
    let dashedLinePixels = drawRowLine(LineStyle(dash: .dashed))
    let dottedLinePixels = drawRowLine(LineStyle(dash: .dotted))
    tb.expect(paintIsRed(paintPixel(solidLinePixels, width: 48, height: 24, x: 12, y: 12)),
              "实线：x=12 处有红色笔画")
    tb.expect(paintIsWhite(paintPixel(dashedLinePixels, width: 48, height: 24, x: 12, y: 12)),
              "虚线：x=12 落在间隙里（白）")
    tb.expect(paintIsRed(paintPixel(dashedLinePixels, width: 48, height: 24, x: 7, y: 12)),
              "虚线：x=7 落在第一段实线上（红）")
    tb.expect(paintIsWhite(paintPixel(dottedLinePixels, width: 48, height: 24, x: 11, y: 12)),
              "点线：x=11 落在两点之间（白）")
    tb.expect(paintIsRed(paintPixel(dottedLinePixels, width: 48, height: 24, x: 4, y: 12)),
              "点线：x=4 落在第一个圆点上（红）")

    func drawArrow(_ style: LineStyle) -> [UInt8] {
        let image = paintMakeImage(width: 48, height: 24) { ctx in
            AnnotationPainter.draw([
                Annotation(shape: .arrow(from: CGPoint(x: 6, y: 12), to: CGPoint(x: 42, y: 12)),
                           color: blue, lineWidth: 4, lineStyle: style)
            ], mosaic: nil, in: ctx)
        }
        return paintPixels(of: image)
    }
    let singleArrowPixels = drawArrow(LineStyle(dash: .solid, arrowHead: .single))
    let doubleArrowPixels = drawArrow(LineStyle(dash: .solid, arrowHead: .double))
    tb.expect(paintIsWhite(paintPixel(singleArrowPixels, width: 48, height: 24, x: 16, y: 16)),
              "单向箭头：尾端附近无箭头翼（白）")
    tb.expect(paintIsBlue(paintPixel(doubleArrowPixels, width: 48, height: 24, x: 16, y: 16)),
              "双向箭头：尾端展开反向箭头翼（蓝）")
    tb.expect(paintIsBlue(paintPixel(doubleArrowPixels, width: 48, height: 24, x: 24, y: 12)),
              "双向箭头：箭身仍连在两端之间")
    let dashedArrowPixels = drawArrow(LineStyle(dash: .dashed, arrowHead: .single))
    tb.expect(paintIsBlue(paintPixel(dashedArrowPixels, width: 48, height: 24, x: 39, y: 12)),
              "虚线箭头：尖端头部保持实线（不会被虚线切碎）")

    // MARK: 9) 测量线：线身 + 两端刻度 + 水平数值标签（可读性底块）

    let measureFrom = CGPoint(x: 6, y: 20)
    let measureTo = CGPoint(x: 42, y: 20)

    /// 画一条测量线（48×48 画布）：可选虚线 / 标签自定义位置 / 旋转 CTM / 像素比
    func drawMeasure(dash: LineDashStyle = .solid,
                     placement: MeasureLabelPlacement? = nil,
                     pixelScale: CGFloat = 1,
                     rotate90: Bool = false) -> [UInt8] {
        let base = paintMakeImage(width: 48, height: 48) { _ in }
        let image = paintMakeImage(width: 48, height: 48) { ctx in
            if rotate90 {
                // 模拟「画布 / 导出被转过 90°」：CTM 带旋转，标签里的数字仍要水平
                ctx.translateBy(x: 48, y: 0)
                ctx.rotate(by: .pi / 2)
            }
            let mosaic = AnnotationPainter.MosaicSource(
                image: base,
                viewToImage: CGAffineTransform(a: pixelScale, b: 0, c: 0, d: -pixelScale,
                                               tx: 0, ty: 48 * pixelScale)
            )
            AnnotationPainter.draw([
                Annotation(shape: .line(from: measureFrom, to: measureTo), color: red, lineWidth: 2,
                           lineStyle: LineStyle(dash: dash), isMeasure: true, measureLabel: placement)
            ], mosaic: mosaic, bounds: CGRect(x: 0, y: 0, width: 48, height: 48), in: ctx)
        }
        return paintPixels(of: image)
    }

    // 两端刻度：横线 y = 20、线宽 2 → 刻度长 max(2×3, 6) = 6，在 x = 6 / 42 上下各伸出 3 点
    let measurePixels = drawMeasure()
    tb.expect(paintIsRed(paintPixel(measurePixels, width: 48, height: 48, x: 6, y: 22)),
              "测量线：起点处有竖向刻度（在线身上方 2 点）")
    tb.expect(paintIsRed(paintPixel(measurePixels, width: 48, height: 48, x: 42, y: 18)),
              "测量线：终点处有竖向刻度（在线身下方 2 点）")
    tb.expect(paintIsWhite(paintPixel(shapePixels, width: 48, height: 48, x: 28, y: 18)),
              "对照：普通直线同样位置没有刻度")
    // 数值标签（默认位置在线身上方）：背景透明（不铺实心底块），标注色文字（带反差描边）
    let measureLayout = MeasureAnnotation.labelLayout(from: measureFrom, to: measureTo, lineWidth: 2,
                                                      pixelScale: 1, placement: nil)
    tb.expectEqual(measureLayout.metrics.text, "36 px", "48 画布下的 36 点横线 → 标签 36 px")
    let labelRect = measureLayout.rect
    let labelLeftProbe = paintPixel(measurePixels, width: 48, height: 48,
                                    x: Int(labelRect.minX.rounded()) + 1,
                                    y: Int(labelRect.midY.rounded()))
    tb.expect(paintIsWhite(labelLeftProbe),
              "测量标签背景透明（左侧内边距处透出画布底色，不再是实心块）")
    tb.expect(labelRect.minY > 20 + 1, "默认标签整块落在线身上方（不压线）")
    var labelHasRedText = false
    for x in Int(labelRect.minX.rounded())..<Int(labelRect.maxX.rounded()) {
        for y in Int(labelRect.minY.rounded())..<Int(labelRect.maxY.rounded()) {
            if paintIsRed(paintPixel(measurePixels, width: 48, height: 48, x: x, y: y)) {
                labelHasRedText = true
                break
            }
        }
        if labelHasRedText { break }
    }
    tb.expect(labelHasRedText, "标签用标注色（红）写字")

    // 每点像素数来自「视图坐标 → 源图像素」映射：2x 口径下同一个 36 点 → 72 px（标签按现算的口径变宽）
    let retinaLayout = MeasureAnnotation.labelLayout(from: measureFrom, to: measureTo, lineWidth: 2,
                                                     pixelScale: 2, placement: nil)
    tb.expectEqual(retinaLayout.metrics.text, "72 px", "2x 口径：36 点 → 72 px")
    let wideScaleLayout = MeasureAnnotation.labelLayout(from: measureFrom, to: measureTo, lineWidth: 2,
                                                        pixelScale: 8, placement: nil)
    tb.expectEqual(wideScaleLayout.metrics.text, "288 px", "8x 口径：36 点 → 288 px")
    tb.expect(wideScaleLayout.rect.width > labelRect.width, "位数变多 → 标签变宽（数值随口径现算）")
    tb.expectEqual(AnnotationPainter.pixelScale(for: nil), 1, "没有马赛克源 → 按 1:1 计")
    let retinaMosaic = AnnotationPainter.MosaicSource(
        image: paintMakeImage(width: 96, height: 96) { _ in },
        viewToImage: CGAffineTransform(a: 2, b: 0, c: 0, d: -2, tx: 0, ty: 96)
    )
    tb.expectClose(AnnotationPainter.pixelScale(for: retinaMosaic), 2, "从 viewToImage 取每点像素数（2x）")

    // 线型照生效：虚线的线身有缝，但端点是刻度（实线）仍看得见
    let dashedMeasure = drawMeasure(dash: .dashed)
    tb.expect(paintIsRed(paintPixel(dashedMeasure, width: 48, height: 48, x: 6, y: 22)),
              "虚线测量线：端点刻度仍是实线")
    var dashedHasGap = false
    for x in 8...40 where paintIsWhite(paintPixel(dashedMeasure, width: 48, height: 48, x: x, y: 20)) {
        dashedHasGap = true
        break
    }
    tb.expect(dashedHasGap, "虚线测量线：线身照旧有间隙")

    // 画布旋转 90° 时数字仍水平：CTM 把视图 (x, y) 映射到设备 (48 - y, x)
    let draggedLayout = MeasureAnnotation.labelLayout(from: measureFrom, to: measureTo, lineWidth: 2,
                                                      pixelScale: 1, placement: MeasureLabelPlacement(along: 0.5, offset: -10))
    let rotatedPixels = drawMeasure(placement: MeasureLabelPlacement(along: 0.5, offset: -10), rotate90: true)
    let deviceCenter = CGPoint(x: 48 - draggedLayout.center.y, y: draggedLayout.center.x)
    let rotatedLabelRect = CGRect(x: deviceCenter.x - draggedLayout.rect.width / 2,
                                  y: deviceCenter.y - draggedLayout.rect.height / 2,
                                  width: draggedLayout.rect.width,
                                  height: draggedLayout.rect.height)
    var rotatedHasRedText = false
    for x in Int(rotatedLabelRect.minX.rounded())..<Int(rotatedLabelRect.maxX.rounded()) {
        for y in Int(rotatedLabelRect.minY.rounded())..<Int(rotatedLabelRect.maxY.rounded()) {
            if paintIsRed(paintPixel(rotatedPixels, width: 48, height: 48, x: x, y: y)) {
                rotatedHasRedText = true
                break
            }
        }
        if rotatedHasRedText { break }
    }
    tb.expect(rotatedHasRedText, "旋转 90° 导出：标签文字仍落在水平长条范围内（没被 CTM 带歪）")
    var rotatedVerticalHasRed = false
    for x in Int(deviceCenter.x.rounded() - 2)...Int(deviceCenter.x.rounded() + 2) {
        for y in Int(deviceCenter.y.rounded() + draggedLayout.rect.width / 2 - 3)...Int(deviceCenter.y.rounded() + draggedLayout.rect.width / 2) {
            if paintIsRed(paintPixel(rotatedPixels, width: 48, height: 48, x: x, y: y)) {
                rotatedVerticalHasRed = true
                break
            }
        }
        if rotatedVerticalHasRed { break }
    }
    tb.expect(!rotatedVerticalHasRed, "旋转 90° 导出：标签没有跟着转成竖条（水平标签之外没有红字）")

    // 导出路径（AnnotationRenderer）：测量线的刻度与数值标签照样烧进图里
    let exportBase = paintMakeImage(width: 48, height: 48) { _ in }
    let exportedMeasure = AnnotationRenderer.render(
        on: exportBase,
        selection: CGRect(x: 0, y: 0, width: 48, height: 48),
        annotations: [Annotation(shape: .line(from: measureFrom, to: measureTo), color: blue, lineWidth: 2,
                                 isMeasure: true)]
    )
    let exportedPixels = paintPixels(of: exportedMeasure)
    tb.expect(paintIsBlue(paintPixel(exportedPixels, width: 48, height: 48, x: 6, y: 22)),
              "导出：测量线两端刻度也烧进图里")
    var exportedHasBlueText = false
    for x in Int(labelRect.minX.rounded())..<Int(labelRect.maxX.rounded()) {
        for y in Int(labelRect.minY.rounded())..<Int(labelRect.maxY.rounded()) {
            if paintIsBlue(paintPixel(exportedPixels, width: 48, height: 48, x: x, y: y)) {
                exportedHasBlueText = true
                break
            }
        }
        if exportedHasBlueText { break }
    }
    tb.expect(exportedHasBlueText, "导出：数值标签文字也烧进图里（与预览同一份实现）")

    if tb.failures == 0 {
        print("✅ AnnotationPainter \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AnnotationPainter \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
