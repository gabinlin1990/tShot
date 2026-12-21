import Cocoa
import UniformTypeIdentifiers
import os

private let pinLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴在屏幕上的一张图（无边框浮动面板）：
/// - 拖动任意位置移动；四角拖拽等比缩放；滚轮以鼠标为锚缩放
/// - 右键菜单：复制 / 保存为… / 实际大小（100%）/ 关闭
/// - 键盘（点一下贴图后）：Esc 关闭、⌘C 复制、⌘S 保存、方向键微调（Shift 10 点）
final class PinWindowController: NSWindowController, NSWindowDelegate {
    let image: CGImage
    /// 100% 时的显示尺寸（点）
    let pointSize: CGSize
    /// 窗口关了以后回调（PinManager 用它把 controller 移出列表）
    var onClose: (() -> Void)?

    private let pinView: PinView

    init(image: CGImage, pointSize: CGSize, frame: CGRect) {
        self.image = image
        self.pointSize = pointSize
        self.pinView = PinView(frame: CGRect(origin: .zero, size: frame.size))

        let panel = PinPanel(contentRect: frame)
        super.init(window: panel)

        pinView.image = image
        pinView.baseSize = pointSize
        pinView.onCopy = { [weak self] in self?.copyImage() }
        pinView.onSave = { [weak self] in self?.saveImage() }
        pinView.onClose = { [weak self] in self?.close() }
        panel.contentView = pinView
        panel.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 显示到屏幕上（不抢当前 App 焦点，只在最前）+ 轻微淡入
    func present() {
        guard let window else { return }
        window.orderFrontRegardless()
        PanelStyle.fadeIn(window)
    }

    // MARK: - 动作

    private func copyImage() {
        do {
            try ScreenshotOutput.copyToPasteboard(image)
            pinLogger.info("贴图已复制到剪贴板: \(self.image.width)×\(self.image.height)")
        } catch {
            showError(title: L10n.t("复制失败", "Copy failed"), error: error)
        }
    }

    private func saveImage() {
        let panel = NSSavePanel()
        panel.title = L10n.t("保存贴图", "Save Pinned Image")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.writePNG(image, to: url)
                pinLogger.info("贴图已保存到: \(url.path, privacy: .public)（\(self.image.width)×\(self.image.height)）")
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

    func windowWillClose(_ notification: Notification) {
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 贴图窗口：无边框、浮动层（浮在普通窗口之上）、能接键盘
private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
}

/// 贴图内容视图：画图 + 细边框、拖动/四角等比缩放/滚轮缩放、右键菜单、键盘
private final class PinView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    /// 100% 时的显示尺寸（点）
    var baseSize: CGSize = .zero
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?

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

    private let cornerHitSize: CGFloat = 14
    private let minSide: CGFloat = 32

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let displaySize = baseSize.width > 0 && baseSize.height > 0 ? baseSize : bounds.size

        // 图按统一面板圆角裁切（与工具栏 / 通知一致）
        let panelPath = PanelStyle.panelPath(in: bounds)
        NSGraphicsContext.saveGraphicsState()
        panelPath.addClip()
        NSImage(cgImage: image, size: displaySize).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()

        // 细边框：白底截图贴在白页面上也能看出边界（外深 + 统一面板亮边）
        NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
        let outer = PanelStyle.panelPath(in: bounds, cornerRadius: PanelStyle.cornerRadius + 1)
        outer.lineWidth = 1
        outer.stroke()
        PanelStyle.borderColor.setStroke()
        panelPath.lineWidth = PanelStyle.borderWidth
        panelPath.stroke()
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
        let s = cornerHitSize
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
    }

    /// 回到 100%（baseSize），以窗口中心为锚
    func resetToActualSize() {
        guard let window, baseSize.width > 0, baseSize.height > 0 else { return }
        let frame = window.frame
        let origin = CGPoint(x: frame.midX - baseSize.width / 2, y: frame.midY - baseSize.height / 2)
        window.setFrame(CGRect(origin: origin, size: baseSize), display: true)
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

        let close = NSMenuItem(title: L10n.t("关闭", "Close"), action: #selector(menuClose), keyEquivalent: "")
        close.target = self
        menu.addItem(close)

        menu.popUp(positioning: nil, at: point, in: self)
    }

    @objc private func menuCopy() { onCopy?() }
    @objc private func menuSave() { onSave?() }
    @objc private func menuActualSize() { resetToActualSize() }
    @objc private func menuClose() { onClose?() }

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
