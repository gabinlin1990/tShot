import Cocoa
import os

private let pinManagerLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴图管理：持有所有贴在屏幕上的图（每张一个 PinWindowController）。
/// 截图 / 长截图抓屏时通过 `windowNumbers` 把贴图窗口算进画面（而不是当自家窗口排除）。
final class PinManager {
    static let shared = PinManager()

    private var controllers: [PinWindowController] = []
    private var cascadeStep = 0

    private init() {}

    /// 当前所有贴图窗口的 CGWindowID
    var windowNumbers: [CGWindowID] {
        controllers.compactMap { $0.window?.windowNumber }.filter { $0 > 0 }.map { CGWindowID($0) }
    }

    /// 当前贴图数量
    var count: Int { controllers.count }

    /// 把一张图贴到屏幕上。
    /// - Parameters:
    ///   - image: 图像像素
    ///   - pointSize: 100% 时的显示尺寸（点）；<= 0 时按 1/2 像素尺寸兜底
    ///   - screenRect: 贴在屏幕上的位置（全局屏幕坐标，左下原点）；nil 时居中在当前鼠标所在屏（多张会错开）
    @discardableResult
    func pin(image: CGImage, pointSize: CGSize, near screenRect: CGRect? = nil) -> PinWindowController? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        var size = pointSize
        if size.width <= 0 || size.height <= 0 {
            size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        }

        // 比屏幕还大就等比缩到可见区域的 80%（作为 100% 基准，点「实际大小」也回到这个能放下的尺寸）
        let screenForPin = screen(containing: screenRect) ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screenForPin?.visibleFrame, visible.width > 0, visible.height > 0 {
            let fit = min(1, visible.width * 0.8 / max(size.width, 1), visible.height * 0.8 / max(size.height, 1))
            if fit < 1 {
                size = CGSize(width: size.width * fit, height: size.height * fit)
            }
        }

        let frame: CGRect
        if let screenRect {
            // 原位贴出：就在刚框选/刚截图的位置
            frame = CGRect(origin: screenRect.origin, size: size)
        } else {
            let centered = centerFrame(size: size, screen: screenForPin)
            let offset = CGFloat(cascadeStep % 8) * 20
            cascadeStep += 1
            frame = centered.offsetBy(dx: offset, dy: -offset)
        }

        let controller = PinWindowController(image: image, pointSize: size, frame: frame)
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.controllers.removeAll { $0 === controller }
        }
        controllers.append(controller)
        controller.present()
        pinManagerLogger.info("贴图：\(image.width)×\(image.height)px → \(Int(size.width))×\(Int(size.height))pt @ (\(Int(frame.minX)), \(Int(frame.minY)))")
        return controller
    }

    /// 关掉所有贴图
    func closeAll() {
        let all = controllers
        controllers.removeAll()
        for controller in all {
            controller.onClose = nil
            controller.close()
        }
    }

    // MARK: - 私有

    private func screen(containing rect: CGRect?) -> NSScreen? {
        guard let rect else { return nil }
        let probe = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(probe) }
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
    }

    private func centerFrame(size: CGSize, screen: NSScreen?) -> CGRect {
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(mouse) }
        let visible = (screen ?? mouseScreen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}
