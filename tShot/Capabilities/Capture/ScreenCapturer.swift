import Cocoa
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound
    case windowNotFound
    case captureFailed(String)
    case cropFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return L10n.t("没有找到对应的显示器。", "No matching display found.")
        case .windowNotFound:
            return L10n.t("没有找到对应的窗口。", "No matching window found.")
        case .captureFailed(let message):
            return L10n.t("截屏失败：%@", "Capture failed: %@", String(describing: (message)))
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
    /// 列一次系统可共享内容（枚举系统窗口较贵）：多屏冻结抓取只调一次，逐屏复用同一份快照。
    static func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 抓取整块屏幕（冻结画面）。
    /// 遮罩显示前先调这个；之后遮罩窗口里画的就是这张不透明图片，底下没有任何真实窗口。
    /// - Parameter includingOwnWindowNumbers: 自家窗口里要算进画面的那些（贴图窗口）：
    ///   默认排除全部自家窗口（遮罩/控制条/提示等不入画），贴图窗口要能被二次截图框进去就传它们的 windowNumber。
    /// - Parameter showsCursor: 是否把系统光标画进画面（设置 → 截图「截图包含鼠标指针」，默认关 = 与旧版一致）。
    ///   走 SCStreamConfiguration.showsCursor，不需要额外权限；录屏的光标开关是独立设置，互不影响。
    /// - Parameter includesOwnWindows: 是否把自家 App 的普通窗口也抓进画面（截图 / 取色 = true：设置 / 历史 / 更新说明等
    ///   自己也要能截；录屏 / 录屏选区 = false：要隐藏控制条 / 红框等自家浮窗，且录制本身也排除自家 App）。
    /// - Parameter shareableContent: 已经列好的系统可共享内容（多屏批量抓取时复用；nil = 现列一次）。
    static func captureFullScreen(_ screen: NSScreen,
                                  includingOwnWindowNumbers: Set<CGWindowID> = [],
                                  showsCursor: Bool = false,
                                  includesOwnWindows: Bool = false,
                                  shareableContent: SCShareableContent? = nil) async throws -> CGImage {
        let content: SCShareableContent
        if let shareableContent {
            content = shareableContent
        } else {
            content = try await Self.shareableContent()
        }

        guard let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }

        let ownWindows: [SCWindow]
        if includesOwnWindows {
            // 截图 / 取色：自家普通窗口（设置 / 历史 / 更新说明 / OCR 结果等）照常入画——自己的界面也要能截
            ownWindows = []
        } else {
            // 录屏 / 录屏选区：把自家 App 的窗口从画面里排除（状态栏图标 / 控制条 / 红框等）；贴图窗口例外，照常入画
            let exclusion = OwnWindowExclusion(
                listedWindowIDs: OwnWindowListing.onScreenWindowIDs(),
                ownBundleID: Bundle.main.bundleIdentifier
            )
            ownWindows = content.windows.filter { window in
                guard !includingOwnWindowNumbers.contains(window.windowID) else { return false }
                return exclusion.excludes(windowID: window.windowID,
                                          bundleID: window.owningApplication?.bundleIdentifier)
            }
        }

        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        // SCDisplay.width/height 是**点**（日志实测 1920×1080 点 @2x 的屏 width=1920），
        // 必须乘 pointPixelScale（= 2）才是原生像素 3840×2160；直接拿点当像素会把 1x 图拉大全屏发糊。
        var pixelScale = CGFloat(filter.pointPixelScale)
        if !(pixelScale > 0) || !pixelScale.isFinite { pixelScale = screen.backingScaleFactor }
        let pixelSize = CaptureGeometry.capturePixelSize(
            pointSize: CGSize(width: display.width, height: display.height),
            pixelScale: pixelScale
        )
        let config = SCStreamConfiguration()
        config.width = pixelSize.width
        config.height = pixelSize.height
        config.captureResolution = .best  // Retina 不降采样
        config.showsCursor = showsCursor  // 默认不拍鼠标；设置里开了「截图包含鼠标指针」才拍

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 多屏「冻结画面」批量抓取（选区截图 / 录屏选区共用）：
    /// - `SCShareableContent` 只列一次（原来每块屏各列一次）；
    /// - 各屏并发调 `SCScreenshotManager.captureImage`；
    /// - 每块图拿到后立刻生成原始分辨率快照（mmap 存像素，遮罩直接按原生像素显示），
    ///   返回顺序与 `NSScreen.screens` 一致；调用方拿到即可铺遮罩。
    static func captureFrozenScreens(
        includingOwnWindowNumbers: Set<CGWindowID> = [],
        showsCursor: Bool = false,
        includesOwnWindows: Bool = false
    ) async throws -> [(screen: NSScreen, snapshot: ScreenSnapshot)] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }
        let content = SendableShareableContent(content: try await shareableContent())
        let ownWindowIDs = includingOwnWindowNumbers
        return try await withThrowingTaskGroup(of: CapturedScreen.self) { group in
            for (index, screen) in screens.enumerated() {
                let boxedScreen = SendableScreen(screen: screen)
                group.addTask {
                    let image = try await captureFullScreen(
                        boxedScreen.screen,
                        includingOwnWindowNumbers: ownWindowIDs,
                        showsCursor: showsCursor,
                        includesOwnWindows: includesOwnWindows,
                        shareableContent: content.content
                    )
                    guard let snapshot = ScreenSnapshot(image: image) else {
                        throw CaptureError.encodeFailed
                    }
                    return CapturedScreen(index: index, screen: boxedScreen.screen, snapshot: snapshot)
                }
            }
            var items: [CapturedScreen] = []
            items.reserveCapacity(screens.count)
            for try await item in group { items.append(item) }
            return items.sorted { $0.index < $1.index }.map { (screen: $0.screen, snapshot: $0.snapshot) }
        }
    }

    /// 并发抓取时跨 TaskGroup 边界的结果包装（返回调用方后只在主线程使用）
    private struct CapturedScreen: @unchecked Sendable {
        let index: Int
        let screen: NSScreen
        let snapshot: ScreenSnapshot
    }

    private struct SendableScreen: @unchecked Sendable {
        let screen: NSScreen
    }

    private struct SendableShareableContent: @unchecked Sendable {
        let content: SCShareableContent
    }

    /// 抓取单个窗口（窗口截图入口用）。
    /// 用 `SCContentFilter(desktopIndependentWindow:)` 只抓这一个窗口：其它窗口 / 桌面 / 菜单栏都不入画，
    /// 也不含鼠标指针（`showsCursor = false`，与整屏抓取口径一致）。
    /// - Parameters:
    ///   - windowID: CGWindowList 里的窗口号（`WindowCapturePicker` 挑出的最前面普通窗口）
    ///   - pointSize: 窗口 frame 的点大小 —— 输出像素 = 点大小 × 该窗口的 `pointPixelScale`；
    ///     实际像素尺寸以返回的 CGImage 为准（Retina 通常 2x）
    static func captureWindow(windowID: CGWindowID, pointSize: CGSize) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }

        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)

        let scale = CGFloat(filter.pointPixelScale)
        let factor = scale > 0 ? scale : 1
        let config = SCStreamConfiguration()
        config.width = max(Int((pointSize.width * factor).rounded()), 1)
        config.height = max(Int((pointSize.height * factor).rounded()), 1)
        config.captureResolution = .best   // Retina 不降采样
        config.showsCursor = false         // 不拍鼠标

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 多窗口截图用：一次列 `SCShareableContent`，按窗口号逐个抓完整窗口（独立抓取，被遮挡也完整）。
    /// 返回 窗口号 → 完整窗口抓图；窗口不存在 / 抓取失败抛错。
    struct WindowCaptureRequest {
        let windowID: CGWindowID
        let pointSize: CGSize
    }

    static func captureWindows(_ requests: [WindowCaptureRequest]) async throws -> [CGWindowID: CGImage] {
        guard !requests.isEmpty else { return [:] }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
        var images: [CGWindowID: CGImage] = [:]
        for request in requests {
            guard let window = content.windows.first(where: { $0.windowID == request.windowID }) else {
                throw CaptureError.windowNotFound
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let factor = scale > 0 ? scale : 1
            let config = SCStreamConfiguration()
            config.width = max(Int((request.pointSize.width * factor).rounded()), 1)
            config.height = max(Int((request.pointSize.height * factor).rounded()), 1)
            config.captureResolution = .best   // Retina 不降采样
            config.showsCursor = false         // 不拍鼠标
            do {
                images[request.windowID] = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                                     configuration: config)
            } catch {
                throw CaptureError.captureFailed(error.localizedDescription)
            }
        }
        return images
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

/// 长截图抓帧的「选区 filter + 流 / 截图配置」共用品：
/// 轮询抓帧（`ScreenRegionCapturer`）与流式抓帧（`ScreenRegionStreamCapturer`）都由
/// `ScreenRegionCapturer.preparePlan` 建同一份 plan，保证两条路径的排除窗口 / 尺寸 / 像素口径一致。
struct ScreenRegionCapturePlan {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
    /// 选区像素尺寸（= 选区点数 × 缩放，取偶）
    let pixelSize: CGSize
}

/// 连续抓「同一块选区」的抓帧源（长截图用）。
/// 比每帧都调 `ScreenCapturer.captureFullScreen` 快得多，因为它：
/// 1. 把 SCContentFilter（要用 SCShareableContent 枚举系统里所有窗口，很贵）缓存起来，不再每帧重建；
/// 2. 用 `sourceRect` 只抓选区那一块（像素量按选区面积算，不是整屏），省掉整屏像素拷贝；
/// 3. 万一系统忽略了 sourceRect（拿回来的是整屏），按尺寸兜底再裁一次，保证交给拼接的一定是选区画面。
///
/// 自家 App 的窗口照旧排除，贴图窗口（`includingOwnWindowNumbers`）照常入画 —— 与整屏抓帧口径一致。
final class ScreenRegionCapturer {
    private let screen: NSScreen
    private let selection: CGRect
    private let includingOwnWindowNumbers: Set<CGWindowID>
    /// 额外必须排除的自家窗口号（比如刚创建、CGWindowList 还没同步的选区边框遮罩/预览面板）
    private let excludingOwnWindowNumbers: Set<CGWindowID>
    /// 是否拍鼠标指针。长截图**始终不拍**（默认关）：滚动拼接靠逐帧比对，
    /// 每帧位置相对画面乱跑的光标会被当成「新内容」，留下重影 / 错位；
    /// 参数留着是为了口径统一（与 `captureFullScreen` 同签名），别在长截图里打开。
    private let showsCursor: Bool
    private var prepared: ScreenRegionCapturePlan?

    init(screen: NSScreen,
         selection: CGRect,
         includingOwnWindowNumbers: Set<CGWindowID> = [],
         excludingOwnWindowNumbers: Set<CGWindowID> = [],
         showsCursor: Bool = false) {
        self.screen = screen
        self.selection = selection
        self.includingOwnWindowNumbers = includingOwnWindowNumbers
        self.excludingOwnWindowNumbers = excludingOwnWindowNumbers
        self.showsCursor = showsCursor
    }

    /// 首帧边框自检是否已做过（每会话一次）
    private var didCheckFirstFrame = false

    /// 抓一帧选区画面（像素尺寸 = 选区点数 × backingScaleFactor）
    func capture() async throws -> CGImage {
        do {
            let first = try await grab(try await preparation())
            if !didCheckFirstFrame {
                didCheckFirstFrame = true
                // 首帧边缘若带自家选区边框蓝线（排除窗口没生效：SCK 窗口清单滞后 / 遮罩被采到）→
                // 丢掉这帧、重建 filter（这时 SCK 已能看到浮窗）再抓一次；仍命中也只能认了
                if ScreenRegionCapturer.hasOwnBorderEdge(first) {
                    prepared = nil
                    return try await grab(try await preparation())
                }
            }
            return first
        } catch {
            // 屏幕配置变了 / 流被系统收回：丢掉缓存下次重建，并把错误交给上层显示
            prepared = nil
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    /// 按已备好的 filter/配置抓一帧；sourceRect 没生效（拿回来的是整屏）就按选区裁
    private func grab(_ ready: ScreenRegionCapturePlan) async throws -> CGImage {
        let image = try await SCScreenshotManager.captureImage(contentFilter: ready.filter,
                                                              configuration: ready.configuration)
        if CGFloat(image.width) == ready.pixelSize.width, CGFloat(image.height) == ready.pixelSize.height {
            return image
        }
        return try ScreenCapturer.crop(image, screen: screen, globalRect: selection)
    }

    /// 选区画面四边是否带「自家选区边框蓝」：边框色 sRGB (0.25, 0.62, 1.0) ≈ (64,158,255)，
    /// 沿四边各均匀抽 24 点看最外 2 像素，某条边 ≥60% 命中即认为边框被采进了选区。
    /// （正常情况边框画在选区外 1pt，不该命中；真内容刚好整条蓝线时最多多抓一次，无副作用）
    static func hasOwnBorderEdge(_ image: CGImage) -> Bool {
        guard image.width >= 8, image.height >= 8,
              let buffer = PixelBuffer(cgImage: image) else { return false }
        let w = buffer.width, h = buffer.height
        let pixels = buffer.pixels
        func isBorderBlue(at offset: Int) -> Bool {
            guard offset + 2 < pixels.count else { return false }
            let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
            return abs(r - 64) <= 40 && abs(g - 158) <= 40 && abs(b - 255) <= 36
        }
        let samples = 24
        func edgeRatio(_ indexAt: (Int) -> Int) -> Double {
            var hit = 0
            for s in 0..<samples where isBorderBlue(at: indexAt(s) * 4) { hit += 1 }
            return Double(hit) / Double(samples)
        }
        for k in 0..<2 {
            let top = edgeRatio { s in k * w + s * (w - 1) / (samples - 1) }
            let bottom = edgeRatio { s in (h - 1 - k) * w + s * (w - 1) / (samples - 1) }
            let left = edgeRatio { s in s * (h - 1) / (samples - 1) * w + k }
            let right = edgeRatio { s in s * (h - 1) / (samples - 1) * w + (w - 1 - k) }
            if max(top, bottom, left, right) >= 0.6 { return true }
        }
        return false
    }

    /// 拉 SCShareableContent，等「显式要排除的自家窗口」都被 SCK 列到（上限 0.3s）：
    /// CGWindowList 已上屏 ≠ SCK 窗口清单已同步，列表没列到就建 filter 会漏排除，整轮长截图缓存沿用带边框画面。
    static func shareableContentWaitingForOwnWindows(excluding ownWindows: Set<CGWindowID>,
                                                     timeout: TimeInterval = 0.3) async throws -> SCShareableContent {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            } catch {
                throw CaptureError.captureFailed(error.localizedDescription)
            }
            if ownWindows.isEmpty { return content }
            let listed = Set(content.windows.map(\.windowID))
            if ownWindows.isSubset(of: listed) || Date() >= deadline { return content }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }

    /// 构建选区 filter + 配置（轮询抓帧缓存它；流式抓帧建流前调一次）：
    /// - 等自家浮窗被 SCK 列出来（`shareableContentWaitingForOwnWindows`）；
    /// - 排除自家 App 的窗口（显式浮窗 ID ∪ CGWindowList PID ∪ bundleID 兜底），贴图窗口照常入画；
    /// - `sourceRect` 只抓选区、`captureResolution = .best`、默认不拍鼠标（长截图恒不拍）。
    static func preparePlan(screen: NSScreen,
                            selection: CGRect,
                            includingOwnWindowNumbers: Set<CGWindowID> = [],
                            excludingOwnWindowNumbers: Set<CGWindowID> = [],
                            showsCursor: Bool = false) async throws -> ScreenRegionCapturePlan {
        guard let displayID = screen.displayID else { throw CaptureError.displayNotFound }
        let content = try await shareableContentWaitingForOwnWindows(excluding: excludingOwnWindowNumbers)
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
        configuration.showsCursor = showsCursor   // 默认不拍鼠标（跟着光标移动会出现大块无效变化）

        return ScreenRegionCapturePlan(filter: filter, configuration: configuration,
                                       pixelSize: CGSize(width: pixelSize.width, height: pixelSize.height))
    }

    private func preparation() async throws -> ScreenRegionCapturePlan {
        if let prepared { return prepared }
        let plan = try await Self.preparePlan(screen: screen, selection: selection,
                                              includingOwnWindowNumbers: includingOwnWindowNumbers,
                                              excludingOwnWindowNumbers: excludingOwnWindowNumbers,
                                              showsCursor: showsCursor)
        prepared = plan
        return plan
    }
}
