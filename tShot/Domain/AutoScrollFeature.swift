import Foundation

/// 长截图「自动滚动」功能开关（试验功能，默认关闭 = 预览面板不显示「自动滚动 / 停止滚动」按钮）。
///
/// 需要「辅助功能」权限，默认不给普通用户暴露；后台开启方式（二选一）：
/// - `defaults write io.github.gabinlin1990.tshot tShot.longCapture.autoScrollEnabled -bool true`
/// - 启动环境变量 `TSHOT_AUTO_SCROLL=1`（调试用，覆盖 defaults）
enum AutoScrollFeature {
    static let defaultsKey = "tShot.longCapture.autoScrollEnabled"
    static let environmentKey = "TSHOT_AUTO_SCROLL"

    /// 是否启用自动滚动按钮。优先级：环境变量 > UserDefaults > 默认 false
    static func isEnabled(defaults: UserDefaults = .standard,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return parseBool(raw)
        }
        return defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    static func parseBool(_ raw: String) -> Bool {
        ["1", "true", "yes", "on", "y"].contains(raw.lowercased())
    }
}
