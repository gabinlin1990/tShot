import CoreGraphics

/// 多窗口截图的合成几何与拼图（纯函数，不依赖 AppKit / 窗口，可单测）。
///
/// 画布 = 选区 canvasRect（点）× 屏幕像素比；每个窗口按它在桌面上的可见 frame 摆到画布对应位置，
/// 保持原相对位置与前后层级（前 → 后选中的窗口，后面的先画、前面的后画盖上去）；
/// 没选桌面时空缺处透明，选了桌面时先铺壁纸底图再画窗口。
enum MultiWindowCompose {
    /// 一块窗口的摆放方案
    struct Piece: Equatable {
        let windowID: CGWindowID
        /// 从完整窗口抓图里取哪一块：归一化「单位矩形」（左上原点、0…1），
        /// 用来裁掉窗口跑到屏幕外的部分；完整在屏内时就是 (0,0,1,1)。
        let sourceUnitRect: CGRect
        /// 在画布上的像素矩形（左上原点）
        let placement: CGRect
    }

    /// 一次多窗口合成的完整方案
    struct Plan: Equatable {
        /// 画布像素尺寸
        let canvasSize: CGSize
        /// 画布像素 ÷ 点（= 屏幕像素比）
        let scale: CGFloat
        /// 绘制顺序：**后 → 前**（数组末尾是桌面上最前面的窗口）
        let pieces: [Piece]
        /// 是否先铺桌面壁纸底图（选了桌面）
        let fillsDesktopBackground: Bool
    }

    /// 算出一份合成方案；选择为空 / 画布无效 / 像素比无效 → nil。
    /// - Parameters:
    ///   - selection: 多窗口选择（全局 Cocoa 点）
    ///   - scale: 屏幕像素比（点 → 像素）
    static func plan(selection: MultiWindowSelection, scale: CGFloat) -> Plan? {
        guard scale > 0, let canvas = selection.canvasRect,
              canvas.width > 0, canvas.height > 0 else { return nil }
        let pixelWidth = max(1, Int((canvas.width * scale).rounded()))
        let pixelHeight = max(1, Int((canvas.height * scale).rounded()))

        var pieces: [Piece] = []
        // windows 是前 → 后；绘制要从后 → 前（后面的先画，前面的后画盖上去）
        for target in selection.windows.reversed() {
            let full = target.fullFrame
            guard full.width > 0, full.height > 0 else { continue }
            let visible = target.frame.intersection(full)
            guard !visible.isNull, visible.width > 0, visible.height > 0 else { continue }

            // 可见部分在画布上的像素位置：与 CrossScreenCompose 一样「两条边各自舍入再相减」，
            // 相邻 / 重叠窗口的公共边严格一致，不出现 1px 缝隙。
            let left = ((visible.minX - canvas.minX) * scale).rounded()
            let right = ((visible.maxX - canvas.minX) * scale).rounded()
            let top = ((canvas.maxY - visible.maxY) * scale).rounded()
            let bottom = ((canvas.maxY - visible.minY) * scale).rounded()
            let placement = CGRect(x: left, y: top,
                                   width: max(1, right - left), height: max(1, bottom - top))

            // 可见部分在完整窗口里的归一化取图区域（左上原点）
            let x0 = (visible.minX - full.minX) / full.width
            let x1 = (visible.maxX - full.minX) / full.width
            let y0 = (full.maxY - visible.maxY) / full.height
            let y1 = (full.maxY - visible.minY) / full.height
            let unit = CGRect(x: max(0, x0), y: max(0, y0),
                              width: max(0, x1 - x0), height: max(0, y1 - y0))
            pieces.append(Piece(windowID: target.windowID, sourceUnitRect: unit, placement: placement))
        }

        return Plan(canvasSize: CGSize(width: pixelWidth, height: pixelHeight), scale: scale,
                    pieces: pieces, fillsDesktopBackground: selection.includesDesktop)
    }

    /// 单位矩形 → 实际抓图像的像素裁剪矩形（左上原点，整数像素、夹在图像内）。
    static func sourcePixelRect(unit: CGRect, imageSize: CGSize) -> CGRect {
        let width = max(1, Int(imageSize.width.rounded()))
        let height = max(1, Int(imageSize.height.rounded()))
        let x0 = min(max(Int((unit.minX * CGFloat(width)).rounded(.down)), 0), width - 1)
        let y0 = min(max(Int((unit.minY * CGFloat(height)).rounded(.down)), 0), height - 1)
        let x1 = min(max(Int((unit.maxX * CGFloat(width)).rounded(.up)), x0 + 1), width)
        let y1 = min(max(Int((unit.maxY * CGFloat(height)).rounded(.up)), y0 + 1), height)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 「按实际遮罩出图」用：从冻结屏裁出来的画布图里只保留选中窗口矩形内的实际像素，其余透明。
    /// 选了桌面底板 → 整屏都在遮罩内，原样返回（整屏所见）。
    /// - Parameters:
    ///   - selection: 多窗口选择（画布 = `selection.canvasRect` 的全局坐标）
    ///   - croppedCanvas: 按 `canvasRect` 从该屏冻结快照裁出来的图（像素尺寸可能与 点×scale 有取整差，按实际宽高换算）
    static func maskedImage(selection: MultiWindowSelection, croppedCanvas: CGImage) -> CGImage? {
        guard let canvas = selection.canvasRect, canvas.width > 0, canvas.height > 0,
              croppedCanvas.width > 0, croppedCanvas.height > 0 else { return nil }
        if selection.includesDesktop { return croppedCanvas }

        let width = croppedCanvas.width
        let height = croppedCanvas.height
        let scaleX = CGFloat(width) / canvas.width
        let scaleY = CGFloat(height) / canvas.height
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        // 选中窗口矩形（同一方向多个矩形 → nonzero 绕数即并集，重叠不会互相抵消）
        let clipPath = CGMutablePath()
        var hasRect = false
        for target in selection.windows {
            let frame = target.frame
            guard !frame.isNull, frame.width > 0, frame.height > 0 else { continue }
            let left = ((frame.minX - canvas.minX) * scaleX).rounded()
            let right = ((frame.maxX - canvas.minX) * scaleX).rounded()
            let top = ((canvas.maxY - frame.maxY) * scaleY).rounded()
            let bottom = ((canvas.maxY - frame.minY) * scaleY).rounded()
            let rect = CGRect(x: left,
                              y: CGFloat(height) - bottom,   // 左上原点 → CGContext 左下原点
                              width: max(1, right - left),
                              height: max(1, bottom - top))
            clipPath.addRect(rect)
            hasRect = true
        }
        guard hasRect else { return nil }
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.draw(croppedCanvas, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// 按方案把窗口抓图（+ 可选壁纸底图）拼成一张 RGBA 画布。
    /// - Parameters:
    ///   - plan: `plan(selection:scale:)` 的结果
    ///   - windowImages: 窗口号 → 完整窗口抓图（像素尺寸以实际返回为准）
    ///   - background: 选了桌面时的壁纸底图（应已是画布像素尺寸；nil = 不铺底、保持透明）
    /// - Returns: 合成画布；窗口抓图缺失时该窗口位置留空；建上下文失败 → nil
    static func compose(plan: Plan, windowImages: [CGWindowID: CGImage], background: CGImage?) -> CGImage? {
        let width = Int(plan.canvasSize.width)
        let height = Int(plan.canvasSize.height)
        guard width > 0, height > 0 else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        // 先铺壁纸（如有），再按后 → 前画窗口
        if plan.fillsDesktopBackground, let background {
            ctx.draw(background, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for piece in plan.pieces {
            guard let image = windowImages[piece.windowID] else { continue }
            let source = sourcePixelRect(unit: piece.sourceUnitRect,
                                         imageSize: CGSize(width: image.width, height: image.height))
            guard let cropped = image.cropping(to: source) else { continue }
            // placement 是「左上原点像素」，CGContext 是左下原点 → 翻 y
            let rect = CGRect(x: piece.placement.minX, y: CGFloat(height) - piece.placement.maxY,
                              width: piece.placement.width, height: piece.placement.height)
            ctx.draw(cropped, in: rect)
        }
        return ctx.makeImage()
    }
}
