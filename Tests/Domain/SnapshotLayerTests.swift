import CoreGraphics
import Foundation
import QuartzCore

private let tb = TestBed("SnapshotLayerTests.swift")

// 遮罩底图图层（`SnapshotLayer`）离屏渲染单测：
// 注意 `CALayer.contents = CGImage` 是「不给 CA 复制整屏位图」的替代路径，所以最要紧的是**朝向**：
// 用「四角四色」测试图（左上红 / 右上绿 / 左下蓝 / 右下白）渲染进 CGBitmapContext，
// 逐像素核对没有上下颠倒（红蓝互换）、没有左右镜像（红绿互换），颜色与源图一致、位置不错位。
// 另外验 contentsScale = 2 时 2x 位图上仍是 1:1 原始像素、以及没图时不画。

/// 四角四色测试图：左上红 / 右上绿 / 左下蓝 / 右下白（每象限 w/2 × h/2）
private func slMakeQuadrantImage(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    let midX = width / 2
    let midY = height / 2
    func put(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        let i = (y * width + x) * 4
        bytes[i] = r
        bytes[i + 1] = g
        bytes[i + 2] = b
        bytes[i + 3] = 255
    }
    for y in 0..<height {
        for x in 0..<width {
            switch (x < midX, y < midY) {
            case (true, true): put(x, y, 255, 0, 0)        // 左上：红
            case (false, true): put(x, y, 0, 255, 0)       // 右上：绿
            case (true, false): put(x, y, 0, 0, 255)       // 左下：蓝
            case (false, false): put(x, y, 255, 255, 255)  // 右下：白
            }
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 纯色测试图（换图测试用）
private func slMakeSolidImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for i in stride(from: 0, to: width * height * 4, by: 4) {
        bytes[i] = r
        bytes[i + 1] = g
        bytes[i + 2] = b
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 渲染到一个 sRGB / premultipliedLast 位图 context，返回拷贝出来的像素（第 0 行 = 图像最上面一行）
/// - scale: 模拟 Retina 图层：`contentsScale = 2` 时 CA 给的 CTM 是 2 倍
/// - yDownContext: 模拟 y 轴向下（翻转）的图层 context
/// - space / alphaInfo: 模拟不同的图层 backing（CA 的 backing 是 sRGB + premultipliedFirst）
/// - offset: 模拟图层不在 backing 原点（CA 有平移时的 CTM）
private func slRender(pixelWidth: Int, pixelHeight: Int, scale: CGFloat = 1,
                      yDownContext: Bool = false,
                      space: CGColorSpace? = nil,
                      alphaInfo: CGImageAlphaInfo = .premultipliedLast,
                      offset: CGPoint = .zero,
                      _ body: (CGContext) -> Void) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
    let space = space ?? CGColorSpace(name: CGColorSpace.sRGB)!
    bytes.withUnsafeMutableBytes { buffer in
        guard let ctx = CGContext(
            data: buffer.baseAddress, width: pixelWidth, height: pixelHeight,
            bitsPerComponent: 8, bytesPerRow: pixelWidth * 4, space: space,
            bitmapInfo: alphaInfo.rawValue
        ) else { return }
        if scale != 1 { ctx.scaleBy(x: scale, y: scale) }
        if offset != .zero { ctx.translateBy(x: offset.x, y: offset.y) }
        if yDownContext {
            ctx.translateBy(x: 0, y: CGFloat(pixelHeight) / scale)
            ctx.scaleBy(x: 1, y: -1)
        }
        body(ctx)
    }
    return bytes
}

/// 把一张图包成快照（`ScreenSnapshot` 会把像素拷进自己的 mmap，图层持有它就够）
private func slSnapshot(_ image: CGImage) -> ScreenSnapshot {
    guard let snapshot = ScreenSnapshot(image: image) else {
        fatalError("ScreenSnapshot 初始化失败（测试图应该是 8 位 RGB）")
    }
    return snapshot
}

/// 渐变测试图：横向 R、纵向 G、对角线 B（含大量灰阶，方便验色彩空间转换），premultipliedLast
private func slMakeGradientImage(width: Int, height: Int,
                                 space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
                                 alphaInfo: CGImageAlphaInfo = .premultipliedLast) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 255) / max(width - 1, 1))
            bytes[i + 1] = UInt8((y * 255) / max(height - 1, 1))
            bytes[i + 2] = UInt8(((x + y) * 255) / max(width + height - 2, 1))
            bytes[i + 3] = 255
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 取位图里某个像素（`yTop` 从最上面一行数）
private func slPixel(_ bytes: [UInt8], pixelWidth: Int, _ x: Int, _ yTop: Int) -> (r: Int, g: Int, b: Int) {
    let i = (yTop * pixelWidth + x) * 4
    return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
}

/// 四角四色图的期望颜色：左上红 / 右上绿 / 左下蓝 / 右下白
private let slRed = (r: 255, g: 0, b: 0)
private let slGreen = (r: 0, g: 255, b: 0)
private let slBlue = (r: 0, g: 0, b: 255)
private let slWhite = (r: 255, g: 255, b: 255)

private func slSame(_ actual: (r: Int, g: Int, b: Int), _ expected: (r: Int, g: Int, b: Int)) -> Bool {
    actual.r == expected.r && actual.g == expected.g && actual.b == expected.b
}

private func slDescribe(_ c: (r: Int, g: Int, b: Int)) -> String {
    "(\(c.r),\(c.g),\(c.b))"
}

/// 核对渲染结果四角 + 四象限中心：没有上下颠倒 / 左右镜像，颜色也没被改
private func slExpectQuadrants(_ bytes: [UInt8], pixelWidth: Int, pixelHeight: Int,
                               _ label: String) {
    let cx = pixelWidth / 4
    let cx2 = pixelWidth / 2 + pixelWidth / 4
    let cy = pixelHeight / 4
    let cy2 = pixelHeight / 2 + pixelHeight / 4
    let probes: [(Int, Int, (r: Int, g: Int, b: Int), String)] = [
        (0, 0, slRed, "左上角是红的（上下没颠倒、左右没镜像）"),
        (pixelWidth - 1, 0, slGreen, "右上角是绿的"),
        (0, pixelHeight - 1, slBlue, "左下角是蓝的（上下没颠倒）"),
        (pixelWidth - 1, pixelHeight - 1, slWhite, "右下角是白的"),
        (cx, cy, slRed, "左上象限中心是红的"),
        (cx2, cy, slGreen, "右上象限中心是绿的"),
        (cx, cy2, slBlue, "左下象限中心是蓝的"),
        (cx2, cy2, slWhite, "右下象限中心是白的")
    ]
    for (x, y, expected, message) in probes {
        let actual = slPixel(bytes, pixelWidth: pixelWidth, x, y)
        tb.expect(slSame(actual, expected),
                  "\(label)：\(message) — 像素 (\(x),\(y)) 期望 \(slDescribe(expected))，实际 \(slDescribe(actual))")
    }
}

func runSnapshotLayerTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 1) 源图自检（下面所有断言都以这张四色图为基准）

    let side = 8
    let image = slMakeQuadrantImage(width: side, height: side)
    tb.expectEqual(image.width, side, "测试图宽 \(side)")
    tb.expectEqual(image.height, side, "测试图高 \(side)")

    let layer = SnapshotLayer()
    layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
    layer.position = CGPoint(x: CGFloat(side) / 2, y: CGFloat(side) / 2)
    layer.snapshot = slSnapshot(image)
    layer.setNeedsDisplay()
    layer.displayIfNeeded()

    // MARK: 2) y 轴向上的 context（macOS 非翻转图层的真实约定）→ 直接画就得是正的

    let upDrawn = slRender(pixelWidth: side, pixelHeight: side, yDownContext: false) { layer.draw(in: $0) }
    slExpectQuadrants(upDrawn, pixelWidth: side, pixelHeight: side, "draw(in:) y 轴向上")

    // MARK: 3) y 轴向下的 context（翻转图层 / UIKit 那种约定）→ 靠 CTM 判断翻回来，仍然是正的

    let downDrawn = slRender(pixelWidth: side, pixelHeight: side, yDownContext: true) { layer.draw(in: $0) }
    slExpectQuadrants(downDrawn, pixelWidth: side, pixelHeight: side, "draw(in:) y 轴向下（翻转 context）")

    // 两种 context 画出来的结果逐字节一致（朝向只由图层决定，不随 context 翻转）
    tb.expect(upDrawn == downDrawn, "y 轴向上 / 向下的 context 画出的位图逐字节一致（翻转已被抵消）")

    // MARK: 4) CALayer.render(in:) 离屏入口（CA 的标准渲染路径）同样方向正确

    let rendered = slRender(pixelWidth: side, pixelHeight: side) { layer.render(in: $0) }
    slExpectQuadrants(rendered, pixelWidth: side, pixelHeight: side, "render(in:) 离屏渲染")

    // MARK: 5) contentsScale = 2：2x 位图上按原始像素 1:1 画，不放大也不发虚

    let retinaLayer = SnapshotLayer()
    retinaLayer.contentsScale = 2
    retinaLayer.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)      // 8×8 点
    retinaLayer.position = CGPoint(x: 4, y: 4)
    retinaLayer.snapshot = slSnapshot(slMakeQuadrantImage(width: 16, height: 16))  // 16×16 像素 = 8 点 @2x
    retinaLayer.setNeedsDisplay()
    retinaLayer.displayIfNeeded()
    tb.expectEqual(retinaLayer.contentsScale, 2, "contentsScale 生效（2x 屏）")

    let retina = slRender(pixelWidth: 16, pixelHeight: 16, scale: 2) { retinaLayer.draw(in: $0) }
    slExpectQuadrants(retina, pixelWidth: 16, pixelHeight: 16, "contentsScale=2 的 2x 位图")
    // 2x 位图上每个源像素正好落一个像素（不是 2x2 糊块）：象限中心相邻像素颜色仍各不相同
    tb.expect(slSame(slPixel(retina, pixelWidth: 16, 7, 0), slRed), "2x 底图：x=7 仍在左半（红）")
    tb.expect(slSame(slPixel(retina, pixelWidth: 16, 8, 0), slGreen), "2x 底图：x=8 已进右半（绿）")
    tb.expect(slSame(slPixel(retina, pixelWidth: 16, 0, 7), slRed), "2x 底图：y=7 仍在上半（红）")
    tb.expect(slSame(slPixel(retina, pixelWidth: 16, 0, 8), slBlue), "2x 底图：y=8 已进下半（蓝）")

    // MARK: 6) 底图铺满图层 bounds（等价于原来的 contentsGravity = .resize）

    let scaledLayer = SnapshotLayer()
    scaledLayer.bounds = CGRect(x: 0, y: 0, width: 16, height: 8)   // 比源图（8×8）宽一倍
    scaledLayer.position = CGPoint(x: 8, y: 4)
    scaledLayer.snapshot = slSnapshot(image)
    scaledLayer.setNeedsDisplay()
    scaledLayer.displayIfNeeded()
    let stretched = slRender(pixelWidth: 16, pixelHeight: 8) { scaledLayer.draw(in: $0) }
    slExpectQuadrants(stretched, pixelWidth: 16, pixelHeight: 8, "底图铺满图层 bounds")
    tb.expect(slSame(slPixel(stretched, pixelWidth: 16, 15, 0), slGreen), "铺满：右上角仍是绿（横向拉伸到边）")
    tb.expect(slSame(slPixel(stretched, pixelWidth: 16, 8, 0), slGreen), "铺满：横向中心线右侧已是绿")
    tb.expect(slSame(slPixel(stretched, pixelWidth: 16, 7, 0), slRed), "铺满：横向中心线左侧仍是红")

    // MARK: 7) 换图 / 清图：draw 每次都读当前 snapshotImage（不缓存旧图）

    layer.snapshot = nil
    let empty = slRender(pixelWidth: side, pixelHeight: side) { layer.draw(in: $0) }
    tb.expect(empty == [UInt8](repeating: 0, count: side * side * 4), "snapshot = nil 时什么也不画（全透明）")

    layer.snapshot = slSnapshot(slMakeSolidImage(width: side, height: side, r: 0, g: 255, b: 0))
    let replaced = slRender(pixelWidth: side, pixelHeight: side) { layer.draw(in: $0) }
    tb.expect(replaced != upDrawn, "换图后渲染结果跟着变（不是缓存的旧底图）")
    tb.expect(slSame(slPixel(replaced, pixelWidth: side, 0, 0), slGreen), "换图后左上角变成新图的颜色（绿）")
    tb.expect(slSame(slPixel(replaced, pixelWidth: side, side - 1, side - 1), slGreen), "换图后右下角也是新图的颜色（绿）")

    layer.snapshot = slSnapshot(image)
    let restored = slRender(pixelWidth: side, pixelHeight: side) { layer.draw(in: $0) }
    tb.expect(restored == upDrawn, "设回原图后渲染结果与首次一致")

    // MARK: 8) 直写 backing（`writePixels`）必须与 CG 自己画的结果逐字节一致

    let gw = 24, gh = 16
    let rect = CGRect(x: 0, y: 0, width: CGFloat(gw), height: CGFloat(gh))

    /// 用 CG 自己画一遍（标准答案：同一个 context 配置、同一张图、同一个 rect）
    func cgTruth(_ image: CGImage, scale: CGFloat, space: CGColorSpace?,
                 alphaInfo: CGImageAlphaInfo, yDown: Bool) -> [UInt8] {
        slRender(pixelWidth: gw, pixelHeight: gh, scale: scale, yDownContext: yDown,
                 space: space, alphaInfo: alphaInfo) { ctx in
            ctx.interpolationQuality = .none
            ctx.draw(image, in: rect)
        }
    }
    func layerDraw(_ image: CGImage, scale: CGFloat, space: CGColorSpace?,
                   alphaInfo: CGImageAlphaInfo, yDown: Bool) -> [UInt8] {
        let sl = SnapshotLayer()
        sl.bounds = rect
        sl.snapshot = slSnapshot(image)
        return slRender(pixelWidth: gw, pixelHeight: gh, scale: scale, yDownContext: yDown,
                        space: space, alphaInfo: alphaInfo) { sl.draw(in: $0) }
    }

    // 8a) 同格式同色彩空间 → 逐行 memcpy
    let srgbImage = slMakeGradientImage(width: gw, height: gh)
    let directCopy = layerDraw(srgbImage, scale: 1, space: nil, alphaInfo: .premultipliedLast, yDown: false)
    tb.expect(directCopy == cgTruth(srgbImage, scale: 1, space: nil, alphaInfo: .premultipliedLast, yDown: false),
              "直写（memcpy）与 CG 自己画的位图逐字节一致")

    // 8b) 只差色彩空间（抓屏是显示器 ICC / P3，图层 backing 是 sRGB）→ vImage 转换
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let p3Image = slMakeGradientImage(width: gw, height: gh, space: p3)
    let converted = layerDraw(p3Image, scale: 1, space: nil, alphaInfo: .premultipliedLast, yDown: false)
    tb.expect(converted == cgTruth(p3Image, scale: 1, space: nil, alphaInfo: .premultipliedLast, yDown: false),
              "色彩空间不同（P3 → sRGB）时 vImage 转换与 CG 的转换结果逐字节一致")
    tb.expect(converted != directCopy, "P3 → sRGB 真的做了转换（不是原样拷）")

    // 8c) CA 图层 backing 的真实形态：2x 位图 + premultipliedFirst（BGRA）+ 平移为 0
    let caImage = slMakeGradientImage(width: gw, height: gh, space: p3, alphaInfo: .premultipliedFirst)
    let caDrawn = layerDraw(caImage, scale: 2, space: nil, alphaInfo: .premultipliedFirst, yDown: false)
    tb.expect(caDrawn == cgTruth(caImage, scale: 2, space: nil, alphaInfo: .premultipliedFirst, yDown: false),
              "2x backing + premultipliedFirst + P3 → sRGB：直写结果与 CG 逐字节一致")

    // 8d) y 轴向下的 context（翻转图层）叠加色彩转换，朝向仍然正确
    let flippedDrawn = layerDraw(p3Image, scale: 1, space: nil, alphaInfo: .premultipliedLast, yDown: true)
    tb.expect(flippedDrawn == converted, "y 轴向下 + 色彩转换：结果与 y 轴向上逐字节一致（朝向已翻回来）")

    // MARK: 9) 不该直写的情况一律回退 CG，输出仍与 CG 完全一致

    // 9a) 图层相对 backing 有平移（CA 只重画局部时的常见情形）
    let offsetLayer = SnapshotLayer()
    offsetLayer.bounds = rect
    offsetLayer.snapshot = slSnapshot(p3Image)
    let offsetDrawn = slRender(pixelWidth: gw, pixelHeight: gh, offset: CGPoint(x: 4, y: 3)) {
        offsetLayer.draw(in: $0)
    }
    let offsetTruth = slRender(pixelWidth: gw, pixelHeight: gh, offset: CGPoint(x: 4, y: 3)) { ctx in
        ctx.interpolationQuality = .none
        ctx.draw(p3Image, in: rect)
    }
    tb.expect(offsetDrawn == offsetTruth, "有平移时回退 CG，结果一致")

    // 9b) backing 格式不一致（图 premultipliedLast、backing premultipliedFirst）→ 回退 CG 转换
    let fmtDrawn = layerDraw(srgbImage, scale: 1, space: nil, alphaInfo: .premultipliedFirst, yDown: false)
    tb.expect(fmtDrawn == cgTruth(srgbImage, scale: 1, space: nil, alphaInfo: .premultipliedFirst, yDown: false),
              "bitmapInfo 不一致时回退 CG，结果一致")

    // MARK: 10) 生命周期：画完立即放掉快照（mmap 随之 munmap）不崩、不留旧像素

    let aliveLayer = SnapshotLayer()
    aliveLayer.bounds = rect
    aliveLayer.snapshot = slSnapshot(p3Image)
    let beforeRelease = slRender(pixelWidth: gw, pixelHeight: gh) { aliveLayer.draw(in: $0) }
    tb.expect(beforeRelease == converted, "临时快照的渲染结果与常驻快照一致")
    aliveLayer.snapshot = nil            // 快照 → mmap 随 CGImage 一起释放
    let afterRelease = slRender(pixelWidth: gw, pixelHeight: gh) { aliveLayer.draw(in: $0) }
    tb.expect(afterRelease == [UInt8](repeating: 0, count: gw * gh * 4),
              "快照释放后再画不会读已 munmap 的内存（什么也不画）")

    if tb.failures == 0 {
        print("✅ SnapshotLayer \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SnapshotLayer \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
