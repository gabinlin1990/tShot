import Cocoa
import UniformTypeIdentifiers
import os

private let longCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图模式的 AppKit 侧编排：
/// 遮罩退场、把屏幕还给原 App → 定时抓选区画面 → LongCaptureSession 自动识别方向并拼接 →
/// 选区边框 + 左侧悬浮面板实时预览 → 完成（剪贴板）/ 保存（NSSavePanel）/ 取消。
/// 所有退出路径都走 `finish()`：停掉监测、关掉悬浮窗、回调 `onFinish`。
final class LongCaptureController {
    private let screen: NSScreen
    /// 选区（全局屏幕坐标，点）
    private let selectionScreenRect: CGRect
    /// 进入长截图前前台的那个 App（退出遮罩后把焦点还给它，滚轮才会滚它）
    private let previousApp: NSRunningApplication?
    private let config: StitchConfig

    private var session: LongCaptureSession
    private var overlayWindow: NSWindow?
    private var previewPanel: LongCapturePreviewPanel?
    private var monitorTask: Task<Void, Never>?
    /// 上一次处理过的原始画面（相同就不再喂给会话，省重复配准）
    private var lastSeenFrame: PixelBuffer?
    private var isPaused = false
    private var isFinished = false
    private var captureErrorText: String?

    /// 结束（完成 / 保存成功 / 取消）后回调，让上层清掉引用
    var onFinish: (() -> Void)?

    init(screen: NSScreen, selectionScreenRect: CGRect,
         previousApp: NSRunningApplication?, config: StitchConfig = .default) {
        self.screen = screen
        self.selectionScreenRect = selectionScreenRect
        self.previousApp = previousApp
        self.config = config
        self.session = LongCaptureSession(config: config)
    }

    func start() {
        presentOverlays()
        restorePreviousApp()
        startMonitoring()
    }

    // MARK: - 悬浮层（选区边框 + 左侧预览面板）

    private func presentOverlays() {
        // 1. 选区边框 + 选区外压暗：整窗不接收任何鼠标/滚轮事件（全部穿透给底下的 App）
        let localRect = CGRect(
            x: selectionScreenRect.minX - screen.frame.minX,
            y: selectionScreenRect.minY - screen.frame.minY,
            width: selectionScreenRect.width,
            height: selectionScreenRect.height
        )
        let borderView = LongCaptureBorderView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            selectionRect: localRect
        )
        let overlay = LongCaptureOverlayWindow(screen: screen, contentView: borderView)
        overlay.orderFrontRegardless()
        overlayWindow = overlay

        // 2. 左侧预览面板（非激活面板，点按钮不抢焦点）
        let panelFrame = LongCapturePreviewLayout.panelFrame(
            selectionScreen: selectionScreenRect,
            screen: screen.frame
        )
        let previewView = LongCapturePreviewView(frame: CGRect(origin: .zero, size: panelFrame.size))
        previewView.onFinish = { [weak self] in self?.complete() }
        previewView.onSave = { [weak self] in self?.promptSave() }
        previewView.onCancel = { [weak self] in self?.cancel() }
        let panel = LongCapturePreviewPanel(frame: panelFrame, view: previewView)
        panel.orderFrontRegardless()
        previewPanel = panel
        refreshPreview()
    }

    /// 把焦点还给进入截图前的前台 App：滚动事件才会作用到它。
    /// macOS 14+ 用 yieldActivation 主动让出激活（旧的 activateIgnoringOtherApps 已失效）
    private func restorePreviousApp() {
        guard let previousApp,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !previousApp.isActive else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: previousApp)
        } else {
            previousApp.activate(options: [])
        }
    }

    // MARK: - 画面监测循环

    private func startMonitoring() {
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.captureTick()
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    /// 抓一帧选区画面：和上一帧一样就跳过；变了就交给会话配准拼接
    @MainActor
    private func captureTick() async {
        guard !isPaused, !isFinished else { return }
        do {
            let full = try await ScreenCapturer.captureFullScreen(
                screen,
                includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers)
            )
            guard !isPaused, !isFinished else { return }
            let cropped = try ScreenCapturer.crop(full, screen: screen, globalRect: selectionScreenRect)
            guard let buffer = PixelBuffer(cgImage: cropped) else { return }

            if let last = lastSeenFrame, last == buffer { return }
            lastSeenFrame = buffer
            if captureErrorText != nil { captureErrorText = nil }

            let result = session.add(buffer)
            handle(result)
        } catch {
            guard !isPaused, !isFinished else { return }
            captureErrorText = L10n.t("抓帧失败：\(error.localizedDescription)", "Frame capture failed: \(error.localizedDescription)")
            refreshPreview()
        }
    }

    @MainActor
    private func handle(_ result: LongCaptureSession.FrameResult) {
        switch result {
        case .started, .appended, .limitReached:
            refreshPreview()
        case .failed(let failure):
            longCaptureLogger.info("长图这一帧没拼上: \(String(describing: failure))")
            refreshPreview()
        case .ignored:
            break
        }
    }

    /// 把会话状态同步到左侧预览面板
    private func refreshPreview() {
        guard let view = previewPanel?.contentView as? LongCapturePreviewView else { return }
        let canvas = session.canvas
        let image = canvas?.makeCGImage()

        let status: String
        if let canvas {
            status = L10n.t("已拼接 \(canvas.width) × \(canvas.height) px", "Stitched \(canvas.width) × \(canvas.height) px")
        } else {
            status = L10n.t("等待画面…", "Waiting for frames…")
        }

        let warning: String?
        if let captureErrorText {
            warning = captureErrorText
        } else if session.isAtLimit {
            warning = L10n.t("已达最大长度上限，可以完成或保存了", "Reached the maximum length — you can finish or save now")
        } else if session.consecutiveFailures >= 2 {
            warning = L10n.t("这一下没拼上：滚慢一点试试", "This step didn't stitch — try scrolling a bit slower")
        } else {
            warning = nil
        }

        view.state = LongCapturePreviewView.State(
            canvas: image,
            direction: session.direction,
            statusText: status,
            warningText: warning,
            canFinish: canvas != nil
        )
    }

    // MARK: - 出口（和普通截图同一套口径：剪贴板 / NSSavePanel / 取消）

    /// 「完成」：长图写剪贴板（PNG + TIFF），同普通截图的 ✓ / 回车
    private func complete() {
        guard let buffer = session.canvas, let image = buffer.makeCGImage() else { return }
        finish()
        do {
            try ScreenshotOutput.copyToPasteboard(image)
            longCaptureLogger.info("长图已复制到剪贴板: \(image.width)×\(image.height)")
            addToShelf(image: image)
        } catch {
            showError(error)
        }
    }

    /// 「保存…」：同普通截图的保存（NSSavePanel → PNG）；取消则恢复预览、继续拼接
    private func promptSave() {
        guard let buffer = session.canvas, let image = buffer.makeCGImage() else { return }

        isPaused = true
        overlayWindow?.orderOut(nil)
        previewPanel?.orderOut(nil)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let panel = NSSavePanel()
        panel.title = L10n.t("保存长截图", "Save Long Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.writePNG(image, to: url)
                longCaptureLogger.info("长图已保存到: \(url.path, privacy: .public)（\(image.width)×\(image.height)）")
                addToShelf(image: image)
                finish()
            } catch {
                resumeAfterSavePanel()
                showError(error)
            }
        } else {
            resumeAfterSavePanel()
        }
    }

    /// 长图完成 / 保存成功 → 存入截图暂存（点尺寸按屏幕缩放比换算）
    private func addToShelf(image: CGImage) {
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        _ = ShelfStore().add(image: image, pointSize: pointSize)
    }

    private func resumeAfterSavePanel() {
        guard !isFinished else { return }
        isPaused = false
        overlayWindow?.orderFrontRegardless()
        previewPanel?.orderFrontRegardless()
        restorePreviousApp()
        refreshPreview()
    }

    private func cancel() {
        finish()
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        monitorTask?.cancel()
        monitorTask = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        previewPanel?.orderOut(nil)
        previewPanel = nil
        onFinish?()
    }

    private func showError(_ error: Error) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("长截图失败", "Long screenshot failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}

// MARK: - 选区边框遮罩

/// 选区外压暗 + 选区边框 + 顶部提示；窗口整体 ignoresMouseEvents，不拦底层 App 的滚动
private final class LongCaptureBorderView: NSView {
    let selectionRect: CGRect

    init(frame: NSRect, selectionRect: CGRect) {
        self.selectionRect = selectionRect
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // 选区外压暗（偶奇规则：大矩形 + 选区 → 选区保持原亮度）
        let dim = NSBezierPath(rect: bounds)
        dim.appendRect(selectionRect)
        dim.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.32).setFill()
        dim.fill()

        // 选区边框
        NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: 1).setStroke()
        let border = NSBezierPath(rect: selectionRect.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        border.stroke()

        // 提示文字：选区上方，放不下放下面；带深色小底板，什么背景上都看得清
        let text = L10n.t("滚动页面自动拼接 · 左侧实时预览", "Scroll the page to auto-stitch · live preview on the left")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var origin = CGPoint(x: selectionRect.minX, y: selectionRect.maxY + 10)
        if origin.y + size.height > bounds.maxY - 4 {
            origin.y = selectionRect.minY - 12 - size.height
        }
        let plate = CGRect(x: origin.x - 8, y: origin.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor(calibratedWhite: 0.1, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// 透明无边窗口：滚轮/点击全穿透，只负责显示边框和压暗
private final class LongCaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, contentView: NSView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: true)
        self.contentView = contentView
    }
}
