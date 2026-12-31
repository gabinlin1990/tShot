import Cocoa

/// 设置窗口的顶级分区（左侧导航）。后续新增配置能力时：
/// 1. 在 `SettingsPage` 加一个 case（标题按中英文返回）；
/// 2. 在 `SettingsWindowController+Pages.swift` 的 `buildPage` 里接一页表单。
/// 侧栏由 `SettingsPage.allCases` 自动生成，不用改布局代码。
/// 侧栏顺序与状态栏菜单分组对齐：按使用频次从功能页排到全局设置（截图 → 录屏 → 标注 → OCR → 快捷键 → 通用）。
/// 默认选中的页不是第一项，而是控件最少、最轻的「通用」页（`selectedPage` 默认 `.general`）：
/// 首次开设置窗不必先建「截图」页那串下拉 / 复选框，首开内存更低；其它页照样点侧栏进去。
enum SettingsPage: String, CaseIterable {
    case capture
    case recording
    case annotate
    case ocr
    case shortcuts
    case general

    var title: String {
        switch self {
        case .capture: return L10n.t("截图", "Capture")
        case .recording: return L10n.t("录屏", "Recording")
        case .annotate: return L10n.t("标注", "Annotation")
        case .ocr: return L10n.t("OCR", "OCR")
        case .shortcuts: return L10n.t("快捷键", "Shortcuts")
        case .general: return L10n.t("通用", "General")
        }
    }
}

/// 设置窗「开机自启」开关的读写接线：默认直接用本进程的 `LaunchAtLoginService`；
/// 设置窗跑在 ui-helper 子进程里时由 `UIHelperServer` 换成经主进程转发的实现
/// （`SMAppService` 交给主进程那一个实例去登记 / 取消）。
struct LaunchAtLoginActions {
    var setEnabled: (Bool) -> Bool
    var state: () -> LaunchAtLoginStore.State
}

/// 「tShot 设置」窗口：左侧分区导航 + 右侧表单，程序员简洁风（无图标 / 无卡片装饰）。
/// 分区按功能拆开，后续新配置只加 Page（或加分区），不会把首页越堆越长。
/// 录屏的输出路径 / 保存行为 / 视频格式在「录屏」页配；帧率 / 清晰度 / 光标等采集参数
/// 不在这里配——每次触发录屏时在选区旁的控制条上现选。
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// 新快捷键生效回调：返回 nil = 已注册成功；返回失败状态 = 全局注册失败（已回滚原配置；
    /// `rollbackFailed` 表示原快捷键也没能重新注册），录制框据此红字提示
    let onCaptureConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onFullScreenConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onWindowConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onRecordingConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onFullScreenRecordingConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onWindowRecordingConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onPinConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onHistoryConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onOCRConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    let onColorPickerConfigChange: (HotKeyConfig) -> HotKeyApplyFailure?
    /// 录制开始/结束通知（AppDelegate 据此 suspend / 恢复全部全局热键）
    let onRecordingStateChange: (Bool) -> Void
    let onResetToolStyles: () -> Void
    /// 窗口关闭后回调（AppDelegate 据此把强引用置 nil，下一次打开重新建一个控制器）
    var onClose: (() -> Void)?
    /// 开机自启开关的读写接线（设置窗跑在 ui-helper 里时由 `UIHelperServer` 注入：经主进程转发
    /// `SMAppService`；nil = 直接读本进程的 `LaunchAtLoginService`）
    var launchAtLoginActions: LaunchAtLoginActions?
#if !TSHOT_STORE
    /// 「检查更新…」按钮（helper 里转发给主进程的 `UpdateSupport` / AppUpdater 更新器；nil = 本进程的更新器）
    var onCheckForUpdates: (() -> Void)?
#endif
    /// 关掉「授权后自动继续」时取消等待中的恢复（helper 里转发给主进程；nil = 本进程的 `PermissionResumeCenter`）
    var onCancelPermissionResume: (() -> Void)?
    /// 调低源图容量上限后立即按预算清理（helper 里转发给主进程做暂存写入；nil = 本进程直接清）
    var onEnforceSourceBudget: (() -> Void)?
    var styleResetButton: NSButton?

    // MARK: - 按需创建的控件
    // 设置窗只建骨架 + 当前页真正用到的控件；其它页的 popup / checkbox / 输入框 / 快捷键录制框
    // 等用户切到那一页时才创建（进程第一次碰到 NSPopUpButton / checkbox 等控件类要付 1.5MB 级的
    // AppKit 缓存，不显示的页不该先付）。属性名保持不变，页面构建与动作里照旧用 `self.xxx`。

    private func stored<T: AnyObject>(_ storage: inout T?, _ make: () -> T) -> T {
        if let existing = storage { return existing }
        let created = make()
        storage = created
        return created
    }

    private var _usageRankingPopup: NSPopUpButton?
    private var _usageRankingWindowPopup: NSPopUpButton?
    private var _ocrLevelPopup: NSPopUpButton?
    private var _languagePopup: NSPopUpButton?
    private var _appearancePopup: NSPopUpButton?
    private var _shelfMaxPopup: NSPopUpButton?
    private var _sourceBudgetPopup: NSPopUpButton?
    private var _statusBarCheckbox: NSButton?
    private var _permissionResumeCheckbox: NSButton?
    private var _confirmActionPopup: NSPopUpButton?
    private var _captureDelayPopup: NSPopUpButton?
    private var _showsCursorCheckbox: NSButton?
    private var _fileNameTemplateField: NSTextField?
    private var _autoSaveCheckbox: NSButton?
    private var _imageFormatPopup: NSPopUpButton?
    private var _imageQualityPopup: NSPopUpButton?
    private var _crossScreenEnabledCheckbox: NSButton?
    private var _crossScreenOutputModePopup: NSPopUpButton?
    private var _crossScreenOrderPopup: NSPopUpButton?
    private var _exportDecorationPopup: NSPopUpButton?
    private var _colorFormatPopup: NSPopUpButton?
    private var _recordingSaveBehaviorPopup: NSPopUpButton?
    private var _videoFormatPopup: NSPopUpButton?
    private var _gifSampleRatePopup: NSPopUpButton?
    private var _recordingMicrophonePopup: NSPopUpButton?
    private var _launchAtLoginCheckbox: NSButton?
    private var _updateReminderCheckbox: NSButton?

    // 标注页：常用项排序 / 趋势统计窗口
    var usageRankingPopup: NSPopUpButton { stored(&_usageRankingPopup) { NSPopUpButton() } }
    var usageRankingWindowPopup: NSPopUpButton { stored(&_usageRankingWindowPopup) { NSPopUpButton() } }
    var usageRankingWindowLabel: NSTextField?
    var ocrLevelPopup: NSPopUpButton { stored(&_ocrLevelPopup) { NSPopUpButton() } }
    var languagePopup: NSPopUpButton { stored(&_languagePopup) { NSPopUpButton() } }
    /// 外观（跟随系统 / 浅色 / 深色）：设置 → 通用 → 外观
    var appearancePopup: NSPopUpButton { stored(&_appearancePopup) { NSPopUpButton() } }
    var shelfMaxPopup: NSPopUpButton { stored(&_shelfMaxPopup) { NSPopUpButton() } }
    var sourceBudgetPopup: NSPopUpButton { stored(&_sourceBudgetPopup) { NSPopUpButton() } }
    var statusBarCheckbox: NSButton { stored(&_statusBarCheckbox) { Self.makeCheckbox() } }
    /// 授权后自动继续（设置 → 通用 → 权限）
    var permissionResumeCheckbox: NSButton { stored(&_permissionResumeCheckbox) { Self.makeCheckbox() } }
    // 截图输出分区
    var confirmActionPopup: NSPopUpButton { stored(&_confirmActionPopup) { NSPopUpButton() } }
    var captureDelayPopup: NSPopUpButton { stored(&_captureDelayPopup) { NSPopUpButton() } }
    var showsCursorCheckbox: NSButton { stored(&_showsCursorCheckbox) { Self.makeCheckbox() } }
    var fileNameTemplateField: NSTextField { stored(&_fileNameTemplateField) { NSTextField() } }
    var autoSaveCheckbox: NSButton { stored(&_autoSaveCheckbox) { Self.makeCheckbox() } }
    var autoSavePathLabel: NSTextField?
    var autoSaveResetButton: NSButton?
    var imageFormatPopup: NSPopUpButton { stored(&_imageFormatPopup) { NSPopUpButton() } }
    var imageQualityPopup: NSPopUpButton { stored(&_imageQualityPopup) { NSPopUpButton() } }
    // 跨屏截图分区
    var crossScreenEnabledCheckbox: NSButton { stored(&_crossScreenEnabledCheckbox) { Self.makeCheckbox() } }
    var crossScreenOutputModePopup: NSPopUpButton { stored(&_crossScreenOutputModePopup) { NSPopUpButton() } }
    var crossScreenOrderPopup: NSPopUpButton { stored(&_crossScreenOrderPopup) { NSPopUpButton() } }
    // 导出装饰分区（截图页）
    var exportDecorationPopup: NSPopUpButton { stored(&_exportDecorationPopup) { NSPopUpButton() } }
    var exportDecorationPreview: ExportDecorationPreviewView?
    /// 取色格式（HEX / RGB / HSL）：选区按 C 复制、放大镜与全局取色都用它
    var colorFormatPopup: NSPopUpButton { stored(&_colorFormatPopup) { NSPopUpButton() } }
    var imageFormatHelpButton: HelpButton?
    // 录屏输出分区
    var recordingSaveBehaviorPopup: NSPopUpButton { stored(&_recordingSaveBehaviorPopup) { NSPopUpButton() } }
    var videoFormatPopup: NSPopUpButton { stored(&_videoFormatPopup) { NSPopUpButton() } }
    var gifSampleRatePopup: NSPopUpButton { stored(&_gifSampleRatePopup) { NSPopUpButton() } }
    // 录屏音频输入设备
    var recordingMicrophonePopup: NSPopUpButton { stored(&_recordingMicrophonePopup) { NSPopUpButton() } }
    /// 下拉条目与设备 ID 的对应（nil = 系统默认；重建页面时填充）
    var recordingMicrophoneEntries: [(id: String?, title: String)] = []
    /// 「麦克风设备」异步枚举状态机：页面先用已知/占位条目立即渲染，后台枚举完回主线程回填
    var microphonePicker = MicrophoneDevicePickerState()
    /// 在途枚举结果到达时下拉菜单正展开：先存这里，菜单收起后再回填（追踪期间不改菜单项）
    var pendingMicrophoneResult: (devices: [MicrophoneDevice], token: Int)?
    /// 麦克风下拉菜单是否正展开（追踪中）
    var isMicrophoneMenuTracking = false
    /// 菜单展开 / 收起通知的观察者（第一次建麦克风分区时安装，关窗时移除）
    var microphoneMenuObservers: [NSObjectProtocol] = []
    var recordingPathLabel: NSTextField?
    var recordingResetButton: NSButton?
    var videoFormatHelpButton: HelpButton?
    var gifSampleRateLabel: NSTextField?
    var gifSampleRateHelpButton: HelpButton?
    // 启动分区
    var launchAtLoginCheckbox: NSButton { stored(&_launchAtLoginCheckbox) { Self.makeCheckbox() } }
    var launchAtLoginHint: NSTextField?
#if !TSHOT_STORE
    // 更新分区：自动检查 / 提醒开关（「不再提醒」后在这里重新打开）
    var updateReminderCheckbox: NSButton { stored(&_updateReminderCheckbox) { Self.makeCheckbox() } }
#endif

    private static func makeCheckbox() -> NSButton {
        NSButton(checkboxWithTitle: "", target: nil, action: nil)
    }

    // 快捷键录制框也按需创建（只在「快捷键」页用到；没进过那页就不必创建 10 个视图）
    var recorderStorage: [HotKeySlot: HotKeyRecorderView] = [:]
    // 快捷键方案：方案下拉（内置 2 套 + 用户方案）+ 行内按钮（重命名 / 删除只对用户方案可用）
    var _schemePopup: NSPopUpButton?
    var schemePopup: NSPopUpButton { stored(&_schemePopup) { NSPopUpButton() } }
    var schemeRenameButton: NSButton?
    var schemeDeleteButton: NSButton?
    /// 各槽位当前配置的取法（懒建录制框时取初始值；冲突检测在录制框还没建时也能问）
    private let configProviders: [HotKeySlot: () -> HotKeyConfig]

    private func recorder(_ slot: HotKeySlot) -> HotKeyRecorderView {
        if let existing = recorderStorage[slot] { return existing }
        let recorder = HotKeyRecorderView(config: configProviders[slot]?() ?? slot.defaultConfig)
        recorder.onRecordingStateChange = { [weak self] recording in
            guard let self else { return }
            if recording {
                // 互斥：全局热键录制开始前，把同样用 local monitor 取键的选区快捷键录制框停掉
                //（反方向由 selectionShortcutRecorderWillBeginRecording 取消全部全局热键录制框）
                self.shortcutRecorders.forEach { $0.cancelRecording() }
            }
            self.onRecordingStateChange(recording)
        }
        recorder.onRecorded = { [weak self] config in
            guard let self else { return nil }
            return self.applyManualHotKeyChange(config, slot: slot)
        }
        // 快捷键冲突检测：录到的新组合若与其它槽位（截图 / 全屏 / 窗口 / 录屏 / 全屏录屏 / 窗口录屏 / 贴图 / 历史截图 / 文字识别 / 取色）撞车 → 拒绝保存、红边提示
        recorder.onValidate = { [weak self] candidate in
            self?.conflictMessage(candidate: candidate, slot: slot)
        }
        recorderStorage[slot] = recorder
        return recorder
    }

    func applyHotKeyChange(_ config: HotKeyConfig, slot: HotKeySlot) -> HotKeyApplyFailure? {
        switch slot {
        case .capture: return onCaptureConfigChange(config)
        case .fullScreen: return onFullScreenConfigChange(config)
        case .window: return onWindowConfigChange(config)
        case .recording: return onRecordingConfigChange(config)
        case .fullScreenRecording: return onFullScreenRecordingConfigChange(config)
        case .windowRecording: return onWindowRecordingConfigChange(config)
        case .pin: return onPinConfigChange(config)
        case .history: return onHistoryConfigChange(config)
        case .ocr: return onOCRConfigChange(config)
        case .colorPicker: return onColorPickerConfigChange(config)
        }
    }

    var captureRecorder: HotKeyRecorderView { recorder(.capture) }
    var fullScreenRecorder: HotKeyRecorderView { recorder(.fullScreen) }
    var windowRecorder: HotKeyRecorderView { recorder(.window) }
    var recordingRecorder: HotKeyRecorderView { recorder(.recording) }
    var fullScreenRecordingRecorder: HotKeyRecorderView { recorder(.fullScreenRecording) }
    var windowRecordingRecorder: HotKeyRecorderView { recorder(.windowRecording) }
    var pinRecorder: HotKeyRecorderView { recorder(.pin) }
    var historyRecorder: HotKeyRecorderView { recorder(.history) }
    var ocrRecorder: HotKeyRecorderView { recorder(.ocr) }
    var colorPickerRecorder: HotKeyRecorderView { recorder(.colorPicker) }
    // 左侧导航 / 右侧表单
    let sidebarTable = NSTableView()
    let sidebarScrollView = NSScrollView()
    let scrollView = NSScrollView()
    let documentView = NSView()
    /// 默认打开「通用」页（控件最少的轻页；「截图」页有 9 个下拉 + 3 个复选框，首开窗多 ~2.8MB）
    var selectedPage: SettingsPage = .general
    /// 正在配侧栏选中项（`reloadData` 会因 allowsEmptySelection=false 自动选中第 0 行并回调
    /// `tableViewSelectionDidChange`，那一下会把 `selectedPage` 从默认的「通用」改成「截图」页；
    /// 配选中项期间忽略这个回调，真正的页由 `buildPage(selectedPage)` / `switchPage(to:)` 负责）
    private var isConfiguringSidebar = false
    // 标注页：选区快捷键录制控件与单条重置按钮（切页 / 重建时清空）
    var shortcutRecorders: [SelectionShortcutRecorderView] = []
    var shortcutResetButtons: [(command: SelectionShortcuts.Command, button: NSButton)] = []
    // OCR 页：识别语言复选框（勾选变化时收集并保存）
    var ocrLanguageCheckboxes: [(language: OCRLanguage, checkbox: NSButton)] = []

    /// 窗口尺寸（内容坐标）：左侧分区栏 + 右侧当前页表单
    static let windowSize = CGSize(width: 640, height: 460)
    static let sidebarWidth: CGFloat = 150

    init(currentCaptureConfig: @escaping () -> HotKeyConfig,
         currentFullScreenConfig: @escaping () -> HotKeyConfig,
         currentWindowConfig: @escaping () -> HotKeyConfig,
         currentRecordingConfig: @escaping () -> HotKeyConfig,
         currentFullScreenRecordingConfig: @escaping () -> HotKeyConfig,
         currentWindowRecordingConfig: @escaping () -> HotKeyConfig,
         currentPinConfig: @escaping () -> HotKeyConfig,
         currentHistoryConfig: @escaping () -> HotKeyConfig,
         currentOCRConfig: @escaping () -> HotKeyConfig,
         currentColorPickerConfig: @escaping () -> HotKeyConfig,
         onRecordingStateChange: @escaping (Bool) -> Void,
         onCaptureConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onFullScreenConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onWindowConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onRecordingConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onFullScreenRecordingConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onWindowRecordingConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onPinConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onHistoryConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onOCRConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onColorPickerConfigChange: @escaping (HotKeyConfig) -> HotKeyApplyFailure?,
         onResetToolStyles: @escaping () -> Void,
         launchAtLoginActions: LaunchAtLoginActions? = nil) {
        // 开机自启的读写接线：必须在建首屏（「通用」页要读登录项状态）之前就位，
        // 否则首屏会退回本进程的 LaunchAtLoginService（helper 里读数不可靠）
        self.launchAtLoginActions = launchAtLoginActions
        // 快捷键录制框不在这里创建（拖到「快捷键」页才建）：只先记下各槽位配置的取法
        self.configProviders = [
            .capture: currentCaptureConfig,
            .fullScreen: currentFullScreenConfig,
            .window: currentWindowConfig,
            .recording: currentRecordingConfig,
            .fullScreenRecording: currentFullScreenRecordingConfig,
            .windowRecording: currentWindowRecordingConfig,
            .pin: currentPinConfig,
            .history: currentHistoryConfig,
            .ocr: currentOCRConfig,
            .colorPicker: currentColorPickerConfig
        ]
        self.onRecordingStateChange = onRecordingStateChange
        self.onCaptureConfigChange = onCaptureConfigChange
        self.onFullScreenConfigChange = onFullScreenConfigChange
        self.onWindowConfigChange = onWindowConfigChange
        self.onRecordingConfigChange = onRecordingConfigChange
        self.onFullScreenRecordingConfigChange = onFullScreenRecordingConfigChange
        self.onWindowRecordingConfigChange = onWindowRecordingConfigChange
        self.onPinConfigChange = onPinConfigChange
        self.onHistoryConfigChange = onHistoryConfigChange
        self.onOCRConfigChange = onOCRConfigChange
        self.onColorPickerConfigChange = onColorPickerConfigChange
        self.onResetToolStyles = onResetToolStyles

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.t("tShot 设置", "tShot Settings")
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        buildContent()
    }

    /// 某槽位当前配置：录制框已建就用它手上的值；还没建（没进过「快捷键」页）才问 config provider
    func currentConfig(for slot: HotKeySlot) -> HotKeyConfig {
        recorderStorage[slot]?.config ?? configProviders[slot]?() ?? slot.defaultConfig
    }

    /// 候选快捷键是否与其它槽位冲突：冲突返回提示文案（nil = 接受）。
    /// 纯判定在 `HotKeyConflict.check`（有单测），这里只做接线。
    private func conflictMessage(candidate: HotKeyConfig, slot: HotKeySlot) -> String? {
        let all: [HotKeySlot: HotKeyConfig] = [
            .capture: currentConfig(for: .capture),
            .fullScreen: currentConfig(for: .fullScreen),
            .window: currentConfig(for: .window),
            .recording: currentConfig(for: .recording),
            .fullScreenRecording: currentConfig(for: .fullScreenRecording),
            .windowRecording: currentConfig(for: .windowRecording),
            .pin: currentConfig(for: .pin),
            .history: currentConfig(for: .history),
            .ocr: currentConfig(for: .ocr),
            .colorPicker: currentConfig(for: .colorPicker)
        ]
        guard let conflicting = HotKeyConflict.check(candidate: candidate, slot: slot, all: all) else {
            return nil
        }
        return HotKeyConflict.message(conflictingSlot: conflicting)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 搭建窗口骨架

    /// 切换语言后重建界面（窗口标题 + 导航 / 当前页文案立刻换成新语言）
    func rebuildForLanguage() {
        window?.title = L10n.t("tShot 设置", "tShot Settings")
        cancelHotKeyRecording()
        buildContent()
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        // 重建前清掉旧控件（语言切换时复用）
        content.subviews.forEach { $0.removeFromSuperview() }
        styleResetButton = nil
        autoSavePathLabel = nil
        autoSaveResetButton = nil
        imageFormatHelpButton = nil
        recordingPathLabel = nil
        recordingResetButton = nil
        videoFormatHelpButton = nil
        gifSampleRateLabel = nil
        gifSampleRateHelpButton = nil
        launchAtLoginHint = nil
        schemeRenameButton = nil
        schemeDeleteButton = nil

        let contentWidth = content.bounds.width
        let contentHeight = content.bounds.height
        let sidebarWidth = Self.sidebarWidth

        // 侧栏浅底色（跟随系统深浅色；不引入图片资源），让左右两栏有轻微层次
        let sidebarBackdrop = SidebarBackdropView(frame: NSRect(x: 0, y: 0, width: sidebarWidth, height: contentHeight))
        sidebarBackdrop.autoresizingMask = [.height]
        content.addSubview(sidebarBackdrop)

        // 左侧分区导航：单列纯文本列表（后续加分区自动多一行，可滚动）
        sidebarScrollView.frame = NSRect(x: 0, y: 0, width: sidebarWidth, height: contentHeight)
        sidebarScrollView.autoresizingMask = [.height]
        sidebarScrollView.hasVerticalScroller = true
        sidebarScrollView.hasHorizontalScroller = false
        sidebarScrollView.autohidesScrollers = true
        sidebarScrollView.drawsBackground = false
        sidebarScrollView.borderType = .noBorder
        sidebarScrollView.scrollerStyle = .overlay
        configureSidebarTable(width: sidebarWidth, height: contentHeight)
        sidebarScrollView.documentView = sidebarTable
        content.addSubview(sidebarScrollView)

        // 侧栏与表单之间的细分隔线
        let divider = NSBox(frame: NSRect(x: sidebarWidth, y: 0, width: 1, height: contentHeight))
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = .separatorColor
        divider.contentViewMargins = .zero
        divider.autoresizingMask = [.height]
        content.addSubview(divider)

        // 右侧：当前分区的表单（内容超出时可滚动）
        scrollView.frame = NSRect(x: sidebarWidth + 1, y: 0,
                                  width: contentWidth - sidebarWidth - 1, height: contentHeight)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        documentView.wantsLayer = true
        scrollView.documentView = documentView
        content.addSubview(scrollView)

        buildPage(selectedPage)
    }

    private func configureSidebarTable(width: CGFloat, height: CGFloat) {
        sidebarTable.removeFromSuperview()
        sidebarTable.tableColumns.forEach { sidebarTable.removeTableColumn($0) }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
        column.width = width
        column.resizingMask = []
        sidebarTable.addTableColumn(column)
        sidebarTable.headerView = nil
        sidebarTable.rowHeight = 32
        sidebarTable.intercellSpacing = NSSize(width: 0, height: 2)
        sidebarTable.backgroundColor = .clear
        sidebarTable.selectionHighlightStyle = .regular
        sidebarTable.allowsEmptySelection = false
        sidebarTable.columnAutoresizingStyle = .noColumnAutoresizing
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        let rows = SettingsPage.allCases.count
        sidebarTable.frame = NSRect(x: 0, y: 0, width: width,
                                    height: max(CGFloat(rows) * 34, height))
        isConfiguringSidebar = true
        sidebarTable.reloadData()
        if let index = SettingsPage.allCases.firstIndex(of: selectedPage) {
            sidebarTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        isConfiguringSidebar = false
    }

    // MARK: - 分区切换

    /// 切到某个分区：离开快捷键页时取消录制状态，避免后台还吞按键
    func switchPage(to page: SettingsPage) {
        guard page != selectedPage else { return }
        if selectedPage == .shortcuts || selectedPage == .annotate {
            cancelHotKeyRecording()
        }
        selectedPage = page
        if let index = SettingsPage.allCases.firstIndex(of: page), sidebarTable.selectedRow != index {
            sidebarTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        buildPage(page)
    }

    /// 只取消已经创建出来的全局快捷键录制框（没进过「快捷键」页时一个都没有，不为此强行懒建）
    private func cancelExistingGlobalRecorderRecording() {
        for recorder in recorderStorage.values { recorder.cancelRecording() }
    }

    func cancelHotKeyRecording() {
        cancelExistingGlobalRecorderRecording()
        shortcutRecorders.forEach { $0.cancelRecording() }
    }

    // MARK: - 侧栏数据源 / 代理

    func numberOfRows(in tableView: NSTableView) -> Int {
        SettingsPage.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("SettingsSidebarCell")
        let cell: SettingsSidebarCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? SettingsSidebarCellView {
            cell = reused
        } else {
            cell = SettingsSidebarCellView(width: Self.sidebarWidth)
            cell.identifier = identifier
        }
        guard SettingsPage.allCases.indices.contains(row) else { return cell }
        cell.label.stringValue = SettingsPage.allCases[row].title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // 配侧栏选中项时 reloadData 的自动选中不是用户点页：别把默认页改掉
        guard !isConfiguringSidebar else { return }
        let row = sidebarTable.selectedRow
        guard SettingsPage.allCases.indices.contains(row) else { return }
        switchPage(to: SettingsPage.allCases[row])
    }

    /// 侧栏选中态改自绘圆角胶囊（默认整行蓝条太重）
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SettingsSidebarRowView()
    }

    // MARK: - 动作

    /// 滚动到当前页最上面（非翻转的文档视图默认停在底部）
    func scrollToTop() {
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let top = max(documentView.bounds.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: top))
        scrollView.reflectScrolledClipView(clip)
    }

    @objc func confirmActionChanged() {
        let index = confirmActionPopup.indexOfSelectedItem
        guard ConfirmAction.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.confirmAction = ConfirmAction.allCases[index]
        OutputPreferencesStore.save(preferences)
    }

    @objc func captureDelayChanged() {
        let index = captureDelayPopup.indexOfSelectedItem
        guard CaptureDelay.allCases.indices.contains(index) else { return }
        CaptureDelay.save(CaptureDelay.allCases[index])
    }

    @objc func autoSaveToggled() {
        var preferences = OutputPreferencesStore.load()
        preferences.autoSaveEnabled = (autoSaveCheckbox.state == .on)
        OutputPreferencesStore.save(preferences)
        refreshAutoSavePathLabel()
    }

    /// 「截图包含鼠标指针」开关（默认关）
    @objc func showsCursorToggled() {
        var preferences = OutputPreferencesStore.load()
        preferences.showsCursorInCapture = (showsCursorCheckbox.state == .on)
        OutputPreferencesStore.save(preferences)
    }

    /// 「跨屏截图」开关（默认关）
    @objc func crossScreenEnabledToggled() {
        var preferences = OutputPreferencesStore.load()
        preferences.crossScreenCaptureEnabled = (crossScreenEnabledCheckbox.state == .on)
        OutputPreferencesStore.save(preferences)
    }

    /// 跨屏输出方式：拼成一张图 / 分别当两次截图
    @objc func crossScreenOutputModeChanged() {
        let index = crossScreenOutputModePopup.indexOfSelectedItem
        guard CrossScreenOutputMode.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.crossScreenOutputMode = CrossScreenOutputMode.allCases[index]
        OutputPreferencesStore.save(preferences)
    }

    /// 跨屏拼接顺序：按屏幕位置 / 按选择顺序
    @objc func crossScreenOrderChanged() {
        let index = crossScreenOrderPopup.indexOfSelectedItem
        guard CrossScreenOrderMode.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.crossScreenOrderMode = CrossScreenOrderMode.allCases[index]
        OutputPreferencesStore.save(preferences)
    }

    /// 导出装饰：无 / 纸感（只影响保存 / 自动保存到文件的图；预览小图跟着换）
    @objc func exportDecorationChanged() {
        let index = exportDecorationPopup.indexOfSelectedItem
        guard ExportDecorationStyle.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.exportDecoration = ExportDecorationStyle.allCases[index]
        OutputPreferencesStore.save(preferences)
        exportDecorationPreview?.style = preferences.exportDecoration
    }

    /// 文件名模板落盘（结束编辑时存；空 / 纯空白 → 回退默认模板）
    func saveFileNameTemplate() {
        var preferences = OutputPreferencesStore.load()
        let normalized = FileNameTemplate.normalized(fileNameTemplateField.stringValue)
        let stored = OutputPreferencesStore.load().fileNameTemplate
        guard normalized != stored else { return }
        preferences.fileNameTemplate = normalized
        OutputPreferencesStore.save(preferences)
    }

    /// 选自动保存目录（NSOpenPanel 选文件夹）
    @objc func chooseAutoSaveDirectory() {
        var preferences = OutputPreferencesStore.load()
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择自动保存目录", "Choose Auto-Save Folder")
        panel.prompt = L10n.t("选择", "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preferences.autoSaveDirectoryPath = url.path
        // 沙盒下重启后仍要能写这个目录：同时存一份 security-scoped bookmark
        preferences.autoSaveDirectoryBookmark = OutputPreferencesStore.makeDirectoryBookmark(for: url)
        OutputPreferencesStore.save(preferences)
        refreshAutoSavePathLabel()
    }

    @objc func resetAutoSaveDirectory() {
        var preferences = OutputPreferencesStore.load()
        preferences.autoSaveDirectoryPath = nil
        preferences.autoSaveDirectoryBookmark = nil
        OutputPreferencesStore.save(preferences)
        refreshAutoSavePathLabel()
    }

    /// 目录标签 + 「恢复默认目录」按钮状态跟着当前设置走
    func refreshAutoSavePathLabel() {
        let preferences = OutputPreferencesStore.load()
        let path = OutputPreferencesStore.displayPath(preferences)
        autoSavePathLabel?.stringValue = L10n.t("保存到：%@", "Saves to: %@", String(describing: (path)))
        (autoSavePathLabel as? PathTextField)?.fullPath = path
        autoSaveResetButton?.isEnabled = !OutputPreferencesStore.isUsingDefaultDirectory(preferences)
    }

    @objc func imageFormatChanged() {
        let index = imageFormatPopup.indexOfSelectedItem
        guard ImageFormat.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.imageFormat = ImageFormat.allCases[index]
        OutputPreferencesStore.save(preferences)
        refreshImageFormatControls()
    }

    @objc func imageQualityChanged() {
        let index = imageQualityPopup.indexOfSelectedItem
        guard ImageQuality.allCases.indices.contains(index) else { return }
        var preferences = OutputPreferencesStore.load()
        preferences.imageQuality = ImageQuality.allCases[index]
        OutputPreferencesStore.save(preferences)
    }

    /// 图片格式 / 质量控件状态 + 格式旁 ? 说明跟着当前设置走
    func refreshImageFormatControls() {
        let preferences = OutputPreferencesStore.load()
        if let index = ImageFormat.allCases.firstIndex(of: preferences.imageFormat) {
            imageFormatPopup.selectItem(at: index)
        }
        if let index = ImageQuality.allCases.firstIndex(of: preferences.imageQuality) {
            imageQualityPopup.selectItem(at: index)
        }
        imageQualityPopup.isEnabled = preferences.imageFormat.supportsQuality
        imageFormatHelpButton?.setHelp(preferences.imageFormat.helpText)
    }

    @objc func recordingSaveBehaviorChanged() {
        let index = recordingSaveBehaviorPopup.indexOfSelectedItem
        guard RecordingSaveBehavior.allCases.indices.contains(index) else { return }
        var preferences = RecordingOutputPreferencesStore.load()
        preferences.saveBehavior = RecordingSaveBehavior.allCases[index]
        RecordingOutputPreferencesStore.save(preferences)
    }

    /// 录屏麦克风输入设备切换：存进录屏选项（其它字段原样保留）
    @objc func recordingMicrophoneChanged() {
        let index = recordingMicrophonePopup.indexOfSelectedItem
        guard recordingMicrophoneEntries.indices.contains(index) else { return }
        let id = recordingMicrophoneEntries[index].id
        // 记到状态机里：加载期间改选也能在设备列表回填时保持住
        microphonePicker.select(id: id)
        var options = RecordingOptionsStore.load()
        options.microphoneDeviceID = id
        RecordingOptionsStore.save(options)
    }

    /// 选录屏默认保存目录（NSOpenPanel 选文件夹）
    @objc func chooseRecordingDirectory() {
        var preferences = RecordingOutputPreferencesStore.load()
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择录屏保存目录", "Choose Recording Folder")
        panel.prompt = L10n.t("选择", "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = RecordingOutputPreferencesStore.resolvedDirectory(preferences)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preferences.directoryPath = url.path
        // 沙盒下重启后仍要能写这个目录：同时存一份 security-scoped bookmark
        preferences.directoryBookmark = OutputPreferencesStore.makeDirectoryBookmark(for: url)
        RecordingOutputPreferencesStore.save(preferences)
        refreshRecordingPathLabel()
    }

    @objc func resetRecordingDirectory() {
        var preferences = RecordingOutputPreferencesStore.load()
        preferences.directoryPath = nil
        preferences.directoryBookmark = nil
        RecordingOutputPreferencesStore.save(preferences)
        refreshRecordingPathLabel()
    }

    func refreshRecordingPathLabel() {
        let preferences = RecordingOutputPreferencesStore.load()
        let path = RecordingOutputPreferencesStore.displayPath(preferences)
        recordingPathLabel?.stringValue = L10n.t("保存到：%@", "Saves to: %@", String(describing: (path)))
        (recordingPathLabel as? PathTextField)?.fullPath = path
        recordingResetButton?.isEnabled = !RecordingOutputPreferencesStore.isUsingDefaultDirectory(preferences)
    }

    @objc func videoFormatChanged() {
        let index = videoFormatPopup.indexOfSelectedItem
        guard VideoFormat.allCases.indices.contains(index) else { return }
        var preferences = RecordingOutputPreferencesStore.load()
        preferences.videoFormat = VideoFormat.allCases[index]
        RecordingOutputPreferencesStore.save(preferences)
        refreshVideoFormatControls()
    }

    /// 视频格式控件 + 格式旁 ? 说明 + 动图采样率行（仅 GIF / HEIC 动图显示，档位按格式给）跟着当前设置走
    func refreshVideoFormatControls() {
        let preferences = RecordingOutputPreferencesStore.load()
        if let index = VideoFormat.allCases.firstIndex(of: preferences.videoFormat) {
            videoFormatPopup.selectItem(at: index)
        }
        videoFormatHelpButton?.setHelp(preferences.videoFormat.helpText)

        let supportsSampling = preferences.videoFormat.supportsSamplingRate
        let options = RecordingGeometry.sampleRateOptions(format: preferences.videoFormat,
                                                          current: preferences.gifSampleRate)
        gifSampleRatePopup.removeAllItems()
        for rate in options {
            gifSampleRatePopup.addItem(withTitle: "\(rate) fps")
        }
        let normalizedRate = RecordingGeometry.normalizedSampleRate(preferences.gifSampleRate, format: preferences.videoFormat)
        if let index = options.firstIndex(of: normalizedRate) {
            gifSampleRatePopup.selectItem(at: index)
        }
        gifSampleRatePopup.isEnabled = supportsSampling
        gifSampleRatePopup.isHidden = !supportsSampling
        gifSampleRateLabel?.isHidden = !supportsSampling

        // 非动图格式：隐藏按钮并清掉说明（tooltip 置 nil，读屏文本置空）
        gifSampleRateHelpButton?.isHidden = !(preferences.videoFormat.samplingRateHelpText != nil)
        gifSampleRateHelpButton?.setHelp(preferences.videoFormat.samplingRateHelpText)
    }

    @objc func gifSampleRateChanged() {
        let index = gifSampleRatePopup.indexOfSelectedItem
        let current = RecordingOutputPreferencesStore.load()
        let options = RecordingGeometry.sampleRateOptions(format: current.videoFormat, current: current.gifSampleRate)
        guard options.indices.contains(index) else { return }
        var preferences = current
        preferences.gifSampleRate = RecordingGeometry.normalizedSampleRate(options[index], format: current.videoFormat)
        RecordingOutputPreferencesStore.save(preferences)
    }

    @objc func launchAtLoginToggled() {
        let desired = (launchAtLoginCheckbox.state == .on)
        let succeeded = launchAtLoginActions?.setEnabled(desired) ?? LaunchAtLoginService.setEnabled(desired)
        if !succeeded {
            NSSound.beep()
        }
        refreshLaunchAtLogin()
    }

    /// 开关状态 / 可用性 / 说明文字按系统登录项现状刷新
    func refreshLaunchAtLogin() {
        let state = launchAtLoginActions?.state() ?? LaunchAtLoginService.state
        launchAtLoginCheckbox.state = state.isOn ? .on : .off
        launchAtLoginCheckbox.isEnabled = state != .unsupported
        launchAtLoginHint?.stringValue = LaunchAtLoginStore.hintText(for: state)
    }

    @objc func statusBarVisibilityChanged() {
        StatusBarVisibility.showsIcon = (statusBarCheckbox.state == .on)
    }

    /// 设置 → 通用 → 权限：「授权后自动继续」开关（关掉时立刻清掉等待中的恢复）
    @objc func permissionResumeToggled() {
        var preferences = PermissionResumePreferencesStore.load()
        preferences.autoContinueAfterGrant = (permissionResumeCheckbox.state == .on)
        PermissionResumePreferencesStore.save(preferences)
        if !preferences.autoContinueAfterGrant {
            if let onCancelPermissionResume {
                onCancelPermissionResume()
            } else {
                PermissionResumeCenter.shared.cancel()
            }
        }
    }

#if !TSHOT_STORE
    /// 设置 → 通用 → 更新：「自动检查并提醒更新」开关（= 「不再提醒」的反面）
    @objc func updateReminderToggled() {
        UpdateSupport.autoRemindersEnabled = (updateReminderCheckbox.state == .on)
    }
#endif

    /// 首次引导里也能切状态栏图标；更新面板里点了「不再提醒」：回到设置窗口时复选框跟着同步
    func windowDidBecomeKey(_ notification: Notification) {
        // 只同步已经建出来的控件（通用页没打开过就不为它耸肩创建；下次建页时按最新值初始化）
        _statusBarCheckbox?.state = StatusBarVisibility.showsIcon ? .on : .off
        if let index = AppearanceMode.allCases.firstIndex(of: AppearanceSetting.mode) {
            _appearancePopup?.selectItem(at: index)
        }
        _permissionResumeCheckbox?.state = PermissionResumePreferencesStore.load().autoContinueAfterGrant ? .on : .off
#if !TSHOT_STORE
        _updateReminderCheckbox?.state = UpdateSupport.autoRemindersEnabled ? .on : .off
#endif
    }

    /// 「1.0.5 (6)」：当前版本号（设置 → 通用 → 更新里显示）
    var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

#if !TSHOT_STORE
    /// 设置 → 通用 → 更新 → 「检查更新…」：与状态栏菜单同一入口（强制检查：已是最新 / 失败都会提示）
    @objc func checkForUpdatesFromSettings() {
        DispatchQueue.main.async { [weak self] in
            if let onCheckForUpdates = self?.onCheckForUpdates {
                onCheckForUpdates()
            } else {
                UpdateSupport.checkForUpdates()
            }
        }
    }
#endif

    @objc func ocrLevelChanged() {
        let index = ocrLevelPopup.indexOfSelectedItem
        guard OCROptionsStore.selectableLevels.indices.contains(index) else { return }
        OCROptionsStore.save(OCROptionsStore.selectableLevels[index])
    }

    /// 勾选 / 取消识别语言：至少保留一种；变化后写回快照
    @objc func ocrLanguageToggled(_ sender: NSButton) {
        guard ocrLanguageCheckboxes.contains(where: { $0.checkbox === sender }) else { return }
        let selected = ocrLanguageCheckboxes
            .filter { $0.checkbox.state == .on }
            .map(\.language.rawValue)
        if selected.isEmpty {
            sender.state = .on
            NSSound.beep()
            return
        }
        OCROptionsStore.saveLanguages(selected)
    }

    @objc func shelfMaxChanged() {
        let index = shelfMaxPopup.indexOfSelectedItem
        let count = ShelfStore.minMaxCount + index
        guard count >= ShelfStore.minMaxCount, count <= ShelfStore.maxMaxCount else { return }
        ShelfStore.saveMaxCount(count)
    }

    @objc func sourceBudgetChanged() {
        let index = sourceBudgetPopup.indexOfSelectedItem
        guard ShelfStore.sourceBudgetOptionsBytes.indices.contains(index) else { return }
        ShelfStore.saveSourceBudgetBytes(ShelfStore.sourceBudgetOptionsBytes[index])
        // 调低上限立即按预算清理最旧源图（成品保留、对应条目降级只读）
        if let onEnforceSourceBudget {
            onEnforceSourceBudget()
        } else {
            _ = ShelfStore().enforceSourceBudget()
        }
    }

    /// 恢复某个槽位到默认值：注册成功（回调返回 nil）才算生效；
    /// 失败（默认键位被别的 App 占用等）则回滚显示为原值并在框上红字提示。
    /// 「默认」= 当前内置方案的原值（用户方案时 = 轻快两键默认），恢复后同样记入方案状态。
    private func resetHotKey(recorder: HotKeyRecorderView, slot: HotKeySlot) {
        recorder.cancelRecording()
        let previous = recorder.config
        let config = HotKeySchemeStore.defaultConfig(for: slot)
        recorder.config = config
        if let failure = applyManualHotKeyChange(config, slot: slot) {
            recorder.config = previous
            recorder.showFailure(failure)
        }
    }

    @objc func resetPinToDefault() {
        resetHotKey(recorder: pinRecorder, slot: .pin)
    }

    @objc func resetCaptureToDefault() {
        resetHotKey(recorder: captureRecorder, slot: .capture)
    }

    @objc func resetFullScreenToDefault() {
        resetHotKey(recorder: fullScreenRecorder, slot: .fullScreen)
    }

    @objc func resetWindowToDefault() {
        resetHotKey(recorder: windowRecorder, slot: .window)
    }

    @objc func resetRecordingToDefault() {
        resetHotKey(recorder: recordingRecorder, slot: .recording)
    }

    @objc func resetFullScreenRecordingToDefault() {
        resetHotKey(recorder: fullScreenRecordingRecorder, slot: .fullScreenRecording)
    }

    @objc func resetWindowRecordingToDefault() {
        resetHotKey(recorder: windowRecordingRecorder, slot: .windowRecording)
    }

    @objc func resetHistoryToDefault() {
        resetHotKey(recorder: historyRecorder, slot: .history)
    }

    @objc func resetOCRToDefault() {
        resetHotKey(recorder: ocrRecorder, slot: .ocr)
    }

    @objc func resetColorPickerToDefault() {
        resetHotKey(recorder: colorPickerRecorder, slot: .colorPicker)
    }

    /// 设置 → 截图 → 取色：切换色值格式（HEX / RGB / HSL），写入版本化快照
    @objc func colorFormatChanged() {
        let index = colorFormatPopup.indexOfSelectedItem
        guard ColorValueFormat.allCases.indices.contains(index) else { return }
        ColorCopyFormatStore.save(ColorValueFormat.allCases[index])
    }

    // MARK: - 选区快捷键重置 + 刷新

    /// 刷新标注页所有选区快捷键控件（录制新键 / 重置 / 恢复全部默认后调用）
    func refreshSelectionShortcutRows() {
        shortcutRecorders.forEach { $0.refreshAccessibility() }
        for entry in shortcutResetButtons {
            entry.button.isEnabled = SelectionShortcuts.binding(for: entry.command)
                != SelectionShortcuts.defaultBindings[entry.command]
        }
    }

    /// 单条恢复默认（若默认键位被别的自定义键占用，那条也会一并恢复默认）
    @objc func resetSelectionShortcut(_ sender: NSButton) {
        guard let entry = shortcutResetButtons.first(where: { $0.button === sender }) else { return }
        shortcutRecorders.forEach { $0.cancelRecording() }
        SelectionShortcuts.resetBinding(for: entry.command)
        refreshSelectionShortcutRows()
    }

    /// 全部选区快捷键恢复默认（清除持久化）：清掉全部自定义绑定不可恢复，先确认（默认取消）
    @objc func resetAllSelectionShortcuts() {
        guard AlertPresentation.runDestructiveConfirmation(DestructiveConfirmations.resetAllSelectionShortcuts()) else {
            return
        }
        shortcutRecorders.forEach { $0.cancelRecording() }
        SelectionShortcuts.resetAll()
        refreshSelectionShortcutRows()
        AccessibilityAnnouncement.post(L10n.t("已恢复默认选区快捷键", "Tool area shortcuts reset to defaults"))
    }

    /// 恢复默认工具样式：清掉持久化并重置当前遮罩（经 AppDelegate 接线）；先确认（默认取消），按钮短暂变「已恢复默认」
    @objc func resetToolStyles() {
        guard AlertPresentation.runDestructiveConfirmation(DestructiveConfirmations.resetToolStyles()) else {
            return
        }
        onResetToolStyles()
        guard let button = styleResetButton else { return }
        DestructiveUI.styleButton(button, destructive: true,
                                  title: L10n.t("已恢复默认", "Restored"),
                                  font: button.font)
        button.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak button] in
            guard let button else { return }
            DestructiveUI.styleButton(button, destructive: true,
                                      title: L10n.t("恢复默认工具样式", "Reset tool styles"),
                                      font: button.font)
            button.isEnabled = true
        }
    }

    // MARK: - 常用项排序偏好

    @objc func usageRankingChanged() {
        let index = usageRankingPopup.indexOfSelectedItem
        guard UsageRankingMode.allCases.indices.contains(index) else { return }
        var preferences = UsageRankingPreferencesStore.load()
        preferences.mode = UsageRankingMode.allCases[index]
        UsageRankingPreferencesStore.save(preferences)
        refreshUsageRankingControls()
    }

    @objc func usageRankingWindowChanged() {
        let index = usageRankingWindowPopup.indexOfSelectedItem
        guard UsageRankingPreferences.trendWindowOptions.indices.contains(index) else { return }
        var preferences = UsageRankingPreferencesStore.load()
        preferences.trendWindowDays = UsageRankingPreferences.trendWindowOptions[index]
        UsageRankingPreferencesStore.save(preferences)
    }

    /// 「趋势统计窗口」只在「近期趋势」模式下可改
    func refreshUsageRankingControls() {
        let isTrend = UsageRankingPreferencesStore.load().mode == .trend
        usageRankingWindowPopup.isEnabled = isTrend
        usageRankingWindowLabel?.textColor = isTrend ? .labelColor : .disabledControlTextColor
    }

    /// 设置 → 通用 → 外观：写入设置（发通知 → ui-helper 应用并回传主进程同步各浮层）
    @objc func appearanceChanged() {
        let index = appearancePopup.indexOfSelectedItem
        guard AppearanceMode.allCases.indices.contains(index) else { return }
        AppearanceSetting.mode = AppearanceMode.allCases[index]
    }

    /// 切换语言：写入设置（发通知刷菜单）→ 重建设置窗口文案
    @objc func languageChanged() {
        let index = languagePopup.indexOfSelectedItem
        guard AppLanguage.allCases.indices.contains(index) else { return }
        L10n.language = AppLanguage.allCases[index]
        rebuildForLanguage()
    }

    func windowWillClose(_ notification: Notification) {
        cancelHotKeyRecording()
        invalidateMicrophoneLoad(removeObservers: true)
        // 先摘掉录制态再放手：AppDelegate 收到回调会把本控制器置 nil（含窗口与全部表单控件的视图树一起释放）
        // 异步回调，避免在 AppKit 正在收尾的调用栈里把 self 释放掉
        let handler = onClose
        onClose = nil
        DispatchQueue.main.async {
            handler?()
        }
    }

    /// 录制中窗口失焦（点了别的 App / 别的窗口等）：取消录制，否则全局热键一直停在 suspend，
    /// 录制框还继续吞掉其它窗口的按键。取消会经录制框的 onRecordingStateChange(false) 恢复热键。
    func windowDidResignKey(_ notification: Notification) {
        cancelHotKeyRecording()
    }
}

extension SettingsWindowController: SelectionShortcutRecorderDelegate {
    func selectionShortcutRecorderWillBeginRecording(_ recorder: SelectionShortcutRecorderView) {
        // 同一时间只允许一个录制框在等按键
        shortcutRecorders.forEach { if $0 !== recorder { $0.cancelRecording() } }
        cancelExistingGlobalRecorderRecording()
    }

    func selectionShortcutRecorderDidCommit(_ recorder: SelectionShortcutRecorderView) {
        refreshSelectionShortcutRows()
    }

    // MARK: - 文件名模板（NSTextFieldDelegate）

    /// 结束编辑（回车 / 点到别处 / 切页）：模板落盘，并回写规范化后的文本（空 = 用默认模板）
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === fileNameTemplateField else { return }
        saveFileNameTemplate()
        field.stringValue = OutputPreferencesStore.load().fileNameTemplate ?? ""
    }
}

/// 侧栏单行：纯文字，选中时按系统强调色反白
private final class SettingsSidebarCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(width: CGFloat) {
        super.init(frame: .zero)
        label.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        label.textColor = .labelColor
        label.frame = NSRect(x: 20, y: 7, width: width - 32, height: 18)
        label.autoresizingMask = [.width]
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            // 选中态由自绘胶囊表示，文字保持 labelColor；选中时加粗一档
            label.textColor = .labelColor
            label.font = NSFont.systemFont(ofSize: 13, weight: backgroundStyle == .emphasized ? .semibold : .regular)
        }
    }
}

/// 侧栏选中行：内缩圆角胶囊（accent 淡底 + 细边），替代默认整行蓝条
private final class SettingsSidebarRowView: NSTableRowView {
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea)
    }

    override func mouseEntered(with event: NSEvent) {
        if !isHovered { isHovered = true; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered { isHovered = false; needsDisplay = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isHovered, !isSelected else { return }
        let rect = bounds.insetBy(dx: 8, dy: 3)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        path.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 8, dy: 3)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.32).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}


/// 设置页的保存目录标签：长路径会被截断，悬停显示完整路径，右键可复制路径
final class PathTextField: NSTextField {
    var fullPath: String = "" {
        didSet {
            toolTip = fullPath.isEmpty ? nil : fullPath
            setAccessibilityLabel(fullPath)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !fullPath.isEmpty else { return super.menu(for: event) }
        let menu = NSMenu()
        let item = NSMenuItem(title: L10n.t("复制路径", "Copy Path"),
                              action: #selector(copyPathToPasteboard), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func copyPathToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(fullPath, forType: .string)
    }
}


/// 设置窗口左侧导航底色：比窗口背景略深/略浅一档（跟随系统深浅色）
private final class SidebarBackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.withAlphaComponent(0.55).setFill()
        bounds.fill()
    }
}

