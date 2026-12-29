import Cocoa

/// 外观运行期同步（有 NSApp 的进程用：主进程 / ui-helper / pin-helper / record-helper）。
///
/// - `start()`：把持久化的外观模式应用到 NSApp（强制浅 / 深时设 `NSApp.appearance`，跟随系统设 nil），
///   并安装系统变化监听：
///   - 系统深浅色切换：distributed 通知 `AppleInterfaceThemeChangedNotification` + `NSApp.effectiveAppearance` KVO；
///   - 辅助功能显示选项变化：`NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`；
/// - `applyStored()`：设置模式变化后重新应用 `NSApp.appearance`（跨进程由主进程命令 / UIHelper 事件触发）；
/// - `redraw()`：只重画面板（系统切换时 NSApp 自己已经换了 effectiveAppearance，不要反向覆盖）。
enum AppearanceSync {
    /// 系统深浅色切换（系统级 distributed 通知名）
    static let systemThemeDidChangeNotification = Notification.Name("AppleInterfaceThemeChangedNotification")

    private static var distributedTokens: [NSObjectProtocol] = []
    private static var workspaceTokens: [NSObjectProtocol] = []
    private static var appearanceObservation: NSKeyValueObservation?
    private static var started = false

    /// 进程启动时调用一次：应用持久化外观 + 安装系统变化监听
    static func start() {
        applyStored()
        guard !started else { return }
        started = true
        let distributed = DistributedNotificationCenter.default()
        let themeToken = distributed.addObserver(forName: systemThemeDidChangeNotification,
                                                 object: nil, queue: .main) { _ in
            redraw()
        }
        distributedTokens.append(themeToken)
        if let app = NSApp {
            appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { _, _ in
                DispatchQueue.main.async {
                    redraw()
                }
            }
        }
        let workspaceToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            redraw()
        }
        workspaceTokens.append(workspaceToken)
    }

    /// 按持久化的外观模式设置 `NSApp.appearance`（强制浅 / 深 = 指定 NSAppearance；跟随系统 = nil）
    static func applyStored() {
        NSApp?.appearance = AppearanceSetting.mode.forcedAppearance
    }

    /// 设置变化后（本进程收到命令 / 通知）：重新应用 NSApp 外观并通知所有浮层重画
    static func applyAndRedraw() {
        applyStored()
        PanelStyle.refreshAppearance()
    }

    /// 系统外观变化后：只重画（NSApp.effectiveAppearance 已经跟着系统变了；不要反向改 NSApp.appearance）
    static func redraw() {
        PanelStyle.refreshAppearance()
    }
}
