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
}
