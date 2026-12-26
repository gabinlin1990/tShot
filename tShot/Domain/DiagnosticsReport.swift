import Foundation

/// 状态栏菜单「拷贝诊断信息」的纯文本拼装（纯逻辑，可单测）。
/// 报问题时贴出来即可：版本、系统、权限、热键、各配置项现状。
enum DiagnosticsReport {
    /// 采集到的现场信息（全部是纯值，方便单测注入）
    struct Input {
        var appVersion: String = "1.0"
        var build: String = "1"
        var macOSVersion: String = ""
        var language: String = ""
        var screenRecordingGranted: Bool = false
        var capture: HotKeyConfig = .defaultValue
        var fullScreen: HotKeyConfig = .fullScreenDefaultValue
        var window: HotKeyConfig = .windowDefaultValue
        var recording: HotKeyConfig = .recordingDefaultValue
        var fullScreenRecording: HotKeyConfig = .fullScreenRecordingDefaultValue
        var windowRecording: HotKeyConfig = .windowRecordingDefaultValue
        var pin: HotKeyConfig = .pinDefaultValue
        var history: HotKeyConfig = .historyDefaultValue
        var ocr: HotKeyConfig = .ocrDefaultValue
        var colorPicker: HotKeyConfig = .colorPickerDefaultValue
        var ocrAccuracy: String = ""
        var colorFormat: String = ""
        var shelfCount: Int = 0
        var shelfMaxCount: Int = ShelfStore.defaultMaxCount
        var pinCount: Int = 0
        var confirmAction: ConfirmAction = .copy
        var autoSaveEnabled: Bool = false
        var autoSaveDirectory: String = ""
        var imageFormat: String = ""
        var imageQuality: String = ""
        var recordingSaveBehavior: String = ""
        var recordingDirectory: String = ""
        var recordingVideoFormat: String = ""
        var launchAtLogin: LaunchAtLoginStore.State = .unsupported
    }

    /// 组装成多行纯文本
    static func text(_ input: Input) -> String {
        var lines: [String] = []
        lines.append("tShot \(input.appVersion) (\(input.build))")
        lines.append("macOS: \(input.macOSVersion)")
        if !input.language.isEmpty {
            lines.append("\(L10n.t("界面语言", "Language")): \(input.language)")
        }
        lines.append("\(L10n.t("屏幕录制权限", "Screen Recording permission")): "
                     + (input.screenRecordingGranted ? L10n.t("已授权", "granted") : L10n.t("未授权", "not granted")))
        lines.append("\(L10n.t("快捷键", "Shortcuts")): "
                     + "\(L10n.t("截图", "Capture")) \(input.capture.displayString)"
                     + " / \(L10n.t("全屏截图", "Full screen")) \(input.fullScreen.displayString)"
                     + " / \(L10n.t("窗口截图", "Window")) \(input.window.displayString)"
                     + " / \(L10n.t("录屏", "Recording")) \(input.recording.displayString)"
                     + " / \(L10n.t("全屏录屏", "Full Screen Recording")) \(input.fullScreenRecording.displayString)"
                     + " / \(L10n.t("窗口录屏", "Window Recording")) \(input.windowRecording.displayString)"
                     + " / \(L10n.t("贴图", "Pin")) \(input.pin.displayString)"
                     + " / \(L10n.t("历史截图", "History")) \(input.history.displayString)"
                     + " / \(L10n.t("文字识别", "OCR")) \(input.ocr.displayString)"
                     + " / \(L10n.t("取色", "Color Picker")) \(input.colorPicker.displayString)")
        lines.append("\(L10n.t("确认动作", "Confirm action")): \(input.confirmAction.shortTitle)")
        let autoSave = input.autoSaveEnabled ? L10n.t("开", "on") : L10n.t("关", "off")
        let directory = redactedPath(input.autoSaveDirectory)
        lines.append("\(L10n.t("自动保存", "Auto-save")): \(autoSave) (\(directory))")
        if !input.imageFormat.isEmpty {
            let quality = input.imageQuality.isEmpty ? "-" : input.imageQuality
            lines.append("\(L10n.t("图片格式", "Image format")): \(input.imageFormat) · \(quality)")
        }
        if !input.recordingSaveBehavior.isEmpty {
            let format = input.recordingVideoFormat.isEmpty ? "-" : input.recordingVideoFormat
            let recordingDirectory = redactedPath(input.recordingDirectory)
            lines.append("\(L10n.t("录屏输出", "Recording output")): \(input.recordingSaveBehavior) · \(format) (\(recordingDirectory))")
        }
        if !input.ocrAccuracy.isEmpty {
            lines.append("\(L10n.t("OCR 精度", "OCR accuracy")): \(input.ocrAccuracy)")
        }
        if !input.colorFormat.isEmpty {
            lines.append("\(L10n.t("取色格式", "Color format")): \(input.colorFormat)")
        }
        lines.append("\(L10n.t("截图暂存", "Shelf")): \(input.shelfCount) / \(input.shelfMaxCount)")
        lines.append("\(L10n.t("贴图数量", "Pinned images")): \(input.pinCount)")
        lines.append("\(L10n.t("开机自启", "Launch at login")): \(launchAtLoginText(input.launchAtLogin))")
        return lines.joined(separator: "\n")
    }

    /// 诊断信息里的路径脱敏：绝不输出用户名 / 具体目录名。
    /// - 空串 → `-`
    /// - 家目录（`~` / `/Users/<name>/...` / `/home/<name>/...`）→ `~/…`
    /// - 其他绝对路径或相对路径 → `…`
    static func redactedPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "-" }
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            return "~/…"
        }
        if trimmed.hasPrefix("/") {
            let components = (trimmed as NSString).pathComponents
            if components.count >= 3, components[1] == "Users" || components[1] == "home" {
                return "~/…"
            }
        }
        return "…"
    }

    static func launchAtLoginText(_ state: LaunchAtLoginStore.State) -> String {
        switch state {
        case .unsupported: return L10n.t("不可用（非 .app 运行）", "unavailable (not running from a .app)")
        case .disabled: return L10n.t("未开启", "off")
        case .enabled: return L10n.t("已开启", "on")
        case .requiresApproval: return L10n.t("待用户在登录项里允许", "needs approval in Login Items")
        }
    }
}
