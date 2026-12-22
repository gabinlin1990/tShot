import Foundation

/// 屏幕录制权限提示策略（纯逻辑）：系统授权弹窗只在「第一次」问，用户拒绝后不再反复弹。
/// macOS 15 起，用户点过「拒绝」后再调 `CGRequestScreenCaptureAccess()` 会重新弹系统弹窗
/// （老系统只弹一次），所以每次触发截图 / 录屏都盲目请求的话，拒绝后按一次热键弹一次。
/// 规则：
/// - 从没请求过 → 允许弹系统弹窗，并记下「已请求」
/// - 已经请求过、仍未授权（用户拒绝 / 没去设置里开）→ 不再弹系统弹窗，只给自家提示
/// - 已授权 → 清掉标记（以后万一在系统设置里把权限关掉，还能再弹一次系统弹窗）
enum ScreenPermissionPromptPolicy {
    /// 「已经调过系统授权请求」标记（键名带 v1）
    static let requestedKey = "tShot.screenPermission.requested.v1"

    /// 是否该调系统 `CGRequestScreenCaptureAccess()` 弹系统授权弹窗
    static func shouldRequestSystemPrompt(granted: Bool, defaults: UserDefaults = .standard) -> Bool {
        if granted {
            defaults.removeObject(forKey: requestedKey)
            return false
        }
        return !defaults.bool(forKey: requestedKey)
    }

    /// 已经调用过系统授权请求（用户看到了系统弹窗）：记下来
    static func markRequested(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: requestedKey)
    }

    /// 清掉「已请求」标记（授权成功后调用）
    static func clearRequested(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: requestedKey)
    }
}
