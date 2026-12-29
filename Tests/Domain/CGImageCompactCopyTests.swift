import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("CGImageCompactCopyTests.swift")

// 紧致拷贝（CGImageCompactCopy）单测：
// `CGImage.cropping(to:)` 出来的选区图与整屏源图共用 provider；OCR 超时降级后留下的选区图
// （等「精确识别」重试 / 结果浮窗关闭）如果还是裁剪图，整屏 IOSurface（4K 约 32MB）一直释放不掉。
// 这里用 provider 的 releaseData 回调实测：紧致拷贝不再引用源图 provider，且像素逐点一致。

/// 源图数据释放探针：provider 的 releaseData 回调里 +1
private final class CCCReleaseProbe {
    var releaseCount = 0
}

/// 造一张「源图释放可观测」的 CGImage（像素布局与整屏快照一致：BGRA 8 位预乘、sRGB），
/// 像素按坐标填充，便于验证紧致拷贝没画歪 / 没串行。
private func cccMakeTrackedImage(width: Int, height: Int, probe: CCCReleaseProbe) -> CGImage {
    let byteCount = width * height * 4
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 1)
    let bytes = buffer.bindMemory(to: UInt8.self, capacity: byteCount)
    for y in 0..<height {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            // premultipliedFirst + byteOrder32Little 的内存顺序是 B G R A（A = 255 时预乘不成问题）
            bytes[offset] = UInt8((x * 7 + 3) % 251)
            bytes[offset + 1] = UInt8((y * 5 + 11) % 241)
            bytes[offset + 2] = UInt8((x + y * 3) % 239)
            bytes[offset + 3] = 255
        }
    }
    let dataInfo = Unmanaged.passRetained(probe).toOpaque()
    let provider = CGDataProvider(
        dataInfo: dataInfo,
        data: UnsafeRawPointer(buffer).assumingMemoryBound(to: UInt8.self),
        size: byteCount,
        releaseData: { dataInfo, data, _ in
            if let dataInfo {
                let probe = Unmanaged<CCCReleaseProbe>.fromOpaque(dataInfo).takeUnretainedValue()
                probe.releaseCount += 1
                Unmanaged<CCCReleaseProbe>.fromOpaque(dataInfo).release()
            }
            UnsafeMutableRawPointer(mutating: data).deallocate()
        }
    )!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                 | CGBitmapInfo.byteOrder32Little.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 把图统一画进 sRGB RGBA 位图后逐字节取出（验证两张图像素一致，不依赖各自的像素布局）
private func cccRenderedRGBA(_ image: CGImage) -> [UInt8]? {
    let width = image.width
    let height = image.height
    var out = [UInt8](repeating: 0, count: width * height * 4)
    let ok = out.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    return ok ? out : nil
}

/// 跑紧致拷贝单测，返回失败断言数（0 = 全过）
func runCGImageCompactCopyTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 基线：裁剪图与整屏源图共用 provider（整屏释放不掉的根源）
    // ============================================================

    let cropProbe = CCCReleaseProbe()
    var fullImage: CGImage? = cccMakeTrackedImage(width: 48, height: 32, probe: cropProbe)
    var cropped: CGImage? = fullImage!.cropping(to: CGRect(x: 6, y: 4, width: 12, height: 10))
    tb.expect(cropped != nil, "裁出选区图")
    fullImage = nil
    tb.expectEqual(cropProbe.releaseCount, 0, "整屏源图引用放掉后，裁剪图仍让源图 provider 活着")

    // ============================================================
    // MARK: - 紧致拷贝：尺寸 / 像素一致，且不再引用整屏 provider
    // ============================================================

    let referenceBytes = cropped.flatMap(cccRenderedRGBA)
    tb.expect(referenceBytes != nil, "参照：裁剪图能取到渲染像素")

    let compact = cropped.flatMap { CGImageCompactCopy.make(from: $0) }
    tb.expect(compact != nil, "裁剪图能拷成紧致位图")
    guard let compact, let referenceBytes else {
        print("❌ CGImageCompactCopy \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    tb.expectEqual(compact.width, 12, "紧致拷贝宽度 = 选区像素宽")
    tb.expectEqual(compact.height, 10, "紧致拷贝高度 = 选区像素高")
    tb.expectEqual(compact.bytesPerRow, 12 * 4, "紧致拷贝行步长 = 宽 × 4（不含整屏余量）")

    let compactBytes = cccRenderedRGBA(compact)
    tb.expect(compactBytes != nil, "紧致拷贝能取到渲染像素")
    tb.expect(compactBytes == referenceBytes, "紧致拷贝像素与裁剪图逐字节一致（没画歪 / 没换色）")
    // 紧致拷贝的像素进了 mmap 画布：位图布局 / 色域不变，原始字节与旧堆上 CGContext 写法逐字节一致
    tb.expectEqual(compact.bitmapInfo.rawValue,
                   CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
                   "紧致拷贝位图布局仍是 BGRA8 预乘")
    tb.expect(compact.colorSpace == CGColorSpace(name: CGColorSpace.sRGB),
              "紧致拷贝沿用源图 RGB 色彩空间（sRGB）")
    if let providerData = compact.dataProvider?.data {
        let compactRaw = [UInt8](providerData as Data)
        tb.expectEqual(compactRaw.count, 12 * 10 * 4, "紧致拷贝 provider 字节数 = 宽 × 高 × 4")
        if let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
           let refContext = CGContext(data: nil, width: 12, height: 10, bitsPerComponent: 8,
                                      bytesPerRow: 12 * 4, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue),
           let refBase = refContext.data, let croppedSource = cropped {
            refContext.interpolationQuality = .none
            refContext.draw(croppedSource, in: CGRect(x: 0, y: 0, width: 12, height: 10))
            let refRaw = [UInt8](UnsafeBufferPointer(start: refBase.assumingMemoryBound(to: UInt8.self),
                                                     count: 12 * 10 * 4))
            tb.expectEqual(compactRaw, refRaw, "紧致拷贝原始字节与旧堆上 context 逐字节一致")
        } else {
            tb.expect(false, "参照堆上下文应能建立")
        }
    } else {
        tb.expect(false, "紧致拷贝 provider 应能取到原始字节")
    }

    // 关键断言：把裁剪图与整屏源图都放掉，整屏 provider 立刻释放——只剩紧致图活着
    cropped = nil
    tb.expectEqual(cropProbe.releaseCount, 1, "放掉裁剪图 / 整屏图后 provider 释放（紧致图不拖住整屏源图）")
    tb.expect(cccRenderedRGBA(compact) == referenceBytes, "整屏源图释放后紧致图像素仍可读且不变")

    // ============================================================
    // MARK: - 模拟 OCR 降级路径：box.current → 紧致拷贝 → 精确档 / 浮窗只留紧致图
    // ============================================================

    let fallbackProbe = CCCReleaseProbe()
    var fallbackFull: CGImage? = cccMakeTrackedImage(width: 64, height: 48, probe: fallbackProbe)
    var fallbackCrop: CGImage? = fallbackFull!.cropping(to: CGRect(x: 10, y: 8, width: 20, height: 14))!
    let expectedFallback = fallbackCrop.flatMap(cccRenderedRGBA)
    let fallbackBox = OCRImageBox(fallbackCrop)
    // 与 OCRSelectionService.releaseStagedBox(keepingCompactCopyForRetry:) 留重试图的写法一致
    let fallbackKept: CGImage? = fallbackBox.current.map { CGImageCompactCopy.make(from: $0) ?? $0 }
    fallbackFull = nil
    fallbackCrop = nil
    fallbackBox.release()   // 识别任务结束：盒子放掉整屏裁剪图
    tb.expect(fallbackKept != nil, "降级留下的图存在")
    tb.expectEqual(fallbackProbe.releaseCount, 1, "降级留下的紧致图不再拖住整屏 provider（box 放掉后立即释放）")
    tb.expect(fallbackKept?.width == 20, "降级留下的图宽 = 选区像素宽")
    tb.expect(fallbackKept?.height == 14, "降级留下的图高 = 选区像素高")
    tb.expect(fallbackKept.flatMap(cccRenderedRGBA) == expectedFallback, "降级留下的图像素与选区像素一致")

    // ============================================================
    // MARK: - 边界：1×1 小图、非 RGB 色彩空间（灰度）回退 sRGB
    // ============================================================

    let tinyProbe = CCCReleaseProbe()
    let tiny = cccMakeTrackedImage(width: 1, height: 1, probe: tinyProbe)
    let tinyCompact = CGImageCompactCopy.make(from: tiny)
    tb.expect(tinyCompact != nil, "1×1 图也能紧致拷贝")
    tb.expect(tinyCompact?.width == 1, "1×1 图宽保持 1")
    tb.expectEqual(cccRenderedRGBA(tiny) == tinyCompact.flatMap(cccRenderedRGBA), true, "1×1 图像素一致")

    if let gray = CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage(),
       let grayCompact = CGImageCompactCopy.make(from: gray) {
        tb.expectEqual(grayCompact.width, 4, "灰度源图也能拷成紧致位图（宽）")
        tb.expectEqual(grayCompact.height, 3, "灰度源图也能拷成紧致位图（高）")
    } else {
        tb.expect(false, "灰度源图应能拷成紧致位图（回退 sRGB）")
    }

    if tb.failures == 0 {
        print("✅ CGImageCompactCopy \(tb.checks) 项断言全部通过")
    } else {
        print("❌ CGImageCompactCopy \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
