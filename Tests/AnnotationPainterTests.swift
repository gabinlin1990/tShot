import Cocoa

// 统一渲染（AnnotationPainter）单测：
// - 同一组标注在「预览路径」和「导出路径」下逐像素一致（1:1）
// - 导出时 CTM 的缩放/平移正确（2x 缩放下的线宽与位置）
// - 马赛克确实按块取样（同块像素被抹平）
private var paintFailures = 0
private var paintChecks = 0

private func paintExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    paintChecks += 1
    if !condition {
        paintFailures += 1
        print("  ✗ AnnotationPainterTests.swift:\(line)  \(message)")
    }
}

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

func runAnnotationPainterTests() -> Int {
    paintFailures = 0
    paintChecks = 0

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
        Annotation(shape: .arrow(from: CGPoint(x: 24, y: 6), to: CGPoint(x: 40, y: 20)), color: blue, lineWidth: 2),
        Annotation(shape: .brush(points: [CGPoint(x: 6, y: 30), CGPoint(x: 12, y: 38), CGPoint(x: 20, y: 30)]),
                   color: green, lineWidth: 3),
        Annotation(shape: .text(rect: CGRect(x: 22, y: 26, width: 24, height: 16), text: "tShot", fontFamily: ""),
                   color: red, lineWidth: 10),
        Annotation(shape: .mosaic(rect: CGRect(x: 30, y: 34, width: 14, height: 12)), color: .white, lineWidth: 4)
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
    paintExpect(previewPixels == exportPixels, "预览与导出逐像素一致（5 种标注都参与）")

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
    paintExpect(paintIsRed(paintPixel(scaledPixels, width: 48, height: 48, x: 10, y: 18)),
                "2x 导出：方框左边线落在像素 x=10, y=18")
    paintExpect(paintIsRed(paintPixel(scaledPixels, width: 48, height: 48, x: 18, y: 26)),
                "2x 导出：方框上边线落在像素 x=18, y=26（y 翻转正确）")
    paintExpect(paintIsWhite(paintPixel(scaledPixels, width: 48, height: 48, x: 18, y: 18)),
                "2x 导出：方框内部保持白色")
    paintExpect(paintIsWhite(paintPixel(scaledPixels, width: 48, height: 48, x: 4, y: 4)),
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
    paintExpect(sourcA.r > 230 && sourcB.r < 30, "条纹源图：x=1 白、x=6 黑（对照组）")

    let mosaiced = AnnotationRenderer.render(
        on: stripes,
        selection: CGRect(x: 0, y: 0, width: 40, height: 40),
        annotations: [
            Annotation(shape: .mosaic(rect: CGRect(x: 0, y: 0, width: 40, height: 40)), color: .white, lineWidth: 8)
        ]
    )
    let mosaicPixels = paintPixels(of: mosaiced)
    let blockA = paintPixel(mosaicPixels, width: 40, height: 40, x: 1, y: 20)
    let blockB = paintPixel(mosaicPixels, width: 40, height: 40, x: 6, y: 20)
    paintExpect(blockA == blockB, "马赛克：同一格子内 x=1 与 x=6 被抹成同色（\(blockA) vs \(blockB)）")
    paintExpect(blockA.r > 40 && blockA.r < 220, "马赛克：格子颜色是黑白混合的中间值（\(blockA.r)）")

    if paintFailures == 0 {
        print("✅ AnnotationPainter \(paintChecks) 项断言全部通过")
    } else {
        print("❌ AnnotationPainter \(paintFailures)/\(paintChecks) 项断言失败")
    }
    return paintFailures
}
