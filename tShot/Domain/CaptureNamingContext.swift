import Cocoa

/// 截图命名上下文（`{app}` / `{title}` / `{seq}`）的取值。
///
/// - 前台 App 名：`NSRunningApplication.localizedName`（截图触发那一瞬间取，别等遮罩出来再取，
///   那时前台已经是 tShot 自己了）；
/// - 窗口标题：`CGWindowListCopyWindowInfo` 里该 App 最前面的普通窗口的 `kCGWindowName`
///   （读窗口标题走的是已经拿到的「屏幕录制」权限，不需要额外授权；取不到就空串）；
/// - 序号：本次运行内第几张截图（只在内存里计数，重启归零）。
///
/// 挑标题的纯逻辑在 `windowTitle(in:...)`，可单测；取系统状态的薄壳在 `current(frontmostApp:)`。
enum CaptureNamingContext {
    /// 本次运行内的截图序号（从 1 开始）
    private static var sequenceCounter = 0

    /// 取下一个序号（每次截图触发时调用一次）
    static func nextSequence() -> Int {
        sequenceCounter += 1
        return sequenceCounter
    }

    /// 清空序号（测试用）
    static func resetSequence() {
        sequenceCounter = 0
    }

    /// 截图触发瞬间的命名上下文
    static func current(frontmostApp: NSRunningApplication?, sequence: Int? = nil) -> FileNameContext {
        let title = windowTitle(forPID: frontmostApp?.processIdentifier)
        return FileNameContext(
            appName: frontmostApp?.localizedName ?? "",
            windowTitle: title,
            sequence: sequence ?? nextSequence()
        )
    }

    /// 某个进程最前面的普通窗口标题（读不到 → 空串）
    static func windowTitle(forPID pid: pid_t?) -> String {
        guard let pid else { return "" }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return ""
        }
        return windowTitle(in: list, targetPID: pid)
    }

    /// 从 `CGWindowListCopyWindowInfo` 的结果（前 → 后）里挑「该进程最前面的普通窗口」的标题。
    /// 过滤：owner 不匹配 / 非普通层 / 不在屏上 / 全透明 / 没有标题 的条目跳过；全都不满足 → 空串。
    static func windowTitle(in windowList: [[String: Any]], targetPID: pid_t) -> String {
        for info in windowList {
            guard let owner = info[kCGWindowOwnerPID as String] as? Int, pid_t(owner) == targetPID else { continue }
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == WindowCapturePicker.normalLayer else { continue }
            if let onScreen = info[kCGWindowIsOnscreen as String] as? Bool, !onScreen { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            if alpha <= WindowCapturePicker.minimumAlpha { continue }
            guard let rawTitle = info[kCGWindowName as String] as? String else { continue }
            let title = FileNameTemplate.sanitize(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines))
            if !title.isEmpty { return title }
        }
        return ""
    }
}
