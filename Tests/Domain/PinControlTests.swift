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
    // MARK: 2b) 微调累加器：不足 1 点的步长攒成整点再移窗口（修「只能往下和往左」）
    // ============================================================
    // AppKit 的窗口 frame 原点是整数点（setFrameOrigin 向下取整），直接把 0.5pt 交给窗口：
    // +0.5 回读原地不动（↑ / → 没反应）、−0.5 回读 −1（↓ / ← 一次跳 2 屏幕像素）。先固定这个前提：
    func appKitReadback(_ origin: CGFloat, step: CGFloat) -> CGFloat { (origin + step).rounded(.down) }
    tb.expectEqual(appKitReadback(100, step: 0.5), 100, "修复前 ↑/→：100 + 0.5 向下取整回 100（原地不动）")
    tb.expectEqual(appKitReadback(100, step: -0.5), 99, "修复前 ↓/←：100 − 0.5 向下取整成 99（一次跳 2 像素）")

    let upStep = PinMovement.translation(for: [.up], screenScale: 2)
    var upAcc = PinMoveAccumulator()
    tb.expectEqual(upAcc.take(upStep), .zero, "↑ 第一次 0.5pt：攒着不动")
    tb.expectEqual(upAcc.take(upStep), CGPoint(x: 0, y: 1), "↑ 第二次凑够 +1pt")
    tb.expectEqual(upAcc.remainder, .zero, "凑够整点后余量清零")

    let rightStep = PinMovement.translation(for: [.right], screenScale: 2)
    var rightAcc = PinMoveAccumulator()
    tb.expectEqual(rightAcc.take(rightStep), .zero, "→ 第一次攒着")
    tb.expectEqual(rightAcc.take(rightStep), CGPoint(x: 1, y: 0), "→ 第二次凑够 +1pt（右移曾经没反应）")

    let downStep = PinMovement.translation(for: [.down], screenScale: 2)
    var downAcc = PinMoveAccumulator()
    tb.expectEqual(downAcc.take(downStep), .zero, "↓ 第一次攒着（不再一次跳 1pt）")
    tb.expectEqual(downAcc.take(downStep), CGPoint(x: 0, y: -1), "↓ 第二次 −1pt")

    let leftStep = PinMovement.translation(for: [.left], screenScale: 2)
    var leftAcc = PinMoveAccumulator()
    tb.expectEqual(leftAcc.take(leftStep), .zero, "← 第一次攒着")
    tb.expectEqual(leftAcc.take(leftStep), CGPoint(x: -1, y: 0), "← 第二次 −1pt")

    for pad in PinPadDirection.allCases {
        var acc = PinMoveAccumulator()
        let step = PinMovement.translation(for: pad.directions, screenScale: 2)
        var total = CGPoint.zero
        for _ in 0..<4 {
            let d = acc.take(step)
            total.x += d.x
            total.y += d.y
        }
        tb.expectEqual(total, CGPoint(x: step.x * 4, y: step.y * 4), "\(pad) 按 4 次 = 4 屏幕像素（四方向 + 四斜向一致）")
    }

    var oneX = PinMoveAccumulator()
    tb.expectEqual(oneX.take(PinMovement.translation(for: [.up], screenScale: 1)), CGPoint(x: 0, y: 1),
                   "1x 屏 ↑ 一次就 1pt")

    var cancel = PinMoveAccumulator()
    tb.expectEqual(cancel.take(CGPoint(x: 0, y: 0.5)), .zero, "↑ 半格")
    tb.expectEqual(cancel.take(CGPoint(x: 0, y: -0.5)), .zero, "↓ 半格抵消")
    tb.expectEqual(cancel.remainder, .zero, "抵消后余量归零")
    tb.expectEqual(cancel.take(CGPoint(x: 0, y: 0.5)), .zero, "再 ↑ 仍是半格")
    tb.expectEqual(cancel.take(CGPoint(x: 0, y: 0.5)), CGPoint(x: 0, y: 1), "再 ↑ 凑够 +1")

    var diag = PinMoveAccumulator()
    let diagStep = PinMovement.translation(for: [.up, .right], screenScale: 2)
    tb.expectEqual(diag.take(diagStep), .zero, "右上第一次攒着")
    tb.expectEqual(diag.take(diagStep), CGPoint(x: 1, y: 1), "右上第二次 (1, 1)")

    var third = PinMoveAccumulator()
    tb.expectEqual(third.take(CGPoint(x: 0, y: 1.0 / 3)), .zero, "1/3 第一次")
    tb.expectEqual(third.take(CGPoint(x: 0, y: 1.0 / 3)), .zero, "1/3 第二次")
    tb.expectEqual(third.take(CGPoint(x: 0, y: 1.0 / 3)), CGPoint(x: 0, y: 1), "1/3 第三次凑够 1pt（浮点误差不吞）")

    var bad = PinMoveAccumulator()
    tb.expectEqual(bad.take(CGPoint(x: CGFloat.nan, y: 1)), .zero, "NaN 忽略")
    tb.expectEqual(bad.remainder, .zero, "NaN 不污染余量")
    tb.expectEqual(bad.take(CGPoint(x: 0.5, y: CGFloat.infinity)), .zero, "inf 忽略")
    tb.expectEqual(bad.remainder, .zero, "inf 不污染余量")

    var resetAcc = PinMoveAccumulator()
    _ = resetAcc.take(CGPoint(x: 0.5, y: 0.5))
    resetAcc.reset()
    tb.expectEqual(resetAcc.remainder, .zero, "reset 清零")
    tb.expectEqual(resetAcc.take(CGPoint(x: 0.5, y: 0)), .zero, "reset 后从头攒")

    var fixedY: CGFloat = 100
    var fixedAcc = PinMoveAccumulator()
    for _ in 0..<6 {
        fixedY += fixedAcc.take(PinMovement.translation(for: [.up], screenScale: 2)).y
    }
    tb.expectEqual(fixedY, 103, "修复后 ↑ 按 6 次 = 6 屏幕像素 = 3pt")

    // B4：鼠标拖动 / 缩放 / 旋转 / 换屏 clamp 后窗口被整点重设，必须 reset 余量（否则残留半格让下一按跳 1pt）
    var dragAcc = PinMoveAccumulator()
    tb.expectEqual(dragAcc.take(upStep), .zero, "拖动前先按 ↑ 留半格余量")
    dragAcc.reset()   // 对应 PinWindowController：拖动 / 缩放 / 滚轮 / 旋转 / clamp → geometryDidChange 里 reset
    tb.expectEqual(dragAcc.remainder, .zero, "拖动后余量清零")
    tb.expectEqual(dragAcc.take(upStep), .zero, "拖动后第一下 ↑ 只攒半格、不跳 1pt")
    tb.expectEqual(dragAcc.take(upStep), CGPoint(x: 0, y: 1), "拖动后再按一次才凑够 1pt（连续 2 次 1pt 语义保持）")
    var staleAcc = PinMoveAccumulator()
    tb.expectEqual(staleAcc.take(upStep), .zero, "（对照）拖动前留下半格")
    var staleY: CGFloat = 100
    staleY += staleAcc.take(upStep).y
    tb.expectEqual(staleY, 101, "（对照）不 reset 的话拖动后第一下 ↑ 就跳 1pt（B4 原缺陷）")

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

    tb.expectEqual(PinControlPanelLayout.size, CGSize(width: 188, height: 28), "胶囊条 188×28")
    tb.expectEqual(PinControlPanelLayout.cornerRadius, 14, "胶囊圆角 = 高度一半")
    tb.expectEqual(PinControlPanelLayout.zoomPopoverSize, CGSize(width: 216, height: 72), "缩放弹层 216×72")
    tb.expectEqual(PinControlPanelLayout.movePopoverSize, CGSize(width: 80, height: 80), "移动弹层 80×80")

    let entries = PinControlPanelLayout.items()
    tb.expectEqual(entries.count, 7, "胶囊条 7 个部件（拖动柄 / − / 读数 / + / 旋转 / 选字 / 关闭）")
    tb.expectEqual(entries.map(\.item),
                   [.grip, .zoomOut, .zoomReadout, .zoomIn, .rotateRight, .textSelection, .close],
                   "胶囊条从左到右顺序：拖动柄 − 读数 + ↻ 选字 ×")
    let panelBounds = CGRect(origin: .zero, size: PinControlPanelLayout.size)
    for entry in entries {
        tb.expect(panelBounds.contains(entry.rect), "胶囊部件 \(entry.item) 在胶囊内")
        tb.expect(!entry.rect.isNull && entry.rect.width > 0 && entry.rect.height > 0, "胶囊部件 \(entry.item) 尺寸有效")
        tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: entry.rect.midX, y: entry.rect.midY)),
                       entry.item, "命中 \(entry.item)")
    }
    for i in 0..<entries.count {
        for j in (i + 1)..<entries.count {
            let a = entries[i].rect
            let b = entries[j].rect
            let overlap = a.intersection(b)
            tb.expect(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                      "胶囊部件 \(entries[i].item) 与 \(entries[j].item) 不重叠")
        }
    }
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 1, y: 1)) == nil, "胶囊空白处不命中")
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 100, y: 25)) == nil, "胶囊按钮上方空隙不命中")

    // 方向盘 / 滑条 / 预设 / 左旋 / 翻转都不常驻在胶囊条上（低频收起来）
    for direction in PinPadDirection.allCases {
        tb.expect(PinControlPanelLayout.rect(for: .pad(direction)) == nil, "胶囊条上不常驻方向盘 \(direction)")
        tb.expect(PinControlPanelLayout.rect(for: .pad(direction), popover: .zoom) == nil, "缩放弹层里没有方向盘 \(direction)")
    }
    tb.expect(PinControlPanelLayout.rect(for: .zoomPreset(0)) == nil, "胶囊条上不常驻 50% 预设")
    tb.expect(PinControlPanelLayout.rect(for: .zoomPreset(1)) == nil, "胶囊条上不常驻 100% 预设")
    tb.expect(PinControlPanelLayout.rect(for: .zoomPreset(2)) == nil, "胶囊条上不常驻 200% 预设")
    tb.expect(PinControlPanelLayout.rect(for: .zoomSlider) == nil, "胶囊条上不常驻滑条")
    tb.expect(PinControlPanelLayout.rect(for: .rotateLeft) == nil, "胶囊条上不常驻左旋按钮")
    tb.expect(PinControlPanelLayout.rect(for: .flipHorizontal) == nil, "胶囊条上不常驻水平翻转")
    tb.expect(PinControlPanelLayout.rect(for: .flipVertical) == nil, "胶囊条上不常驻垂直翻转")

    // 弹层窗口几何：胶囊贴窗口右上，弹层向左 / 下展开（右边对齐），胶囊位置不动
    tb.expectEqual(PinControlPanelLayout.windowSize(for: .none), PinControlPanelLayout.size, "无弹层窗口 = 胶囊")
    tb.expectEqual(PinControlPanelLayout.windowSize(for: .zoom),
                   CGSize(width: 216, height: 28 + 6 + 72), "缩放弹层窗口 = 胶囊 + 间隙 6 + 弹层 72")
    tb.expectEqual(PinControlPanelLayout.windowSize(for: .move),
                   CGSize(width: 188, height: 28 + 6 + 80), "移动弹层窗口 = 胶囊宽 188 + 间隙 6 + 弹层 80")
    tb.expectEqual(PinControlPanelLayout.capsuleRect(for: .none),
                   CGRect(x: 0, y: 0, width: 188, height: 28), "无弹层胶囊在窗口原点")
    tb.expectEqual(PinControlPanelLayout.capsuleRect(for: .zoom),
                   CGRect(x: 28, y: 78, width: 188, height: 28), "缩放弹层时胶囊在窗口右上")
    tb.expectEqual(PinControlPanelLayout.capsuleRect(for: .move),
                   CGRect(x: 0, y: 86, width: 188, height: 28), "移动弹层时胶囊在窗口顶部")
    tb.expectEqual(PinControlPanelLayout.popoverRect(for: .zoom),
                   CGRect(x: 0, y: 0, width: 216, height: 72), "缩放弹层贴左下、右边对齐")
    tb.expectEqual(PinControlPanelLayout.popoverRect(for: .move),
                   CGRect(x: 108, y: 0, width: 80, height: 80), "移动弹层贴左下、右边对齐")
    tb.expect(PinControlPanelLayout.popoverRect(for: .none) == nil, "无弹层没有弹层矩形")
    tb.expectEqual(PinControlPanelLayout.capsuleRect(for: .zoom).maxX, 216, "胶囊右边对齐弹层右边")
    tb.expectEqual(PinControlPanelLayout.capsuleRect(for: .move).maxX, 188, "移动弹层右边对齐胶囊右边")
    tb.expect(PinControlPanelLayout.capsuleRect(for: .zoom).minY > (PinControlPanelLayout.popoverRect(for: .zoom)?.maxY ?? 0),
              "弹层在胶囊下方不重叠")
    tb.expect(PinControlPanelLayout.capsuleRect(for: .move).minY > (PinControlPanelLayout.popoverRect(for: .move)?.maxY ?? 0),
              "移动弹层在胶囊下方不重叠")

    // 缩放弹层：50 / 100 / 200 预设 + 50%–200% 滑条
    let zoomEntries = PinControlPanelLayout.entries(popover: .zoom)
    tb.expectEqual(zoomEntries.count, 11, "缩放弹层打开：胶囊 7 + 预设 3 + 滑条 1")
    let zoomWindow = CGRect(origin: .zero, size: PinControlPanelLayout.windowSize(for: .zoom))
    for entry in zoomEntries {
        tb.expect(zoomWindow.contains(entry.rect), "缩放弹层部件 \(entry.item) 在窗口内")
        tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: entry.rect.midX, y: entry.rect.midY), popover: .zoom),
                       entry.item, "缩放弹层命中 \(entry.item)")
        tb.expectEqual(PinControlPanelLayout.rect(for: entry.item, popover: .zoom), entry.rect,
                       "缩放弹层 rect(for:) 与 entries 一致 \(entry.item)")
    }
    for i in 0..<zoomEntries.count {
        for j in (i + 1)..<zoomEntries.count {
            let overlap = zoomEntries[i].rect.intersection(zoomEntries[j].rect)
            tb.expect(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                      "缩放弹层部件 \(zoomEntries[i].item) 与 \(zoomEntries[j].item) 不重叠")
        }
    }
    tb.expectEqual(PinControlPanelLayout.rect(for: .zoomPreset(0), popover: .zoom),
                   CGRect(x: 10, y: 40, width: 60, height: 24), "50% 预设按钮矩形")
    tb.expectEqual(PinControlPanelLayout.rect(for: .zoomPreset(1), popover: .zoom),
                   CGRect(x: 78, y: 40, width: 60, height: 24), "100% 预设按钮矩形")
    tb.expectEqual(PinControlPanelLayout.rect(for: .zoomPreset(2), popover: .zoom),
                   CGRect(x: 146, y: 40, width: 60, height: 24), "200% 预设按钮矩形")
    tb.expectEqual(PinControlPanelLayout.rect(for: .zoomSlider, popover: .zoom),
                   CGRect(x: 6, y: 6, width: 204, height: 26), "滑条命中区在弹层下行")
    tb.expect(PinControlPanelLayout.rect(for: .zoomSlider, popover: .none) == nil, "无弹层时没有滑条命中区")
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 100, y: 19), popover: .none) == nil, "弹层没开时原滑条位置不命中")
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 100, y: 34), popover: .zoom) == nil, "弹层空白（预设与滑条之间）不命中")

    // 移动弹层：折叠的八向盘 3×3（中心空着）
    let moveEntries = PinControlPanelLayout.entries(popover: .move)
    tb.expectEqual(moveEntries.count, 15, "移动弹层打开：胶囊 7 + 八向盘 8")
    let moveWindow = CGRect(origin: .zero, size: PinControlPanelLayout.windowSize(for: .move))
    for entry in moveEntries {
        tb.expect(moveWindow.contains(entry.rect), "移动弹层部件 \(entry.item) 在窗口内")
        tb.expectEqual(PinControlPanelLayout.hitTest(CGPoint(x: entry.rect.midX, y: entry.rect.midY), popover: .move),
                       entry.item, "移动弹层命中 \(entry.item)")
    }
    for i in 0..<moveEntries.count {
        for j in (i + 1)..<moveEntries.count {
            let overlap = moveEntries[i].rect.intersection(moveEntries[j].rect)
            tb.expect(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                      "移动弹层部件 \(moveEntries[i].item) 与 \(moveEntries[j].item) 不重叠")
        }
    }
    tb.expectEqual(PinControlPanelLayout.rect(for: .pad(.downLeft), popover: .move),
                   CGRect(x: 115, y: 7, width: 22, height: 22), "左下格 (0,0) 在窗口 (115,7)")
    tb.expectEqual(PinControlPanelLayout.rect(for: .pad(.up), popover: .move),
                   CGRect(x: 137, y: 51, width: 22, height: 22), "上格 (1,2) 在窗口 (137,51)")
    tb.expectEqual(PinControlPanelLayout.rect(for: .pad(.upRight), popover: .move),
                   CGRect(x: 159, y: 51, width: 22, height: 22), "右上格 (2,2) 在窗口 (159,51)")
    tb.expect(PinControlPanelLayout.hitTest(CGPoint(x: 108 + 40, y: 40), popover: .move) == nil, "方向盘中心格不命中")
    tb.expect(PinControlPanelLayout.rect(for: .zoomPreset(1), popover: .move) == nil, "移动弹层里没有缩放预设")
    tb.expect(PinControlPanelLayout.rect(for: .zoomSlider, popover: .move) == nil, "移动弹层里没有滑条")
    for direction in PinPadDirection.allCases {
        guard let pos = PinControlPanelLayout.padGridPosition(direction),
              let rect = PinControlPanelLayout.rect(for: .pad(direction), popover: .move) else {
            tb.expect(false, "方向盘 \(direction) 应有位置")
            continue
        }
        tb.expect((0..<3).contains(pos.col) && (0..<3).contains(pos.row), "方向盘 \(direction) 在 3×3 网格内")
        tb.expect(PinControlPanelLayout.popoverRect(for: .move)?.contains(rect) == true,
                  "方向盘 \(direction) 在移动弹层内")
    }
    tb.expectEqual(PinControlPanelLayout.padCellRect(col: 1, row: 1),
                   CGRect(x: 29, y: 29, width: 22, height: 22), "方向盘中心格（弹层局部坐标）")

    // 弹层切换状态机（点百分比 / 点手柄 / 点弹层外空白）
    tb.expectEqual(PinControlPopover.afterToggling(.none, item: .zoomReadout), .zoom, "点百分比：开缩放弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.zoom, item: .zoomReadout), .none, "再点百分比：关缩放弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.move, item: .zoomReadout), .zoom, "移动弹层开着点百分比 → 切缩放弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.zoom, item: .grip), .move, "缩放弹层开着点手柄 → 切移动弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.move, item: .grip), .none, "再点手柄：关移动弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.none, item: .grip), .move, "点手柄：开移动弹层（默认不出现）")
    tb.expectEqual(PinControlPopover.afterToggling(.zoom, item: nil), .none, "点弹层外空白关弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.move, item: nil), .none, "移动弹层外空白也关")
    tb.expectEqual(PinControlPopover.afterToggling(.none, item: nil), .none, "无弹层点空白仍无弹层")
    tb.expectEqual(PinControlPopover.afterToggling(.zoom, item: .zoomIn), .zoom, "点其它按钮不改弹层状态")
    tb.expectEqual(PinControlPopover.afterToggling(.move, item: .pad(.up)), .move, "点方向盘保持移动弹层")

    // − / + 步进：±10%，夹在 50%–200%，滚轮超过 200% 按 − 回 200%
    tb.expectClose(PinZoom.step, 0.1, "− / + 步进 10%")
    tb.expectClose(PinZoom.steppedPercent(1.0, by: 1), 1.1, "100% + → 110%")
    tb.expectClose(PinZoom.steppedPercent(1.0, by: -1), 0.9, "100% − → 90%")
    tb.expectClose(PinZoom.steppedPercent(1.5, by: 2), 1.7, "150% + 两档 → 170%")
    tb.expectClose(PinZoom.steppedPercent(1.5, by: -2), 1.3, "150% − 两档 → 130%")
    tb.expectClose(PinZoom.steppedPercent(2.0, by: 1), 2.0, "200% 再 + 夹在 200%")
    tb.expectClose(PinZoom.steppedPercent(1.95, by: 1), 2.0, "195% + → 夹到 200%")
    tb.expectClose(PinZoom.steppedPercent(0.5, by: -1), 0.5, "50% 再 − 夹在 50%")
    tb.expectClose(PinZoom.steppedPercent(0.55, by: -1), 0.5, "55% − → 夹到 50%")
    tb.expectClose(PinZoom.steppedPercent(3.0, by: -1), 2.0, "滚轮 300% 按 − 回到 200%")
    tb.expectClose(PinZoom.steppedPercent(3.0, by: 1), 2.0, "滚轮 300% 按 + 夹在 200%")
    tb.expectClose(PinZoom.steppedPercent(0.2, by: 1), 0.5, "20%（越界）按 + 直接回到 50%")
    tb.expectClose(PinZoom.steppedPercent(0.2, by: -1), 0.5, "20%（越界）按 − 夹在 50%")
    tb.expectClose(PinZoom.steppedPercent(.nan, by: 1), 1.1, "NaN 按 100% 起步 + 一档")
    tb.expectClose(PinZoom.steppedPercent(1.0, by: 0), 1.0, "0 档不变")

    // 滑条换算（弹层局部坐标）
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMinX), 0, "滑条左端 0")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMaxX), 1, "滑条右端 1")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMinX - 50), 0, "越左夹 0")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: PinControlPanelLayout.sliderMaxX + 50), 1, "越右夹 1")
    tb.expectClose(PinControlPanelLayout.sliderFraction(forX: .nan), 0, "NaN x → 0")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 0), PinControlPanelLayout.sliderMinX, "0 → 左端")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 1), PinControlPanelLayout.sliderMaxX, "1 → 右端")
    tb.expectClose(PinControlPanelLayout.sliderX(forFraction: 0.5), PinControlPanelLayout.sliderMinX + 96, "0.5 → 中点")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 1.0), PinControlPanelLayout.sliderMinX + 192.0 / 3.0,
                   "100% → 滑条 1/3 处（线性 50%–200%）")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 3.0), PinControlPanelLayout.sliderMaxX,
                   "300% → 滑条夹在右端 200%")
    tb.expectClose(PinControlPanelLayout.sliderX(forPercent: 0.2), PinControlPanelLayout.sliderMinX,
                   "20% → 滑条夹在左端 50%")
    let track = PinControlPanelLayout.sliderTrackRect()
    tb.expectEqual(track, CGRect(x: 12, y: 17, width: 192, height: 4), "滑条轨道（弹层局部坐标）")
    let zoomPopoverOrigin = PinControlPanelLayout.popoverRect(for: .zoom)?.origin ?? .zero
    if let sliderRect = PinControlPanelLayout.rect(for: .zoomSlider, popover: .zoom) {
        tb.expect(sliderRect.contains(track.offsetBy(dx: zoomPopoverOrigin.x, dy: zoomPopoverOrigin.y)),
                  "滑条轨道在滑条命中区内（窗口坐标）")
    }
    tb.expectEqual(PinControlPanelLayout.popoverLocalPoint(CGPoint(x: 12, y: 19), popover: .zoom),
                   CGPoint(x: 12, y: 19), "缩放弹层（窗口原点 = 弹层原点）局部坐标不变")
    tb.expectEqual(PinControlPanelLayout.popoverLocalPoint(CGPoint(x: 115, y: 7), popover: .move),
                   CGPoint(x: 7, y: 7), "移动弹层窗口坐标 → 弹层局部坐标（右下展开时减原点）")
    tb.expectEqual(PinControlPanelLayout.popoverLocalPoint(CGPoint(x: 12, y: 19), popover: .none),
                   CGPoint(x: 12, y: 19), "无弹层原样返回")

    // 贴角定位：优先图内右上角（内缩 8），图太小 → 图下方右对齐，再不行图上方，最后夹进屏幕可见区
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let bigPin = CGRect(x: 100, y: 100, width: 500, height: 400)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: bigPin, visibleFrame: visible),
                   CGRect(x: 404, y: 464, width: 188, height: 28), "胶囊贴图内右上角（内缩 8）")
    let bigZoom = PinControlPanelLayout.frame(pinFrame: bigPin, popover: .zoom, visibleFrame: visible)
    tb.expectEqual(bigZoom, CGRect(x: 376, y: 386, width: 216, height: 106), "缩放弹层向左下展开")
    // 胶囊全局位置不因开弹层而变
    tb.expectEqual(bigZoom.minX + PinControlPanelLayout.capsuleRect(for: .zoom).minX, 404, "开缩放弹层胶囊 x 不动")
    tb.expectEqual(bigZoom.minY + PinControlPanelLayout.capsuleRect(for: .zoom).minY, 464, "开缩放弹层胶囊 y 不动")
    let bigMove = PinControlPanelLayout.frame(pinFrame: bigPin, popover: .move, visibleFrame: visible)
    tb.expectEqual(bigMove, CGRect(x: 404, y: 378, width: 188, height: 114), "移动弹层向下展开")
    tb.expectEqual(bigMove.minX + PinControlPanelLayout.capsuleRect(for: .move).minX, 404, "开移动弹层胶囊 x 不动")
    tb.expectEqual(bigMove.minY + PinControlPanelLayout.capsuleRect(for: .move).minY, 464, "开移动弹层胶囊 y 不动")
    // 小图（宽 / 高放不下胶囊）：图下方右对齐 8pt
    let smallPin = CGRect(x: 500, y: 400, width: 100, height: 80)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: smallPin, visibleFrame: visible),
                   CGRect(x: 404, y: 364, width: 188, height: 28), "小图下面右对齐 8pt")
    // 靠近屏幕底部的小图：下方放不下 → 图上方
    let bottomPin = CGRect(x: 500, y: 4, width: 100, height: 80)
    tb.expectEqual(PinControlPanelLayout.frame(pinFrame: bottomPin, visibleFrame: visible),
                   CGRect(x: 404, y: 92, width: 188, height: 28), "下方放不下 → 图上方右对齐（间距 8）")
    // 靠近屏幕右边缘：夹进可见区
    let rightPin = CGRect(x: 1400, y: 400, width: 80, height: 80)
    let placedRight = PinControlPanelLayout.frame(pinFrame: rightPin, visibleFrame: visible)
    tb.expect(placedRight.maxX <= visible.maxX - PinControlPanelLayout.screenInset + 0.001, "胶囊夹进屏幕右边界")
    tb.expect(placedRight.minX >= visible.minX, "胶囊不越过左边界")
    let placedRightZoom = PinControlPanelLayout.frame(pinFrame: rightPin, popover: .zoom, visibleFrame: visible)
    tb.expect(placedRightZoom.maxX <= visible.maxX - PinControlPanelLayout.screenInset + 0.001, "缩放弹层也夹进屏幕右边界")
    tb.expect(placedRightZoom.minX >= visible.minX, "缩放弹层不越过左边界")
    tb.expect(placedRightZoom.minY >= visible.minY + PinControlPanelLayout.screenInset - 0.001, "弹层不越过屏幕下边界")
    // 大图：开弹层后胶囊仍在图内右上角
    tb.expect(bigZoom.maxX <= bigPin.maxX && bigZoom.minX >= bigPin.minX, "弹层窗口在图水平范围内（大图）")
    // 极小图（放不下胶囊 + 下方也没空间）：退化覆盖图内并被夹进可见区
    let tinyBottomPin = CGRect(x: 10, y: 10, width: 40, height: 20)
    let tinyPlaced = PinControlPanelLayout.frame(pinFrame: tinyBottomPin, visibleFrame: CGRect(x: 0, y: 0, width: 320, height: 60))
    tb.expect(tinyPlaced.minX >= PinControlPanelLayout.screenInset, "极小图胶囊夹进屏幕左边界")
    tb.expect(tinyPlaced.minY >= PinControlPanelLayout.screenInset, "极小图胶囊夹进屏幕下边界")
    tb.expect(PinControlPanelLayout.frame(pinFrame: .zero, visibleFrame: visible) == .zero, "无效贴图 frame 原样返回")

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

    // 1px 细边框：独立开关、默认关、持久化
    tb.expectEqual(PinBorderStore.defaultsKey, "tShot.pin.border", "边框 UserDefaults 键名")
    tb.expectEqual(PinBorderStore.load(from: defaults), false, "边框默认关")
    PinBorderStore.save(true, to: defaults)
    tb.expectEqual(PinBorderStore.load(from: defaults), true, "显示边框记住了")
    PinBorderStore.save(false, to: defaults)
    tb.expectEqual(PinBorderStore.load(from: defaults), false, "隐藏边框记住了")
    PinBorderStore.clear(defaults)
    tb.expect(defaults.object(forKey: PinBorderStore.defaultsKey) == nil, "clear 删掉边框键")
    tb.expectEqual(PinBorderStore.load(from: defaults), false, "清掉后回到默认关")
    // 边框绘制只看「显示边框」，与阴影互不牵连
    tb.expectEqual(PinBorder.isVisible(shadowOn: true, borderOn: false), false, "有阴影 + 边框关 → 不画边框")
    tb.expectEqual(PinBorder.isVisible(shadowOn: false, borderOn: false), false, "无阴影 + 边框关 → 不画边框（不再兜底）")
    tb.expectEqual(PinBorder.isVisible(shadowOn: true, borderOn: true), true, "有阴影 + 边框开 → 画边框")
    tb.expectEqual(PinBorder.isVisible(shadowOn: false, borderOn: true), true, "无阴影 + 边框开 → 画边框")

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
    tb.expectEqual(zhMenu.count, 14, "右键菜单 14 项（复制 / 识别文字 / 另存为 / 从文件 / 标注 / 旋转翻转 / 分隔 / 阴影 / 边框 / 不透明度 / 穿透 / 分隔 / 关闭 / 全部贴图）")
    tb.expect(zhMenu.contains { $0.kind == .separator }, "右键菜单含分隔线")
    tb.expect(menuAction(zhMenu, .copy)?.title == "复制", "菜单：复制")
    tb.expect(menuAction(zhMenu, .copy)?.keyEquivalent == "c", "复制 ⌘C")
    tb.expect(menuAction(zhMenu, .recognizeText)?.title == "识别文字", "菜单：识别文字")
    tb.expect(menuAction(zhMenu, .saveAs)?.title == "另存为…", "菜单：另存为…")
    tb.expect(menuAction(zhMenu, .openFile)?.title == "从文件打开…", "菜单：从文件打开…")
    tb.expect(menuAction(zhMenu, .annotate)?.title == "标注（空格）", "菜单：标注（空格）")
    // 旋转 / 翻转子菜单（右键菜单 + 胶囊条旋转按钮右键 / ⌥ 点击小菜单共用同一份模型）
    let rotateSub = zhMenu.first { $0.title == "旋转 / 翻转" && $0.kind == .submenu }
    tb.expect(rotateSub != nil, "菜单：旋转 / 翻转子菜单")
    tb.expectEqual(rotateSub?.submenu.map(\.title), ["向左旋转 90°", "向右旋转 90°", "水平翻转", "垂直翻转"],
                   "旋转 / 翻转 4 项：左旋 / 右旋 / 水平 / 垂直")
    tb.expectEqual(PinMenuModel.rotateFlipMenuItems().map(\.title),
                   ["向左旋转 90°", "向右旋转 90°", "水平翻转", "垂直翻转"], "旋转翻转小菜单 4 项")
    tb.expectEqual(rotateSub?.submenu.map(\.kind),
                   [.action(.rotateLeft), .action(.rotateRight), .action(.flipHorizontal), .action(.flipVertical)],
                   "旋转 / 翻转 子菜单动作")
    tb.expect(menuAction(zhMenu, .rotateLeft)?.title == "向左旋转 90°", "菜单：向左旋转 90°")
    tb.expect(menuAction(zhMenu, .rotateRight)?.title == "向右旋转 90°", "菜单：向右旋转 90°")
    tb.expect(menuAction(zhMenu, .flipHorizontal)?.title == "水平翻转", "菜单：水平翻转")
    tb.expect(menuAction(zhMenu, .flipVertical)?.title == "垂直翻转", "菜单：垂直翻转")
    tb.expect(menuAction(zhMenu, .saveToShelf) == nil, "已在暂存库：不显示保存至暂存库")
    tb.expect(!zhMenu.contains { $0.title.contains("实际大小") }, "实际大小 100% 不在右键菜单")
    tb.expect(menuAction(zhMenu, .toggleShadow)?.title == "取消阴影（H）", "菜单：取消阴影（H）")
    tb.expectEqual(menuAction(zhMenu, .toggleShadow)?.checked, true, "阴影开 → 打勾")
    tb.expect(menuAction(zhMenu, .toggleShadow)?.keyEquivalent == "", "阴影 H 不用系统 keyEquivalent（标题里带提示）")
    tb.expect(menuAction(zhMenu, .toggleBorder)?.title == "显示边框", "菜单：显示边框（默认关）")
    tb.expectEqual(menuAction(zhMenu, .toggleBorder)?.checked, false, "边框默认关 → 不打勾")
    tb.expect(menuAction(zhMenu, .toggleBorder)?.keyEquivalent == "", "边框不用系统 keyEquivalent")
    tb.expectEqual(PinMenuModel.borderTitle(borderOn: false), "显示边框", "边框关标题：显示边框")
    tb.expectEqual(PinMenuModel.borderTitle(borderOn: true), "隐藏边框", "边框开标题：隐藏边框")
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
    tb.expect(menuAction(zhMenu2, .toggleBorder)?.title == "显示边框", "边框上下文默认关 → 显示边框")
    tb.expectEqual(menuAction(zhMenu2, .toggleBorder)?.checked, false, "边框上下文默认关 → 不打勾")
    // 边框开：标题变「隐藏边框」且打勾（与阴影项互不影响）
    let borderCtx = PinMenuContext(shadowOn: false, borderOn: true, isClickThrough: false, opacity: 1,
                                   textSelectionOn: false, inShelf: true, optionHeld: false, isAllHidden: false)
    let zhMenu3 = PinMenuModel.rightClickMenu(context: borderCtx)
    tb.expect(menuAction(zhMenu3, .toggleBorder)?.title == "隐藏边框", "边框开 → 隐藏边框")
    tb.expectEqual(menuAction(zhMenu3, .toggleBorder)?.checked, true, "边框开 → 打勾")
    tb.expect(menuAction(zhMenu3, .toggleShadow)?.title == "恢复阴影（H）", "边框开不影响阴影项")
    tb.expectEqual(menuAction(zhMenu3, .toggleShadow)?.checked, false, "边框开不影响阴影勾选")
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
       let iRotate = zhMenu.firstIndex(where: { $0.title == "旋转 / 翻转" }),
       let iShadow = menuIndex(zhMenu, .toggleShadow),
       let iBorder = menuIndex(zhMenu, .toggleBorder),
       let iClose = menuIndex(zhMenu, .close) {
        tb.expect(iRecognize < iSaveAs && iSaveAs < iOpen && iOpen < iAnnotate, "菜单顺序：识别文字→另存为→从文件→标注")
        tb.expect(iAnnotate < iRotate && iRotate < iShadow, "菜单顺序：标注→旋转 / 翻转→阴影")
        tb.expect(iAnnotate < iShadow && iShadow < iBorder && iBorder < iClose, "菜单顺序：标注→阴影→边框→关闭")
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
    tb.expect(enMenu.contains { $0.title == "Rotate / Flip" }, "英文：旋转 / 翻转子菜单")
    tb.expect(menuAction(enMenu, .rotateRight)?.title == "Rotate Right 90°", "英文：右旋")
    tb.expect(menuAction(enMenu, .flipVertical)?.title == "Flip Vertically", "英文：垂直翻转")
    tb.expect(menuAction(enMenu, .openFile)?.title == "Open from File…", "英文：从文件打开…")
    tb.expect(menuAction(enMenu, .annotate)?.title == "Annotate (Space)", "英文：标注（空格）")
    tb.expect(menuAction(enMenu, .toggleShadow)?.title == "Hide Shadow (H)", "英文：取消阴影")
    tb.expect(menuAction(enMenu, .toggleBorder)?.title == "Show Border", "英文：显示边框")
    tb.expectEqual(menuAction(enMenu, .toggleBorder)?.checked, false, "英文：边框默认不打勾")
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
    roundTrip(PinHelperMessage(event: .border, id: 1, border: true), "border 事件")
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
        tb.expect(legacy.inShelf == nil && legacy.hidden == nil && legacy.shadow == nil && legacy.border == nil,
                  "缺省新字段为 nil")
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
    tb.expectEqual(PinHelperMessage.Event.border.rawValue, "border", "事件名 border")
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
    // MARK: 8) 胶囊条 / 弹层 / 右键菜单无障碍
    // ============================================================

    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.pinControlPanel(), "贴图控制面板", "中文：面板组标签")
    tb.expect(AccessibilityLabels.pinControlPanelHelp().contains("方向键"), "面板帮助提示方向键移动")
    tb.expect(AccessibilityLabels.pinControlPanelHelp().contains("⌥"), "面板帮助提到 ⌥ 拖动")
    tb.expect(AccessibilityLabels.pinAction(.recognizeText) == "识别文字", "中文：识别文字标签")
    tb.expect(AccessibilityLabels.pinAction(.toggleTextSelection) == "选字模式", "中文：选字模式标签")
    tb.expect(AccessibilityLabels.pinAction(.rotateRight) == "向右旋转 90°", "中文：旋转标签")
    tb.expect(AccessibilityLabels.pinAction(.flipHorizontal) == "水平翻转", "中文：翻转标签")
    tb.expect(AccessibilityLabels.pinAction(.zoomOut) == "缩小 10%", "中文：缩小 10% 标签")
    tb.expect(AccessibilityLabels.pinAction(.zoomIn) == "放大 10%", "中文：放大 10% 标签")
    tb.expect(AccessibilityLabels.pinHelp().contains("空格 标注"), "贴图帮助列出空格标注")
    tb.expect(AccessibilityLabels.pinHelp().contains("⌃H"), "贴图帮助列出 ⌃H 隐藏/显示全部")
    tb.expectEqual(AccessibilityItems.pinActions(),
                   [.copy, .saveAs, .actualSize, .recognizeText, .openFile, .annotate,
                    .toggleShadow, .toggleTextSelection, .close],
                   "贴图 VoiceOver 自定义操作顺序")

    let capsuleItems = AccessibilityItems.pinControlPanelItems(popover: .none, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(capsuleItems.count, 7, "胶囊条无障碍元素 7 项（默认无弹层）")
    tb.expectEqual(capsuleItems.map(\.id),
                   ["pin.control.grip", "pin.control.zoomOut", "pin.control.zoomReadout", "pin.control.zoomIn",
                    "pin.control.rotateRight", "pin.control.toggleTextSelection", "pin.control.close"],
                   "胶囊条无障碍元素顺序")
    if let grip = pcItem(capsuleItems, id: "pin.control.grip") {
        tb.expectEqual(grip.role, .button, "拖动柄角色")
        tb.expectEqual(grip.label, "拖动贴图", "拖动柄标签")
        tb.expectEqual(grip.action, .pinPopover(.move), "拖动柄动作 = 开关移动弹层")
        tb.expect(grip.help?.contains("方向键") == true, "拖动柄帮助提示方向键移动")
        tb.expect(grip.help?.contains("八向移动盘") == true, "拖动柄帮助说明单击打开八向盘")
        tb.expectEqual(grip.frame, PinControlPanelLayout.rect(for: .grip) ?? .zero, "拖动柄 frame")
    } else { tb.expect(false, "缺拖动柄元素") }
    if let zoomOut = pcItem(capsuleItems, id: "pin.control.zoomOut") {
        tb.expectEqual(zoomOut.label, "缩小", "缩小按钮标签")
        tb.expectEqual(zoomOut.action, .pin(.zoomOut), "缩小按钮动作")
        tb.expect(zoomOut.help?.contains("10%") == true, "缩小按钮帮助说明 10%")
        tb.expectEqual(zoomOut.frame, PinControlPanelLayout.rect(for: .zoomOut) ?? .zero, "缩小按钮 frame")
    } else { tb.expect(false, "缺缩小按钮") }
    tb.expectEqual(pcItem(capsuleItems, id: "pin.control.zoomIn")?.label, "放大", "放大按钮标签")
    tb.expectEqual(pcItem(capsuleItems, id: "pin.control.zoomIn")?.action, .pin(.zoomIn), "放大按钮动作")
    if let readout = pcItem(capsuleItems, id: "pin.control.zoomReadout") {
        tb.expectEqual(readout.role, .button, "百分比读数角色 = button（点击弹缩放弹层）")
        tb.expectEqual(readout.label, "当前缩放", "读数标签")
        tb.expectEqual(readout.value, "100%", "读数当前值 100%")
        tb.expectEqual(readout.action, .pinPopover(.zoom), "读数动作 = 开关缩放弹层")
        tb.expect(readout.help?.contains("50%–200%") == true, "读数帮助说明弹层里的预设与滑条")
        tb.expectEqual(readout.frame, PinControlPanelLayout.rect(for: .zoomReadout) ?? .zero, "读数 frame")
    } else { tb.expect(false, "缺读数按钮") }
    if let rotate = pcItem(capsuleItems, id: "pin.control.rotateRight") {
        tb.expectEqual(rotate.label, "向右旋转 90°", "旋转按钮标签")
        tb.expectEqual(rotate.action, .pin(.rotateRight), "旋转按钮动作 = 右转 90°")
        tb.expect(rotate.help?.contains("右键") == true, "旋转帮助说明右键菜单")
        tb.expect(rotate.help?.contains("⌥") == true, "旋转帮助说明 ⌥ 点击")
        tb.expect(rotate.help?.contains("方向键") == true, "旋转帮助提示方向键移动")
        tb.expectEqual(rotate.frame, PinControlPanelLayout.rect(for: .rotateRight) ?? .zero, "旋转按钮 frame")
    } else { tb.expect(false, "缺旋转按钮") }
    if let sel = pcItem(capsuleItems, id: "pin.control.toggleTextSelection") {
        tb.expectEqual(sel.label, "选字模式", "选字模式标签")
        tb.expectEqual(sel.value, "关", "选字模式关")
        tb.expectEqual(sel.action, .pin(.toggleTextSelection), "选字模式动作")
        tb.expect(sel.help?.contains("⌥") == true, "选字模式帮助说明 ⌥ 拖动")
    } else { tb.expect(false, "缺选字模式元素") }
    tb.expectEqual(pcItem(capsuleItems, id: "pin.control.close")?.label, "关闭贴图", "关闭贴图标签")
    tb.expectEqual(pcItem(capsuleItems, id: "pin.control.close")?.action, .pin(.close), "关闭贴图动作")
    // 默认不报折叠部件
    tb.expect(pcItem(capsuleItems, id: "pin.control.zoomSlider") == nil, "默认不报滑条元素")
    tb.expect(pcItem(capsuleItems, id: "pin.control.zoomPreset.0") == nil, "默认不报 50% 预设元素")
    tb.expect(pcItem(capsuleItems, id: "pin.control.pad.\(PinPadDirection.up.rawValue)") == nil, "默认不报方向盘元素")

    // 缩放弹层
    let zoomItems = AccessibilityItems.pinControlPanelItems(popover: .zoom, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(zoomItems.count, 11, "缩放弹层无障碍元素：7 胶囊 + 3 预设 + 滑条 = 11 项")
    if let preset0 = pcItem(zoomItems, id: "pin.control.zoomPreset.0") {
        tb.expectEqual(preset0.role, .button, "50% 按钮角色")
        tb.expectEqual(preset0.label, "缩放到 50%", "50% 按钮标签")
        tb.expectEqual(preset0.action, .pin(.zoom50), "50% 动作")
        tb.expectEqual(preset0.frame, PinControlPanelLayout.rect(for: .zoomPreset(0), popover: .zoom) ?? .zero, "50% 按钮 frame")
    } else { tb.expect(false, "缺 50% 按钮元素") }
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.1")?.label, "缩放到 100%", "100% 按钮标签")
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.1")?.action, .pin(.zoom100), "100% 动作")
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.1")?.value, "当前", "100% 当前档标记")
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.2")?.label, "缩放到 200%", "200% 按钮标签")
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.2")?.action, .pin(.zoom200), "200% 动作")
    tb.expectEqual(pcItem(zoomItems, id: "pin.control.zoomPreset.2")?.value, nil, "非当前档无当前标记")
    if let slider = pcItem(zoomItems, id: "pin.control.zoomSlider") {
        tb.expectEqual(slider.role, .slider, "缩放滑条角色 slider")
        tb.expectEqual(slider.label, "缩放比例", "滑条标签")
        tb.expectEqual(slider.value, "100%", "滑条当前值 100%")
        tb.expect(slider.help?.contains("50%–200%") == true, "滑条帮助说明范围")
        tb.expectEqual(slider.action, .pinZoomSlider, "滑条动作")
        tb.expectEqual(slider.frame, PinControlPanelLayout.rect(for: .zoomSlider, popover: .zoom) ?? .zero, "滑条 frame 在弹层内")
    } else { tb.expect(false, "缺滑条元素") }
    tb.expect(pcItem(zoomItems, id: "pin.control.pad.\(PinPadDirection.up.rawValue)") == nil, "缩放弹层不报方向盘")

    // 超过 200% 的滚轮缩放：读数如实显示、滑条元素值也显示实际值
    let zoomedItems = AccessibilityItems.pinControlPanelItems(popover: .zoom, percent: 3.0, textSelectionOn: true)
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomReadout")?.value, "300%", "滚轮 300% 读数如实")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomSlider")?.value, "300%", "滑条元素值显示实际 300%")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.zoomPreset.1")?.value, nil, "300% 不命中 100% 当前档")
    tb.expectEqual(pcItem(zoomedItems, id: "pin.control.toggleTextSelection")?.value, "开", "选字模式开")

    // 移动弹层（折叠的八向盘）
    let moveItems = AccessibilityItems.pinControlPanelItems(popover: .move, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(moveItems.count, 15, "移动弹层无障碍元素：7 胶囊 + 八向盘 8 = 15 项")
    for direction in PinPadDirection.allCases {
        let id = "pin.control.pad.\(direction.rawValue)"
        if let item = pcItem(moveItems, id: id) {
            tb.expectEqual(item.action, .pinMove(direction), "方向盘 \(direction) 动作")
            tb.expect(!item.label.isEmpty, "方向盘 \(direction) 标签非空")
            tb.expect(item.help?.contains("1 屏幕像素") == true, "方向盘 \(direction) 帮助说明 1 屏幕像素")
            tb.expectEqual(item.frame, PinControlPanelLayout.rect(for: .pad(direction), popover: .move) ?? .zero,
                           "方向盘 \(direction) frame")
        } else {
            tb.expect(false, "缺方向盘元素 \(direction)")
        }
    }
    tb.expectEqual(pcItem(moveItems, id: "pin.control.pad.\(PinPadDirection.up.rawValue)")?.label, "向上移动", "上移标签")
    tb.expectEqual(pcItem(moveItems, id: "pin.control.pad.\(PinPadDirection.upRight.rawValue)")?.label,
                   "向右上移动", "右上标签")
    tb.expectEqual(pcItem(moveItems, id: "pin.control.pad.\(PinPadDirection.downLeft.rawValue)")?.label,
                   "向左下移动", "左下标签")
    tb.expect(pcItem(moveItems, id: "pin.control.zoomSlider") == nil, "移动弹层不报滑条")
    tb.expect(pcItem(moveItems, id: "pin.control.zoomPreset.0") == nil, "移动弹层不报缩放预设")

    // 三种状态下：所有无障碍元素框都在窗口内、互不重叠、与布局命中一致
    let states: [(String, PinControlPopover, [AccessibilityItem])] = [
        ("默认", .none, capsuleItems), ("缩放弹层", .zoom, zoomItems), ("移动弹层", .move, moveItems)
    ]
    for (label, popover, items) in states {
        let bounds = CGRect(origin: .zero, size: PinControlPanelLayout.windowSize(for: popover))
        for item in items {
            tb.expect(bounds.contains(item.frame), "\(label)：元素 \(item.id) 在窗口内")
            guard let rect = PinControlPanelLayout.rect(for: PinControlPanelLayout.hitTest(CGPoint(x: item.frame.midX, y: item.frame.midY), popover: popover) ?? .grip, popover: popover) else {
                continue
            }
            tb.expectEqual(rect, item.frame, "\(label)：元素 \(item.id) 的 frame 与布局命中一致")
        }
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                let overlap = items[i].frame.intersection(items[j].frame)
                tb.expect(overlap.isNull || overlap.width <= 0.001 || overlap.height <= 0.001,
                          "\(label)：元素 \(items[i].id) 与 \(items[j].id) 不重叠")
            }
        }
    }

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.pinControlPanel(), "Pin Controls", "英文：面板组标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.zoomPreset(0)), "Zoom to 50%", "英文：50% 标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.zoomOut), "Zoom Out", "英文：缩小")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.zoomIn), "Zoom In", "英文：放大")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.pad(.upRight)), "Move Up-Right", "英文：右上标签")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.textSelection), "Live Text", "英文：选字模式")
    tb.expectEqual(AccessibilityLabels.pinControlLabel(.close), "Close Pin", "英文：关闭贴图")
    tb.expect(AccessibilityLabels.pinControlHelp(.textSelection)?.contains("⌥") == true, "英文：选字帮助提到 ⌥")
    tb.expect(AccessibilityLabels.pinControlHelp(.rotateRight)?.contains("right-click") == true, "英文：旋转帮助说明右键菜单")
    tb.expect(AccessibilityLabels.pinControlPanelHelp().contains("arrow keys") == true, "英文：面板帮助提到 arrow keys")
    let enItems = AccessibilityItems.pinControlPanelItems(popover: .zoom, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(pcItem(enItems, id: "pin.control.zoomPreset.0")?.label, "Zoom to 50%", "英文：50% 元素")
    tb.expectEqual(pcItem(enItems, id: "pin.control.toggleTextSelection")?.label, "Live Text", "英文：选字元素")
    let enMoveItems = AccessibilityItems.pinControlPanelItems(popover: .move, percent: 1.0, textSelectionOn: false)
    tb.expectEqual(pcItem(enMoveItems, id: "pin.control.pad.\(PinPadDirection.down.rawValue)")?.label, "Move Down",
                   "英文：下移元素")

    // ============================================================
    // MARK: 9) 新文案在 9 份 L10nCatalog 里都有译文
    // ============================================================

    let requiredKeys: [(String, String)] = [
        ("贴图控制面板", "Pin Controls"),
        ("选字", "Text"),
        ("缩放比例", "Zoom Level"),
        ("当前缩放", "Current Zoom"),
        ("缩小", "Zoom Out"),
        ("放大", "Zoom In"),
        ("缩小 10%", "Zoom Out 10%"),
        ("放大 10%", "Zoom In 10%"),
        ("选字模式", "Live Text"),
        ("关闭贴图", "Close Pin"),
        ("旋转 / 翻转", "Rotate / Flip"),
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
        ("显示边框", "Show Border"),
        ("隐藏边框", "Hide Border"),
        ("标注（空格）", "Annotate (Space)"),
        ("识别文字", "Recognize Text"),
        ("缩放（50%–200%）、旋转 / 翻转、选字模式；点击百分比打开缩放预设与滑条；方向键移动贴图（可斜向、按住连发）；按住拖动柄或按住 ⌥ 拖动可移动",
         "Zoom (50%–200%), rotate / flip, Live Text; click the percentage for presets and slider; arrow keys move the pin (diagonals, hold to repeat); drag the grip or hold ⌥ to move"),
        ("按住拖动移动贴图（选字模式下也可用）；单击打开八向移动盘；也可用方向键移动（可斜向、按住连发）",
         "Drag to move the pin (works in Live Text mode too); click for the 8-way move pad; arrow keys also move it (diagonals, hold to repeat)"),
        ("以窗口中心为锚缩小 10%（50%–200%）", "Zoom out 10% around the window center (50%–200%)"),
        ("以窗口中心为锚放大 10%（50%–200%）", "Zoom in 10% around the window center (50%–200%)"),
        ("当前缩放；点击打开 50% / 100% / 200% 预设与 50%–200% 滑条",
         "Current zoom; click to open 50% / 100% / 200% presets and the 50%–200% slider"),
        ("点击向右旋转 90°；右键或按住 ⌥ 点击选择向左旋转 / 水平翻转 / 垂直翻转；方向键移动贴图",
         "Click to rotate right 90°; right-click or ⌥-click for rotate left / flip horizontally / flip vertically; arrow keys move the pin")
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
