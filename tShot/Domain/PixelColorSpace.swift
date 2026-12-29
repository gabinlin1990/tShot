import CoreGraphics
import CoreVideo
import Foundation

/// 导出 / 合成位图的色彩空间策略：输出上下文不再写死 `DeviceRGB`，优先沿用源图的 RGB 色彩空间。
///
/// 背景：抓屏源图（`ScreenSnapshot.previewImage`、选区裁剪图、窗口抓图、流帧）带着屏幕的真实色域
/// （Display P3、显示器 ICC 等）。以前导出 / 合成的 `CGContext` 一律建在 `DeviceRGB` 上，CG 会把源图像素
/// 按「源色域 → DeviceRGB」转换一遍：输出色域变窄、像素值被改写，P3 屏截图导出后鲜艳颜色变淡。
/// 改成「上下文色彩空间 = 源图色彩空间」后：
/// - 源图与上下文同一色彩空间 → CG 不做色彩转换，像素原样进、原样出（逐字节不变）；
/// - 输出 CGImage 带上源图色彩空间，PNG / HEIC / TIFF / 剪贴板按 ICC 写出去，看图软件按原色域显示。
///
/// 回退：源图没有 RGB 色彩空间（灰阶 / CMYK / 缺失）时仍用 `DeviceRGB` —— 与改动前的固定行为完全一致。
/// 多个来源合成一张图时只能有一个色域：取第一张能透传的 RGB 色彩空间，其余来源由 CG 转换到它。
enum PixelColorSpace {
    /// 改动前所有导出 / 合成上下文写死的色彩空间（回退值；与旧输出逐字节一致）
    static var legacyDeviceRGB: CGColorSpace { CGColorSpaceCreateDeviceRGB() }

    /// 源图可透传的 RGB 色彩空间（非 RGB / 没有 → nil）
    static func passThrough(of image: CGImage) -> CGColorSpace? {
        guard let space = image.colorSpace, space.model == .rgb else { return nil }
        return space
    }

    /// 单张源图的输出上下文色彩空间：源图 RGB 色彩空间 → `DeviceRGB`（旧行为回退）
    static func output(for image: CGImage) -> CGColorSpace {
        passThrough(of: image) ?? legacyDeviceRGB
    }

    /// 任意来源的可选色彩空间：是 RGB 就原样用，nil / 非 RGB → `DeviceRGB`（旧行为回退）
    static func output(orFallback space: CGColorSpace?) -> CGColorSpace {
        guard let space, space.model == .rgb else { return legacyDeviceRGB }
        return space
    }

    /// 多张源图合成（跨屏 / 多窗口）的输出上下文色彩空间：按传入顺序取第一张能透传的 RGB 色彩空间；
    /// 都没有 → `DeviceRGB`（旧行为回退）。合成图只有一个色域，其它块的图由 CG 转换到它。
    static func output(for images: [CGImage]) -> CGColorSpace {
        for image in images {
            if let space = passThrough(of: image) { return space }
        }
        return legacyDeviceRGB
    }

    /// 视频帧（CVPixelBuffer）自带的 RGB 色彩空间：`CVImageBufferGetColorSpace`，
    /// 拿不到再按 attachments（ICC / 色度原色 + 传递函数 + 矩阵）合成；都没有 / 非 RGB → nil。
    /// 流式抓帧 / 录屏帧默认不带任何色彩信息时返回 nil（调用方回退 `DeviceRGB`，与旧行为一致）。
    static func passThrough(of pixelBuffer: CVPixelBuffer) -> CGColorSpace? {
        if let unmanaged = CVImageBufferGetColorSpace(pixelBuffer) {
            let space = unmanaged.takeUnretainedValue()
            if space.model == .rgb { return space }
        }
        if let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) as? [String: Any],
           let unmanaged = CVImageBufferCreateColorSpaceFromAttachments(attachments as CFDictionary) {
            let space = unmanaged.takeRetainedValue()
            if space.model == .rgb { return space }
        }
        return nil
    }

    /// 视频帧的输出上下文色彩空间：帧自带的 RGB 色彩空间 → `DeviceRGB`（旧行为回退）
    static func output(for pixelBuffer: CVPixelBuffer) -> CGColorSpace {
        passThrough(of: pixelBuffer) ?? legacyDeviceRGB
    }
}
