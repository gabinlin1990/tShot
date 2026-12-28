import CoreGraphics
import Foundation
import IOSurface

private let tb = TestBed("ScreenSnapshotTests.swift")

// 冻结屏快照（ScreenSnapshot）单测：
// 原始分辨率预览（不降采样、方向与像素一致）/ 像素取色 / 按矩形裁剪 / 越界夹取 / 放大镜取样窗。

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

/// 纯色 BGRA（premultipliedFirst + little endian）源图，可指定色彩空间（测 surface 色域 tag 用）
private func snMakeSolidBGRAImage(width: Int, height: Int, space: CGColorSpace,
                                  red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for i in stride(from: 0, to: bytes.count, by: 4) {
        bytes[i] = blue      // B
        bytes[i + 1] = green // G
        bytes[i + 2] = red   // R
        bytes[i + 3] = 255   // A
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                            | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space, bitmapInfo: info,
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// `CGColorSpace.name` 的 C 字符串转成 Swift `String?`（方便和 `CGColorSpace.sRGB` 等常量比较）
private func snColorSpaceName(_ space: CGColorSpace?) -> String? {
    guard let name = space?.name else { return nil }
    return name as String
}

/// 读 IOSurface 上挂的 `kIOSurfaceColorSpace`（序列化的 CGColorSpace）→ CGColorSpace
private func snSurfaceTaggedColorSpace(_ surface: IOSurface) -> CGColorSpace? {
    guard let raw = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace) else { return nil }
    return CGColorSpace(propertyListPlist: raw)
}

/// 读 IOSurface 上挂的 `kIOSurfaceICCProfile` → Data
private func snSurfaceICCData(_ surface: IOSurface) -> Data? {
    guard let raw = IOSurfaceCopyValue(surface, kIOSurfaceICCProfile) else { return nil }
    return raw as? Data
}

/// BGRA（premultipliedFirst + little endian）源图；`padding` 模拟行末填充字节（bytesPerRow > width*4）
private func snMakePatternImageBGRA(width: Int, height: Int, padding: Int) -> CGImage {
    let bytesPerRow = width * 4 + padding
    var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
    for y in 0..<height {
        for x in 0..<width {
            let i = y * bytesPerRow + x * 4
            bytes[i] = UInt8((x * 3 + 17) % 256)       // B
            bytes[i + 1] = UInt8((y * 5 + 29) % 256)   // G
            bytes[i + 2] = UInt8(((x + y) * 7 + 11) % 256) // R
            bytes[i + 3] = 255                          // A
        }
        for p in (width * 4)..<bytesPerRow {           // 行末留白：非零脏数据，拷错行宽就会串色
            bytes[y * bytesPerRow + p] = 0xEE
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                            | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: bytesPerRow, space: space,
        bitmapInfo: info,
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

func runScreenSnapshotTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 长边 2100 > 旧降采样上限 1920：验证遮罩底图保留原始分辨率、不再缩到 1920
    let width = 2100
    let height = 1100
    let original = snMakePatternImage(width: width, height: height)
    guard let snapshot = ScreenSnapshot(image: original) else {
        tb.expect(false, "能从有效截图生成快照")
        print("❌ ScreenSnapshot \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }

    // MARK: 1) 元数据与原始分辨率预览

    tb.expectEqual(snapshot.pixelWidth, width, "快照像素宽 = 原图宽")
    tb.expectEqual(snapshot.pixelHeight, height, "快照像素高 = 原图高")
    tb.expectEqual(snapshot.pixelSize, CGSize(width: width, height: height), "pixelSize 与原图一致")
    tb.expectEqual(snapshot.previewImage.width, width, "预览保持原始像素宽（不降采样到 1920）")
    tb.expectEqual(snapshot.previewImage.height, height, "预览保持原始像素高")
    let previewPoints: [(Int, Int)] = [
        (0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1),
        (width / 2, height / 2)
    ]
    for (x, y) in previewPoints {
        let expected = ColorMagnifier.sample(from: original, pixel: (x, y))
        let actual = ColorMagnifier.sample(from: snapshot.previewImage, pixel: (x, y))
        tb.expect(expected != nil && actual == expected,
                 "预览图 (\(x),\(y)) 与原图逐像素一致（方向未翻转）")
    }

    // MARK: 2) 像素取色（边界 / 跨块旧边界像素与原图逐像素一致）

    let samplePoints: [(Int, Int)] = [
        (0, 0), (511, 0), (512, 0), (width - 1, 0),
        (0, 511), (511, 511), (512, 511), (width - 1, 511),
        (0, 512), (511, 512), (512, 512), (width - 1, height - 1)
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

    // MARK: 3) 按矩形裁剪（左上原点坐标不翻转、不错位）

    if let cross = snapshot.croppedImage(pixelRect: CGRect(x: 480, y: 460, width: 80, height: 80)) {
        tb.expectEqual(cross.width, 80, "跨旧分块边界裁剪宽 80")
        tb.expectEqual(cross.height, 80, "跨旧分块边界裁剪高 80")
        let checks: [(Int, Int, Int, Int)] = [
            (0, 0, 480, 460),      // 左上
            (31, 51, 511, 511),    // 旧分块右下
            (32, 52, 512, 512),    // 下一旧分块左上
            (79, 79, 559, 539),    // 右下
            (0, 79, 480, 539),     // 左下
            (79, 0, 559, 460)      // 右上
        ]
        for (cx, cy, ox, oy) in checks {
            let expected = ColorMagnifier.sample(from: original, pixel: (ox, oy))
            let actual = ColorMagnifier.sample(from: cross, pixel: (cx, cy))
            tb.expect(expected != nil && actual == expected,
                     "裁剪图内 (\(cx),\(cy)) 对应原图 (\(ox),\(oy))（期望 \(String(describing: expected))，实际 \(String(describing: actual))）")
        }
    } else {
        tb.expect(false, "矩形裁剪应成功")
    }

    // 任意小区块裁剪
    if let single = snapshot.croppedImage(pixelRect: CGRect(x: 10, y: 20, width: 30, height: 40)) {
        tb.expectEqual(single.width, 30, "小块裁剪宽 30")
        tb.expectEqual(single.height, 40, "小块裁剪高 40")
        for (cx, cy, ox, oy) in [(0, 0, 10, 20), (29, 39, 39, 59), (0, 39, 10, 59)] {
            let expected = ColorMagnifier.sample(from: original, pixel: (ox, oy))
            let actual = ColorMagnifier.sample(from: single, pixel: (cx, cy))
            tb.expect(expected != nil && actual == expected, "小块裁剪内 (\(cx),\(cy)) 与原图一致")
        }
    } else {
        tb.expect(false, "小块裁剪应成功")
    }

    // 越界裁剪：自动夹到图像内；完全越界 → nil
    if let clipped = snapshot.croppedImage(pixelRect: CGRect(x: width - 10, y: height - 10, width: 100, height: 100)) {
        tb.expectEqual(clipped.width, 10, "右下越界裁剪夹到宽 10")
        tb.expectEqual(clipped.height, 10, "右下越界裁剪夹到高 10")
        let expected = ColorMagnifier.sample(from: original, pixel: (width - 1, height - 1))
        let actual = ColorMagnifier.sample(from: clipped, pixel: (9, 9))
        tb.expect(expected != nil && actual == expected, "夹取后的右下角像素与原图一致")
    } else {
        tb.expect(false, "部分越界裁剪应夹取成功")
    }
    tb.expect(snapshot.croppedImage(pixelRect: CGRect(x: width + 100, y: height + 100, width: 20, height: 20)) == nil,
             "完全越界裁剪 → nil")
    tb.expect(snapshot.croppedImage(pixelRect: .zero) == nil, "零尺寸裁剪 → nil")
    tb.expect(snapshot.croppedImage(pixelRect: .null) == nil, "null 矩形裁剪 → nil")

    // 放大镜 11×11 取样窗（跨旧分块边界也能取到）
    if let zoom = snapshot.croppedImage(pixelRect: CGRect(x: 507, y: 507, width: 11, height: 11)) {
        tb.expectEqual(zoom.width, 11, "放大镜取样窗宽 11")
        tb.expectEqual(zoom.height, 11, "放大镜取样窗高 11")
        let expected = ColorMagnifier.sample(from: original, pixel: (512, 512))
        let actual = ColorMagnifier.sample(from: zoom, pixel: (5, 5))
        tb.expect(expected != nil && actual == expected, "放大镜取样窗中心像素与原图一致")
    } else {
        tb.expect(false, "放大镜取样窗应成功")
    }

    // MARK: 4) 极小图

    let tiny = snMakePatternImage(width: 1, height: 1)
    if let tinySnapshot = ScreenSnapshot(image: tiny) {
        tb.expectEqual(tinySnapshot.previewImage.width, 1, "1×1 快照预览宽 1")
        tb.expectEqual(tinySnapshot.previewImage.height, 1, "1×1 快照预览高 1")
        tb.expect(tinySnapshot.sample(atPixel: (0, 0)) == ColorMagnifier.sample(from: tiny, pixel: (0, 0)),
                  "1×1 快照取样与原图一致")
    } else {
        tb.expect(false, "1×1 图也能生成快照")
    }

    // MARK: 5) 尺寸字节数溢出保护

    tb.expectEqual(ScreenSnapshot.rowByteCount(width: 3), 12, "快照行字节数 = width*4")
    tb.expect(ScreenSnapshot.rowByteCount(width: -1) == nil, "负宽行字节数 → nil")
    tb.expect(ScreenSnapshot.rowByteCount(width: Int.max) == nil, "width*4 溢出 → nil")
    tb.expectEqual(ScreenSnapshot.pixelByteCount(width: 4, height: 5), 80, "快照字节数 = width*4*height")
    tb.expect(ScreenSnapshot.pixelByteCount(width: Int.max, height: 2) == nil, "width*4*height 溢出 → nil")
    tb.expect(ScreenSnapshot.pixelByteCount(width: 1, height: Int.max) == nil, "rowBytes*height 溢出 → nil")
    tb.expect(ScreenSnapshot.pixelByteCount(width: -1, height: 1) == nil, "负尺寸 → nil")

    // MARK: 6) 直拷快路径兼容 BGRA + 行末留白（字节序 / bytesPerRow 填充都不错位）

    let bgraOriginal = snMakePatternImageBGRA(width: 17, height: 9, padding: 12)
    if let bgraSnapshot = ScreenSnapshot(image: bgraOriginal) {
        tb.expectEqual(bgraSnapshot.previewImage.width, 17, "BGRA 源图快照宽一致")
        tb.expectEqual(bgraSnapshot.previewImage.height, 9, "BGRA 源图快照高一致")
        for (x, y) in [(0, 0), (16, 0), (0, 8), (16, 8), (8, 4)] {
            let expected = ColorMagnifier.sample(from: bgraOriginal, pixel: (x, y))
            let actual = bgraSnapshot.sample(atPixel: (x, y))
            tb.expect(expected != nil && actual == expected,
                      "BGRA 源图直拷后 (\\(x),\\(y)) 取色一致（期望 \\(String(describing: expected))，实际 \\(String(describing: actual))）")
        }
        // 裁剪也不因字节序出错
        if let crop = bgraSnapshot.croppedImage(pixelRect: CGRect(x: 3, y: 2, width: 5, height: 4)) {
            for (cx, cy, ox, oy) in [(0, 0, 3, 2), (4, 3, 7, 5)] {
                let expected = ColorMagnifier.sample(from: bgraOriginal, pixel: (ox, oy))
                let actual = ColorMagnifier.sample(from: crop, pixel: (cx, cy))
                tb.expect(expected != nil && actual == expected,
                          "BGRA 源图裁剪 (\\(cx),\\(cy)) ↔ 原图 (\\(ox),\\(oy)) 一致")
            }
        } else {
            tb.expect(false, "BGRA 源图裁剪应成功")
        }
        // 快照仍保留源图 alpha / 字节序位图信息（没被转格式）
        tb.expect(bgraSnapshot.previewImage.bitmapInfo == bgraOriginal.bitmapInfo,
                  "直拷快照保留源图 bitmapInfo")
    } else {
        tb.expect(false, "BGRA 源图应能生成快照")
    }

    // MARK: 7) 色域跟随源图（surface 挂色彩空间 tag / 预览图一致 / sRGB ↔ Display P3 不串）

    // 快照直拷不改像素数值，但色彩空间必须原样挂到 IOSurface（CA / WindowServer 合成时读它）
    // 和 previewImage（取色 / 裁剪走它）。
    if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
       let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
        let cases: [(label: String, space: CGColorSpace, expectedName: String)] = [
            ("sRGB", srgb, CGColorSpace.sRGB as String),
            ("Display P3", p3, CGColorSpace.displayP3 as String),
        ]
        for item in cases {
            let source = snMakeSolidBGRAImage(width: 4, height: 3, space: item.space,
                                              red: 200, green: 40, blue: 90)
            if let spaceSnapshot = ScreenSnapshot(image: source) {
                tb.expectEqual(snColorSpaceName(spaceSnapshot.colorSpace), item.expectedName,
                               "\(item.label) 源图快照 colorSpace 跟随源图")
                tb.expectEqual(snColorSpaceName(spaceSnapshot.previewImage.colorSpace), item.expectedName,
                               "\(item.label) 源图 previewImage 色域与源图一致")
                tb.expectEqual(snColorSpaceName(snSurfaceTaggedColorSpace(spaceSnapshot.surface)),
                               item.expectedName,
                               "\(item.label) 源图 surface 的 kIOSurfaceColorSpace 挂对色域")
                let icc = snSurfaceICCData(spaceSnapshot.surface)
                tb.expect(icc != nil && !(icc?.isEmpty ?? false),
                          "\(item.label) 源图 surface 挂有非空 ICC 数据")
                tb.expectEqual(icc, item.space.copyICCData() as Data?,
                               "\(item.label) 源图 surface 的 ICC 数据与源色域一致")
                let expected = ColorMagnifier.sample(from: source, pixel: (1, 1))
                let actual = spaceSnapshot.sample(atPixel: (1, 1))
                tb.expect(expected != nil && actual == expected,
                          "\(item.label) 源图快照取色与原图一致（直拷不做色彩转换）")
            } else {
                tb.expect(false, "\(item.label) 源图应能生成快照")
            }
        }

        // 显示器 ICC 描述的色彩空间（真实抓屏 `image.colorSpace` 就是这种：没有快捷名、只有 ICC）：
        // 挂到 surface 的 tag 往返后仍是同一份 ICC。
        if let iccData = p3.copyICCData(), let iccSpace = CGColorSpace(iccData: iccData) {
            let source = snMakeSolidBGRAImage(width: 3, height: 3, space: iccSpace,
                                              red: 10, green: 20, blue: 30)
            if let iccSnapshot = ScreenSnapshot(image: source) {
                tb.expectEqual(iccSnapshot.colorSpace.copyICCData() as Data?, iccData as Data,
                               "ICC 色域源图快照 colorSpace 保留原始 ICC")
                tb.expectEqual(snSurfaceTaggedColorSpace(iccSnapshot.surface)?.copyICCData() as Data?,
                               iccData as Data,
                               "ICC 色域源图 surface tag 往返后 ICC 一致")
                tb.expectEqual(iccSnapshot.previewImage.colorSpace?.copyICCData() as Data?,
                               iccData as Data,
                               "ICC 色域源图 previewImage 色域保留原始 ICC")
            } else {
                tb.expect(false, "ICC 色域源图应能生成快照")
            }
        } else {
            tb.expect(false, "Display P3 ICC 数据应能重建 ICC 色域")
        }
    } else {
        tb.expect(false, "系统应提供 sRGB / Display P3 色彩空间")
    }

    // 非 RGB 源图（灰阶）回退 sRGB：surface 同样挂上回退后的色域，不能没有 tag
    if let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
       let grayProvider = CGDataProvider(data: Data([128, 255]) as CFData),
       let grayImage = CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8,
                               bytesPerRow: 2, space: gray,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: grayProvider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent),
       let graySnapshot = ScreenSnapshot(image: grayImage) {
        tb.expectEqual(snColorSpaceName(graySnapshot.colorSpace), CGColorSpace.sRGB as String,
                       "灰阶源图快照回退 sRGB 色域")
        tb.expectEqual(snColorSpaceName(snSurfaceTaggedColorSpace(graySnapshot.surface)),
                       CGColorSpace.sRGB as String,
                       "灰阶源图 surface 也挂上回退后的 sRGB 色域")
        tb.expect(graySnapshot.previewImage.width == 2 && graySnapshot.previewImage.height == 1,
                  "灰阶源图仍能生成同样尺寸的快照预览")
    } else {
        tb.expect(false, "灰阶源图应能生成快照")
    }

    if tb.failures == 0 {
        print("✅ ScreenSnapshot \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ScreenSnapshot \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
