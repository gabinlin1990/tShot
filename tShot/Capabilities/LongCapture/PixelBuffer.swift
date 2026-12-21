import CoreGraphics
import Foundation

/// 一张 RGBA8 位图（每像素 4 字节，行优先；第 0 行是图像顶部）。
/// 长图拼接的核心算法全在内存里按像素跑，不依赖 AppKit / 界面，方便单测。
struct PixelBuffer: Equatable, Sendable {
    let width: Int
    let height: Int
    /// 长度 = width * height * 4，顺序 R,G,B,A（A 预乘）
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width >= 0 && height >= 0, "尺寸不能为负")
        precondition(pixels.count == width * height * 4, "像素数组长度应为 width*height*4")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// 用同一个颜色铺满
    init(width: Int, height: Int, rgba: (r: UInt8, g: UInt8, b: UInt8, a: UInt8) = (255, 255, 255, 255)) {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        var index = 0
        while index < data.count {
            data[index] = rgba.r
            data[index + 1] = rgba.g
            data[index + 2] = rgba.b
            data[index + 3] = rgba.a
            index += 4
        }
        self.init(width: width, height: height, pixels: data)
    }

    /// 某个像素在 pixels 数组里的字节下标（x 向右、y 向下，左上角为 0,0）
    func byteOffset(x: Int, y: Int) -> Int {
        (y * width + x) * 4
    }
}

// MARK: - 与 CGImage 互转

extension PixelBuffer {
    /// CGImage → 像素缓冲（左上原点、行优先；统一重绘成 sRGB 8 位 RGBA，别管源图什么格式）
    init?(cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            // CGContext 坐标 y 向上：画进去之后内存第 0 行仍是图像顶部
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, pixels: data)
    }

    /// 像素缓冲 → CGImage（最终产出长图时用）
    func makeCGImage() -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
