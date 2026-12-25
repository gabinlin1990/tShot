import Foundation

/// 首次启动引导：UserDefaults 标记 + 引导窗文案（纯逻辑，可单测）。
/// 没标记 = 首次启动 → 启动时弹一次引导窗；点「知道了」写标记，之后不再弹
/// （状态栏菜单「显示引导」可随时再打开）。
enum FirstLaunchGuide {
    /// 看过引导的标记（键名带 v1，以后想重新引导可以换键）
    static let seenKey = "tShot.firstLaunchGuide.seen.v1"

    /// 引导窗里的一行：左边名字 + 右边值（快捷键 / 权限状态）
    struct Row: Equatable {
        let title: String
        let value: String
    }

    /// 还没看过引导（首次启动）
    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: seenKey)
    }

    /// 记下「已经看过」
    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey)
    }

    /// 清掉标记（重新走一遍首次引导；目前只给单测 / 排查用）
    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: seenKey)
    }

    /// 引导窗标题 / 副标题
    static func title() -> String { L10n.t("欢迎使用 tShot", "Welcome to tShot") }
    static func subtitle() -> String {
        L10n.t("十个全局快捷键，任何界面按下都能用（可在 设置… 里改）：",
               "Ten global shortcuts that work anywhere (change them in Settings…):")
    }

    /// 引导窗列出的全局热键行数（与 `hotkeyRows` 行数一致，窗口高度也按它算）
    static let hotkeyRowCount = 10

    /// 十个热键行（截图 / 全屏截图 / 窗口截图 / 录屏 / 全屏录屏 / 窗口录屏 / 贴图 / 历史截图 / 文字识别 / 取色）
    static func hotkeyRows(capture: HotKeyConfig,
                           fullScreen: HotKeyConfig = .fullScreenDefaultValue,
                           window: HotKeyConfig = .windowDefaultValue,
                           recording: HotKeyConfig,
                           fullScreenRecording: HotKeyConfig = .fullScreenRecordingDefaultValue,
                           windowRecording: HotKeyConfig = .windowRecordingDefaultValue,
                           pin: HotKeyConfig,
                           history: HotKeyConfig = .historyDefaultValue,
                           ocr: HotKeyConfig = .ocrDefaultValue,
                           colorPicker: HotKeyConfig = .colorPickerDefaultValue) -> [Row] {
        [
            Row(title: L10n.t("截图", "Capture"), value: capture.displayString),
            Row(title: L10n.t("全屏截图", "Full screen"), value: fullScreen.displayString),
            Row(title: L10n.t("窗口截图", "Window"), value: window.displayString),
            Row(title: L10n.t("录屏", "Record screen"), value: recording.displayString),
            Row(title: L10n.t("全屏录屏", "Full screen recording"), value: fullScreenRecording.displayString),
            Row(title: L10n.t("窗口录屏", "Window recording"), value: windowRecording.displayString),
            Row(title: L10n.t("贴图", "Pin latest"), value: pin.displayString),
            Row(title: L10n.t("历史截图", "History"), value: history.displayString),
            Row(title: L10n.t("文字识别", "OCR"), value: ocr.displayString),
            Row(title: L10n.t("取色", "Color picker"), value: colorPicker.displayString)
        ]
    }

    /// 屏幕录制权限状态行
    static func permissionText(granted: Bool) -> String {
        granted
            ? L10n.t("屏幕录制权限：已授权", "Screen Recording permission: granted")
            : L10n.t("屏幕录制权限：未授权（截图前需要先授权）", "Screen Recording permission: not granted (needed to capture)")
    }

    /// 屏幕录制权限怎么给（引导窗明确写出步骤）
    static func screenRecordingHowTo() -> String {
        L10n.t("授权方法：系统设置 → 隐私与安全性 → 屏幕录制 → 勾选 tShot（列表里没有就点 ＋ 添加），授权后重新打开 tShot。",
               "To grant: System Settings → Privacy & Security → Screen Recording → enable tShot (click + to add it if missing), then reopen tShot.")
    }

    /// 菜单栏图标可显示（默认隐藏）以及开关在哪
    static func menuBarIconHint() -> String {
        L10n.t("默认隐藏；可在 设置 → 通用 → 状态栏 打开，或直接勾选右边。",
               "Off by default; enable in Settings → General → Menu Bar.")
    }

    /// 设置在哪（菜单栏图标 / 再次打开 App 两个入口）
    static func settingsHint() -> String {
        L10n.t("点菜单栏图标 →「设置…」（⌘,）；图标隐藏时双击 tShot.app 也能打开。",
               "Menu bar icon → “Settings…” (⌘,); when hidden, open tShot.app again.")
    }

    /// 其他按需权限怎么给（辅助功能 / 麦克风）
    static func otherPermissionsHint() -> String {
        L10n.t("长截图自动滚动需「辅助功能」（系统设置 → 隐私与安全性 → 辅助功能）；录屏旁白首次开启「麦克风」时按系统提示允许。",
               "Auto-scroll: System Settings → Privacy & Security → Accessibility. Microphone: allow when asked.")
    }

    /// 底部说明
    static func footer() -> String {
        L10n.t("其余选项（确认动作、保存目录、OCR 精度、截图暂存张数）都在设置里改。",
               "Other options (confirm action, folders, OCR accuracy) are in Settings.")
    }
}
