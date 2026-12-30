import Foundation

/// OCR 识别调用来源：决定这次识别能不能并入「连续识别文档」。
enum OCRRecognitionSource: Equatable, Sendable {
    /// 选区类入口（遮罩框选 / O 键 / 多窗口合成 / 全局 OCR 热键）
    case selection
    /// 「重识上次区域」动作（面板 R / 溢出菜单 / 状态栏菜单）
    case fixedRegion
    /// 历史截图窗口「识别文字」
    case shelf
    /// 贴图右键「识别文字」
    case pin
}

/// 连续识别（结果追加）文档的参与策略（纯逻辑，可单测）。
///
/// 连续识别不再有模式开关：只有用户显式走「继续框选 / 重识上次区域」进入文档会话
/// （`documentActive == true`）后，选区类入口才追加到同一份文档。
/// 贴图 / 历史窗口的「识别文字」是独立入口，永远单次、不并入正在进行的 OCR 文档（#86）。
enum OCRDocumentPolicy {
    static func appendsToDocument(source: OCRRecognitionSource, documentActive: Bool) -> Bool {
        switch source {
        case .pin, .shelf:
            return false
        case .selection, .fixedRegion:
            return documentActive
        }
    }
}

/// OCR 结果面板主操作按钮的呈现策略（纯逻辑，可单测）。
enum OCRPanelActionPolicy {
    /// 「继续框选」可用性：当前已有识别结果才可继续追加（没有结果时禁用）
    static func continueEnabled(hasResult: Bool) -> Bool {
        hasResult
    }

    /// 复制按钮文案：开启「拷贝后关闭」→「拷贝并关闭」，否则「复制」
    static func copyButtonTitle(closeAfterCopy: Bool) -> String {
        closeAfterCopy ? AccessibilityLabels.ocrCopyAndCloseButton() : L10n.t("复制", "Copy")
    }

    /// 复制按钮悬停说明 / AX help
    static func copyButtonHelp(closeAfterCopy: Bool) -> String {
        closeAfterCopy ? AccessibilityLabels.ocrCopyAllAndCloseTip()
                       : L10n.t("复制全部内容（回车）", "Copy all text (Return)")
    }

    /// 复制后是否关闭面板（「拷贝后关闭」开着就关）
    static func closesAfterCopy(closeAfterCopy: Bool) -> Bool {
        closeAfterCopy
    }

    /// 面板右上角图钉按钮的状态（置顶 = on）
    static func pinToggled(alwaysOnTop: Bool) -> Bool {
        alwaysOnTop
    }
}

/// 结果面板「⋯」溢出菜单的纯模型（顺序 / 文案 / 勾选状态；UI 只按它建 NSMenu）。
/// 收纳低频项：智能合段、拷贝后关闭、标点（原样 / 中文 / 英文单选）、重识上次区域（R）、重选区域。
enum OCRPanelOverflowMenu {
    enum Action: String, CaseIterable, Equatable {
        case mergeParagraphs
        case closeAfterCopy
        case punctuationNone
        case punctuationChinese
        case punctuationEnglish
        case recaptureLastRegion
        case reselectRegion
    }

    struct Entry: Equatable {
        let action: Action
        let title: String
        /// 是否打勾（switch 项 = 开关状态；标点三项互斥单选）
        let isChecked: Bool
        /// 悬停说明（菜单项 toolTip）
        let help: String?
    }

    struct Group: Equatable {
        /// 非 nil = 子菜单标题（标点组）；nil = 顶层项
        let title: String?
        let entries: [Entry]
    }

    /// 按当前偏好生成菜单分组（顺序即菜单展示顺序）
    static func groups(preferences: OCRPanelPreferences) -> [Group] {
        let punctuation = preferences.punctuationMode
        return [
            Group(title: nil, entries: [
                Entry(action: .mergeParagraphs,
                      title: AccessibilityLabels.ocrOptionMerge(),
                      isChecked: preferences.mergeParagraphs,
                      help: AccessibilityLabels.ocrOptionMergeHelp()),
                Entry(action: .closeAfterCopy,
                      title: AccessibilityLabels.ocrOptionCloseAfterCopy(),
                      isChecked: preferences.closeAfterCopy,
                      help: AccessibilityLabels.ocrOptionCloseAfterCopyHelp())
            ]),
            Group(title: AccessibilityLabels.ocrPunctuationMenu(), entries: [
                Entry(action: .punctuationNone,
                      title: AccessibilityLabels.ocrPunctuationNone(),
                      isChecked: punctuation == .none,
                      help: nil),
                Entry(action: .punctuationChinese,
                      title: AccessibilityLabels.ocrPunctuationChinese(),
                      isChecked: punctuation == .chinese,
                      help: AccessibilityLabels.ocrPunctuationChineseHelp()),
                Entry(action: .punctuationEnglish,
                      title: AccessibilityLabels.ocrPunctuationEnglish(),
                      isChecked: punctuation == .english,
                      help: AccessibilityLabels.ocrPunctuationEnglishHelp())
            ]),
            Group(title: nil, entries: [
                Entry(action: .recaptureLastRegion,
                      title: AccessibilityLabels.ocrRecaptureButton(),
                      isChecked: false,
                      help: AccessibilityLabels.ocrRecaptureButtonHelp()),
                Entry(action: .reselectRegion,
                      title: AccessibilityLabels.ocrReselectButton(),
                      isChecked: false,
                      help: AccessibilityLabels.ocrReselectButtonHelp())
            ])
        ]
    }

    /// 应用某项勾选后的新偏好（标点三项互斥单选；动作型条目不改偏好）
    static func applying(_ action: Action, to preferences: OCRPanelPreferences) -> OCRPanelPreferences {
        var next = preferences
        switch action {
        case .mergeParagraphs:
            next.mergeParagraphs.toggle()
        case .closeAfterCopy:
            next.closeAfterCopy.toggle()
        case .punctuationNone:
            next.punctuationMode = .none
        case .punctuationChinese:
            next.punctuationMode = .chinese
        case .punctuationEnglish:
            next.punctuationMode = .english
        case .recaptureLastRegion, .reselectRegion:
            break
        }
        return next
    }

    /// 该项是否只是动作（不改偏好）
    static func isActionOnly(_ action: Action) -> Bool {
        action == .recaptureLastRegion || action == .reselectRegion
    }
}
