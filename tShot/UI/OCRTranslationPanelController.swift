import Cocoa

/// 译文浮窗：主面板的「翻译」开关按下后弹在它旁边，只显示译文。
/// 翻译相关控件都在这里（方向下拉 / 重试 / 复制译文），主面板永远只显示 OCR 原文。
/// 层级与主面板一致（screenSaver + 1，否则被截图遮罩盖住）。
final class OCRTranslationPanelController: NSWindowController {
    /// 用户自己关掉浮窗（红色关闭钮 / Esc）时回调：主面板据此把翻译开关拨回 off
    var onClose: (() -> Void)?
    /// 用户在浮窗里换了方向：主面板记住它，下次打开直接用同一方向
    var onSelectionChanged: ((TranslationDirectionSelection) -> Void)?

    private var text: String
    private let translator: any TextTranslating
    /// 本浮窗**自己的**翻译宿主视图（不跟主面板共用：AppKit 的 `addSubview` 会把视图从旧父视图摘走）
    private let translationHost: NSView
    private var selection: TranslationDirectionSelection
    private var directionStatuses: [TranslationDirection: TranslationAvailability]
    /// 定位基准：主面板 frame（present 时按当时的位置重算，主面板挪过也能贴对）
    private var mainPanelFrame: CGRect
    private let screen: NSScreen?

    private let textView = OCRTextView()
    private let scrollView = NSScrollView()
    private let textCard = OCRTextCardView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let directionPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let retryButton = NSButton(title: "", target: nil, action: nil)
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private let textParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        return paragraph
    }()

    private var translatedText: String?
    private var failureMessage: String?
    private var isTranslating = false
    private var translateTask: Task<Void, Never>?
    private var copyResetWork: DispatchWorkItem?

    /// 浮窗默认尺寸（主面板 frame 拿不到时兜底）
    static let preferredSize = CGSize(width: 420, height: 320)

    /// 状态行 / 面板最小尺寸（点）
    private enum Metrics {
        static let statusHeight: CGFloat = 18
        static let statusGap: CGFloat = 4
        static let contentGap: CGFloat = 10
        static let minPanelWidth: CGFloat = 260
        static let minPanelHeight: CGFloat = 180
    }

    init(text: String,
         translator: any TextTranslating,
         selection: TranslationDirectionSelection,
         directionStatuses: [TranslationDirection: TranslationAvailability],
         mainPanelFrame: CGRect,
         screen: NSScreen?) {
        self.text = text
        self.translator = translator
        self.translationHost = translator.makeHostView()
        self.selection = selection
        self.directionStatuses = directionStatuses
        self.mainPanelFrame = mainPanelFrame
        self.screen = screen
        let panel = OCRPanel(
            contentRect: CGRect(origin: mainPanelFrame.origin,
                                size: OCRTranslationPanelController.initialSize(for: mainPanelFrame)),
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

    /// 初始尺寸与主面板一致（主面板尺寸异常时回退默认尺寸）
    private static func initialSize(for mainPanelFrame: CGRect) -> CGSize {
        let width = mainPanelFrame.width > 0 ? mainPanelFrame.width : preferredSize.width
        let height = mainPanelFrame.height > 0 ? mainPanelFrame.height : preferredSize.height
        return CGSize(width: max(width, Metrics.minPanelWidth), height: max(height, Metrics.minPanelHeight))
    }

    /// 贴主面板弹出并自动开始翻译
    func present() {
        guard let panel = window else { return }
        panel.setFrame(placementFrame(), display: true)
        layoutContent()
        updateKeyViewLoop()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        startTranslation()
    }

    /// 主面板换了文本 / 方向（精确识别替换了原文、重新探测出可用方向）：用新参数重译
    func update(text: String,
                selection: TranslationDirectionSelection,
                directionStatuses: [TranslationDirection: TranslationAvailability],
                mainPanelFrame: CGRect?) {
        self.text = text
        self.selection = selection
        self.directionStatuses = directionStatuses
        if let mainPanelFrame { self.mainPanelFrame = mainPanelFrame }
        reloadDirectionPopUp()
        startTranslation()
    }

    /// 取消在飞的翻译任务（主面板收起开关 / 换了文本时调用）
    func cancelTranslation() {
        translateTask?.cancel()
        translateTask = nil
        isTranslating = false
        refreshStatus()
        refreshControls()
    }

    /// 主面板关窗 / 没有可用翻译方向时收起浮窗：内部关窗 + 取消任务，不回调 onClose（避免回调再触发关闭）
    func dismissWithoutNotifying() {
        onClose = nil
        cancelTranslation()
        close()
    }

    // MARK: - 搭建

    private func setUp(panel: OCRPanel) {
        panel.title = AccessibilityLabels.ocrTranslationTitle()
        panel.initialFirstResponder = textView
        retryButton.title = AccessibilityLabels.ocrTranslationRetry()
        copyButton.title = L10n.t("复制", "Copy")
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: Metrics.minPanelWidth, height: Metrics.minPanelHeight)
        // 必须高过截图遮罩（screenSaver = 1000），否则整块被遮罩盖住
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

        guard let content = panel.contentView else { return }
        content.autoresizingMask = [.width, .height]

        // 译文区：圆角卡片底 + 透明 NSTextView（只读、可选中、长文本可滚动）
        textView.defaultParagraphStyle = textParagraphStyle
        textView.typingAttributes = [.font: NSFont.systemFont(ofSize: 13, weight: .regular),
                                     .foregroundColor: NSColor.labelColor,
                                     .paragraphStyle: textParagraphStyle]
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
        textView.setAccessibilityLabel(AccessibilityLabels.ocrTranslationText())
        textView.setAccessibilityHelp(AccessibilityLabels.ocrTranslationTextHelp())
        textView.setAccessibilityIdentifier("ocr.translation.text")

        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        // 系统翻译会话宿主：铺满内容区、在最底层、不拦鼠标（系统下载语言包提示从浮窗弹出）。
        // 用本浮窗自己那一份（init 里 `translator.makeHostView()`），不去抢主面板的宿主。
        translationHost.frame = content.bounds
        translationHost.autoresizingMask = [.width, .height]
        content.addSubview(translationHost)
        content.addSubview(textCard)
        content.addSubview(scrollView)

        // 状态行（「翻译中…」/ 失败原因 / 空）
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.autoresizingMask = [.width]
        content.addSubview(statusLabel)

        // 底部：方向下拉（多方向时才有）在左，「重试」（失败后才有）与「复制」在右
        directionPopUp.target = self
        directionPopUp.action = #selector(directionChanged(_:))
        directionPopUp.autoresizingMask = [.minYMargin]
        directionPopUp.setAccessibilityLabel(AccessibilityLabels.ocrTranslationDirection())
        directionPopUp.setAccessibilityIdentifier("ocr.translation.direction")
        content.addSubview(directionPopUp)

        retryButton.bezelStyle = .rounded
        retryButton.autoresizingMask = [.minXMargin, .minYMargin]
        retryButton.target = self
        retryButton.action = #selector(retryTapped(_:))
        retryButton.isHidden = true
        retryButton.setAccessibilityLabel(AccessibilityLabels.ocrTranslationRetry())
        retryButton.setAccessibilityIdentifier("ocr.translation.retry")
        content.addSubview(retryButton)

        copyButton.bezelStyle = .rounded
        copyButton.autoresizingMask = [.minXMargin, .minYMargin]
        copyButton.target = self
        copyButton.action = #selector(copyTranslation(_:))
        copyButton.keyEquivalent = "\r"               // 回车 = 复制译文（默认蓝色按钮）
        copyButton.keyEquivalentModifierMask = []
        copyButton.toolTip = AccessibilityLabels.ocrTranslationCopyHint()
        copyButton.setAccessibilityLabel(AccessibilityLabels.ocrTranslationCopy())
        copyButton.setAccessibilityIdentifier("ocr.translation.copy")
        content.addSubview(copyButton)

        reloadDirectionPopUp()
        refreshStatus()
        refreshControls()
        layoutContent()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// 方向下拉：多方向才显示，选中项 = 当前方向
    private func reloadDirectionPopUp() {
        directionPopUp.removeAllItems()
        for direction in selection.directions {
            directionPopUp.addItem(withTitle: direction.displayLabel)
        }
        if let index = selection.directions.firstIndex(of: selection.selected) {
            directionPopUp.selectItem(at: index)
        }
        directionPopUp.isHidden = selection.directions.count <= 1
        updateDirectionTooltip()
    }

    /// 方向下拉悬停说明：按该方向的可用状态提示要不要下载语言包
    private func updateDirectionTooltip() {
        guard let availability = directionStatuses[selection.selected] else {
            directionPopUp.toolTip = nil
            return
        }
        if availability.needsDownload {
            directionPopUp.toolTip = L10n.t("首次翻译会由系统请求下载语言包，之后可离线使用",
                                            "First use asks the system to download the language pack; works offline afterwards")
        } else {
            directionPopUp.toolTip = L10n.t("用系统离线翻译当前文本", "Translate the text offline with the system translator")
        }
    }

    /// 面板最小宽度跟着可见控件走（方向下拉 / 重试出现后要把它们都放下），宽度不够就把窗口加宽
    private func updateMinPanelSize() {
        guard let panel = window else { return }
        let minimumWidth = max(Metrics.minPanelWidth,
                               OCRPanelButtonBar.translationPanelMinimumWidth(
                                   showsDirectionPopUp: !directionPopUp.isHidden,
                                   showsRetry: !retryButton.isHidden))
        if panel.minSize.width != minimumWidth {
            panel.minSize = NSSize(width: minimumWidth, height: Metrics.minPanelHeight)
        }
        if panel.frame.width < minimumWidth {
            var frame = panel.frame
            frame.size.width = minimumWidth
            panel.setFrame(frame, display: true)
        }
    }

    /// 按状态行 / 底部按钮重新排子视图（窗口缩放时靠 autoresizing 保持贴边）
    private func layoutContent() {
        updateMinPanelSize()
        guard let content = window?.contentView else { return }
        let bounds = content.bounds
        let m = OCRPanelButtonBar.margin
        let w = OCRPanelButtonBar.buttonWidth
        let h = OCRPanelButtonBar.buttonHeight
        let gap = OCRPanelButtonBar.buttonGap
        let buttonY = m
        var cursorY = buttonY + h

        if !statusLabel.isHidden {
            let statusY = cursorY + Metrics.statusGap
            statusLabel.frame = NSRect(x: m, y: statusY,
                                       width: bounds.width - m * 2, height: Metrics.statusHeight)
            cursorY = statusY + Metrics.statusHeight
        }
        let scrollY = cursorY + Metrics.contentGap
        let textFrame = NSRect(x: m, y: scrollY,
                               width: bounds.width - m * 2,
                               height: bounds.height - scrollY - m)
        textCard.frame = textFrame
        scrollView.frame = textFrame

        // 从右往左：复制（最右）→ 重试（失败后才有）；方向下拉占左侧剩余宽度
        let copyX = OCRPanelButtonBar.originsFromRight(buttonCount: 1, panelWidth: bounds.width)[0]
        copyButton.frame = NSRect(x: copyX, y: buttonY, width: w, height: h)
        var nextX = copyX - gap - w
        if !retryButton.isHidden {
            retryButton.frame = NSRect(x: nextX, y: buttonY, width: w, height: h)
            nextX -= gap + w
        }
        if !directionPopUp.isHidden {
            directionPopUp.frame = NSRect(x: m, y: buttonY, width: max(0, nextX - m), height: h)
        }
        updateKeyViewLoop()
    }

    /// 显式键盘焦点顺序（跳过隐藏控件）：译文文本区 → 方向下拉 → 重试 → 复制 → 译文文本区
    private func updateKeyViewLoop() {
        var chain: [NSView] = [textView]
        if !directionPopUp.isHidden { chain.append(directionPopUp) }
        if !retryButton.isHidden { chain.append(retryButton) }
        chain.append(copyButton)
        for (index, view) in chain.enumerated() {
            view.nextKeyView = chain[(index + 1) % chain.count]
        }
    }

    // MARK: - 定位

    /// 译文浮窗 frame：贴主面板右侧（放不下贴左侧，两侧都放不下放主面板正下方）
    private func placementFrame() -> CGRect {
        let size = Self.initialSize(for: mainPanelFrame)
        guard let visible = (screen ?? window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return CGRect(origin: mainPanelFrame.origin, size: size)
        }
        return OCRTranslationPanelPlacement.frame(size: size,
                                                  mainPanelFrame: mainPanelFrame,
                                                  visibleFrame: visible)
    }

    // MARK: - 翻译

    /// 用当前文本 + 当前方向翻译（先取消在飞的旧任务）
    private func startTranslation() {
        translateTask?.cancel()
        translateTask = nil
        let direction = selection.selected
        let sourceText = text
        let translator = self.translator
        let host = translationHost
        isTranslating = true
        failureMessage = nil
        translatedText = nil
        setDisplayedText("")
        refreshStatus()
        refreshControls()
        layoutContent()
        translateTask = Task { @MainActor [weak self] in
            do {
                let translated = try await translator.translate(sourceText, direction: direction, in: host)
                guard !Task.isCancelled, let self, self.text == sourceText else { return }
                self.translateTask = nil
                self.isTranslating = false
                self.failureMessage = nil
                self.translatedText = translated
                self.setDisplayedText(translated)
                self.refreshStatus()
                self.refreshControls()
                self.layoutContent()
            } catch {
                guard !Task.isCancelled, let self, self.text == sourceText else { return }
                self.translateTask = nil
                self.isTranslating = false
                self.translatedText = nil
                self.failureMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.setDisplayedText("")
                self.refreshStatus()
                self.refreshControls()
                self.layoutContent()
            }
        }
    }

    /// 译文文本区内容
    private func setDisplayedText(_ value: String) {
        textView.string = value
        let fullRange = NSRange(location: 0, length: (value as NSString).length)
        if fullRange.length > 0 {
            textView.textStorage?.addAttributes([.font: NSFont.systemFont(ofSize: 13),
                                                 .foregroundColor: NSColor.labelColor,
                                                 .paragraphStyle: textParagraphStyle],
                                                range: fullRange)
        }
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    /// 状态行：「翻译中…」/ 失败原因（橙色）/ 隐藏
    private func refreshStatus() {
        let previous = statusLabel.stringValue
        if isTranslating {
            statusLabel.stringValue = L10n.t("翻译中…", "Translating…")
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.isHidden = false
        } else if let failureMessage {
            statusLabel.stringValue = failureMessage
            statusLabel.textColor = .systemOrange
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
        }
        if statusLabel.stringValue != previous, !statusLabel.isHidden, window?.isVisible == true {
            // VoiceOver 能跟着听到状态变化（翻译中 / 失败原因）
            NSAccessibility.post(element: statusLabel, notification: .valueChanged)
        }
    }

    /// 控件可用性：翻译中禁用方向下拉、「重试」只有失败后才有、还没有译文时「复制」禁用
    private func refreshControls() {
        directionPopUp.isEnabled = !isTranslating
        retryButton.isHidden = isTranslating || failureMessage == nil
        copyButton.isEnabled = !isTranslating && translatedText != nil
    }

    // MARK: - 动作

    @objc private func directionChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard selection.directions.indices.contains(index) else { return }
        let direction = selection.directions[index]
        guard direction != selection.selected else { return }
        selection.selected = direction
        updateDirectionTooltip()
        onSelectionChanged?(selection)
        startTranslation()
    }

    @objc private func retryTapped(_ sender: Any?) {
        startTranslation()
    }

    /// 复制译文到系统剪贴板，按钮短暂显示「已复制」
    @objc private func copyTranslation(_ sender: Any?) {
        guard let translatedText, !translatedText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(translatedText, forType: .string)

        copyResetWork?.cancel()
        copyButton.title = L10n.t("已复制", "Copied")
        let work = DispatchWorkItem { [weak self] in
            self?.copyButton.title = L10n.t("复制", "Copy")
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 响应链上的 Esc（文本视图若把 Esc 吃掉也会走到这里）
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// 窗口关了：先让浮窗自己的关闭/释放流程走完，再通知主面板把翻译开关拨回 off
    @objc private func panelWillClose(_ notification: Notification) {
        copyResetWork?.cancel()
        copyResetWork = nil
        copyButton.title = L10n.t("复制", "Copy")
        translateTask?.cancel()
        translateTask = nil
        textView.string = ""
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}
