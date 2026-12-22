import Cocoa
import CoreGraphics

// 跨屏拼接的**位图级**单测：真的建 CGImage、真的拼、真的读像素。
// 几何方案由 CrossScreenComposeTests 覆盖，这里专门盯住「按放置矩形画进 CGContext 时的 y 翻转」
// 这类几何正确但画出来上下颠倒的坑。
private var stFailures = 0
private var stChecks = 0

private func stExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    stChecks += 1
    if !condition {
        stFailures += 1
        print("  ✗ CrossScreenStitchTests.swift:\(line)  \(message)")
    }
}

private func stExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    stChecks += 1
    if actual != expected {
        stFailures += 1
        print("  ✗ CrossScreenStitchTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

/// 纯色图（不透明）
private func stSolidImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255,
                             blue: CGFloat(blue) / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// 读像素（左上原点：col 从左数、row 从上数），返回 (r, g, b, a) 0~255
private func stPixel(_ image: CGImage, col: Int, row: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let bytesPerRow = image.bytesPerRow
    let offset = row * bytesPerRow + col * 4
    guard offset + 3 < data.count else { return (-1, -1, -1, -1) }
    // premultipliedLast + 不透明 → 通道顺序就是 R,G,B,A
    return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]), Int(data[offset + 3]))
}

private func stIsRed(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.r > 200 && p.g < 60 && p.b < 60 && p.a > 200 }
private func stIsBlue(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.b > 200 && p.r < 60 && p.g < 60 && p.a > 200 }
private func stIsGreen(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.g > 200 && p.r < 60 && p.b < 60 && p.a > 200 }
private func stIsClear(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.a == 0 }

func runCrossScreenStitchTests() -> Int {
    stFailures = 0
    stChecks = 0

    let main2x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                               pixelSize: CGSize(width: 3840, height: 2160))
    let right2x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                                                pixelSize: CGSize(width: 3840, height: 2160))
    let above2x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
                                                pixelSize: CGSize(width: 3840, height: 2160))

    // ============================================================
    // MARK: - 两屏水平：左半红、右半蓝
    // ============================================================

    let horizontalPlan = CrossScreenCompose.plan(selection: CGRect(x: 1820, y: 100, width: 200, height: 300),
                                                 screens: [main2x, right2x])
    if let plan = horizontalPlan {
        let left = stSolidImage(width: 200, height: 600, red: 255, green: 0, blue: 0)
        let right = stSolidImage(width: 200, height: 600, red: 0, green: 0, blue: 255)
        let stitched = ScreenCapturer.stitch(plan: plan, images: [left, right])
        stExpect(stitched != nil, "水平跨屏：拼出来了")
        if let image = stitched {
            stExpectEqual(image.width, 400, "水平跨屏：画布宽 400px")
            stExpectEqual(image.height, 600, "水平跨屏：画布高 600px")
            stExpect(stIsRed(stPixel(image, col: 10, row: 10)), "水平跨屏：左上角是主屏那块（红）")
            stExpect(stIsRed(stPixel(image, col: 10, row: 590)), "水平跨屏：左下角仍是红（没有上下颠倒）")
            stExpect(stIsBlue(stPixel(image, col: 390, row: 10)), "水平跨屏：右上角是右屏那块（蓝）")
            stExpect(stIsBlue(stPixel(image, col: 390, row: 590)), "水平跨屏：右下角仍是蓝")
            stExpect(stIsRed(stPixel(image, col: 199, row: 300)), "水平跨屏：拼接缝左边是红")
            stExpect(stIsBlue(stPixel(image, col: 200, row: 300)), "水平跨屏：拼接缝右边是蓝（无 1px 空隙）")
        }
    } else {
        stExpect(false, "水平跨屏：应该有方案")
    }

    // ============================================================
    // MARK: - 两屏垂直：上蓝下红（放置矩形的 y 翻转靠这个盯）
    // ============================================================

    let verticalPlan = CrossScreenCompose.plan(selection: CGRect(x: 100, y: 1000, width: 400, height: 200),
                                               screens: [main2x, above2x])
    if let plan = verticalPlan {
        // pieces 顺序与 screens 一致：先主屏（下半部分，红），后上方的屏（上半部分，蓝）
        let lower = stSolidImage(width: 800, height: 160, red: 255, green: 0, blue: 0)
        let upper = stSolidImage(width: 800, height: 240, red: 0, green: 0, blue: 255)
        let stitched = ScreenCapturer.stitch(plan: plan, images: [lower, upper])
        stExpect(stitched != nil, "垂直跨屏：拼出来了")
        if let image = stitched {
            stExpectEqual(image.width, 800, "垂直跨屏：画布宽 800px")
            stExpectEqual(image.height, 400, "垂直跨屏：画布高 400px")
            stExpect(stIsBlue(stPixel(image, col: 10, row: 10)), "垂直跨屏：画布上部是上屏那块（蓝）")
            stExpect(stIsBlue(stPixel(image, col: 400, row: 230)), "垂直跨屏：接缝上方仍是蓝")
            stExpect(stIsRed(stPixel(image, col: 400, row: 250)), "垂直跨屏：接缝下方是主屏那块（红）")
            stExpect(stIsRed(stPixel(image, col: 10, row: 390)), "垂直跨屏：画布底部是红")
        }
    } else {
        stExpect(false, "垂直跨屏：应该有方案")
    }

    // ============================================================
    // MARK: - 偏移副屏留下的缺角：透明，不伪造内容
    // ============================================================

    let offsetSpec = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 1920, y: 300, width: 1920, height: 780),
                                                   pixelSize: CGSize(width: 3840, height: 1560))
    if let plan = CrossScreenCompose.plan(selection: CGRect(x: 1800, y: 0, width: 500, height: 1080),
                                          screens: [main2x, offsetSpec]) {
        let left = stSolidImage(width: 240, height: 2160, red: 255, green: 0, blue: 0)
        let right = stSolidImage(width: 760, height: 1560, red: 0, green: 0, blue: 255)
        let stitched = ScreenCapturer.stitch(plan: plan, images: [left, right])
        stExpect(stitched != nil, "偏移副屏：拼出来了")
        if let image = stitched {
            stExpectEqual(image.width, 1000, "偏移副屏：画布宽 1000px")
            stExpectEqual(image.height, 2160, "偏移副屏：画布高 2160px")
            stExpect(stIsBlue(stPixel(image, col: 500, row: 100)), "偏移副屏：右上是副屏那块（蓝）")
            stExpect(stIsClear(stPixel(image, col: 500, row: 2000)), "偏移副屏：副屏没盖到的右下缺角是透明")
            stExpect(stIsRed(stPixel(image, col: 10, row: 2000)), "偏移副屏：左边主屏那块铺到底（红）")
        }
    } else {
        stExpect(false, "偏移副屏：应该有方案")
    }

    // ============================================================
    // MARK: - 单屏：直接就是那张裁剪图（不经过重采样）
    // ============================================================

    if let plan = CrossScreenCompose.plan(selection: CGRect(x: 100, y: 100, width: 400, height: 300),
                                          screens: [main2x]) {
        let only = stSolidImage(width: 800, height: 600, red: 255, green: 0, blue: 0)
        let stitched = ScreenCapturer.stitch(plan: plan, images: [only])
        stExpectEqual(stitched?.width, 800, "单屏：画布宽 = 裁剪宽")
        stExpectEqual(stitched?.height, 600, "单屏：画布高 = 裁剪高")
        if let image = stitched {
            stExpect(stIsRed(stPixel(image, col: 799, row: 599)), "单屏：最右下角像素仍完整（没被缩掉）")
        }
    }

    // 传入的裁剪图数量对不上 → 直接失败，不拼出错位的图
    if let plan = horizontalPlan {
        let left = stSolidImage(width: 200, height: 600, red: 255, green: 0, blue: 0)
        stExpect(ScreenCapturer.stitch(plan: plan, images: [left]) == nil, "少给一块图 → 返回 nil")
        stExpect(ScreenCapturer.stitch(plan: plan, images: []) == nil, "不给图 → 返回 nil")
    }

    // ============================================================
    // MARK: - 标注烧进跨屏画布：坐标按「起始屏视图坐标 → 画布」的变换落位
    // ============================================================

    if let plan = horizontalPlan {
        let left = stSolidImage(width: 200, height: 600, red: 255, green: 0, blue: 0)
        let right = stSolidImage(width: 200, height: 600, red: 0, green: 0, blue: 255)
        if let canvas = ScreenCapturer.stitch(plan: plan, images: [left, right]) {
            // 起始屏是主屏：视图 x 1820..1920 / y 100..400 正好是选区左半（画布左半）
            let annotation = Annotation(
                shape: .rectangle(CGRect(x: 1870, y: 100, width: 50, height: 300)),
                color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                lineWidth: 2
            )
            let transform = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: main2x.frame)
            let rendered = AnnotationRenderer.render(on: canvas, transform: transform, annotations: [annotation])
            stExpectEqual(rendered.width, 400, "标注烧录：画布尺寸不变")
            // 方框左边线：视图 x=1871 → 画布 x=102（(1871-1820)×2）
            stExpect(stIsGreen(stPixel(rendered, col: 102, row: 300)), "标注烧录：方框左边线落在画布 col 102")
            stExpect(stIsRed(stPixel(rendered, col: 150, row: 300)), "标注烧录：方框内部仍是底图（红）")
            stExpect(stIsBlue(stPixel(rendered, col: 300, row: 300)), "标注烧录：右屏那块不受影响（蓝）")
            // 方框右边线：视图 x=1919 → 画布 x=198
            stExpect(stIsGreen(stPixel(rendered, col: 198, row: 300)), "标注烧录：方框右边线落在画布 col 198")
        } else {
            stExpect(false, "标注烧录：底图应该拼得出来")
        }
    }

    if stFailures == 0 {
        print("✅ CrossScreenStitch \(stChecks) 项断言全部通过")
    } else {
        print("❌ CrossScreenStitch \(stFailures)/\(stChecks) 项断言失败")
    }
    return stFailures
}
