import Cocoa

// 整图变换（顺时针旋转 90° / 水平翻转 / 垂直翻转）单测：群结构（旋转 4 次回原）+ 像素级验证 + 角标布局
private var tfFailures = 0
private var tfChecks = 0

private func tfExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    tfChecks += 1
    if !condition {
        tfFailures += 1
        print("  ✗ OutputTransformTests.swift:\(line)  \(message)")
    }
}

private func tfExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    tfExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 造一张「每个像素颜色都不同」的小图（R = x，G = y，保证旋转 / 翻转后能逐像素认出来）
private func tfMakePatternImage(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    for y in 0..<height {
        for x in 0..<width {
            // CGContext 坐标 y 向上：第 (height-1-y) 行才是图像第 y 行（左上原点）
            ctx.setFillColor(CGColor(red: CGFloat(x + 1) / 255.0,
                                     green: CGFloat(y + 1) / 255.0,
                                     blue: 0.5,
                                     alpha: 1))
            ctx.fill(CGRect(x: x, y: height - 1 - y, width: 1, height: 1))
        }
    }
    return ctx.makeImage()!
}

/// 取图像某像素的 (R, G)
private func tfPixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int)? {
    guard let buffer = PixelBuffer(cgImage: image) else { return nil }
    let offset = buffer.byteOffset(x: x, y: y)
    guard offset + 1 < buffer.pixels.count else { return nil }
    return (Int(buffer.pixels[offset]), Int(buffer.pixels[offset + 1]))
}

func runOutputTransformTests() -> Int {
    tfFailures = 0
    tfChecks = 0

    // MARK: 1) 默认值 / 无变换

    let identity = OutputTransform.identity
    tfExpect(identity.isIdentity, "默认无变换")
    tfExpect(!identity.swapsDimensions, "无变换不换宽高")
    tfExpect(identity.badgeText == nil, "无变换不显示角标")
    tfExpectEqual(OutputTransform(quarterTurns: 4), OutputTransform.identity, "4 次旋转 = 无变换（构造时归一化）")
    tfExpectEqual(OutputTransform(quarterTurns: -1), OutputTransform(quarterTurns: 3), "负角度也归一化到 0...3")

    // 无变换时原样返回同一个对象（不重编码，保证默认行为逐字节一致）
    let pattern = tfMakePatternImage(width: 3, height: 2)
    if let same = identity.apply(to: pattern) {
        tfExpect(same === pattern, "无变换导出原样返回同一张图（不重编码）")
    } else {
        tfExpect(false, "无变换不应返回 nil")
    }

    // MARK: 2) 群结构：旋转 4 次回原、翻转 2 次回原、水平 + 垂直 = 旋转 180°

    var rotate = OutputTransform.identity
    for step in 1...4 {
        rotate.rotateClockwise()
        tfExpectEqual(rotate.quarterTurns, step % 4, "旋转 \(step) 次 → quarterTurns = \(step % 4)")
        tfExpectEqual(rotate.swapsDimensions, step % 2 == 1, "旋转 \(step) 次后是否换宽高")
    }
    tfExpectEqual(rotate, .identity, "连点 4 次旋转回到原样")

    var flipH = OutputTransform.identity
    flipH.flipHorizontally()
    tfExpect(!flipH.isIdentity, "水平翻转不是恒等")
    tfExpectEqual(flipH.quarterTurns, 0, "水平翻转不动旋转次数")
    flipH.flipHorizontally()
    tfExpectEqual(flipH, .identity, "水平翻转 2 次回到原样")

    var flipV = OutputTransform.identity
    flipV.flipVertically()
    flipV.flipVertically()
    tfExpectEqual(flipV, .identity, "垂直翻转 2 次回到原样")

    var both = OutputTransform.identity
    both.flipHorizontally()
    both.flipVertically()
    var halfTurn = OutputTransform.identity
    halfTurn.rotateClockwise()
    halfTurn.rotateClockwise()
    tfExpectEqual(both, halfTurn, "水平翻转 + 垂直翻转 = 旋转 180°")

    // 先旋转再翻转：翻转会把旋转量取反（D4 关系），状态始终只有 8 个
    var mixed = OutputTransform.identity
    mixed.rotateClockwise()
    mixed.flipHorizontally()
    tfExpectEqual(mixed.quarterTurns, 3, "旋转 90° 后水平翻转 → 旋转量取反成 270°")
    tfExpect(mixed.flippedHorizontally, "并记住处于翻转态")
    var states: Set<OutputTransform> = []
    for k in 0..<4 {
        for f in [false, true] {
            states.insert(OutputTransform(quarterTurns: k, flippedHorizontally: f))
        }
    }
    tfExpectEqual(states.count, 8, "一共 8 个状态（D4）")

    // MARK: 3) 尺寸换算

    tfExpectEqual(identity.transformedSize(CGSize(width: 120, height: 80)), CGSize(width: 120, height: 80),
                  "无变换尺寸不变")
    tfExpectEqual(OutputTransform(quarterTurns: 1).transformedSize(CGSize(width: 120, height: 80)),
                  CGSize(width: 80, height: 120), "旋转 90° 宽高互换")
    tfExpectEqual(OutputTransform(quarterTurns: 2).transformedSize(CGSize(width: 120, height: 80)),
                  CGSize(width: 120, height: 80), "旋转 180° 尺寸不变")
    tfExpectEqual(OutputTransform(flippedHorizontally: true).transformedSize(CGSize(width: 120, height: 80)),
                  CGSize(width: 120, height: 80), "翻转不改尺寸")

    // MARK: 4) 像素级：旋转 90°（3×2 → 2×3）

    // 源图像（左上原点）：行 0 = (A B C)、行 1 = (D E F)
    let source3x2 = tfMakePatternImage(width: 3, height: 2)
    let rotated = OutputTransform(quarterTurns: 1).apply(to: source3x2)
    tfExpect(rotated != nil, "旋转 90° 能出图")
    if let rotated {
        tfExpectEqual(rotated.width, 2, "旋转 90° 后宽 = 源高 2")
        tfExpectEqual(rotated.height, 3, "旋转 90° 后高 = 源宽 3")
        // 顺时针 90°：源 (x, y) → 目标 (h-1-y, x)
        // 源左上 A(0,0) → 目标 (1,0) 右上；源右上 C(2,0) → 目标 (1,2) 右下
        for y in 0..<2 {
            for x in 0..<3 {
                guard let src = tfPixel(source3x2, x: x, y: y),
                      let dst = tfPixel(rotated, x: 2 - 1 - y, y: x) else {
                    tfExpect(false, "像素读取失败 (\(x), \(y))")
                    continue
                }
                tfExpectEqual(dst.r, src.r, "旋转 90°：源 (\(x),\(y)) 的 R 落到目标 (\(1 - y),\(x))")
                tfExpectEqual(dst.g, src.g, "旋转 90°：源 (\(x),\(y)) 的 G 落到目标 (\(1 - y),\(x))")
            }
        }
    }

    // 旋转 180°：源 (x, y) → 目标 (w-1-x, h-1-y)，尺寸不变
    let turned = OutputTransform(quarterTurns: 2).apply(to: source3x2)
    if let turned {
        tfExpectEqual(turned.width, 3, "旋转 180° 宽不变")
        tfExpectEqual(turned.height, 2, "旋转 180° 高不变")
        if let src = tfPixel(source3x2, x: 0, y: 0), let dst = tfPixel(turned, x: 2, y: 1) {
            tfExpectEqual(dst.r, src.r, "旋转 180°：左上像素到右下")
            tfExpectEqual(dst.g, src.g, "旋转 180°：左上像素到右下（G）")
        } else {
            tfExpect(false, "旋转 180° 像素读取失败")
        }
    } else {
        tfExpect(false, "旋转 180° 能出图")
    }

    // 旋转 270°（= 逆时针 90°）：源 (x, y) → 目标 (y, w-1-x)
    let counterClockwise = OutputTransform(quarterTurns: 3).apply(to: source3x2)
    if let counterClockwise {
        tfExpectEqual(counterClockwise.width, 2, "旋转 270° 后宽 = 2")
        tfExpectEqual(counterClockwise.height, 3, "旋转 270° 后高 = 3")
        if let src = tfPixel(source3x2, x: 0, y: 0), let dst = tfPixel(counterClockwise, x: 0, y: 2) {
            tfExpectEqual(dst.r, src.r, "旋转 270°：左上像素到左下")
        } else {
            tfExpect(false, "旋转 270° 像素读取失败")
        }
    } else {
        tfExpect(false, "旋转 270° 能出图")
    }

    // MARK: 5) 像素级：水平翻转 / 垂直翻转

    let mirrored = OutputTransform(flippedHorizontally: true).apply(to: source3x2)
    if let mirrored {
        tfExpectEqual(mirrored.width, 3, "水平翻转宽不变")
        tfExpectEqual(mirrored.height, 2, "水平翻转高不变")
        for y in 0..<2 {
            for x in 0..<3 {
                guard let src = tfPixel(source3x2, x: x, y: y),
                      let dst = tfPixel(mirrored, x: 2 - x, y: y) else {
                    tfExpect(false, "像素读取失败 (\(x), \(y))")
                    continue
                }
                tfExpectEqual(dst.r, src.r, "水平翻转：源 (\(x),\(y)) 落到目标 (\(2-x),\(y))")
            }
        }
    } else {
        tfExpect(false, "水平翻转能出图")
    }

    var verticalTransform = OutputTransform.identity
    verticalTransform.flipVertically()
    let upsideDown = verticalTransform.apply(to: source3x2)
    if let upsideDown {
        tfExpectEqual(upsideDown.width, 3, "垂直翻转宽不变")
        for y in 0..<2 {
            for x in 0..<3 {
                guard let src = tfPixel(source3x2, x: x, y: y),
                      let dst = tfPixel(upsideDown, x: x, y: 1 - y) else {
                    tfExpect(false, "像素读取失败 (\(x), \(y))")
                    continue
                }
                tfExpectEqual(dst.g, src.g, "垂直翻转：源 (\(x),\(y)) 落到目标 (\(x),\(1-y))")
            }
        }
    } else {
        tfExpect(false, "垂直翻转能出图")
    }

    // MARK: 6) 变换点换算与真实像素搬运一致

    let transform = OutputTransform(quarterTurns: 1, flippedHorizontally: true)
    for y in 0..<2 {
        for x in 0..<3 {
            let point = transform.transformedPoint(x, y, imageWidth: 3, imageHeight: 2)
            guard let src = tfPixel(source3x2, x: x, y: y),
                  let dst = transform.apply(to: source3x2).flatMap({ tfPixel($0, x: point.x, y: point.y) }) else {
                tfExpect(false, "变换后像素读取失败 (\(x), \(y))")
                continue
            }
            tfExpectEqual(dst.r, src.r, "transformedPoint 与像素搬运一致 (\(x),\(y)) → (\(point.x),\(point.y))")
        }
    }

    // MARK: 7) 状态角标文案

    tfExpectEqual(OutputTransform(quarterTurns: 1).badgeText, L10n.t("旋转 90°", "Rotated 90°"), "旋转 90° 角标")
    tfExpectEqual(OutputTransform(quarterTurns: 3).badgeText, L10n.t("旋转 270°", "Rotated 270°"), "旋转 270° 角标")
    tfExpectEqual(OutputTransform(flippedHorizontally: true).badgeText,
                  L10n.t("水平翻转", "Flipped horizontally"), "水平翻转角标")
    tfExpectEqual(OutputTransform(quarterTurns: 2, flippedHorizontally: true).badgeText,
                  L10n.t("垂直翻转", "Flipped vertically"), "旋转 180° + 水平翻转 = 垂直翻转角标")
    tfExpectEqual(OutputTransform(quarterTurns: 1, flippedHorizontally: true).badgeText,
                  L10n.t("水平翻转 + 旋转 90°", "Flipped horizontally + rotated 90°"), "组合态角标")

    // MARK: 8) 变换角标布局（贴选区左上角内侧，夹在视图内）

    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let selection = CGRect(x: 300, y: 300, width: 200, height: 150)
    let textSize = CGSize(width: 80, height: 14)
    let frame = SelectionOverlayLayout.transformBadgeFrame(textSize: textSize, selection: selection, bounds: bounds)
    tfExpectEqual(frame.width, 80 + SelectionOverlayLayout.badgePaddingH * 2, "角标宽 = 文本宽 + 内边距")
    tfExpectEqual(frame.height, SelectionOverlayLayout.badgeHeight, "角标高固定")
    tfExpectEqual(frame.minX, selection.minX + SelectionOverlayLayout.badgeGap, "贴在选区左边内侧")
    tfExpectEqual(frame.maxY, selection.maxY - SelectionOverlayLayout.badgeGap, "贴在选区上边内侧")
    tfExpect(selection.contains(CGPoint(x: frame.midX, y: frame.midY)), "角标落在选区内")

    let nearTopLeft = SelectionOverlayLayout.transformBadgeFrame(
        textSize: textSize, selection: CGRect(x: 2, y: 790, width: 100, height: 100), bounds: bounds
    )
    tfExpect(bounds.contains(nearTopLeft), "贴视图边缘时角标不越界")

    if tfFailures == 0 {
        print("✅ 整图变换（旋转/翻转）\(tfChecks) 项断言全部通过")
    } else {
        print("❌ 整图变换（旋转/翻转）\(tfFailures)/\(tfChecks) 项断言失败")
    }
    return tfFailures
}
