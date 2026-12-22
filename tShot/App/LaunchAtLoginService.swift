import Foundation
import ServiceManagement

/// 开机自启（登录项）：ServiceManagement 的 `SMAppService.mainApp` 封装。
/// 只有从 .app 包运行时才真正注册；命令行 / 单测环境（不是 .app bundle）一律安全降级：
/// 状态返回 `.unsupported`，`setEnabled` 直接返回 false，不抛异常、不崩。
enum LaunchAtLoginService {
    /// 当前环境是否支持注册登录项
    static var isSupported: Bool {
        LaunchAtLoginStore.isSupported(bundlePath: Bundle.main.bundlePath)
    }

    /// 设置窗口开关要展示的状态
    static var state: LaunchAtLoginStore.State {
        LaunchAtLoginStore.state(supported: isSupported, status: systemStatus)
    }

    private static var systemStatus: LaunchAtLoginStore.SystemStatus {
        guard isSupported else { return .notRegistered }
        return LaunchAtLoginStore.SystemStatus(rawValue: SMAppService.mainApp.status.rawValue) ?? .notRegistered
    }

    /// 打开 / 关闭开机自启；返回是否成功（失败时 UI 保持原状态）
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        guard isSupported else { return false }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            NSLog("tShot 登录项设置失败：\(error.localizedDescription)")
            return false
        }
    }
}
