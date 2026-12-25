import Cocoa

/// 自动化入口失败时的非阻塞轻提示（贴屏幕顶部居中，约 2.5 秒自动消失；不抢焦点、不吃鼠标）。
final class AutomationToastPresenter {
    static let shared = AutomationToastPresenter()

    private var panel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?

    private init() {}

    func show(message: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.show(message: message) }
            return
        }
        dismissWorkItem?.cancel()
        panel?.orderOut(nil)

        let size = AutomationToastView.preferredSize(for: message)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: visible.midX - size.width / 2,
                           y: visible.maxY - size.height - 14,
                           width: size.width,
                           height: size.height)
        let view = AutomationToastView(frame: CGRect(origin: .zero, size: size), message: message)
        let toast = FloatingPanel.make(contentRect: frame,
                                       level: FloatingPanel.aboveMaskLevel,
                                       ignoresMouseEvents: true,
                                       ignoresCycle: true,
                                       contentView: view)
        panel = toast
        toast.orderFrontRegardless()
        PanelStyle.fadeIn(toast)

        let work = DispatchWorkItem { [weak self, weak toast] in
            guard let self, let toast, self.panel === toast else { return }
            PanelStyle.fadeOut(toast) { [weak self, weak toast] in
                toast?.orderOut(nil)
                if let self, let toast, self.panel === toast { self.panel = nil }
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
}

private final class AutomationToastView: NSView {
    private let message: String
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let horizontalPadding: CGFloat = 16

    init(frame frameRect: NSRect, message: String) {
        self.message = message
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    static func preferredSize(for message: String) -> CGSize {
        let width = (message as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: min(max(width + horizontalPadding * 2, 120), 520), height: 38)
    }

    override func draw(_ dirtyRect: NSRect) {
        PanelStyle.fillPanel(in: bounds)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ]
        let textHeight = (message as NSString).size(withAttributes: attributes).height
        let rect = CGRect(x: Self.horizontalPadding,
                          y: (bounds.height - textHeight) / 2 + 1,
                          width: bounds.width - Self.horizontalPadding * 2,
                          height: textHeight)
        (message as NSString).draw(in: rect, withAttributes: attributes)
    }
}
