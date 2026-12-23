import Cocoa

/// 延时截图倒计时提示：不抢焦点、不吃鼠标的小浮窗，显示「N 秒后截图」。
/// 倒计时期间再次按截图热键可取消（由 CaptureFlowController 取消任务并关窗）。
@MainActor
final class CaptureCountdownHUD {
    /// 点击 HUD 取消本次延时截图（与会话层再按一次热键取消同一条路径）
    var onCancel: (() -> Void)?
    private let panel: NSPanel
    private let contentView: CountdownView

    init() {
        let size = CGSize(width: 240, height: 84)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: visible.midX - size.width / 2,
                           y: visible.maxY - size.height - 56,
                           width: size.width, height: size.height)
        contentView = CountdownView(frame: CGRect(origin: .zero, size: size))
        panel = NSPanel(contentRect: frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        // 所有存储属性初始化完再挂闭包（提前捕获 self 在 Release 编译会报 used before initialized）
        contentView.onCancel = { [weak self] in self?.onCancel?() }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // isFloatingPanel 会改写 level → 必须先设它再设 level
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = contentView
        contentView.onCancel = { [weak self] in self?.onCancel?() }
        panel.orderFrontRegardless()
    }

    func update(seconds: Int) {
        contentView.text = L10n.t("\(seconds) 秒后截图", "Capturing in \(seconds)s")
        contentView.needsDisplay = true
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private final class CountdownView: NSView {
        var text = ""
        var onCancel: (() -> Void)?

        override var isOpaque: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func mouseDown(with event: NSEvent) {
            onCancel?()
        }

        override func draw(_ dirtyRect: NSRect) {
            PanelStyle.fillPanel(in: bounds)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let main: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ]
            let mainRect = CGRect(x: 8, y: bounds.midY - 8, width: bounds.width - 16, height: 28)
            (text as NSString).draw(in: mainRect, withAttributes: main)
            let hint = L10n.t("点击或再按截图热键取消", "Click or press the capture hotkey to cancel")
            let sub: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.6),
                .paragraphStyle: paragraph
            ]
            let subRect = CGRect(x: 8, y: 14, width: bounds.width - 16, height: 18)
            (hint as NSString).draw(in: subRect, withAttributes: sub)
        }
    }
}
