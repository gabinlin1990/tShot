import CoreGraphics

/// 截图坐标换算的纯函数（不依赖 ScreenCaptureKit），便于单测。
enum CaptureGeometry {
    /// Cocoa 屏幕坐标（主屏左下为原点、单位点）→ 整屏图片里的像素矩形（左上原点，CGImage.cropping 用）。
    /// - Parameters:
    ///   - globalRect: 选区，全局屏幕坐标（点）
    ///   - screenFrame: 这块屏在全局屏幕坐标里的 frame（点）
    ///   - imageSize: 整屏截图的像素尺寸
    /// - Returns: 像素矩形；输入不合法 / 裁完为空时返回 nil
    static func pixelRect(for globalRect: CGRect, screenFrame: CGRect, imageSize: CGSize) -> CGRect? {
        // 脏输入（NaN / ±inf / 负尺寸）一律拒绝：`CGRect.integral` / `intersection` 会把 NaN 变成一个
        // 「看着合法」的满宽矩形，宁可不给裁剪框也不要给假裁剪框。
        guard screenFrame.width > 0, screenFrame.height > 0,
              imageSize.width > 0, imageSize.height > 0,
              isFiniteRect(screenFrame), isFiniteRect(globalRect), isFiniteSize(imageSize) else { return nil }

        // 屏幕内坐标：x 从屏左边算，y 从屏顶边算（翻转 Y）
        let localX = globalRect.minX - screenFrame.minX
        let localTop = screenFrame.maxY - globalRect.maxY

        // "图像像素 ÷ 屏幕点"的实际比例（兼容 1x / 2x / 缩放模式）
        let factorX = imageSize.width / screenFrame.width
        let factorY = imageSize.height / screenFrame.height

        let proposed = CGRect(
            x: localX * factorX,
            y: localTop * factorY,
            width: globalRect.width * factorX,
            height: globalRect.height * factorY
        ).integral

        let clamped = proposed.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else { return nil }
        return clamped
    }

    /// 整屏抓取的输出像素尺寸：`SCDisplay.width/height` 是**点**，必须乘屏幕内容缩放（`SCContentFilter.pointPixelScale` / `backingScaleFactor`）
    /// 才是原生像素。1920×1080 点 @2x → 3840×2160 像素；之前直接把点当像素设给 `SCStreamConfiguration`
    /// 会只抓回 1x 图，再在全屏遮罩上放大 2 倍 → 整屏发糊。
    static func capturePixelSize(pointSize: CGSize, pixelScale: CGFloat) -> (width: Int, height: Int) {
        let scale = pixelScale > 0 && pixelScale.isFinite ? pixelScale : 1
        return (width: pixelSide(pointSize.width, scale: scale),
                height: pixelSide(pointSize.height, scale: scale))
    }

    /// 单边输出像素上限：脏点尺寸（NaN / ±inf / 极大）不能把 `Int(_:)` 撑爆（真实屏幕最多也就几万像素）
    private static let maximumPixelSide: CGFloat = 1_000_000

    /// 单边输出像素：点尺寸 × 缩放后四舍五入，最小 1；非有限 / 非正值回退成 1
    private static func pixelSide(_ points: CGFloat, scale: CGFloat) -> Int {
        let scaled = points * scale
        guard scaled.isFinite, scaled > 0 else { return 1 }
        return max(Int(min(scaled, maximumPixelSide).rounded()), 1)
    }

    /// 有限性判定（NaN / ±inf 都算不合法）
    private static func isFiniteRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite
    }

    private static func isFiniteSize(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite
    }
}
