import Cocoa

/// 识别结果浮窗：只读、可选中复制的文本 + 「复制」/「关闭」按钮。
/// 层级比截图遮罩（NSWindow.Level.screenSaver = 1000）高一档，否则整块被遮罩盖住看不见。
/// 只吃 String（不碰 Vision），方便以后换识别引擎。
final class OCRResultPanelController: NSWindowController {
    /// 窗口关闭时回调（服务层用它把 key window 还给截图遮罩）
    var onClose: (() -> Void)?

    private let text: String
    /// 这次识别用的精度档位（快速档会在标题里标出来）
    private let level: OCRRecognitionLevel?
    private let textView = NSTextView()
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private var copyResetWork: DispatchWorkItem?

    /// 浮窗默认尺寸（点）；屏幕装不下会自动缩小
    static let preferredSize = CGSize(width: 420, height: 320)

    init(text: String, screen: NSScreen?, level: OCRRecognitionLevel? = nil) {
        self.text = text
        self.level = level
        let panel = OCRResultPanel(
            contentRect: OCRResultPanelController.panelFrame(on: screen),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: panel)
        setUp(panel: panel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 浮到最前并接键盘（文本可选中，「复制」/⌘C 可用）
    func present() {
        guard let panel = window else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    // MARK: - 搭建

    private func setUp(panel: OCRResultPanel) {
        panel.title = level == .fast ? L10n.t("识别结果（快速档）", "Recognized Text (Fast)") : L10n.t("识别结果", "Recognized Text")
        copyButton.title = L10n.t("复制", "Copy")
        closeButton.title = L10n.t("关闭", "Close")
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 260, height: 180)
        // 必须高过截图遮罩（screenSaver = 1000），否则整块被遮罩盖住
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

        guard let content = panel.contentView else { return }
        let bounds = content.bounds
        content.autoresizingMask = [.width, .height]

        // 底部按钮条：28 高 + 上下留白
        let buttonHeight: CGFloat = 28
        let buttonWidth: CGFloat = 84
        let margin: CGFloat = 12
        let buttonY = margin
        let scrollFrame = NSRect(
            x: margin,
            y: buttonY + buttonHeight + 10,
            width: bounds.width - margin * 2,
            height: bounds.height - (buttonY + buttonHeight + 10) - margin
        )

        // 文本区：只读、可选中（NSTextView 放进 NSScrollView，长文本可滚动）
        textView.frame = NSRect(origin: .zero, size: scrollFrame.size)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text

        let scrollView = NSScrollView(frame: scrollFrame)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.documentView = textView
        content.addSubview(scrollView)

        // 「关闭」在左、「复制」在右（默认动作位），都贴在右下角随窗口缩放
        closeButton.bezelStyle = .rounded
        closeButton.frame = NSRect(x: bounds.width - margin - buttonWidth * 2 - 8,
                                   y: buttonY, width: buttonWidth, height: buttonHeight)
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        closeButton.target = self
        closeButton.action = #selector(closePanel(_:))
        closeButton.keyEquivalent = "\u{1b}"          // Esc = 关闭
        closeButton.keyEquivalentModifierMask = []
        content.addSubview(closeButton)

        copyButton.bezelStyle = .rounded
        copyButton.frame = NSRect(x: bounds.width - margin - buttonWidth,
                                  y: buttonY, width: buttonWidth, height: buttonHeight)
        copyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        copyButton.target = self
        copyButton.action = #selector(copyAll(_:))
        copyButton.keyEquivalent = "c"                // ⌘C = 复制
        copyButton.keyEquivalentModifierMask = [.command]
        content.addSubview(copyButton)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// 浮窗位置：居中在屏（优先传进来的那块屏）上，屏幕装不下就缩小
    private static func panelFrame(on screen: NSScreen?) -> CGRect {
        let size = preferredSize
        guard let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return CGRect(origin: .zero, size: size)
        }
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        return CGRect(
            x: visible.midX - width / 2,
            y: visible.midY - height / 2,
            width: width,
            height: height
        )
    }

    // MARK: - 动作

    /// 「复制」（或 ⌘C）：识别出的文本写入系统剪贴板，按钮短暂显示「已复制」
    @objc private func copyAll(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        copyResetWork?.cancel()
        copyButton.title = L10n.t("已复制", "Copied")
        let work = DispatchWorkItem { [weak self] in
            self?.copyButton.title = L10n.t("复制", "Copy")
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func closePanel(_ sender: Any?) {
        close()
    }

    /// 响应链上的 Esc（文本视图若把 Esc 吃掉也会走到这里）
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// 窗口关了：先让浮窗自己的关闭/释放流程走完，再通知外面（避免在自己回调里被释放）
    @objc private func panelWillClose(_ notification: Notification) {
        copyResetWork?.cancel()
        copyResetWork = nil
        copyButton.title = L10n.t("复制", "Copy")
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 面板子类：普通 NSPanel 不一定肯接键盘焦点，这里强制可以（Esc / 选文本 / ⌘C 都要 key）
private final class OCRResultPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            // Esc 兜底：文本视图/按钮 keyEquivalent 都没接住时直接关窗
            performClose(nil)
            return
        }
        super.keyDown(with: event)
    }
}
