import Foundation

/// 遮罩焦点看门狗的纯逻辑判定（`MaskFocusKeeper` 只负责把系统状态喂进来）。
///
/// 为什么不再无条件抢焦点：遮罩窗口要靠「成为 key window」才能收到本地 Esc
/// （`SelectionView.keyDown` / `ColorPickerOverlayView` / `RecordingControlPanel`），
/// 但失活的原因分两类，处置完全不同：
/// - **别人抢了焦点**（用户切到别的 App / 系统弹窗）：抢回来能让 Esc 立刻恢复工作。
/// - **系统弹窗盖上来**（屏幕录制授权框、通知中心横幅、登录窗、安装器授权……）：
///   这些弹窗自己就是 key window，若遮罩再 `activate(ignoringOtherApps:)` 抢回去，
///   用户会看到弹窗一闪一闪却点不动，整个屏幕像「卡死」——比 Esc 暂时失效严重得多。
///
/// 所以判定分三步：自己已经 active → 不用做事；前台是系统弹窗进程 → **放弃这一轮**（不消耗重试额度，
/// 让看门狗稍后再说）；其余（前台是别的普通 App / 拿不到前台信息 / 前台是自己但没激活）→ 才重激活。
enum MaskFocusPolicy {
    /// 系统弹窗类进程（拿到前台激活时绝不能抢回来）。
    ///
    /// 只列「自己就是对话框、期望用户在上面操作」的明确白名单；不按 `com.apple.` 前缀一刀切
    /// ——Finder / Dock 这类普通系统 UI 不算弹窗，遮罩仍应抢回焦点以便 Esc 生效。
    static let systemDialogBundleIDs: Set<String> = [
        // 权限授权框（屏幕录制 / 辅助功能 / 麦克风的 TCC 弹窗就是这个进程出的）
        "com.apple.UserNotificationCenter",
        // 登录窗 / 关机确认 / 锁屏解锁
        "com.apple.loginwindow",
        // 通知中心与横幅、控制中心展开的面板
        "com.apple.notificationcenterui",
        // 钥控串访问授权框
        "com.apple.SecurityAgent",
        // 软件安装器授权
        "com.apple.Installer-helper",
        "com.apple.PackageKit.InstallationWizard",
        // 系统级崩溃 / 问题报告
        "com.apple.ProblemReporter",
        // 屏幕共享 / 远程管理弹窗
        "com.apple.ScreenSharing",
        // 「未知开发者」门禁确认框
        "com.apple.GatekeeperUI",
        // 系统更新提示
        "com.apple.SoftwareUpdateNotification",
        // 低电量 / 关键电量警告
        "com.apple.PowerChime",
        // 通用「系统弹窗」聚合进程（部分 macOS 版本把 TCC 与安装器提示都放这里）
        "com.apple.systemuiserver"
    ]

    /// 小写形式（bundle id 大小写不敏感比较：`com.apple.systemuiserver` 与 `com.apple.SystemUIServer` 都算）
    private static let loweredSystemDialogBundleIDs: Set<String> =
        Set(systemDialogBundleIDs.map { $0.lowercased() })

    /// 前台进程是否属于「系统弹窗类」（大小写不敏感；nil / 空串 → false）
    static func isSystemDialog(bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return loweredSystemDialogBundleIDs.contains(bundleID.lowercased())
    }

    /// 这一轮该不该把 App 重新激活（抢回遮罩的键盘焦点）。
    /// - Parameters:
    ///   - frontmostBundleID: `NSWorkspace.shared.frontmostApplication?.bundleIdentifier`
    ///     （拿不到时为 nil——例如前台进程已退出）
    ///   - isSelfActive: `NSApp.isActive`（App 自己现在是否已经 active）
    ///   - selfBundleID: 本 App 的 bundle id，用来识别「前台就是自己但没 active」这种情况
    /// - Returns: true = 可以 `activate(ignoringOtherApps:)`；false = 别动
    static func shouldReactivate(frontmostBundleID: String?,
                                 isSelfActive: Bool,
                                 selfBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        // 已经 active：不需要做任何事（看门狗据此清零重试计数）
        guard !isSelfActive else { return false }
        // 前台就是自己但没拿到激活（例如此前被系统收走）：可以再试一次
        if let frontmostBundleID, let selfBundleID, frontmostBundleID == selfBundleID { return true }
        // 拿不到前台信息（前台进程刚退出 / 查不到）：当作被普通 App 抢走，允许重激活
        guard let frontmostBundleID else { return true }
        // 系统弹窗在前台：跳过这一轮，绝不抢
        if isSystemDialog(bundleID: frontmostBundleID) { return false }
        // 其它普通 App 抢了焦点：抢回来，让遮罩的 Esc 重新生效
        return true
    }
}
