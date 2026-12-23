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
        L10n.t("八个全局快捷键，任何界面按下都能用（可在 设置… 里改）：",
               "Eight global shortcuts that work anywhere (change them in Settings…):")
    }

    /// 八个热键行（截图 / 全屏截图 / 窗口截图 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色）
    static func hotkeyRows(capture: HotKeyConfig,
                           fullScreen: HotKeyConfig = .fullScreenDefaultValue,
                           window: HotKeyConfig = .windowDefaultValue,
                           recording: HotKeyConfig,
                           pin: HotKeyConfig,
                           history: HotKeyConfig = .historyDefaultValue,
                           ocr: HotKeyConfig = .ocrDefaultValue,
                           colorPicker: HotKeyConfig = .colorPickerDefaultValue) -> [Row] {
        [
            Row(title: L10n.t("截图", "Capture"), value: capture.displayString),
            Row(title: L10n.t("全屏截图", "Full screen"), value: fullScreen.displayString),
            Row(title: L10n.t("窗口截图", "Window"), value: window.displayString),
            Row(title: L10n.t("录屏", "Record screen"), value: recording.displayString),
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
            : L10n.t("屏幕录制权限：未授权（截图前需要先授权）", "Screen Recording permission: not granted (needed before capturing)")
    }

    /// 底部说明
    static func footer() -> String {
        L10n.t("设置里还能改确认动作、自动保存目录、OCR 精度与暂存张数；长截图自动滚动需在系统设置授权「辅助功能」。",
               "Settings also covers the confirm action, auto-save folder and OCR accuracy; long-capture auto-scroll needs Accessibility permission.")
    }
}
