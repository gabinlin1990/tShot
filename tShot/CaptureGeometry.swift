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
        guard screenFrame.width > 0, screenFrame.height > 0 else { return nil }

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
}
