import Cocoa

/// 识别结果浮窗：只读、可选中复制的 OCR **原文** + 「关闭」/「翻译」开关/「复制」按钮。
/// 层级比截图遮罩（NSWindow.Level.screenSaver = 1000）高一档，否则整块被遮罩盖住看不见。
/// 只吃 String（不碰 Vision），方便以后换识别引擎。
/// 两段式（`accuratePending`）：先展示快速档结果 + 提示行「正在精确识别…」+「取消」按钮；精确档结果到了
/// 直接替换（用户没动过）或先压着（用户已选中 / 复制 / 翻译了快速结果，点「精确识别」才替换，见 `OCRPanelStageState`）。
/// 译文不在这里显示：底部「翻译」开关按下后弹旁边的译文浮窗（`OCRTranslationPanelController`）。
final class OCRResultPanelController: NSWindowController, NSTextViewDelegate {
    /// 窗口关闭时回调（服务层用它把 key window 还给截图遮罩）
    var onClose: (() -> Void)?
    /// 点「精确识别」回调（服务层用精确档重跑；压着的精确结果直接用时不回调）
    var onRefine: (() -> Void)?
    /// 点「取消」回调（服务层用：停止精确档并尽快结束 OCR helper）
    var onCancel: (() -> Void)?

    private var text: String
    /// 这次识别用的精度档位（快速档会在标题里标出来）
    private let level: OCRRecognitionLevel?
    /// 两段式展示 / 草稿保护状态机（纯逻辑）
    private var stage: OCRPanelStageState
    private let textView = OCRTextView()
    private let scrollView = NSScrollView()
    private let textCard = OCRTextCardView()
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private let refineButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let openLinkButton = NSButton(title: "", target: nil, action: nil)
    private let hintLabel = NSTextField(labelWithString: "")
    /// 顶部条码提示行（识别到二维码 / 条形码时才显示）
    private let barcodeNoticeLabel = NSTextField(labelWithString: "")
    private let refineSpinner = NSProgressIndicator()
    /// 二维码/条码里的链接（有才显示「打开链接」按钮）
    private var linkURL: URL?
    /// 是否识别到二维码/条码（决定窗口标题）
    private var isBarcode: Bool
    /// 顶部条码提示文案（「识别到二维码（QR）」；nil = 没识别到码）
    private var barcodeNotice: String?
    private var copyResetWork: DispatchWorkItem?

    // 翻译：只有系统支持离线翻译、且有可用方向时才显示「翻译」开关；
    // 译文与翻译控件（方向下拉 / 重试 / 复制译文）都在旁边的译文浮窗里
    private let translator: (any TextTranslating)?
    private let translationToggleButton = NSButton(title: "", target: nil, action: nil)
    private var translationPanel: OCRTranslationPanelController?
    private var directionSelection: TranslationDirectionSelection?
    private var directionStatuses: [TranslationDirection: TranslationAvailability] = [:]
    private var translationCheckTask: Task<Void, Never>?
    private let textParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        return paragraph
    }()
    /// 提示行：精确识别提示（含失败原因）
    private var hint: (message: String, color: NSColor)?

    /// 浮窗默认尺寸（点）；屏幕装不下会自动缩小
    static let preferredSize = CGSize(width: 420, height: 320)

    /// 提示行 / 面板最小尺寸（点；按钮条尺寸统一走 `OCRPanelButtonBar`）
    private enum Metrics {
        static let hintHeight: CGFloat = 18
        static let hintGap: CGFloat = 4
        static let contentGap: CGFloat = 10
        static let minPanelWidth: CGFloat = 260
        static let minPanelHeight: CGFloat = 180
    }

    init(text: String, screen: NSScreen?, level: OCRRecognitionLevel? = nil,
         accuratePending: Bool = false, linkURL: URL? = nil, isBarcode: Bool = false,
         barcodeNotice: String? = nil,
         translator: (any TextTranslating)? = nil) {
        self.text = text
        self.level = level
        self.stage = OCRPanelStageState(twoPhase: accuratePending)
        self.linkURL = linkURL
        self.isBarcode = isBarcode
        self.barcodeNotice = barcodeNotice
        self.translator = translator
        let panel = OCRPanel(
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

    /// 浮到最前并接键盘（文本可选中，「复制」/⌘C 可用；Tab 在文本区与按钮之间循环）
    func present() {
        guard let panel = window else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        updateKeyViewLoop()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        probeTranslationAvailability()
    }

    // MARK: - 两段式（快速结果 + 正在精确识别… / 精确结果 / 取消 / 草稿保护）

    /// 主进程回了「开始精确识别」（`ocrRefineState(begin)`）：面板已由 `refineTapped` 进入等待态，这里只刷新
    func beginRefining() {
        refreshStageUI()
    }

    /// 精确档识别成功（来自主进程 `ocrRefineState(done)`）：按草稿策略替换 / 先压着 / 忽略
    func applyAccurateResult(_ newText: String, linkURL: URL? = nil, isBarcode: Bool = false,
                             barcodeNotice: String? = nil) {
        let payload = OCRPanelStageState.AccuratePayload(text: newText, linkURL: linkURL,
                                                         isBarcode: isBarcode,
                                                         barcodeNotice: barcodeNotice)
        switch stage.accurateArrived(payload) {
        case .apply(let accepted):
            applyAccurateNow(accepted)
        case .hold:
            refreshStageUI()
        case .showFastOnly(let message):
            hint = (message, .systemOrange)
            refreshStageUI()
        case .ignore:
            break
        }
    }

    /// 精确档失败 / 没识别到文字：保留快速结果、按钮恢复可重试、提示里说明原因
    func failRefining(message: String) {
        switch stage.accurateFailed(message) {
        case .showFastOnly(let notice):
            hint = (notice, .systemOrange)
            refreshStageUI()
        case .apply, .hold, .ignore:
            break
        }
    }

    /// 把精确结果真正换上屏（标题去掉「快速档」、收起提示与按钮）
    private func applyAccurateNow(_ payload: OCRPanelStageState.AccuratePayload) {
        text = payload.text
        linkURL = payload.linkURL
        isBarcode = payload.isBarcode
        applyBarcodeNotice(payload.barcodeNotice)
        setDisplayedText(payload.text)
        window?.title = Self.panelTitle(level: .accurate, isBarcode: isBarcode)
        openLinkButton.isHidden = (payload.linkURL == nil)
        hint = nil
        refreshStageUI()
        // 原文变了：重新探测可用翻译方向（开关开着就自动用新文本重译，没有可用方向就拨回 off 并收窗）
        probeTranslationAvailability()
    }

    /// 按当前状态机模式刷新提示行 / 转圈 / 按钮显隐，再统一重排
    private func refreshStageUI() {
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        switch stage.mode {
        case .awaitingAccurate:
            hint = (L10n.t("正在精确识别…", "Running accurate OCR…"), .secondaryLabelColor)
            refineButton.isHidden = true
            cancelButton.isHidden = false
            startSpinner()
        case .finalResult:
            hint = nil
            refineButton.isHidden = true
            cancelButton.isHidden = true
            stopRefineSpinner()
        case .heldAccurate:
            hint = (L10n.t("精确识别已完成，点「精确识别」替换当前文本",
                           "Accurate OCR is ready — click “Accurate OCR” to replace the text"),
                    .secondaryLabelColor)
            refineButton.isHidden = false
            cancelButton.isHidden = true
            stopRefineSpinner()
        case .fastOnly:
            refineButton.isHidden = false
            cancelButton.isHidden = true
            stopRefineSpinner()
        }
        refreshHint()
        layoutContent()
    }

    private func startSpinner() {
        refineSpinner.isHidden = false
        refineSpinner.startAnimation(nil)
    }

    /// 停下「识别中」转圈（成功 / 失败 / 取消 / 关窗共用）
    private func stopRefineSpinner() {
        refineSpinner.stopAnimation(nil)
        refineSpinner.isHidden = true
    }

    // MARK: - 草稿保护（用户动过快速结果）

    /// 文本区选中范围变化：选中了文字（长度 > 0）= 用户已经在用快速结果，后到的精确结果不再覆盖
    func textViewDidChangeSelection(_ notification: Notification) {
        guard textView.selectedRange().length > 0 else { return }
        stage.userDidEngage(.selectionChanged)
    }

    // MARK: - 搭建

    private static func panelTitle(level: OCRRecognitionLevel?, isBarcode: Bool) -> String {
        AccessibilityLabels.ocrResultTitle(isFast: level == .fast, isBarcode: isBarcode)
    }

    private func setUp(panel: OCRPanel) {
        panel.title = Self.panelTitle(level: level, isBarcode: isBarcode)
        panel.initialFirstResponder = textView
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
        panel.minSize = NSSize(width: Metrics.minPanelWidth, height: Metrics.minPanelHeight)
        // 必须高过截图遮罩（screenSaver = 1000），否则整块被遮罩盖住
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

        guard let content = panel.contentView else { return }
        content.autoresizingMask = [.width, .height]

        // 文本区：圆角卡片底 + 透明 NSTextView（只读、可选中、长文本可滚动）；位置由 layoutContent 统一算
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
        textView.setAccessibilityLabel(AccessibilityLabels.ocrResultText())
        textView.setAccessibilityHelp(AccessibilityLabels.ocrResultTextHelp())
        textView.setAccessibilityIdentifier("ocr.result.text")
        textView.delegate = self
        textView.onUserCopy = { [weak self] in self?.stage.userDidEngage(.copied) }
        setDisplayedText(text)

        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        if let translator {
            // 系统翻译会话宿主：铺满内容区、在最底层、不拦鼠标（系统下载语言包提示从浮窗弹出）。
            // 每个浮窗一份自己的宿主：共用一个的话，译文浮窗一开就会把这份从主面板摘走。
            let host = translator.makeHostView()
            host.frame = content.bounds
            host.autoresizingMask = [.width, .height]
            content.addSubview(host)
        }
        content.addSubview(textCard)
        content.addSubview(scrollView)

        // 提示行（精确识别提示，位于按钮条上方）
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.autoresizingMask = [.width]
        content.addSubview(hintLabel)

        // 顶部条码提示行（识别到二维码 / 条形码时显示，带 qrcode 图标）
        barcodeNoticeLabel.lineBreakMode = .byTruncatingTail
        barcodeNoticeLabel.maximumNumberOfLines = 1
        barcodeNoticeLabel.autoresizingMask = [.width]
        barcodeNoticeLabel.setAccessibilityIdentifier("ocr.result.barcodeNotice")
        applyBarcodeNotice(barcodeNotice)
        content.addSubview(barcodeNoticeLabel)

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
        refineButton.isHidden = true
        content.addSubview(refineButton)

        // 「取消」：两段式等精确档期间显示（停止精确档、保留快速结果；关窗同样会取消）
        cancelButton.bezelStyle = .rounded
        cancelButton.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped(_:))
        cancelButton.title = L10n.t("取消", "Cancel")
        cancelButton.isHidden = true
        cancelButton.setAccessibilityIdentifier("ocr.result.cancel")
        content.addSubview(cancelButton)

        openLinkButton.bezelStyle = .rounded
        openLinkButton.autoresizingMask = [.minXMargin, .maxYMargin]
        openLinkButton.target = self
        openLinkButton.action = #selector(openLinkTapped(_:))
        openLinkButton.isHidden = (linkURL == nil)
        content.addSubview(openLinkButton)

        // 翻译开关：探测到系统支持且存在可用方向后才显示（按下 = 在旁边的译文浮窗里显示译文）
        translationToggleButton.bezelStyle = .rounded
        translationToggleButton.setButtonType(.pushOnPushOff)
        translationToggleButton.title = AccessibilityLabels.ocrTranslationToggle()
        translationToggleButton.autoresizingMask = [.minXMargin, .maxYMargin]
        translationToggleButton.target = self
        translationToggleButton.action = #selector(translationToggleTapped(_:))
        translationToggleButton.isHidden = true
        translationToggleButton.setAccessibilityLabel(AccessibilityLabels.ocrTranslationToggle())
        translationToggleButton.setAccessibilityIdentifier("ocr.result.translate")
        setTranslationToggle(on: false)
        content.addSubview(translationToggleButton)

        refreshStageUI()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// 按当前提示行 / 按钮显隐重排子视图（窗口缩放时靠 autoresizing 保持贴边）
    private func layoutContent() {
        updateMinPanelSize()
        guard let content = window?.contentView else { return }
        let bounds = content.bounds
        let m = OCRPanelButtonBar.margin
        let w = OCRPanelButtonBar.buttonWidth
        let h = OCRPanelButtonBar.buttonHeight
        let buttonY = m
        var cursorY = buttonY + h

        if !hintLabel.isHidden {
            let hintY = cursorY + Metrics.hintGap
            refineSpinner.frame = NSRect(x: m, y: hintY + (Metrics.hintHeight - 16) / 2,
                                         width: 16, height: 16)
            hintLabel.frame = NSRect(x: m + 20, y: hintY,
                                     width: bounds.width - m * 2 - 20, height: Metrics.hintHeight)
            cursorY = hintY + Metrics.hintHeight
        }
        if !barcodeNoticeLabel.isHidden {
            let noticeY = cursorY + Metrics.hintGap
            barcodeNoticeLabel.frame = NSRect(x: m, y: noticeY,
                                              width: bounds.width - m * 2, height: Metrics.hintHeight)
            cursorY = noticeY + Metrics.hintHeight
        }
        let scrollY = cursorY + Metrics.contentGap
        let textFrame = NSRect(x: m, y: scrollY,
                               width: bounds.width - m * 2,
                               height: bounds.height - scrollY - m)
        textCard.frame = textFrame
        scrollView.frame = textFrame

        // 从右往左排：复制（最右）→ 打开链接 → 精确识别 → 取消 → 翻译开关 → 关闭（最左）
        var buttons: [NSButton] = [copyButton]
        if !openLinkButton.isHidden { buttons.append(openLinkButton) }
        if !refineButton.isHidden { buttons.append(refineButton) }
        if !cancelButton.isHidden { buttons.append(cancelButton) }
        if !translationToggleButton.isHidden { buttons.append(translationToggleButton) }
        buttons.append(closeButton)
        let origins = OCRPanelButtonBar.originsFromRight(buttonCount: buttons.count,
                                                        panelWidth: bounds.width)
        for (button, x) in zip(buttons, origins) {
            button.frame = NSRect(x: x, y: buttonY, width: w, height: h)
        }
        updateKeyViewLoop()
    }

    /// 按钮条要放得下所有可见按钮：更新面板最小宽度，窗口不够宽就加宽（窄到极限也不会重叠）
    private func updateMinPanelSize() {
        guard let panel = window else { return }
        let minimumWidth = max(Metrics.minPanelWidth,
                               OCRPanelButtonBar.mainPanelMinimumWidth(
                                   showsTranslateToggle: !translationToggleButton.isHidden,
                                   showsRefine: !refineButton.isHidden,
                                   showsOpenLink: !openLinkButton.isHidden,
                                   showsCancel: !cancelButton.isHidden))
        if panel.minSize.width != minimumWidth {
            panel.minSize = NSSize(width: minimumWidth, height: Metrics.minPanelHeight)
        }
        if panel.frame.width < minimumWidth {
            var frame = panel.frame
            frame.size.width = minimumWidth
            panel.setFrame(frame, display: true)
        }
    }

    /// 显式键盘焦点顺序（跳过隐藏控件）：文本区 → 关闭 → 复制 → 精确识别 → 取消 → 打开链接 → 翻译开关 → 文本区
    private func updateKeyViewLoop() {
        var chain: [NSView] = [textView, closeButton, copyButton]
        if !refineButton.isHidden { chain.append(refineButton) }
        if !cancelButton.isHidden { chain.append(cancelButton) }
        if !openLinkButton.isHidden { chain.append(openLinkButton) }
        if !translationToggleButton.isHidden { chain.append(translationToggleButton) }
        for (index, view) in chain.enumerated() {
            view.nextKeyView = chain[(index + 1) % chain.count]
        }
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

    /// 「复制」（或 ⌘C）：把 OCR 原文写入系统剪贴板，按钮短暂显示「已复制」
    @objc private func copyAll(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textView.string, forType: .string)
        stage.userDidEngage(.copied)

        copyResetWork?.cancel()
        copyButton.title = L10n.t("已复制", "Copied")
        let work = DispatchWorkItem { [weak self] in
            self?.copyButton.title = L10n.t("复制", "Copy")
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 「精确识别」：压着精确结果时直接换上屏；否则请服务层用精确档重跑（失败 / 取消后的重试）
    @objc private func refineTapped(_ sender: Any?) {
        switch stage.refineTapped() {
        case .applyHeld(let payload):
            applyAccurateNow(payload)
        case .requestRetry:
            refreshStageUI()
            onRefine?()
        case .none:
            break
        }
    }

    /// 「取消」：停止等精确档（保留快速结果 + 「精确识别」可重试），并通知主进程杀掉 OCR helper
    @objc private func cancelTapped(_ sender: Any?) {
        guard stage.userCancelled() else { return }
        hint = (L10n.t("已取消精确识别，显示快速结果", "Accurate OCR cancelled; showing the fast result"),
                .secondaryLabelColor)
        refreshStageUI()
        onCancel?()
    }

    /// 「打开链接」：二维码/条码内容是可打开的网址时，用默认浏览器打开
    @objc private func openLinkTapped(_ sender: Any?) {
        guard let linkURL else { return }
        NSWorkspace.shared.open(linkURL)
    }

    @objc private func closePanel(_ sender: Any?) {
        close()
    }

    // MARK: - 翻译（主面板只有开关，译文与翻译控件都在旁边的译文浮窗里）

    /// 开关按下 / 弹起：on → 弹出译文浮窗并翻译；off → 收起浮窗并取消在飞的任务
    @objc private func translationToggleTapped(_ sender: Any?) {
        if isTranslationOn {
            showTranslationPanel()
        } else {
            hideTranslationPanel()
            // 用户已经按了翻译（在翻快速结果）：后到的精确结果不再覆盖当前文本
            stage.userDidEngage(.translationToggled)
        }
        setTranslationToggle(on: isTranslationOn)
    }

    /// 翻译开关当前是否按下
    private var isTranslationOn: Bool { translationToggleButton.state == .on }

    /// 同步开关状态与它的悬停说明 / 无障碍帮助
    private func setTranslationToggle(on: Bool) {
        translationToggleButton.state = on ? .on : .off
        let help = AccessibilityLabels.ocrTranslationToggleHelp(isOn: on)
        translationToggleButton.toolTip = help
        translationToggleButton.setAccessibilityHelp(help)
    }

    /// 探测当前文本的可用翻译方向（进浮窗、原文被精确结果替换时调用）：
    /// 有可用方向 → 显示「翻译」开关并保存方向；开关开着就用新文本重译；
    /// 系统不支持 / 文本为空 / 没有任何可用方向 → 开关拨回 off、收起译文浮窗。
    private func probeTranslationAvailability() {
        translationCheckTask?.cancel()
        translationCheckTask = nil
        guard let translator, translator.isSupported, !text.isEmpty else {
            deactivateTranslation()
            return
        }
        // 原文换了：先停掉旧文本的翻译（新文本要重新翻）
        translationPanel?.cancelTranslation()
        let probeText = text
        let detected = TranslationLanguageDetector.detect(probeText)
        let uiLanguage = L10n.language
        translationCheckTask = Task { @MainActor [weak self] in
            var statuses: [TranslationDirection: TranslationAvailability] = [:]
            for direction in TranslationDirectionPolicy.presetDirections {
                if Task.isCancelled { return }
                statuses[direction] = await translator.availability(of: direction, text: probeText)
            }
            guard let self, !Task.isCancelled, self.text == probeText else { return }
            self.translationCheckTask = nil
            guard let selection = TranslationDirectionPolicy.selection(statuses: statuses,
                                                                       detectedSource: detected,
                                                                       uiLanguage: uiLanguage) else {
                // 新文本下没有可用方向：开关拨回 off 并收起译文浮窗
                self.deactivateTranslation()
                return
            }
            self.directionStatuses = statuses
            self.installTranslationSelection(selection)
            if self.isTranslationOn {
                // 开关还按着（精确识别换了文本 / 重新探测出方向）：用新文本 + 新方向重译
                self.translationPanel?.update(text: probeText,
                                              selection: selection,
                                              directionStatuses: statuses,
                                              mainPanelFrame: self.window?.frame)
            }
        }
    }

    /// 探测到可用方向：保存方向、显示「翻译」开关（译文浮窗里的下拉也用它）
    private func installTranslationSelection(_ selection: TranslationDirectionSelection) {
        directionSelection = selection
        setTranslationToggle(on: isTranslationOn)
        if translationToggleButton.isHidden {
            translationToggleButton.isHidden = false
        }
        layoutContent()
    }

    /// 没有可用翻译方向（系统不支持 / 文本为空）：开关拨回 off、收起译文浮窗与开关本身
    private func deactivateTranslation() {
        directionSelection = nil
        directionStatuses = [:]
        let controller = translationPanel
        translationPanel = nil
        setTranslationToggle(on: false)
        controller?.dismissWithoutNotifying()
        guard !translationToggleButton.isHidden else { return }
        translationToggleButton.isHidden = true
        layoutContent()
    }

    /// 开关拨到 on：懒创建译文浮窗，贴主面板弹出并立即翻译
    private func showTranslationPanel() {
        guard let translator, let selection = directionSelection, !text.isEmpty else {
            setTranslationToggle(on: false)
            return
        }
        let controller: OCRTranslationPanelController
        if let existing = translationPanel {
            controller = existing
        } else {
            controller = OCRTranslationPanelController(text: text,
                                                       translator: translator,
                                                       selection: selection,
                                                       directionStatuses: directionStatuses,
                                                       mainPanelFrame: window?.frame ?? .zero,
                                                       screen: window?.screen)
            controller.onClose = { [weak self, weak controller] in
                // 用户自己关掉译文浮窗（红叉 / Esc）：把开关拨回 off（已经收过就不再处理，避免来回回调）
                guard let self, let controller, self.translationPanel === controller else { return }
                self.translationPanel = nil
                self.setTranslationToggle(on: false)
                if let panel = self.window, panel.isVisible {
                    panel.makeKeyAndOrderFront(nil)
                }
            }
            controller.onSelectionChanged = { [weak self] newSelection in
                // 记住用户在浮窗里选的方向：收起再打开时沿用
                self?.directionSelection = newSelection
            }
            translationPanel = controller
        }
        controller.present()
    }

    /// 开关拨回 off：收起译文浮窗并取消在飞的翻译（不回调触发再次关闭）
    private func hideTranslationPanel() {
        guard let controller = translationPanel else { return }
        translationPanel = nil      // 先断开引用：随后的关窗回调看引用已不是它 → 不再回拨开关
        setTranslationToggle(on: false)
        controller.dismissWithoutNotifying()
    }

    // MARK: - 文本显示与提示行

    /// 把 OCR 原文放进文本区并恢复字体 / 段落样式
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

    /// 顶部条码提示行：图标 + 「识别到二维码（QR）」；nil 时隐藏
    private func applyBarcodeNotice(_ notice: String?) {
        barcodeNotice = notice
        guard let notice, !notice.isEmpty else {
            barcodeNoticeLabel.isHidden = true
            barcodeNoticeLabel.attributedStringValue = NSAttributedString(string: "")
            return
        }
        barcodeNoticeLabel.isHidden = false
        let composed = NSMutableAttributedString()
        if let icon = NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.secondaryLabelColor]))
            let attachment = NSTextAttachment()
            attachment.image = icon.withSymbolConfiguration(config)
            composed.append(NSAttributedString(attachment: attachment))
            composed.append(NSAttributedString(string: " "))
        }
        composed.append(NSAttributedString(string: notice, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]))
        barcodeNoticeLabel.attributedStringValue = composed
    }

    /// 提示行内容 = 精确识别提示（含失败原因）；没有就隐藏
    private func refreshHint() {
        let previous = hintLabel.stringValue
        if let hint {
            hintLabel.stringValue = hint.message
            hintLabel.textColor = hint.color
            hintLabel.isHidden = false
        } else {
            hintLabel.stringValue = ""
            hintLabel.isHidden = true
        }
        if hintLabel.stringValue != previous, !hintLabel.isHidden, window?.isVisible == true {
            // VoiceOver 能跟着听到状态变化（精确识别中 / 失败原因）
            NSAccessibility.post(element: hintLabel, notification: .valueChanged)
        }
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
        translationCheckTask?.cancel()
        translationCheckTask = nil
        // 主面板关了，译文浮窗跟着收：先断开引用并去掉回调，避免关窗回调再来关一次
        let controller = translationPanel
        translationPanel = nil
        controller?.dismissWithoutNotifying()
        stopRefineSpinner()
        onRefine = nil
        onCancel = nil
        textView.string = ""
        guard let handler = onClose else { return }
        onClose = nil
        DispatchQueue.main.async {
            handler()
        }
    }
}

/// 结果文本的圆角卡片底（跟随系统深浅色；NSTextView 透明叠在上面）；主面板与译文浮窗共用
final class OCRTextCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let borderWidth: CGFloat = increaseContrast ? 2 : 1
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
                                xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        if increaseContrast {
            NSColor.labelColor.withAlphaComponent(0.45).setStroke()
        } else {
            NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        }
        path.lineWidth = borderWidth
        path.stroke()
    }
}

/// 结果文本区：只读可选择；Tab / Shift+Tab 手动切到下一个 / 上一个控件（文本区不会把 Tab 吃成制表符）；主面板与译文浮窗共用
final class OCRTextView: NSTextView {
    /// 用户自己按了复制（⌘C / 右键复制）——草稿保护据此认定「用户在动这份快速结果了」
    var onUserCopy: (() -> Void)?

    override func copy(_ sender: Any?) {
        super.copy(sender)
        onUserCopy?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 48 {
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
            return
        }
        super.keyDown(with: event)
    }
}

/// 面板子类：普通 NSPanel 不一定肯接键盘焦点，这里强制可以（Esc / 选文本 / ⌘C 都要 key）；主面板与译文浮窗共用
final class OCRPanel: NSPanel {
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
