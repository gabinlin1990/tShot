import Cocoa

/// 截图 / 保存完成后的缩略通知浮窗。
/// 无边框 + nonactivating（**不抢焦点**，当前 App 继续收键盘），贴屏幕右上角，
/// 2.5s 自动消失；点击后在 Finder 里显示保存的文件（没有文件就只是关掉）。
/// 多条同时存在时按 index 向下排（见 `ThumbnailNotificationLayout`），互不重叠。
final class ThumbnailNotificationController: NSWindowController {
    /// 自动消失延时
    static let displayDuration: TimeInterval = 2.5

    /// 关掉后通知呈现器（用它重排剩下的）
    var onDismiss: (() -> Void)?

    private let fileURL: URL?
    /// 带可编辑文档的暂存条目 id（非 nil → 通知右侧出现「编辑」按钮，点了直接进编辑器）
    private let editEntryID: String?
    private let notificationView: ThumbnailNotificationView
    private var dismissWorkItem: DispatchWorkItem?
    private var dismissDeadline: Date?
    private var pausedRemaining: TimeInterval?
    /// 淡出收尾状态机（重复 dismiss 幂等、动画回调与兜底超时只收尾一次）
    private var dismissState = ThumbnailDismissState()
    /// 淡出完成回调的兜底定时器（锁屏下动画 completionHandler 可能不执行）
    private var dismissFallbackWorkItem: DispatchWorkItem?

    init(frame: CGRect, image: CGImage, notice: OutputNotice, fileURL: URL?,
         editEntryID: String? = nil) {
        self.fileURL = fileURL
        self.editEntryID = editEntryID
        self.notificationView = ThumbnailNotificationView(frame: CGRect(origin: .zero, size: frame.size))
        super.init(window: ThumbnailNotificationPanel(contentRect: frame))

        notificationView.image = image
        notificationView.notice = notice
        notificationView.opensFile = fileURL != nil
        notificationView.showsEditButton = editEntryID != nil
        notificationView.onClick = { [weak self] in self?.handleClick() }
        notificationView.onEdit = { [weak self] in self?.handleEdit() }
        notificationView.onHoverChange = { [weak self] hovering in self?.hoverChanged(hovering) }
        window?.contentView = notificationView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 显示（轻微淡入 + 定时自动关闭）
    func present() {
        guard let window else { return }
        window.orderFrontRegardless()
        PanelStyle.fadeIn(window)
        notificationView.startCountdown(duration: Self.displayDuration)
        scheduleDismiss(after: Self.displayDuration)
    }

    private func scheduleDismiss(after interval: TimeInterval) {
        dismissWorkItem?.cancel()
        dismissDeadline = Date().addingTimeInterval(interval)
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
    }

    /// 鼠标停在通知上：暂停自动消失（方便看清 / 去点），移出后按剩余时间继续
    private func hoverChanged(_ hovering: Bool) {
        guard !dismissState.isDismissing else { return }
        if hovering {
            guard let deadline = dismissDeadline else { return }
            pausedRemaining = max(0, deadline.timeIntervalSinceNow)
            dismissWorkItem?.cancel()
            dismissWorkItem = nil
            dismissDeadline = nil
            notificationView.pauseCountdown()
        } else if let remaining = pausedRemaining {
            pausedRemaining = nil
            notificationView.resumeCountdown()
            if remaining > 0.02 {
                scheduleDismiss(after: remaining)
            } else {
                dismiss()
            }
        }
    }

    /// 点通知：有文件 → 在 Finder 里显示；然后关掉
    private func handleClick() {
        if let fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
        dismiss()
    }

    /// 点通知上的「编辑」：直接打开这条截图的文档编辑器（先收起通知，别挡住编辑器）
    private func handleEdit() {
        dismiss()
        guard let entryID = editEntryID else { return }
        DocumentEditFlowController.shared.openEntryFromNotification(entryID: entryID)
    }

    /// 淡出并关闭（重复调用无害）
    func dismiss() {
        guard dismissState.beginDismiss() else { return }
        dismissWorkItem?.cancel()
        dismissWorkItem = nil

        guard let window, window.isVisible else {
            completeDismiss(orderOut: false)
            return
        }
        // 锁屏等场景下 AppKit 的淡出 completionHandler 可能一直不回调（窗口停在 alpha 0、
        // 永远留在窗口表上），这里起一个主队列延时兜底：超时还没收尾就强制 orderOut + 清理。
        // 正常路径下回调先到并取消这个定时器，行为与原来一致；两条路谁先到谁收尾（见 ThumbnailDismissState）。
        let fallback = DispatchWorkItem { [weak self] in
            self?.completeDismiss(orderOut: true)
        }
        dismissFallbackWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + ThumbnailDismissState.fallbackDelay, execute: fallback)
        PanelStyle.fadeOut(window) { [weak self] in
            self?.completeDismiss(orderOut: true)
        }
    }

    /// 收尾（淡出回调 / 兜底超时 / 窗口不可见时直接收）：只执行一次
    private func completeDismiss(orderOut: Bool) {
        guard dismissState.complete() else { return }
        dismissFallbackWorkItem?.cancel()
        dismissFallbackWorkItem = nil
        if orderOut {
            window?.orderOut(nil)
        }
        finish()
    }

    private func finish() {
        notificationView.cancelCountdown()
        notificationView.image = nil
        let handler = onDismiss
        onDismiss = nil
        close()
        handler?()
    }
}

/// 通知面板：不激活 App（nonactivating）、不接键盘、常驻浮层最上
private final class ThumbnailNotificationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: .statusBar, ignoresCycle: true, floatingPanel: true)
    }
}

/// 通知内容：左缩略图 + 右两行文字（标题 / 细节）+（可选）右下角「编辑」按钮
private final class ThumbnailNotificationView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var notice = OutputNotice(title: "", detail: "") {
        didSet {
            needsDisplay = true
            refreshAccessibility()
        }
    }
    var opensFile = false { didSet { refreshAccessibility() } }
    /// 有可编辑文档时显示「编辑」按钮（点击命中按钮走 `onEdit`，其余区域走 `onClick`）
    var showsEditButton = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    var onEdit: (() -> Void)?

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    var onHoverChange: ((Bool) -> Void)?
    /// 底部细进度条：2.5s 自动消失倒计时走完缩短（纯视觉提示，不参与点击命中）
    private let progressLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        progressLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        progressLayer.backgroundColor = PanelStyle.currentPalette.textPrimary.withAlphaComponent(0.34).cgColor
        progressLayer.cornerRadius = 1
        progressLayer.isHidden = true
        layer?.addSublayer(progressLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("notification.thumbnail")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        progressLayer.backgroundColor = PanelStyle.currentPalette.textPrimary.withAlphaComponent(0.34).cgColor
        needsDisplay = true
    }

    private func refreshAccessibility() {
        let label = notice.detail.isEmpty
            ? notice.title
            : AccessibilityLabels.recordingOutputToast(title: notice.title, detail: notice.detail)
        setAccessibilityLabel(label)
        setAccessibilityHelp(AccessibilityLabels.recordingOutputToastHelp(opensFile: opensFile))
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let inset: CGFloat = 10
        progressLayer.bounds = CGRect(x: 0, y: 0, width: max(0, bounds.width - inset * 2), height: 2)
        progressLayer.position = CGPoint(x: inset, y: 2.5)
    }

    /// 开始 2.5s 自动消失进度条（系统开启「减弱动态效果」时只不显示进度动画）
    func startCountdown(duration: TimeInterval) {
        let effective = PanelStyle.effectiveDuration(duration)
        guard effective > 0 else {
            cancelCountdown()
            return
        }
        layoutSubtreeIfNeeded()
        progressLayer.removeAnimation(forKey: "dismissProgress")
        progressLayer.speed = 1
        progressLayer.timeOffset = 0
        progressLayer.beginTime = 0
        progressLayer.isHidden = false
        let animation = CABasicAnimation(keyPath: "transform.scale.x")
        animation.fromValue = 1
        animation.toValue = 0.001
        animation.duration = effective
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        progressLayer.add(animation, forKey: "dismissProgress")
    }

    func pauseCountdown() {
        guard !progressLayer.isHidden else { return }
        let pausedTime = progressLayer.convertTime(CACurrentMediaTime(), from: nil)
        progressLayer.speed = 0
        progressLayer.timeOffset = pausedTime
    }

    func resumeCountdown() {
        guard !progressLayer.isHidden, progressLayer.speed == 0 else { return }
        let pausedTime = progressLayer.timeOffset
        progressLayer.speed = 1
        progressLayer.timeOffset = 0
        progressLayer.beginTime = 0
        let now = progressLayer.convertTime(CACurrentMediaTime(), from: nil)
        progressLayer.beginTime = now - pausedTime
    }

    func cancelCountdown() {
        progressLayer.removeAnimation(forKey: "dismissProgress")
        progressLayer.speed = 1
        progressLayer.timeOffset = 0
        progressLayer.beginTime = 0
        progressLayer.isHidden = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: false, alwaysActive: true)
    }

    override func mouseEntered(with event: NSEvent) {
        if !isHovered {
            isHovered = true
            needsDisplay = true
            onHoverChange?(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered {
            isHovered = false
            needsDisplay = true
            onHoverChange?(false)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        // 统一面板外观（按 Increase Contrast / Reduce Transparency 自动调底色 / 边框）
        PanelStyle.fillPanel(in: bounds, palette: palette)
        if isHovered {
            // 悬停：整块轻微提亮 + 边框更亮（提示可点击）
            let path = PanelStyle.panelPath(in: bounds, borderWidth: palette.borderWidth)
            palette.hoverOverlayColor.setFill()
            path.fill()
            palette.borderColor.setStroke()
            path.lineWidth = palette.borderWidth
            path.stroke()
        }

        // 左：缩略图（等比缩放居中，细边框）
        let thumbRect = ThumbnailNotificationLayout.thumbnailRect(in: bounds)
        if let image, thumbRect.width > 0, thumbRect.height > 0 {
            let box = NSBezierPath(roundedRect: thumbRect, xRadius: 6, yRadius: 6)
            palette.wellFillColor.setFill()
            box.fill()

            let imageSize = CGSize(width: image.width, height: image.height)
            let scale = min(thumbRect.width / max(imageSize.width, 1), thumbRect.height / max(imageSize.height, 1))
            let fitted = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            let drawRect = CGRect(x: thumbRect.midX - fitted.width / 2, y: thumbRect.midY - fitted.height / 2,
                                  width: fitted.width, height: fitted.height)

            NSGraphicsContext.saveGraphicsState()
            box.addClip()
            NSImage(cgImage: image, size: imageSize).draw(in: drawRect)
            NSGraphicsContext.restoreGraphicsState()

            palette.borderColor.setStroke()
            box.lineWidth = palette.borderWidth
            box.stroke()
        }

        // 右：标题 + 细节
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        let title = NSAttributedString(string: notice.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: palette.textPrimary,
            .paragraphStyle: paragraph
        ])
        title.draw(with: ThumbnailNotificationLayout.titleRect(in: bounds),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        let detail = NSAttributedString(string: notice.detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: palette.textSecondary,
            .paragraphStyle: paragraph
        ])
        let detailRect = ThumbnailNotificationLayout.detailTextRect(in: bounds,
                                                                    reservesEditButton: showsEditButton)
        detail.draw(with: detailRect,
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        if showsEditButton {
            drawEditButton()
        }
    }

    /// 右下角「编辑」小胶囊按钮
    private func drawEditButton() {
        let rect = ThumbnailNotificationLayout.editButtonRect(in: bounds)
        guard rect.width > 0, rect.height > 0 else { return }
        let palette = PanelStyle.currentPalette
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        (isHovered ? palette.buttonHoverFillColor : palette.buttonFillColor).setFill()
        path.fill()
        palette.borderColor.setStroke()
        path.lineWidth = 1
        path.stroke()

        let title = L10n.t("编辑", "Edit")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: palette.textPrimary
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2,
                                             y: rect.midY - size.height / 2),
                                 withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if showsEditButton,
           ThumbnailNotificationLayout.editButtonRect(in: bounds).contains(point) {
            onEdit?()
            return
        }
        onClick?()
    }
}

/// 通知呈现器：管当前屏幕上所有通知的排布（顺序排列、不重叠、超出容量挤掉最旧的）
final class ThumbnailNotificationPresenter {
    static let shared = ThumbnailNotificationPresenter()

    private var controllers: [ThumbnailNotificationController] = []

    private init() {}

    /// 当前正在显示的通知条数（诊断 / 单测观察用）
    var count: Int { controllers.count }

    /// 弹一条通知（不抢焦点）
    /// - Parameter editEntryID: 带可编辑文档的暂存条目 id；非 nil 时通知右侧显示「编辑」按钮
    func show(image: CGImage, notice: OutputNotice, fileURL: URL? = nil,
              editEntryID: String? = nil) {
        let visible = currentVisibleFrame()
        let capacity = ThumbnailNotificationLayout.capacity(visibleFrame: visible)
        guard capacity > 0 else { return }

        // 超出容量：先收掉最旧的（不触发重排）
        while controllers.count >= capacity {
            let oldest = controllers.removeFirst()
            oldest.onDismiss = nil
            oldest.dismiss()
        }

        let index = controllers.count
        let frame = ThumbnailNotificationLayout.frame(index: index, visibleFrame: visible)
        // 通知里只画一个很小的缩略图：先缩小，别让通知窗把整张 4K 截图 / 长图按住 2.5 秒不放
        let thumbnail = Self.thumbnail(from: image) ?? image
        let controller = ThumbnailNotificationController(frame: frame, image: thumbnail,
                                                         notice: notice, fileURL: fileURL,
                                                         editEntryID: editEntryID)
        controller.onDismiss = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.controllers.removeAll { $0 === controller }
            self.relayout(visibleFrame: visible)
        }
        controllers.append(controller)
        controller.present()
    }

    /// 把原图缩成通知用的小缩略图（最长边 ≤ 320px）：通知窗只持有这张小图，原图可以立刻释放
    private static func thumbnail(from image: CGImage, maxSide: Int = 320) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, max(w, h) > maxSide else { return image }
        let scale = Double(maxSide) / Double(max(w, h))
        let outW = max(1, Int((Double(w) * scale).rounded()))
        let outH = max(1, Int((Double(h) * scale).rounded()))
        // 缩略图沿用原图的 RGB 色彩空间（只是缩小，不把色域压到 DeviceRGB）；非 RGB → DeviceRGB（旧行为）
        guard let ctx = CGContext(data: nil, width: outW, height: outH,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: PixelColorSpace.output(for: image),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage()
    }

    /// 收起全部通知（退出 / 关贴图时用）
    func dismissAll() {
        let all = controllers
        controllers.removeAll()
        for controller in all {
            controller.onDismiss = nil
            controller.dismiss()
        }
    }

    private func relayout(visibleFrame: CGRect) {
        for (index, controller) in controllers.enumerated() {
            let frame = ThumbnailNotificationLayout.frame(index: index, visibleFrame: visibleFrame)
            controller.window?.setFrame(frame, display: true)
        }
    }

    /// 通知挂在鼠标所在的屏（没有就主屏）
    private func currentVisibleFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}
