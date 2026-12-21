import Cocoa

class MaskWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    /// - Parameters:
    ///   - screen: 这块遮罩盖哪块屏
    ///   - screenshot: 触发时抓到的"冻结画面"，遮罩里画的不是真实窗口而是这张图
    init(screen: NSScreen, screenshot: CGImage) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        // 不透明窗口：整块屏幕都是我们画的一张图，底下没有任何别的窗口可以点到
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        setFrame(screen.frame, display: true)
        contentView = SelectionView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            screenshot: screenshot
        )
    }
}
