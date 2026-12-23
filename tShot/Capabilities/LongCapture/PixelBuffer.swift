import CoreGraphics
import Foundation

/// 一张 RGBA8 位图（每像素 4 字节，行优先；第 0 行是图像顶部）。
/// 长图拼接的核心算法全在内存里按像素跑，不依赖 AppKit / 界面，方便单测。
struct PixelBuffer: Equatable, Sendable {
    let width: Int
    /// 行数。可变：长截图向下滚「就地追加」新行时要涨（避免每次拼接重拷整幅画布）
    var height: Int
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

    /// 缩小版预览图（长截图左侧预览面板用）：最长边不超过 maxSide，最近邻抽样。
    /// 预览面板很小 —— **别拿整幅长图 makeCGImage 当预览**：那是再拷一份整幅画布（+几百 MB）。
    func makePreviewCGImage(maxSide: Int = 1024) -> CGImage? {
        guard width > 0, height > 0, maxSide > 0 else { return nil }
        let longest = max(width, height)
        guard longest > maxSide else { return makeCGImage() }
        let scale = Double(maxSide) / Double(longest)
        let outW = max(1, Int((Double(width) * scale).rounded()))
        let outH = max(1, Int((Double(height) * scale).rounded()))
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<outH {
                    let sy = min(height - 1, y * height / outH)
                    let srcRow = sy * width * 4
                    let dstRow = y * outW * 4
                    for x in 0..<outW {
                        let sx = min(width - 1, x * width / outW)
                        let si = srcRow + sx * 4
                        let di = dstRow + x * 4
                        dst[di] = src[si]
                        dst[di + 1] = src[si + 1]
                        dst[di + 2] = src[si + 2]
                        dst[di + 3] = src[si + 3]
                    }
                }
            }
        }
        return PixelBuffer(width: outW, height: outH, pixels: out).makeCGImage()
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
