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
            return L10n.t("没有找到对应的显示器。", "No matching display found.")
        case .captureFailed(let message):
            return L10n.t("截屏失败：\(message)", "Capture failed: \(message)")
        case .cropFailed:
            return L10n.t("裁剪选区失败。", "Failed to crop the selection.")
        case .encodeFailed:
            return L10n.t("无法把截图编码成图片数据。", "Could not encode the screenshot.")
        }
    }
}

enum ScreenCapturer {
    /// 抓取整块屏幕（冻结画面）。
    /// 遮罩显示前先调这个；之后遮罩窗口里画的就是这张不透明图片，底下没有任何真实窗口。
    /// - Parameter includingOwnWindowNumbers: 自家窗口里要算进画面的那些（贴图窗口）：
    ///   默认排除全部自家窗口（遮罩/控制条/提示等不入画），贴图窗口要能被二次截图框进去就传它们的 windowNumber。
    static func captureFullScreen(_ screen: NSScreen,
                                  includingOwnWindowNumbers: Set<CGWindowID> = []) async throws -> CGImage {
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

        // 把自家 App 的窗口从画面里排除（状态栏图标等）；贴图窗口例外，照常入画
        let myBundleID = Bundle.main.bundleIdentifier
        let ownWindows = content.windows.filter { window in
            guard let myBundleID, let app = window.owningApplication else { return false }
            return app.bundleIdentifier == myBundleID && !includingOwnWindowNumbers.contains(window.windowID)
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
        guard let crop = CaptureGeometry.pixelRect(
            for: globalRect,
            screenFrame: screen.frame,
            imageSize: CGSize(width: image.width, height: image.height)
        ) else {
            throw CaptureError.cropFailed
        }
        guard let cropped = image.cropping(to: crop) else {
            throw CaptureError.cropFailed
        }
        return cropped
    }
}
