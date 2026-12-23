import Cocoa

// 美化导出单测：BeautifyOptionsStore（默认值 / 版本化快照 / 损坏回退）、
// ScreenshotBeautifier（留白 / 画布布局 / 圆角投影 / 点尺寸缩放 / 离屏渲染）
private var bfFailures = 0
private var bfChecks = 0

private func bfExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    bfChecks += 1
    if !condition {
        bfFailures += 1
        print("  ✗ BeautifyTests.swift:\(line)  \(message)")
    }
}

private func bfExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    bfExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func bfExpectClose(_ actual: CGFloat, _ expected: CGFloat,
                           tolerance: CGFloat = 0.0001, _ message: String, line: Int = #line) {
    bfExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 测试统一用 sRGB 位图上下文（与美化输出同一色彩空间，像素值可比对）
private let bfColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

/// 纯色测试图（sRGB 0.2, 0.6, 1.0）
private func bfMakeImage(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: bfColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(colorSpace: bfColorSpace, components: [0.2, 0.6, 1, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// 取 RGBA 位图（CG 坐标：左下原点）
private func bfPixels(_ image: CGImage) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = CGContext(
        data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: bfColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return data
}

/// 读一个像素（x / y 都是 CG 坐标：左下原点、y 向上）
private func bfPixel(_ data: [UInt8], width: Int, height: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    // CGBitmapContext 内存第 0 行 = 顶部扫描线（CG 坐标 y = height - 1）
    let row = height - 1 - y
    let offset = (row * width + x) * 4
    return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
}

private func bfNear(_ actual: Int, _ expected: CGFloat, tolerance: Int = 4) -> Bool {
    abs(actual - Int((expected * 255).rounded())) <= tolerance
}

func runBeautifyTests() -> Int {
    bfFailures = 0
    bfChecks = 0

    // ============================================================
    // MARK: - 1) 选项默认值 / 背景风格
    // ============================================================

    bfExpectEqual(BeautifyOptions.default.enabled, false, "默认关闭（不改变现有输出）")
    bfExpectEqual(BeautifyOptions.default.backgroundStyle, .gradientBluePurple, "默认背景风格 = 渐变蓝紫")
    bfExpectEqual(BeautifyBackgroundStyle.allCases,
                  [.gradientBluePurple, .gradientWarmOrange, .solidDark],
                  "三种背景风格")
    bfExpectEqual(BeautifyBackgroundStyle.gradientBluePurple.rawValue, "gradientBluePurple", "蓝紫稳定键")
    bfExpectEqual(BeautifyBackgroundStyle.gradientWarmOrange.rawValue, "gradientWarmOrange", "暖橙稳定键")
    bfExpectEqual(BeautifyBackgroundStyle.solidDark.rawValue, "solidDark", "纯深色稳定键")
    let displayNames = BeautifyBackgroundStyle.allCases.map(\.displayName)
    bfExpect(displayNames.allSatisfy { !$0.isEmpty }, "下拉名字都非空")
    bfExpectEqual(Set(displayNames).count, 3, "三个下拉名字互不相同")

    // ============================================================
    // MARK: - 2) BeautifyOptionsStore：默认值 / 往返 / 损坏回退
    // ============================================================

    let suiteName = "tShot.tests.beautifyOptions"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default,
                  "没配过 → 默认（关闭 + 渐变蓝紫）")

    // 存 / 读往返
    var options = BeautifyOptions.default
    options.enabled = true
    options.backgroundStyle = .gradientWarmOrange
    BeautifyOptionsStore.save(options, defaults: defaults)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), options, "存 → 原样读回")

    // 写入的是版本化 JSON 快照
    let raw = defaults.data(forKey: BeautifyOptionsStore.defaultPersistenceKey)
    bfExpect(raw != nil, "写入的是 JSON Data 快照")
    if let raw, let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        bfExpectEqual(json["version"] as? Int, BeautifyOptionsStore.currentSnapshotVersion, "快照带 version = 1")
        bfExpectEqual(json["enabled"] as? Bool, true, "快照里存 enabled")
        bfExpectEqual(json["backgroundStyle"] as? String, "gradientWarmOrange", "快照里存稳定字符串")
    } else {
        bfExpect(false, "快照应是 JSON 对象")
    }

    // 自定义 key（单测注入）
    let customKey = "tShot.tests.beautifyOptions.custom"
    BeautifyOptionsStore.save(options, defaults: defaults, key: customKey)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults, key: customKey), options,
                  "自定义 key 同样能往返")
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults, key: "tShot.tests.missing"),
                  BeautifyOptions.default, "缺 key → 默认值")

    // 清除持久化 → 回默认
    BeautifyOptionsStore.clearPersistence(defaults: defaults)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default,
                  "清除后 → 默认值（关闭）")

    // 损坏快照 → 回退默认（不崩）
    defaults.set(Data("not json at all".utf8), forKey: BeautifyOptionsStore.defaultPersistenceKey)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default, "损坏快照 → 回退默认")

    // 类型不对（字符串写进 key）→ 回退默认
    defaults.set("oops", forKey: BeautifyOptionsStore.defaultPersistenceKey)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default, "非 Data 类型 → 回退默认")

    // 未知版本 → 回退默认
    let futureJSON = Data(#"{"version":99,"enabled":true,"backgroundStyle":"solidDark"}"#.utf8)
    defaults.set(futureJSON, forKey: BeautifyOptionsStore.defaultPersistenceKey)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default, "未来版本号 → 回退默认")

    // 未知背景风格 → 整体回退默认（开关也不会残留为开）
    let unknownStyle = Data(#"{"version":1,"enabled":true,"backgroundStyle":"neonRainbow"}"#.utf8)
    defaults.set(unknownStyle, forKey: BeautifyOptionsStore.defaultPersistenceKey)
    bfExpectEqual(BeautifyOptionsStore.load(defaults: defaults), BeautifyOptions.default, "未知风格 → 回退默认")

    // 纯函数编解码：snapshotData → options(from:) 往返；nil Data → 默认
    if let data = BeautifyOptionsStore.snapshotData(options) {
        bfExpectEqual(BeautifyOptionsStore.options(from: data), options, "snapshotData / options(from:) 往返")
    } else {
        bfExpect(false, "snapshotData 不应为 nil")
    }
    bfExpectEqual(BeautifyOptionsStore.options(from: nil), BeautifyOptions.default, "nil Data → 默认值")

    // ============================================================
    // MARK: - 3) 布局几何（纯函数）
    // ============================================================

    // 留白 = 长边 5%，夹在 [24, 160]
    bfExpectClose(ScreenshotBeautifier.paddingRatio, 0.05, "留白比例 5%（长边）")
    bfExpectClose(ScreenshotBeautifier.padding(forPixelSize: CGSize(width: 1000, height: 600)), 50,
                  "长边 1000 → 50px 留白")
    bfExpectClose(ScreenshotBeautifier.padding(forPixelSize: CGSize(width: 600, height: 1000)), 50,
                  "竖图同样按长边算 → 50px")
    bfExpectClose(ScreenshotBeautifier.padding(forPixelSize: CGSize(width: 400, height: 300)), 24,
                  "长边 400（5% = 20）→ 下限 24px")
    bfExpectClose(ScreenshotBeautifier.padding(forPixelSize: CGSize(width: 8000, height: 4000)), 160,
                  "长边 8000（5% = 400）→ 上限 160px")
    bfExpectClose(ScreenshotBeautifier.padding(forPixelSize: .zero), 0, "空尺寸留白 0")

    // 圆角 / 投影参数（2x 像素）
    bfExpect(BeautifyOptions.default.backgroundStyle == .gradientBluePurple, "默认风格确认")
    bfExpect(ScreenshotBeautifier.cornerRadius >= 12 && ScreenshotBeautifier.cornerRadius <= 18,
             "截图圆角在 12~18px（实际 \(ScreenshotBeautifier.cornerRadius)）")
    bfExpect(ScreenshotBeautifier.shadowBlur > 0, "投影有模糊半径")

    // 典型 800×600：画布 880×680，原图居中 1:1 贴上去
    guard let layout = ScreenshotBeautifier.layout(pixelSize: CGSize(width: 800, height: 600)) else {
        bfExpect(false, "800×600 应有布局")
        return bfFailures
    }
    bfExpectEqual(layout.canvasSize, CGSize(width: 880, height: 680), "画布 = 原图 + 四周留白")
    bfExpectEqual(layout.imageRect, CGRect(x: 40, y: 40, width: 800, height: 600), "原图居中放置矩形")
    bfExpectEqual(layout.imageRect.width, 800, "原图按原像素贴上（不缩放）")
    bfExpectEqual(layout.imageRect.height, 600, "原图按原像素贴上（不缩放）")
    bfExpectEqual(layout.imageRect.minX, layout.imageRect.minY, "四周留白对称")
    bfExpectEqual(layout.canvasSize.width - layout.imageRect.maxX, layout.imageRect.minX,
                  "右侧留白 = 左侧留白")
    bfExpectEqual(layout.canvasSize.height - layout.imageRect.maxY, layout.imageRect.minY,
                  "顶部留白 = 底部留白")
    bfExpectEqual(layout.cornerRadius, ScreenshotBeautifier.cornerRadius, "布局带圆角半径")
    bfExpectEqual(layout.shadowBlur, ScreenshotBeautifier.shadowBlur, "布局带投影模糊")
    bfExpectEqual(layout.shadowOffset.width, 0, "投影不横移")
    bfExpect(layout.shadowOffset.height < 0, "投影向下（CG y 向下为负）")

    // 非法尺寸 → nil
    bfExpect(ScreenshotBeautifier.layout(pixelSize: .zero) == nil, "0×0 → nil")
    bfExpect(ScreenshotBeautifier.layout(pixelSize: CGSize(width: 0, height: 100)) == nil, "0 宽 → nil")
    bfExpect(ScreenshotBeautifier.layout(pixelSize: CGSize(width: -5, height: 100)) == nil, "负宽 → nil")

    // 画布总是比原图大（任何有效尺寸）
    for size in [CGSize(width: 1, height: 1), CGSize(width: 320, height: 240),
                 CGSize(width: 5120, height: 2880), CGSize(width: 100, height: 4000)] {
        guard let l = ScreenshotBeautifier.layout(pixelSize: size) else {
            bfExpect(false, "\(size) 应有布局")
            continue
        }
        bfExpect(l.canvasSize.width > size.width && l.canvasSize.height > size.height,
                 "\(size) 画布大于原图")
        bfExpect(l.imageRect.minX >= ScreenshotBeautifier.minPadding
                    && l.imageRect.minX <= ScreenshotBeautifier.maxPadding,
                 "\(size) 留白夹在合理范围")
    }

    // ============================================================
    // MARK: - 4) 屏幕占用尺寸（点）按画布比例放大
    // ============================================================

    let sourcePixel = CGSize(width: 800, height: 600)
    let scaled = ScreenshotBeautifier.scaledPointSize(CGSize(width: 400, height: 300),
                                                      sourcePixelSize: sourcePixel)
    bfExpectEqual(scaled, CGSize(width: 440, height: 340), "400×300 点 → 440×340 点（画布比例）")
    bfExpectClose(scaled.width / 400, 880 / 800, "横向每点像素密度不变")
    bfExpectClose(scaled.height / 300, 680 / 600, "纵向每点像素密度不变")
    bfExpectEqual(ScreenshotBeautifier.scaledPointSize(CGSize(width: 10, height: 20), sourcePixelSize: .zero),
                  CGSize(width: 10, height: 20), "非法尺寸 → 原样返回")

    // ============================================================
    // MARK: - 5) 背景色标
    // ============================================================

    let bluePurple = ScreenshotBeautifier.backgroundStops(for: .gradientBluePurple)
    let warmOrange = ScreenshotBeautifier.backgroundStops(for: .gradientWarmOrange)
    let solidDark = ScreenshotBeautifier.backgroundStops(for: .solidDark)
    bfExpectEqual(bluePurple.count, 2, "渐变蓝紫 = 2 个色标")
    bfExpectEqual(warmOrange.count, 2, "渐变暖橙 = 2 个色标")
    bfExpectEqual(solidDark.count, 1, "纯深色 = 1 个色标（纯色）")
    bfExpect(bluePurple[0] != bluePurple[1], "渐变两端不同色")
    bfExpect(warmOrange[0] != warmOrange[1], "渐变两端不同色")
    bfExpect(bluePurple[0] != warmOrange[0], "两种风格色标不同")
    for stop in bluePurple + warmOrange + solidDark {
        bfExpect((0...1).contains(stop.red) && (0...1).contains(stop.green) && (0...1).contains(stop.blue),
                 "色标分量在 0~1")
    }

    // ============================================================
    // MARK: - 6) 离屏渲染：关闭原样返回 / 开启画布尺寸 / 圆角 / 背景 / 投影
    // ============================================================

    let image = bfMakeImage(width: 800, height: 600)

    // 关闭 → 原样返回（不改一个像素）
    var disabled = BeautifyOptions.default
    disabled.enabled = false
    disabled.backgroundStyle = .solidDark
    let untouched = ScreenshotBeautifier.beautify(image, options: disabled)
    bfExpect(untouched === image, "关闭时原样返回同一张图（输出逐字节不变）")

    // 开启 → 输出尺寸 = 画布尺寸；原图区域中间仍是原图颜色
    var enabledOptions = BeautifyOptions.default
    enabledOptions.enabled = true
    enabledOptions.backgroundStyle = .solidDark
    guard let beautified = ScreenshotBeautifier.beautify(image, options: enabledOptions) else {
        bfExpect(false, "开启时应有美化结果")
        return bfFailures
    }
    bfExpectEqual(beautified.width, 880, "输出画布宽 880")
    bfExpectEqual(beautified.height, 680, "输出画布高 680")

    let pixels = bfPixels(beautified)
    let width = beautified.width
    let height = beautified.height

    // 原图中心 = 原图颜色（0.2, 0.6, 1.0）
    let center = bfPixel(pixels, width: width, height: height, x: 440, y: 340)
    bfExpect(bfNear(center.r, 0.2) && bfNear(center.g, 0.6) && bfNear(center.b, 1.0),
             "原图区域中心保持原色 \(center)")

    // 纯深色背景：左上角（画布内）≈ 0.12 / 0.13 / 0.16
    let topLeft = bfPixel(pixels, width: width, height: height, x: 2, y: height - 3)
    bfExpect(bfNear(topLeft.r, 0.12, tolerance: 6) && bfNear(topLeft.g, 0.13, tolerance: 6)
                && bfNear(topLeft.b, 0.16, tolerance: 6),
             "纯深色背景填满画布（左上角 \(topLeft)）")

    // 圆角裁剪：放置矩形角落（距圆角中心 > 半径）露出背景而不是原图
    let corner = bfPixel(pixels, width: width, height: height, x: 41, y: 41)
    bfExpect(!(bfNear(corner.r, 0.2, tolerance: 10) && bfNear(corner.g, 0.6, tolerance: 10)
                 && bfNear(corner.b, 1.0, tolerance: 10)),
             "圆角外露背景（角落像素 \(corner) 不是原图色）")
    // 圆角内侧靠中心处仍是原图
    let insideCorner = bfPixel(pixels, width: width, height: height, x: 40 + 14, y: 40 + 14)
    bfExpect(bfNear(insideCorner.r, 0.2, tolerance: 10) && bfNear(insideCorner.g, 0.6, tolerance: 10)
                && bfNear(insideCorner.b, 1.0, tolerance: 10),
             "圆角内是原图（内侧像素 \(insideCorner)）")

    // 柔和投影：紧贴原图下方的背景比紧贴原图上方的背景暗（投影向下偏移）
    let below = bfPixel(pixels, width: width, height: height, x: 440, y: 40 - 6)
    let above = bfPixel(pixels, width: width, height: height, x: 440, y: 640 + 6)
    bfExpect(below.r + below.g + below.b < above.r + above.g + above.b,
             "下方有投影（下 \(below) 应暗于上 \(above)）")

    // 渐变风格：左上接近首个色标、右下接近末色标
    var gradientOptions = BeautifyOptions.default
    gradientOptions.enabled = true
    gradientOptions.backgroundStyle = .gradientBluePurple
    guard let gradientImage = ScreenshotBeautifier.beautify(image, options: gradientOptions) else {
        bfExpect(false, "渐变应有美化结果")
        return bfFailures
    }
    let gradientPixels = bfPixels(gradientImage)
    let gradientTopLeft = bfPixel(gradientPixels, width: width, height: height, x: 2, y: height - 3)
    let gradientBottomRight = bfPixel(gradientPixels, width: width, height: height,
                                      x: width - 3, y: 2)
    let start = bluePurple[0]
    let end = bluePurple[1]
    bfExpect(bfNear(gradientTopLeft.r, start.red, tolerance: 10)
                && bfNear(gradientTopLeft.g, start.green, tolerance: 10)
                && bfNear(gradientTopLeft.b, start.blue, tolerance: 10),
             "渐变左上 ≈ 首个色标（实际 \(gradientTopLeft)）")
    bfExpect(bfNear(gradientBottomRight.r, end.red, tolerance: 14)
                && bfNear(gradientBottomRight.g, end.green, tolerance: 14)
                && bfNear(gradientBottomRight.b, end.blue, tolerance: 14),
             "渐变右下 ≈ 末色标（实际 \(gradientBottomRight)）")

    // render 直接调用与 beautify 同尺寸
    let direct = ScreenshotBeautifier.render(image, layout: layout, style: .gradientWarmOrange)
    bfExpect(direct != nil && direct!.width == 880 && direct!.height == 680,
             "render(layout:) 输出画布尺寸")

    print("✅ BeautifyTests：\(bfChecks) 项断言全部通过")
    return bfFailures
}
