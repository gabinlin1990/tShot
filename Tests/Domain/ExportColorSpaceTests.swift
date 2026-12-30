import Cocoa
import CoreGraphics
import CoreMedia
import CoreVideo

private let tb = TestBed("ExportColorSpaceTests.swift")

// 导出 / 合成位图的色域透传单测：
// - PixelColorSpace：源图 RGB 色彩空间原样透传，非 RGB / 缺失回退 DeviceRGB（旧行为）
// - AnnotationRenderer / MultiWindowCompose / CrossScreenCombine / ScreenCapturer.stitch /
//   OutputTransform / PixelBuffer / CanvasBuffer / RecordingCompositor 的输出色域跟随源图
// - 判据：P3 源图的未绘制像素逐字节不变（不被转成 DeviceRGB），输出 CGImage.colorSpace = P3；
//   DeviceRGB / sRGB 源图输出色域不变（DeviceRGB 与旧行为逐字节一致）

/// 造一张 RGBA8 位图（premultipliedLast），像素值就是给定字节（不做色彩转换），可指定色彩空间
private func ecsImage(width: Int, height: Int, space: CGColorSpace,
                      rgba: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let p = rgba(x, y)
            data[i] = p.0
            data[i + 1] = p.1
            data[i + 2] = p.2
            data[i + 3] = p.3
        }
    }
    let provider = CGDataProvider(data: Data(data) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 纯色 RGBA 图（像素字节 = 给定分量）
private func ecsSolid(width: Int, height: Int, space: CGColorSpace,
                      r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) -> CGImage {
    ecsImage(width: width, height: height, space: space) { _, _ in (r, g, b, a) }
}

/// 直接读 CGImage 的原始像素字节（不重绘 —— 用来验证像素值没被色彩转换）
private func ecsRaw(_ image: CGImage) -> [UInt8] {
    guard let data = image.dataProvider?.data else { return [] }
    let count = CFDataGetLength(data)
    guard count > 0, let base = CFDataGetBytePtr(data) else { return [] }
    var bytes = [UInt8](repeating: 0, count: count)
    bytes.withUnsafeMutableBytes { _ = memcpy($0.baseAddress!, base, count) }
    return bytes
}

/// 读某像素 RGBA（左上原点；premultipliedLast 布局）
private func ecsPixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let raw = ecsRaw(image)
    let offset = y * image.bytesPerRow + x * 4
    guard offset + 3 < raw.count else { return (-1, -1, -1, -1) }
    return (Int(raw[offset]), Int(raw[offset + 1]), Int(raw[offset + 2]), Int(raw[offset + 3]))
}

/// 色彩空间快捷名（无快捷名的 ICC 色域 → nil）
private func ecsName(_ space: CGColorSpace?) -> String? {
    guard let name = space?.name else { return nil }
    return name as String
}

// MARK: - 录制帧辅助（32BGRA CVPixelBuffer + CMSampleBuffer，可挂色彩空间附件）

private func ecsBGRAFormatDescription(width: Int, height: Int) -> CMFormatDescription? {
    var description: CMFormatDescription?
    let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                codecType: kCVPixelFormatType_32BGRA,
                                                width: Int32(width), height: Int32(height),
                                                extensions: nil,
                                                formatDescriptionOut: &description)
    return status == noErr ? description : nil
}

private func ecsBGRASampleBuffer(width: Int, height: Int, space: CGColorSpace?) -> CMSampleBuffer? {
    guard let description = ecsBGRAFormatDescription(width: width, height: height) else { return nil }
    var pixelBuffer: CVPixelBuffer?
    guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                              nil, &pixelBuffer) == kCVReturnSuccess,
          let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    if let base = CVPixelBufferGetBaseAddress(buffer) {
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                row[x * 4 + 0] = 255 // B
                row[x * 4 + 1] = 0   // G
                row[x * 4 + 2] = 0   // R
                row[x * 4 + 3] = 255 // A（纯蓝底）
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    if let space {
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
    }
    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                    presentationTimeStamp: CMTime(value: 0, timescale: 30),
                                    decodeTimeStamp: .invalid)
    let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                          imageBuffer: buffer,
                                                          formatDescription: description,
                                                          sampleTiming: &timing,
                                                          sampleBufferOut: &sampleBuffer)
    return status == noErr ? sampleBuffer : nil
}

/// 读合成帧（32BGRA）某像素的 (r, g, b)
private func ecsBufferPixel(_ buffer: CVImageBuffer, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return (-1, -1, -1) }
    let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
    return (Int(row[x * 4 + 2]), Int(row[x * 4 + 1]), Int(row[x * 4 + 0]))
}

func runExportColorSpaceTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    guard let p3 = CGColorSpace(name: CGColorSpace.displayP3),
          let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        tb.expect(false, "系统应提供 sRGB / Display P3 色彩空间")
        return tb.failures
    }
    let device = CGColorSpaceCreateDeviceRGB()

    // ============================================================
    // MARK: - 1) PixelColorSpace：透传 / 回退规则
    // ============================================================

    let p3Image = ecsSolid(width: 8, height: 8, space: p3, r: 250, g: 30, b: 20)
    let srgbImage = ecsSolid(width: 8, height: 8, space: srgb, r: 250, g: 30, b: 20)
    let deviceImage = ecsSolid(width: 8, height: 8, space: device, r: 250, g: 30, b: 20)

    tb.expect(PixelColorSpace.output(for: p3Image) == p3, "P3 源图 → 输出色彩空间透传 P3")
    tb.expectEqual(ecsName(PixelColorSpace.output(for: p3Image)), CGColorSpace.displayP3 as String,
                   "P3 源图 → 输出色彩空间名 = Display P3")
    tb.expect(PixelColorSpace.output(for: srgbImage) == srgb, "sRGB 源图 → 输出色彩空间透传 sRGB")
    tb.expect(PixelColorSpace.output(for: deviceImage) == device,
              "DeviceRGB 源图 → 输出色彩空间 = DeviceRGB（与旧行为一致）")

    // 显示器 ICC 描述的色彩空间（真实抓屏 image.colorSpace 的形态）：ICC 数据原样带过去
    if let iccData = p3.copyICCData(), let iccSpace = CGColorSpace(iccData: iccData) {
        let iccImage = ecsSolid(width: 4, height: 4, space: iccSpace, r: 11, g: 22, b: 33)
        let output = PixelColorSpace.output(for: iccImage)
        tb.expectEqual(output.copyICCData() as Data?, iccData as Data, "ICC 色域源图 → 输出 ICC 数据原样透传")
    } else {
        tb.expect(false, "Display P3 应能取出 ICC 数据并重建 ICC 色域")
    }

    // 非 RGB（灰阶）源图 → 回退 DeviceRGB（旧行为）
    if let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
       let grayProvider = CGDataProvider(data: Data([128, 255]) as CFData),
       let grayImage = CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8,
                               bytesPerRow: 2, space: gray,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: grayProvider, decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent) {
        tb.expect(PixelColorSpace.passThrough(of: grayImage) == nil, "灰阶源图没有可透传的 RGB 色彩空间")
        tb.expect(PixelColorSpace.output(for: grayImage) == device, "灰阶源图 → 回退 DeviceRGB（旧行为）")
        tb.expect(PixelColorSpace.output(for: [grayImage, p3Image]) == p3,
                  "多图合成按顺序取第一张可透传的 RGB（跳过灰阶，取 P3）")
    } else {
        tb.expect(false, "系统应能构造灰阶测试图")
    }

    tb.expect(PixelColorSpace.output(for: [srgbImage, p3Image]) == srgb,
              "多图合成按顺序取第一张（sRGB 在前 → sRGB）")
    tb.expect(PixelColorSpace.output(for: [CGImage]()) == device, "没有源图 → 回退 DeviceRGB（旧行为）")
    tb.expect(PixelColorSpace.output(orFallback: nil) == device, "可选色彩空间为 nil → 回退 DeviceRGB")
    tb.expect(PixelColorSpace.output(orFallback: p3) == p3, "可选色彩空间是 RGB → 原样用")

    // ============================================================
    // MARK: - 2) AnnotationRenderer：导出烧录沿用底图色域
    // ============================================================

    let box = Annotation(shape: .rectangle(CGRect(x: 2, y: 2, width: 4, height: 4)),
                         color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), lineWidth: 1)
    let boxSelection = CGRect(x: 0, y: 0, width: 8, height: 8)

    let renderedP3 = AnnotationRenderer.render(on: p3Image, selection: boxSelection, annotations: [box])
    tb.expect(renderedP3.colorSpace == p3, "P3 底图 + 标注 → 输出色彩空间仍是 P3")
    let untouched = ecsPixel(renderedP3, x: 6, y: 1) // 左上角附近，远离标注框
    tb.expectEqual(untouched.r, 250, "P3 底图未绘制像素 R 逐字节不变（没被转成 DeviceRGB）")
    tb.expectEqual(untouched.g, 30, "P3 底图未绘制像素 G 逐字节不变")
    tb.expectEqual(untouched.b, 20, "P3 底图未绘制像素 B 逐字节不变")
    tb.expect(ecsRaw(renderedP3) != ecsRaw(p3Image), "标注确实画进去了（整幅字节不再与底图相同）")

    let renderedSRGB = AnnotationRenderer.render(on: srgbImage, selection: boxSelection, annotations: [box])
    tb.expect(renderedSRGB.colorSpace == srgb, "sRGB 底图 + 标注 → 输出色彩空间仍是 sRGB")
    let srgbCorner = ecsPixel(renderedSRGB, x: 6, y: 1)
    tb.expect(srgbCorner.r == 250 && srgbCorner.g == 30 && srgbCorner.b == 20,
              "sRGB 底图未绘制像素逐字节不变")

    let renderedDevice = AnnotationRenderer.render(on: deviceImage, selection: boxSelection, annotations: [box])
    tb.expect(renderedDevice.colorSpace == device, "DeviceRGB 底图 + 标注 → 输出色彩空间仍是 DeviceRGB（旧行为）")
    let deviceCorner = ecsPixel(renderedDevice, x: 6, y: 1)
    tb.expect(deviceCorner.r == 250 && deviceCorner.g == 30 && deviceCorner.b == 20,
              "DeviceRGB 底图未绘制像素逐字节不变")

    // 没有标注也没有水印：原样返回同一对象（不重编码）
    let passthrough = AnnotationRenderer.render(on: p3Image, selection: boxSelection, annotations: [])
    tb.expect(passthrough === p3Image, "无标注无水印 → 原样返回同一张底图")

    // 马赛克取样小图跟随父上下文色域：纯 P3 色块打码后颜色值不变（取样/放大都不做色彩转换）
    let mosaic = Annotation(shape: .redaction(rect: CGRect(x: 2, y: 2, width: 4, height: 4), style: .mosaic),
                            color: .white, lineWidth: 2)
    let mosaicOut = AnnotationRenderer.render(on: p3Image, selection: boxSelection, annotations: [mosaic])
    tb.expect(mosaicOut.colorSpace == p3, "P3 底图 + 马赛克 → 输出色彩空间仍是 P3")
    let mosaicCenter = ecsPixel(mosaicOut, x: 4, y: 4)
    tb.expect(mosaicCenter.r == 250 && mosaicCenter.g == 30 && mosaicCenter.b == 20,
              "P3 底图马赛克：纯色块打码后仍是原 P3 像素值（取样上下文没写死 DeviceRGB）")

    // ============================================================
    // MARK: - 3) MultiWindowCompose：平铺 / 按遮罩出图沿用窗口抓图色域
    // ============================================================

    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let targetA = MultiWindowTarget(windowID: 1, fullFrame: CGRect(x: 100, y: 600, width: 400, height: 300),
                                    frame: CGRect(x: 100, y: 600, width: 400, height: 300))
    let selectionA = MultiWindowSelection(screenFrame: screen, windows: [targetA])
    if let plan = MultiWindowCompose.plan(selection: selectionA, scale: 1) {
        let windowP3 = ecsSolid(width: 400, height: 300, space: p3, r: 250, g: 30, b: 20)
        if let composed = MultiWindowCompose.compose(plan: plan, windowImages: [1: windowP3], background: nil) {
            tb.expect(composed.colorSpace == p3, "多窗口平铺（P3 窗口图）→ 输出色彩空间 P3")
            let px = ecsPixel(composed, x: 10, y: 10)
            tb.expect(px.r == 250 && px.g == 30 && px.b == 20, "多窗口平铺：P3 窗口像素逐字节保留")
        } else {
            tb.expect(false, "多窗口平铺应能合成")
        }
        // 窗口图 sRGB 在前、P3 在后：输出取第一块（按摆放顺序）的 sRGB，另一块由 CG 转换
        let windowSRGB = ecsSolid(width: 400, height: 300, space: srgb, r: 10, g: 200, b: 30)
        if let mixed = MultiWindowCompose.compose(plan: plan, windowImages: [1: windowSRGB], background: p3Image) {
            tb.expect(mixed.colorSpace == srgb, "多窗口平铺：窗口图（sRGB）优先于壁纸（P3）决定输出色域")
        } else {
            tb.expect(false, "多窗口平铺（带壁纸）应能合成")
        }
        // 按实际遮罩出图：冻结屏裁剪图（快照色域）→ 输出沿用
        let cropped = ecsSolid(width: 400, height: 300, space: p3, r: 250, g: 30, b: 20)
        if let masked = MultiWindowCompose.maskedImage(selection: selectionA, croppedCanvas: cropped) {
            tb.expect(masked.colorSpace == p3, "多窗口按遮罩出图（P3 裁剪图）→ 输出色彩空间 P3")
            let px = ecsPixel(masked, x: 200, y: 150)
            tb.expect(px.r == 250 && px.g == 30 && px.b == 20, "多窗口按遮罩出图：P3 像素逐字节保留")
        } else {
            tb.expect(false, "多窗口按遮罩出图应能合成")
        }
    } else {
        tb.expect(false, "多窗口应能算出平铺方案")
    }

    // ============================================================
    // MARK: - 4) CrossScreenCombine / ScreenCapturer.stitch：跨屏拼接沿用源图色域
    // ============================================================

    let pieceLeft = CrossScreenCombine.Piece(
        imageIndex: 0, pointSize: CGSize(width: 20, height: 10),
        pixelSize: CGSize(width: 40, height: 20),
        screenFrame: CGRect(x: 0, y: 0, width: 100, height: 100), selectionOrder: 0)
    let pieceRight = CrossScreenCombine.Piece(
        imageIndex: 1, pointSize: CGSize(width: 20, height: 10),
        pixelSize: CGSize(width: 40, height: 20),
        screenFrame: CGRect(x: 100, y: 0, width: 100, height: 100), selectionOrder: 1)
    if let plan = CrossScreenCombine.plan(pieces: [pieceLeft, pieceRight], order: .screenPosition) {
        let leftP3 = ecsSolid(width: 40, height: 20, space: p3, r: 250, g: 30, b: 20)
        let rightSRGB = ecsSolid(width: 40, height: 20, space: srgb, r: 0, g: 0, b: 255)
        if let combined = CrossScreenCombine.compose(plan: plan, images: [leftP3, rightSRGB]) {
            tb.expectEqual(combined.width, 80, "跨屏合成：画布宽 40 + 40")
            tb.expect(combined.colorSpace == p3, "跨屏合成（首块 P3）→ 输出色彩空间 P3")
            let leftPx = ecsPixel(combined, x: 10, y: 10)
            tb.expect(leftPx.r == 250 && leftPx.g == 30 && leftPx.b == 20, "跨屏合成：首块 P3 像素逐字节保留")
        } else {
            tb.expect(false, "跨屏合成应能出图")
        }
    } else {
        tb.expect(false, "跨屏合成应能算出方案")
    }

    let main2x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                               pixelSize: CGSize(width: 3840, height: 2160))
    let right2x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                                                pixelSize: CGSize(width: 3840, height: 2160))
    if let plan = CrossScreenCompose.plan(selection: CGRect(x: 1820, y: 100, width: 200, height: 300),
                                          screens: [main2x, right2x]) {
        let leftP3 = ecsSolid(width: 200, height: 600, space: p3, r: 250, g: 30, b: 20)
        let rightSRGB = ecsSolid(width: 200, height: 600, space: srgb, r: 0, g: 0, b: 255)
        if let stitched = ScreenCapturer.stitch(plan: plan, images: [leftP3, rightSRGB]) {
            tb.expect(stitched.colorSpace == p3, "重复上次选区跨屏 stitch（首块 P3）→ 输出色彩空间 P3")
            let px = ecsPixel(stitched, x: 10, y: 10)
            tb.expect(px.r == 250 && px.g == 30 && px.b == 20, "跨屏 stitch：首块 P3 像素逐字节保留")
        } else {
            tb.expect(false, "跨屏 stitch 应能出图")
        }
    } else {
        tb.expect(false, "跨屏 stitch 应能算出方案")
    }

    // ============================================================
    // MARK: - 5) OutputTransform / PixelBuffer：旋转翻转不丢色域
    // ============================================================

    let smallPattern = ecsImage(width: 4, height: 3, space: p3) { x, y in
        (UInt8(x * 40 + 10), UInt8(y * 50 + 20), 90, 255)
    }
    if let rotated = OutputTransform(quarterTurns: 1).apply(to: smallPattern) {
        tb.expect(rotated.colorSpace == p3, "P3 图顺时针旋转 90° → 导出色彩空间仍是 P3")
        tb.expectEqual(rotated.width, 3, "旋转 90° 后宽高互换（宽 = 原高）")
        tb.expectEqual(rotated.height, 4, "旋转 90° 后宽高互换（高 = 原宽）")
        var allMatch = true
        for y in 0..<3 {
            for x in 0..<4 {
                let src = ecsPixel(smallPattern, x: x, y: y)
                let dst = ecsPixel(rotated, x: 3 - 1 - y, y: x)
                if src.r != dst.r || src.g != dst.g || src.b != dst.b { allMatch = false }
            }
        }
        tb.expect(allMatch, "旋转 90° 像素值逐字节不变（未做色彩转换）")
    } else {
        tb.expect(false, "P3 图应能旋转导出")
    }
    var flipH = OutputTransform.identity
    flipH.flipHorizontally()
    if let flipped = flipH.apply(to: smallPattern) {
        tb.expect(flipped.colorSpace == p3, "P3 图水平翻转 → 导出色彩空间仍是 P3")
        let left = ecsPixel(flipped, x: 0, y: 0)
        let srcRight = ecsPixel(smallPattern, x: 3, y: 0)
        tb.expect(left.r == srcRight.r && left.g == srcRight.g && left.b == srcRight.b,
                  "水平翻转：像素值逐字节不变（镜像到对侧）")
    } else {
        tb.expect(false, "P3 图应能水平翻转导出")
    }

    if let buffer = PixelBuffer(cgImage: smallPattern) {
        tb.expect(buffer.colorSpace == p3, "PixelBuffer(cgImage:) 保留 P3 色彩空间")
        if let back = buffer.makeCGImage() {
            tb.expectEqual(ecsRaw(back), ecsRaw(smallPattern),
                           "PixelBuffer 解码 → makeCGImage 往返像素逐字节不变")
            tb.expect(back.colorSpace == p3, "PixelBuffer.makeCGImage 带 P3 色彩空间")
        } else {
            tb.expect(false, "PixelBuffer 应能导出 CGImage")
        }
        tb.expect(buffer.view.colorSpace == p3, "PixelBuffer.view 带 P3 色彩空间")
        let transposed = ImageTranspose.transposed(buffer.view)
        tb.expect(transposed.colorSpace == p3, "ImageTranspose 转置保留 P3 色彩空间")
        tb.expectEqual(transposed.width, 3, "转置后宽 = 原高")
    } else {
        tb.expect(false, "P3 图应能解成 PixelBuffer")
    }
    tb.expect(PixelBuffer(width: 2, height: 2, pixels: [UInt8](repeating: 0, count: 16)).colorSpace == device,
              "PixelBuffer 默认色彩空间 = DeviceRGB（旧行为）")

    // ============================================================
    // MARK: - 6) CanvasBuffer：画布 / 帧缓冲沿用源图色域
    // ============================================================

    let p3Canvas = CanvasBuffer(width: 4, maxRows: 3, forceMemory: true, colorSpace: p3)
    tb.expect(p3Canvas.colorSpace == p3, "CanvasBuffer 记住传入的 P3 色彩空间")
    tb.expect(p3Canvas.replace(with: smallPattern), "P3 帧画进 P3 画布")
    tb.expect(p3Canvas.view.colorSpace == p3, "CanvasBuffer.view 带 P3 色彩空间")
    if let exported = p3Canvas.makeCGImage() {
        tb.expect(exported.colorSpace == p3, "CanvasBuffer.makeCGImage 导出带 P3 色彩空间")
        tb.expectEqual(ecsRaw(exported), ecsRaw(smallPattern), "P3 帧写进 P3 画布：像素逐字节不变")
    } else {
        tb.expect(false, "P3 画布应能导出 CGImage")
    }
    let asBuffer = p3Canvas.toPixelBuffer()
    tb.expect(asBuffer.colorSpace == p3, "CanvasBuffer.toPixelBuffer 带 P3 色彩空间")
    tb.expectEqual(asBuffer.pixels, ecsRaw(smallPattern), "toPixelBuffer 像素与源帧一致")
    if let preview = p3Canvas.makePreviewCGImage(pixelWidth: 4, viewportAspect: 1) {
        tb.expect(preview.colorSpace == p3, "CanvasBuffer 缩略预览图带 P3 色彩空间")
    } else {
        tb.expect(false, "P3 画布应能导出缩略预览")
    }
    if let transposedOut = p3Canvas.makeTransposedCGImage() {
        tb.expect(transposedOut.colorSpace == p3, "makeTransposedCGImage 导出带 P3 色彩空间")
    } else {
        tb.expect(false, "P3 画布应能导出转置图")
    }
    tb.expect(ImageTranspose.transposed(p3Canvas.view).colorSpace == p3, "CanvasView 转置保留 P3 色彩空间")

    let defaultCanvas = CanvasBuffer(width: 4, maxRows: 3, forceMemory: true)
    tb.expect(defaultCanvas.colorSpace == device, "CanvasBuffer 默认色彩空间 = DeviceRGB（旧行为）")
    let deviceSmall = ecsSolid(width: 4, height: 3, space: device, r: 250, g: 30, b: 20)
    if defaultCanvas.replace(with: deviceSmall), let defaultOut = defaultCanvas.makeCGImage() {
        tb.expect(defaultOut.colorSpace == device, "DeviceRGB 画布导出仍是 DeviceRGB")
    } else {
        tb.expect(false, "DeviceRGB 画布应能写入并导出")
    }

    // 一次性输出位图（导出渲染用）：建在画布存储上的 CGContext → 画完 finishRender → makeCGImage 零拷贝导出
    let outputCanvas = CanvasBuffer(width: 4, maxRows: 3, forceMemory: true, colorSpace: p3)
    if let renderContext = outputCanvas.makeRenderContext() {
        renderContext.draw(smallPattern, in: CGRect(x: 0, y: 0, width: 4, height: 3))
        outputCanvas.finishRender()
        if let out = outputCanvas.makeCGImage() {
            tb.expect(out.colorSpace == p3, "一次性输出位图导出带画布色彩空间（P3）")
            tb.expectEqual(ecsRaw(out), ecsRaw(smallPattern), "一次性输出位图导出像素与画入内容逐字节一致")
        } else {
            tb.expect(false, "一次性输出位图应能导出 CGImage")
        }
        tb.expect(outputCanvas.makeRenderContext() == nil, "已有内容的画布不能再建一次性输出位图 context")
    } else {
        tb.expect(false, "空画布应能建一次性输出位图 context")
    }

    // ============================================================
    // MARK: - 7) 视频帧（CVPixelBuffer）色域 + RecordingCompositor
    // ============================================================

    var rawBuffer: CVPixelBuffer?
    if CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_32BGRA, nil, &rawBuffer) == kCVReturnSuccess,
       let buffer = rawBuffer {
        tb.expect(PixelColorSpace.passThrough(of: buffer) == nil, "没挂色彩空间的帧 → 透传 nil")
        tb.expect(PixelColorSpace.output(for: buffer) == device, "没挂色彩空间的帧 → 回退 DeviceRGB（旧行为）")
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, p3, .shouldPropagate)
        tb.expect(PixelColorSpace.passThrough(of: buffer) == p3, "挂了 P3 色彩附件的帧 → 透传 P3")
        tb.expect(PixelColorSpace.output(for: buffer) == p3, "挂了 P3 色彩附件的帧 → 输出 P3")
        if let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) {
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, gray, .shouldPropagate)
            tb.expect(PixelColorSpace.passThrough(of: buffer) == nil, "挂了非 RGB 色彩附件的帧 → 不透传")
            tb.expect(PixelColorSpace.output(for: buffer) == device, "挂了非 RGB 色彩附件的帧 → 回退 DeviceRGB")
        }
    } else {
        tb.expect(false, "应能创建测试用 CVPixelBuffer")
    }

    // 录制合成：帧带 P3 色域时，标注颜色按 P3 换算（不再是 sRGB 纯红原值）；原帧像素原样保留
    let annotation = Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), lineWidth: 6)
    var p3Edge: (r: Int, g: Int, b: Int) = (-1, -1, -1)
    if let p3Sample = ecsBGRASampleBuffer(width: 80, height: 60, space: p3) {
        let state = RecordingOverlayState()
        let compositor = RecordingCompositor(regionSize: CGSize(width: 80, height: 60), overlay: state)
        state.addAnnotation(annotation)
        if let out = compositor.composite(p3Sample, now: Date()),
           let outBuffer = CMSampleBufferGetImageBuffer(out) {
            p3Edge = ecsBufferPixel(outBuffer, x: 20, y: 32)
            let corner = ecsBufferPixel(outBuffer, x: 4, y: 4)
            tb.expect(corner.b == 255 && corner.r == 0 && corner.g == 0, "P3 帧：原帧像素逐字节保留（纯蓝底）")
        } else {
            tb.expect(false, "P3 帧有标注时应能合成")
        }
    } else {
        tb.expect(false, "应能创建 P3 测试帧")
    }
    if let deviceSample = ecsBGRASampleBuffer(width: 80, height: 60, space: nil) {
        let state = RecordingOverlayState()
        let compositor = RecordingCompositor(regionSize: CGSize(width: 80, height: 60), overlay: state)
        state.addAnnotation(annotation)
        if let out = compositor.composite(deviceSample, now: Date()),
           let outBuffer = CMSampleBufferGetImageBuffer(out) {
            let edge = ecsBufferPixel(outBuffer, x: 20, y: 32)
            tb.expect(ecsBufferPixel(outBuffer, x: 4, y: 4).b == 255, "无色彩信息帧：原帧像素逐字节保留")
            tb.expect(edge.r > 250 && edge.g < 5 && edge.b < 5, "无色彩信息帧：标注仍是 sRGB 红原值（DeviceRGB，旧行为）")
            tb.expect(p3Edge.g > edge.g + 10,
                      "P3 帧的标注红色转换到 P3（绿通道抬高），与 DeviceRGB 旧行为不同")
        } else {
            tb.expect(false, "无色彩信息帧有标注时应能合成")
        }
    } else {
        tb.expect(false, "应能创建无色彩信息的测试帧")
    }

    if tb.failures == 0 {
        print("✅ 导出/合成色域透传 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 导出/合成色域透传 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
