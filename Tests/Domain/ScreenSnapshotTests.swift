import CoreGraphics
import Foundation

private let tb = TestBed("ScreenSnapshotTests.swift")

// 低内存冻结快照（ScreenSnapshot）单测：
// 预览图降采样上限 / 分块 PNG 压缩计数 / 跨块像素取色 / 按矩形裁剪（跨块与单块）方向与像素一致 / 越界裁剪。

/// 每个像素颜色随坐标变化的确定性图（方便验证裁剪方向 / 像素颜色没有错位）
private func snMakePatternImage(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 3 + 17) % 256)
            bytes[i + 1] = UInt8((y * 5 + 29) % 256)
            bytes[i + 2] = UInt8(((x + y) * 7 + 11) % 256)
            bytes[i + 3] = 255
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

func runScreenSnapshotTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 700×540 跨 2×2 个 512 分块（第二块宽 188、高 28），能覆盖跨块 / 单块裁剪
    let width = 700
    let height = 540
    let original = snMakePatternImage(width: width, height: height)
    guard let snapshot = ScreenSnapshot(image: original, maxPreviewLongSide: 1920, tileSize: 512) else {
        tb.expect(false, "能从有效截图生成快照")
        print("❌ ScreenSnapshot \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }

    // MARK: 1) 元数据与压缩分块

    tb.expectEqual(snapshot.pixelWidth, width, "快照像素宽 = 原图宽")
    tb.expectEqual(snapshot.pixelHeight, height, "快照像素高 = 原图高")
    tb.expectEqual(snapshot.pixelSize, CGSize(width: width, height: height), "pixelSize 与原图一致")
    tb.expectEqual(snapshot.tileCount, 4, "700×540 按 512 分块 = 2×2 = 4 块")
    tb.expect(snapshot.compressedByteCount > 0, "分块已压缩并存储")
    tb.expectEqual(snapshot.previewImage.width, width, "不超上限时预览不放大（宽 700）")
    tb.expectEqual(snapshot.previewImage.height, height, "不超上限时预览不放大（高 540）")

    // 预览最长边上限：保持宽高比、不放大
    if let downscaled = ScreenSnapshot(image: original, maxPreviewLongSide: 350, tileSize: 512) {
        tb.expectEqual(downscaled.previewImage.width, 350, "预览宽 = 最长边上限 350")
        tb.expectEqual(downscaled.previewImage.height, 270, "预览高按比例缩为 270")
    } else {
        tb.expect(false, "带预览上限也能生成快照")
    }

    // MARK: 2) 像素取色（跨块 / 边界像素与原图逐像素一致）

    let samplePoints: [(Int, Int)] = [
        (0, 0), (511, 0), (512, 0), (699, 0),
        (0, 511), (511, 511), (512, 511), (699, 511),
        (0, 512), (511, 512), (512, 512), (699, 539)
    ]
    for (x, y) in samplePoints {
        let expected = ColorMagnifier.sample(from: original, pixel: (x, y))
        let actual = snapshot.sample(atPixel: (x, y))
        tb.expect(expected != nil && actual == expected,
                 "像素 (\(x),\(y)) 取色与原图一致（期望 \(String(describing: expected))，实际 \(String(describing: actual))）")
    }
    // 同一像素重复取色命中采样缓存，换像素仍正确
    let cachedFirst = snapshot.sample(atPixel: (5, 7))
    let cachedSecond = snapshot.sample(atPixel: (5, 7))
    tb.expect(cachedFirst != nil && cachedFirst == cachedSecond, "同一像素重复取色一致（命中采样缓存）")
    tb.expect(cachedFirst == ColorMagnifier.sample(from: original, pixel: (5, 7)), "采样缓存值与源图像素一致")
    tb.expect(snapshot.sample(atPixel: (6, 7)) == ColorMagnifier.sample(from: original, pixel: (6, 7)),
              "换一个像素重新取样正确")
    tb.expect(snapshot.sample(atPixel: (-1, 0)) == nil, "越界负坐标 → nil")
    tb.expect(snapshot.sample(atPixel: (width, 0)) == nil, "越界 x → nil")
    tb.expect(snapshot.sample(atPixel: (0, height)) == nil, "越界 y → nil")

    // MARK: 3) 按矩形裁剪：跨块（左上原点坐标不翻转、不错位）

    if let cross = snapshot.croppedImage(pixelRect: CGRect(x: 480, y: 460, width: 80, height: 80)) {
        tb.expectEqual(cross.width, 80, "跨块裁剪宽 80")
        tb.expectEqual(cross.height, 80, "跨块裁剪高 80")
        let checks: [(Int, Int, Int, Int)] = [
            (0, 0, 480, 460),      // 左上
            (31, 51, 511, 511),    // 第一块右下
            (32, 52, 512, 512),    // 第二块左上
            (79, 79, 559, 539),    // 右下
            (0, 79, 480, 539),     // 左下
            (79, 0, 559, 460)      // 右上
        ]
        for (cx, cy, ox, oy) in checks {
            let expected = ColorMagnifier.sample(from: original, pixel: (ox, oy))
            let actual = ColorMagnifier.sample(from: cross, pixel: (cx, cy))
            tb.expect(expected != nil && actual == expected,
                     "跨块裁剪内 (\(cx),\(cy)) 对应原图 (\(ox),\(oy))（期望 \(String(describing: expected))，实际 \(String(describing: actual))）")
        }
    } else {
        tb.expect(false, "跨块裁剪应成功")
    }

    // 单块内裁剪（最快路径）
    if let single = snapshot.croppedImage(pixelRect: CGRect(x: 10, y: 20, width: 30, height: 40)) {
        tb.expectEqual(single.width, 30, "单块裁剪宽 30")
        tb.expectEqual(single.height, 40, "单块裁剪高 40")
        for (cx, cy, ox, oy) in [(0, 0, 10, 20), (29, 39, 39, 59), (0, 39, 10, 59)] {
            let expected = ColorMagnifier.sample(from: original, pixel: (ox, oy))
            let actual = ColorMagnifier.sample(from: single, pixel: (cx, cy))
            tb.expect(expected != nil && actual == expected, "单块裁剪内 (\(cx),\(cy)) 与原图一致")
        }
    } else {
        tb.expect(false, "单块裁剪应成功")
    }

    // 越界裁剪：自动夹到图像内；完全越界 → nil
    if let clipped = snapshot.croppedImage(pixelRect: CGRect(x: 690, y: 530, width: 100, height: 100)) {
        tb.expectEqual(clipped.width, 10, "右下越界裁剪夹到宽 10")
        tb.expectEqual(clipped.height, 10, "右下越界裁剪夹到高 10")
        let expected = ColorMagnifier.sample(from: original, pixel: (699, 539))
        snExpectClamped(clipped, expected: expected)
    } else {
        tb.expect(false, "部分越界裁剪应夹取成功")
    }
    tb.expect(snapshot.croppedImage(pixelRect: CGRect(x: 800, y: 600, width: 20, height: 20)) == nil,
             "完全越界裁剪 → nil")
    tb.expect(snapshot.croppedImage(pixelRect: .zero) == nil, "零尺寸裁剪 → nil")

    // 放大镜 11×11 取样窗口跨块也能取到
    if let zoom = snapshot.croppedImage(pixelRect: CGRect(x: 507, y: 507, width: 11, height: 11)) {
        tb.expectEqual(zoom.width, 11, "放大镜取样窗宽 11")
        tb.expectEqual(zoom.height, 11, "放大镜取样窗高 11")
        let expected = ColorMagnifier.sample(from: original, pixel: (512, 512))
        let actual = ColorMagnifier.sample(from: zoom, pixel: (5, 5))
        tb.expect(expected != nil && actual == expected, "放大镜取样窗中心像素与原图一致")
    } else {
        tb.expect(false, "放大镜跨块取样窗应成功")
    }

    // MARK: 4) 热路径异步版：预览同步可用，分块后台编码；就绪前后取样 / 裁剪一致

    if let deferred = ScreenSnapshot.makeWithBackgroundTiles(image: original, maxPreviewLongSide: 1920, tileSize: 512) {
        tb.expectEqual(deferred.previewImage.width, width, "异步快照预览同步就绪（宽 700）")
        tb.expectEqual(deferred.previewImage.height, height, "异步快照预览同步就绪（高 540）")
        tb.expectEqual(deferred.pixelSize, CGSize(width: width, height: height), "异步快照像素尺寸与原图一致")

        // 就绪前走原图兜底，就绪后走分块解码：两条路径像素都必须与原图一致
        for (x, y) in samplePoints {
            let expected = ColorMagnifier.sample(from: original, pixel: (x, y))
            tb.expect(expected != nil && deferred.sample(atPixel: (x, y)) == expected,
                      "异步快照像素 (\(x),\(y)) 与原图一致")
        }
        if let preCrop = deferred.croppedImage(pixelRect: CGRect(x: 480, y: 460, width: 80, height: 80)) {
            tb.expectEqual(preCrop.width, 80, "异步快照跨块裁剪宽 80（就绪前兜底）")
            let expected = ColorMagnifier.sample(from: original, pixel: (531, 460))
            let actual = ColorMagnifier.sample(from: preCrop, pixel: (51, 0))
            tb.expect(expected != nil && actual == expected, "异步快照跨块裁剪像素正确（就绪前兜底）")
        } else {
            tb.expect(false, "异步快照跨块裁剪应成功（就绪前兜底）")
        }

        tb.expect(deferred.waitUntilTilesReady(timeout: 5), "后台分块编码应完成")
        tb.expectEqual(deferred.tileCount, 4, "后台编码完成后分块数 = 4")
        tb.expect(deferred.compressedByteCount > 0, "后台编码完成后有压缩数据")
        tb.expectEqual(deferred.sample(atPixel: (512, 512)),
                       ColorMagnifier.sample(from: original, pixel: (512, 512)),
                       "分块就绪后取色仍与原图一致")
        if let postCrop = deferred.croppedImage(pixelRect: CGRect(x: 480, y: 460, width: 80, height: 80)) {
            let expected = ColorMagnifier.sample(from: original, pixel: (512, 512))
            let actual = ColorMagnifier.sample(from: postCrop, pixel: (32, 52))
            tb.expect(expected != nil && actual == expected, "分块就绪后跨块裁剪像素一致")
        } else {
            tb.expect(false, "分块就绪后跨块裁剪应成功")
        }
        deferred.releaseCaches()
        tb.expectEqual(deferred.sample(atPixel: (0, 0)),
                       ColorMagnifier.sample(from: original, pixel: (0, 0)),
                       "释放缓存后仍能按块重新解码取色")
    } else {
        tb.expect(false, "异步快照应能生成")
    }

    // MARK: 5) 无效输入

    tb.expect(ScreenSnapshot(image: original, tileSize: 0) == nil, "tileSize=0 → nil")
    tb.expect(ScreenSnapshot.makeWithBackgroundTiles(image: original, tileSize: 0) == nil,
              "异步快照 tileSize=0 → nil")

    if tb.failures == 0 {
        print("✅ ScreenSnapshot \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ScreenSnapshot \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

private func snExpectClamped(_ image: CGImage, expected: ColorMagnifier.Sample?) {
    let actual = ColorMagnifier.sample(from: image, pixel: (9, 9))
    tb.expect(expected != nil && actual == expected, "夹取后的右下角像素与原图 (699,539) 一致")
}
