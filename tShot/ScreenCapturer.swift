import Cocoa
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "没有找到对应的显示器。"
        case .captureFailed(let message):
            return "截屏失败：\(message)"
        }
    }
}

enum ScreenCapturer {
    /// 抓取整块屏幕（本课先不裁剪；第 8 课再按选区裁）
    static func captureScreen(_ screen: NSScreen) async throws -> CGImage {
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

        // 把自家 App 的窗口从画面里排除（遮罩刚关、状态栏图标等）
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
}
