import Cocoa

// 状态栏 logo 图标单测：尺寸 18×18、template（自适应灰色版）、实际有绘制内容（取景角 + 中央圆点）
private var iconFailures = 0
private var iconChecks = 0

private func iExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    iconChecks += 1
    if !condition {
        iconFailures += 1
        print("  ✗ StatusBarIconTests.swift:\(line)  \(message)")
    }
}

func runStatusBarIconTests() -> Int {
    iconFailures = 0
    iconChecks = 0

    let image = StatusBarIcon.image
    iExpect(image.size.width == 18 && image.size.height == 18, "状态栏图标尺寸 18×18 pt")
    iExpect(image.isTemplate, "状态栏图标是 template（单色/灰色版，随菜单栏深浅色着色）")

    // 画到 2x 位图验证实际有内容：中央圆点 + 四角取景角有像素，整体不是糊成一片
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
        iExpect(false, "创建测试位图失败")
        return iconFailures
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: 36, height: 36))
    NSGraphicsContext.restoreGraphicsState()

    var opaqueCount = 0
    for y in 0..<36 {
        for x in 0..<36 where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
            opaqueCount += 1
        }
    }
    iExpect(opaqueCount > 40, "图标有绘制内容（不透明像素 \(opaqueCount) 个）")
    iExpect(opaqueCount < 36 * 36 / 2, "图标镂空为主、不是一整块（不透明像素 \(opaqueCount) 个）")

    // 中央圆点：位图中心 2×2 区域应有像素
    let centerAlpha = (rep.colorAt(x: 18, y: 18)?.alphaComponent ?? 0)
        + (rep.colorAt(x: 17, y: 17)?.alphaComponent ?? 0)
    iExpect(centerAlpha > 0.2, "中央圆点有像素（alpha 和 \(centerAlpha)）")
    // 取景角中间空白：中心与角之间的 (9, 9) 附近应基本透明（留白让图标不糊）
    let gapAlpha = (rep.colorAt(x: 10, y: 26)?.alphaComponent ?? 0) + (rep.colorAt(x: 25, y: 10)?.alphaComponent ?? 0)
    iExpect(gapAlpha < 0.2, "取景角与圆点之间是留白（alpha 和 \(gapAlpha)）")

    // 尺寸可变：按 22pt 生成也应是 22×22 且仍为 template
    let large = StatusBarIcon.makeImage(size: NSSize(width: 22, height: 22))
    iExpect(large.size.width == 22 && large.size.height == 22, "makeImage(size:) 遵循传入尺寸")
    iExpect(large.isTemplate, "makeImage(size:) 仍为 template")

    if iconFailures == 0 {
        print("✅ StatusBarIcon \(iconChecks) 项断言全部通过")
    } else {
        print("❌ StatusBarIcon \(iconFailures)/\(iconChecks) 项断言失败")
    }
    return iconFailures
}
