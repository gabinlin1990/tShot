import Cocoa
import CoreGraphics

/// 长截图预览面板上的按钮（无障碍元素的动作目标）
enum PreviewButton: Equatable, CaseIterable {
    case finish
    case pin
    case save
    case cancel
}

/// 录制控制条上的按钮 / 开关（无障碍元素的动作目标）
enum RecordButton: Equatable, CaseIterable {
    case start
    case stop
    case cancel
    case frameRate
    case quality
    case countdown
    case sound
    case microphone
    case cursor
    case liveAnnotation
    case keystrokes
    case camera
}

/// 录制控制条当前状态（UI 侧的 `RecordingControlPanel.Mode` 映射到这里，Domain 不依赖 UI 类型）
enum RecordingControlPhase: Equatable {
    case ready
    case countdown
    case recording
}

/// 贴图窗口的自定义操作（右键菜单 / 快捷键 / 悬浮面板 / VoiceOver 自定义操作共用一套）
enum PinAction: Equatable, CaseIterable {
    case copy
    case saveAs
    case actualSize
    case close
    case recognizeText
    case openFile
    case annotate
    case saveToShelf
    case toggleShadow
    case rotateLeft
    case rotateRight
    case flipHorizontal
    case flipVertical
    case toggleTextSelection
    case zoom50
    case zoom100
    case zoom200
    /// 胶囊条 − / + 与缩放滑条 VoiceOver 增减一档（±10%）
    case zoomOut
    case zoomIn
    case toggleClickThrough
    case closeAll
    case toggleHideAll

    /// 稳定标识片段（AX id / 调试用）
    var identifier: String {
        switch self {
        case .copy: return "copy"
        case .saveAs: return "saveAs"
        case .actualSize: return "actualSize"
        case .close: return "close"
        case .recognizeText: return "recognizeText"
        case .openFile: return "openFile"
        case .annotate: return "annotate"
        case .saveToShelf: return "saveToShelf"
        case .toggleShadow: return "toggleShadow"
        case .rotateLeft: return "rotateLeft"
        case .rotateRight: return "rotateRight"
        case .flipHorizontal: return "flipHorizontal"
        case .flipVertical: return "flipVertical"
        case .toggleTextSelection: return "toggleTextSelection"
        case .zoom50: return "zoom50"
        case .zoom100: return "zoom100"
        case .zoom200: return "zoom200"
        case .zoomOut: return "zoomOut"
        case .zoomIn: return "zoomIn"
        case .toggleClickThrough: return "toggleClickThrough"
        case .closeAll: return "closeAll"
        case .toggleHideAll: return "toggleHideAll"
        }
    }
}

/// 色盘（属性区「自定义颜色」打开的面板）里可调的三个通道
enum PickerChannel: Equatable, CaseIterable {
    case hue
    case saturation
    case brightness
}

/// 自绘控件的**无障碍元素数据模型**（纯逻辑，可单测）。
///
/// AppKit 侧只做一件事：把每一项转成 `NSAccessibilityElement`（见 `UI/AccessibilitySupport.swift`）。
/// 元素清单随状态变化、标签中英拼装、滑块步进、视图坐标 → 屏幕坐标换算都在这里，单测覆盖。
struct AccessibilityItem: Equatable {
    /// 元素角色（映射到 `NSAccessibility.Role`）
    enum Role: Equatable {
        case button
        case slider
        case staticText
        case image
        case group
    }

    /// 元素被辅助技术触发时要做的事（纯数据，UI 侧映射回现有处理方法）
    enum Action: Equatable {
        /// 工具栏按钮：等同鼠标点击该项（`handleToolbarClick(item)`）
        case toolbar(SelectionToolbarItem)
        /// 工具栏属性区滑块：增减一档（数值由当前样式 + 滑块范围算）
        case sliderAdjust
        /// 色盘通道（色相 / 饱和度 / 明度）：增减一档
        case pickerAdjust(PickerChannel)
        /// 色盘底部的常用色色块：点一下套用该颜色
        case pickerPickRecentColor(Int)
        /// 色盘里的多彩预设色块：点一下套用该颜色并收起色盘
        case pickerPickPresetColor(Int)
        /// 色盘里的本工具常用样式胶囊（颜色 + 大小）：点一下同时套用
        case pickerPickStyleCombo(Int)
        /// 长截图预览面板按钮
        case preview(PreviewButton)
        /// 录制控制条按钮 / 开关
        case recording(RecordButton)
        /// 录屏预览裁剪条把手：微调起点 / 终点
        case recordingTrim(RecordingTrimHandle)
        /// 贴图窗口操作（自定义 action）
        case pin(PinAction)
        /// 贴图胶囊条弹层开关：点百分比开 / 关缩放弹层、点拖动柄开 / 关八向移动弹层
        case pinPopover(PinControlPopover)
        /// 贴图移动弹层（折叠的八向盘）：点按移动 1 屏幕像素
        case pinMove(PinPadDirection)
        /// 贴图缩放弹层里的滑条（VoiceOver 增减一档）
        case pinZoomSlider
    }

    /// 辅助技术这次请求的动作形态：按下 / 滑块加一档 / 滑块减一档
    enum Invocation: Equatable {
        case press
        case increment
        case decrement
    }

    /// 稳定标识（AX 调试 / 单测定位；不参与 VoiceOver 朗读）
    var id: String
    var role: Role
    /// VoiceOver 朗读的标签（按钮 / 滑块 / 文本 / 图片）
    var label: String
    /// 帮助文本（VoiceOver 停留时朗读的详细说明）
    var help: String?
    /// 当前值（滑块数值 / 状态文本 / 按钮的选中说明）
    var value: String?
    /// 视图坐标（左下原点）；UI 侧再换算成屏幕坐标
    var frame: CGRect
    /// 不可用（灰掉）时设 false：VoiceOver 会报「变暗 / dimmed」并且不能按
    var isEnabled: Bool
    /// nil = 只读元素（staticText / image / group）
    var action: Action?

    init(id: String,
         role: Role,
         label: String,
         help: String? = nil,
         value: String? = nil,
         frame: CGRect = .zero,
         isEnabled: Bool = true,
         action: Action? = nil) {
        self.id = id
        self.role = role
        self.label = label
        self.help = help
        self.value = value
        self.frame = frame
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// 无障碍元素的文案（中/英，随 `L10n.effectiveLanguage`）
enum AccessibilityLabels {
    // MARK: 选区视图 / 遮罩

    static func selectionGroup() -> String {
        L10n.t("截图选区", "Screenshot selection")
    }

    static func selectionHelp() -> String {
        // 键位从唯一事实源取，改键位时帮助文案自动跟着变
        let confirm = SelectionShortcuts.displayString(for: .confirm)
        let cancel = SelectionShortcuts.displayString(for: .cancel)
        let ocr = SelectionShortcuts.displayString(for: .ocr)
        let copyColor = SelectionShortcuts.displayString(for: .copyColor)
        let help = SelectionShortcuts.displayString(for: .help)
        return L10n.t("拖拽建立选区，方向键微调，%@ 确认，%@ 取消，%@ 识别文字，%@ 复制光标处颜色，%@ 查看快捷键", "Drag to select, arrow keys nudge, %@ confirms, %@ cancels, %@ recognizes text, %@ copies the color under the cursor, %@ shows shortcuts", String(describing: (confirm)), String(describing: (cancel)), String(describing: (ocr)), String(describing: (copyColor)), String(describing: (help)))
    }

    // MARK: 操作反馈（VoiceOver announcement）

    /// 键盘切换工具后的播报
    static func toolSelected(_ tool: AnnotationTool) -> String {
        let name = SelectionShortcuts.title(for: .tool(tool))
        return L10n.t("已切换到%@工具", "%@ tool selected", String(describing: (name)))
    }

    /// 取色成功后的播报
    static func colorCopied(_ hex: String) -> String {
        L10n.t("已复制颜色 %@", "Copied color %@", String(describing: (hex)))
    }

    static func ocrStarted() -> String {
        L10n.t("正在识别选区文字", "Recognizing text in the selection")
    }

    static func ocrFinished() -> String {
        L10n.t("文字识别完成", "Text recognition complete")
    }

    static func ocrFailed(_ message: String) -> String {
        L10n.t("文字识别失败：%@", "Text recognition failed: %@", String(describing: (message)))
    }

    /// OCR 识别中进度浮窗（Vision 识别期间显示的小 HUD）
    static func ocrProgress() -> String {
        L10n.t("正在识别文字 / 二维码…", "Recognizing text / QR codes…")
    }

    /// 手动「检查更新…」时的轻提示（转圈 + 正在检查更新…）
    static func updateChecking() -> String {
        L10n.t("正在检查更新…", "Checking for Updates…")
    }

    /// OCR 结果浮窗标题（按精度档 / 二维码区分）
    static func ocrResultTitle(isFast: Bool, isBarcode: Bool) -> String {
        if isFast { return L10n.t("识别结果（快速档）", "Recognized Text (Fast)") }
        if isBarcode { return L10n.t("识别结果（二维码 / 条码）", "Recognized Barcode") }
        return L10n.t("识别结果", "Recognized Text")
    }

    /// OCR 结果文本区的无障碍标签 / 帮助
    static func ocrResultText() -> String {
        L10n.t("识别结果文本", "Recognized text")
    }

    static func ocrResultTextHelp() -> String {
        L10n.t("只读文本，可选中或复制；Tab 切到按钮，Esc 关闭",
               "Read-only text, selectable and copyable; Tab moves to the buttons, Esc closes")
    }

    // MARK: OCR 翻译开关与译文浮窗

    /// 主面板底部「翻译」开关的标签（按下 = 旁边的浮窗里显示译文）
    static func ocrTranslationToggle() -> String {
        L10n.t("翻译", "Translate")
    }

    /// 「翻译」开关的悬停说明 / 无障碍帮助：关闭时说明用途，按下时说明能收起来
    static func ocrTranslationToggleHelp(isOn: Bool) -> String {
        if isOn {
            return L10n.t("关闭译文浮窗", "Close the translation panel")
        }
        return L10n.t("在旁边的浮窗里显示译文", "Show the translation in a floating panel")
    }

    /// 译文浮窗标题
    static func ocrTranslationTitle() -> String {
        L10n.t("译文", "Translation")
    }

    /// 译文文本区的无障碍标签 / 帮助
    static func ocrTranslationText() -> String {
        L10n.t("译文文本", "Translated text")
    }

    static func ocrTranslationTextHelp() -> String {
        L10n.t("只读文本，可选中或复制；Tab 切到按钮，Esc 关闭",
               "Read-only text, selectable and copyable; Tab moves to the buttons, Esc closes")
    }

    /// 译文浮窗底部控件：方向下拉 / 重试 / 复制译文
    static func ocrTranslationDirection() -> String {
        L10n.t("翻译方向", "Translation direction")
    }

    static func ocrTranslationRetry() -> String {
        L10n.t("重试", "Retry")
    }

    static func ocrTranslationCopy() -> String {
        L10n.t("复制译文", "Copy translation")
    }

    static func ocrTranslationCopyHint() -> String {
        L10n.t("复制译文（回车）", "Copy the translation (Return)")
    }

    // MARK: OCR 结果面板（主操作：复制 / 继续框选 / 翻译 / 关闭；图钉置顶；⋯ 溢出菜单）

    static func ocrOptionMerge() -> String {
        L10n.t("智能合段", "Smart Merge")
    }

    static func ocrOptionMergeHelp() -> String {
        L10n.t("把被排版折断的行合并成段落；关闭则显示原始逐行文本",
               "Merge lines broken by layout wrapping into paragraphs; turn off to show the raw line-by-line text")
    }

    static func ocrOptionAlwaysOnTop() -> String {
        L10n.t("窗口置顶", "Keep on Top")
    }

    static func ocrOptionAlwaysOnTopHelp() -> String {
        L10n.t("让识别结果窗口保持浮动层级", "Keep the result window at the floating level")
    }

    static func ocrOptionCloseAfterCopy() -> String {
        L10n.t("拷贝后关闭", "Close After Copy")
    }

    static func ocrOptionCloseAfterCopyHelp() -> String {
        L10n.t("点「复制」或按 ⌘C 后自动关闭结果面板", "Close the result panel after Copy or ⌘C")
    }

    /// 开启「拷贝后关闭」时复制按钮的文案
    static func ocrCopyAndCloseButton() -> String {
        L10n.t("拷贝并关闭", "Copy & Close")
    }

    /// 开启「拷贝后关闭」时复制按钮的悬停说明
    static func ocrCopyAllAndCloseTip() -> String {
        L10n.t("复制全部内容并关闭面板（回车）", "Copy all text and close the panel (Return)")
    }

    /// 主操作按钮：继续框选（连续识别追加动作）
    static func ocrContinueButton() -> String {
        L10n.t("继续框选", "Continue Selection")
    }

    static func ocrContinueButtonHelp() -> String {
        L10n.t("框选下一块区域，识别结果追加到当前文本；Esc 结束连续识别",
               "Drag another region and append its text to the current document; Esc ends continuous OCR")
    }

    /// 右上角 ⋯ 溢出菜单按钮
    static func ocrMoreOptions() -> String {
        L10n.t("更多选项", "More Options")
    }

    static func ocrMoreOptionsHelp() -> String {
        L10n.t("智能合段、拷贝后关闭、标点、重识上次区域、重选区域",
               "Smart Merge, Close After Copy, punctuation, recapture the last region, reselect area")
    }

    /// 溢出菜单里的标点子菜单标题
    static func ocrPunctuationMenu() -> String {
        L10n.t("标点", "Punctuation")
    }

    /// 标点：不转换（原样输出）
    static func ocrPunctuationNone() -> String {
        L10n.t("原样", "As-is")
    }

    /// 标点快捷替换：英文标点（中文全角 → 英文半角 + 空格）
    static func ocrPunctuationEnglish() -> String {
        L10n.t("英文标点", "English Punctuation")
    }

    static func ocrPunctuationEnglishHelp() -> String {
        L10n.t("把结果里的中文全角标点转成英文半角标点并补空格",
               "Convert Chinese full-width punctuation in the result to English ASCII punctuation with spaces")
    }

    /// 标点快捷替换：中文标点（英文半角 → 中文全角）
    static func ocrPunctuationChinese() -> String {
        L10n.t("中文标点", "Chinese Punctuation")
    }

    static func ocrPunctuationChineseHelp() -> String {
        L10n.t("把结果里的英文半角标点转回中文全角标点",
               "Convert English ASCII punctuation in the result back to Chinese full-width punctuation")
    }

    /// 面板溢出菜单 / 状态栏菜单：「重识上次区域」动作
    static func ocrRecaptureMenuItem() -> String {
        L10n.t("重识上次区域", "Recapture Last Region")
    }

    static func ocrRecaptureButton() -> String {
        L10n.t("重识上次区域（R）", "Recapture Last Region (R)")
    }

    static func ocrRecaptureButtonHelp() -> String {
        L10n.t("直接用上次框选的区域抓屏识别，不再框选",
               "Capture and recognize the last selected area directly without selecting again")
    }

    static func ocrReselectButton() -> String {
        L10n.t("重选区域", "Reselect Area")
    }

    static func ocrReselectButtonHelp() -> String {
        L10n.t("回到选区重新框选要识别的区域", "Return to selection to drag a new area to recognize")
    }

    static func ocrFixedRegionLostTitle() -> String {
        L10n.t("固定区域已失效", "Fixed region unavailable")
    }

    static func ocrFixedRegionLostMessage() -> String {
        L10n.t("固定区域已失效（屏幕已断开或区域不在屏幕内），请重新框选。",
               "The fixed region is no longer valid (display disconnected or area off-screen). Please select the area again.")
    }

    /// 快捷键不可用时的轻提示文案（同时用于遮罩 toast 与 VoiceOver 播报）
    static func shortcutBlockReason(_ reason: SelectionShortcuts.BlockReason) -> String {
        switch reason {
        case .recordingPickerOnly:
            return L10n.t("录制选区时仅支持确认、取消和方向键",
                          "In recording selection only confirm, cancel, and arrow keys work")
        case .noValidSelection:
            return L10n.t("请先拖出有效选区", "Drag a valid selection first")
        case .nothingToUndo:
            return L10n.t("没有可撤销的操作", "Nothing to undo")
        case .nothingToRedo:
            return L10n.t("没有可重做的操作", "Nothing to redo")
        case .noSelectedAnnotation:
            return L10n.t("先选中标注", "Select an annotation first")
        case .noColorUnderCursor:
            return L10n.t("光标下没有可取的颜色", "No color under the cursor")
        }
    }

    static func shortcutHelpOpened() -> String {
        let cancel = SelectionShortcuts.displayString(for: .cancel)
        return L10n.t("快捷键速查已打开，按 %@ 关闭", "Keyboard shortcuts opened, press %@ to close", String(describing: (cancel)))
    }

    /// 选区尺寸（像素）
    static func selectionSize(pixelWidth: Int, pixelHeight: Int) -> String {
        L10n.t("选区 %@ × %@ 像素", "Selection %@ × %@ pixels", String(describing: (pixelWidth)), String(describing: (pixelHeight)))
    }

    /// 单个标注的只读描述（方框 / 椭圆 / 箭头 / 直线 / 画笔 / 文本 / 打码）
    static func annotation(_ annotation: Annotation, ordinal: Int, scale: CGFloat) -> String {
        switch annotation.shape {
        case .rectangle(let rect):
            let size = pixelSize(rect, scale: scale)
            return L10n.t("方框 %@，%@ × %@ 像素", "Rectangle %@, %@ × %@ pixels", String(describing: (ordinal)), String(describing: (size.width)), String(describing: (size.height)))
        case .ellipse(let rect):
            let size = pixelSize(rect, scale: scale)
            return L10n.t("椭圆 %@，%@ × %@ 像素", "Ellipse %@, %@ × %@ pixels", String(describing: (ordinal)), String(describing: (size.width)), String(describing: (size.height)))
        case .redaction(let rect, let style):
            let size = pixelSize(rect, scale: scale)
            let ordinalText = String(describing: ordinal)
            let widthText = String(describing: size.width)
            let heightText = String(describing: size.height)
            switch style {
            case .mosaic:
                return L10n.t("马赛克 %@，%@ × %@ 像素", "Mosaic %@, %@ × %@ pixels",
                              ordinalText, widthText, heightText)
            case .gaussianBlur:
                return L10n.t("高斯模糊 %@，%@ × %@ 像素", "Gaussian blur %@, %@ × %@ pixels",
                              ordinalText, widthText, heightText)
            case .solidFill:
                return L10n.t("纯色色块 %@，%@ × %@ 像素", "Solid fill %@, %@ × %@ pixels",
                              ordinalText, widthText, heightText)
            }
        case .arrow:
            return L10n.t("箭头 %@", "Arrow %@", String(describing: (ordinal)))
        case .line(let start, let end):
            if annotation.isMeasure {
                // 测量线：把实时像素长度读出来（与画面上的数值标签同一份换算）
                let pixels = MeasureAnnotation.pixelLength(from: start, to: end, pixelScale: scale)
                return L10n.t("测量线 %@，%@ 像素", "Measure line %@, %@ pixels",
                              String(describing: ordinal), String(describing: pixels))
            }
            return L10n.t("直线 %@", "Line %@", String(describing: (ordinal)))
        case .brush(let points):
            return L10n.t("画笔 %@，%@ 个点", "Brush %@, %@ points", String(describing: (ordinal)), String(describing: (points.count)))
        case .text(_, let text, _):
            return L10n.t("文本 %@：%@", "Text %@: %@", String(describing: (ordinal)), String(describing: (text)))
        case .highlighter(let points):
            return L10n.t("高亮笔 %@，%@ 个点", "Highlighter %@, %@ points", String(describing: (ordinal)), String(describing: (points.count)))
        case .step(_, let number):
            return L10n.t("序号 %@：%@", "Step %@: %@", String(describing: (ordinal)), String(describing: (number)))
        }
    }

    // MARK: 长截图预览面板

    static func previewTitle() -> String {
        L10n.t("长截图", "Long Screenshot")
    }

    static func previewDirection(_ direction: ScrollDirection?) -> String {
        switch direction {
        case .down: return L10n.t("滚动方向：↓ 向下", "Direction: ↓ Down")
        case .up: return L10n.t("滚动方向：↑ 向上", "Direction: ↑ Up")
        case .right: return L10n.t("滚动方向：→ 向右", "Direction: → Right")
        case .left: return L10n.t("滚动方向：← 向左", "Direction: ← Left")
        case nil: return L10n.t("滚动方向：检测中…", "Direction: detecting…")
        }
    }

    static func previewButton(_ button: PreviewButton) -> String {
        switch button {
        case .finish: return L10n.t("完成", "Done")
        case .pin: return L10n.t("贴图", "Pin")
        case .save: return L10n.t("保存…", "Save…")
        case .cancel: return L10n.t("取消", "Cancel")
        }
    }

    // MARK: 历史截图窗口

    static func historyGrid() -> String {
        L10n.t("历史截图网格", "Screenshot history grid")
    }

    static func historyGridHelp() -> String {
        L10n.t("方向键切换选择，Home / End 跳到首尾，回车或双击复制到剪贴板，空格预览，Delete 删除",
               "Arrow keys change selection, Home / End jump to first or last, Return or double-click copies to clipboard, Space previews, Delete removes")
    }

    static func historyEntry(time: String, pixelWidth: Int, pixelHeight: Int) -> String {
        L10n.t("%@，%@×%@ 像素", "%@, %@×%@ pixels",
               String(describing: time), String(describing: pixelWidth), String(describing: pixelHeight))
    }

    static func historyEntryHelp() -> String {
        L10n.t("按回车复制到剪贴板，空格预览，Delete 删除", "Return copies to clipboard, Space previews, Delete removes")
    }

    // MARK: 录制控制条

    static func recordingGroup() -> String {
        L10n.t("录制控制条", "Recording controls")
    }

    static func recordingGroupHelp() -> String {
        L10n.t("Tab 或方向键切换控件，空格或回车触发，Esc 取消",
               "Tab or arrow keys move between controls, Space or Return activates, Esc cancels")
    }

    /// 录制控制条上的按钮 / 开关标签（含当前值：帧率、清晰度、倒计时、各开关的开/关）
    static func recordingButton(_ button: RecordButton, options: RecordingOptions) -> String {
        switch button {
        case .start: return L10n.t("开始录制", "Start Recording")
        case .stop: return L10n.t("停止", "Stop")
        case .cancel: return L10n.t("取消", "Cancel")
        case .frameRate:
            return L10n.t("帧率：%@ fps", "Frame rate: %@ fps", String(describing: (options.normalizedFrameRate)))
        case .quality:
            return L10n.t("清晰度：%@", "Quality: %@", String(describing: (options.quality.displayName)))
        case .countdown:
            let seconds = options.countdownSeconds
            return seconds == 0
                ? L10n.t("倒计时：不定时", "Countdown: off")
                : L10n.t("倒计时：%@ 秒", "Countdown: %@s", String(describing: (seconds)))
        case .sound:
            return options.capturesSystemAudio ? L10n.t("声音：开", "Sound: on") : L10n.t("声音：关", "Sound: off")
        case .microphone:
            return options.capturesMicrophone ? L10n.t("麦克风：开", "Microphone: on") : L10n.t("麦克风：关", "Microphone: off")
        case .cursor:
            return options.showsCursor ? L10n.t("光标：开", "Cursor: on") : L10n.t("光标：关", "Cursor: off")
        case .liveAnnotation:
            return options.liveAnnotation ? L10n.t("实时标注：开", "Live annotation: on") : L10n.t("实时标注：关", "Live annotation: off")
        case .keystrokes:
            return options.displaysKeystrokes ? L10n.t("按键显示：开", "Keystrokes: on") : L10n.t("按键显示：关", "Keystrokes: off")
        case .camera:
            return options.showsCamera ? L10n.t("摄像头画中画：开", "Camera: on") : L10n.t("摄像头画中画：关", "Camera: off")
        }
    }

    /// 没检测到摄像头时控制条「镜头」开关置灰的说明（悬停 tooltip 与 VoiceOver help 共用一条文案）
    static func recordingCameraUnavailableHelp() -> String {
        L10n.t("未检测到摄像头", "No camera detected")
    }

    /// 录制控制条上的计时 / 倒计时文本的帮助说明
    static func recordingElapsedHelp(_ phase: RecordingControlPhase) -> String {
        phase == .countdown
            ? L10n.t("倒计时，即将开始录制", "Countdown before recording starts")
            : L10n.t("已录制时长", "Elapsed recording time")
    }

    // MARK: 录制状态项 / 录后预览

    /// 菜单栏红色停止项：标签区分录制 / 已暂停，值报当前计时
    static func recordingStatusLabel(paused: Bool) -> String {
        paused
            ? L10n.t("录制已暂停", "Recording paused")
            : L10n.t("停止录制", "Stop Recording")
    }

    static func recordingStatusValue(elapsed: String, paused: Bool) -> String {
        paused
            ? L10n.t("已暂停，已录制 %@", "Paused, elapsed %@", String(describing: elapsed))
            : L10n.t("已录制 %@", "Elapsed %@", String(describing: elapsed))
    }

    static func recordingStatusHelp() -> String {
        L10n.t("点一下停止录制；右键可暂停或继续录制",
               "Click to stop recording; right-click to pause or resume")
    }

    static func recordingPreviewTitle() -> String {
        L10n.t("录屏预览", "Recording Preview")
    }

    static func recordingPreviewImage() -> String {
        L10n.t("录屏预览画面", "Recording preview")
    }

    static func recordingPreviewImageHelp() -> String {
        L10n.t("按空格暂停或继续预览，Esc 丢弃", "Press Space to pause or resume preview, Esc discards")
    }

    static func recordingTrimGroup() -> String {
        L10n.t("裁剪区间", "Trim range")
    }

    static func recordingTrimStart() -> String {
        L10n.t("裁剪起点", "Trim start")
    }

    static func recordingTrimEnd() -> String {
        L10n.t("裁剪终点", "Trim end")
    }

    /// 多段裁剪时第 index（0 起）段的起点 / 终点标签
    static func recordingTrimSegmentStart(_ index: Int) -> String {
        L10n.t("第 %@ 段起点", "Segment %@ start", String(describing: (index + 1)))
    }

    static func recordingTrimSegmentEnd(_ index: Int) -> String {
        L10n.t("第 %@ 段终点", "Segment %@ end", String(describing: (index + 1)))
    }

    static func recordingTrimHelp() -> String {
        L10n.t("左右方向键调整把手，Tab 切换起点 / 终点，Shift 每次 1 秒",
               "Left and right arrows adjust the handle, Tab switches start and end, Shift moves 1 second")
    }

    static func recordingPreviewBusy() -> String {
        L10n.t("正在裁剪录屏", "Trimming recording")
    }

    static func recordingOutputToast(title: String, detail: String) -> String {
        detail.isEmpty
            ? title
            : L10n.t("%@，%@", "%@, %@", String(describing: title), String(describing: detail))
    }

    static func recordingOutputToastHelp(opensFile: Bool) -> String {
        opensFile
            ? L10n.t("点一下在访达中显示录屏文件", "Click to reveal the recording in Finder")
            : L10n.t("点一下关闭提示", "Click to dismiss")
    }

    // MARK: 贴图窗口

    static func pin(pixelWidth: Int, pixelHeight: Int) -> String {
        L10n.t("贴图：%@×%@ 像素", "Pinned image: %@×%@ pixels", String(describing: (pixelWidth)), String(describing: (pixelHeight)))
    }

    static func pinHelp() -> String {
        L10n.t("拖动移动，四角拖拽缩放，滚轮缩放；Esc 关闭、⌘C 复制、⌘S 保存为…、方向键微调（Shift 10 点）、空格 标注、H 阴影、[ / ] 调不透明度、⌘W 关闭、⇧⌘W 全部关闭、⌃H 隐藏/显示全部",
               "Drag to move, drag a corner to resize, scroll to zoom; Esc closes, ⌘C copies, ⌘S saves, arrow keys nudge (Shift = 10pt), Space annotates, H toggles shadow, [ / ] adjust opacity, ⌘W closes, ⇧⌘W closes all, ⌃H hides/shows all")
    }

    static func pinAction(_ action: PinAction) -> String {
        switch action {
        case .copy: return L10n.t("复制", "Copy")
        case .saveAs: return L10n.t("保存为…", "Save As…")
        case .actualSize: return L10n.t("实际大小（100%）", "Actual Size (100%)")
        case .close: return L10n.t("关闭", "Close")
        case .recognizeText: return L10n.t("识别文字", "Recognize Text")
        case .openFile: return L10n.t("从文件打开…", "Open from File…")
        case .annotate: return L10n.t("标注", "Annotate")
        case .saveToShelf: return L10n.t("保存至暂存库", "Save to Shelf")
        case .toggleShadow: return L10n.t("切换阴影", "Toggle Shadow")
        case .rotateLeft: return L10n.t("向左旋转 90°", "Rotate Left 90°")
        case .rotateRight: return L10n.t("向右旋转 90°", "Rotate Right 90°")
        case .flipHorizontal: return L10n.t("水平翻转", "Flip Horizontally")
        case .flipVertical: return L10n.t("垂直翻转", "Flip Vertically")
        case .toggleTextSelection: return L10n.t("选字模式", "Live Text")
        case .zoom50: return L10n.t("缩放到 50%", "Zoom to 50%")
        case .zoom100: return L10n.t("缩放到 100%", "Zoom to 100%")
        case .zoom200: return L10n.t("缩放到 200%", "Zoom to 200%")
        case .zoomOut: return L10n.t("缩小 10%", "Zoom Out 10%")
        case .zoomIn: return L10n.t("放大 10%", "Zoom In 10%")
        case .toggleClickThrough: return L10n.t("鼠标穿透", "Click-through")
        case .closeAll: return L10n.t("全部关闭", "Close All")
        case .toggleHideAll: return L10n.t("隐藏 / 显示全部贴图", "Hide / Show All Pinned Images")
        }
    }

    // MARK: 贴图悬浮控制胶囊条

    static func pinControlPanel() -> String {
        L10n.t("贴图控制面板", "Pin Controls")
    }

    static func pinControlPanelHelp() -> String {
        L10n.t("缩放（50%–200%）、旋转 / 翻转、选字模式；点击百分比打开缩放预设与滑条；方向键移动贴图（可斜向、按住连发）；按住拖动柄或按住 ⌥ 拖动可移动",
               "Zoom (50%–200%), rotate / flip, Live Text; click the percentage for presets and slider; arrow keys move the pin (diagonals, hold to repeat); drag the grip or hold ⌥ to move")
    }

    static func pinControlLabel(_ item: PinControlPanelItem) -> String {
        switch item {
        case .grip: return L10n.t("拖动贴图", "Drag Pin")
        case .zoomOut: return L10n.t("缩小", "Zoom Out")
        case .zoomIn: return L10n.t("放大", "Zoom In")
        case .zoomPreset(let index):
            let preset = PinZoom.presets.indices.contains(index) ? PinZoom.presets[index] : 1
            return L10n.t("缩放到 %@", "Zoom to %@",
                          String(describing: PinZoom.percentText(forPercent: preset)))
        case .zoomSlider: return L10n.t("缩放比例", "Zoom Level")
        case .zoomReadout: return L10n.t("当前缩放", "Current Zoom")
        case .rotateLeft: return L10n.t("向左旋转 90°", "Rotate Left 90°")
        case .rotateRight: return L10n.t("向右旋转 90°", "Rotate Right 90°")
        case .flipHorizontal: return L10n.t("水平翻转", "Flip Horizontally")
        case .flipVertical: return L10n.t("垂直翻转", "Flip Vertically")
        case .pad(let direction): return pinPadLabel(direction)
        case .textSelection: return L10n.t("选字模式", "Live Text")
        case .close: return L10n.t("关闭贴图", "Close Pin")
        }
    }

    static func pinPadLabel(_ direction: PinPadDirection) -> String {
        switch direction {
        case .up: return L10n.t("向上移动", "Move Up")
        case .upRight: return L10n.t("向右上移动", "Move Up-Right")
        case .right: return L10n.t("向右移动", "Move Right")
        case .downRight: return L10n.t("向右下移动", "Move Down-Right")
        case .down: return L10n.t("向下移动", "Move Down")
        case .downLeft: return L10n.t("向左下移动", "Move Down-Left")
        case .left: return L10n.t("向左移动", "Move Left")
        case .upLeft: return L10n.t("向左上移动", "Move Up-Left")
        }
    }

    static func pinControlHelp(_ item: PinControlPanelItem) -> String? {
        switch item {
        case .grip:
            return L10n.t("按住拖动移动贴图（选字模式下也可用）；单击打开八向移动盘；也可用方向键移动（可斜向、按住连发）",
                          "Drag to move the pin (works in Live Text mode too); click for the 8-way move pad; arrow keys also move it (diagonals, hold to repeat)")
        case .zoomOut:
            return L10n.t("以窗口中心为锚缩小 10%（50%–200%）", "Zoom out 10% around the window center (50%–200%)")
        case .zoomIn:
            return L10n.t("以窗口中心为锚放大 10%（50%–200%）", "Zoom in 10% around the window center (50%–200%)")
        case .zoomPreset:
            return L10n.t("以窗口中心为锚精确缩放", "Zoom precisely around the window center")
        case .zoomSlider:
            return L10n.t("拖动以窗口中心为锚实时缩放；50%–200%，滚轮可超过 200%", "Drag to zoom live around the window center; 50%–200%, scroll wheel can go past 200%")
        case .zoomReadout:
            return L10n.t("当前缩放；点击打开 50% / 100% / 200% 预设与 50%–200% 滑条",
                          "Current zoom; click to open 50% / 100% / 200% presets and the 50%–200% slider")
        case .rotateRight:
            return L10n.t("点击向右旋转 90°；右键或按住 ⌥ 点击选择向左旋转 / 水平翻转 / 垂直翻转；方向键移动贴图",
                          "Click to rotate right 90°; right-click or ⌥-click for rotate left / flip horizontally / flip vertically; arrow keys move the pin")
        case .rotateLeft:
            return L10n.t("图像与窗口一起旋转 90°，保持中心、宽高互换", "Rotate image and window 90°, keeping the center and swapping width/height")
        case .flipHorizontal, .flipVertical:
            return L10n.t("翻转图像，窗口不变", "Flip the image; window stays the same")
        case .pad:
            return L10n.t("点按移动 1 屏幕像素，按住连续移动", "Click to move 1 screen pixel; hold to keep moving")
        case .textSelection:
            return L10n.t("打开后可直接在图上选择文字（系统 Live Text）；按住 ⌥ 拖动或用拖动柄移动贴图", "Turn on to select text on the image (system Live Text); hold ⌥ or drag the grip to move the pin")
        case .close:
            return L10n.t("关闭这张贴图（⌘W）", "Close this pin (⌘W)")
        }
    }

    // MARK: 色盘（自定义颜色）

    /// 色相角度（0...360）
    static func hueDegrees(_ hue: CGFloat) -> Int {
        Int((min(max(hue, 0), 1) * 360).rounded())
    }

    /// 0...1 的通道值 → 百分比（0...100）
    static func percent(_ value: CGFloat) -> Int {
        Int((min(max(value, 0), 1) * 100).rounded())
    }

    /// 色盘通道的标签（带当前值）
    static func pickerChannel(_ channel: PickerChannel, value: CGFloat) -> String {
        switch channel {
        case .hue: return L10n.t("色相：%@°", "Hue: %@°", String(describing: (hueDegrees(value))))
        case .saturation: return L10n.t("饱和度：%@%", "Saturation: %@%", String(describing: (percent(value))))
        case .brightness: return L10n.t("明度：%@%", "Brightness: %@%", String(describing: (percent(value))))
        }
    }

    /// 色盘通道的数值文本
    static func pickerValue(_ channel: PickerChannel, value: CGFloat) -> String {
        switch channel {
        case .hue: return "\(hueDegrees(value))°"
        case .saturation, .brightness: return "\(percent(value))%"
        }
    }

    /// 视图坐标的尺寸 → 像素尺寸（四舍五入，至少 0）
    private static func pixelSize(_ rect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        (
            width: max(Int((rect.width * scale).rounded()), 0),
            height: max(Int((rect.height * scale).rounded()), 0)
        )
    }
}

/// 各控件的无障碍元素清单（纯函数：输入当前状态，输出元素列表——**每次现算，不缓存**）
enum AccessibilityItems {
    // MARK: - 工具栏（选区视图里的自绘工具栏）

    /// 工具栏按钮 / 颜色圆点 / 颜色盘 / 字体 / 打码类型 / 大小滑块。
    /// 清单随 `layout` 变化：属性区没展开时 `layout.colorRects` 为空、`layout.sliderTrackRect` 为 nil，
    /// 于是不会冒出颜色 / 滑块元素；撤销 / 重做不可用时 `isEnabled = false`。
    static func toolbarItems(layout: SelectionToolbarLayout,
                             tools: [AnnotationTool],
                             styleKind: AnnotationTool,
                             lineWidth: CGFloat,
                             canUndo: Bool,
                             canRedo: Bool,
                             activeTool: AnnotationTool?,
                             selectedColorIndex: Int?,
                             isPickerOpen: Bool,
                             confirmAction: ConfirmAction = .copy,
                             redactionStyle: RedactionStyle = .mosaic,
                             opacity: CGFloat = 1,
                             textDecoration: TextDecoration = .none,
                             lineStyle: LineStyle = .plain,
                             isMeasure: Bool = false) -> [AccessibilityItem] {
        var items: [AccessibilityItem] = []

        // 第一行：5 个工具
        for (index, rect) in layout.toolRects.enumerated() {
            guard tools.indices.contains(index) else { continue }
            let tool = tools[index]
            items.append(AccessibilityItem(
                id: "toolbar.tool.\(index)",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .tool(tool)),
                help: SelectionShortcuts.detail(for: .tool(tool)),
                value: tool == activeTool ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.tool(tool))
            ))
        }

        // 第一行右侧：贴图 / OCR / 选字 / 长截图 / 撤销 / 重做 / 保存 / 确认
        let rightButtons: [(SelectionToolbarItem, CGRect, Bool)] = [
            (.watermark, layout.watermarkRect, true),
            (.pin, layout.pinRect, true),
            (.ocr, layout.ocrRect, true),
            (.liveText, layout.liveTextRect, true),
            (.longCapture, layout.longCaptureRect, true),
            (.undo, layout.undoRect, canUndo),
            (.redo, layout.redoRect, canRedo),
            (.save, layout.saveRect, true),
            (.confirm, layout.confirmRect, true)
        ]
        for (item, rect, enabled) in rightButtons {
            items.append(AccessibilityItem(
                id: "toolbar.\(identifier(for: item))",
                role: .button,
                label: SelectionToolbarTooltip.label(for: item, confirmAction: confirmAction),
                frame: rect,
                isEnabled: enabled,
                action: .toolbar(item)
            ))
        }

        // 第二行（属性区）：预设颜色圆点
        for (index, rect) in layout.colorRects.enumerated() {
            items.append(AccessibilityItem(
                id: "toolbar.color.\(index)",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .color(index)),
                value: index == selectedColorIndex ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.color(index))
            ))
        }
        if let rect = layout.customColorRect {
            items.append(AccessibilityItem(
                id: "toolbar.customColor",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .customColor),
                value: isPickerOpen ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.customColor)
            ))
        }
        if let rect = layout.fontButtonRect {
            items.append(AccessibilityItem(
                id: "toolbar.font",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .font),
                frame: rect,
                action: .toolbar(.font)
            ))
        }
        if let rect = layout.typeButtonRect {
            items.append(AccessibilityItem(
                id: "toolbar.mosaicType",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .mosaicType),
                value: redactionStyle.displayName,
                frame: rect,
                action: .toolbar(.mosaicType)
            ))
        }
        if let rect = layout.opacityButtonRect {
            let percent = Annotation.opacityPercent(opacity)
            items.append(AccessibilityItem(
                id: "toolbar.opacity",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .opacity),
                value: "\(percent)%",
                frame: rect,
                action: .toolbar(.opacity)
            ))
        }
        if let rect = layout.textBackgroundRect {
            items.append(AccessibilityItem(
                id: "toolbar.textBackground",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .textBackground),
                value: textDecoration.background ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.textBackground)
            ))
        }
        if let rect = layout.textBorderRect {
            items.append(AccessibilityItem(
                id: "toolbar.textBorder",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .textBorder),
                value: textDecoration.border ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.textBorder)
            ))
        }
        if let rect = layout.textShadowRect {
            items.append(AccessibilityItem(
                id: "toolbar.textShadow",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .textShadow),
                value: textDecoration.shadow ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.textShadow)
            ))
        }
        if let rect = layout.lineDashButtonRect {
            items.append(AccessibilityItem(
                id: "toolbar.lineDash",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .lineDash),
                value: lineStyle.dash.displayName,
                frame: rect,
                action: .toolbar(.lineDash)
            ))
        }
        if let rect = layout.arrowHeadButtonRect {
            items.append(AccessibilityItem(
                id: "toolbar.arrowHead",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .arrowHead),
                value: lineStyle.arrowHead.displayName,
                frame: rect,
                action: .toolbar(.arrowHead)
            ))
        }
        if let rect = layout.measureButtonRect {
            items.append(AccessibilityItem(
                id: "toolbar.measureToggle",
                role: .button,
                label: SelectionToolbarTooltip.label(for: .measureToggle),
                value: isMeasure ? selectedValue() : nil,
                frame: rect,
                action: .toolbar(.measureToggle)
            ))
        }
        if let track = layout.sliderTrackRect {
            // 滑块热区比轨道宽一点（好拖），无障碍元素用同一个命中区
            let frame = layout.sliderHitRect() ?? track
            items.append(AccessibilityItem(
                id: "toolbar.slider",
                role: .slider,
                label: SelectionToolbarTooltip.sliderTip(kind: styleKind,
                                                         redactionStyle: redactionStyle,
                                                         value: lineWidth),
                value: SelectionToolbarPainter.formatLineWidth(lineWidth),
                frame: frame,
                action: .sliderAdjust
            ))
        }

        return items
    }

    /// 选中态（VoiceOver 会在按钮后补一句「已选中 / selected」）
    static func selectedValue() -> String {
        L10n.t("已选中", "selected")
    }

    private static func identifier(for item: SelectionToolbarItem) -> String {
        switch item {
        case .tool(let tool): return "tool.\(tool.persistenceKey)"
        case .font: return "font"
        case .mosaicType: return "mosaicType"
        case .opacity: return "opacity"
        case .textBackground: return "textBackground"
        case .textBorder: return "textBorder"
        case .textShadow: return "textShadow"
        case .lineDash: return "lineDash"
        case .arrowHead: return "arrowHead"
        case .measureToggle: return "measureToggle"
        case .color(let index): return "color.\(index)"
        case .customColor: return "customColor"
        case .undo: return "undo"
        case .redo: return "redo"
        case .pin: return "pin"
        case .watermark: return "watermark"
        case .ocr: return "ocr"
        case .liveText: return "liveText"
        case .longCapture: return "longCapture"
        case .save: return "save"
        case .confirm: return "confirm"
        }
    }

    // MARK: - 长截图预览面板

    /// 面板里的只读文本（方向 / 状态 / 警告）+ 四个按钮（完成 / 贴图 / 保存 / 取消）
    static func previewItems(bounds: CGRect,
                             canFinish: Bool,
                             statusText: String,
                             warningText: String?,
                             direction: ScrollDirection?) -> [AccessibilityItem] {
        let rects = LongCapturePreviewLayout.rects(in: bounds)
        var items: [AccessibilityItem] = [
            AccessibilityItem(id: "preview.title",
                              role: .staticText,
                              label: AccessibilityLabels.previewTitle(),
                              frame: rects.title),
            AccessibilityItem(id: "preview.direction",
                              role: .staticText,
                              label: AccessibilityLabels.previewDirection(direction),
                              frame: rects.direction),
            AccessibilityItem(id: "preview.status",
                              role: .staticText,
                              label: statusText,
                              frame: rects.status)
        ]
        if let warningText, !warningText.isEmpty {
            items.append(AccessibilityItem(id: "preview.warning",
                                           role: .staticText,
                                           label: warningText,
                                           frame: rects.warning))
        }

        // 四个操作按钮：完成 / 贴图 / 保存 要有画布才可用，取消始终可用
        let buttons: [(PreviewButton, CGRect, Bool)] = [
            (.finish, rects.finishButton, canFinish),
            (.pin, rects.pinButton, canFinish),
            (.save, rects.saveButton, canFinish),
            (.cancel, rects.cancelButton, true)
        ]
        for (button, rect, enabled) in buttons {
            items.append(AccessibilityItem(
                id: "preview.\(buttonIdentifier(button))",
                role: .button,
                label: AccessibilityLabels.previewButton(button),
                frame: rect,
                isEnabled: enabled,
                action: .preview(button)
            ))
        }
        return items
    }

    private static func buttonIdentifier(_ button: PreviewButton) -> String {
        switch button {
        case .finish: return "finish"
        case .pin: return "pin"
        case .save: return "save"
        case .cancel: return "cancel"
        }
    }

    // MARK: - 录制控制条

    /// 就绪态：开始录制 / 帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标 / 标注 / 按键 / 镜头 / 取消；
    /// 录制态：计时文本 + 停止；倒计时态：倒计时文本 + 取消。
    /// `cameraAvailable == false`（没检测到摄像头）时「镜头」置灰：`isEnabled = false`、按关显示、
    /// help 说明「未检测到摄像头」，本次录制不叠画中画（options 里的偏好不变）。
    static func recordingItems(phase: RecordingControlPhase,
                               size: CGSize,
                               options: RecordingOptions,
                               elapsedText: String,
                               cameraAvailable: Bool = true) -> [AccessibilityItem] {
        switch phase {
        case .ready:
            let camera = RecordingCameraOption.presentation(preferredShowsCamera: options.showsCamera,
                                                            cameraAvailable: cameraAvailable)
            let effectiveOptions = RecordingCameraOption.effectiveOptions(from: options,
                                                                           cameraAvailable: cameraAvailable)
            let buttons: [(RecordButton, CGRect)] = [
                (.start, RecordingControlLayout.startRect(in: size)),
                (.frameRate, RecordingControlLayout.frameRateRect(in: size)),
                (.quality, RecordingControlLayout.qualityRect(in: size)),
                (.countdown, RecordingControlLayout.countdownRect(in: size)),
                (.sound, RecordingControlLayout.soundRect(in: size)),
                (.microphone, RecordingControlLayout.microphoneRect(in: size)),
                (.cursor, RecordingControlLayout.cursorRect(in: size)),
                (.liveAnnotation, RecordingControlLayout.liveAnnotationRect(in: size)),
                (.keystrokes, RecordingControlLayout.keystrokesRect(in: size)),
                (.camera, RecordingControlLayout.cameraRect(in: size)),
                (.cancel, RecordingControlLayout.cancelRect(in: size))
            ]
            return buttons.map { button, rect in
                let isCamera = button == .camera
                let enabled = !isCamera || camera.isEnabled
                return AccessibilityItem(
                    id: "recording.\(recordingIdentifier(button))",
                    role: .button,
                    label: AccessibilityLabels.recordingButton(button, options: effectiveOptions),
                    help: isCamera && !enabled ? AccessibilityLabels.recordingCameraUnavailableHelp() : nil,
                    frame: rect,
                    isEnabled: enabled,
                    action: .recording(button)
                )
            }

        case .countdown:
            return [
                AccessibilityItem(id: "recording.elapsed",
                                  role: .staticText,
                                  label: elapsedText,
                                  help: AccessibilityLabels.recordingElapsedHelp(.countdown),
                                  value: elapsedText,
                                  frame: RecordingControlLayout.countdownLabelRect(in: size)),
                AccessibilityItem(id: "recording.cancel",
                                  role: .button,
                                  label: AccessibilityLabels.recordingButton(.cancel, options: options),
                                  frame: RecordingControlLayout.cancelRect(in: size),
                                  action: .recording(.cancel))
            ]

        case .recording:
            return [
                AccessibilityItem(id: "recording.elapsed",
                                  role: .staticText,
                                  label: elapsedText,
                                  help: AccessibilityLabels.recordingElapsedHelp(.recording),
                                  value: elapsedText,
                                  frame: RecordingControlLayout.elapsedLabelRect(in: size)),
                AccessibilityItem(id: "recording.stop",
                                  role: .button,
                                  label: AccessibilityLabels.recordingButton(.stop, options: options),
                                  frame: RecordingControlLayout.stopRect(in: size),
                                  action: .recording(.stop))
            ]
        }
    }

    private static func recordingIdentifier(_ button: RecordButton) -> String {
        switch button {
        case .start: return "start"
        case .stop: return "stop"
        case .cancel: return "cancel"
        case .frameRate: return "frameRate"
        case .quality: return "quality"
        case .countdown: return "countdown"
        case .sound: return "sound"
        case .microphone: return "microphone"
        case .cursor: return "cursor"
        case .liveAnnotation: return "liveAnnotation"
        case .keystrokes: return "keystrokes"
        case .camera: return "camera"
        }
    }

    // MARK: - 录屏预览裁剪条

    /// 录屏预览窗口里的裁剪条：每段保留区间各有起点 / 终点滑块（单段沿用旧 id；
    /// VoiceOver 可增减一档，键盘方向键走同一份 `RecordingTrim.nudging`）
    static func recordingTrimItems(trim: RecordingTrim,
                                   duration: TimeInterval,
                                   bounds: CGRect,
                                   isEnabled: Bool = true) -> [AccessibilityItem] {
        let single = trim.segments.count == 1
        var items: [AccessibilityItem] = []
        for (index, _) in trim.segments.enumerated() {
            for handle in [RecordingTrimHandle(segment: index, edge: .start),
                           RecordingTrimHandle(segment: index, edge: .end)] {
                let isStart = handle.edge == .start
                let frame = RecordingTrimLayout.handleRect(handle: handle, trim: trim,
                                                           duration: duration, in: bounds)
                let id: String
                let label: String
                if single {
                    id = isStart ? "recording.trim.start" : "recording.trim.end"
                    label = isStart ? AccessibilityLabels.recordingTrimStart() : AccessibilityLabels.recordingTrimEnd()
                } else {
                    id = "recording.trim.\(index).\(isStart ? "start" : "end")"
                    label = isStart ? AccessibilityLabels.recordingTrimSegmentStart(index)
                                    : AccessibilityLabels.recordingTrimSegmentEnd(index)
                }
                items.append(AccessibilityItem(id: id,
                                               role: .slider,
                                               label: label,
                                               help: AccessibilityLabels.recordingTrimHelp(),
                                               value: RecordingTrim.formatTime(trim.time(for: handle)),
                                               frame: frame,
                                               isEnabled: isEnabled,
                                               action: .recordingTrim(handle)))
            }
        }
        return items
    }

    // MARK: - 遮罩里的标注（只读描述）

    /// 每个已落标注一条只读描述（方框 / 椭圆 / 箭头 / 直线 / 画笔 / 文本 / 马赛克）
    static func annotationItems(annotations: [Annotation], scale: CGFloat) -> [AccessibilityItem] {
        annotations.enumerated().map { index, annotation in
            AccessibilityItem(
                id: "annotation.\(index)",
                role: .staticText,
                label: AccessibilityLabels.annotation(annotation, ordinal: index + 1, scale: scale),
                frame: annotationFrame(annotation)
            )
        }
    }

    /// 标注的包围盒（视图坐标）：方框 / 椭圆 / 马赛克 / 文本是自身矩形，箭头 / 直线 / 画笔按点集算
    static func annotationFrame(_ annotation: Annotation) -> CGRect {
        switch annotation.shape {
        case .rectangle(let rect), .ellipse(let rect), .redaction(let rect, _), .text(let rect, _, _):
            return rect
        case .step(let center, _):
            return AnnotationGeometry.stepRect(center: center, lineWidth: annotation.lineWidth)
        case .arrow(let from, let to):
            var box = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                             width: abs(to.x - from.x), height: abs(to.y - from.y))
            for head in AnnotationGeometry.arrowHeads(from: from, to: to, lineWidth: annotation.lineWidth,
                                                      style: annotation.lineStyle.arrowHead) {
                for point in [head.left, head.right] {
                    box = box.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
                }
            }
            return box
        case .line(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                          width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .brush(let points), .highlighter(let points):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in points.dropFirst() {
                minX = min(minX, point.x)
                maxX = max(maxX, point.x)
                minY = min(minY, point.y)
                maxY = max(maxY, point.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    // MARK: - 色盘（属性区「自定义颜色」打开的面板）

    /// 色盘面板：色相 / 饱和度 / 明度三个可调滑块。
    /// 色轮与明度条是自绘的（鼠标拖），键盘 / VoiceOver 用这三个滑块调色。
    static func pickerItems(layout: SelectionPickerLayout,
                            hue: CGFloat,
                            saturation: CGFloat,
                            value: CGFloat) -> [AccessibilityItem] {
        let channels: [(PickerChannel, CGFloat, CGRect)] = [
            (.hue, hue, layout.wheelRect),
            (.saturation, saturation, layout.wheelRect),
            (.brightness, value, layout.valueRect)
        ]
        return channels.map { channel, current, rect in
            AccessibilityItem(
                id: "picker.\(pickerIdentifier(channel))",
                role: .slider,
                label: AccessibilityLabels.pickerChannel(channel, value: current),
                value: AccessibilityLabels.pickerValue(channel, value: current),
                frame: rect,
                action: .pickerAdjust(channel)
            )
        }
    }

    /// 色盘里的本工具常用样式胶囊（颜色 + 大小；点一下同时套用并收起色盘）
    static func pickerStyleComboItems(layout: SelectionPickerLayout, combos: [PickerComboSwatch]) -> [AccessibilityItem] {
        var items: [AccessibilityItem] = []
        for (index, rect) in layout.styleComboRects.enumerated() where combos.indices.contains(index) {
            let combo = combos[index]
            let sizeLabel = SelectionToolbarPainter.formatLineWidth(combo.size)
            items.append(AccessibilityItem(
                id: "picker.styleCombo.\(index)",
                role: .button,
                label: "\(L10n.t("常用样式", "Frequent styles")) \(index + 1)",
                value: "\(hexString(combo.color)) · \(sizeLabel)",
                frame: rect,
                action: .pickerPickStyleCombo(index)
            ))
        }
        return items
    }

    /// 色盘里的一排多彩预设色块（点一下套用该颜色并收起色盘）：标签「预设色：<颜色名>」/ HEX 值 / 套用动作
    static func pickerPresetItems(layout: SelectionPickerLayout,
                                  presets: [NSColor] = PickerPresetPalette.colors) -> [AccessibilityItem] {
        var items: [AccessibilityItem] = []
        for (index, rect) in layout.presetSwatchRects.enumerated() where presets.indices.contains(index) {
            let name = PickerPresetPalette.name(at: index)
                ?? L10n.t("预设色", "Preset color") + " \(index + 1)"
            items.append(AccessibilityItem(
                id: "picker.preset.\(index)",
                role: .button,
                label: L10n.t("预设色：%@", "Preset color: %@", name),
                value: hexString(presets[index]),
                frame: rect,
                action: .pickerPickPresetColor(index)
            ))
        }
        return items
    }

    /// 色盘底部的常用色色块（点一下套用该颜色并收起色盘）
    static func pickerRecentItems(layout: SelectionPickerLayout, recentColors: [NSColor]) -> [AccessibilityItem] {
        var items: [AccessibilityItem] = []
        for (index, rect) in layout.recentSwatchRects.enumerated() where recentColors.indices.contains(index) {
            items.append(AccessibilityItem(
                id: "picker.recent.\(index)",
                role: .button,
                label: "\(L10n.t("常用色", "Frequent colors")) \(index + 1)",
                value: hexString(recentColors[index]),
                frame: rect,
                action: .pickerPickRecentColor(index)
            ))
        }
        return items
    }

    /// NSColor → `#RRGGBB`（取整夹到 0...255；转不了 sRGB 返回空串）
    private static func hexString(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "" }
        func byte(_ value: CGFloat) -> UInt8 {
            UInt8(max(0, min(255, (value * 255).rounded())))
        }
        return ColorMagnifier.hexString(red: byte(rgb.redComponent),
                                        green: byte(rgb.greenComponent),
                                        blue: byte(rgb.blueComponent))
    }

    private static func pickerIdentifier(_ channel: PickerChannel) -> String {
        switch channel {
        case .hue: return "hue"
        case .saturation: return "saturation"
        case .brightness: return "brightness"
        }
    }

    // MARK: - 贴图窗口

    /// 贴图悬浮胶囊条的无障碍元素清单（窗口坐标）：胶囊条 7 个部件（拖动柄 / − / 当前缩放 /
    /// + / 旋转 / 选字 / 关闭）+ 当前弹层里的部件（缩放弹层：50 / 100 / 200 预设 + 滑条；移动弹层：8 个方向）
    static func pinControlPanelItems(popover: PinControlPopover,
                                     percent: CGFloat,
                                     textSelectionOn: Bool) -> [AccessibilityItem] {
        let percentText = PinZoom.percentText(forPercent: percent)
        var items: [AccessibilityItem] = []

        func add(_ item: PinControlPanelItem, id: String, role: AccessibilityItem.Role,
                 label: String, help: String?, value: String? = nil, action: AccessibilityItem.Action) {
            guard let rect = PinControlPanelLayout.rect(for: item, popover: popover) else { return }
            items.append(AccessibilityItem(id: id, role: role, label: label, help: help,
                                           value: value, frame: rect, action: action))
        }

        add(.grip, id: "pin.control.grip", role: .button,
            label: AccessibilityLabels.pinControlLabel(.grip),
            help: AccessibilityLabels.pinControlHelp(.grip),
            action: .pinPopover(.move))
        add(.zoomOut, id: "pin.control.zoomOut", role: .button,
            label: AccessibilityLabels.pinControlLabel(.zoomOut),
            help: AccessibilityLabels.pinControlHelp(.zoomOut),
            action: .pin(.zoomOut))
        add(.zoomReadout, id: "pin.control.zoomReadout", role: .button,
            label: AccessibilityLabels.pinControlLabel(.zoomReadout),
            help: AccessibilityLabels.pinControlHelp(.zoomReadout),
            value: percentText,
            action: .pinPopover(.zoom))
        add(.zoomIn, id: "pin.control.zoomIn", role: .button,
            label: AccessibilityLabels.pinControlLabel(.zoomIn),
            help: AccessibilityLabels.pinControlHelp(.zoomIn),
            action: .pin(.zoomIn))
        add(.rotateRight, id: "pin.control.rotateRight", role: .button,
            label: AccessibilityLabels.pinControlLabel(.rotateRight),
            help: AccessibilityLabels.pinControlHelp(.rotateRight),
            action: .pin(.rotateRight))
        add(.textSelection, id: "pin.control.toggleTextSelection", role: .button,
            label: AccessibilityLabels.pinControlLabel(.textSelection),
            help: AccessibilityLabels.pinControlHelp(.textSelection),
            value: textSelectionOn ? L10n.t("开", "On") : L10n.t("关", "Off"),
            action: .pin(.toggleTextSelection))
        add(.close, id: "pin.control.close", role: .button,
            label: AccessibilityLabels.pinControlLabel(.close),
            help: AccessibilityLabels.pinControlHelp(.close),
            action: .pin(.close))

        switch popover {
        case .none:
            break
        case .zoom:
            for (index, preset) in PinZoom.presets.enumerated() {
                guard let rect = PinControlPanelLayout.rect(for: .zoomPreset(index), popover: .zoom) else { continue }
                let action: PinAction
                switch index {
                case 0: action = .zoom50
                case 1: action = .zoom100
                default: action = .zoom200
                }
                let isCurrent = PinZoom.matches(percent, preset: preset)
                items.append(AccessibilityItem(id: "pin.control.zoomPreset.\(index)", role: .button,
                                               label: AccessibilityLabels.pinControlLabel(.zoomPreset(index)),
                                               help: AccessibilityLabels.pinControlHelp(.zoomPreset(index)),
                                               value: isCurrent ? L10n.t("当前", "Current") : nil,
                                               frame: rect, action: .pin(action)))
            }
            if let rect = PinControlPanelLayout.rect(for: .zoomSlider, popover: .zoom) {
                items.append(AccessibilityItem(id: "pin.control.zoomSlider", role: .slider,
                                               label: AccessibilityLabels.pinControlLabel(.zoomSlider),
                                               help: AccessibilityLabels.pinControlHelp(.zoomSlider),
                                               value: percentText, frame: rect, action: .pinZoomSlider))
            }
        case .move:
            for direction in PinPadDirection.allCases {
                guard let rect = PinControlPanelLayout.rect(for: .pad(direction), popover: .move) else { continue }
                items.append(AccessibilityItem(id: "pin.control.pad.\(direction.rawValue)", role: .button,
                                               label: AccessibilityLabels.pinControlLabel(.pad(direction)),
                                               help: AccessibilityLabels.pinControlHelp(.pad(direction)),
                                               frame: rect, action: .pinMove(direction)))
            }
        }
        return items
    }


    /// 贴图窗口的自定义操作（VoiceOver 可以在图片上直接选这些操作）
    static func pinActions() -> [PinAction] {
        [.copy, .saveAs, .actualSize, .recognizeText, .openFile, .annotate,
         .toggleShadow, .toggleTextSelection, .close]
    }

    // MARK: - 数值 / 坐标换算

    /// 滑块步进（VoiceOver 增减一档）：整段范围分成 20 档，按 0.5 取整，夹在范围内。
    /// `steps` = 1 加一档，-1 减一档。
    static func steppedSliderValue(current: CGFloat, range: ClosedRange<CGFloat>, steps: Int) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        let step = max(span / 20, 0.5)
        let raw = current + CGFloat(steps) * step
        let rounded = (raw * 2).rounded() / 2
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    /// 色盘通道步进（VoiceOver 增减一档）：一档 5%，夹在 0...1，按 0.01 取整
    static func steppedChannelValue(current: CGFloat, steps: Int) -> CGFloat {
        let raw = min(max(current, 0), 1) + CGFloat(steps) * 0.05
        let rounded = (raw * 100).rounded() / 100
        return min(max(rounded, 0), 1)
    }

    /// 视图坐标 → 屏幕坐标（NSAccessibilityElement 的 `accessibilityFrame` 要屏幕坐标）。
    /// `windowRect` 是已经用 `convert(_:to: nil)` 换成窗口坐标的矩形；
    /// `windowOriginOnScreen` 是窗口坐标系原点在屏幕上的位置（`window.convertToScreen` 得到）。
    static func screenRect(windowRect: CGRect, windowOriginOnScreen: CGPoint) -> CGRect {
        CGRect(x: windowRect.minX + windowOriginOnScreen.x,
               y: windowRect.minY + windowOriginOnScreen.y,
               width: windowRect.width,
               height: windowRect.height)
    }

    /// 视图像素尺寸：视图坐标的尺寸 × backingScale，四舍五入
    static func pixelSize(_ size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        (
            width: max(Int((size.width * scale).rounded()), 0),
            height: max(Int((size.height * scale).rounded()), 0)
        )
    }
}

/// 历史截图 3 列网格的键盘导航（纯逻辑，可单测）。
/// 方向键左右 ±1、上下 ±1 行；Home / End 首尾；PageUp / PageDown 翻 3 行；结果始终夹在 0..<count。
enum HistoryGridNavigation {
    enum Move: Equatable {
        case left
        case right
        case up
        case down
        case pageUp
        case pageDown
        case first
        case last
    }

    static let columns = 3

    static func destination(from index: Int, count: Int, move: Move,
                            columns: Int = HistoryGridNavigation.columns) -> Int? {
        guard count > 0 else { return nil }
        let current = min(max(index, 0), count - 1)
        let cols = max(columns, 1)
        let next: Int
        switch move {
        case .left:
            next = current - 1
        case .right:
            next = current + 1
        case .up:
            let candidate = current - cols
            next = candidate >= 0 ? candidate : current % cols
        case .down:
            let candidate = current + cols
            if candidate < count {
                next = candidate
            } else {
                let sameColumn = (count - 1) - ((count - 1 - (current % cols)) % cols)
                next = sameColumn >= current ? sameColumn : count - 1
            }
        case .pageUp:
            next = current - cols * 3
        case .pageDown:
            next = current + cols * 3
        case .first:
            next = 0
        case .last:
            next = count - 1
        }
        return min(max(next, 0), count - 1)
    }
}
