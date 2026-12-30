import Cocoa

/// 识别结果浮窗：只读、可选中复制的 OCR **原文** + 「关闭」/「翻译」开关/「复制」按钮。
/// 层级比截图遮罩（NSWindow.Level.screenSaver = 1000）高一档，否则整块被遮罩盖住看不见。
/// 只吃 String（不碰 Vision），方便以后换识别引擎。
/// 两段式（`accuratePending`）：先展示快速档结果 + 提示行「正在精确识别…」+「取消」按钮；精确档结果到了
/// 直接替换（用户没动过）或先压着（用户已选中 / 复制 / 翻译了快速结果，点「精确识别」才替换，见 `OCRPanelStageState`）。
/// 译文不在这里显示：底部「翻译」开关按下后弹旁边的译文浮窗（`OCRTranslationPanelController`）。
final class OCRResultPanelController: NSWindowController, NSTextViewDelegate {
    /// 面板关闭时要请主进程做的事（UIHelper 在 onClose 时用 `consumeCloseRequest()` 取走）
    enum CloseRequest: Equatable {
        /// 普通关闭（Esc / 退出连续识别）
        case exit
        /// 连续识别：回到选区继续识别 / 重抓固定区域（主进程按策略决定）
        case continueSession
        /// 「重选区域」：回到选区重新框选
        case reselect
    }

    /// 窗口关闭时回调（服务层用它把 key window 还给截图遮罩）
    var onClose: (() -> Void)?
    /// 点「精确识别」回调（服务层用精确档重跑；压着的精确结果直接用时不回调）
    var onRefine: (() -> Void)?
    /// 点「取消」回调（服务层用：停止精确档并尽快结束 OCR helper）
    var onCancel: (() -> Void)?
    /// 点「重新识别」/ 按 R：对固定区域重新抓屏 + OCR（面板不关，由主进程送新的结果）
    var onRecapture: (() -> Void)?
    /// 连续识别文档模式：用户动了界面（选中 / 复制 / 翻译）→ 主进程按段做草稿保护
    var onEngage: ((String) -> Void)?

    /// 原始逐行文本（含条码前缀）
    private var rawText: String
    /// 智能合段后的文本（按行框几何算出来的段落）
    private var mergedText: String
    /// 是否连续识别文档模式（文本由主进程多段追加推送，走 ocrDocumentUpdate）
    private let isDocumentMode: Bool
    private var documentPending = false
    private var documentHeld = false
    private var documentNotice: String?
    /// 增强开关（持久化：`OCRPanelPreferencesStore`）
    private var preferences: OCRPanelPreferences
    /// 面板关闭时想请主进程做的事（默认普通退出）
    private var pendingCloseRequest: CloseRequest = .exit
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
    // 增强开关（复选框，两列网格排在面板顶部；顺序与 OCRPanelPreferences 对应）
    private let mergeCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let alwaysOnTopCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let closeAfterCopyCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let continuousCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let fixedRegionCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    // 标点快捷按钮（英文标点 / 中文标点；基于原始文本重算，可来回切换，默认不转换）
    private let punctuationEnglishButton = NSButton(title: "", target: nil, action: nil)
    private let punctuationChineseButton = NSButton(title: "", target: nil, action: nil)
    /// 固定区域动作行（仅「固定区域」勾选时显示）
    private let recaptureButton = NSButton(title: "", target: nil, action: nil)
    private let reselectButton = NSButton(title: "", target: nil, action: nil)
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
    static let preferredSize = CGSize(width: 420, height: 440)

    /// 提示行 / 面板最小尺寸（点；按钮条尺寸统一走 `OCRPanelButtonBar`，开关网格走 `OCRPanelOptionsLayout`）
    private enum Metrics {
        static let hintHeight: CGFloat = 18
        static let hintGap: CGFloat = 4
        static let contentGap: CGFloat = 10
        static let fixedActionGap: CGFloat = 6
        static let minPanelWidth: CGFloat = 260
        static let minPanelHeight: CGFloat = 300
        static let topSectionGap: CGFloat = 6
    }

    /// 顶部开关数量（与 `OCRPanelOptionsLayout` 网格列数配合：5 个 = 3 行 × 2 列）
    private static let optionCount = 5

    init(text: String, mergedText: String? = nil, documentMode: Bool = false,
         screen: NSScreen?, level: OCRRecognitionLevel? = nil,
         accuratePending: Bool = false, hasHeldAccurate: Bool = false,
         documentNotice: String? = nil, linkURL: URL? = nil, isBarcode: Bool = false,
         barcodeNotice: String? = nil,
         translator: (any TextTranslating)? = nil,
         preferences: OCRPanelPreferences = OCRPanelPreferencesStore.load()) {
        self.rawText = text
        self.mergedText = mergedText ?? text
        self.isDocumentMode = documentMode
        self.preferences = preferences
        self.level = level
        self.stage = OCRPanelStageState(twoPhase: accuratePending && !documentMode)
        self.documentPending = documentMode && accuratePending
        self.documentHeld = documentMode && hasHeldAccurate
        self.documentNotice = documentNotice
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
    func applyAccurateResult(_ newText: String, mergedText: String? = nil, linkURL: URL? = nil,
                             isBarcode: Bool = false, barcodeNotice: String? = nil) {
        let payload = OCRPanelStageState.AccuratePayload(text: newText, mergedText: mergedText,
                                                         linkURL: linkURL, isBarcode: isBarcode,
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
        rawText = payload.text
        linkURL = payload.linkURL
        isBarcode = payload.isBarcode
        applyBarcodeNotice(payload.barcodeNotice)
        mergedText = payload.mergedText ?? payload.text
        refreshDisplayedText()
        window?.title = Self.panelTitle(level: .accurate, isBarcode: isBarcode)
        openLinkButton.isHidden = (payload.linkURL == nil)
        hint = nil
        refreshStageUI()
        // 原文变了：重新探测可用翻译方向（开关开着就自动用新文本重译，没有可用方向就拨回 off 并收窗）
        probeTranslationAvailability()
    }

    /// 按当前状态机模式刷新提示行 / 转圈 / 按钮显隐，再统一重排
    /// 连续识别文档更新（主进程 `ocrDocumentUpdate`）：整份文档的最新文本 + 两段式状态
    func applyDocumentUpdate(rawText: String, mergedText: String?, accuratePending: Bool,
                             hasHeldAccurate: Bool, notice: String?, linkURL: URL?,
                             isBarcode: Bool, barcodeNotice: String?) {
        self.rawText = rawText
        self.mergedText = mergedText ?? rawText
        self.documentPending = accuratePending
        self.documentHeld = hasHeldAccurate
        self.documentNotice = notice
        self.linkURL = linkURL
        self.isBarcode = isBarcode
        applyBarcodeNotice(barcodeNotice)
        openLinkButton.isHidden = (linkURL == nil)
        window?.title = Self.panelTitle(level: effectiveLevel, isBarcode: isBarcode)
        refreshDisplayedText()
        refreshStageUI()
        probeTranslationAvailability()
    }

    /// 标题用精度：文档模式按是否还在等精确档切换（快速档 → 精确档）
    private var effectiveLevel: OCRRecognitionLevel? {
        if isDocumentMode { return documentPending ? .fast : .accurate }
        return level
    }

    private func refreshStageUI() {
        if isDocumentMode {
            refreshDocumentStageUI()
            return
        }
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

    /// 连续识别文档模式：按钮 / 提示 / 转圈按主进程推来的状态刷新（文本本身在主进程按段保护）
    private func refreshDocumentStageUI() {
        window?.title = Self.panelTitle(level: effectiveLevel, isBarcode: isBarcode)
        refineButton.title = L10n.t("精确识别", "Accurate OCR")
        refineButton.isEnabled = true
        if documentPending {
            hint = (L10n.t("正在精确识别…", "Running accurate OCR…"), .secondaryLabelColor)
            refineButton.isHidden = true
            cancelButton.isHidden = false
            startSpinner()
        } else if documentHeld {
            hint = (L10n.t("精确识别已完成，点「精确识别」替换当前文本",
                           "Accurate OCR is ready — click “Accurate OCR” to replace the text"),
                    .secondaryLabelColor)
            refineButton.isHidden = false
            cancelButton.isHidden = true
            stopRefineSpinner()
        } else if let notice = documentNotice, !notice.isEmpty {
            hint = (notice, .secondaryLabelColor)
            refineButton.isHidden = false      // 失败 / 取消后可点精确识别重试
            cancelButton.isHidden = true
            stopRefineSpinner()
        } else {
            hint = nil
            refineButton.isHidden = true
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
        recordUserEngagement(.selectionChanged)
    }

    // MARK: - 搭建

    private static func panelTitle(level: OCRRecognitionLevel?, isBarcode: Bool) -> String {
        AccessibilityLabels.ocrResultTitle(isFast: level == .fast, isBarcode: isBarcode)
    }

    private func setUp(panel: OCRPanel) {
        panel.title = Self.panelTitle(level: effectiveLevel, isBarcode: isBarcode)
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
        // 层级：默认高过截图遮罩（screenSaver = 1000），否则整块被遮罩盖住；「窗口置顶」勾选时走 .floating
        applyWindowLevel()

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
        textView.onUserCopy = { [weak self] in self?.userCopiedViaMenu() }
        textView.onRecaptureKey = { [weak self] in
            guard let self, self.preferences.fixedRegion else { return false }
            self.recaptureTapped(nil)
            return true
        }
        panel.onRecaptureKey = textView.onRecaptureKey
        panel.onEscape = { [weak self] in self?.closeWithRequest(.exit) }
        textView.string = rawText
        refreshDisplayedText()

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

        // 顶部增强开关（2 列 × 3 行网格，位置由 layoutContent 统一算）
        configureOptionCheckbox(mergeCheckbox, title: AccessibilityLabels.ocrOptionMerge(),
                                help: AccessibilityLabels.ocrOptionMergeHelp(),
                                identifier: "ocr.option.merge")
        configureOptionCheckbox(alwaysOnTopCheckbox, title: AccessibilityLabels.ocrOptionAlwaysOnTop(),
                                help: AccessibilityLabels.ocrOptionAlwaysOnTopHelp(),
                                identifier: "ocr.option.alwaysOnTop")
        configureOptionCheckbox(closeAfterCopyCheckbox, title: AccessibilityLabels.ocrOptionCloseAfterCopy(),
                                help: AccessibilityLabels.ocrOptionCloseAfterCopyHelp(),
                                identifier: "ocr.option.closeAfterCopy")
        configureOptionCheckbox(continuousCheckbox, title: AccessibilityLabels.ocrOptionContinuous(),
                                help: AccessibilityLabels.ocrOptionContinuousHelp(),
                                identifier: "ocr.option.continuous")
        configureOptionCheckbox(fixedRegionCheckbox, title: AccessibilityLabels.ocrOptionFixedRegion(),
                                help: AccessibilityLabels.ocrOptionFixedRegionHelp(),
                                identifier: "ocr.option.fixedRegion")

        // 标点快捷按钮（英文标点 / 中文标点）：点一下套用、再点一下回到不转换（基于原始文本重算）
        for (button, title, help, identifier) in [
            (punctuationEnglishButton, AccessibilityLabels.ocrPunctuationEnglish(),
             AccessibilityLabels.ocrPunctuationEnglishHelp(), "ocr.punctuation.english"),
            (punctuationChineseButton, AccessibilityLabels.ocrPunctuationChinese(),
             AccessibilityLabels.ocrPunctuationChineseHelp(), "ocr.punctuation.chinese")
        ] {
            button.title = title
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.setButtonType(.pushOnPushOff)
            button.target = self
            button.action = #selector(punctuationButtonTapped(_:))
            button.toolTip = help
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp(help)
            button.setAccessibilityIdentifier(identifier)
            content.addSubview(button)
        }

        // 固定区域动作行：「重选区域」在左、「重新识别」在右（同主按钮条样式）
        for (button, title, help, identifier, action) in [
            (recaptureButton, AccessibilityLabels.ocrRecaptureButton(),
             AccessibilityLabels.ocrRecaptureButtonHelp(), "ocr.result.recapture", #selector(recaptureTapped(_:))),
            (reselectButton, AccessibilityLabels.ocrReselectButton(),
             AccessibilityLabels.ocrReselectButtonHelp(), "ocr.result.reselect", #selector(reselectTapped(_:)))
        ] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.toolTip = help
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp(help)
            button.setAccessibilityIdentifier(identifier)
            button.isHidden = !preferences.fixedRegion
            content.addSubview(button)
        }
        refreshOptionCheckboxes()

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

        // 固定区域动作行（按钮条上方：重选区域 | 重新识别）
        if preferences.fixedRegion {
            let actionY = cursorY + Metrics.fixedActionGap
            let actionOrigins = OCRPanelButtonBar.originsFromRight(
                buttonCount: OCRPanelButtonBar.fixedRegionActionCount, panelWidth: bounds.width)
            let actions = [recaptureButton, reselectButton]
            for (button, x) in zip(actions, actionOrigins) {
                button.frame = NSRect(x: x, y: actionY, width: w, height: h)
            }
            cursorY = actionY + h
        }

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

        // 顶部开关网格（2 列 × 3 行）+ 标点快捷按钮行
        let options = [mergeCheckbox, alwaysOnTopCheckbox, closeAfterCopyCheckbox,
                       continuousCheckbox, fixedRegionCheckbox]
        let optionsTop = bounds.height - m
        let optionFrames = OCRPanelOptionsLayout.frames(count: options.count,
                                                        panelWidth: bounds.width, topY: optionsTop)
        for (checkbox, frame) in zip(options, optionFrames) {
            checkbox.frame = frame
        }
        let optionsBottom = optionsTop - OCRPanelOptionsLayout.height(count: options.count)
        let punctuationTop = optionsBottom - OCRPanelOptionsLayout.actionRowGap
        let punctuationButtons = [punctuationEnglishButton, punctuationChineseButton]
        let punctuationFrames = OCRPanelOptionsLayout.actionRowFrames(
            count: punctuationButtons.count, panelWidth: bounds.width, topY: punctuationTop)
        for (button, frame) in zip(punctuationButtons, punctuationFrames) {
            button.frame = frame
        }
        let punctuationBottom = punctuationTop - OCRPanelOptionsLayout.actionRowHeight

        let scrollY = cursorY + Metrics.contentGap
        let contentTop = punctuationBottom - Metrics.contentGap
        let textFrame = NSRect(x: m, y: scrollY,
                               width: bounds.width - m * 2,
                               height: max(0, contentTop - scrollY))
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
        content.needsDisplay = true
    }

    /// 按钮条 / 开关网格要放得下所有可见控件：更新面板最小尺寸，窗口不够宽就加宽
    private func updateMinPanelSize() {
        guard let panel = window else { return }
        let minimumWidth = max(Metrics.minPanelWidth,
                               OCRPanelOptionsLayout.minimumWidth(),
                               OCRPanelButtonBar.mainPanelMinimumWidth(
                                   showsTranslateToggle: !translationToggleButton.isHidden,
                                   showsRefine: !refineButton.isHidden,
                                   showsOpenLink: !openLinkButton.isHidden,
                                   showsCancel: !cancelButton.isHidden,
                                   showsFixedRegionActions: preferences.fixedRegion))
        if panel.minSize.width != minimumWidth || panel.minSize.height != Metrics.minPanelHeight {
            panel.minSize = NSSize(width: minimumWidth, height: Metrics.minPanelHeight)
        }
        if panel.frame.width < minimumWidth {
            var frame = panel.frame
            frame.size.width = minimumWidth
            panel.setFrame(frame, display: true)
        }
        if panel.frame.height < Metrics.minPanelHeight {
            var frame = panel.frame
            frame.size.height = Metrics.minPanelHeight
            panel.setFrame(frame, display: true)
        }
    }

    /// 显式键盘焦点顺序（跳过隐藏控件）：文本区 → 关闭 → 复制 → … → 顶部开关 → 固定区域动作 → 文本区
    private func updateKeyViewLoop() {
        var chain: [NSView] = [textView, closeButton, copyButton]
        if !refineButton.isHidden { chain.append(refineButton) }
        if !cancelButton.isHidden { chain.append(cancelButton) }
        if !openLinkButton.isHidden { chain.append(openLinkButton) }
        if !translationToggleButton.isHidden { chain.append(translationToggleButton) }
        chain.append(contentsOf: [mergeCheckbox, alwaysOnTopCheckbox, closeAfterCopyCheckbox,
                                  continuousCheckbox, fixedRegionCheckbox] as [NSView])
        chain.append(contentsOf: [punctuationEnglishButton, punctuationChineseButton] as [NSView])
        if preferences.fixedRegion {
            chain.append(contentsOf: [recaptureButton, reselectButton] as [NSView])
        }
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

    /// 「复制」（或 ⌘C）：把当前显示文本（合段 / 标点后，与屏幕一致）写入剪贴板，按钮短暂显示「已复制」
    @objc private func copyAll(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(textView.string, forType: .string)
        recordUserEngagement(.copied)
        flashCopied()
        handleAfterCopyConfirmed()
    }

    /// 文本区里按 ⌘C / 右键复制（系统已写完剪贴板）：同样算用户动过快速结果，并按开关决定后续
    private func userCopiedViaMenu() {
        recordUserEngagement(.copied)
        flashCopied()
        handleAfterCopyConfirmed()
    }

    /// 记录「用户动了这份结果」：文档模式发给主进程按段做草稿保护；单次模式走本地状态机
    private func recordUserEngagement(_ engagement: OCRPanelStageState.Engagement) {
        if isDocumentMode {
            let wire: String
            switch engagement {
            case .selectionChanged: wire = "selection"
            case .copied: wire = "copied"
            case .translationToggled: wire = "translation"
            }
            onEngage?(wire)
        } else {
            stage.userDidEngage(engagement)
        }
    }

    private func flashCopied() {
        copyResetWork?.cancel()
        copyButton.title = L10n.t("已复制", "Copied")
        let work = DispatchWorkItem { [weak self] in
            self?.updateCopyButton()
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 复制之后的去向：连续识别优先（回到选区 / 重抓固定区域），否则按「拷贝后关闭」决定关不关
    private func handleAfterCopyConfirmed() {
        if preferences.continuousOCR {
            requestClose(.continueSession)
        } else if preferences.closeAfterCopy {
            requestClose(.exit)
        }
    }

    /// 记录这次关闭要请主进程做的事，然后关窗（UIHelper 在 onClose 里取走）
    private func requestClose(_ request: CloseRequest) {
        pendingCloseRequest = request
        close()
    }

    /// UIHelper 在面板关闭回调里取走关闭请求（取完复位为普通退出）
    func consumeCloseRequest() -> CloseRequest {
        let request = pendingCloseRequest
        pendingCloseRequest = .exit
        return request
    }

    private func closeWithRequest(_ request: CloseRequest) {
        pendingCloseRequest = request
        close()
    }

    // MARK: - 增强开关（合段 / 英文标点 / 置顶 / 拷贝后关闭 / 连续识别 / 固定区域）

    private func configureOptionCheckbox(_ button: NSButton, title: String, help: String, identifier: String) {
        button.title = title
        button.font = .systemFont(ofSize: 12)
        button.controlSize = .small
        button.target = self
        button.action = #selector(optionCheckboxToggled(_:))
        button.toolTip = help
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(help)
        button.setAccessibilityIdentifier(identifier)
        if let content = window?.contentView {
            content.addSubview(button)
        }
    }

    /// 复选框状态与 preferences 对齐（打开面板时调一次）
    private func refreshOptionCheckboxes() {
        mergeCheckbox.state = preferences.mergeParagraphs ? .on : .off
        alwaysOnTopCheckbox.state = preferences.alwaysOnTop ? .on : .off
        closeAfterCopyCheckbox.state = preferences.closeAfterCopy ? .on : .off
        continuousCheckbox.state = preferences.continuousOCR ? .on : .off
        fixedRegionCheckbox.state = preferences.fixedRegion ? .on : .off
        recaptureButton.isHidden = !preferences.fixedRegion
        reselectButton.isHidden = !preferences.fixedRegion
        updatePunctuationButtons()
        updateCopyButton()
    }

    /// 标点快捷按钮的状态：当前模式对应按钮按下（再点一下取消 = 回到不转换）
    private func updatePunctuationButtons() {
        punctuationEnglishButton.state = preferences.punctuationMode == .english ? .on : .off
        punctuationChineseButton.state = preferences.punctuationMode == .chinese ? .on : .off
    }

    /// 复制按钮文案 / 说明随「拷贝后关闭」「连续识别」联动
    private func updateCopyButton() {
        let closeAfterCopy = preferences.closeAfterCopy && !preferences.continuousOCR
        copyButton.title = closeAfterCopy ? AccessibilityLabels.ocrCopyAndCloseButton()
                                          : L10n.t("复制", "Copy")
        let tip = closeAfterCopy ? AccessibilityLabels.ocrCopyAllAndCloseTip()
                                 : L10n.t("复制全部内容（回车）", "Copy all text (Return)")
        copyButton.toolTip = tip
        copyButton.setAccessibilityLabel(copyButton.title)
        copyButton.setAccessibilityHelp(tip)
    }

    /// 点任一复选框：写回 preferences → 持久化 → 应用变更（重排 / 重渲染 / 改窗口层级）
    @objc private func optionCheckboxToggled(_ sender: NSButton) {
        let isOn = sender.state == .on
        switch sender {
        case mergeCheckbox:
            preferences.mergeParagraphs = isOn
        case alwaysOnTopCheckbox:
            preferences.alwaysOnTop = isOn
        case closeAfterCopyCheckbox:
            preferences.closeAfterCopy = isOn
        case continuousCheckbox:
            preferences.continuousOCR = isOn
        case fixedRegionCheckbox:
            preferences.fixedRegion = isOn
            layoutContent()
        default:
            break
        }
        OCRPanelPreferencesStore.save(preferences)
        if sender === mergeCheckbox {
            // 显示 / 复制 / 翻译输入都用同一份处理后的文本，保持一致
            refreshDisplayedText()
            probeTranslationAvailability()
        } else if sender === alwaysOnTopCheckbox {
            applyWindowLevel()
        } else if sender === closeAfterCopyCheckbox || sender === continuousCheckbox {
            updateCopyButton()
        }
    }

    /// 标点快捷按钮：点一下切到该模式，再点一下回到「不转换」（始终从原始文本重算，不叠加破坏）
    @objc private func punctuationButtonTapped(_ sender: NSButton) {
        let desired: OCRPunctuationMode = sender === punctuationEnglishButton ? .english : .chinese
        preferences.punctuationMode = preferences.punctuationMode == desired ? .none : desired
        OCRPanelPreferencesStore.save(preferences)
        updatePunctuationButtons()
        refreshDisplayedText()
        probeTranslationAvailability()
    }

    /// 窗口层级：默认保持现有行为（高于截图遮罩）；「窗口置顶」勾选时走 .floating
    private func applyWindowLevel() {
        window?.level = NSWindow.Level(rawValue: OCRPanelWindowPolicy.levelRaw(alwaysOnTop: preferences.alwaysOnTop))
    }

    /// 当前展示 / 复制 / 翻译输入用的派生文本（纯函数 f(raw/合段 + 合段开关 + 标点态)，每次从源文重算）
    private var displayText: String {
        OCRTextFormatter.deriveText(rawText: rawText, mergedText: mergedText,
                                    mergeParagraphs: preferences.mergeParagraphs,
                                    punctuation: preferences.punctuationMode)
    }

    /// 按当前开关重新渲染文本区（保留原始 text 不变）
    private func refreshDisplayedText() {
        setDisplayedText(displayText)
    }

    /// 「重新识别」（按钮或 R 键）：请主进程对固定区域重新抓屏 + OCR（面板不关）
    @objc private func recaptureTapped(_ sender: Any?) {
        guard preferences.fixedRegion else { return }
        onRecapture?()
    }

    /// 「重选区域」：关掉结果面板并回到选区重新框选（主进程收到 `.ocrReselect` 后重开 OCR 选区）
    @objc private func reselectTapped(_ sender: Any?) {
        closeWithRequest(.reselect)
    }

    /// 「精确识别」：压着精确结果时直接换上屏；否则请服务层用精确档重跑（失败 / 取消后的重试）
    @objc private func refineTapped(_ sender: Any?) {
        if isDocumentMode {
            onRefine?()
            return
        }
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
        if isDocumentMode {
            onCancel?()
            return
        }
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
        let isEscape = NSApp.currentEvent.map { $0.type == .keyDown && $0.keyCode == 53 } ?? false
        if !isEscape, preferences.continuousOCR {
            // 连续识别：点「关闭」= 确认当前结果 → 回选区继续（Esc 才退出）
            closeWithRequest(.continueSession)
        } else {
            closeWithRequest(.exit)
        }
    }

    // MARK: - 翻译（主面板只有开关，译文与翻译控件都在旁边的译文浮窗里）

    /// 开关按下 / 弹起：on → 弹出译文浮窗并翻译；off → 收起浮窗并取消在飞的任务
    @objc private func translationToggleTapped(_ sender: Any?) {
        if isTranslationOn {
            showTranslationPanel()
        } else {
            hideTranslationPanel()
            // 用户已经按了翻译（在翻快速结果）：后到的精确结果不再覆盖当前文本
            recordUserEngagement(.translationToggled)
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
        // 翻译输入用面板当前显示的文本（合段 / 英文标点后处理之后的那份，与显示 / 复制一致）
        let probeText = displayText
        guard let translator, translator.isSupported, !probeText.isEmpty else {
            deactivateTranslation()
            return
        }
        // 原文换了：先停掉旧文本的翻译（新文本要重新翻）
        translationPanel?.cancelTranslation()
        let detected = TranslationLanguageDetector.detect(probeText)
        let uiLanguage = L10n.language
        translationCheckTask = Task { @MainActor [weak self] in
            var statuses: [TranslationDirection: TranslationAvailability] = [:]
            for direction in TranslationDirectionPolicy.presetDirections {
                if Task.isCancelled { return }
                statuses[direction] = await translator.availability(of: direction, text: probeText)
            }
            guard let self, !Task.isCancelled, self.displayText == probeText else { return }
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
        let current = displayText
        guard let translator, let selection = directionSelection, !current.isEmpty else {
            setTranslationToggle(on: false)
            return
        }
        let controller: OCRTranslationPanelController
        if let existing = translationPanel {
            controller = existing
        } else {
            controller = OCRTranslationPanelController(text: current,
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

    /// 响应链上的 Esc（文本视图若把 Esc 吃掉也会走到这里）：结束连续识别 / 关闭
    override func cancelOperation(_ sender: Any?) {
        closeWithRequest(.exit)
    }

    /// 窗口关了：先让浮窗自己的关闭/释放流程走完，再通知外面（避免在自己回调里被释放）
    @objc private func panelWillClose(_ notification: Notification) {
        copyResetWork?.cancel()
        copyResetWork = nil
        updateCopyButton()
        translationCheckTask?.cancel()
        translationCheckTask = nil
        // 主面板关了，译文浮窗跟着收：先断开引用并去掉回调，避免关窗回调再来关一次
        let controller = translationPanel
        translationPanel = nil
        controller?.dismissWithoutNotifying()
        stopRefineSpinner()
        onRefine = nil
        onCancel = nil
        onRecapture = nil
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
    /// 固定区域开启时按 R = 重新识别（返回 true 表示已处理，吞掉按键）
    var onRecaptureKey: (() -> Bool)?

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
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "r",
           onRecaptureKey?() == true {
            return
        }
        super.keyDown(with: event)
    }
}

/// 面板子类：普通 NSPanel 不一定肯接键盘焦点，这里强制可以（Esc / 选文本 / ⌘C 都要 key）；主面板与译文浮窗共用
final class OCRPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Esc：主面板设成「结束连续识别并关闭」；译文浮窗没设就走 performClose
    var onEscape: (() -> Void)?
    /// 主面板固定区域开启时按 R = 重新识别
    var onRecaptureKey: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if let onEscape {
                onEscape()
            } else {
                performClose(nil)
            }
            return
        }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "r",
           onRecaptureKey?() == true {
            return
        }
        super.keyDown(with: event)
    }
}
