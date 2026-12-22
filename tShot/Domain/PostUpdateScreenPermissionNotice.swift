import Foundation

/// 更新后首次启动的「重新授权屏幕录制」提示（纯逻辑）。
///
/// 不是权限判断逻辑的问题：开源版是 ad-hoc 签名，每次构建 cdhash 都会变。
/// 更新到新版本后，TCC 里存的旧授权要求（旧构建的代码要求）对新二进制不匹配
/// （系统日志：`Failed to match existing code requirement for subject io.github.gabinlin1990.tshot
/// and service kTCCServiceScreenCapture`），所以系统会再次要授权。
/// 系统设置里的开关可能还亮着，但实际不生效 —— 需要把开关关掉再打开一次。
///
/// 规则：
/// - 更新装好、重启前调用 `markPending()` 记下「这次是更新后启动」
/// - 新版本启动时 `shouldShow(granted:)` 判断要不要弹一次说明；调用即消费掉标记
enum PostUpdateScreenPermissionNotice {
    /// 「刚更新完、还没提示过」标记
    static let pendingKey = "tShot.update.pendingScreenPermissionNotice.v1"

    /// 更新安装成功、即将重启前调用
    static func markPending(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: pendingKey)
    }

    /// 新版本启动时调用：要不要弹「更新后需要重新授权屏幕录制」的说明。
    /// 已授权就不需要（可能用户已经重新开过），但标记同样清掉。
    static func shouldShow(granted: Bool, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: pendingKey) else { return false }
        defaults.removeObject(forKey: pendingKey)
        return !granted
    }
}
