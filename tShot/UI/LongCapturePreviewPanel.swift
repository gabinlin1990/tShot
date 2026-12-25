import Cocoa

/// 长截图模式的左侧悬浮预览面板（非激活面板：点上面的按钮不会抢走底层 App 的焦点）
final class LongCapturePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, view: LongCapturePreviewView) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: .screenSaver, floatingPanel: true)
        // 兜底：预览面板（选区铺满屏幕时可能压在选区上）不进入采样的画面
        sharingType = .none
        contentView = view
    }
}

/// 预览面板内容：方向 / 实时拼接预览 / 状态 / 警告 / 自动滚动开关 + 完成·保存·取消 按钮（全部自绘 + 自己命中）
final class LongCapturePreviewView: NSView {
    /// 是否显示「自动滚动 / 停止滚动」按钮（默认隐藏，后台开关控制）
    let showsAutoScroll: Bool

    init(frame: NSRect, showsAutoScroll: Bool = true) {
        self.showsAutoScroll = showsAutoScroll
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
        /// 自动滚动进行中（按钮文字 / 高亮跟着切）
        var isAutoScrolling = false
    }

    var state = State(canvas: nil, direction: nil, statusText: L10n.t("等待画面…", "Waiting for frames…"),
                      warningText: nil, canFinish: false) {
        didSet {
            needsDisplay = true
            // 按钮可用状态变了 → 元素清单变了（让 VoiceOver 重新读）；只是文字变了 → 值变了
            let hadWarning = !(oldValue.warningText ?? "").isEmpty
            let hasWarning = !(state.warningText ?? "").isEmpty
            if oldValue.canFinish != state.canFinish || hadWarning != hasWarning
                || oldValue.direction != state.direction
                || oldValue.isAutoScrolling != state.isAutoScrolling {
                postAccessibilityLayoutChanged()
            } else if oldValue.statusText != state.statusText {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    var onFinish: (() -> Void)?
    /// 「自动滚动 / 停止滚动」开关（真正的发事件 / 停发由 LongCaptureController 负责）
    var onToggleAutoScroll: (() -> Void)?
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
        L10n.t("完成 / 贴图 / 保存 / 取消按钮可由 VoiceOver 操作；自动滚动开关可开始或停止滚动",
               "Done, Pin, Save, and Cancel are available to VoiceOver; the auto scroll switch starts or stops scrolling")
    }

    override func accessibilityChildren() -> [Any]? {
        let items = AccessibilityItems.previewItems(bounds: bounds,
                                                    canFinish: state.canFinish,
                                                    statusText: state.statusText,
                                                    warningText: state.warningText,
                                                    direction: state.direction,
                                                    isAutoScrolling: state.isAutoScrolling,
                                                    showsAutoScroll: showsAutoScroll)
        return AccessibilityElementFactory.make(items, in: self) { [weak self] action, _ in
            guard case .preview(let button) = action else { return }
            self?.press(button)
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let rects = LongCapturePreviewLayout.rects(in: bounds, showsAutoScroll: showsAutoScroll)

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
        NSColor(calibratedWhite: 0, alpha: palette.options.reduceTransparency ? 0.55 : 0.35).setFill()
        viewportPath.fill()

        if let canvas = state.canvas {
            NSGraphicsContext.saveGraphicsState()
            viewportPath.addClip()
            let size = CGSize(width: canvas.width, height: canvas.height)
            let drawRect = LongCapturePreviewLayout.previewDrawRect(canvasSize: size, viewport: rects.preview)
            NSImage(cgImage: canvas, size: size).draw(in: drawRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawCenteredText(L10n.t("向下滚动页面开始拼接（仅支持向下）",
                                    "Scroll down to start stitching (down only)"), in: rects.preview,
                             color: palette.options.increaseContrast ? palette.textSecondary : palette.textMuted, size: 11)
        }

        palette.borderColor.withAlphaComponent(palette.options.increaseContrast ? 0.45 : 0.12).setStroke()
        viewportPath.lineWidth = 1
        viewportPath.stroke()

        // 状态 + 警告（自动滚动中：前面加一颗绿点，一眼看出滚动器在运行）
        if state.isAutoScrolling {
            let dot = NSBezierPath(ovalIn: CGRect(x: rects.status.minX + 2, y: rects.status.midY - 3,
                                                  width: 6, height: 6))
            NSColor(srgbRed: 0.35, green: 0.86, blue: 0.45, alpha: 1).setFill()
            dot.fill()
            var textRect = rects.status
            textRect.origin.x += 12
            textRect.size.width = max(0, textRect.width - 12)
            drawText(state.statusText, in: textRect,
                     font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                     color: palette.textPrimary)
        } else {
            drawText(state.statusText, in: rects.status,
                     font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                     color: palette.textPrimary)
        }
        if let warning = state.warningText {
            drawText(warning, in: rects.warning,
                     font: .systemFont(ofSize: 11, weight: .medium),
                     color: .systemOrange)
        }

        // 按钮（悬停高亮）：自动滚动开关（开启时显示；默认隐藏）+ 完成 / 贴图 / 保存 / 取消
        if showsAutoScroll {
            drawButton(rects.autoScrollButton,
                       title: AccessibilityLabels.previewAutoScrollButton(isScrolling: state.isAutoScrolling),
                       primary: state.isAutoScrolling,
                       enabled: true,
                       hovered: hoveredButton == .autoScroll,
                       glyph: state.isAutoScrolling ? "■" : "▼")
        }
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
        let rects = LongCapturePreviewLayout.rects(in: bounds, showsAutoScroll: showsAutoScroll)
        if showsAutoScroll, rects.autoScrollButton.contains(point) { return .autoScroll }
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
        let rects = LongCapturePreviewLayout.rects(in: bounds, showsAutoScroll: showsAutoScroll)
        if showsAutoScroll, rects.autoScrollButton.contains(point) {
            press(.autoScroll)
        } else if rects.finishButton.contains(point) {
            press(.finish)
        } else if rects.pinButton.contains(point) {
            press(.pin)
        } else if rects.saveButton.contains(point) {
            press(.save)
        } else if rects.cancelButton.contains(point) {
            press(.cancel)
        }
    }

    /// 按钮动作（鼠标点击与 VoiceOver 按下走同一份）：还没拼出图时完成 / 贴图 / 保存不可用；
    /// 自动滚动开关始终可用（权限检查在控制器里）
    func press(_ button: PreviewButton) {
        switch button {
        case .finish: if state.canFinish { onFinish?() }
        case .pin: if state.canFinish { onPin?() }
        case .save: if state.canFinish { onSave?() }
        case .cancel: onCancel?()
        case .autoScroll:
            if showsAutoScroll { onToggleAutoScroll?() }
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

    private func drawButton(_ rect: CGRect, title: String, primary: Bool, enabled: Bool, hovered: Bool,
                            glyph: String? = nil) {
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

        // 图标 + 文字当成一整段居中画（图标只是文字前缀，读屏标签仍是纯文字）
        let display = glyph.map { "\($0)  \(title)" } ?? title
        let baseColor: NSColor = primary ? .black : palette.textPrimary
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: baseColor.withAlphaComponent(enabled ? 1 : palette.options.increaseContrast ? 0.55 : 0.4)
        ]
        let size = (display as NSString).size(withAttributes: attributes)
        (display as NSString).draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                                   withAttributes: attributes)
    }
}
