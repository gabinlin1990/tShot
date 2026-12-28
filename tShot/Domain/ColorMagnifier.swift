import CoreGraphics
import AppKit
import Foundation

/// 放大镜取色的纯逻辑：像素取样、hex 换算、放大窗口与面板位置、显示时机（全部可单测）。
/// 画面绘制（最近邻放大 + 像素网格 + 坐标 / hex 一行）在 `SelectionView+Overlay`。
enum ColorMagnifier {
    /// 镜片里每边显示的像素数（奇数：光标下的像素正好在正中）
    static let pixelsAcross = 11
    /// 放大倍数（最近邻 → 每 1 个图像像素显示成 zoom × zoom 点）
    static let zoom: CGFloat = 10
    /// 镜片边长（点）
    static var lensSide: CGFloat { CGFloat(pixelsAcross) * zoom }
    /// 面板内边距
    static let padding: CGFloat = 6
    /// 镜片与下方信息行的间距
    static let infoGap: CGFloat = 4
    /// 信息行高度（坐标 + hex）
    static let infoHeight: CGFloat = 14
    /// 面板与光标之间的距离
    static let cursorGap: CGFloat = 16
    /// 「已复制」提示停留时长（秒）
    static let copyFlashDuration: TimeInterval = 0.9

    // MARK: - 取样结果 / hex

    /// 一个像素的 sRGB 颜色
    struct Sample: Equatable {
        var red: UInt8
        var green: UInt8
        var blue: UInt8

        var hex: String { ColorMagnifier.hexString(self) }
    }

    /// 0xRRGGBB 文本（大写，形如 `#A34F1C`）
    static func hexString(_ sample: Sample) -> String {
        hexString(red: sample.red, green: sample.green, blue: sample.blue)
    }

    static func hexString(red: UInt8, green: UInt8, blue: UInt8) -> String {
        String(format: "#%02X%02X%02X", Int(red), Int(green), Int(blue))
    }

    /// NSColor（系统颜色采集器返回）→ Sample（sRGB 8 位，四舍五入并夹到 0…255）；转换失败 → nil
    static func sample(from color: NSColor) -> Sample? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt8 {
            guard value.isFinite else { return 0 }
            return UInt8(min(max((value * 255).rounded(), 0), 255))
        }
        return Sample(red: byte(rgb.redComponent), green: byte(rgb.greenComponent), blue: byte(rgb.blueComponent))
    }

    // MARK: - 视图坐标 → 图像像素

    /// 视图坐标（y 向上）→ 截图图像像素坐标（左上原点，整数）。越界时夹到图像范围内。
    static func pixelCoordinate(viewPoint: CGPoint, viewSize: CGSize, imageSize: CGSize) -> (x: Int, y: Int) {
        let imageWidth = max(Int(imageSize.width), 1)
        let imageHeight = max(Int(imageSize.height), 1)
        guard viewSize.width > 0, viewSize.height > 0 else { return (0, 0) }
        let scaleX = CGFloat(imageWidth) / viewSize.width
        let scaleY = CGFloat(imageHeight) / viewSize.height
        // 视图 y 向上、图像 y 向下（左上原点）：先翻过来再取整
        let px = Int((viewPoint.x * scaleX).rounded(.down))
        let py = Int(((viewSize.height - viewPoint.y) * scaleY).rounded(.down))
        return (x: min(max(px, 0), imageWidth - 1), y: min(max(py, 0), imageHeight - 1))
    }

    /// 放大镜要显示的那块像素窗口（整数像素矩形，中心 = 光标下的像素）。
    /// 靠近图像边缘时贴边平移，窗口不越出图像。
    static func zoomRegion(imageSize: CGSize, center: (x: Int, y: Int),
                           pixelsAcross: Int = ColorMagnifier.pixelsAcross) -> CGRect {
        let count = max(pixelsAcross, 1)
        let imageWidth = max(Int(imageSize.width), 1)
        let imageHeight = max(Int(imageSize.height), 1)
        let width = min(count, imageWidth)
        let height = min(count, imageHeight)
        let half = count / 2
        var x = center.x - half
        var y = center.y - half
        x = min(max(x, 0), imageWidth - width)
        y = min(max(y, 0), imageHeight - height)
        return CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }

    /// 取整屏截图里某个像素的 sRGB 颜色（裁 1×1 再重绘，兼容各种像素格式 / 色彩空间）
    static func sample(from image: CGImage, pixel: (x: Int, y: Int)) -> Sample? {
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < image.width, pixel.y < image.height else { return nil }
        guard let crop = image.cropping(to: CGRect(x: pixel.x, y: pixel.y, width: 1, height: 1)) else { return nil }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 4, alignment: 1)
        defer { buffer.deallocate() }
        memset(buffer, 0, 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = buffer.assumingMemoryBound(to: UInt8.self)
        return Sample(red: bytes[0], green: bytes[1], blue: bytes[2])
    }

    // MARK: - 面板布局

    /// 面板尺寸：上方方形镜片 + 下方一行信息（信息行更宽时面板跟着变宽）
    static func panelSize(infoWidth: CGFloat) -> CGSize {
        let width = max(lensSide, infoWidth) + padding * 2
        let height = padding + lensSide + infoGap + infoHeight + padding
        return CGSize(width: width, height: height)
    }

    /// 镜片矩形（面板上方，水平居中）
    static func lensRect(in panel: CGRect) -> CGRect {
        CGRect(x: panel.midX - lensSide / 2, y: panel.maxY - padding - lensSide,
               width: lensSide, height: lensSide)
    }

    /// 信息行矩形（镜片下方，水平居中）
    static func infoRect(in panel: CGRect) -> CGRect {
        CGRect(x: panel.minX + padding, y: panel.minY + padding,
               width: panel.width - padding * 2, height: infoHeight)
    }

    /// 面板位置：默认在光标右下方；靠右 / 靠下会越界时翻到另一侧，最后夹在 bounds 内
    static func panelFrame(cursor: CGPoint, panelSize: CGSize, bounds: CGRect,
                           gap: CGFloat = ColorMagnifier.cursorGap) -> CGRect {
        var x = cursor.x + gap
        if x + panelSize.width > bounds.maxX { x = cursor.x - gap - panelSize.width }
        var y = cursor.y - gap - panelSize.height
        if y < bounds.minY { y = cursor.y + gap }
        x = min(max(x, bounds.minX), max(bounds.maxX - panelSize.width, bounds.minX))
        y = min(max(y, bounds.minY), max(bounds.maxY - panelSize.height, bounds.minY))
        return CGRect(origin: CGPoint(x: x, y: y), size: panelSize)
    }

    // MARK: - 显示时机

    /// 放大镜的显示条件：任何"正在操作"的状态都不显示，免得挡视线
    struct Visibility: Equatable {
        var isCursorInside = true       // 光标在遮罩上
        var isDragging = false          // 拖框 / 移动 / 拉伸 / 画标注 / 拖手柄
        var isTextEditing = false       // 正在输入文字
        var isPickerOpen = false        // 色盘打开
        var isOverToolbar = false       // 悬停在工具栏上
        var isOverPicker = false        // 悬停在色盘上
        var isSelectionSettled = false  // 选区已经定下来（松手后不再采样颜色 / 显示坐标）

        static let idle = Visibility()
    }

    static func shouldShow(_ visibility: Visibility) -> Bool {
        !visibility.isDragging
            && !visibility.isTextEditing
            && !visibility.isPickerOpen
            && !visibility.isOverToolbar
            && !visibility.isOverPicker
            && !visibility.isSelectionSettled
            && visibility.isCursorInside
    }
}
