import Cocoa

/// 长截图模式的左侧悬浮预览面板（非激活面板：点上面的按钮不会抢走底层 App 的焦点）。
/// 允许成为 key（不激活 App）：用户点过面板后键盘焦点落在面板上，Esc 走 `LongCapturePreviewView`
/// 的 `keyDown` / `cancelOperation` 取消长截图；正常滚动时焦点仍在原 App，由 `LongCaptureEscapeMonitor` 收 Esc。
final class LongCapturePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, view: LongCapturePreviewView) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: .screenSaver, floatingPanel: true)
        // 兜底：预览面板（选区铺满屏幕时可能压在选区上）不进入采样的画面
        sharingType = .none
        contentView = view
    }

    /// 面板成为 key（用户点了面板）时把第一响应者交给内容视图，Esc / 取消走它的键盘处理
    override func becomeKey() {
        super.becomeKey()
        if let view = contentView {
            _ = makeFirstResponder(view)
        }
    }
}

/// 预览面板内容：方向 / 实时拼接预览 / 状态 / 警告 + 完成·贴图·保存·取消 按钮（全部自绘 + 自己命中）
final class LongCapturePreviewView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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
        didSet {
            needsDisplay = true
            // 按钮可用状态变了 → 元素清单变了（让 VoiceOver 重新读）；只是文字变了 → 值变了
            let hadWarning = !(oldValue.warningText ?? "").isEmpty
            let hasWarning = !(state.warningText ?? "").isEmpty
            if oldValue.canFinish != state.canFinish || hadWarning != hasWarning
                || oldValue.direction != state.direction {
                postAccessibilityLayoutChanged()
            } else if oldValue.statusText != state.statusText {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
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

    // MARK: - 无障碍（VoiceOver）

    /// 面板是个容器（group），子元素 = 方向 / 状态 / 警告文本 + 完成·贴图·保存·取消 四个按钮
    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { AccessibilityLabels.previewTitle() }

    override func accessibilityHelp() -> String? {
        L10n.t("在选区内滚动页面自动拼接；退出请点「取消」或按 Esc；完成 / 贴图 / 保存 / 取消按钮可由 VoiceOver 操作",
               "Scroll inside the selection to stitch; click Cancel or press Esc to exit; Done, Pin, Save, and Cancel are available to VoiceOver")
    }

    // MARK: - 键盘（面板成为 key 时）

    /// Esc = 取消长截图（与「取消」按钮 / Esc 监听同一出口 `onCancel` → `cancel()` → `finish()`）
    override func keyDown(with event: NSEvent) {
        guard LongCaptureEscapePolicy.previewKeyAction(keyCode: event.keyCode) == .cancelSession else {
            super.keyDown(with: event)
            return
        }
        onCancel?()
    }

    /// Esc 走 responder 链（`cancelOperation:`）时同样取消
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func accessibilityChildren() -> [Any]? {
        let items = AccessibilityItems.previewItems(bounds: bounds,
                                                    canFinish: state.canFinish,
                                                    statusText: state.statusText,
                                                    warningText: state.warningText,
                                                    direction: state.direction)
        return AccessibilityElementFactory.make(items, in: self) { [weak self] action, _ in
            guard case .preview(let button) = action else { return }
            self?.press(button)
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let rects = LongCapturePreviewLayout.rects(in: bounds)

        let palette = PanelStyle.currentPalette
        // 底板：统一面板外观（按 Increase Contrast / Reduce Transparency 自动调底色 / 边框）
        PanelStyle.fillPanel(in: bounds, palette: palette)

        // 标题
        drawText(AccessibilityLabels.previewTitle(), in: rects.title,
                 font: .systemFont(ofSize: 13, weight: .semibold),
                 color: palette.textPrimary)

        // 滚动方向（文案与无障碍标签同一份：AccessibilityLabels）
        drawText(AccessibilityLabels.previewDirection(state.direction), in: rects.direction,
                 font: .systemFont(ofSize: 11, weight: .regular),
                 color: palette.textSecondary)

        // 预览视口
        let viewportPath = NSBezierPath(roundedRect: rects.preview, xRadius: 6, yRadius: 6)
        palette.wellFillColor.setFill()
        viewportPath.fill()

        if let canvas = state.canvas {
            NSGraphicsContext.saveGraphicsState()
            viewportPath.addClip()
            let size = CGSize(width: canvas.width, height: canvas.height)
            let drawRect = LongCapturePreviewLayout.previewDrawRect(canvasSize: size, viewport: rects.preview)
            NSImage(cgImage: canvas, size: size).draw(in: drawRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawCenteredText(L10n.t("向任意方向滚动页面开始拼接",
                                    "Scroll in any direction to start stitching"), in: rects.preview,
                             color: palette.options.increaseContrast ? palette.textSecondary : palette.textMuted, size: 11)
        }

        palette.borderColor.withAlphaComponent(palette.options.increaseContrast ? 0.45 : 0.12).setStroke()
        viewportPath.lineWidth = 1
        viewportPath.stroke()

        // 常驻操作说明（两行）：在选区内滚动拼接 + 明确退出路径（点取消 / 按 Esc 都可退出）
        let hintLineHeight: CGFloat = 14
        drawText(L10n.t("在选区内滚动页面即可自动拼接", "Scroll inside the selection to stitch"),
                 in: CGRect(x: rects.hint.minX, y: rects.hint.maxY - hintLineHeight,
                            width: rects.hint.width, height: hintLineHeight),
                 font: .systemFont(ofSize: 10.5, weight: .medium),
                 color: palette.textSecondary)
        drawText(L10n.t("退出请点「取消」或按 Esc", "Click Cancel or press Esc to exit"),
                 in: CGRect(x: rects.hint.minX, y: rects.hint.minY,
                            width: rects.hint.width, height: hintLineHeight),
                 font: .systemFont(ofSize: 10.5, weight: .regular),
                 color: palette.textMuted)

        // 状态 + 警告
        drawText(state.statusText, in: rects.status,
                 font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                 color: palette.textPrimary)
        if let warning = state.warningText {
            drawText(warning, in: rects.warning,
                     font: .systemFont(ofSize: 11, weight: .medium),
                     color: .systemOrange)
        }

        // 按钮（悬停高亮）：完成 / 贴图 / 保存 / 取消
        drawButton(rects.finishButton, title: AccessibilityLabels.previewButton(.finish),
                   primary: true, enabled: state.canFinish, hovered: hoveredButton == .finish)
        drawButton(rects.pinButton, title: AccessibilityLabels.previewButton(.pin),
                   primary: false, enabled: state.canFinish, hovered: hoveredButton == .pin)
        drawButton(rects.saveButton, title: AccessibilityLabels.previewButton(.save),
                   primary: false, enabled: state.canFinish, hovered: hoveredButton == .save)
        drawButton(rects.cancelButton, title: AccessibilityLabels.previewButton(.cancel),
                   primary: false, enabled: true, hovered: hoveredButton == .cancel)
    }

    // MARK: - 悬停

    private var hoveredButton: PreviewButton?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea, mouseMoved: true, alwaysActive: true)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let button = button(at: point)
        if hoveredButton != button {
            hoveredButton = button
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredButton != nil {
            hoveredButton = nil
            needsDisplay = true
        }
    }

    private func button(at point: CGPoint) -> PreviewButton? {
        let rects = LongCapturePreviewLayout.rects(in: bounds)
        if state.canFinish {
            if rects.finishButton.contains(point) { return .finish }
            if rects.pinButton.contains(point) { return .pin }
            if rects.saveButton.contains(point) { return .save }
        }
        if rects.cancelButton.contains(point) { return .cancel }
        return nil
    }

    // MARK: - 点击

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rects = LongCapturePreviewLayout.rects(in: bounds)
        if rects.finishButton.contains(point) {
            press(.finish)
        } else if rects.pinButton.contains(point) {
            press(.pin)
        } else if rects.saveButton.contains(point) {
            press(.save)
        } else if rects.cancelButton.contains(point) {
            press(.cancel)
        }
    }

    /// 按钮动作（鼠标点击与 VoiceOver 按下走同一份）：还没拼出图时完成 / 贴图 / 保存不可用
    func press(_ button: PreviewButton) {
        switch button {
        case .finish: if state.canFinish { onFinish?() }
        case .pin: if state.canFinish { onPin?() }
        case .save: if state.canFinish { onSave?() }
        case .cancel: onCancel?()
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

    private func drawButton(_ rect: CGRect, title: String, primary: Bool, enabled: Bool, hovered: Bool) {
        let palette = PanelStyle.currentPalette
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if primary {
            (hovered ? palette.primaryHoverFillColor : palette.primaryFillColor)
                .withAlphaComponent(enabled ? 1 : 0.28).setFill()
        } else if enabled {
            (hovered ? palette.buttonHoverFillColor : palette.buttonFillColor).setFill()
        } else {
            palette.disabledFillColor.setFill()
        }
        path.fill()
        if palette.options.increaseContrast {
            palette.borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        let baseColor: NSColor = primary ? palette.textOnPrimary : palette.textPrimary
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: baseColor.withAlphaComponent(enabled ? 1 : palette.options.increaseContrast ? 0.55 : 0.4)
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                                 withAttributes: attributes)
    }
}
