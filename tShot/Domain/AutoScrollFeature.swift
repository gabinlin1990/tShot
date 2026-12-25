import Foundation

/// 长截图「自动滚动」功能开关（默认开启 = 预览面板显示「自动滚动 / 停止滚动」按钮）。
///
/// 需要「辅助功能」权限，未授权时点按钮只提示并引导到系统设置（不发事件）。
/// 需要隐藏按钮时（调试 / 出问题回退）二选一：
/// - `defaults write io.github.gabinlin1990.tshot tShot.longCapture.autoScrollEnabled -bool false`
/// - 启动环境变量 `TSHOT_AUTO_SCROLL=0`（覆盖 defaults）
enum AutoScrollFeature {
    static let defaultsKey = "tShot.longCapture.autoScrollEnabled"
    static let environmentKey = "TSHOT_AUTO_SCROLL"

    /// 是否启用自动滚动按钮。优先级：环境变量 > UserDefaults > 默认 true
    static func isEnabled(defaults: UserDefaults = .standard,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return parseBool(raw)
        }
        guard defaults.object(forKey: defaultsKey) != nil else { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    static func parseBool(_ raw: String) -> Bool {
        ["1", "true", "yes", "on", "y"].contains(raw.lowercased())
    }

    // MARK: - 闭环调参用的调试钩子（遥测脚本用，正常使用不设环境变量就完全不生效）

    /// 长截图开始后自动开滚的延迟（秒）：`TSHOT_AUTO_SCROLL_AUTOSTART=1` → 1 秒后自动开始；
    /// 不设 / 非法值 = 不自动开始（用户照旧点面板按钮）。
    static let autostartEnvironmentKey = "TSHOT_AUTO_SCROLL_AUTOSTART"
    /// 自动滚动跑多少秒后自己停：`TSHOT_AUTO_SCROLL_SECONDS=20`；不设 / 非正数 = 一直跑到会话自己停。
    static let autostopEnvironmentKey = "TSHOT_AUTO_SCROLL_SECONDS"

    static func debugAutostartDelay(environment: [String: String] = ProcessInfo.processInfo.environment) -> TimeInterval? {
        guard let raw = environment[autostartEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = TimeInterval(raw), seconds >= 0 else { return nil }
        return seconds
    }

    static func debugAutostopSeconds(environment: [String: String] = ProcessInfo.processInfo.environment) -> TimeInterval? {
        guard let raw = environment[autostopEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = TimeInterval(raw), seconds > 0 else { return nil }
        return seconds
    }
}
