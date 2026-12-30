import Foundation

/// 一次全局热键注册的结果
enum HotKeyRegistrationResult: Equatable {
    /// 注册成功
    case registered
    /// 配置本身不合规（不含 ⌘ / ⌥ / ⌃ 之一或不支持的键）
    case invalidConfig
    /// 系统拒绝注册（`RegisterEventHotKey` 返回的 OSStatus，常见是已被别的 App 占用）
    case failed(Int32)

    var isRegistered: Bool { self == .registered }
}

/// 应用新快捷键（换键 / 恢复默认）的纯逻辑，注册动作由调用方注入，便于单测：
/// - 成功：采纳新配置；
/// - 失败（被别的 App 占用等）：回滚到旧配置并重新注册旧快捷键，不能静默当成成功落盘。
enum HotKeyApply {
    struct Outcome: Equatable {
        /// 最终生效的配置（失败时 = 原配置）
        let config: HotKeyConfig
        /// 这次尝试注册的结果
        let result: HotKeyRegistrationResult
        /// 是否回滚（失败后把旧配置重新注册了一次）
        let rolledBack: Bool

        /// 只有注册成功才允许落盘
        var shouldPersist: Bool { result.isRegistered }
    }

    static func apply(candidate: HotKeyConfig,
                      current: HotKeyConfig,
                      register: (HotKeyConfig) -> HotKeyRegistrationResult) -> Outcome {
        guard candidate.isValid else {
            return Outcome(config: current, result: .invalidConfig, rolledBack: false)
        }
        let result = register(candidate)
        if result.isRegistered {
            return Outcome(config: candidate, result: .registered, rolledBack: false)
        }
        // 注册失败：把旧快捷键装回去，当前生效配置保持原值
        if candidate != current {
            _ = register(current)
            return Outcome(config: current, result: result, rolledBack: true)
        }
        return Outcome(config: current, result: result, rolledBack: false)
    }

    /// 注册失败时给用户看的一句话（中英走 L10n，其它语言走 L10nCatalog）。
    /// 这里只知道「Carbon 注册被拒」这一层原因；设置页会按整套绑定再归一次类（同方案撞键 / 系统保留 /
    /// 其他 App 占用，见 `HotKeyConflict.changeFailureMessage` / `schemeSwitchFailureMessage`）。
    static func failureMessage(for config: HotKeyConfig) -> String {
        L10n.t("快捷键 %@ 注册失败（%@），已恢复原快捷键，请换一个组合。",
               "Couldn't register %@ (%@). Previous shortcut restored; try another combination.",
               config.displayString, L10n.t("可能被其他 App 占用", "May be used by another app"))
    }
}
