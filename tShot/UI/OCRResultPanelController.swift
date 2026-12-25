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
    private let textView = OCRResultTextView()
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

    // 翻译（只有系统支持离线翻译、且有可用方向时才显示控件）
    private let translator: (any TextTranslating)?
    private let directionPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let translateButton = NSButton(title: "", target: nil, action: nil)
    private let translationToggle = NSSegmentedControl()
    private let textParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        return paragraph
    }()
    private var directionSelection: TranslationDirectionSelection?
    private var directionStatuses: [TranslationDirection: TranslationAvailability] = [:]
    private var translationText: String?
    private var isTranslating = false
    private var isShowingTranslation = false
    private var translationCheckTask: Task<Void, Never>?
    private var translateTask: Task<Void, Never>?
    /// 提示行：精确识别提示（含失败原因）与翻译错误提示，翻译错误优先显示
    private var refineHint: (message: String, color: NSColor)?
    private var translationHint: String?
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
        static let rowGap: CGFloat = 8
        static let translationToggleWidth: CGFloat = 104
        static let minPanelWidthWithTranslation: CGFloat = 340
    }

    init(text: String, screen: NSScreen?, level: OCRRecognitionLevel? = nil,
         canRefine: Bool = false, linkURL: URL? = nil, isBarcode: Bool = false,
         translator: (any TextTranslating)? = nil) {
        self.text = text
        self.level = level
        self.canRefine = canRefine
        self.linkURL = linkURL
        self.isBarcode = isBarcode
        self.translator = translator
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
        prepareTranslation()
    }

    // MARK: - 降落态（快速结果 + 精确识别按钮）

    /// 用户点了「精确识别」：按钮禁用、提示改成识别中
    func beginRefining() {
        guard !isRefining else { return }
        isRefining = true
        refineButton.isEnabled = false
        refineButton.title = L10n.t("识别中…", "Recognizing…")
        refineHint = (L10n.t("正在精确识别，请稍候…", "Running accurate OCR, please wait…"), .secondaryLabelColor)
        translationHint = nil
        refreshHint()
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
        discardTranslation()
        setDisplayedText(newText)
        window?.title = Self.panelTitle(level: .accurate, isBarcode: isBarcode)
        isRefining = false
        stopRefineSpinner()
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        refineButton.isHidden = true
        openLinkButton.isHidden = (linkURL == nil)
        refineHint = nil
        translationHint = nil
        refreshHint()
        layoutContent()
    }

    /// 精确档失败：保留快速结果、按钮恢复可重试、提示里说明原因
    func failRefining(message: String) {
        isRefining = false
        stopRefineSpinner()
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        refineHint = (message, .systemOrange)
        refreshHint()
        layoutContent()
    }

    // MARK: - 搭建

    private static func panelTitle(level: OCRRecognitionLevel?, isBarcode: Bool) -> String {
        AccessibilityLabels.ocrResultTitle(isFast: level == .fast, isBarcode: isBarcode)
    }

    private func setUp(panel: OCRResultPanel) {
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
        panel.minSize = NSSize(width: 260, height: 180)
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
        setDisplayedText(text)

        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        if let translator {
            // 系统翻译会话宿主：铺满内容区、在最底层、不拦鼠标（系统下载语言包提示从浮窗弹出）
            let host = translator.hostView
            host.frame = content.bounds
            host.autoresizingMask = [.width, .height]
            content.addSubview(host)
        }
        content.addSubview(textCard)
        content.addSubview(scrollView)

        // 提示行（精确识别提示 / 翻译错误，位于翻译行或按钮条上方）
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        hintLabel.autoresizingMask = [.width]
        if canRefine {
            refineHint = (L10n.t("已使用快速识别；需要更精准可点「精确识别」",
                                 "Fast result shown — click “Accurate OCR” for better accuracy"),
                          .secondaryLabelColor)
        }
        refreshHint()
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

        // 翻译控件：探测到系统支持且存在可用方向后才显示（方向下拉 + 翻译按钮 + 原文/译文切换）
        directionPopUp.target = self
        directionPopUp.action = #selector(directionChanged(_:))
        directionPopUp.isHidden = true
        directionPopUp.setAccessibilityLabel(L10n.t("翻译方向", "Translation direction"))
        content.addSubview(directionPopUp)

        translateButton.bezelStyle = .rounded
        translateButton.title = L10n.t("翻译", "Translate")
        translateButton.target = self
        translateButton.action = #selector(translateTapped(_:))
        translateButton.isHidden = true
        content.addSubview(translateButton)

        translationToggle.segmentCount = 2
        translationToggle.setLabel(L10n.t("原文", "Original"), forSegment: 0)
        translationToggle.setLabel(L10n.t("译文", "Translation"), forSegment: 1)
        translationToggle.trackingMode = .selectOne
        translationToggle.selectedSegment = 1
        translationToggle.target = self
        translationToggle.action = #selector(translationSegmentChanged(_:))
        translationToggle.isHidden = true
        content.addSubview(translationToggle)

        layoutContent()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// 按当前提示行 / 翻译行 / 按钮显隐重排子视图（窗口缩放时靠 autoresizing 保持贴边）
    private func layoutContent() {
        guard let content = window?.contentView else { return }
        let bounds = content.bounds
        let m = Metrics.margin
        let w = Metrics.buttonWidth
        let h = Metrics.buttonHeight
        let gap = Metrics.buttonGap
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
        if !translateButton.isHidden {
            let translationY = cursorY + Metrics.rowGap
            layoutTranslationRow(in: bounds, y: translationY)
            cursorY = translationY + h
        }
        let scrollY = cursorY + 10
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
        updateKeyViewLoop()
    }

    /// 显式键盘焦点顺序（跳过隐藏控件）：文本区 → 关闭 → 复制 → 精确识别 → 打开链接 → 翻译方向 → 翻译 → 原文/译文切换 → 文本区
    private func updateKeyViewLoop() {
        var chain: [NSView] = [textView, closeButton, copyButton]
        if !refineButton.isHidden { chain.append(refineButton) }
        if !openLinkButton.isHidden { chain.append(openLinkButton) }
        if !directionPopUp.isHidden { chain.append(directionPopUp) }
        if !translateButton.isHidden { chain.append(translateButton) }
        if !translationToggle.isHidden { chain.append(translationToggle) }
        for (index, view) in chain.enumerated() {
            view.nextKeyView = chain[(index + 1) % chain.count]
        }
    }

    /// 翻译行：左「方向下拉」→ 右「原文/译文切换（译文出现后才有）」→「翻译」按钮
    private func layoutTranslationRow(in bounds: NSRect, y: CGFloat) {
        let m = Metrics.margin
        let w = Metrics.buttonWidth
        let h = Metrics.buttonHeight
        let gap = Metrics.buttonGap
        let translateX = bounds.width - m - w
        translateButton.frame = NSRect(x: translateX, y: y, width: w, height: h)
        var popupRight = translateX - gap
        if !translationToggle.isHidden {
            let toggleWidth = Metrics.translationToggleWidth
            let toggleX = popupRight - toggleWidth
            translationToggle.frame = NSRect(x: toggleX, y: y, width: toggleWidth, height: h)
            popupRight = toggleX - gap
        }
        directionPopUp.frame = NSRect(x: m, y: y, width: max(0, popupRight - m), height: h)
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

    /// 「复制」（或 ⌘C）：把当前显示的文本（原文或译文）写入系统剪贴板，按钮短暂显示「已复制」
    @objc private func copyAll(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textView.string, forType: .string)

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

    // MARK: - 翻译

    /// 进浮窗后探测：系统支持且至少有一个可用方向才显示翻译控件
    private func prepareTranslation() {
        guard let translator, translator.isSupported, !text.isEmpty, translationCheckTask == nil else { return }
        let originalText = text
        let detected = TranslationLanguageDetector.detect(originalText)
        let uiLanguage = L10n.language
        translationCheckTask = Task { @MainActor [weak self] in
            var statuses: [TranslationDirection: TranslationAvailability] = [:]
            for direction in TranslationDirectionPolicy.presetDirections {
                if Task.isCancelled { return }
                statuses[direction] = await translator.availability(of: direction, text: originalText)
            }
            guard let self, !Task.isCancelled, self.text == originalText else { return }
            guard let selection = TranslationDirectionPolicy.selection(statuses: statuses,
                                                                       detectedSource: detected,
                                                                       uiLanguage: uiLanguage) else { return }
            self.directionStatuses = statuses
            self.installTranslationSelection(selection)
        }
    }

    /// 显示翻译行并填入可选方向
    private func installTranslationSelection(_ selection: TranslationDirectionSelection) {
        directionSelection = selection
        directionPopUp.removeAllItems()
        for direction in selection.directions {
            directionPopUp.addItem(withTitle: direction.displayLabel)
        }
        if let index = selection.directions.firstIndex(of: selection.selected) {
            directionPopUp.selectItem(at: index)
        }
        directionPopUp.isHidden = false
        translateButton.isHidden = false
        updateTranslateTooltip()
        widenForTranslationRowIfNeeded()
        layoutContent()
    }

    /// 当前选中的翻译方向
    private var selectedDirection: TranslationDirection? {
        guard let selection = directionSelection else { return nil }
        let index = directionPopUp.indexOfSelectedItem
        guard selection.directions.indices.contains(index) else { return nil }
        return selection.directions[index]
    }

    /// 按选中方向的可用状态更新翻译按钮悬停说明（已安装 = 直接离线；仅支持 = 首次需下载语言包）
    private func updateTranslateTooltip() {
        guard let direction = selectedDirection, let availability = directionStatuses[direction] else {
            translateButton.toolTip = nil
            return
        }
        if availability.needsDownload {
            translateButton.toolTip = L10n.t("首次翻译会由系统请求下载语言包，之后可离线使用",
                                             "First use asks the system to download the language pack; works offline afterwards")
        } else {
            translateButton.toolTip = L10n.t("用系统离线翻译当前文本", "Translate the text offline with the system translator")
        }
    }

    /// 翻译行出现后，窗口最小宽度要能同时放下「方向下拉 + 原文/译文切换 + 翻译」
    private func widenForTranslationRowIfNeeded() {
        guard let panel = window else { return }
        if panel.minSize.width < Metrics.minPanelWidthWithTranslation {
            panel.minSize = NSSize(width: Metrics.minPanelWidthWithTranslation, height: panel.minSize.height)
        }
        if panel.frame.width < Metrics.minPanelWidthWithTranslation {
            var frame = panel.frame
            frame.size.width = Metrics.minPanelWidthWithTranslation
            panel.setFrame(frame, display: true)
        }
    }

    @objc private func directionChanged(_ sender: Any?) {
        // 方向变了就作废旧译文、回到原文（再点「翻译」用新方向重译）
        resetTranslationResult()
        updateTranslateTooltip()
    }

    @objc private func translateTapped(_ sender: Any?) {
        guard !isTranslating, let translator, let direction = selectedDirection else { return }
        let originalText = text
        isTranslating = true
        translateButton.isEnabled = false
        translateButton.title = L10n.t("翻译中…", "Translating…")
        directionPopUp.isEnabled = false
        translationHint = nil
        refreshHint()
        layoutContent()
        translateTask = Task { @MainActor [weak self] in
            do {
                let translated = try await translator.translate(originalText, direction: direction)
                guard !Task.isCancelled, let self, self.text == originalText else { return }
                self.finishTranslating()
                self.applyTranslation(translated)
            } catch {
                guard !Task.isCancelled, let self, self.text == originalText else { return }
                self.finishTranslating()
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.showTranslationFailure(message)
            }
        }
    }

    @objc private func translationSegmentChanged(_ sender: NSSegmentedControl) {
        guard let translationText else { return }
        let showTranslation = sender.selectedSegment == 1
        isShowingTranslation = showTranslation
        setDisplayedText(showTranslation ? translationText : text)
    }

    /// 结束「翻译中」状态（成功 / 失败 / 原文被替换共用）
    private func finishTranslating() {
        isTranslating = false
        translateButton.isEnabled = true
        translateButton.title = L10n.t("翻译", "Translate")
        directionPopUp.isEnabled = true
        translateTask = nil
    }

    /// 翻译成功：文本区切到译文，出现「原文 / 译文」切换
    private func applyTranslation(_ translated: String) {
        translationText = translated
        isShowingTranslation = true
        translationHint = nil
        refreshHint()
        translationToggle.selectedSegment = 1
        translationToggle.isHidden = false
        setDisplayedText(translated)
        layoutContent()
    }

    /// 翻译失败：保留原文，提示行显示原因
    private func showTranslationFailure(_ message: String) {
        translationHint = message
        refreshHint()
        layoutContent()
    }

    /// 作废当前译文：文本区回到原文，收起「原文 / 译文」切换
    private func resetTranslationResult() {
        translationText = nil
        isShowingTranslation = false
        translationToggle.isHidden = true
        setDisplayedText(text)
        layoutContent()
    }

    /// 原文被精确识别结果替换时：作废译文并停掉在跑的翻译
    private func discardTranslation() {
        translationCheckTask?.cancel()
        translationCheckTask = nil
        translateTask?.cancel()
        translateTask = nil
        isTranslating = false
        translationText = nil
        isShowingTranslation = false
        translationToggle.isHidden = true
        translateButton.isEnabled = true
        translateButton.title = L10n.t("翻译", "Translate")
        directionPopUp.isEnabled = true
    }

    // MARK: - 文本显示与提示行

    /// 把文本放进文本区并恢复字体 / 段落样式（原文、译文共用）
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

    /// 提示行内容 = 翻译错误（优先）或精确识别提示；都没有就隐藏
    private func refreshHint() {
        let previous = hintLabel.stringValue
        if let translationHint {
            hintLabel.stringValue = translationHint
            hintLabel.textColor = .systemOrange
            hintLabel.isHidden = false
        } else if let refineHint {
            hintLabel.stringValue = refineHint.message
            hintLabel.textColor = refineHint.color
            hintLabel.isHidden = false
        } else {
            hintLabel.stringValue = ""
            hintLabel.isHidden = true
        }
        if hintLabel.stringValue != previous, !hintLabel.isHidden, window?.isVisible == true {
            // VoiceOver 能跟着听到状态变化（精确识别中 / 失败原因 / 翻译失败）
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
        translateTask?.cancel()
        translateTask = nil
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

/// 结果文本区：只读可选择；Tab / Shift+Tab 手动切到下一个 / 上一个控件（文本区不会把 Tab 吃成制表符）
private final class OCRResultTextView: NSTextView {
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
