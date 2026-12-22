import CoreGraphics
import Foundation

// 低内存冻结快照（ScreenSnapshot）单测：
// 预览图降采样上限 / 分块 PNG 压缩计数 / 跨块像素取色 / 按矩形裁剪（跨块与单块）方向与像素一致 / 越界裁剪。
private var snapshotFailures = 0
private var snapshotChecks = 0

private func snExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    snapshotChecks += 1
    if !condition {
        snapshotFailures += 1
        print("  ✗ ScreenSnapshotTests.swift:\(line)  \(message)")
    }
}

private func snExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    snExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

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
    snapshotFailures = 0
    snapshotChecks = 0

    // 700×540 跨 2×2 个 512 分块（第二块宽 188、高 28），能覆盖跨块 / 单块裁剪
    let width = 700
    let height = 540
    let original = snMakePatternImage(width: width, height: height)
    guard let snapshot = ScreenSnapshot(image: original, maxPreviewLongSide: 1920, tileSize: 512) else {
        snExpect(false, "能从有效截图生成快照")
        print("❌ ScreenSnapshot \(snapshotFailures)/\(snapshotChecks) 项断言失败")
        return snapshotFailures
    }

    // MARK: 1) 元数据与压缩分块

    snExpectEqual(snapshot.pixelWidth, width, "快照像素宽 = 原图宽")
    snExpectEqual(snapshot.pixelHeight, height, "快照像素高 = 原图高")
    snExpectEqual(snapshot.pixelSize, CGSize(width: width, height: height), "pixelSize 与原图一致")
    snExpectEqual(snapshot.tileCount, 4, "700×540 按 512 分块 = 2×2 = 4 块")
    snExpect(snapshot.compressedByteCount > 0, "分块已压缩并存储")
    snExpectEqual(snapshot.previewImage.width, width, "不超上限时预览不放大（宽 700）")
    snExpectEqual(snapshot.previewImage.height, height, "不超上限时预览不放大（高 540）")

    // 预览最长边上限：保持宽高比、不放大
    if let downscaled = ScreenSnapshot(image: original, maxPreviewLongSide: 350, tileSize: 512) {
        snExpectEqual(downscaled.previewImage.width, 350, "预览宽 = 最长边上限 350")
        snExpectEqual(downscaled.previewImage.height, 270, "预览高按比例缩为 270")
    } else {
        snExpect(false, "带预览上限也能生成快照")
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
        snExpect(expected != nil && actual == expected,
                 "像素 (\(x),\(y)) 取色与原图一致（期望 \(String(describing: expected))，实际 \(String(describing: actual))）")
    }
    snExpect(snapshot.sample(atPixel: (-1, 0)) == nil, "越界负坐标 → nil")
    snExpect(snapshot.sample(atPixel: (width, 0)) == nil, "越界 x → nil")
    snExpect(snapshot.sample(atPixel: (0, height)) == nil, "越界 y → nil")

    // MARK: 3) 按矩形裁剪：跨块（左上原点坐标不翻转、不错位）

    if let cross = snapshot.croppedImage(pixelRect: CGRect(x: 480, y: 460, width: 80, height: 80)) {
        snExpectEqual(cross.width, 80, "跨块裁剪宽 80")
        snExpectEqual(cross.height, 80, "跨块裁剪高 80")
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
            snExpect(expected != nil && actual == expected,
                     "跨块裁剪内 (\(cx),\(cy)) 对应原图 (\(ox),\(oy))（期望 \(String(describing: expected))，实际 \(String(describing: actual))）")
        }
    } else {
        snExpect(false, "跨块裁剪应成功")
    }

    // 单块内裁剪（最快路径）
    if let single = snapshot.croppedImage(pixelRect: CGRect(x: 10, y: 20, width: 30, height: 40)) {
        snExpectEqual(single.width, 30, "单块裁剪宽 30")
        snExpectEqual(single.height, 40, "单块裁剪高 40")
        for (cx, cy, ox, oy) in [(0, 0, 10, 20), (29, 39, 39, 59), (0, 39, 10, 59)] {
            let expected = ColorMagnifier.sample(from: original, pixel: (ox, oy))
            let actual = ColorMagnifier.sample(from: single, pixel: (cx, cy))
            snExpect(expected != nil && actual == expected, "单块裁剪内 (\(cx),\(cy)) 与原图一致")
        }
    } else {
        snExpect(false, "单块裁剪应成功")
    }

    // 越界裁剪：自动夹到图像内；完全越界 → nil
    if let clipped = snapshot.croppedImage(pixelRect: CGRect(x: 690, y: 530, width: 100, height: 100)) {
        snExpectEqual(clipped.width, 10, "右下越界裁剪夹到宽 10")
        snExpectEqual(clipped.height, 10, "右下越界裁剪夹到高 10")
        let expected = ColorMagnifier.sample(from: original, pixel: (699, 539))
        snExpectClamped(clipped, expected: expected)
    } else {
        snExpect(false, "部分越界裁剪应夹取成功")
    }
    snExpect(snapshot.croppedImage(pixelRect: CGRect(x: 800, y: 600, width: 20, height: 20)) == nil,
             "完全越界裁剪 → nil")
    snExpect(snapshot.croppedImage(pixelRect: .zero) == nil, "零尺寸裁剪 → nil")

    // 放大镜 11×11 取样窗口跨块也能取到
    if let zoom = snapshot.croppedImage(pixelRect: CGRect(x: 507, y: 507, width: 11, height: 11)) {
        snExpectEqual(zoom.width, 11, "放大镜取样窗宽 11")
        snExpectEqual(zoom.height, 11, "放大镜取样窗高 11")
        let expected = ColorMagnifier.sample(from: original, pixel: (512, 512))
        let actual = ColorMagnifier.sample(from: zoom, pixel: (5, 5))
        snExpect(expected != nil && actual == expected, "放大镜取样窗中心像素与原图一致")
    } else {
        snExpect(false, "放大镜跨块取样窗应成功")
    }

    // MARK: 4) 无效输入

    snExpect(ScreenSnapshot(image: original, tileSize: 0) == nil, "tileSize=0 → nil")

    if snapshotFailures == 0 {
        print("✅ ScreenSnapshot \(snapshotChecks) 项断言全部通过")
    } else {
        print("❌ ScreenSnapshot \(snapshotFailures)/\(snapshotChecks) 项断言失败")
    }
    return snapshotFailures
}

private func snExpectClamped(_ image: CGImage, expected: ColorMagnifier.Sample?) {
    let actual = ColorMagnifier.sample(from: image, pixel: (9, 9))
    snExpect(expected != nil && actual == expected, "夹取后的右下角像素与原图 (699,539) 一致")
}
