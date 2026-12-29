import CoreGraphics

/// 把 `CGImage` 拷成只含自身像素的「紧致」位图：新分配一块「宽 × 高 × 4」字节的位图缓冲、
/// 把源图原样画进去；返回的图只引用这块新缓冲，与源图 / 源图的数据提供者再无关系。
///
/// 为什么需要：`CGImage.cropping(to:)`（以及 `ScreenSnapshot.croppedImage` / `OCRCrop.crop`）产出的
/// 裁剪图与整屏冻结快照共用同一个数据提供者（provider）——裁剪图活着，provider 持有的整屏
/// IOSurface（4K 约 32MB）就释放不掉。选区图需要长期保留时（例如 OCR 降级后留给「精确识别」重试、
/// 一直留到结果浮窗关闭），先拷成紧致位图再存：整屏快照能随遮罩 / 识别任务一起释放，只留选区那一块。
///
/// 纯 CoreGraphics，不依赖 AppKit，可单测。
enum CGImageCompactCopy {
    /// 源图 → 独立缓冲的紧致位图；尺寸非法 / 分配失败返回 nil（调用方保留原图即可）
    static func make(from image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let (bytesPerRow, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { return nil }
        let (_, totalOverflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !totalOverflow else { return nil }

        // 位图上下文只接受 RGB 系色彩空间：源图是 RGB 就沿用（不换色域、无颜色换算），否则回退 sRGB
        let space: CGColorSpace
        if let source = image.colorSpace, source.model == .rgb {
            space = source
        } else if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            space = sRGB
        } else {
            space = CGColorSpaceCreateDeviceRGB()
        }
        // 像素布局与整屏快照一致（BGRA 8 位预乘）：快照裁剪块走这条路就是纯字节搬运、逐像素不变；
        // 其它来源（PNG 解码图等）由 CG 在同一色彩空间内换算成 BGRA。
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
        // 紧致拷贝会一直留到「精确识别」重试完成 / 结果浮窗关闭（选区可能接近整屏 4K ≈ 31.7MB），
        // 像素放进 mmap 画布：不留 Malloc Large 常驻块，munmap 时真还给系统
        return CanvasBuffer.renderImage(width: width, height: height,
                                        colorSpace: space, bitmapInfo: bitmapInfo) { context in
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}
