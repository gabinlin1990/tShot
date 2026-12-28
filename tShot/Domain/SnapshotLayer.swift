import Accelerate
import CoreGraphics
import QuartzCore

/// 遮罩底图图层：在 `draw(in:)` 里直接画冻结屏快照，而不是把 CGImage 赋给 `CALayer.contents`。
///
/// 为什么不用 `contents`：给 `contents` 赋整屏 CGImage 时，CoreAnimation 提交事务会在
/// `CA::Render::copy_image` 里再复制一份整屏位图（4K 屏约 36 MB/屏），并且这份副本释放后
/// 仍会以「空闲但常驻」的大块留在 malloc zone 里按脏页计入 footprint（实测两屏 68 MB），
/// 要等系统内存紧张才回收。换成图层自绘：CA 直接在图层 backing 上绘制，不再产生整屏副本，
/// 遮罩打开时少一份峰值、关掉后 footprint 直接回落。
///
/// **为什么还要绕开 `CGContext.draw(image:)`**（`writePixels(of:into:)`）：
/// 把整屏图交给 CG 画进 CA 图层 backing 时，CG 一定会在 `DefaultPurgeableMallocZone` 另建一块
/// **整屏**缓冲（4K 屏 31.7MB / 1080p 8.1MB，`PURGE=V`、0 驻留）：每张新快照 +1 块，快照释放后
/// 那块也不还（虚拟地址只增不减）。实测（本机 `vmmap` 计数，同一张 3840×2160 图、同一进程）：
/// - 画进普通 malloc 位图 context：0 块；画进 CA 交给 `draw(in:)` 的 backing：每次新图 +1 块
///   （哪怕 bitmapInfo / 色彩空间完全一致；`CGDataProvider` 换成 direct-access、改混合模式、
///   改 CTM 缩放、让 y 轴翻转都不影响——只要目标是 CA 的图层 backing 就会多这一块）；
/// - 块大小 = 图像像素大小（1000×1000 的图 → 3936K），说明它是 CG 的「解码 / 转换」副本，
///   而且同一张图重复画不会再加（按图像缓存），换一张新图就再加一块。
/// 遮罩底图走 [`writePixels`] 自己写后端缓冲就没有这次分配（同样条件下 0 块）。
///
/// **朝向**：`CGContext.draw(image:in:)` 把图像第一行像素画在目标矩形顶部（前提是 context 的
/// y 轴向上），而图层交给 `draw(in:)` 的 context 朝向取决于图层自身——macOS 上非
/// `isGeometryFlipped` 的图层是 y 轴向上（左下原点，CTM 的 `d > 0`），直接画就是正的；
/// 一旦图层被标成翻转（或挪到 UIKit 那种 y 轴向下的 context，`d < 0`），直接画出来就是
/// 上下颠倒的。这里按 CTM 的 y 轴方向判断，必要时先把坐标系翻回 y 轴向上再画，
/// 两种约定下都是正的（`Tests/Domain/SnapshotLayerTests.swift` 逐像素验了两种方向）。
final class SnapshotLayer: CALayer {
    /// 要显示的冻结屏快照：按图层 bounds 铺满（等价于原来 `contents` + `contentsGravity = .resize`）。
    /// 图层持有快照 → 原始像素（mmap）与 `previewImage` 同寿，`writePixels` 不存在悬空指针。
    var snapshot: ScreenSnapshot?

    override func draw(in ctx: CGContext) {
        guard let snapshot else { return }
        // 底图是原始像素 1:1 显示，不要插值（2x 屏上按 1x 光栅化再放大就会发虚）
        ctx.interpolationQuality = .none
        if writePixels(of: snapshot, into: ctx) { return }
        // 回退（有缩放 / 旋转 / 裁剪 / 格式不一致）：照旧交给 CG 画
        let image = snapshot.previewImage
        guard ctx.ctm.d < 0 else {
            ctx.draw(image, in: bounds)
            return
        }
        // y 轴向下的 context：翻回 y 轴向上再画，否则底图上下颠倒
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.minY + bounds.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }

    // MARK: - 直接写图层 backing

    /// 把快照的原始像素直接写进图层 backing（逐行拷贝；色彩空间不同则就地转换）。
    /// 只在「整块 backing、1:1 像素、8 位 32bpp 且 bitmapInfo 完全一致」时做，其余情况返回 false
    /// 交给 `CGContext.draw(image:)`，语义与原来完全一致（`Tests/Domain/SnapshotLayerTests.swift`
    /// 对每种情况都与 CG 自己的输出逐字节对拍）。
    private func writePixels(of snapshot: ScreenSnapshot, into ctx: CGContext) -> Bool {
        // 朝向归一：y 轴向下的 context 先翻回 y 轴向上（与回退路径一致），下面按 y 轴向上算
        let flipped = ctx.ctm.d < 0
        if flipped {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.minY + bounds.maxY)
            ctx.scaleBy(x: 1, y: -1)
        }
        let written = blit(snapshot, into: ctx)
        if flipped { ctx.restoreGState() }
        return written
    }

    private func blit(_ snapshot: ScreenSnapshot, into ctx: CGContext) -> Bool {
        let width = snapshot.pixelWidth
        let height = snapshot.pixelHeight
        let rowBytes = snapshot.pixelRowBytes
        guard width > 0, height > 0, rowBytes == width * 4 else { return false }

        // 必须是「整块 backing、无平移、无旋转、1:1 像素」：CA 给 draw(in:) 的 backing 就是图层自身的位图
        // （宽 = bounds 宽 × 缩放、行距 = 宽 × 4）。有任何偏移 / 缩放 / 裁剪就交给 CG。
        let ctm = ctx.ctm
        guard bounds.origin == .zero, ctm.b == 0, ctm.c == 0, ctm.a > 0, ctm.d > 0,
              abs(ctm.tx) < 0.001, abs(ctm.ty) < 0.001,
              abs(bounds.width * ctm.a - CGFloat(width)) < 0.001,
              abs(bounds.height * ctm.d - CGFloat(height)) < 0.001 else { return false }
        guard let dst = ctx.data,
              ctx.bitsPerComponent == 8, ctx.bitsPerPixel == 32,
              ctx.bytesPerRow == rowBytes,
              ctx.bitmapInfo == snapshot.previewImage.bitmapInfo,
              ctx.boundingBoxOfClipPath.contains(bounds) else { return false }

        let src = snapshot.pixelBaseAddress
        let srcSpace = snapshot.previewImage.colorSpace
        let dstSpace = ctx.colorSpace
        if srcSpace != dstSpace {
            // 色彩空间不同（抓屏带显示器 ICC 描述，图层 backing 是 sRGB）：自己做转换。
            // CG 画这一步会另建一整屏 purgeable 转换缓冲；vImage 直接写进 backing，
            // 结果与 CG 逐字节一致（单测对拍过）。
            guard let srcSpace, let dstSpace else { return false }
            return Self.convert(src, srcRowBytes: rowBytes, to: dst, dstRowBytes: ctx.bytesPerRow,
                                width: width, height: height, from: srcSpace, to: dstSpace,
                                bitmapInfo: ctx.bitmapInfo)
        }
        // 同格式同色彩空间：逐行拷原始字节（内存行 0 = 图像第一行 = backing 最上面一行）
        for y in 0..<height {
            memcpy(dst + y * ctx.bytesPerRow, src + y * rowBytes, rowBytes)
        }
        return true
    }

    /// 整幅像素从一个 RGB 色彩空间转到另一个（8 位 32bpp，同一 bitmapInfo），写进调用方缓冲。
    /// 用 Accelerate（走 ColorSync 变换）：与 `CGContext.draw(image:)` 的转换结果逐字节一致，
    /// 但不产生 CoreGraphics 的 purgeable 解码 / 转换缓冲。失败返回 false → 调用方回退 CG。
    private static func convert(_ src: UnsafeRawPointer, srcRowBytes: Int,
                                to dst: UnsafeMutableRawPointer, dstRowBytes: Int,
                                width: Int, height: Int,
                                from srcSpace: CGColorSpace, to dstSpace: CGColorSpace,
                                bitmapInfo: CGBitmapInfo) -> Bool {
        var srcFormat = vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32,
            colorSpace: Unmanaged.passUnretained(srcSpace), bitmapInfo: bitmapInfo,
            version: 0, decode: nil, renderingIntent: .defaultIntent
        )
        var dstFormat = vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32,
            colorSpace: Unmanaged.passUnretained(dstSpace), bitmapInfo: bitmapInfo,
            version: 0, decode: nil, renderingIntent: .defaultIntent
        )
        var error = kvImageNoError
        guard let converter = vImageConverter_CreateWithCGImageFormat(
            &srcFormat, &dstFormat, nil, vImage_Flags(kvImageNoFlags), &error
        ) else { return false }
        var srcBuffer = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src),
                                      height: vImagePixelCount(height), width: vImagePixelCount(width),
                                      rowBytes: srcRowBytes)
        var dstBuffer = vImage_Buffer(data: dst, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: dstRowBytes)
        let status = vImageConvert_AnyToAny(converter.takeUnretainedValue(), &srcBuffer, &dstBuffer,
                                            nil, vImage_Flags(kvImageNoFlags))
        return status == kvImageNoError
    }
}
