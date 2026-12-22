import Foundation

/// 开机自启（登录项）的**纯逻辑**：是否支持 + 系统状态 → 界面开关状态。
/// 真正调用 ServiceManagement（SMAppService）的代码在 `LaunchAtLoginService`，
/// 这样命令行单测（swift test / scripts/test.sh 编译的可执行文件不是 .app）不需要碰系统 API。
enum LaunchAtLoginStore {
    /// 与 SMAppService.Status 的 rawValue 一一对应（这里只存整数，不直接依赖 ServiceManagement）
    enum SystemStatus: Int, Equatable {
        case notRegistered = 0
        case enabled = 1
        case requiresApproval = 2
        case notFound = 3
    }

    /// 设置窗口开关要展示的状态
    enum State: Equatable {
        /// 非 .app 包运行（命令行 / 测试环境）→ 开关禁用
        case unsupported
        case disabled
        case enabled
        /// 已注册但用户还需要在 系统设置 → 通用 → 登录项 里手动允许
        case requiresApproval

        var isOn: Bool { self == .enabled || self == .requiresApproval }
    }

    /// 只有从 .app 包运行时才能注册登录项
    static func isSupported(bundlePath: String) -> Bool {
        bundlePath.hasSuffix(".app") || bundlePath.contains(".app/")
    }

    static func state(supported: Bool, status: SystemStatus) -> State {
        guard supported else { return .unsupported }
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        }
    }

    /// 设置窗口开关下面的说明文字
    static func hintText(for state: State) -> String {
        switch state {
        case .unsupported:
            return L10n.t("只有从 tShot.app 启动时才能设置登录项。",
                          "Only available when tShot runs from the tShot.app bundle.")
        case .enabled:
            return L10n.t("登录 macOS 后自动启动 tShot（只驻留状态栏/热键，不弹窗口）。",
                          "tShot starts automatically after you log in (menu bar/hotkeys only, no window).")
        case .disabled:
            return L10n.t("登录 macOS 后自动启动 tShot（只驻留状态栏/热键，不弹窗口）。",
                          "tShot starts automatically after you log in (menu bar/hotkeys only, no window).")
        case .requiresApproval:
            return L10n.t("已登记，还需在 系统设置 → 通用 → 登录项 里允许 tShot。",
                          "Registered; please allow tShot in System Settings → General → Login Items.")
        }
    }
}
