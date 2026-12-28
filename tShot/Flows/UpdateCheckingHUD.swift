import Cocoa

/// 手动「检查更新…」的轻提示：居中小浮窗「转圈 + 正在检查更新…」。
/// 非激活、不拦鼠标、不抢键盘焦点；由 `UpdateController` 在手动检查时显示，结果 / 报错时收起。
@MainActor
final class UpdateCheckingHUD {
    /// 小浮窗固定尺寸（点）
    static let size = CGSize(width: 176, height: 44)

    private var panel: NSPanel?
    /// 延迟显示的待执行任务（还没到点就被 `close()` 取消）
    private var pendingShow: Task<Void, Never>?

    /// 延迟 `delay` 秒后显示（极快返回时不会闪一下）；已显示则忽略
    func show(after delay: TimeInterval = 0) {
        guard panel == nil, pendingShow == nil else { return }
        pendingShow = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            self?.pendingShow = nil
            self?.showNow()
        }
    }

    /// 收起提示（含取消还没到点的延迟显示）
    func close() {
        pendingShow?.cancel()
        pendingShow = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func showNow() {
        guard panel == nil else { return }
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: screenFrame.midX - Self.size.width / 2,
                           y: screenFrame.midY - Self.size.height / 2 + 60,
                           width: Self.size.width, height: Self.size.height)
        let panel = FloatingPanel.make(contentRect: frame,
                                       level: .floating,
                                       ignoresMouseEvents: true,
                                       floatingPanel: true,
                                       contentView: UpdateCheckingView(frame: NSRect(origin: .zero, size: Self.size)))
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

/// 提示内容：小转圈 + 文字（与 `OCRProgressHUD` 同一套面板外观）
private final class UpdateCheckingView: NSView {
    private let spinner = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.frame = CGRect(x: 14, y: (frameRect.height - 16) / 2, width: 16, height: 16)
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        spinner.startAnimation(nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    // MARK: - 无障碍（VoiceOver）

    /// 提示本身是一句状态文本（不抢键盘焦点），VoiceOver 能直接读到「正在检查更新…」
    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? { AccessibilityLabels.updateChecking() }

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        PanelStyle.fillPanel(in: bounds, palette: palette)

        let text = AccessibilityLabels.updateChecking()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: palette.textPrimary
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: CGPoint(x: spinner.frame.maxX + 8, y: bounds.midY - size.height / 2),
            withAttributes: attributes
        )
    }
}
