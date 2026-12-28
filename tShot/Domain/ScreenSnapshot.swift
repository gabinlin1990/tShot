import CoreGraphics
import Darwin
import Foundation
import IOSurface

/// 冻结屏快照：整屏原始像素直接存进一块 IOSurface（BGRA 8 位预乘，可挂源图色彩空间），
/// 并另建一张零拷贝 CGImage 供取色 / 裁剪 / OCR 等读像素。
///
/// 为什么用 IOSurface 而不是 mmap 或普通堆内存：
/// - 遮罩底图直接把 `surface` 交给 `CALayer.contents`，CoreAnimation / WindowServer 直接合成
///   这块 surface —— 不再做 `CA::Render::copy_image` 的整屏副本，也不用给图层分配整屏 backing；
/// - iOSurface 是 Apple 为跨进程 / 合成器共享大位图提供的原语（视频播放器、录屏、系统截图都走它），
///   内存由系统 surface 池管理，进程死 / surface 释放即回收，不会像 malloc 大块那样留 `empty` 区域；
/// - 快照像素仍然只有一份：取色 / 放大镜 / 选区裁剪 / 选区 OCR 全部直接读同一块 surface 内存。
final class ScreenSnapshot {
    let pixelWidth: Int
    let pixelHeight: Int
    /// 原始分辨率冻结图（与抓屏像素 1:1；包装 `surface` 同一块像素，零拷贝）
    let previewImage: CGImage
    /// 承载整屏原始像素的 IOSurface（遮罩底图直接作为 `CALayer.contents` 上屏）
    let surface: IOSurface
    /// 快照像素的色彩空间（源图 `colorSpace`；非 RGB 源图回退 sRGB / DeviceRGB）。
    /// 同一份色彩空间已挂到 `surface` 的 `kIOSurfaceColorSpace` / `kIOSurfaceICCProfile` 上，
    /// 也是 `previewImage` 的 `colorSpace`——上层（如遮罩窗口色域）要对齐时读这里，不要自己猜 sRGB。
    let colorSpace: CGColorSpace
    /// 最近一次像素取色小缓存（同一像素内微动不重复建 1×1 CGContext 取样；只在主线程 / 单测访问）
    private var lastSample: (x: Int, y: Int, sample: ColorMagnifier.Sample)?

    var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }

    /// 原始像素基址（与 `previewImage` 同一块 surface 内存）。**只在快照存活期间有效**。
    var pixelBaseAddress: UnsafeRawPointer { UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)) }

    /// 原始像素每行字节数（IOSurface 实际 stride，通常 = `pixelWidth` × 4）
    var pixelRowBytes: Int { IOSurfaceGetBytesPerRow(surface) }

    /// 快照统一落成的像素格式：8 位 32bpp BGRA 预乘（与 IOSurface `'BGRA'` 一致）
    static let pixelBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue)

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

    /// 从整屏截图生成冻结快照（原始像素 1:1 拷进 IOSurface；初始化完成后调用方即可释放原图）。
    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let widthRowBytes = Self.rowByteCount(width: width),
              let totalBytes = Self.pixelByteCount(width: width, height: height),
              totalBytes > 0 else { return nil }
        let space: CGColorSpace
        if let source = image.colorSpace, source.model == .rgb {
            space = source
        } else if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            space = sRGB
        } else {
            space = CGColorSpaceCreateDeviceRGB()
        }

        let surfaceProps: [String: Any] = [
            kIOSurfaceWidth as String: width,
            kIOSurfaceHeight as String: height,
            kIOSurfaceBytesPerRow as String: widthRowBytes,
            kIOSurfaceBytesPerElement as String: 4,
            kIOSurfacePixelFormat as String: 0x42475241 as NSNumber, // 'BGRA'
        ]
        guard let surface = IOSurfaceCreate(surfaceProps as CFDictionary) else { return nil }
        // 把源图色彩空间挂到 surface 上：让合成器知道像素是什么色域（显示器 ICC / Display P3）
        if let plist = space.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, plist)
        }
        if let icc = space.copyICCData() {
            IOSurfaceSetValue(surface, kIOSurfaceICCProfile, icc)
        }

        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let raw = IOSurfaceGetBaseAddress(surface)
        let surfaceRowBytes = IOSurfaceGetBytesPerRow(surface)
        guard surfaceRowBytes >= widthRowBytes else { return nil }

        // 快路径：源图已是 BGRA（premultipliedFirst + byteOrder32Little）时直接逐行拷字节，
        // 不经过 CG 绘制（CG 会另建整屏 purgeable 解码缓冲，且颜色/格式转换开销更大）。
        if Self.copyPixelsDirectly(from: image, into: raw, width: width, height: height,
                                   rowBytes: widthRowBytes, surfaceRowBytes: surfaceRowBytes) {
            // done
        } else {
            // 慢路径：其它 32bpp 格式（RGBA 预乘等）/ 16 位 / 非 RGB：用 CG 画进 surface 缓冲
            // （统一转成 BGRA premultipliedFirst），语义与旧实现一致。
            guard let ctx = CGContext(
                data: raw,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: surfaceRowBytes,
                space: space,
                bitmapInfo: Self.pixelBitmapInfo.rawValue
              ) else { return nil }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        guard let frozen = Self.makeCGImage(surface: surface, width: width, height: height,
                                            rowBytes: surfaceRowBytes, colorSpace: space) else {
            return nil
        }

        self.pixelWidth = width
        self.pixelHeight = height
        self.previewImage = frozen
        self.surface = surface
        self.colorSpace = space
    }

    /// 把 BGRA 8 位 32bpp 源图的原始像素逐行拷进 surface；格式不符或没有连续字节 → false（回退 CG 重绘）。
    private static func copyPixelsDirectly(from image: CGImage, into raw: UnsafeMutableRawPointer,
                                           width: Int, height: Int,
                                           rowBytes: Int, surfaceRowBytes: Int) -> Bool {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.bitmapInfo == pixelBitmapInfo,
              let colorSpace = image.colorSpace, colorSpace.model == .rgb else { return false }
        let sourceRowBytes = image.bytesPerRow
        guard sourceRowBytes >= rowBytes,
              let cfData = image.dataProvider?.data else { return false }
        guard CFDataGetLength(cfData) >= (height - 1) * sourceRowBytes + rowBytes,
              let base = CFDataGetBytePtr(cfData) else { return false }
        for y in 0..<height {
            memcpy(raw + y * surfaceRowBytes, base + y * sourceRowBytes, rowBytes)
        }
        return true
    }

    /// 零拷贝 CGImage：provider 借 surface 内存并 retain surface，直到图像释放
    private static func makeCGImage(surface: IOSurface, width: Int, height: Int, rowBytes: Int,
                                    colorSpace: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, rowBytes >= width * 4 else { return nil }
        let raw = IOSurfaceGetBaseAddress(surface)
        let size = rowBytes * height
        guard size > 0 else { return nil }
        let info = Unmanaged.passRetained(surface).toOpaque()
        guard let provider = CGDataProvider(
            dataInfo: info,
            data: UnsafeRawPointer(raw),
            size: size,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<IOSurface>.fromOpaque(info).release()
            }
        ) else {
            Unmanaged<IOSurface>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: pixelBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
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
