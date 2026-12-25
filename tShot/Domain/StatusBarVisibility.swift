import Foundation

/// 状态栏主图标（相机）显示开关。
/// **默认隐藏**（没写过设置 = false）：tShot 只在状态栏留一个入口图标显得占地方，
/// 平时用全局快捷键就够；需要的话在 设置… → 状态栏 里打开。
///
/// 注意：录制中出现的**红色停止按钮**是独立的录制状态项（RecordingStatusItemController），
/// 不归这个开关管，也不挂在主状态栏图标上——主图标隐藏时也能照常出现、点击停止。
enum StatusBarVisibility {
    static let defaultsKey = "tShot.statusBar.showIcon"
    static let didChangeNotification = Notification.Name("tShot.statusBarVisibilityDidChange")

    /// 是否显示状态栏主图标（默认 false = 不显示）
    static var showsIcon: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set {
            let old = showsIcon
            UserDefaults.standard.set(newValue, forKey: defaultsKey)
            if old != newValue {
                NotificationCenter.default.post(name: didChangeNotification, object: nil)
            }
        }
    }

    /// 开关文案：设置 → 通用 → 状态栏 与首次引导共用（唯一出处）
    static func checkboxTitle() -> String {
        L10n.t("在状态栏显示 tShot 图标", "Show tShot icon in the menu bar")
    }
}
