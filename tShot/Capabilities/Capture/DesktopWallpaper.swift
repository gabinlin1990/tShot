import AppKit
import ImageIO

/// 多窗口截图「桌面壁纸当底板」的壁纸来源：按屏幕读当前桌面壁纸图（`NSWorkspace.desktopImageURL`），
/// 按画布像素尺寸做 aspect-fill 铺满（多出来的部分裁掉，不拉伸变形）。
/// 读不到（动态壁纸 / 沙盒读不了原图等）→ nil：调用方按透明底处理，不会伪造画面。
@MainActor
enum DesktopWallpaper {
    static func image(for screen: NSScreen, pixelSize: CGSize) -> CGImage? {
        let width = max(1, Int(pixelSize.width.rounded()))
        let height = max(1, Int(pixelSize.height.rounded()))
        // 不把解码结果留进 source 的 purgeable 缓存：壁纸是整屏大图，画完就没用了
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let wallpaper = CGImageSourceCreateImageAtIndex(source, 0, options),
              wallpaper.width > 0, wallpaper.height > 0 else { return nil }

        // 壁纸底板沿用壁纸图的 RGB 色彩空间（P3 / ICC 壁纸不被压到 DeviceRGB）；非 RGB → DeviceRGB（旧行为）
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: PixelColorSpace.output(for: wallpaper),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high

        // aspect-fill：铺满画布、居中裁剪
        let scale = max(CGFloat(width) / CGFloat(wallpaper.width),
                        CGFloat(height) / CGFloat(wallpaper.height))
        let drawWidth = CGFloat(wallpaper.width) * scale
        let drawHeight = CGFloat(wallpaper.height) * scale
        let rect = CGRect(x: (CGFloat(width) - drawWidth) / 2,
                          y: (CGFloat(height) - drawHeight) / 2,
                          width: drawWidth, height: drawHeight)
        ctx.draw(wallpaper, in: rect)
        return ctx.makeImage()
    }
}
