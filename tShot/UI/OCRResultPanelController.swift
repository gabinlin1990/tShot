import Cocoa

/// 识别结果浮窗：只读、可选中复制的文本 + 「复制」/「关闭」按钮。
/// 层级比截图遮罩（NSWindow.Level.screenSaver = 1000）高一档，否则整块被遮罩盖住看不见。
/// 只吃 String（不碰 Vision），方便以后换识别引擎。
/// 精确档超时降级时（`canRefine`）：先展示快速档结果 + 提示行 + 复制按钮旁的「精确识别」按钮，
/// 用户点它再换成精确档结果。
final class OCRResultPanelController: NSWindowController {
    /// 窗口关闭时回调（服务层用它把 key window 还给截图遮罩）
    var onClose: (() -> Void)?
    /// 点「精确识别」回调（降级窗口才有）
    var onRefine: (() -> Void)?

    private var text: String
    /// 这次识别用的精度档位（快速档会在标题里标出来）
    private let level: OCRRecognitionLevel?
    private let canRefine: Bool
    private let textView = NSTextView()
    private let scrollView = NSScrollView()
    private let textCard = OCRTextCardView()
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private let refineButton = NSButton(title: "", target: nil, action: nil)
    private let openLinkButton = NSButton(title: "", target: nil, action: nil)
    private let hintLabel = NSTextField(labelWithString: "")
    private let refineSpinner = NSProgressIndicator()
    /// 二维码/条码里的链接（有才显示「打开链接」按钮）
    private var linkURL: URL?
    /// 是否识别到二维码/条码（决定窗口标题）
    private var isBarcode: Bool
    private var copyResetWork: DispatchWorkItem?
    private var isRefining = false

    /// 浮窗默认尺寸（点）；屏幕装不下会自动缩小
    static let preferredSize = CGSize(width: 420, height: 320)

    /// 底部按钮条 / 提示行尺寸（点）
    private enum Metrics {
        static let margin: CGFloat = 12
        static let buttonHeight: CGFloat = 28
        static let buttonWidth: CGFloat = 84
        static let buttonGap: CGFloat = 8
        static let hintHeight: CGFloat = 18
        static let hintGap: CGFloat = 4
    }

    init(text: String, screen: NSScreen?, level: OCRRecognitionLevel? = nil,
         canRefine: Bool = false, linkURL: URL? = nil, isBarcode: Bool = false) {
        self.text = text
        self.level = level
        self.canRefine = canRefine
        self.linkURL = linkURL
        self.isBarcode = isBarcode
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

    // MARK: - 降落态（快速结果 + 精确识别按钮）

    /// 用户点了「精确识别」：按钮禁用、提示改成识别中
    func beginRefining() {
        guard !isRefining else { return }
        isRefining = true
        refineButton.isEnabled = false
        refineButton.title = L10n.t("识别中…", "Recognizing…")
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.stringValue = L10n.t("正在精确识别，请稍候…", "Running accurate OCR, please wait…")
        refineSpinner.isHidden = false
        refineSpinner.startAnimation(nil)
        layoutContent()
    }

    /// 停下「识别中」转圈（成功 / 失败 / 关窗共用）
    private func stopRefineSpinner() {
        refineSpinner.stopAnimation(nil)
        refineSpinner.isHidden = true
    }

    /// 精确档识别成功：替换文本、标题去掉「快速档」、收起提示与按钮
    func applyAccurateResult(_ newText: String, linkURL: URL? = nil, isBarcode: Bool = false) {
        text = newText
        self.linkURL = linkURL
        self.isBarcode = isBarcode
        textView.string = newText
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        window?.title = Self.panelTitle(level: .accurate, isBarcode: isBarcode)
        isRefining = false
        stopRefineSpinner()
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        refineButton.isHidden = true
        openLinkButton.isHidden = (linkURL == nil)
        hintLabel.isHidden = true
        layoutContent()
    }

    /// 精确档失败：保留快速结果、按钮恢复可重试、提示里说明原因
    func failRefining(message: String) {
        isRefining = false
        stopRefineSpinner()
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        hintLabel.textColor = .systemOrange
        hintLabel.stringValue = message
        hintLabel.isHidden = false
        layoutContent()
    }

    // MARK: - 搭建

    private static func panelTitle(level: OCRRecognitionLevel?, isBarcode: Bool) -> String {
        if level == .fast { return L10n.t("识别结果（快速档）", "Recognized Text (Fast)") }
        if isBarcode { return L10n.t("识别结果（二维码 / 条码）", "Recognized Barcode") }
        return L10n.t("识别结果", "Recognized Text")
    }

    private func setUp(panel: OCRResultPanel) {
        panel.title = Self.panelTitle(level: level, isBarcode: isBarcode)
        copyButton.title = L10n.t("复制", "Copy")
        closeButton.title = L10n.t("关闭", "Close")
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        openLinkButton.title = L10n.t("打开链接", "Open Link")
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
        content.autoresizingMask = [.width, .height]

        // 文本区：圆角卡片底 + 透明 NSTextView（只读、可选中、长文本可滚动）；位置由 layoutContent 统一算
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: NSFont.systemFont(ofSize: 13, weight: .regular),
                                     .foregroundColor: NSColor.labelColor]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: 13)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        textView.textStorage?.addAttributes([.font: NSFont.systemFont(ofSize: 13),
                                             .foregroundColor: NSColor.labelColor,
                                             .paragraphStyle: paragraph],
                                            range: NSRange(location: 0, length: textView.string.utf16.count))

        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        content.addSubview(textCard)
        content.addSubview(scrollView)

        // 提示行（只在降级窗口出现，位于按钮条上方）
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.autoresizingMask = [.width]
        hintLabel.isHidden = !canRefine
        if canRefine {
            hintLabel.stringValue = L10n.t("已使用快速识别；需要更精准可点「精确识别」",
                                           "Fast result shown — click “Accurate OCR” for better accuracy")
        }
        content.addSubview(hintLabel)

        refineSpinner.style = .spinning
        refineSpinner.controlSize = .small
        refineSpinner.isIndeterminate = true
        refineSpinner.isDisplayedWhenStopped = false
        refineSpinner.isHidden = true
        refineSpinner.setAccessibilityLabel(L10n.t("正在精确识别", "Running accurate OCR"))
        content.addSubview(refineSpinner)

        // 按钮条：「关闭」在左、「复制」在右（默认动作位）；降级窗口在复制左边多一个「精确识别」
        closeButton.bezelStyle = .rounded
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        closeButton.target = self
        closeButton.action = #selector(closePanel(_:))
        closeButton.keyEquivalent = "\u{1b}"          // Esc = 关闭
        closeButton.keyEquivalentModifierMask = []
        content.addSubview(closeButton)

        copyButton.bezelStyle = .rounded
        copyButton.autoresizingMask = [.minXMargin, .maxYMargin]
        copyButton.target = self
        copyButton.action = #selector(copyAll(_:))
        copyButton.keyEquivalent = "\r"               // 回车 = 复制全部（默认蓝色按钮）
        copyButton.keyEquivalentModifierMask = []
        copyButton.toolTip = L10n.t("复制全部内容（回车）", "Copy all text (Return)")
        content.addSubview(copyButton)

        refineButton.bezelStyle = .rounded
        refineButton.autoresizingMask = [.minXMargin, .maxYMargin]
        refineButton.target = self
        refineButton.action = #selector(refineTapped(_:))
        refineButton.isHidden = !canRefine
        content.addSubview(refineButton)

        openLinkButton.bezelStyle = .rounded
        openLinkButton.autoresizingMask = [.minXMargin, .maxYMargin]
        openLinkButton.target = self
        openLinkButton.action = #selector(openLinkTapped(_:))
        openLinkButton.isHidden = (linkURL == nil)
        content.addSubview(openLinkButton)

        layoutContent()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// 按当前提示行/按钮显隐重排子视图（窗口缩放时靠 autoresizing 保持贴边）
    private func layoutContent() {
        guard let content = window?.contentView else { return }
        let bounds = content.bounds
        let m = Metrics.margin
        let w = Metrics.buttonWidth
        let h = Metrics.buttonHeight
        let gap = Metrics.buttonGap
        let buttonY = m
        let hintVisible = !hintLabel.isHidden
        let hintBlock = hintVisible ? Metrics.hintHeight + Metrics.hintGap : 0

        if hintVisible {
            let hintY = buttonY + h + Metrics.hintGap
            refineSpinner.frame = NSRect(x: m, y: hintY + (Metrics.hintHeight - 16) / 2,
                                         width: 16, height: 16)
            hintLabel.frame = NSRect(x: m + 20, y: hintY,
                                     width: bounds.width - m * 2 - 20, height: Metrics.hintHeight)
        }
        let scrollY = buttonY + h + 10 + hintBlock
        let textFrame = NSRect(x: m, y: scrollY,
                               width: bounds.width - m * 2,
                               height: bounds.height - scrollY - m)
        textCard.frame = textFrame
        scrollView.frame = textFrame

        // 从右往左排：复制（最右）→ 打开链接（可选）→ 精确识别（可选）→ 关闭（最左）
        let copyX = bounds.width - m - w
        copyButton.frame = NSRect(x: copyX, y: buttonY, width: w, height: h)
        var nextX = copyX - gap - w
        if !openLinkButton.isHidden {
            openLinkButton.frame = NSRect(x: nextX, y: buttonY, width: w, height: h)
            nextX -= gap + w
        }
        if !refineButton.isHidden {
            refineButton.frame = NSRect(x: nextX, y: buttonY, width: w, height: h)
            nextX -= gap + w
        }
        closeButton.frame = NSRect(x: nextX, y: buttonY, width: w, height: h)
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

    /// 「精确识别」：请求服务层用精确档重跑（或复用后台已经跑着的任务）
    @objc private func refineTapped(_ sender: Any?) {
        guard !isRefining else { return }
        onRefine?()
    }

    /// 「打开链接」：二维码/条码内容是可打开的网址时，用默认浏览器打开
    @objc private func openLinkTapped(_ sender: Any?) {
        guard let linkURL else { return }
        NSWorkspace.shared.open(linkURL)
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
        stopRefineSpinner()
        onRefine = nil
        textView.string = ""
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 结果文本的圆角卡片底（跟随系统深浅色；NSTextView 透明叠在上面）
private final class OCRTextCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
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
