import Cocoa

/// OCR 识别中的进度提示：「转圈 + 正在识别文字…」。
/// 贴在选区上方（放不下翻到下方），层级高于截图遮罩（screenSaver + 1），
/// 不抢键盘焦点（非激活面板）、不拦鼠标（ignoresMouseEvents）。
@MainActor
final class OCRProgressHUD {
    static let shared = OCRProgressHUD()

    /// 小浮窗固定尺寸（点）
    static let size = CGSize(width: 156, height: 40)

    private var panel: NSPanel?

    private init() {}

    /// 显示提示；`selectionScreen` 是选区的全局屏幕坐标（点），nil 时居中显示在主屏
    func show(selectionScreen: CGRect?) {
        hide()
        let screen = Self.screen(containing: selectionScreen)
        let screenFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = selectionScreen ?? CGRect(x: screenFrame.midX, y: screenFrame.midY, width: 0, height: 0)
        let frame = OCRGeometry.progressHUDFrame(selectionScreen: anchor, screen: screenFrame, size: Self.size)

        let panel = OCRProgressPanel(contentRect: frame)
        let content = OCRProgressView(frame: CGRect(origin: .zero, size: frame.size))
        panel.contentView = content
        panel.orderFrontRegardless()
        self.panel = panel
        content.postAccessibilityLayoutChanged()
    }

    /// 收起提示（识别结束、结果浮窗要出来时都先收）
    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    /// 选区中心点在哪块屏上（找不到就退回主屏 / 第一块屏）
    private static func screen(containing rect: CGRect?) -> NSScreen? {
        guard let rect else { return NSScreen.main ?? NSScreen.screens.first }
        let probe = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(probe) }
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}

/// 提示内容：小转圈 + 文字
private final class OCRProgressView: NSView {
    private let spinner = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.frame = CGRect(x: 12, y: (frameRect.height - 16) / 2, width: 16, height: 16)
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        spinner.startAnimation(nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    // MARK: - 无障碍（VoiceOver）

    /// 进度浮窗本身是一句状态文本（不抢键盘焦点），VoiceOver 能直接读到「正在识别文字…」
    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? { AccessibilityLabels.ocrProgress() }

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        // 底板：统一面板外观（按 Increase Contrast / Reduce Transparency 自动调底色 / 边框）
        PanelStyle.fillPanel(in: bounds, palette: palette)

        let text = AccessibilityLabels.ocrProgress()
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

/// 无边框非激活面板：能显示在遮罩之上，但不抢 key window、不吃鼠标
private final class OCRProgressPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, ignoresMouseEvents: true, floatingPanel: true)
    }
}
