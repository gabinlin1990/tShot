import Cocoa

/// 长截图模式的左侧悬浮预览面板（非激活面板：点上面的按钮不会抢走底层 App 的焦点）
final class LongCapturePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, view: LongCapturePreviewView) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .screenSaver
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = view
    }
}

/// 预览面板内容：方向 / 实时拼接预览 / 状态 / 警告 / 完成·保存·取消 按钮（全部自绘 + 自己命中）
final class LongCapturePreviewView: NSView {
    struct State {
        /// 当前拼好的长图（还没首帧时为 nil）
        var canvas: CGImage?
        /// 自动识别出的滚动方向
        var direction: ScrollDirection?
        /// 状态行文字（如「已拼接 900 × 1680 px」）
        var statusText: String
        /// 警告行（滚动太快 / 抓帧失败等），没有则不显示
        var warningText: String?
        /// 有画布才能完成 / 保存
        var canFinish: Bool
    }

    var state = State(canvas: nil, direction: nil, statusText: L10n.t("等待画面…", "Waiting for frames…"),
                      warningText: nil, canFinish: false) {
        didSet { needsDisplay = true }
    }

    var onFinish: (() -> Void)?
    /// 贴图：把当前长图贴到屏幕上（贴图窗口由 PinManager 持有）
    var onPin: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    /// App 不在前台时（焦点还给底层 App 了）第一下点击也直接响应
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let rects = LongCapturePreviewLayout.rects(in: bounds)

        // 底板
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor(calibratedWhite: 0.10, alpha: 0.94).setFill()
        background.fill()
        NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
        background.lineWidth = 1
        background.stroke()

        // 标题
        drawText(L10n.t("长截图", "Long Screenshot"), in: rects.title,
                 font: .systemFont(ofSize: 13, weight: .semibold),
                 color: .white)

        // 滚动方向
        let directionText: String
        switch state.direction {
        case .down: directionText = L10n.t("滚动方向：↓ 向下", "Direction: ↓ Down")
        case .up: directionText = L10n.t("滚动方向：↑ 向上", "Direction: ↑ Up")
        case .right: directionText = L10n.t("滚动方向：→ 向右", "Direction: → Right")
        case .left: directionText = L10n.t("滚动方向：← 向左", "Direction: ← Left")
        case nil: directionText = L10n.t("滚动方向：检测中…", "Direction: detecting…")
        }
        drawText(directionText, in: rects.direction,
                 font: .systemFont(ofSize: 11, weight: .regular),
                 color: NSColor(calibratedWhite: 1, alpha: 0.6))

        // 预览视口
        let viewportPath = NSBezierPath(roundedRect: rects.preview, xRadius: 6, yRadius: 6)
        NSColor(calibratedWhite: 0, alpha: 0.35).setFill()
        viewportPath.fill()

        if let canvas = state.canvas {
            NSGraphicsContext.saveGraphicsState()
            viewportPath.addClip()
            let size = CGSize(width: canvas.width, height: canvas.height)
            let drawRect = LongCapturePreviewLayout.previewDrawRect(canvasSize: size, viewport: rects.preview)
            NSImage(cgImage: canvas, size: size).draw(in: drawRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawCenteredText(L10n.t("滚动页面开始拼接", "Scroll the page to start stitching"), in: rects.preview,
                             color: NSColor(calibratedWhite: 1, alpha: 0.45), size: 11)
        }

        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        viewportPath.lineWidth = 1
        viewportPath.stroke()

        // 状态 + 警告
        drawText(state.statusText, in: rects.status,
                 font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                 color: NSColor(calibratedWhite: 1, alpha: 0.85))
        if let warning = state.warningText {
            drawText(warning, in: rects.warning,
                     font: .systemFont(ofSize: 11, weight: .medium),
                     color: .systemOrange)
        }

        // 按钮
        drawButton(rects.finishButton, title: L10n.t("完成", "Done"), primary: true, enabled: state.canFinish)
        drawButton(rects.pinButton, title: L10n.t("贴图", "Pin"), primary: false, enabled: state.canFinish)
        drawButton(rects.saveButton, title: L10n.t("保存…", "Save…"), primary: false, enabled: state.canFinish)
        drawButton(rects.cancelButton, title: L10n.t("取消", "Cancel"), primary: false, enabled: true)
    }

    // MARK: - 点击

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rects = LongCapturePreviewLayout.rects(in: bounds)
        if rects.finishButton.contains(point) {
            if state.canFinish { onFinish?() }
        } else if rects.pinButton.contains(point) {
            if state.canFinish { onPin?() }
        } else if rects.saveButton.contains(point) {
            if state.canFinish { onSave?() }
        } else if rects.cancelButton.contains(point) {
            onCancel?()
        }
    }

    // MARK: - 绘制小工具

    private func drawText(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: rect.minX, y: rect.midY - size.height / 2),
                                withAttributes: attributes)
    }

    private func drawCenteredText(_ text: String, in rect: CGRect, color: NSColor, size: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .regular),
            .foregroundColor: color
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: rect.midX - textSize.width / 2,
                                            y: rect.midY - textSize.height / 2),
                                withAttributes: attributes)
    }

    private func drawButton(_ rect: CGRect, title: String, primary: Bool, enabled: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if primary {
            NSColor.white.withAlphaComponent(enabled ? 1 : 0.25).setFill()
        } else {
            NSColor(calibratedWhite: 1, alpha: enabled ? 0.15 : 0.06).setFill()
        }
        path.fill()

        let baseColor: NSColor = primary ? .black : .white
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: baseColor.withAlphaComponent(enabled ? 1 : 0.4)
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                                 withAttributes: attributes)
    }
}
