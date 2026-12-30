import Foundation
import CoreGraphics
import ImageIO

private let tb = TestBed("PinControlTests.swift")

// 贴图增强（钉图）纯逻辑单测：
// 缩放 clamp / 锚点 / 百分比、八向与斜向移动、旋转翻转尺寸与坐标、替换几何、
// 悬浮面板布局 / 定位、阴影与隐藏状态、选字模式持久化、菜单模型、helper 协议编解码与防循环、
// 面板无障碍元素（按钮 / 方向盘 / 滑条）与菜单项文案。

private func pcItem(_ items: [AccessibilityItem], id: String) -> AccessibilityItem? {
    items.first { $0.id == id }
}

/// 生成一张 RGBA 小图（内存按行是图像 top → bottom；每像素 4 字节）
private func pcMakeImage(width: Int, height: Int, pixels: [(UInt8, UInt8, UInt8, UInt8)]) -> CGImage? {
    precondition(pixels.count == width * height)
    var bytes = [UInt8]()
    bytes.reserveCapacity(pixels.count * 4)
    for p in pixels { bytes.append(contentsOf: [p.0, p.1, p.2, p.3]) }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

/// 把图像重绘到 RGBA 位图并按「top → bottom，left → right」读出每像素
private func pcPixels(of image: CGImage) -> [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)] {
    let width = image.width
    let height = image.height
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: &buffer, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: width * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var out: [(r: UInt8, g: UInt8, b: UInt8, a: UInt8)] = []
    for i in stride(from: 0, to: buffer.count, by: 4) {
        out.append((buffer[i], buffer[i + 1], buffer[i + 2], buffer[i + 3]))
    }
    return out
}

private func pcIsRed(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8)) -> Bool {
    p.r > 200 && p.g < 60 && p.b < 60 && p.a > 200
}

private func pcIsBlue(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8)) -> Bool {
    p.b > 200 && p.r < 60 && p.g < 60 && p.a > 200
}

func runPinControlTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    let oldLang = L10n.effectiveLanguage
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
        L10n.language = .system
        _ = oldLang
    }

    // ============================================================
    // MARK: 1) 缩放：clamp / 滑条换算 / 读数 / 中心锚点 / 滚轮
    // ============================================================

    tb.expectEqual(PinZoom.minPercent, 0.5, "最小缩放 50%")
    tb.expectEqual(PinZoom.maxPercent, 2.0, "最大缩放 200%")
    tb.expectEqual(PinZoom.presets, [0.5, 1.0, 2.0], "快捷档位 50 / 100 / 200")
    tb.expectClose(PinZoom.clampedPercent(1.0), 1.0, "100% 不变")
    tb.expectClose(PinZoom.clampedPercent(0.5), 0.5, "50% 不变")
    tb.expectClose(PinZoom.clampedPercent(2.0), 2.0, "200% 不变")
    tb.expectClose(PinZoom.clampedPercent(0.1), 0.5, "低于 50% 夹到 50%")
    tb.expectClose(PinZoom.clampedPercent(9), 2.0, "高于 200% 夹到 200%")
    tb.expectClose(PinZoom.clampedPercent(.nan), 1.0, "NaN → 100%")
    tb.expectClose(PinZoom.clampedPercent(.infinity), 2.0, "+inf → 200%")
    tb.expectClose(PinZoom.clampedPercent(-CGFloat.infinity), 0.5, "-inf → 50%")

    tb.expectClose(PinZoom.sliderFraction(forPercent: 0.5), 0, "50% → 滑条最左")
    tb.expectClose(PinZoom.sliderFraction(forPercent: 2.0), 1, "200% → 滑条最右")
    tb.expectClose(PinZoom.sliderFraction(forPercent: 1.0), 1.0 / 3.0, "100% → 滑条 1/3（线性 50%–200%）")
    tb.expectClose(PinZoom.sliderFraction(forPercent: 1.25), 0.5, "125% → 滑条中点 0.5")
    tb.expectClose(PinZoom.sliderFraction(forPercent: 3.0), 1, "300%（滚轮）→ 滑条夹在 200%")
    tb.expectClose(PinZoom.sliderFraction(forPercent: 0.2), 0, "20% → 滑条夹在 50%")
    tb.expectClose(PinZoom.sliderFraction(forPercent: .nan), 1.0 / 3.0, "NaN → 回退 100% 的滑条位置")

    tb.expectClose(PinZoom.percent(forSliderFraction: 0), 0.5, "滑条最左 → 50%")
    tb.expectClose(PinZoom.percent(forSliderFraction: 1), 2.0, "滑条最右 → 200%")
    tb.expectClose(PinZoom.percent(forSliderFraction: 0.5), 1.25, "滑条中间 → 125%")
    tb.expectClose(PinZoom.percent(forSliderFraction: -1), 0.5, "滑条越界 → 夹回 50%")
    tb.expectClose(PinZoom.percent(forSliderFraction: 5), 2.0, "滑条越界 → 夹回 200%")
    tb.expectClose(PinZoom.percent(forSliderFraction: .nan), 2.0, "NaN 滑条 → 右端")

    tb.expectEqual(PinZoom.percentText(forPercent: 1), "100%", "读数 100%")
    tb.expectEqual(PinZoom.percentText(forPercent: 0.5), "50%", "读数 50%")
    tb.expectEqual(PinZoom.percentText(forPercent: 2), "200%", "读数 200%")
    tb.expectEqual(PinZoom.percentText(forPercent: 3), "300%", "滚轮 300% 如实显示")
    tb.expectEqual(PinZoom.percentText(forPercent: 1.256), "126%", "四舍五入")
    tb.expectEqual(PinZoom.percentText(forPercent: .nan), "100%", "NaN 读数不 trap")

    tb.expectClose(PinZoom.percent(frame: CGRect(x: 0, y: 0, width: 300, height: 150),
                                   baseSize: CGSize(width: 200, height: 100)), 1.5, "当前缩放 150%")
    tb.expectClose(PinZoom.percent(frame: CGRect.zero, baseSize: CGSize(width: 200, height: 100)), 1,
                   "窗口宽 0 → 回退 100%")
    tb.expectClose(PinZoom.percent(frame: CGRect(x: 0, y: 0, width: 100, height: 50), baseSize: .zero), 1,
                   "基准为 0 → 回退 100%")
    tb.expectClose(PinZoom.percent(frame: CGRect(x: 0, y: 0, width: 400, height: 200),
                                   baseSize: CGSize(width: 200, height: 100)), 2.0, "当前缩放 200%")

    tb.expect(PinZoom.matches(1.0, preset: 1.0), "100% 命中 100% 档")
    tb.expect(PinZoom.matches(0.5, preset: 0.5), "50% 命中 50% 档")
    tb.expect(PinZoom.matches(2.0, preset: 2.0), "200% 命中 200% 档")
    tb.expect(!PinZoom.matches(1.5, preset: 1.0), "150% 不命中 100% 档")
    tb.expect(PinZoom.matches(2.5, preset: 2.0), "250% 夹到 200% → 命中 200% 档")

    let base = CGSize(width: 300, height: 200)
    let anchor = CGPoint(x: 500, y: 400)
    tb.expectRectEqual(PinZoom.frame(settingPercent: 1.0, baseSize: base, center: anchor),
                       CGRect(x: 350, y: 300, width: 300, height: 200), "100% 中心锚点")
    tb.expectRectEqual(PinZoom.frame(settingPercent: 0.5, baseSize: base, center: anchor),
                       CGRect(x: 425, y: 350, width: 150, height: 100), "50% 中心锚点")
    tb.expectRectEqual(PinZoom.frame(settingPercent: 2.0, baseSize: base, center: anchor),
                       CGRect(x: 200, y: 200, width: 600, height: 400), "200% 中心锚点")
    tb.expectRectEqual(PinZoom.frame(settingPercent: 5.0, baseSize: base, center: anchor),
                       CGRect(x: 200, y: 200, width: 600, height: 400), "500% 夹到 200%")
    tb.expectRectEqual(PinZoom.frame(settingPercent: 0.1, baseSize: base, center: anchor),
                       CGRect(x: 425, y: 350, width: 150, height: 100), "10% 夹到 50%")
    tb.expect(PinZoom.frame(settingPercent: 1.0, baseSize: .zero, center: anchor) == nil, "基准 0 → nil")
    tb.expect(PinZoom.frame(settingPercent: 1.0, baseSize: base, center: CGPoint(x: CGFloat.nan, y: 0)) == nil,
              "锚点 NaN → nil")
    // 中心不动：缩完中心还是 anchor
    if let f = PinZoom.frame(settingPercent: 1.5, baseSize: base, center: anchor) {
        tb.expectClose(f.midX, anchor.x, "中心锚点 x 不动")
        tb.expectClose(f.midY, anchor.y, "中心锚点 y 不动")
        tb.expectClose(f.width, 450, "150% 宽 450")
        tb.expectClose(f.height, 300, "150% 高 300")
    } else {
        tb.expect(false, "150% 应能算出 frame")
    }

    let scrollFrame = CGRect(x: 0, y: 0, width: 200, height: 100)
    if let scrollZoomed = PinZoom.frameByScrolling(frame: scrollFrame, baseSize: CGSize(width: 200, height: 100),
                                                    factor: 1.1, anchor: CGPoint(x: 200, y: 100)) {
        tb.expectClose(scrollZoomed.minX, -20, "滚轮 110% minX")
        tb.expectClose(scrollZoomed.minY, -10, "滚轮 110% minY")
        tb.expectClose(scrollZoomed.width, 220, "滚轮 110% 宽")
        tb.expectClose(scrollZoomed.height, 110, "滚轮 110% 高")
    } else {
        tb.expect(false, "滚轮 110% 应能算出 frame")
    }
    tb.expectRectEqual(PinZoom.frameByScrolling(frame: scrollFrame, baseSize: CGSize(width: 200, height: 100),
                                                factor: 0.01, anchor: .zero),
                       CGRect(x: 0, y: 0, width: 32, height: 16), "滚轮下限 minSide 32")
    tb.expectRectEqual(PinZoom.frameByScrolling(frame: scrollFrame, baseSize: CGSize(width: 200, height: 100),
                                                factor: 100, anchor: .zero),
                       CGRect(x: 0, y: 0, width: 1600, height: 800), "滚轮上限 8 倍宽")
    tb.expect(PinZoom.frameByScrolling(frame: scrollFrame, baseSize: base, factor: 0, anchor: .zero) == nil,
              "factor 0 → nil")
    tb.expect(PinZoom.frameByScrolling(frame: scrollFrame, baseSize: base, factor: -1, anchor: .zero) == nil,
              "factor 负 → nil")
    tb.expect(PinZoom.frameByScrolling(frame: scrollFrame, baseSize: base, factor: .nan, anchor: .zero) == nil,
              "factor NaN → nil")

    // ============================================================
    // MARK: 2) 八向 / 方向键组合斜向（1 屏幕像素 = 1/scale 点）
    // ============================================================

    tb.expectEqual(PinPadDirection.allCases.count, 8, "八向方向盘 8 个方向")
    tb.expectEqual(Set(PinPadDirection.allCases.map(\.directions)).count, 8, "8 个方向组合互不重复")
    tb.expectEqual(PinPadDirection.fromArrowKeyCode(123), .left, "方向键左 = 左")
    tb.expectEqual(PinPadDirection.fromArrowKeyCode(124), .right, "方向键右 = 右")
    tb.expectEqual(PinPadDirection.fromArrowKeyCode(125), .down, "方向键下 = 下")
    tb.expectEqual(PinPadDirection.fromArrowKeyCode(126), .up, "方向键上 = 上")
    tb.expect(PinPadDirection.fromArrowKeyCode(49) == nil, "空格不是方向键")
    tb.expect(PinPadDirection.fromArrowKeyCode(0) == nil, "A 不是方向键")

    tb.expectEqual(PinMoveDirection([.left, .right]).resolved, [], "左+右抵消")
    tb.expectEqual(PinMoveDirection([.up, .down]).resolved, [], "上+下抵消")
    tb.expectEqual(PinMoveDirection([.up, .left]).resolved, [.up, .left], "上+左 = 斜向")
    tb.expectEqual(PinMoveDirection([.right, .down, .left]).resolved, [.down], "右+下+左 → 下（左右抵消）")

    tb.expectEqual(PinMovement.translation(for: [.up], screenScale: 2), CGPoint(x: 0, y: 0.5),
                   "Retina 2x 上移 1 屏幕像素 = 0.5pt")
    tb.expectEqual(PinMovement.translation(for: [.left], screenScale: 2), CGPoint(x: -0.5, y: 0),
                   "Retina 2x 左移 1 像素")
    tb.expectEqual(PinMovement.translation(for: [.up, .right], screenScale: 2),
                   CGPoint(x: 0.5, y: 0.5), "右上斜向两轴各 1 像素")
    tb.expectEqual(PinMovement.translation(for: [.left, .right], screenScale: 2), .zero, "左右抵消 = 不动")
    tb.expectEqual(PinMovement.translation(for: [], screenScale: 2), .zero, "空方向 = 不动")
    tb.expectEqual(PinMovement.translation(for: [.up], screenScale: 1), CGPoint(x: 0, y: 1),
                   "1x 屏上移 1pt")
    tb.expectEqual(PinMovement.translation(for: [.up], screenScale: 0), CGPoint(x: 0, y: 1),
                   "非法倍率回退 1x")
    tb.expectEqual(PinMovement.translation(for: [.down], screenScale: .nan), CGPoint(x: 0, y: -1),
                   "NaN 倍率回退 1x")

    for direction in PinPadDirection.allCases {
        let t = PinMovement.translation(for: direction.directions, screenScale: 2)
        tb.expect(t != .zero, "\(direction) 产生非零位移")
        tb.expect(abs(t.x) <= 0.5 + 1e-9 && abs(t.y) <= 0.5 + 1e-9, "\(direction) 每轴最多 1 屏幕像素")
    }
    tb.expectEqual(PinMovement.translation(for: PinPadDirection.upRight.directions, screenScale: 2),
                   CGPoint(x: 0.5, y: 0.5), "方向盘右上 = 斜向 0.5pt")
    tb.expectEqual(PinMovement.translation(for: PinPadDirection.downLeft.directions, screenScale: 2),
                   CGPoint(x: -0.5, y: -0.5), "方向盘左下 = 斜向 -0.5pt")

    // ============================================================
    // MARK: 3) 旋转 / 翻转：尺寸与坐标 + 像素方向
    // ============================================================

    tb.expect(PinImageOperation.rotateLeft.swapsDimensions, "左旋宽高互换")
    tb.expect(PinImageOperation.rotateRight.swapsDimensions, "右旋宽高互换")
    tb.expect(!PinImageOperation.flipHorizontal.swapsDimensions, "水平翻转不换宽高")
    tb.expect(!PinImageOperation.flipVertical.swapsDimensions, "垂直翻转不换宽高")

    let size = CGSize(width: 200, height: 120)
    tb.expectEqual(PinImageGeometry.transformedSize(size, by: .rotateRight),
                   CGSize(width: 120, height: 200), "右旋尺寸宽高互换")
    tb.expectEqual(PinImageGeometry.transformedSize(size, by: .rotateLeft),
                   CGSize(width: 120, height: 200), "左旋尺寸宽高互换")
    tb.expectEqual(PinImageGeometry.transformedSize(size, by: .flipHorizontal), size, "水平翻转尺寸不变")
    tb.expectEqual(PinImageGeometry.transformedSize(size, by: .flipVertical), size, "垂直翻转尺寸不变")

    let frame = CGRect(x: 100, y: 50, width: 200, height: 100)
    tb.expectEqual(PinImageGeometry.frameKeepingCenter(frame, after: .rotateRight),
                   CGRect(x: 150, y: 0, width: 100, height: 200), "右旋保持中心、宽高互换")
    tb.expectEqual(PinImageGeometry.frameKeepingCenter(frame, after: .rotateLeft),
                   CGRect(x: 150, y: 0, width: 100, height: 200), "左旋保持中心、宽高互换")
    tb.expectEqual(PinImageGeometry.frameKeepingCenter(frame, after: .flipHorizontal), frame,
                   "水平翻转 frame 不变")
    tb.expectEqual(PinImageGeometry.frameKeepingCenter(frame, after: .flipVertical), frame,
                   "垂直翻转 frame 不变")
    let rotated = PinImageGeometry.frameKeepingCenter(frame, after: .rotateRight)
    tb.expectClose(rotated.midX, frame.midX, "旋转后中心 x 不变")
    tb.expectClose(rotated.midY, frame.midY, "旋转后中心 y 不变")
    // 旋转缩放比保持：150% 的窗口转完还是 150%
    let baseSize = CGSize(width: 200, height: 100)
    let zoomed = CGRect(x: 0, y: 0, width: 300, height: 150)
    let zoomedRotated = PinImageGeometry.frameKeepingCenter(zoomed, after: .rotateRight)
    let rotatedBase = PinImageGeometry.transformedSize(baseSize, by: .rotateRight)
    tb.expectClose(PinZoom.percent(frame: zoomedRotated, baseSize: rotatedBase), 1.5, "旋转后缩放比保持 150%")

    // 像素级：2×1 横图 [红, 蓝]
    let red: (UInt8, UInt8, UInt8, UInt8) = (255, 0, 0, 255)
    let blue: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 255, 255)
    if let horizontal = pcMakeImage(width: 2, height: 1, pixels: [red, blue]) {
        let src = pcPixels(of: horizontal)
        tb.expect(src.count == 2 && pcIsRed(src[0]) && pcIsBlue(src[1]), "测试原图 [红, 蓝]")
        if let right = PinImageGeometry.apply(.rotateRight, to: horizontal) {
            tb.expectEqual(right.width, 1, "右旋后宽 1")
            tb.expectEqual(right.height, 2, "右旋后高 2")
            let px = pcPixels(of: right)
            tb.expect(px.count == 2 && pcIsRed(px[0]) && pcIsBlue(px[1]), "顺时针 90°：红在上、蓝在下")
        } else {
            tb.expect(false, "右旋应返回新图")
        }
        if let left = PinImageGeometry.apply(.rotateLeft, to: horizontal) {
            tb.expectEqual(left.width, 1, "左旋后宽 1")
            tb.expectEqual(left.height, 2, "左旋后高 2")
            let px = pcPixels(of: left)
            tb.expect(px.count == 2 && pcIsBlue(px[0]) && pcIsRed(px[1]), "逆时针 90°：蓝在上、红在下")
        } else {
            tb.expect(false, "左旋应返回新图")
        }
        if let flipped = PinImageGeometry.apply(.flipHorizontal, to: horizontal) {
            tb.expectEqual(flipped.width, 2, "水平翻转宽不变")
            tb.expectEqual(flipped.height, 1, "水平翻转高不变")
            let px = pcPixels(of: flipped)
            tb.expect(px.count == 2 && pcIsBlue(px[0]) && pcIsRed(px[1]), "水平翻转：[蓝, 红]")
        } else {
            tb.expect(false, "水平翻转应返回新图")
        }
        if let twice = PinImageGeometry.apply(.rotateRight, to: horizontal)
            .flatMap({ PinImageGeometry.apply(.rotateRight, to: $0) }) {
            tb.expectEqual(twice.width, 2, "右旋两次宽回到 2")
            tb.expectEqual(twice.height, 1, "右旋两次高回到 1")
            let px = pcPixels(of: twice)
            tb.expect(px.count == 2 && pcIsBlue(px[0]) && pcIsRed(px[1]), "右旋两次 = 180°：左右颠倒")
        } else {
            tb.expect(false, "右旋两次应成功")
        }
        if let round = PinImageGeometry.apply(.rotateRight, to: horizontal)
            .flatMap({ PinImageGeometry.apply(.rotateLeft, to: $0) }) {
            let px = pcPixels(of: round)
            tb.expectEqual(round.width, 2, "右旋再左旋宽恢复")
            tb.expect(px.count == 2 && pcIsRed(px[0]) && pcIsBlue(px[1]), "右旋再左旋回到原图")
        } else {
            tb.expect(false, "旋转往返应成功")
        }
    } else {
        tb.expect(false, "无法创建测试横图")
    }
    if let vertical = pcMakeImage(width: 1, height: 2, pixels: [red, blue]) {
        if let flipped = PinImageGeometry.apply(.flipVertical, to: vertical) {
            tb.expectEqual(flipped.width, 1, "垂直翻转宽不变")
            tb.expectEqual(flipped.height, 2, "垂直翻转高不变")
            let px = pcPixels(of: flipped)
            tb.expect(px.count == 2 && pcIsBlue(px[0]) && pcIsRed(px[1]), "垂直翻转：上红下蓝 → 上蓝下红")
        } else {
            tb.expect(false, "垂直翻转应返回新图")
        }
    } else {
        tb.expect(false, "无法创建测试竖图")
    }

    // ============================================================
    // MARK: 4) 替换内容（从文件打开 / 标注回写）几何
    // ============================================================

    tb.expectEqual(PinContentReplacement.baseSize(pixelSize: CGSize(width: 800, height: 600), screenScale: 2),
                   CGSize(width: 400, height: 300), "800×600 @2x → 400×300pt")
    tb.expectEqual(PinContentReplacement.baseSize(pixelSize: CGSize(width: 800, height: 600), screenScale: 1),
                   CGSize(width: 800, height: 600), "1x 屏 → 800×600pt")
    tb.expectEqual(PinContentReplacement.baseSize(pixelSize: CGSize(width: 800, height: 600), screenScale: 0),
                   CGSize(width: 400, height: 300), "倍率非法 → 按 2x 兜底")
    tb.expectEqual(PinContentReplacement.baseSize(pixelSize: .zero, screenScale: 2), .zero, "像素 0 → zero")
    tb.expectEqual(PinContentReplacement.baseSize(pixelSize: CGSize(width: CGFloat.nan, height: 10), screenScale: 2),
                   .zero, "像素 NaN → zero")

    let oldFrame = CGRect(x: 100, y: 100, width: 400, height: 300)
    tb.expectEqual(PinContentReplacement.frame(oldFrame: oldFrame,
                                               oldBaseSize: CGSize(width: 400, height: 300),
                                               newBaseSize: CGSize(width: 300, height: 300)),
                   CGRect(x: 150, y: 100, width: 300, height: 300), "100% 替换：中心不变、按新比例")
    tb.expectEqual(PinContentReplacement.frame(oldFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
                                               oldBaseSize: CGSize(width: 400, height: 300),
                                               newBaseSize: CGSize(width: 200, height: 100)),
                   CGRect(x: 200, y: 200, width: 400, height: 200), "200% 替换：缩放比保持 200%")
    tb.expectEqual(PinContentReplacement.frame(oldFrame: oldFrame,
                                               oldBaseSize: CGSize(width: 400, height: 300),
                                               newBaseSize: .zero),
                   oldFrame, "新基准无效 → 保持旧 frame")
    tb.expectEqual(PinContentReplacement.frame(oldFrame: oldFrame,
                                               oldBaseSize: .zero,
                                               newBaseSize: CGSize(width: 100, height: 100)),
                   oldFrame, "旧基准无效 → 保持旧 frame")

    // ============================================================
    // MARK: 5) 悬浮面板布局 / 命中 / 滑条 / 贴角定位
    // ============================================================

    tb.expectEqual(PinControlPanelLayout.size, CGSize(width: 328, height: 100), "展开面板 328×100")
    tb.expectEqual(PinControlPanelLayout.collapsedSize, CGSize(width: 112, height: 28), "收起胶囊 112×28")

    let entries = PinControlPanelLayout.items()
    tb.expectEqual(entries.count, 21, "展开面板 21 个部件（拖动柄+缩放+读数+收起关闭+方向盘8+旋转翻转4+选字）")
    let panelBounds = CGRect(origin: .zero, size: PinControlPanelLayout.size)
    for entry in entries {
        tb.expect(panelBounds.contains(entry.rect), "部件 \(entry.item) 在面板内")
        tb.expect(!entry.rect.isNull && entry.rect.width > 0 && entry.rect.height > 0, "部件 \(entry.item) 尺寸有效")
        tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: entry.rect.midX, y: entry.rect.midY)),
                       entry.item, "命中 \(entry.item)")
    }
    // 可点部件矩形两两不重叠（拖动柄 / 读数除外：读数只读不命中？读数是独立元素，不应重叠）
    for i in 0..<entries.count {
        for j in (i + 1)..<entries.count {
            let a = entries[i].rect
            let b = entries[j].rect
            let overlap = a.intersection(b)
            tb.expect(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                      "部件 \(entries[i].item) 与 \(entries[j].item) 不重叠")
        }
    }
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 1, y: 1)) == nil, "面板空白处不命中")
    tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: 22, y: 22)), .pad(.downLeft),
                   "方向盘左下格命中 .downLeft")
    tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: 40, y: 58)), .pad(.up),
                   "方向盘上格命中 .up")
    // 方向盘 8 格互不重叠 & 都在 3×3 网格内
    for direction in PinPadDirection.allCases {
        guard let pos = PinControlPanelLayout.padGridPosition(direction),
              let rect = PinControlPanelLayout.rect(for: .pad(direction)) else {
            tb.expect(false, "方向盘 \(direction) 应有位置")
            continue
        }
        tb.expect((0..<3).contains(pos.col) && (0..<3).contains(pos.row), "方向盘 \(direction) 在 3×3 网格内")
        tb.expect(!rect.isNull, "方向盘 \(direction) 有矩形")
    }

    let collapsedEntries = PinControlPanelLayout.collapsedItems()
    tb.expectEqual(collapsedEntries.count, 4, "收起胶囊 4 个部件（拖动柄/读数/展开/关闭）")
    let collapsedBounds = CGRect(origin: .zero, size: PinControlPanelLayout.collapsedSize)
    for entry in collapsedEntries {
        tb.expect(collapsedBounds.contains(entry.rect), "收起胶囊部件 \(entry.item) 在面板内")
        tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: entry.rect.midX, y: entry.rect.midY), collapsed: true),
                       entry.item, "收起胶囊命中 \(entry.item)")
    }
    tb.expectEqual(PinControlPanelLayout.rect(for: .zoomSlider, collapsed: true), nil, "收起后没有滑条")

    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMinX), 0, "滑条左端 0")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMaxX), 1, "滑条右端 1")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMinX - 50), 0, "越左夹 0")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMaxX + 50), 1, "越右夹 1")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: .nan), 0, "NaN x → 0")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 0), PinControlPanelLayout.sliderMinX, "0 → 左端")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 1), PinControlPanelLayout.sliderMaxX, "1 → 右端")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 0.5), PinControlPanelLayout.sliderMinX + 38, "0.5 → 中点")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 1.0), PinControlPanelLayout.sliderMinX + 76.0 / 3.0,
                   "100% → 滑条 1/3 处（线性 50%–200%）")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 3.0), PinControlPanelLayout.sliderMaxX,
                   "300% → 滑条夹在右端 200%")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 0.2), PinControlPanelLayout.sliderMinX,
                   "20% → 滑条夹在左端 50%")
    let track = PinControlPanelLayout.sliderTrackRect()
    tb.expect(track.width == PinControlPanelLayout.sliderWidth, "滑条轨道宽度")
    if let sliderRect = PinControlPanelLayout.rect(for: .zoomSlider) {
        tb.expect(sliderRect.contains(track), "滑条轨道在滑条命中区内")
    }

    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let panelSize = PinControlPanelLayout.size
    // 大图：贴图内顶部居中、内缩 8pt
    let bigPin = CGRect(x: 100, y: 100, width: 500, height: 400)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: bigPin, panelSize: panelSize, visibleFrame: visible),
                   CGRect(x: 186, y: 392, width: 328, height: 100), "面板贴在图内顶部居中（内缩 8）")
    // 小图：放不下 → 图下方 8pt
    let smallPin = CGRect(x: 500, y: 400, width: 100, height: 80)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: smallPin, panelSize: panelSize, visibleFrame: visible),
                   CGRect(x: 386, y: 292, width: 328, height: 100), "小图下面 8pt")
    // 靠近屏幕底部的小图：下方放不下 → 图上方
    let bottomPin = CGRect(x: 500, y: 4, width: 100, height: 80)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: bottomPin, panelSize: panelSize, visibleFrame: visible),
                   CGRect(x: 386, y: 92, width: 328, height: 100), "下方放不下 → 图上方 8pt")
    // 右下角小图：水平越界 → 夹进可见区
    let cornerPin = CGRect(x: 1350, y: 400, width: 80, height: 80)
    let placedCorner = PinControlPanelLayout.frame(pinFrame: cornerPin, panelSize: panelSize, visibleFrame: visible)
    tb.expect(placedCorner.maxX <= visible.maxX - PinControlPanelLayout.screenInset + 0.001, "面板夹进屏幕右边界")
    tb.expect(placedCorner.minX >= visible.minX, "面板不越过左边界")
    // 收起胶囊也能定位（更小，大图仍能放图内）
    let collapsedPlaced = PinControlPanelLayout.frame(pinFrame: bigPin,
                                                      panelSize: PinControlPanelLayout.collapsedSize,
                                                      visibleFrame: visible)
    tb.expect(collapsedPlaced.width == 112 && collapsedPlaced.height == 28, "收起胶囊贴放尺寸")
    tb.expect(collapsedPlaced.maxX <= bigPin.maxX && collapsedPlaced.minX >= bigPin.minX, "收起胶囊在贴图水平范围内")

    // ============================================================
    // MARK: 6) 状态：阴影 / 选字模式持久化、来源、隐藏显示、菜单模型
    // ============================================================

    let suiteName = "tShot.tests.pinControl"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        print("❌ PinControl 无法创建测试用 UserDefaults")
        return 1
    }
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    tb.expectEqual(PinShadowStore.defaultsKey, "tShot.pin.shadow", "阴影 UserDefaults 键名")
    tb.expectEqual(PinShadowStore.load(from: defaults), true, "阴影默认开")
    PinShadowStore.save(false, to: defaults)
    tb.expectEqual(PinShadowStore.load(from: defaults), false, "取消阴影记住了")
    PinShadowStore.save(true, to: defaults)
    tb.expectEqual(PinShadowStore.load(from: defaults), true, "恢复阴影记住了")
    PinShadowStore.clear(defaults)
    tb.expect(defaults.object(forKey: PinShadowStore.defaultsKey) == nil, "clear 删掉阴影键")
    tb.expectEqual(PinShadowStore.load(from: defaults), true, "清掉后回到默认开")

    tb.expectEqual(PinTextSelectionStore.defaultsKey, "tShot.pin.textSelection", "选字模式键名")
    tb.expectEqual(PinTextSelectionStore.load(from: defaults), false, "选字模式首次默认关")
    PinTextSelectionStore.save(true, to: defaults)
    tb.expectEqual(PinTextSelectionStore.load(from: defaults), true, "打开选字模式被记住")
    PinTextSelectionStore.save(false, to: defaults)
    tb.expectEqual(PinTextSelectionStore.load(from: defaults), false, "关闭选字模式也被记住")
    PinTextSelectionStore.clear(defaults)
    tb.expect(defaults.object(forKey: PinTextSelectionStore.defaultsKey) == nil, "clear 删掉选字键")
    tb.expectEqual(PinTextSelectionStore.load(from: defaults), false, "清掉后默认关")

    tb.expectEqual(PinOrigin.capture.isInShelf, true, "截图来源已在暂存库")
    tb.expectEqual(PinOrigin.shelf.isInShelf, true, "暂存 / 历史来源已在暂存库")
    tb.expectEqual(PinOrigin.clipboard.isInShelf, false, "剪贴板来源不在暂存库")
    tb.expectEqual(PinOrigin.file.isInShelf, false, "文件来源不在暂存库")

    var visibility = PinVisibilityState()
    tb.expectEqual(visibility.isAllHidden, false, "初始未隐藏")
    tb.expectEqual(visibility.apply(hidden: false), false, "已经是未隐藏 → 无变化（不发事件）")
    tb.expectEqual(visibility.apply(hidden: true), true, "隐藏 → 变化")
    tb.expectEqual(visibility.apply(hidden: true), false, "重复隐藏 → 无变化")
    tb.expectEqual(visibility.isAllHidden, true, "镜像为隐藏")
    tb.expectEqual(visibility.apply(hidden: false), true, "显示 → 变化")
    tb.expectEqual(visibility.toggle(), true, "toggle 从显示变隐藏")
    tb.expectEqual(visibility.toggle(), false, "toggle 再变回显示")
    visibility.reset()
    tb.expectEqual(visibility.isAllHidden, false, "reset 回未隐藏")

    L10n.language = .simplifiedChinese
    func menuAction(_ items: [PinMenuItem], _ action: PinMenuAction) -> PinMenuItem? {
        for item in items {
            if case .action(let a) = item.kind, a == action { return item }
            if let found = menuAction(item.submenu, action) { return found }
        }
        return nil
    }
    let ctxDefault = PinMenuContext(shadowOn: true, isClickThrough: false, opacity: 1.0,
                                    textSelectionOn: false, inShelf: true, optionHeld: false, isAllHidden: false)
    let zhMenu = PinMenuModel.rightClickMenu(context: ctxDefault)
    tb.expectEqual(zhMenu.count, 12, "右键菜单 12 项（复制 / 识别文字 / 另存为 / 从文件 / 标注 / 分隔 / 阴影 / 不透明度 / 穿透 / 分隔 / 关闭 / 全部贴图）")
    tb.expect(zhMenu.contains { $0.kind == .separator }, "右键菜单含分隔线")
    tb.expect(menuAction(zhMenu, .copy)?.title == "复制", "菜单：复制")
    tb.expect(menuAction(zhMenu, .copy)?.keyEquivalent == "c", "复制 ⌘C")
    tb.expect(menuAction(zhMenu, .recognizeText)?.title == "识别文字", "菜单：识别文字")
    tb.expect(menuAction(zhMenu, .saveAs)?.title == "另存为…", "菜单：另存为…")
    tb.expect(menuAction(zhMenu, .openFile)?.title == "从文件打开…", "菜单：从文件打开…")
    tb.expect(menuAction(zhMenu, .annotate)?.title == "标注（空格）", "菜单：标注（空格）")
    tb.expect(menuAction(zhMenu, .saveToShelf) == nil, "已在暂存库：不显示保存至暂存库")
    tb.expect(!zhMenu.contains { $0.title.contains("实际大小") }, "实际大小 100% 不在右键菜单")
    tb.expect(menuAction(zhMenu, .toggleShadow)?.title == "取消阴影（H）", "菜单：取消阴影（H）")
    tb.expectEqual(menuAction(zhMenu, .toggleShadow)?.checked, true, "阴影开 → 打勾")
    tb.expect(menuAction(zhMenu, .toggleShadow)?.keyEquivalent == "", "阴影 H 不用系统 keyEquivalent（标题里带提示）")
    let opacityParent = zhMenu.first { $0.title == "不透明度（[ / ] 微调）" }
    tb.expect(opacityParent != nil, "菜单：不透明度子菜单")
    tb.expectEqual(opacityParent?.submenu.count, 4, "不透明度 4 个档位")
    let opacityCtx = PinMenuContext(shadowOn: false, isClickThrough: true, opacity: 0.75,
                                    textSelectionOn: false, inShelf: false, optionHeld: true, isAllHidden: true)
    let zhMenu2 = PinMenuModel.rightClickMenu(context: opacityCtx)
    tb.expect(menuAction(zhMenu2, .openFile)?.title == "从文件新建贴图…", "按住 Option → 从文件新建贴图…")
    tb.expect(menuAction(zhMenu2, .saveToShelf)?.title == "保存至暂存库", "不在暂存库 → 显示保存至暂存库")
    tb.expect(menuAction(zhMenu2, .saveToShelf) != nil, "保存至暂存库存在")
    tb.expect(menuAction(zhMenu2, .toggleShadow)?.title == "恢复阴影（H）", "阴影关 → 恢复阴影（H）")
    tb.expectEqual(menuAction(zhMenu2, .toggleShadow)?.checked, false, "阴影关 → 不打勾")
    tb.expectEqual(menuAction(zhMenu2, .clickThrough)?.checked, true, "鼠标穿透打勾")
    tb.expectEqual(menuAction(zhMenu2, .opacity(0.75))?.checked, true, "不透明度 75% 打勾")
    tb.expectEqual(menuAction(zhMenu2, .opacity(1.0))?.checked, false, "不透明度 100% 不打勾")
    // 顺序：识别文字在另存为前，另存为在从文件前，阴影在不透明度前，关闭在最后
    func menuIndex(_ items: [PinMenuItem], _ action: PinMenuAction) -> Int? {
        for (i, item) in items.enumerated() {
            if case .action(let a) = item.kind, a == action { return i }
        }
        return nil
    }
    if let iRecognize = menuIndex(zhMenu, .recognizeText),
       let iSaveAs = menuIndex(zhMenu, .saveAs),
       let iOpen = menuIndex(zhMenu, .openFile),
       let iAnnotate = menuIndex(zhMenu, .annotate),
       let iShadow = menuIndex(zhMenu, .toggleShadow),
       let iClose = menuIndex(zhMenu, .close) {
        tb.expect(iRecognize < iSaveAs && iSaveAs < iOpen && iOpen < iAnnotate, "菜单顺序：识别文字→另存为→从文件→标注")
        tb.expect(iAnnotate < iShadow && iShadow < iClose, "菜单顺序：标注→阴影→关闭")
        tb.expect(iClose == zhMenu.count - 2, "关闭后面只剩「全部贴图」子菜单")
    } else {
        tb.expect(false, "菜单关键项应齐全")
    }
    tb.expectEqual(zhMenu.last?.title, "全部贴图", "最后一项是「全部贴图」二级菜单")
    let allSub = zhMenu.last?.submenu ?? []
    tb.expect(menuAction(allSub, .closeAll)?.title == "全部关闭（⇧⌘W）", "二级菜单：全部关闭（⇧⌘W）")
    tb.expect(menuAction(allSub, .toggleHideAll)?.title == "隐藏全部贴图（⌃H）", "二级菜单：隐藏全部贴图（⌃H）")
    let zhMenuHidden = PinMenuModel.rightClickMenu(context: PinMenuContext(shadowOn: true, isClickThrough: false,
                                                                            opacity: 1, textSelectionOn: false,
                                                                            inShelf: true, optionHeld: false,
                                                                            isAllHidden: true))
    tb.expect(menuAction(zhMenuHidden.last?.submenu ?? [], .toggleHideAll)?.title == "显示全部贴图（⌃H）",
              "已隐藏 → 二级菜单显示「显示全部贴图（⌃H）」")
    tb.expectEqual(PinMenuModel.hideAllTitle(isAllHidden: false), "隐藏全部贴图", "状态栏标题：隐藏全部贴图")
    tb.expectEqual(PinMenuModel.hideAllTitle(isAllHidden: true), "显示全部贴图", "状态栏标题：显示全部贴图")
    // 所有菜单项文案非空（VoiceOver / AX 标题可读）
    func allTitles(_ items: [PinMenuItem]) -> [String] {
        items.flatMap { $0.title.isEmpty ? allTitles($0.submenu) : [$0.title] + allTitles($0.submenu) }
    }
    tb.expect(allTitles(zhMenu2).allSatisfy { !$0.isEmpty }, "右键菜单全部项文案非空（AX 可读）")
    tb.expect(allTitles(zhMenu2).count >= 14, "右键菜单文案条数（含子菜单）")

    L10n.language = .english
    let enMenu = PinMenuModel.rightClickMenu(context: ctxDefault)
    tb.expect(menuAction(enMenu, .recognizeText)?.title == "Recognize Text", "英文：识别文字")
    tb.expect(menuAction(enMenu, .openFile)?.title == "Open from File…", "英文：从文件打开…")
    tb.expect(menuAction(enMenu, .annotate)?.title == "Annotate (Space)", "英文：标注（空格）")
    tb.expect(menuAction(enMenu, .toggleShadow)?.title == "Hide Shadow (H)", "英文：取消阴影")
    tb.expect(menuAction(enMenu, .close)?.title == "Close (⌘W)", "英文：关闭")
    tb.expect(PinMenuModel.hideAllTitle(isAllHidden: true) == "Show All Pinned Images", "英文：显示全部贴图")
    tb.expect(PinMenuModel.openFileTitle(optionHeld: true) == "New Pin from File…", "英文：从文件新建贴图…")

    // ============================================================
    // MARK: 7) helper 协议：新命令 / 事件编解码（JSON Lines）+ 防循环闸门
    // ============================================================

    func roundTrip(_ message: PinHelperMessage, _ label: String) {
        let line = PinHelperWire.encode(message)
        tb.expect(line.last == 0x0A, "\(label)：编码以换行结尾")
        guard let decoded = PinHelperWire.decode(line: line) else {
            tb.expect(false, "\(label)：应能解码")
            return
        }
        tb.expectEqual(decoded, message, "\(label)：往返相等")
    }

    roundTrip(PinHelperMessage(command: .hideAll), "hideAll 命令")
    roundTrip(PinHelperMessage(command: .showAll), "showAll 命令")
    roundTrip(PinHelperMessage(command: .replaceImage, id: 3, path: "/tmp/x.png",
                               pixelWidth: 800, pixelHeight: 600, pointWidth: 400, pointHeight: 300,
                               frame: [10, 20, 400, 300]), "replaceImage 命令")
    roundTrip(PinHelperMessage(command: .setInShelf, id: 4, inShelfState: true), "setInShelf 命令")
    roundTrip(PinHelperMessage(command: .create, id: 5, path: "/tmp/p.png", pixelWidth: 10, pixelHeight: 20,
                               pointWidth: 5, pointHeight: 10, frame: [0, 0, 5, 10], opacity: 0.75,
                               clickThrough: false, inShelf: false), "create 带 inShelf")
    roundTrip(PinHelperMessage(event: .shadow, id: 1, shadow: false), "shadow 事件")
    roundTrip(PinHelperMessage(event: .visibility, hidden: true), "visibility 事件")
    roundTrip(PinHelperMessage(event: .requestEdit, id: 1, path: "/tmp/edit.png",
                               pixelWidth: 100, pixelHeight: 50, pointWidth: 50, pointHeight: 25,
                               frame: [1, 2, 50, 25]), "requestEdit 事件")
    roundTrip(PinHelperMessage(event: .requestOCR, id: 1, path: "/tmp/ocr.png",
                               pixelWidth: 100, pixelHeight: 50, frame: [1, 2, 50, 25]), "requestOCR 事件")
    roundTrip(PinHelperMessage(event: .requestOpenFile, id: 1, optionHeld: true), "requestOpenFile 事件")
    roundTrip(PinHelperMessage(event: .requestSaveToShelf, id: 1, path: "/tmp/s.png",
                               pixelWidth: 100, pixelHeight: 50, pointWidth: 50, pointHeight: 25),
              "requestSaveToShelf 事件")
    roundTrip(PinHelperMessage(event: .replaceFailed, id: 9), "replaceFailed 事件")

    // 旧消息（没有新字段）照样解码
    if let legacy = PinHelperWire.decode(line: Data("{\"command\":\"closeAll\"}\n".utf8)) {
        tb.expectEqual(legacy.command, .closeAll, "旧 closeAll JSON 兼容")
        tb.expect(legacy.inShelf == nil && legacy.hidden == nil && legacy.shadow == nil, "缺省新字段为 nil")
    } else {
        tb.expect(false, "旧 closeAll JSON 应能解码")
    }
    tb.expect(PinHelperWire.decode(line: Data("{bad\n".utf8)) == nil, "坏 JSON → nil")
    tb.expect(PinHelperWire.decode(line: Data()) == nil, "空行 → nil")
    // 枚举新命令 / 事件 rawValue 稳定（跨进程线协议不能随手改名）
    tb.expectEqual(PinHelperMessage.Command.hideAll.rawValue, "hideAll", "命令名 hideAll")
    tb.expectEqual(PinHelperMessage.Command.showAll.rawValue, "showAll", "命令名 showAll")
    tb.expectEqual(PinHelperMessage.Command.replaceImage.rawValue, "replaceImage", "命令名 replaceImage")
    tb.expectEqual(PinHelperMessage.Command.setInShelf.rawValue, "setInShelf", "命令名 setInShelf")
    tb.expectEqual(PinHelperMessage.Event.shadow.rawValue, "shadow", "事件名 shadow")
    tb.expectEqual(PinHelperMessage.Event.visibility.rawValue, "visibility", "事件名 visibility")
    tb.expectEqual(PinHelperMessage.Event.requestEdit.rawValue, "requestEdit", "事件名 requestEdit")
    tb.expectEqual(PinHelperMessage.Event.requestOCR.rawValue, "requestOCR", "事件名 requestOCR")
    tb.expectEqual(PinHelperMessage.Event.requestOpenFile.rawValue, "requestOpenFile", "事件名 requestOpenFile")
    tb.expectEqual(PinHelperMessage.Event.requestSaveToShelf.rawValue, "requestSaveToShelf", "事件名 requestSaveToShelf")
    tb.expectEqual(PinHelperMessage.Event.replaceFailed.rawValue, "replaceFailed", "事件名 replaceFailed")

    // 行缓冲：新消息命令拆成任意小块也能切行
    var buffer = PinHelperLineBuffer()
    let line1 = PinHelperWire.encode(PinHelperMessage(command: .hideAll))
    let line2 = PinHelperWire.encode(PinHelperMessage(event: .visibility, hidden: true))
    buffer.append(line1.prefix(5))
    tb.expect(buffer.nextMessage() == nil, "半行不出消息")
    buffer.append(line1.dropFirst(5) + line2.prefix(3))
    tb.expectEqual(buffer.nextMessage()?.command, .hideAll, "凑满第一行出 hideAll")
    tb.expect(buffer.nextMessage() == nil, "第二行还差一点")
    buffer.append(line2.dropFirst(3))
    tb.expectEqual(buffer.nextMessage()?.event, .visibility, "凑满第二行出 visibility")

    // 防循环闸门
    var gate = PinCommandGate()
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .hideAll)), "没有贴图时 hideAll 被挡")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .showAll)), "没有贴图时 showAll 被挡")
    tb.expect(gate.register(id: 1), "登记贴图 #1")
    tb.expect(!gate.register(id: 1), "重复登记返回 false")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .hideAll)), "第一次 hideAll 执行")
    gate.noteAppliedVisibility(true)
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .hideAll)), "重复 hideAll 被挡（不再回事件）")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .showAll)), "showAll 执行")
    gate.noteAppliedVisibility(false)
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .showAll)), "重复 showAll 被挡")
    // helper 自己隐藏后，主进程补发的 hideAll 被挡（防回环）
    gate.noteLocalVisibility(hidden: true)
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .hideAll)), "本地已隐藏 → 主进程 hideAll 被挡")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .showAll)), "再 showAll 仍执行")
    gate.noteAppliedVisibility(false)
    // 新贴图贴出自动取消隐藏
    gate.noteLocalVisibility(hidden: true)
    tb.expect(gate.revealOnCreate(), "隐藏状态贴新图 → 取消隐藏")
    tb.expect(!gate.revealOnCreate(), "已未隐藏 → 再 reveal 无变化")
    // replaceImage：只认识已知 id
    tb.expect(gate.shouldApply(PinHelperMessage(command: .replaceImage, id: 1, path: "/p.png")), "已知 id 替换执行")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .replaceImage, id: 99, path: "/p.png")), "未知 id 替换被挡")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .replaceImage, id: nil, path: "/p.png")), "缺 id 替换被挡")
    // setInShelf：只接受变化值
    tb.expect(gate.shouldApply(PinHelperMessage(command: .setInShelf, id: 1, inShelfState: true)), "入库状态 → true 执行")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .setInShelf, id: 1, inShelfState: true)), "重复 true 被挡")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .setInShelf, id: 1, inShelfState: false)), "入库状态 → false 执行")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .setInShelf, id: 1, inShelfState: nil)), "缺状态被挡")
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .setInShelf, id: 99, inShelfState: true)), "未知 id setInShelf 被挡")
    // 其他命令永远放行
    tb.expect(gate.shouldApply(PinHelperMessage(command: .close, id: 1)), "close 放行")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .closeAll)), "closeAll 放行")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .clampToScreens)), "clampToScreens 放行")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .setClickThrough, id: 1, clickThrough: true)), "setClickThrough 放行")
    tb.expect(gate.shouldApply(PinHelperMessage(command: .create, id: 2)), "create 放行")
    gate.unregister(id: 1)
    tb.expect(!gate.shouldApply(PinHelperMessage(command: .replaceImage, id: 1, path: "/p.png")), "移除后替换被挡")
    tb.expect(gate.knownIDs == [2], "knownIDs 只留未关闭的")
    tb.expect(gate.inShelfByID[1] == nil, "移除后清掉入库状态")

    // ============================================================
    // MARK: 8) 贴图悬浮面板 / 右键菜单无障碍
    // ============================================================

    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.pinControlPanel(), "贴图控制面板", "中文：面板组标签")
    tb.expect(AccessibilityLabels.pinControlPanelHelp().contains("⌥"), "面板帮助提到 ⌥ 拖动")
    tb.expect(AccessibilityLabels.pinAction(.recognizeText) == "识别文字", "中文：识别文字标签")
    tb.expect(AccessibilityLabels.pinAction(.toggleTextSelection) == "选字模式", "中文：选字模式标签")
    tb.expect(AccessibilityLabels.pinAction(.rotateRight) == "向右旋转 90°", "中文：旋转标签")
    tb.expect(AccessibilityLabels.pinAction(.flipHorizontal) == "水平翻转", "中文：翻转标签")
    tb.expect(AccessibilityLabels.pinHelp().contains("空格 标注"), "贴图帮助列出空格标注")
    tb.expect(AccessibilityLabels.pinHelp().contains("⌃H"), "贴图帮助列出 ⌃H 隐藏/显示全部")
    tb.expectEqual(AccessibilityItems.pinActions(),
                   [.copy, .saveAs, .actualSize, .recognizeText, .openFile, .annotate,
                    .toggleShadow, .toggleTextSelection, .close],
                   "贴图 VoiceOver 自定义操作顺序")

    let expandedItems = AccessibilityItems.pinControlPanelItems(collapsed: false, percent: 1.0,
                                                               textSelectionOn: false)
    tb.expectEqual(expandedItems.count, 20, "展开面板无障碍元素 20 项")
    if let preset0 = pcItem(expandedItems, id: "pin.control.zoomPreset.0") {
        tb.expectEqual(preset0.role, .button, "50% 按钮角色")
        tb.expectEqual(preset0.label, "缩放到 50%", "50% 按钮标签")
        tb.expectEqual(preset0.action, .pin(.zoom50), "50% 动作")
        tb.expectEqual(preset0.frame, PinControlPanelLayout.rect(for: .zoomPreset(0)) ?? .zero, "50% 按钮 frame")
    } else { tb.expect(false, "缺 50% 按钮元素") }
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.1")?.label, "缩放到 100%", "100% 按钮标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.1")?.action, .pin(.zoom100), "100% 动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.1")?.value, "当前", "100% 当前档标记")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.2")?.label, "缩放到 200%", "200% 按钮标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.2")?.action, .pin(.zoom200), "200% 动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomPreset.2")?.value, nil, "非当前档无当前标记")

    if let slider = pcItem(expandedItems, id: "pin.control.zoomSlider") {
        tb.expectEqual(slider.role, .slider, "缩放滑条角色 slider")
        tb.expectEqual(slider.label, "缩放比例", "滑条标签")
        tb.expectEqual(slider.value, "100%", "滑条当前值 100%")
        tb.expect(slider.help?.contains("50%–200%") == true, "滑条帮助说明范围")
        tb.expectEqual(slider.action, .pinZoomSlider, "滑条动作")
    } else { tb.expect(false, "缺滑条元素") }
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomReadout")?.role, .staticText, "缩放读数角色")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomReadout")?.value, "100%", "缩放读数值")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.zoomReadout")?.label, "当前缩放", "缩放读数标签")

    // 超过 200% 的滚轮缩放：读数如实显示、滑条值也显示实际值
    let zoomedItems = AccessibilityItems.pinControlPanelItems(collapsed: false, percent: 3.0,
                                                             textSelectionOn: true)
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomReadout")?.value, "300%", "滚轮 300% 读数如实")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomSlider")?.value, "300%", "滑条元素值显示实际 300%")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomPreset.1")?.value, nil, "300% 不命中 100% 当前档")

    tb.expectEqual(pcItem(expandedItems, id: "pin.control.rotateLeft")?.label, "向左旋转 90°", "左旋标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.rotateLeft")?.action, .pin(.rotateLeft), "左旋动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.rotateRight")?.action, .pin(.rotateRight), "右旋动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.flipHorizontal")?.label, "水平翻转", "水平翻转标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.flipVertical")?.action, .pin(.flipVertical), "垂直翻转动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.toggleTextSelection")?.label, "选字模式", "选字模式标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.toggleTextSelection")?.value, "关", "选字模式关")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.toggleTextSelection")?.action, .pin(.toggleTextSelection),
                   "选字模式动作")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.toggleTextSelection")?.value, "开", "选字模式开")
    tb.expect(pcItem(expandedItems, id: "pin.control.toggleTextSelection")?.help?.contains("⌥") == true,
              "选字模式帮助说明 ⌥ 拖动")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.togglePanelCollapsed")?.label, "收起面板", "收起面板标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.togglePanelCollapsed")?.action,
                   .pin(.togglePanelCollapsed), "收起面板动作")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.close")?.label, "关闭贴图", "关闭贴图标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.close")?.action, .pin(.close), "关闭贴图动作")

    // 方向盘 8 个按钮
    for direction in PinPadDirection.allCases {
        let id = "pin.control.pad.\(direction.rawValue)"
        if let item = pcItem(expandedItems, id: id) {
            tb.expectEqual(item.action, .pinMove(direction), "方向盘 \(direction) 动作")
            tb.expect(!item.label.isEmpty, "方向盘 \(direction) 标签非空")
            tb.expect(item.help?.contains("1 屏幕像素") == true, "方向盘 \(direction) 帮助说明 1 屏幕像素")
            tb.expectEqual(item.frame, PinControlPanelLayout.rect(for: .pad(direction)) ?? .zero,
                           "方向盘 \(direction) frame")
        } else {
            tb.expect(false, "缺方向盘元素 \(direction)")
        }
    }
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.pad.\(PinPadDirection.up.rawValue)")?.label, "向上移动", "上移标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.pad.\(PinPadDirection.upRight.rawValue)")?.label,
                   "向右上移动", "右上标签")
    tb.expectEqual(pcItem(expandedItems, id: "pin.control.pad.\(PinPadDirection.downLeft.rawValue)")?.label,
                   "向左下移动", "左下标签")

    let collapsedItems = AccessibilityItems.pinControlPanelItems(collapsed: true, percent: 1.5,
                                                                textSelectionOn: false)
    tb.expectEqual(collapsedItems.count, 3, "收起胶囊无障碍元素 3 项（读数 / 展开 / 关闭）")
    tb.expectEqual(pcItem(collapsedItems, id: "pin.control.zoomReadout")?.value, "150%", "收起胶囊读数 150%")
    tb.expectEqual(pcItem(collapsedItems, id: "pin.control.expand")?.label, "展开面板", "展开面板标签")
    tb.expectEqual(pcItem(collapsedItems, id: "pin.control.expand")?.action, .pin(.togglePanelCollapsed), "展开动作")
    tb.expectEqual(pcItem(collapsedItems, id: "pin.control.close")?.action, .pin(.close), "收起胶囊关闭动作")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.pinControlPanel(), "Pin Controls", "英文：面板组标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.zoomPreset(0)), "Zoom to 50%", "英文：50% 标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.pad(.upRight)), "Move Up-Right", "英文：右上标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.textSelection), "Live Text", "英文：选字模式")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.close), "Close Pin", "英文：关闭贴图")
    tb.expectEqual(AccessibilityLabels.pinControlHelp(.textSelection)?.contains("⌥"), true, "英文：选字帮助提到 ⌥")
    let enItems = AccessibilityItems.pinControlPanelItems(collapsed: false, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(pcItem(enItems, id: "pin.control.zoomPreset.0")?.label, "Zoom to 50%", "英文：50% 元素")
    tb.expectEqual(pcItem(enItems, id: "pin.control.toggleTextSelection")?.label, "Live Text", "英文：选字元素")
    tb.expectEqual(pcItem(enItems, id: "pin.control.pad.\(PinPadDirection.down.rawValue)")?.label, "Move Down",
                   "英文：下移元素")

    // ============================================================
    // MARK: 9) 新文案在 9 份 L10nCatalog 里都有译文
    // ============================================================

    let requiredKeys: [(String, String)] = [
        ("贴图控制面板", "Pin Controls"),
        ("缩放比例", "Zoom Level"),
        ("当前缩放", "Current Zoom"),
        ("选字模式", "Live Text"),
        ("关闭贴图", "Close Pin"),
        ("收起面板", "Collapse Panel"),
        ("展开面板", "Expand Panel"),
        ("向左旋转 90°", "Rotate Left 90°"),
        ("向右旋转 90°", "Rotate Right 90°"),
        ("水平翻转", "Flip Horizontally"),
        ("垂直翻转", "Flip Vertically"),
        ("向上移动", "Move Up"),
        ("向右上移动", "Move Up-Right"),
        ("隐藏全部贴图", "Hide All Pinned Images"),
        ("显示全部贴图", "Show All Pinned Images"),
        ("从文件打开…", "Open from File…"),
        ("从文件新建贴图…", "New Pin from File…"),
        ("保存至暂存库", "Save to Shelf"),
        ("取消阴影（H）", "Hide Shadow (H)"),
        ("恢复阴影（H）", "Show Shadow (H)"),
        ("标注（空格）", "Annotate (Space)"),
        ("识别文字", "Recognize Text")
    ]
    for language in L10nCatalog.languages {
        var missing: [String] = []
        for (zh, en) in requiredKeys {
            let key = zh + "\u{1F}" + en
            if L10nCatalog.translation(for: key, language: language) == nil { missing.append(en) }
        }
        tb.expect(missing.isEmpty, "\(language) 缺少新文案译文：\(missing.joined(separator: ", "))")
    }

    if tb.failures == 0 {
        print("✅ PinControl \(tb.checks) 项断言全部通过")
    } else {
        print("❌ PinControl \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
