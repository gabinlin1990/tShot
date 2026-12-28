import Cocoa
import os

private let pinManagerLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴图管理：持有所有贴在屏幕上的图（每张一个 PinWindowController）。
/// 截图 / 长截图抓屏时通过 `windowNumbers` 把贴图窗口算进画面（而不是当自家窗口排除）。
final class PinManager {
    static let shared = PinManager()

    private var controllers: [PinWindowController] = []
    private var cascadeStep = 0
    /// 每张贴图的稳定编号（菜单项靠它指定操作哪一张，删掉别的贴图也不会串号）
    private var nextID = 1

    private init() {}

    /// 当前所有贴图窗口的 CGWindowID
    var windowNumbers: [CGWindowID] {
        controllers.compactMap { $0.window?.windowNumber }.filter { $0 > 0 }.map { CGWindowID($0) }
    }

    /// 当前贴图数量
    var count: Int { controllers.count }

    /// 所有贴图的信息（状态栏「贴图」子菜单按这个列表显示），序号从 1 开始
    var summaries: [PinSummary] {
        controllers.enumerated().map { offset, controller in
            PinSummary(
                id: controller.id,
                index: offset + 1,
                pointSize: controller.pointSize,
                pixelSize: controller.pixelSize,
                frame: controller.frame,
                isClickThrough: controller.isClickThrough,
                opacity: controller.opacity
            )
        }
    }

    /// 有贴图正处在鼠标穿透状态（状态栏要提供「取消穿透」恢复入口）
    var hasClickThroughPin: Bool {
        controllers.contains { $0.isClickThrough }
    }

    /// 把一张图贴到屏幕上（贴图只留来源 + 窗口像素尺寸的显示图，不常驻解码后的整幅位图）。
    /// - Parameters:
    ///   - source: 原图来源（暂存文件 URL / 剪贴板 PNG 字节 / 临时未编码的图）
    ///   - pixelSize: 原图像素尺寸（不能从 source 现解 —— 只读元数据，不整幅解码）
    ///   - pointSize: 100% 时的显示尺寸（点）；<= 0 时按 `pixelSize / 屏倍率` 兜底
    ///   - screenRect: 贴在屏幕上的位置（全局屏幕坐标，左下原点）；nil 时居中在当前鼠标所在屏（多张会错开）
    @discardableResult
    func pin(source: PinImageSource, pixelSize: CGSize, pointSize: CGSize,
             near screenRect: CGRect? = nil) -> PinWindowController? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        // 目标屏先定出来：倍率跟着它走（以前用 NSScreen.main 会在鼠标所在屏 / 副屏 1x/2x 混用时算错点尺寸）
        let screenForPin = screen(containing: screenRect) ?? NSScreen.main ?? NSScreen.screens.first
        let scale = screenForPin?.backingScaleFactor ?? 2
        var size = pointSize
        if size.width <= 0 || size.height <= 0 {
            size = CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
        }

        // 比屏幕还大就等比缩到可见区域的 80%（作为 100% 基准，点「实际大小」也回到这个能放下的尺寸）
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

        let controller = PinWindowController(source: source, pixelSize: pixelSize, pointSize: size,
                                             backingScale: scale, frame: frame)
        controller.id = nextID
        nextID += 1
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.controllers.removeAll { $0 === controller }
        }
        // 用户调了不透明度 → 记住（下一张贴图沿用）
        controller.onOpacityChanged = { value in
            PinOpacity.save(value)
        }
        controllers.append(controller)
        // 新贴图沿用最后一张的不透明度（不写回 UserDefaults，值没变）
        controller.setOpacity(PinOpacity.load(), remember: false)
        controller.present()
        pinManagerLogger.info("贴图 #\(controller.id)：\(Int(pixelSize.width))×\(Int(pixelSize.height))px → \(Int(size.width))×\(Int(size.height))pt @ (\(Int(frame.minX)), \(Int(frame.minY)))")
        return controller
    }

    /// 把一张已解码的图贴到屏幕上（截图 / 长截图 / 文档编辑等「刚生成一张图」的入口用）。
    /// 内部走 `pin(source:pixelSize:pointSize:near:)`，来源先给 `.image`，随后在后台编码成 PNG 字节
    /// 再 `replaceSource(.data)` —— 编码完那份整幅位图就没人持有了。
    @discardableResult
    func pin(image: CGImage, pointSize: CGSize, near screenRect: CGRect? = nil) -> PinWindowController? {
        let pixelSize = CGSize(width: image.width, height: image.height)
        guard let controller = pin(source: .image(image), pixelSize: pixelSize,
                                   pointSize: pointSize, near: screenRect) else { return nil }
        // 只在编码这一处引用 image：编码完就放，不再有别的强引用
        DispatchQueue.global(qos: .utility).async { [weak controller] in
            guard let data = ScreenshotOutput.pngData(image) else {
                pinManagerLogger.error("贴图源编码失败，暂时继续持有未编码位图（\(Int(pixelSize.width))×\(Int(pixelSize.height))）")
                return
            }
            DispatchQueue.main.async {
                // 贴图已经关了就当没事发生（controller 释放，这份字节也跟着放掉）
                controller?.replaceSource(.data(data))
            }
        }
        return controller
    }

    /// 关掉指定的一张贴图（`id` 来自 `summaries`）
    func close(id: Int) {
        guard let controller = controllers.first(where: { $0.id == id }) else { return }
        // 先摘掉回调再关：避免 onClose 里再操作已经清掉的列表
        controller.onClose = nil
        controllers.removeAll { $0 === controller }
        controller.close()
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

    /// 开启 / 取消某张贴图的鼠标穿透（每张贴图独立记录状态）
    func setClickThrough(_ on: Bool, id: Int) {
        controllers.first { $0.id == id }?.setClickThrough(on)
    }

    /// 把所有贴图的鼠标穿透都取消（状态栏「取消全部穿透」恢复入口）
    func clearClickThrough() {
        for controller in controllers where controller.isClickThrough {
            controller.setClickThrough(false)
        }
    }

    /// 屏幕配置变化（插拔显示器 / 改分辨率 / 改缩放）：把所有贴图重新夹回现有屏幕的可见范围内，
    /// 避免贴图留在已不存在的屏幕坐标上再也看不到 / 拖不回来
    func screenParametersDidChange() {
        guard !controllers.isEmpty else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        for controller in controllers {
            controller.clampToVisibleScreens(screens)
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
