import Cocoa
import UniformTypeIdentifiers
import os

private let pinLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴在屏幕上的一张图（无边框浮动面板）：
/// - 拖动任意位置移动；四角拖拽等比缩放；滚轮以鼠标为锚缩放
/// - 右键菜单：复制 / 保存为… / 实际大小（100%）/ 不透明度 / 鼠标穿透 / 关闭
/// - 键盘（点一下贴图后）：Esc 关闭、⌘C 复制、⌘S 保存、方向键微调（Shift 10 点）、`[` / `]` 调不透明度
final class PinWindowController: NSWindowController, NSWindowDelegate {
    /// PinManager 分配的稳定编号：状态栏「贴图」菜单靠它指定操作哪一张
    var id: Int = 0
    /// 原图来源：压缩字节 / 文件位置 / 临时未编码的图 —— 不常驻解码后的整幅位图
    private(set) var source: PinImageSource
    /// 原图像素尺寸（状态栏菜单 / 无障碍标签用）
    let pixelSize: CGSize
    /// 100% 时的显示尺寸（点）
    let pointSize: CGSize
    /// 当前窗口像素尺寸的降采样显示图（不缓存、不落盘；缩放停下后再按新尺寸重算）
    private(set) var displayImage: CGImage?
    /// 窗口关了以后回调（PinManager 用它把 controller 移出列表）
    var onClose: (() -> Void)?
    /// 用户调了不透明度（记住最后一张的不透明度，新贴图沿用它）
    var onOpacityChanged: ((CGFloat) -> Void)?

    private let pinView: PinView
    /// 改窗口尺寸后的显示图重算排队（~0.12s 防抖）
    private var resizeWorkItem: DispatchWorkItem?
    /// 显示图重算的世代号：只有最新一次的结果才准落到 `pinView` 上（防止慢的旧解码盖掉新图）
    private var displayToken = 0
    /// 当前 `displayImage` 是按哪个 `maxPixel` 解的（相同就跳过重算）
    private var displayMaxPixel = 0
    /// 显示图的解码 / 降采样队列（串行，不卡主线程拖动）
    private static let displayQueue = DispatchQueue(label: "tShot.pin.display", qos: .userInitiated)

    init(source: PinImageSource, pixelSize: CGSize, pointSize: CGSize, backingScale: CGFloat, frame: CGRect) {
        self.source = source
        self.pixelSize = pixelSize
        self.pointSize = pointSize
        self.pinView = PinView(frame: CGRect(origin: .zero, size: frame.size))

        let panel = PinPanel(contentRect: frame)
        let maxPixel = Self.displayMaxPixel(for: pointSize, backingScale: backingScale, pixelSize: pixelSize)
        displayMaxPixel = maxPixel
        let initial = source.image(maxPixel: maxPixel)
        displayImage = initial
        super.init(window: panel)

        pinView.displayImage = initial
        pinView.pixelSize = pixelSize
        pinView.baseSize = pointSize
        pinView.onCopy = { [weak self] in self?.copyImage() }
        pinView.onSave = { [weak self] in self?.saveImage() }
        pinView.onClose = { [weak self] in self?.close() }
        pinView.onOpacityChanged = { [weak self] value in self?.onOpacityChanged?(value) }
        pinView.onToggleClickThrough = { [weak self] in
            guard let self else { return }
            self.setClickThrough(!self.isClickThrough)
        }
        panel.contentView = pinView
        panel.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 显示图（按窗口像素尺寸降采样）

    /// 换掉原图来源（PinManager 把临时 `.image` 来源在后台编码成 PNG 后换成 `.data`）；
    /// 显示图不动 —— 屏幕上那张已经按窗口像素尺寸降采样好了。
    func replaceSource(_ source: PinImageSource) {
        self.source = source
    }

    /// 当前窗口需要的显示图长边像素：窗口点尺寸 × 屏幕倍率，封顶到原图像素尺寸（不放大，超过原图就按原图）
    private static func displayMaxPixel(for size: CGSize, backingScale: CGFloat, pixelSize: CGSize) -> Int {
        let scale = backingScale > 0 ? backingScale : 2
        let wanted = Int((max(size.width, size.height) * scale).rounded())
        let ceiling = Int(max(pixelSize.width, pixelSize.height).rounded())
        let pixel = ceiling > 0 ? min(wanted, ceiling) : wanted
        return max(1, pixel)
    }

    /// 显示到屏幕上（不抢当前 App 焦点，只在最前）+ 轻微淡入
    func present() {
        guard let window else { return }
        window.orderFrontRegardless()
        PanelStyle.fadeIn(window)
    }

    // MARK: - 状态（不透明度 / 鼠标穿透）

    /// 当前不透明度（0.2 ~ 1.0）
    var opacity: CGFloat { pinView.opacity }

    /// 鼠标穿透中：窗口不接收鼠标事件（点不到，只能从状态栏「贴图」菜单恢复）
    var isClickThrough: Bool { window?.ignoresMouseEvents ?? false }

    /// 设置不透明度：作用在 panel.alphaValue 上（图 + 细边框一起淡），并通知外部记住
    func setOpacity(_ value: CGFloat, remember: Bool = true) {
        pinView.applyOpacity(value, notify: remember)
    }

    /// 鼠标穿透开关。开启后 `ignoresMouseEvents = true`：点不到也拖不动
    /// （不透明度保持不变），恢复入口在状态栏「贴图」菜单里。每张贴图各自独立记录。
    func setClickThrough(_ on: Bool) {
        window?.ignoresMouseEvents = on
        pinView.isClickThrough = on
    }

    /// 当前窗口在屏幕上的位置（全局屏幕坐标，点）
    var frame: CGRect { window?.frame ?? .zero }

    // MARK: - 屏幕配置变化（分辨率 / 缩放 / 插拔显示器）

    /// 把贴图窗口拉回现有屏幕的可见范围内：
    /// 优先留在包含窗口中心 / 交集最大的屏（该屏被拔掉时搬到离窗口中心最近的屏）；
    /// 比目标屏可见区还大就等比缩到放得下，再把原点夹进可见区（宁可挪位置也不能让贴图落到屏幕外点不到）。
    func clampToVisibleScreens(_ screens: [NSScreen] = NSScreen.screens) {
        guard let window, let target = Self.targetScreen(for: window.frame, in: screens) else { return }
        let clamped = Self.clampedFrame(window.frame, into: target.visibleFrame)
        if clamped != window.frame {
            window.setFrame(clamped, display: true)
        }
    }

    /// 为贴图窗口挑目标屏：包含窗口中心的屏 > 交集面积最大的屏 > 离窗口中心最近的屏
    static func targetScreen(for frame: CGRect, in screens: [NSScreen]) -> NSScreen? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let containing = screens.first(where: { $0.frame.contains(center) }) { return containing }
        func intersectionArea(_ screen: NSScreen) -> CGFloat {
            let inter = screen.frame.intersection(frame)
            return inter.isNull ? 0 : max(0, inter.width) * max(0, inter.height)
        }
        if let best = screens.max(by: { intersectionArea($0) < intersectionArea($1) }), intersectionArea(best) > 0 {
            return best
        }
        func distanceSquared(_ screen: NSScreen) -> CGFloat {
            let dx = center.x - screen.frame.midX
            let dy = center.y - screen.frame.midY
            return dx * dx + dy * dy
        }
        return screens.min { distanceSquared($0) < distanceSquared($1) }
    }

    /// 把窗口 frame 夹进屏幕可见区：尺寸超出就等比缩小（保持长宽比），再把原点夹进可见区
    static func clampedFrame(_ frame: CGRect, into visible: CGRect) -> CGRect {
        guard frame.width > 0, frame.height > 0, visible.width > 0, visible.height > 0 else { return frame }
        var result = frame
        let fit = min(1, visible.width / frame.width, visible.height / frame.height)
        if fit < 1 {
            let size = CGSize(width: frame.width * fit, height: frame.height * fit)
            result = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                            width: size.width, height: size.height)
        }
        let maxX = max(visible.maxX - result.width, visible.minX)
        let maxY = max(visible.maxY - result.height, visible.minY)
        result.origin.x = min(max(result.minX, visible.minX), maxX)
        result.origin.y = min(max(result.minY, visible.minY), maxY)
        return result
    }

    // MARK: - 动作

    /// 复制到剪贴板：临时按全分辨率解一份，编码完就放（贴图本身只留显示图）
    private func copyImage() {
        let source = self.source
        let size = pixelSize
        Task { @MainActor [weak self] in
            // 整幅解码放后台：4K / 5K 要几十毫秒，别卡住点下 ⌘C 的主线程
            let image = await Self.decodeFullImage(source)
            guard let image else {
                pinLogger.error("贴图复制失败：无法从来源解码原图（\(Int(size.width))×\(Int(size.height))）")
                return
            }
            do {
                _ = try await ScreenshotOutput.copyToPasteboardAsync(image)
                pinLogger.info("贴图已复制到剪贴板: \(image.width)×\(image.height)")
            } catch {
                self?.showError(title: L10n.t("复制失败", "Copy failed"), error: error)
            }
        }
    }

    /// 整幅解码（复制 / 保存要全分辨率时用）：放后台队列解，不占主线程
    private static func decodeFullImage(_ source: PinImageSource) async -> CGImage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: source.image(maxPixel: 0))
            }
        }
    }

    private func saveImage() {
        let panel = NSSavePanel()
        panel.title = L10n.t("保存贴图", "Save Pinned Image")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(
            template: OutputPreferencesStore.load().fileNameTemplate
        )
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            guard let image = source.image(maxPixel: 0) else {
                pinLogger.error("贴图保存失败：无法从来源解码原图（\(Int(self.pixelSize.width))×\(Int(self.pixelSize.height))）")
                return
            }
            do {
                try ScreenshotOutput.writePNG(image, to: url)
                pinLogger.info("贴图已保存到: \(url.path, privacy: .private)（\(Int(self.pixelSize.width))×\(Int(self.pixelSize.height))）")
            } catch {
                showError(title: L10n.t("保存失败", "Save failed"), error: error)
            }
        }
    }

    private func showError(title: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }

    // MARK: - NSWindowDelegate

    /// 窗口尺寸变了（拖拽四角 / 滚轮缩放 / 实际大小 / 换显示器）：防抖后按新的窗口像素尺寸重算显示图
    func windowDidResize(_ notification: Notification) {
        scheduleDisplayImageUpdate()
    }

    /// 排一次显示图重算（~0.12s 防抖）：连续拖动过程中旧图继续用（draw 会缩放到 `bounds` 填满，
    /// 稍微糊一下可以接受），停下来再解一张刚好够用的
    private func scheduleDisplayImageUpdate() {
        resizeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.updateDisplayImage()
        }
        resizeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 按当前窗口尺寸重算显示图：主线程读 `pinView.bounds` 与窗口倍率，解码放串行后台队列
    private func updateDisplayImage() {
        resizeWorkItem = nil
        guard let window else { return }
        let bounds = pinView.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let maxPixel = Self.displayMaxPixel(for: bounds,
                                            backingScale: window.backingScaleFactor,
                                            pixelSize: pixelSize)
        // 需要的像素尺寸没变（比如 100% 缩到 90% 仍在同一档）→ 不重解
        guard maxPixel != displayMaxPixel else { return }
        let previous = displayMaxPixel
        displayMaxPixel = maxPixel
        displayToken += 1
        let token = displayToken
        let source = self.source
        Self.displayQueue.async { [weak self] in
            let image = source.image(maxPixel: maxPixel)
            DispatchQueue.main.async {
                guard let self, self.displayToken == token else { return }
                guard let image else {
                    // 解码失败：把上次的 maxPixel 记回去，下次尺寸变化还能重试
                    self.displayMaxPixel = previous
                    return
                }
                self.displayImage = image
                self.pinView.displayImage = image
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        // 关窗后不再重算显示图：撤掉排队的重算，递增 token 让在途的降采样结果落地时被丢掉
        resizeWorkItem?.cancel()
        resizeWorkItem = nil
        displayToken += 1
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 贴图窗口：无边框、浮动层（浮在普通窗口之上）、能接键盘
private final class PinPanel: NSPanel {
    /// 贴图窗口层级：`.floating`(3) 往上抬 1 级。
    /// - 够盖住别的 App 的浮动面板（画中画之类）和全屏 App：原生全屏窗口在它自己的 Space 里
    ///   仍然是普通层级，配上 `.canJoinAllSpaces` + `.fullScreenAuxiliary` 就能浮在全屏 App 之上；
    /// - 远低于 Dock(20) / 菜单栏(24) / 系统弹窗与保存面板(101+) / 截图遮罩(1000)，
    ///   所以贴图不会压住菜单栏和系统面板（保存贴图的 NSSavePanel 也照常盖在贴图上面）。
    static let panelLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: Self.panelLevel)
        isMovable = false
        isMovableByWindowBackground = false
    }
}

/// 贴图内容视图：画图 + 细边框、拖动/四角等比缩放/滚轮缩放、右键菜单、键盘
private final class PinView: NSView {
    /// 当前窗口像素尺寸的降采样显示图
    var displayImage: CGImage? { didSet { needsDisplay = true } }
    /// 原图像素尺寸（VoiceOver 标签报它，不报显示图的尺寸）
    var pixelSize: CGSize = .zero
    /// 100% 时的显示尺寸（点）
    var baseSize: CGSize = .zero
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?
    /// 不透明度变了（右键菜单 / [ ] 快捷键）
    var onOpacityChanged: ((CGFloat) -> Void)?
    /// 右键菜单里点了「鼠标穿透」开关
    var onToggleClickThrough: (() -> Void)?

    /// 不透明度（0.2 ~ 1.0）：直接作用在 panel.alphaValue 上
    var opacity: CGFloat = 1 {
        didSet { window?.alphaValue = opacity }
    }
    /// 当前是否鼠标穿透中（只用于右键菜单里的勾选状态）
    var isClickThrough = false {
        didSet { window?.ignoresMouseEvents = isClickThrough }
    }
    /// 临时数值 HUD（缩放百分比 / 不透明度），1.2s 后自动消失
    private var hudText: String?
    private var hudWorkItem: DispatchWorkItem?

    /// 设置不透明度：夹到合法范围；真的变了才通知外部（避免重复写 UserDefaults）
    func applyOpacity(_ value: CGFloat, notify: Bool) {
        let clamped = PinOpacity.clamped(value)
        guard clamped != opacity else { return }
        opacity = clamped
        if notify {
            onOpacityChanged?(clamped)
            showHUD(String(format: "%.0f%%", clamped * 100))
        }
    }

    /// 显示临时百分比 HUD（缩放 / 不透明度共用）
    private func showHUD(_ text: String) {
        hudText = text
        hudWorkItem?.cancel()
        needsDisplay = true
        let work = DispatchWorkItem { [weak self] in
            self?.hudText = nil
            self?.hudWorkItem = nil
            self?.needsDisplay = true
        }
        hudWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private enum Corner {
        case bottomLeft, bottomRight, topLeft, topRight
        var isRight: Bool { self == .bottomRight || self == .topRight }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    private enum DragMode {
        case none
        case move
        case resize(Corner)
    }

    private var dragMode: DragMode = .none
    private var mouseDownScreenPoint: CGPoint = .zero
    private var frameAtMouseDown: CGRect = .zero
    private var hoveredCorner: Corner?
    private var hoverTrackingArea: NSTrackingArea?

    private let cornerHitSize: CGFloat = 14
    private let minSide: CGFloat = 32

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // 中间区域（非四角）提示可拖动移动
        let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
        let body = bounds.insetBy(dx: s, dy: s)
        if body.width > 0, body.height > 0 {
            addCursorRect(body, cursor: .openHand)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let corner = corner(at: convert(event.locationInWindow, from: nil))
        if corner != hoveredCorner {
            hoveredCorner = corner
            needsDisplay = true
            if case .none = dragMode {
                (corner == nil ? NSCursor.openHand : NSCursor.arrow).set()
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredCorner != nil {
            hoveredCorner = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let displayImage else { return }

        // 图按统一面板圆角裁切（与工具栏 / 通知一致）
        let palette = PanelStyle.currentPalette
        let panelPath = PanelStyle.panelPath(in: bounds, borderWidth: palette.borderWidth)
        NSGraphicsContext.saveGraphicsState()
        panelPath.addClip()
        // 显示图按窗口像素尺寸降采样过，直接画进 bounds（非 flipped 视图方向正确）；
        // 拖动缩放期间尺寸没跟上，也让 CG 高插值缩放到填满
        if let context = NSGraphicsContext.current?.cgContext {
            context.interpolationQuality = .high
            context.draw(displayImage, in: bounds)
        }
        NSGraphicsContext.restoreGraphicsState()

        // 细边框：白底截图贴在白页面上也能看出边界（外深 + 统一面板亮边）
        NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
        let outer = PanelStyle.panelPath(in: bounds, cornerRadius: PanelStyle.cornerRadius + 1,
                                         borderWidth: palette.borderWidth)
        outer.lineWidth = 1
        outer.stroke()
        palette.borderColor.setStroke()
        panelPath.lineWidth = palette.borderWidth
        panelPath.stroke()

        // 四角悬停：画一个白色角标（配深色描边，深浅底图都看得清），提示可拖拽缩放
        if let hoveredCorner {
            let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
            let inset: CGFloat = 3
            let length = max(5, min(12, s - 2))
            let x = hoveredCorner.isRight ? bounds.width - inset : inset
            let y = hoveredCorner.isTop ? bounds.height - inset : inset
            let dx: CGFloat = hoveredCorner.isRight ? -length : length
            let dy: CGFloat = hoveredCorner.isTop ? -length : length
            let path = NSBezierPath()
            path.move(to: CGPoint(x: x + dx, y: y))
            path.line(to: CGPoint(x: x, y: y))
            path.line(to: CGPoint(x: x, y: y + dy))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor(calibratedWhite: 0, alpha: 0.55).setStroke()
            path.lineWidth = 3.5
            path.stroke()
            NSColor(calibratedWhite: 1, alpha: 0.95).setStroke()
            path.lineWidth = 1.75
            path.stroke()
        }

        // 临时数值 HUD：底部居中小胶囊（图很小的时候自动缩字号/宽度）
        if let hudText, bounds.width >= 24, bounds.height >= 20 {
            let padding: CGFloat = 6
            let fontSize: CGFloat = bounds.width < 70 ? 8 : 10.5
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = (hudText as NSString).size(withAttributes: attrs)
            let bubbleW = min(textSize.width + padding * 2, max(bounds.width - 4, 0))
            let bubbleH = min(textSize.height + 5, max(bounds.height - 4, 0))
            let bubbleRect = CGRect(x: bounds.midX - bubbleW / 2, y: 3, width: bubbleW, height: bubbleH)
            let bubblePath = NSBezierPath(roundedRect: bubbleRect, xRadius: 5, yRadius: 5)
            NSColor(calibratedWhite: 0.06, alpha: 0.82).setFill()
            bubblePath.fill()
            NSColor(calibratedWhite: 1, alpha: 0.22).setStroke()
            bubblePath.lineWidth = 1
            bubblePath.stroke()
            (hudText as NSString).draw(in: CGRect(x: bubbleRect.minX + 2, y: bubbleRect.midY - textSize.height / 2,
                                                  width: bubbleRect.width - 4, height: textSize.height),
                                       withAttributes: attrs)
        }
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = convert(event.locationInWindow, from: nil)
        mouseDownScreenPoint = NSEvent.mouseLocation
        frameAtMouseDown = window?.frame ?? frame
        if let corner = corner(at: point) {
            dragMode = .resize(corner)
        } else {
            dragMode = .move
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - mouseDownScreenPoint.x
        let dy = now.y - mouseDownScreenPoint.y
        switch dragMode {
        case .none:
            break
        case .move:
            window?.setFrameOrigin(CGPoint(x: frameAtMouseDown.minX + dx, y: frameAtMouseDown.minY + dy))
        case .resize(let corner):
            resizeByDrag(corner: corner, dx: dx, dy: dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
        hoveredCorner = corner(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
        (hoveredCorner == nil ? NSCursor.openHand : NSCursor.arrow).set()
    }

    /// 四角拖拽：以对角为锚等比缩放（水平/垂直位移取影响更大的那个）
    private func resizeByDrag(corner: Corner, dx: CGFloat, dy: CGFloat) {
        guard let window, baseSize.width > 0, baseSize.height > 0 else { return }
        let base = frameAtMouseDown
        let aspect = baseSize.width / baseSize.height

        let widthDeltaFromX = corner.isRight ? dx : -dx
        let widthDeltaFromY = (corner.isTop ? dy : -dy) * aspect
        let widthDelta = abs(widthDeltaFromX) >= abs(widthDeltaFromY) ? widthDeltaFromX : widthDeltaFromY

        var newWidth = base.width + widthDelta
        let minWidth = max(minSide, minSide * aspect)
        newWidth = max(newWidth, minWidth)
        var newHeight = newWidth / aspect
        if newHeight < minSide {
            newHeight = minSide
            newWidth = newHeight * aspect
        }

        var newFrame = base
        newFrame.origin.x = corner.isRight ? base.minX : base.maxX - newWidth
        newFrame.origin.y = corner.isTop ? base.minY : base.maxY - newHeight
        newFrame.size = CGSize(width: newWidth, height: newHeight)
        window.setFrame(newFrame, display: true)
    }

    private func corner(at point: CGPoint) -> Corner? {
        // 小贴图按短边 1/4 缩小角命中区（32pt 最小贴图四角各 8pt，中间留出 16pt 拖动移动）
        let s = min(cornerHitSize, min(bounds.width, bounds.height) / 4)
        let candidates: [(Corner, CGRect)] = [
            (.bottomLeft, CGRect(x: 0, y: 0, width: s, height: s)),
            (.bottomRight, CGRect(x: bounds.width - s, y: 0, width: s, height: s)),
            (.topLeft, CGRect(x: 0, y: bounds.height - s, width: s, height: s)),
            (.topRight, CGRect(x: bounds.width - s, y: bounds.height - s, width: s, height: s))
        ]
        return candidates.first { $0.1.contains(point) }?.0
    }

    // MARK: - 滚轮缩放（以鼠标位置为锚）

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0, baseSize.width > 0, baseSize.height > 0 else { return }
        let factor: CGFloat
        if event.hasPreciseScrollingDeltas {
            factor = CGFloat(exp(Double(delta) * 0.01))
        } else {
            factor = delta > 0 ? 1.1 : 1 / 1.1
        }
        zoom(by: factor, anchorScreen: NSEvent.mouseLocation)
    }

    /// 以屏幕上的锚点为不动点缩放窗口；大小夹在 [minSide, 100% 宽 × 8]
    private func zoom(by factor: CGFloat, anchorScreen: CGPoint) {
        guard let window else { return }
        let frame = window.frame
        let minWidth = minSide
        let maxWidth = max(baseSize.width, minSide) * 8
        let newWidth = min(max(frame.width * factor, minWidth), maxWidth)
        guard frame.width > 0, frame.height > 0 else { return }
        let ratio = newWidth / frame.width
        let newHeight = frame.height * ratio
        let relX = (anchorScreen.x - frame.minX) / frame.width
        let relY = (anchorScreen.y - frame.minY) / frame.height
        let origin = CGPoint(x: anchorScreen.x - relX * newWidth, y: anchorScreen.y - relY * newHeight)
        window.setFrame(CGRect(origin: origin, size: CGSize(width: newWidth, height: newHeight)), display: true)
        if baseSize.width > 0 {
            showHUD(String(format: "%.0f%%", newWidth / baseSize.width * 100))
        }
    }

    /// 回到 100%（baseSize），以窗口中心为锚
    func resetToActualSize() {
        guard let window, baseSize.width > 0, baseSize.height > 0 else { return }
        let frame = window.frame
        let origin = CGPoint(x: frame.midX - baseSize.width / 2, y: frame.midY - baseSize.height / 2)
        window.setFrame(CGRect(origin: origin, size: baseSize), display: true)
        showHUD("100%")
    }

    // MARK: - 无障碍（VoiceOver）

    /// 贴图是一张图：本体就是无障碍元素（role = image），标签报像素尺寸，帮助列出快捷键，
    /// 复制 / 保存为… / 实际大小 / 关闭挂在自定义操作上（VoiceOver 的「操作」菜单里可选）
    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .image }

    override func accessibilityLabel() -> String? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return L10n.t("贴图", "Pinned image") }
        return AccessibilityLabels.pin(pixelWidth: Int(pixelSize.width), pixelHeight: Int(pixelSize.height))
    }

    override func accessibilityHelp() -> String? { AccessibilityLabels.pinHelp() }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        AccessibilityItems.pinActions().map { action in
            NSAccessibilityCustomAction(name: AccessibilityLabels.pinAction(action)) { [weak self] in
                self?.performPinAction(action)
                return true
            }
        }
    }

    /// 贴图操作（右键菜单 / 快捷键 / VoiceOver 自定义操作共用同一批方法）
    func performPinAction(_ action: PinAction) {
        switch action {
        case .copy: onCopy?()
        case .saveAs: onSave?()
        case .actualSize: resetToActualSize()
        case .close: onClose?()
        }
    }

    // MARK: - 右键菜单

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()

        let copy = NSMenuItem(title: L10n.t("复制", "Copy"), action: #selector(menuCopy), keyEquivalent: "c")
        copy.keyEquivalentModifierMask = [.command]
        copy.target = self
        menu.addItem(copy)

        let save = NSMenuItem(title: L10n.t("保存为…", "Save As…"), action: #selector(menuSave), keyEquivalent: "s")
        save.keyEquivalentModifierMask = [.command]
        save.target = self
        menu.addItem(save)

        let actual = NSMenuItem(title: L10n.t("实际大小（100%）", "Actual Size (100%)"), action: #selector(menuActualSize), keyEquivalent: "")
        actual.target = self
        menu.addItem(actual)

        menu.addItem(.separator())

        // 不透明度子菜单：100% / 75% / 50% / 25%，当前档打勾（`[` / `]` 还能逐级微调）
        let opacityItem = NSMenuItem(title: L10n.t("不透明度（[ / ] 微调）", "Opacity ([ / ] to adjust)"),
                                     action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for preset in PinOpacity.presets {
            let item = NSMenuItem(title: PinOpacity.title(for: preset),
                                  action: #selector(menuOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int((preset * 100).rounded())
            item.state = PinOpacity.matches(opacity, preset: preset) ? .on : .off
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        // 鼠标穿透：开了以后点不到（只能从状态栏「贴图」菜单取消/恢复）
        let clickThrough = NSMenuItem(title: L10n.t("鼠标穿透（点不到）", "Click-through (unclickable)"),
                                      action: #selector(menuToggleClickThrough), keyEquivalent: "")
        clickThrough.target = self
        clickThrough.state = isClickThrough ? .on : .off
        menu.addItem(clickThrough)

        menu.addItem(.separator())

        let close = NSMenuItem(title: L10n.t("关闭", "Close"), action: #selector(menuClose), keyEquivalent: "")
        close.target = self
        menu.addItem(close)

        menu.popUp(positioning: nil, at: point, in: self)
    }

    @objc private func menuCopy() { onCopy?() }
    @objc private func menuSave() { onSave?() }
    @objc private func menuActualSize() { resetToActualSize() }
    @objc private func menuClose() { onClose?() }
    @objc private func menuOpacity(_ sender: NSMenuItem) {
        applyOpacity(CGFloat(sender.tag) / 100, notify: true)
    }
    @objc private func menuToggleClickThrough() { onToggleClickThrough?() }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 8 {   // ⌘C
            onCopy?()
            return
        }
        if event.modifierFlags.contains(.command), event.keyCode == 1 {   // ⌘S
            onSave?()
            return
        }
        // `]` 变不透明 / `[` 变透明：10% 一档，夹在 20%~100%（带 ⌘/⌥/⌃ 的组合键交给系统）
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            switch event.keyCode {
            case 30:   // ]
                applyOpacity(PinOpacity.stepped(from: opacity, levels: 1), notify: true)
                return
            case 33:   // [
                applyOpacity(PinOpacity.stepped(from: opacity, levels: -1), notify: true)
                return
            default:
                break
            }
        }
        switch event.keyCode {
        case 53, 51, 117:   // Esc / Delete / 前向删除：关掉贴图
            onClose?()
        case 123, 124, 125, 126:   // 方向键：移动 1 点，按住 Shift 10 点
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
            let dy: CGFloat = event.keyCode == 125 ? -step : (event.keyCode == 126 ? step : 0)
            if let frame = window?.frame {
                window?.setFrameOrigin(CGPoint(x: frame.minX + dx, y: frame.minY + dy))
            }
        default:
            super.keyDown(with: event)
        }
    }
}
