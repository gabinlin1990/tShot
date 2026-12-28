import CoreGraphics
import Foundation
import ImageIO

/// 贴图的原图来源：压缩字节 / 文件位置 / 临时未编码的图，不常驻解码后的整幅位图。
///
/// 贴图窗口只留「来源 + 按窗口像素尺寸降采样的显示图」，复制 / 保存 / 实际大小要全分辨率时
/// 再临时解一份，用完即放（4K 解码位图 ≈ 33MB、5K ≈ 59MB，贴着不放就是一份常驻内存）。
enum PinImageSource {
    case data(Data)
    case file(URL)
    case image(CGImage)   // 临时：刚生成、还没有压缩字节，PinManager 会尽快在后台编码成 PNG 后换掉

    /// 读图选项：不把解码结果留进 source 的 purgeable 解码缓存
    private static let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary

    /// 原图像素尺寸（只读元数据，不整幅解码）；读不到返回 nil
    func pixelSize() -> CGSize? {
        switch self {
        case .image(let image):
            return CGSize(width: image.width, height: image.height)
        case .data(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, Self.sourceOptions) else { return nil }
            return Self.pixelSize(of: source)
        case .file(let url):
            guard let source = CGImageSourceCreateWithURL(url as CFURL, Self.sourceOptions) else { return nil }
            return Self.pixelSize(of: source)
        }
    }

    /// 从 source 的图片属性里读像素宽高（`CGImageSourceCopyPropertiesAtIndex`，不解码位图）
    private static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, Self.sourceOptions) as NSDictionary?,
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// 解一张不超过 `maxPixel`（长边像素）的图；`maxPixel <= 0` 时整幅解码（复制 / 保存 / 实际大小用）。
    /// - 字节 / 文件来源：走 `CGImageSourceCreateThumbnailAtIndex` 解码即缩，不先出整幅再缩；
    ///   缩略图路径失败才回退整幅解码。
    /// - `.image` 来源：`maxPixel <= 0` 直接给原图；否则用 CGContext 画一张降采样副本
    ///   （不返回原图 —— 显示图不能顺手把全分辨率位图留住）。
    func image(maxPixel: Int) -> CGImage? {
        switch self {
        case .image(let image):
            guard maxPixel > 0 else { return image }
            return Self.downsampled(image, maxPixel: maxPixel)
        case .data(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, Self.sourceOptions) else { return nil }
            return Self.decode(source, maxPixel: maxPixel)
        case .file(let url):
            guard let source = CGImageSourceCreateWithURL(url as CFURL, Self.sourceOptions) else { return nil }
            return Self.decode(source, maxPixel: maxPixel)
        }
    }

    /// 压缩后的原图字节（`.image` 还没有 → nil）
    func encodedData() -> Data? {
        switch self {
        case .data(let data):
            return data
        case .file(let url):
            return try? Data(contentsOf: url)
        case .image:
            return nil
        }
    }

    // MARK: - 私有

    /// 从 ImageIO source 解码：`maxPixel > 0` 先试缩略图路径（解码即缩），失败再回退整幅解码
    private static func decode(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        if maxPixel > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCache: false
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return thumbnail
            }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, Self.sourceOptions)
    }

    /// 把已解码的图按原比例缩到长边 ≤ `maxPixel`（CGContext 高插值画一张新的，不返回原图）
    private static func downsampled(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0 else { return nil }
        let ratio = min(1, CGFloat(maxPixel) / max(width, height))
        let targetWidth = max(1, Int((width * ratio).rounded()))
        let targetHeight = max(1, Int((height * ratio).rounded()))
        // 用原图自己的色彩空间（宽色域屏截图是 Display P3，硬转 sRGB 会掉色）
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }
}
