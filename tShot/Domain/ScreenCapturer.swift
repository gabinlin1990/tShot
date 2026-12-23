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

/// 列出当前进程在屏上的窗口号（包含透明 / `.screenSaver` 层级的 overlay）。
/// 不依赖 `SCWindow.owningApplication`（它对无标题/透明窗口可能为 nil），避免自家边框被采进画面。
enum OwnWindowListing {
    static func onScreenWindowIDs() -> Set<CGWindowID> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let pid = Int(getpid())
        var ids = Set<CGWindowID>()
        for entry in windows {
            guard let owner = entry[kCGWindowOwnerPID as String] as? Int, owner == pid,
                  let number = entry[kCGWindowNumber as String] as? Int else { continue }
            ids.insert(CGWindowID(number))
        }
        return ids
    }
}

/// 判定「哪些窗口属于自家、采集时必须排除」的纯策略（可单测）。
/// 三路取并集，任何一路缺信息都不会漏掉自家浮窗：
/// 1. `explicitWindowIDs`：调用方刚创建的浮窗（直接取 `NSWindow.windowNumber`，不依赖 CGWindowList 同步延迟）；
/// 2. `listedWindowIDs`：CGWindowList 按 PID 列出的在屏窗口（覆盖 `.screenSaver` 无边框透明窗）；
/// 3. `ownBundleID`：兜底 `SCWindow.owningApplication` 可读时的同 App 窗口。
struct OwnWindowExclusion: Equatable, Sendable {
    var explicitWindowIDs: Set<CGWindowID> = []
    var listedWindowIDs: Set<CGWindowID> = []
    var ownBundleID: String?

    func excludes(windowID: CGWindowID, bundleID: String?) -> Bool {
        if explicitWindowIDs.contains(windowID) { return true }
        if listedWindowIDs.contains(windowID) { return true }
        if let ownBundleID, bundleID == ownBundleID { return true }
        return false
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
        let exclusion = OwnWindowExclusion(
            listedWindowIDs: OwnWindowListing.onScreenWindowIDs(),
            ownBundleID: Bundle.main.bundleIdentifier
        )
        let ownWindows = content.windows.filter { window in
            guard !includingOwnWindowNumbers.contains(window.windowID) else { return false }
            return exclusion.excludes(windowID: window.windowID,
                                      bundleID: window.owningApplication?.bundleIdentifier)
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

    /// 跨屏合成：按 `CrossScreenCompose.plan` 把各屏裁好的小图拼成一张图。
    /// 画布尺寸 / 每块的裁剪与放置位置都由纯几何方案给出（有单测），这里只建上下文并按放置矩形画进去；
    /// 1x 屏放在 2x 画布上时会被放大，用高质量插值。屏幕上没有屏可覆盖的缺角
    /// （副屏比主屏矮、选区拖到屏幕外等）保持透明，不伪造内容。
    /// - Parameter images: 与 `plan.pieces` 一一对应（同序）的裁剪结果
    static func stitch(plan: CrossScreenCompose.Plan, images: [CGImage]) -> CGImage? {
        let width = Int(plan.canvasSize.width.rounded())
        let height = Int(plan.canvasSize.height.rounded())
        guard width > 0, height > 0, images.count == plan.pieces.count else { return nil }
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

        for (index, piece) in plan.pieces.enumerated() {
            // placement 是「左上原点像素」，CGContext 是左下原点 → 翻 y
            let placement = piece.placement
            let rect = CGRect(x: placement.minX,
                              y: CGFloat(height) - placement.maxY,
                              width: placement.width,
                              height: placement.height)
            ctx.draw(images[index], in: rect)
        }
        return ctx.makeImage()
    }
}

/// 连续抓「同一块选区」的抓帧源（长截图用）。
/// 比每帧都调 `ScreenCapturer.captureFullScreen` 快得多，因为它：
/// 1. 把 SCContentFilter（要用 SCShareableContent 枚举系统里所有窗口，很贵）缓存起来，不再每帧重建；
/// 2. 用 `sourceRect` 只抓选区那一块（像素量按选区面积算，不是整屏），省掉整屏像素拷贝；
/// 3. 万一系统忽略了 sourceRect（拿回来的是整屏），按尺寸兜底再裁一次，保证交给拼接的一定是选区画面。
///
/// 自家 App 的窗口照旧排除，贴图窗口（`includingOwnWindowNumbers`）照常入画 —— 与整屏抓帧口径一致。
final class ScreenRegionCapturer {
    private struct Prepared {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let pixelSize: CGSize
    }

    private let screen: NSScreen
    private let selection: CGRect
    private let includingOwnWindowNumbers: Set<CGWindowID>
    /// 额外必须排除的自家窗口号（比如刚创建、CGWindowList 还没同步的选区边框遮罩/预览面板）
    private let excludingOwnWindowNumbers: Set<CGWindowID>
    private var prepared: Prepared?

    init(screen: NSScreen,
         selection: CGRect,
         includingOwnWindowNumbers: Set<CGWindowID> = [],
         excludingOwnWindowNumbers: Set<CGWindowID> = []) {
        self.screen = screen
        self.selection = selection
        self.includingOwnWindowNumbers = includingOwnWindowNumbers
        self.excludingOwnWindowNumbers = excludingOwnWindowNumbers
    }

    /// 抓一帧选区画面（像素尺寸 = 选区点数 × backingScaleFactor）
    func capture() async throws -> CGImage {
        let ready = try await preparation()
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: ready.filter,
                                                                  configuration: ready.configuration)
            if CGFloat(image.width) == ready.pixelSize.width, CGFloat(image.height) == ready.pixelSize.height {
                return image
            }
            // sourceRect 没生效（拿回来的是整屏）：按选区裁一次兜底
            return try ScreenCapturer.crop(image, screen: screen, globalRect: selection)
        } catch {
            // 屏幕配置变了 / 流被系统收回：丢掉缓存下次重建，并把错误交给上层显示
            prepared = nil
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    private func preparation() async throws -> Prepared {
        if let prepared { return prepared }
        guard let displayID = screen.displayID else { throw CaptureError.displayNotFound }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }

        // 自家 App 的窗口从画面里排除：显式浮窗 ID ∪ CGWindowList 按 PID 列出的在屏窗口 ∪ bundleID 兜底；
        // 贴图窗口例外，照常入画
        let exclusion = OwnWindowExclusion(
            explicitWindowIDs: excludingOwnWindowNumbers,
            listedWindowIDs: OwnWindowListing.onScreenWindowIDs(),
            ownBundleID: Bundle.main.bundleIdentifier
        )
        let ownWindows = content.windows.filter { window in
            guard !includingOwnWindowNumbers.contains(window.windowID) else { return false }
            return exclusion.excludes(windowID: window.windowID,
                                      bundleID: window.owningApplication?.bundleIdentifier)
        }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let region = RecordingRegion(displayID: displayID, selection: selection,
                                     screenFrame: screen.frame, scale: screen.backingScaleFactor)
        let pixelSize = RecordingGeometry.pixelSize(for: region)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = RecordingGeometry.sourceRect(for: region)
        configuration.width = pixelSize.width
        configuration.height = pixelSize.height
        configuration.captureResolution = .best   // Retina 不降采样
        configuration.showsCursor = false         // 不拍鼠标（跟着光标移动会出现大块无效变化）

        let ready = Prepared(filter: filter, configuration: configuration,
                             pixelSize: CGSize(width: pixelSize.width, height: pixelSize.height))
        prepared = ready
        return ready
    }
}
