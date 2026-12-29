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
    /// 像素的色彩空间（RGBA 字节按它解释；导出成 CGImage 时挂到 `CGImage.colorSpace`）。
    /// 默认 `DeviceRGB`（旧行为）；从 CGImage 解出的带源图 RGB 色彩空间（见 `PixelColorSpace`）。
    var colorSpace: CGColorSpace

    /// 每行字节数（width * 4）；负数 / 溢出返回 nil（避免算术溢出 trap）
    static func rowByteCount(width: Int) -> Int? {
        guard width >= 0 else { return nil }
        let (bytes, overflow) = width.multipliedReportingOverflow(by: 4)
        return overflow ? nil : bytes
    }

    /// 整幅像素字节数（width * height * 4）；负数 / 溢出返回 nil
    static func pixelByteCount(width: Int, height: Int) -> Int? {
        guard width >= 0, height >= 0,
              let rowBytes = rowByteCount(width: width) else { return nil }
        let (bytes, overflow) = rowBytes.multipliedReportingOverflow(by: height)
        return overflow ? nil : bytes
    }

    init(width: Int, height: Int, pixels: [UInt8],
         colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()) {
        precondition(width >= 0 && height >= 0, "尺寸不能为负")
        guard let expected = Self.pixelByteCount(width: width, height: height) else {
            preconditionFailure("尺寸过大：width*height*4 溢出")
        }
        precondition(pixels.count == expected, "像素数组长度应为 width*height*4")
        self.width = width
        self.height = height
        self.pixels = pixels
        self.colorSpace = colorSpace
    }

    /// 用同一个颜色铺满；尺寸乘积溢出 / 非法返回 nil
    init?(width: Int, height: Int, rgba: (r: UInt8, g: UInt8, b: UInt8, a: UInt8) = (255, 255, 255, 255),
          colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()) {
        guard let count = Self.pixelByteCount(width: width, height: height) else { return nil }
        var data = [UInt8](repeating: 0, count: count)
        var index = 0
        while index < data.count {
            data[index] = rgba.r
            data[index + 1] = rgba.g
            data[index + 2] = rgba.b
            data[index + 3] = rgba.a
            index += 4
        }
        self.init(width: width, height: height, pixels: data, colorSpace: colorSpace)
    }

    /// 某个像素在 pixels 数组里的字节下标（x 向右、y 向下，左上角为 0,0）。
    /// 越界 / 负坐标 / 溢出返回 0（安全兜底，不触发 trap）。
    func byteOffset(x: Int, y: Int) -> Int {
        guard x >= 0, y >= 0, x < width, y < height,
              let rowBytes = Self.rowByteCount(width: width) else { return 0 }
        let (rowOffset, rowOverflow) = y.multipliedReportingOverflow(by: rowBytes)
        guard !rowOverflow else { return 0 }
        let (xOffset, xOverflow) = x.multipliedReportingOverflow(by: 4)
        guard !xOverflow else { return 0 }
        let (offset, addOverflow) = rowOffset.addingReportingOverflow(xOffset)
        return addOverflow ? 0 : offset
    }

    /// 借用像素数组的只读视图（不拷贝）
    /// 安全前提：仅在 `self` 存活且 `pixels` 不被改写（给数组赋新值 / 原地修改都会触发 CoW）
    /// 的同步作用域内使用；不要长期保存返回的 `CanvasView`。
    var view: CanvasView { CanvasView(pixelBuffer: self) }
}

// MARK: - 与 CGImage 互转

extension PixelBuffer {
    /// CGImage → 像素缓冲（左上原点、行优先；统一重绘成 8 位 RGBA，别管源图什么格式）
    /// 色彩空间沿用源图的 RGB 色彩空间（P3 源图不转换、像素值不变）；非 RGB → DeviceRGB（旧行为）
    init?(cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0,
              let count = Self.pixelByteCount(width: w, height: h), count > 0,
              let rowBytes = Self.rowByteCount(width: w) else { return nil }
        let space = PixelColorSpace.output(for: cgImage)

        // 不先补零再覆盖：直接拿未初始化的缓冲让 CGContext 画满（每帧省一次 8MB 的清零写）
        var drawn = false
        let data = [UInt8](unsafeUninitializedCapacity: count) { raw, initialized in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: rowBytes,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }
            // CGContext 坐标 y 向上：画进去之后内存第 0 行仍是图像顶部
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            initialized = count
            drawn = true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, pixels: data, colorSpace: space)
    }

    /// 像素缓冲 → CGImage（最终产出长图时用）。**不复制像素**：
    /// CGDataProvider 直接用我们数组的内存指针，并在 releaseData 回调里放掉数组
    ///（旧写法 `Data(pixels) as CFData` 会把整幅画布再拷一份——1920×20000 就是 +150MB 临时峰值）。
    /// 生命周期：`PixelStorage` 强持有不可变数组副本，调用方之后改自己的 `PixelBuffer.pixels`
    /// 会触发 Array 写时复制，不会改动已导出图像引用的内存。
    func makeCGImage() -> CGImage? {
        guard width > 0, height > 0,
              let expected = Self.pixelByteCount(width: width, height: height),
              let rowBytes = Self.rowByteCount(width: width),
              pixels.count == expected else { return nil }
        let storage = PixelStorage(pixels)
        let info = Unmanaged.passRetained(storage).toOpaque()
        // 在数组的 withUnsafeBufferPointer 作用域内把基址交给 provider；
        // provider 会一直持有这段不可变存储，直到 releaseData 放掉 PixelStorage。
        let provider = storage.withUnsafePointer { pointer in
            CGDataProvider(
                dataInfo: info,
                data: UnsafeRawPointer(pointer),
                size: pixels.count,
                releaseData: { info, _, _ in
                    guard let info else { return }
                    Unmanaged<PixelStorage>.fromOpaque(info).release()
                }
            )
        }
        guard let provider else {
            Unmanaged<PixelStorage>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

/// 给 CGDataProvider 保活的像素数组（数组不删、内存指针就一直有效；别人持副本想改会触发 CoW，不动我们这块）。
/// 安全前提：`pixels` 是 `let` 不可变数组且由本对象强持有——Swift Array 的连续存储地址在数组释放前不变，
/// 外部持有相同值想改写会另分配缓冲（CoW），不会影响这里。
private final class PixelStorage {
    let pixels: [UInt8]

    init(_ pixels: [UInt8]) {
        self.pixels = pixels
    }

    /// 在闭包作用域内提供基址（指针只在闭包内使用；provider 由不可变数组保活）
    func withUnsafePointer<R>(_ body: (UnsafePointer<UInt8>) -> R?) -> R? {
        pixels.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return body(base)
        }
    }
}
