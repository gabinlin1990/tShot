import CoreGraphics
import Foundation

/// 「选区画面四边是否带自家选区边框蓝」的边带采样（纯逻辑，可离屏单测）。
///
/// 判定规则（与旧实现逐条一致）：
/// - 边框色 sRGB (0.25, 0.62, 1.0) ≈ (64, 158, 255)，容差 R/G ±40、B ±36；
/// - 沿每条边均匀抽 24 点，每个采样点看最外 2 层像素（`layers`）；
/// - 某一层里任意一条边 ≥60% 命中 → 判为带自家边框。
///
/// 旧实现先把整幅选区帧 `PixelBuffer(cgImage:)` 重绘成 RGBA 数组再采样（2304×1296 = 一次 11.4MB 的
/// Swift 数组分配，释放后留在 `Malloc Large (empty)` 里不还给系统）。这里只裁四条极薄的边带重绘
/// （2304×1296 合计约 58KB），逐点采样规则不变；各种像素格式 / 行填充 / 预乘布局照旧交给
/// `PixelBuffer(cgImage:)` 的 `CGContext` 统一转换。
enum BorderEdgeProbe {
    /// 每条边看最外几层像素
    static let layers = 2
    /// 沿每条边均匀抽样的点数
    static let samples = 24
    /// 单层单边命中比例达到该值即判命中
    static let hitRatio = 0.6

    /// 边框蓝目标值（R/G/B）与各自容差
    static let blueR = 64
    static let blueG = 158
    static let blueB = 255
    static let toleranceR = 40
    static let toleranceG = 40
    static let toleranceB = 36

    /// 四条边带（RGBA8 预乘、行连续，第 0 行 / 第 0 列都是图像顶部 / 最左）
    struct Bands {
        /// 图像最上面 `layers` 行：band 第 k 行 = 图像第 k 行
        let top: PixelBuffer
        /// 图像最下面 `layers` 行：band 第 0 行 = 图像倒数第 `layers` 行
        let bottom: PixelBuffer
        /// 图像最左 `layers` 列：band 第 k 列 = 图像第 k 列
        let left: PixelBuffer
        /// 图像最右 `layers` 列：band 第 0 列 = 图像倒数第 `layers` 列
        let right: PixelBuffer
    }

    /// 从整幅选区帧裁出四条极薄边带（不拷整帧）；图太小（<8×8）返回 nil（不判命中）
    static func bands(from image: CGImage) -> Bands? {
        let w = image.width
        let h = image.height
        guard w >= 8, h >= 8 else { return nil }
        guard let top = band(image, CGRect(x: 0, y: 0, width: w, height: layers)),
              let bottom = band(image, CGRect(x: 0, y: h - layers, width: w, height: layers)),
              let left = band(image, CGRect(x: 0, y: 0, width: layers, height: h)),
              let right = band(image, CGRect(x: w - layers, y: 0, width: layers, height: h)) else { return nil }
        return Bands(top: top, bottom: bottom, left: left, right: right)
    }

    /// 在四条边带上按原规则判定
    static func hasBorderBlue(_ bands: Bands) -> Bool {
        let w = bands.top.width
        let h = bands.left.height
        let bandSize = layers
        guard w >= 8, h >= 8,
              bands.top.height == bandSize, bands.bottom.height == bandSize, bands.bottom.width == w,
              bands.left.width == bandSize, bands.right.width == bandSize, bands.right.height == h else { return false }

        func isBorderBlue(_ buffer: PixelBuffer, x: Int, y: Int) -> Bool {
            guard x >= 0, x < buffer.width, y >= 0, y < buffer.height else { return false }
            let offset = buffer.byteOffset(x: x, y: y)
            guard offset + 2 < buffer.pixels.count else { return false }
            let r = Int(buffer.pixels[offset])
            let g = Int(buffer.pixels[offset + 1])
            let b = Int(buffer.pixels[offset + 2])
            return abs(r - blueR) <= toleranceR
                && abs(g - blueG) <= toleranceG
                && abs(b - blueB) <= toleranceB
        }
        func edgeRatio(_ hit: (Int) -> Bool) -> Double {
            var count = 0
            for s in 0..<samples where hit(s) { count += 1 }
            return Double(count) / Double(samples)
        }

        let xAt = { (s: Int) in s * (w - 1) / (samples - 1) }
        let yAt = { (s: Int) in s * (h - 1) / (samples - 1) }
        for k in 0..<layers {
            // 上边：图像第 k 行；下边：图像倒数第 1+k 行（band 内 0 起倒序）
            let top = edgeRatio { s in isBorderBlue(bands.top, x: xAt(s), y: k) }
            let bottom = edgeRatio { s in isBorderBlue(bands.bottom, x: xAt(s), y: bandSize - 1 - k) }
            // 左边：图像第 k 列；右边：图像倒数第 1+k 列
            let left = edgeRatio { s in isBorderBlue(bands.left, x: k, y: yAt(s)) }
            let right = edgeRatio { s in isBorderBlue(bands.right, x: bandSize - 1 - k, y: yAt(s)) }
            if max(top, bottom, left, right) >= hitRatio { return true }
        }
        return false
    }

    /// 整幅选区帧是否带自家边框蓝
    static func hasOwnBorderEdge(_ image: CGImage) -> Bool {
        guard let bands = bands(from: image) else { return false }
        return hasBorderBlue(bands)
    }

    /// 裁一条边带并重绘成 RGBA8（`PixelBuffer(cgImage:)` 内部统一走 CGContext 转换格式）
    private static func band(_ image: CGImage, _ rect: CGRect) -> PixelBuffer? {
        guard let crop = image.cropping(to: rect) else { return nil }
        return PixelBuffer(cgImage: crop)
    }
}
