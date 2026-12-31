import Cocoa
import CoreGraphics

private let tb = TestBed("ExportDecorationTests.swift")

// 导出装饰（纸感）单测：
// - 模板枚举 / 文案 / 默认关闭
// - 版面几何（16:9 / 4:3 / 1:1 自适应；留白 / 相框 / 圆角 / 投影 / 点阵 / 署名槽；极小图与超大图回退）
// - 绘制：`.none` 原样返回同一对象；`.paper` 沿用源图色域（P3 保持 P3、像素逐字节不变）、
//   暖白 / 米色渐变底、轻点阵、白边相框、柔和投影、右下角署名、设置页预览
// - 持久化：OutputPreferencesStore 往返、老快照缺字段 / 未知值回退「无」
// - 新增文案 9 种语言译文

private func edMakeImage(width: Int, height: Int, space: CGColorSpace,
                         rgba: (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: data.count, by: 4) {
        data[index] = rgba.0
        data[index + 1] = rgba.1
        data[index + 2] = rgba.2
        data[index + 3] = rgba.3
    }
    let provider = CGDataProvider(data: Data(data) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

private func edSolid(width: Int, height: Int, space: CGColorSpace,
                     r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) -> CGImage {
    edMakeImage(width: width, height: height, space: space, rgba: (r, g, b, a))
}

private func edRaw(_ image: CGImage) -> [UInt8] {
    guard let data = image.dataProvider?.data else { return [] }
    let count = CFDataGetLength(data)
    guard count > 0, let base = CFDataGetBytePtr(data) else { return [] }
    var bytes = [UInt8](repeating: 0, count: count)
    bytes.withUnsafeMutableBytes { _ = memcpy($0.baseAddress!, base, count) }
    return bytes
}

/// 读像素（左上原点，y 向下 = 位图行号；RGBA8 预乘）
private func edPixel(_ image: CGImage, x: Int, yFromTop: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let raw = edRaw(image)
    let offset = yFromTop * image.bytesPerRow + x * 4
    guard x >= 0, yFromTop >= 0, x < image.width, yFromTop < image.height, offset + 3 < raw.count else {
        return (-1, -1, -1, -1)
    }
    return (Int(raw[offset]), Int(raw[offset + 1]), Int(raw[offset + 2]), Int(raw[offset + 3]))
}

/// 读像素（画布坐标：左下原点、y 向上 —— 与 PaperDecorationLayout 同一坐标系）
private func edPixel(_ image: CGImage, x: Int, canvasY: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    edPixel(image, x: x, yFromTop: image.height - 1 - canvasY)
}

/// 已经取好原始字节时直接读像素（扫描区域用，避免每次复制整幅）
private func edPixel(raw: [UInt8], bytesPerRow: Int, width: Int, height: Int,
                     x: Int, canvasY: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let yFromTop = height - 1 - canvasY
    let offset = yFromTop * bytesPerRow + x * 4
    guard x >= 0, yFromTop >= 0, x < width, yFromTop < height, offset + 3 < raw.count else {
        return (-1, -1, -1, -1)
    }
    return (Int(raw[offset]), Int(raw[offset + 1]), Int(raw[offset + 2]), Int(raw[offset + 3]))
}

private func edLuminance(_ pixel: (r: Int, g: Int, b: Int, a: Int)) -> Double {
    0.2126 * Double(pixel.r) + 0.7152 * Double(pixel.g) + 0.0722 * Double(pixel.b)
}

private func edFromHex(_ hex: String) -> (r: Int, g: Int, b: Int, a: Int) {
    var value: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
    return (Int((value >> 16) & 0xFF), Int((value >> 8) & 0xFF), Int(value & 0xFF), 255)
}

func runExportDecorationTests() -> Int {
    L10n.language = .simplifiedChinese

    // MARK: 1) 模板枚举 / 文案 / 默认关闭

    tb.expectEqual(ExportDecorationStyle.allCases, [.none, .paper], "导出装饰模板：无 / 纸感")
    tb.expectEqual(ExportDecorationStyle.none.rawValue, "none", "none 持久化键")
    tb.expectEqual(ExportDecorationStyle.paper.rawValue, "paper", "paper 持久化键")
    tb.expectEqual(ExportDecorationStyle.none.title, "无", "中文：无")
    tb.expectEqual(ExportDecorationStyle.paper.title, "纸感", "中文：纸感")
    L10n.language = .english
    tb.expectEqual(ExportDecorationStyle.none.title, "None", "英文：None")
    tb.expectEqual(ExportDecorationStyle.paper.title, "Paper", "英文：Paper")
    L10n.language = .simplifiedChinese
    tb.expectEqual(OutputPreferences.default.exportDecoration, .none, "输出偏好默认不套装饰（保持现状）")

    // MARK: 2) 纸感版面几何（1920×1080）

    guard let hd = PaperDecorationLayout.make(imageWidth: 1920, imageHeight: 1080) else {
        tb.expect(false, "1920×1080 应能算出纸感版面")
        print("❌ 导出装饰 \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    tb.expectEqual(hd.outputWidth, 2088, "1920×1080 → 输出宽 2088（左右各 65 留白 + 19 白框）")
    tb.expectEqual(hd.outputHeight, 1282, "1920×1080 → 输出高 1282（上 65 / 下 99 / 上下各 19 白框）")
    tb.expectEqual(hd.imageRect, CGRect(x: 84, y: 118, width: 1920, height: 1080),
                   "截图 1:1 放在 (84, 118)，尺寸不变")
    tb.expectEqual(hd.cardRect, CGRect(x: 65, y: 99, width: 1958, height: 1118),
                   "白边相框 = 截图外扩 19px")
    tb.expectEqual(hd.frameWidth, 19, "白框宽 19（短边 1.8%）")
    tb.expectEqual(hd.cardCornerRadius, 24, "相框圆角 24")
    tb.expectEqual(hd.imageCornerRadius, 14, "截图内圆角 14")
    tb.expectEqual(hd.shadowOffset, CGSize(width: 0, height: -22), "投影向下偏移 22（y 向下为负）")
    tb.expectEqual(hd.shadowBlur, 49, "投影模糊 49")
    tb.expectEqual(hd.dotSpacing, 45, "点阵间距 45")
    tb.expectEqual(hd.dotRadius, 2, "点半径 2")
    tb.expectEqual(hd.signatureFontSize, 24, "署名字号 24")
    tb.expectEqual(hd.signatureText, "tShot", "署名占位文案 tShot")
    tb.expectEqual(hd.signatureRect, CGRect(x: 1699, y: 0, width: 324, height: 99),
                   "署名槽在底边距内、与相框右边对齐")
    tb.expect(hd.signatureRect.maxX == hd.cardRect.maxX && hd.signatureRect.maxY <= hd.cardRect.minY,
              "署名槽不压到相框（在右下角留白里）")
    tb.expect(CGRect(x: 0, y: 0, width: hd.outputWidth, height: hd.outputHeight).contains(hd.cardRect),
              "相框完整落在输出画布内")
    tb.expect(hd.outputWidth * hd.outputHeight <= PaperDecorationLayout.maxOutputPixels,
              "输出像素预算在上限内")

    // 常见比例自适应（16:9 / 4:3 / 1:1）
    let ratios: [(Int, Int, String)] = [(1600, 900, "16:9"), (1200, 900, "4:3"), (900, 900, "1:1")]
    for (w, h, name) in ratios {
        guard let layout = PaperDecorationLayout.make(imageWidth: w, imageHeight: h) else {
            tb.expect(false, "\(name) \(w)×\(h) 应能算出版面")
            continue
        }
        tb.expect(layout.outputWidth > w && layout.outputHeight > h, "\(name)：输出比原图大（留白 + 相框）")
        tb.expectEqual(layout.imageRect.size, CGSize(width: CGFloat(w), height: CGFloat(h)),
                       "\(name)：截图保持原尺寸")
        tb.expect(layout.imageRect.width == CGFloat(w) && layout.imageRect.height == CGFloat(h),
                  "\(name)：截图宽高与原图一致")
        tb.expect(layout.cardRect.width == CGFloat(w) + layout.frameWidth * 2,
                  "\(name)：相框宽 = 图宽 + 2×白框")
        tb.expect(CGRect(x: 0, y: 0, width: layout.outputWidth, height: layout.outputHeight).contains(layout.cardRect),
                  "\(name)：相框在画布内")
    }
    // 4:3 与 1:1 短边都是 900：比例参数一致
    if let fourThree = PaperDecorationLayout.make(imageWidth: 1200, imageHeight: 900),
       let square = PaperDecorationLayout.make(imageWidth: 900, imageHeight: 900) {
        tb.expectEqual(fourThree.frameWidth, square.frameWidth, "同短边：白框宽一致")
        tb.expectEqual(fourThree.cardCornerRadius, square.cardCornerRadius, "同短边：相框圆角一致")
        tb.expectEqual(fourThree.shadowBlur, square.shadowBlur, "同短边：投影模糊一致")
        tb.expectEqual(fourThree.signatureFontSize, square.signatureFontSize, "同短边：署名字号一致")
        tb.expectEqual(fourThree.outputWidth, 1340, "4:3 1200×900 → 输出宽 1340")
        tb.expectEqual(fourThree.outputHeight, 1069, "4:3 1200×900 → 输出高 1069")
        tb.expectEqual(square.outputWidth, 1040, "1:1 900×900 → 输出宽 1040")
        tb.expectEqual(square.outputHeight, 1069, "1:1 900×900 → 输出高 1069")
    }
    if let custom = PaperDecorationLayout.make(imageWidth: 640, imageHeight: 360, signature: "hello") {
        tb.expectEqual(custom.signatureText, "hello", "可自定义署名文字占位")
    } else {
        tb.expect(false, "640×360 应能算出版面")
    }

    // 极小图 / 超大图 / 像素预算回退（返回 nil = 调用方原样导出）
    tb.expect(PaperDecorationLayout.make(imageWidth: 4, imageHeight: 4) == nil, "4×4 太小 → 不装饰")
    tb.expect(PaperDecorationLayout.make(imageWidth: 0, imageHeight: 100) == nil, "零宽 → 不装饰")
    tb.expect(PaperDecorationLayout.make(imageWidth: 8, imageHeight: 8) != nil, "8×8 仍可装饰（下限）")
    tb.expect(PaperDecorationLayout.make(imageWidth: 40000, imageHeight: 100) == nil, "单边超 32768 → 不装饰")
    tb.expect(PaperDecorationLayout.make(imageWidth: 1920, imageHeight: 40000) == nil, "超长图单边超限 → 不装饰")
    tb.expect(PaperDecorationLayout.make(imageWidth: 9000, imageHeight: 9000) == nil, "输出像素超 6400 万 → 不装饰")

    // MARK: 3) `.none` 原样返回（不重编码、不分配）

    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let device = CGColorSpaceCreateDeviceRGB()
    let p3Source = edSolid(width: 800, height: 450, space: p3, r: 250, g: 30, b: 20)
    tb.expect(ExportDecorator.decorate(p3Source, style: .none) === p3Source, ".none 直接返回同一张图对象")
    tb.expect(ExportDecorator.decorate(p3Source, preferences: OutputPreferences.default) === p3Source,
              "默认偏好（无装饰）直接返回同一张图对象")

    // MARK: 4) 纸感绘制：版面、色域、相框、底纹、投影、署名

    let paper = ExportDecorator.decorate(p3Source, style: .paper)
    tb.expect(paper !== p3Source, "纸感：输出是一张新图")
    guard let layout = PaperDecorationLayout.make(imageWidth: 800, imageHeight: 450) else {
        tb.expect(false, "800×450 版面")
        print("❌ 导出装饰 \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    tb.expectEqual(paper.width, layout.outputWidth, "纸感输出宽 = 版面宽 \(layout.outputWidth)")
    tb.expectEqual(paper.height, layout.outputHeight, "纸感输出高 = 版面高 \(layout.outputHeight)")
    tb.expect(paper.colorSpace == p3, "P3 源图 → 输出仍是 Display P3（色域透传）")

    // 截图像素 1:1 原样（同色域不转换、整数对齐不重采样）
    let imageRect = layout.imageRect
    for (sx, syTop) in [(10, 10), (400, 225), (789, 439)] {
        let pixel = edPixel(paper, x: Int(imageRect.minX) + sx, canvasY: Int(imageRect.maxY) - 1 - syTop)
        tb.expect(pixel == (250, 30, 20, 255), "截图内像素 (\(sx),\(syTop)) 逐字节保留（\(pixel)）")
    }

    // sRGB / DeviceRGB 源图保持各自色彩空间
    let srgbSource = edSolid(width: 200, height: 120, space: srgb, r: 12, g: 34, b: 56)
    tb.expect(ExportDecorator.decorate(srgbSource, style: .paper).colorSpace == srgb,
              "sRGB 源图 → 输出仍是 sRGB")
    let deviceSource = edSolid(width: 200, height: 120, space: device, r: 12, g: 34, b: 56)
    tb.expect(ExportDecorator.decorate(deviceSource, style: .paper).colorSpace == device,
              "DeviceRGB 源图 → 输出仍是 DeviceRGB（旧行为）")

    // 背景：顶部暖白、底部米色（r > b 且很亮）
    let topLeft = edPixel(paper, x: 2, canvasY: paper.height - 3)
    tb.expect(topLeft.r >= 245 && topLeft.g >= 240 && topLeft.b >= 230, "左上角是暖白底（\(topLeft)）")
    tb.expect(topLeft.r > topLeft.b, "暖白底偏暖（r > b）")
    let bottomLeft = edPixel(paper, x: 2, canvasY: 2)
    tb.expect(bottomLeft.r >= 230 && bottomLeft.r > bottomLeft.b + 12, "左下角是米色渐变底（\(bottomLeft)）")
    tb.expect(topLeft.r + topLeft.g + topLeft.b > bottomLeft.r + bottomLeft.g + bottomLeft.b,
              "自上而下由暖白过渡到米色")

    // 白边相框：相框与截图之间的白框像素接近纯白
    let leftFrameX = Int((layout.cardRect.minX + layout.imageRect.minX) / 2)
    let framePixel = edPixel(paper, x: leftFrameX, canvasY: Int(layout.imageRect.midY))
    tb.expect(framePixel.r >= 242 && framePixel.g >= 240 && framePixel.b >= 234,
              "相框白边像素接近白色（\(framePixel)）")
    let topFrameY = Int((layout.cardRect.maxY + layout.imageRect.maxY) / 2)
    let topFramePixel = edPixel(paper, x: Int(layout.cardRect.midX), canvasY: topFrameY)
    tb.expect(topFramePixel.r >= 242 && topFramePixel.g >= 240 && topFramePixel.b >= 234,
              "上侧白框像素接近白色（\(topFramePixel)）")

    // 轻点阵底纹：取一个落在画布留白里的网格点，应比同一行两格之间暗
    let spacing = layout.dotSpacing
    let startX = CGFloat(paper.width).truncatingRemainder(dividingBy: spacing) / 2
    let startY = CGFloat(paper.height).truncatingRemainder(dividingBy: spacing) / 2
    let dotX = startX + 0 * spacing
    var dotY = startY
    while dotY < CGFloat(paper.height) {
        if dotY > layout.cardRect.maxY + 4 { break }
        dotY += spacing
    }
    let dotPixel = edPixel(paper, x: Int(dotX.rounded(.down)), canvasY: Int(dotY.rounded(.down)))
    let gapPixel = edPixel(paper, x: Int((dotX + spacing / 2).rounded(.down)), canvasY: Int(dotY.rounded(.down)))
    tb.expect(dotPixel.r < gapPixel.r, "点阵中心比同高度空隙暗（\(dotPixel) vs \(gapPixel)）")
    tb.expect(abs(dotPixel.r - gapPixel.r) >= 3, "点阵有可见的轻微压暗（差值 ≥ 3）")

    // 柔和投影：相框正下方比同高度远处背景暗
    let shadowPoint = edPixel(paper, x: Int(layout.cardRect.midX), canvasY: Int(layout.cardRect.minY) - 4)
    let referencePoint = edPixel(paper, x: 2, canvasY: Int(layout.cardRect.minY) - 4)
    tb.expect(edLuminance(shadowPoint) < edLuminance(referencePoint) - 6,
              "相框下方有柔和投影（\(Int(edLuminance(shadowPoint))) vs \(Int(edLuminance(referencePoint)))）")

    // 右下角署名：署名槽里有墨迹像素，左下角同一底边距没有
    var inkCount = 0
    let slot = layout.signatureRect
    let paperRaw = edRaw(paper)
    for y in Int(slot.minY)..<Int(slot.maxY) {
        for x in Int(slot.minX)..<Int(slot.maxX) {
            if y >= 0, y < paper.height, x >= 0, x < paper.width,
               edLuminance(edPixel(raw: paperRaw, bytesPerRow: paper.bytesPerRow,
                                   width: paper.width, height: paper.height, x: x, canvasY: y)) < 170 {
                inkCount += 1
            }
        }
    }
    tb.expect(inkCount >= 30, "署名槽里画进了文字墨迹（\(inkCount) 个墨迹像素）")
    var leftMarginInk = 0
    for y in 0..<Int(slot.maxY) {
        for x in 4..<24 where x < paper.width {
            if edLuminance(edPixel(raw: paperRaw, bytesPerRow: paper.bytesPerRow,
                                   width: paper.width, height: paper.height, x: x, canvasY: y)) < 170 {
                leftMarginInk += 1
            }
        }
    }
    tb.expectEqual(leftMarginInk, 0, "底边距左侧没有署名墨迹（署名只在右下角）")

    // 任意小图也能画：纸感输出宽高严格大于原图
    let tiny = edSolid(width: 16, height: 16, space: srgb, r: 100, g: 120, b: 140)
    let tinyOut = ExportDecorator.decorate(tiny, style: .paper)
    tb.expect(tinyOut.width > 16 && tinyOut.height > 16, "16×16 小图也能套纸感（输出更大）")
    tb.expect(ExportDecorator.decorate(tiny, style: .none) === tiny, "小图无装饰仍原样返回")

    // MARK: 5) 设置页示意预览

    let previewNone = ExportDecorator.previewCGImage(style: .none)
    let previewPaper = ExportDecorator.previewCGImage(style: .paper)
    tb.expect(previewNone != nil && previewNone?.width == 320 && previewNone?.height == 200,
              "预览（无）：示意截图 320×200")
    tb.expect(previewPaper != nil && previewPaper?.width == 360 && previewPaper?.height == 252,
              "预览（纸感）：按纸感版面套好（360×252）")

    // MARK: 6) OutputPreferencesStore 持久化

    var preferences = OutputPreferences.default
    preferences.exportDecoration = .paper
    preferences.confirmAction = .pin
    if let data = OutputPreferencesStore.snapshotData(preferences) {
        let restored = OutputPreferencesStore.preferences(from: data)
        tb.expectEqual(restored.exportDecoration, .paper, "快照往返：导出装饰 = 纸感")
        tb.expectEqual(restored.confirmAction, .pin, "快照往返：其它字段不受影响")
    } else {
        tb.expect(false, "输出偏好快照应能编码")
    }
    // 老快照没有 exportDecorationStyle 字段 → 回退「无」
    let legacyJSON = #"{"version":1,"confirmAction":"copy","autoSaveEnabled":false}"#
    let legacy = OutputPreferencesStore.preferences(from: Data(legacyJSON.utf8))
    tb.expectEqual(legacy.exportDecoration, .none, "老快照缺字段 → 导出装饰回退「无」")
    // 未知枚举值 → 回退「无」
    let unknownJSON = #"{"version":1,"confirmAction":"copy","autoSaveEnabled":false,"exportDecorationStyle":"vaporwave"}"#
    tb.expectEqual(OutputPreferencesStore.preferences(from: Data(unknownJSON.utf8)).exportDecoration, .none,
                   "未知装饰值 → 回退「无」")
    // UserDefaults 读写（独立 key，不污染共享默认值）
    let suiteName = "ExportDecorationTests-\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        OutputPreferencesStore.save(preferences, defaults: defaults, key: "k")
        tb.expectEqual(OutputPreferencesStore.load(defaults: defaults, key: "k").exportDecoration, .paper,
                       "UserDefaults 存取：导出装饰 = 纸感")
        defaults.removePersistentDomain(forName: suiteName)
    } else {
        tb.expect(false, "应能建临时 UserDefaults")
    }

    // MARK: 7) 新增文案 9 种语言译文

    let newKeys = [
        "导出装饰\u{1F}Export Decoration",
        "样式\u{1F}Style",
        "无\u{1F}None",
        "纸感\u{1F}Paper",
        "导出装饰预览\u{1F}Export decoration preview",
        "预设色：%@\u{1F}Preset color: %@",
        "预设色\u{1F}Preset color",
        "橙\u{1F}Orange",
        "青\u{1F}Teal",
        "天蓝\u{1F}Sky",
        "靛蓝\u{1F}Indigo",
        "紫\u{1F}Purple",
        "粉\u{1F}Pink",
        "棕\u{1F}Brown",
        "灰\u{1F}Gray"
    ]
    for lang in L10nCatalog.languages {
        var allTranslated = true
        for key in newKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang), !value.isEmpty else {
                allTranslated = false
                break
            }
        }
        tb.expect(allTranslated, "\(lang) 新增导出装饰 / 预设色文案都有译文")
        // 几个肯定与英文不同的长句 / 词：确认不是直接回退英文
        let distinct = ["导出装饰\u{1F}Export Decoration", "纸感\u{1F}Paper", "无\u{1F}None",
                        "导出装饰预览\u{1F}Export decoration preview"]
        let allDistinct = distinct.allSatisfy { key in
            let enPart = key.components(separatedBy: "\u{1F}").last ?? ""
            guard let value = L10nCatalog.translation(for: key, language: lang) else { return false }
            return !value.isEmpty && value != enPart
        }
        tb.expect(allDistinct, "\(lang) 导出装饰主文案不是英文回退")
    }
    tb.expectEqual(L10nCatalog.keyCount(for: "ja"), 1118, "译文条目数 1035 → 1118（胶囊条交互收敛 12 条 + OCR 面板交互收敛 9 条 + 截图选字 13 条 + 贴图边框 2 条 + 快捷键方案 30 条 + 录屏还原原文件失败 1 条 + 破坏性操作确认 9 条 + 录屏无摄像头降级提示 3 条 + 热键回滚失败提示 2 条 + 录屏控制条「未检测到摄像头」1 条 + 按键显示权限提示改文案 + 轻提示 1 条）")

    if tb.failures == 0 {
        print("✅ 导出装饰 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 导出装饰 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
