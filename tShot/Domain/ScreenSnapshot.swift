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

    /// 从整屏截图生成冻结快照（原始像素 1:1 拷进 mmap；初始化完成后调用方即可释放原图）。
    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let space: CGColorSpace
        if let source = image.colorSpace, source.model == .rgb {
            space = source
        } else if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            space = sRGB
        } else {
            space = CGColorSpaceCreateDeviceRGB()
        }

        let rowBytes = width * 4
        guard let map = MappedMemory.allocate(size: rowBytes * height),
              let ctx = CGContext(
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
        map.flush()
        guard let frozen = map.makeCGImage(width: width, height: height, colorSpace: space) else {
            return nil
        }

        self.pixelWidth = width
        self.pixelHeight = height
        self.previewImage = frozen
        self.mapping = map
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
    func makeCGImage(width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        let count = width * 4 * height
        guard width > 0, height > 0, count > 0, count <= size else { return nil }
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
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
