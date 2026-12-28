import CoreGraphics
import Darwin
import Foundation

/// 冻结屏快照：整屏原始像素存进一块内存映射临时文件（建完即 unlink），CGImage 零拷贝指过去。
///
/// 为什么保留原始分辨率而不是降采样预览：
/// - 遮罩是整屏显示给用户看的；4K 屏降采样到最长边 1920 再放大回原生像素会明显发糊；
/// - 原始像素映射（4K 约 33 MB/屏）随快照释放，关遮罩即 munmap；临时文件已 unlink，不残留；
/// - 取色 / 放大镜 / 选区 OCR / 确认裁剪直接读同一份原始像素，不再额外维护压缩分块与解码缓存。
///
/// 纯 CoreGraphics，不依赖 AppKit，可单测。
final class ScreenSnapshot {
    let pixelWidth: Int
    let pixelHeight: Int
    /// 原始分辨率冻结图（与抓屏像素 1:1，遮罩底图直接显示它）
    let previewImage: CGImage
    /// 映射区（previewImage 的 provider 也 retain；快照与图像都释放后 munmap）
    private let mapping: MappedMemory
    /// 最近一次像素取色小缓存（同一像素内微动不重复建 1×1 CGContext 取样；只在主线程 / 单测访问）
    private var lastSample: (x: Int, y: Int, sample: ColorMagnifier.Sample)?

    var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }

    /// 原始像素基址（与 `previewImage` 同一块 mmap）。给 `SnapshotLayer` 直接往图层 backing 拷字节用：
    /// 走 `CGContext.draw(image:)` 会让 CoreGraphics 另建一整屏 purgeable 转换缓冲（见 `SnapshotLayer` 注释），
    /// 直接读这块内存则不产生任何 CG 侧分配。**只在快照存活期间有效**（快照释放即 munmap）。
    var pixelBaseAddress: UnsafeRawPointer { UnsafeRawPointer(mapping.raw) }

    /// 原始像素每行字节数（= `pixelWidth` × 4，`previewImage.bytesPerRow` 同值）
    var pixelRowBytes: Int { Self.rowByteCount(width: pixelWidth) ?? 0 }

    /// 每行字节数（width * 4）；负数 / 溢出返回 nil（避免算术溢出 trap）
    static func rowByteCount(width: Int) -> Int? {
        guard width >= 0 else { return nil }
        let (bytes, overflow) = width.multipliedReportingOverflow(by: 4)
        return overflow ? nil : bytes
    }

    /// 整幅字节数（width * 4 * height）；负数 / 溢出返回 nil
    static func pixelByteCount(width: Int, height: Int) -> Int? {
        guard width >= 0, height >= 0,
              let rowBytes = rowByteCount(width: width) else { return nil }
        let (bytes, overflow) = rowBytes.multipliedReportingOverflow(by: height)
        return overflow ? nil : bytes
    }

    /// 从整屏截图生成冻结快照（原始像素 1:1 拷进 mmap；初始化完成后调用方即可释放原图）。
    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let rowBytes = Self.rowByteCount(width: width),
              let byteCount = Self.pixelByteCount(width: width, height: height) else { return nil }
        let space: CGColorSpace
        if let source = image.colorSpace, source.model == .rgb {
            space = source
        } else if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            space = sRGB
        } else {
            space = CGColorSpaceCreateDeviceRGB()
        }

        guard let map = MappedMemory.allocate(size: byteCount) else { return nil }

        // 快路径：源图本身就是 8 位 32bpp RGB 时直接逐行拷字节（不经过 CG 绘制）。
        // 为什么：`CGContextDrawImage` 会为「解码 + 转格式」在 CoreGraphics 的 purgeable zone
        // 再分配一份整屏位图（4K 约 36 MB/屏），而且这份解码缓存不会随源图释放立刻归还，
        // 关遮罩后仍会以 volatile 块挂到内存紧张才被内核回收。直接拷字节不触发这次解码，
        // 保留原图位图信息（alpha / 字节序）也无需格式转换，颜色与方向与原图逐像素一致。
        let bitmapInfo: CGBitmapInfo
        if let direct = Self.copyPixelsDirectly(from: image, into: map.raw,
                                                width: width, height: height, rowBytes: rowBytes) {
            bitmapInfo = direct
        } else {
            // 慢路径：格式不合适（如 16 位 / 非 RGB / 无 CFData 支撑的 provider）时仍走 CG 重绘，
            // 统一落盘成 premultipliedLast。
            guard let ctx = CGContext(
                data: map.raw,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        map.flush()
        guard let frozen = map.makeCGImage(width: width, height: height, colorSpace: space,
                                          bitmapInfo: bitmapInfo) else {
            return nil
        }

        self.pixelWidth = width
        self.pixelHeight = height
        self.previewImage = frozen
        self.mapping = map
    }

    /// 把 8 位 32bpp RGB 源图的原始像素逐行拷进映射区；保留源图 alpha / 字节序位图信息。
    /// 不满足条件（位深 / 像素格式 / provider 没有可直接读的连续字节）→ nil，调用方回退 CG 重绘。
    private static func copyPixelsDirectly(from image: CGImage, into raw: UnsafeMutableRawPointer,
                                           width: Int, height: Int,
                                           rowBytes: Int) -> CGBitmapInfo? {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let colorSpace = image.colorSpace, colorSpace.model == .rgb else { return nil }
        let info = image.bitmapInfo
        // 只接受 premultipliedFirst / premultipliedLast：截图是 32bpp 预乘 RGBA（或 BGRA），
        // 其它 alpha 布局（如 noneSkip）不保证下游按预乘理解，走重绘更稳。
        let alpha = info.intersection(.alphaInfoMask).rawValue
        guard alpha == CGImageAlphaInfo.premultipliedFirst.rawValue
                || alpha == CGImageAlphaInfo.premultipliedLast.rawValue else { return nil }
        let sourceRowBytes = image.bytesPerRow
        guard sourceRowBytes >= rowBytes,
              let cfData = image.dataProvider?.data else { return nil }
        guard CFDataGetLength(cfData) >= (height - 1) * sourceRowBytes + rowBytes,
              let base = CFDataGetBytePtr(cfData) else { return nil }
        for y in 0..<height {
            memcpy(raw + y * rowBytes, base + y * sourceRowBytes, rowBytes)
        }
        return info
    }

    // MARK: - 像素访问（直接读原始像素）

    /// 取某个像素的 sRGB 颜色（放大镜 / C 取色用；同像素命中采样缓存）
    func sample(atPixel pixel: (x: Int, y: Int)) -> ColorMagnifier.Sample? {
        guard pixel.x >= 0, pixel.y >= 0,
              pixel.x < pixelWidth, pixel.y < pixelHeight else { return nil }
        if let last = lastSample, last.x == pixel.x, last.y == pixel.y {
            return last.sample
        }
        guard let result = ColorMagnifier.sample(from: previewImage, pixel: pixel) else { return nil }
        lastSample = (pixel.x, pixel.y, result)
        return result
    }

    /// 按原始像素矩形取图（左上原点坐标）：越界部分自动夹到图像内；空 / 完全越界 → nil。
    func croppedImage(pixelRect: CGRect) -> CGImage? {
        guard !pixelRect.isNull, pixelRect.width > 0, pixelRect.height > 0 else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let clipped = pixelRect.intersection(canvas)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        let minX = max(Int(clipped.minX.rounded(.down)), 0)
        let minY = max(Int(clipped.minY.rounded(.down)), 0)
        let maxX = min(Int(clipped.maxX.rounded(.up)), pixelWidth)
        let maxY = min(Int(clipped.maxY.rounded(.up)), pixelHeight)
        let outW = maxX - minX
        let outH = maxY - minY
        guard outW > 0, outH > 0 else { return nil }
        return previewImage.cropping(to: CGRect(x: minX, y: minY, width: outW, height: outH))
    }
}

/// 内存映射临时文件（建完立即 unlink，进程退出/映射释放自动回收）：替代大块堆缓冲。
/// 写页可异步 msync 回写，不长期计入 footprint。
private final class MappedMemory {
    let raw: UnsafeMutableRawPointer
    let size: Int

    private init(raw: UnsafeMutableRawPointer, size: Int) {
        self.raw = raw
        self.size = size
    }

    deinit {
        munmap(raw, size)
    }

    /// 新建一块可写的匿名映射临时文件（已 unlink，不会留文件）
    static func allocate(size: Int) -> MappedMemory? {
        guard size > 0 else { return nil }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-map-\(UUID().uuidString).bin").path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        unlink(path)
        defer { close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else { return nil }
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              p != MAP_FAILED else { return nil }
        return MappedMemory(raw: p, size: size)
    }

    /// 提示内核尽早把写过的页回写（异步，不阻塞）
    func flush() {
        msync(raw, size, MS_ASYNC)
    }

    /// 零拷贝 CGImage：provider 借映射内存并 retain 自己，直到图像释放才 munmap
    func makeCGImage(width: Int, height: Int, colorSpace: CGColorSpace,
                     bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)) -> CGImage? {
        guard width > 0, height > 0,
              let rowBytes = ScreenSnapshot.rowByteCount(width: width),
              let count = ScreenSnapshot.pixelByteCount(width: width, height: height),
              count > 0, count <= size else { return nil }
        let info = Unmanaged.passRetained(self).toOpaque()
        guard let provider = CGDataProvider(
            dataInfo: info,
            data: UnsafeRawPointer(raw),
            size: count,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<MappedMemory>.fromOpaque(info).release()
            }
        ) else {
            Unmanaged<MappedMemory>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
