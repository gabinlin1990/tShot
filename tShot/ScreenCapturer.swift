import Cocoa
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound
    case captureFailed(String)
    case cropFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "没有找到对应的显示器。"
        case .captureFailed(let message):
            return "截屏失败：\(message)"
        case .cropFailed:
            return "裁剪选区失败。"
        case .encodeFailed:
            return "无法把截图编码成图片数据。"
        }
    }
}

enum ScreenCapturer {
    /// 抓取整块屏幕（冻结画面）。
    /// 遮罩显示前先调这个；之后遮罩窗口里画的就是这张不透明图片，底下没有任何真实窗口。
    static func captureFullScreen(_ screen: NSScreen) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }

        guard let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }

        // 把自家 App 的窗口从画面里排除（状态栏图标等）
        let myBundleID = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { window in
            guard let myBundleID, let app = window.owningApplication else { return false }
            return app.bundleIdentifier == myBundleID
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.width = display.width      // SCDisplay 的宽高就是像素
        config.height = display.height
        config.captureResolution = .best  // Retina 不降采样
        config.showsCursor = false        // 不拍鼠标

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 把整屏截图按选区（全局屏幕坐标）裁出来，返回像素尺寸的图
    static func crop(_ image: CGImage, screen: NSScreen, globalRect: CGRect) throws -> CGImage {
        let crop = try pixelRect(
            for: globalRect,
            screen: screen,
            imageSize: CGSize(width: image.width, height: image.height)
        )
        guard let cropped = image.cropping(to: crop) else {
            throw CaptureError.cropFailed
        }
        return cropped
    }

    /// Cocoa 屏幕坐标（左下原点）→ 整屏图片里的像素矩形（左上原点，CGImage.cropping 用）
    private static func pixelRect(for globalRect: CGRect, screen: NSScreen, imageSize: CGSize) throws -> CGRect {
        let frame = screen.frame
        guard frame.width > 0, frame.height > 0 else { throw CaptureError.cropFailed }

        // 屏幕内坐标：x 从屏左边算，y 从屏顶边算
        let localX = globalRect.minX - frame.minX
        let localTop = frame.maxY - globalRect.maxY

        // 用"图像像素 ÷ 屏幕点"的实际比例（兼容 1x / 2x / 缩放模式）
        let factorX = imageSize.width / frame.width
        let factorY = imageSize.height / frame.height

        let proposed = CGRect(
            x: localX * factorX,
            y: localTop * factorY,
            width: globalRect.width * factorX,
            height: globalRect.height * factorY
        ).integral

        let clamped = proposed.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1 else {
            throw CaptureError.cropFailed
        }
        return clamped
    }
}
