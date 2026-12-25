import Foundation

/// 长截图「流式抓帧」开关（隐藏调试开关，**默认开启**）。
///
/// 长截图会话期间用一条 `SCStream` 连续抓选区帧（回调只把 PTS + 像素缓冲塞进有界环），
/// 配准侧在 workQueue 上按位移挑帧（目标仍是每帧位移约占帧高 1/4），拼不上时用环里的中间帧补拼；
/// 流起不来 / 中途被系统停掉会自动回退到原来的 `ScreenRegionCapturer` 轮询抓帧（画布与会话状态不丢）。
///
/// 只用于调试 A/B 对比「拼不上率」，不给普通用户暴露设置项，后台关闭方式（二选一）：
/// - `defaults write io.github.gabinlin1990.tshot tShot.longCapture.streamCapture -bool false`
/// - 启动环境变量 `TSHOT_LONG_CAPTURE_STREAM=0`（调试用，覆盖 defaults）
enum LongCaptureStreamFeature {
    static let defaultsKey = "tShot.longCapture.streamCapture"
    static let environmentKey = "TSHOT_LONG_CAPTURE_STREAM"
    /// 没有显式配置时的默认值：走流式抓帧
    static let defaultEnabled = true

    /// 是否启用流式抓帧。优先级：环境变量 > UserDefaults > 默认 true
    static func isEnabled(defaults: UserDefaults = .standard,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return parseBool(raw)
        }
        // 默认是 true，不能直接 defaults.bool(forKey:)（键缺失时它也返回 false）
        if let stored = defaults.object(forKey: defaultsKey) as? Bool { return stored }
        return defaultEnabled
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    /// 只认常见的「开」写法；其余（`0` / `false` / `off` / `no` …）都算关
    static func parseBool(_ raw: String) -> Bool {
        ["1", "true", "yes", "on", "y"].contains(raw.lowercased())
    }
}
