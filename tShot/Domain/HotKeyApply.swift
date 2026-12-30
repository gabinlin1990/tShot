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

/// 一次改键 / 方案切换失败回给设置页的状态（nil = 成功）：
/// - `rollbackFailed == false`：新键没注册上、原快捷键已恢复，设置页可按方案冲突情况生成常规文案；
/// - `rollbackFailed == true`：原快捷键也没能重新注册（回滚注册失败），必须把主进程给的真实提示原样展示，
///   不能谎称「已恢复原快捷键」。
struct HotKeyApplyFailure: Equatable {
    /// 给用户看的失败文案
    let message: String
    /// 回滚注册旧快捷键也失败了（该槽位当前没有任何全局热键生效）
    let rollbackFailed: Bool
}

/// 应用新快捷键（换键 / 恢复默认）的纯逻辑，注册动作由调用方注入，便于单测：
/// - 成功：采纳新配置；
/// - 失败（被别的 App 占用等）：回滚到旧配置并重新注册旧快捷键，不能静默当成成功落盘；
/// - 回滚注册的结果也要检查（`rollbackResult` / `rollbackFailed`），失败时不能静默。
enum HotKeyApply {
    struct Outcome: Equatable {
        /// 最终生效的配置（失败时 = 原配置）
        let config: HotKeyConfig
        /// 这次尝试注册的结果
        let result: HotKeyRegistrationResult
        /// 是否回滚（失败后把旧配置重新注册了一次）
        let rolledBack: Bool
        /// 回滚时重新注册旧配置的结果（没有回滚 → nil）
        let rollbackResult: HotKeyRegistrationResult?

        /// 只有注册成功才允许落盘
        var shouldPersist: Bool { result.isRegistered }

        /// 回滚注册旧快捷键也失败了：该槽位目前没有任何热键生效，界面 / 日志必须明示
        var rollbackFailed: Bool {
            rolledBack && !(rollbackResult?.isRegistered ?? true)
        }
    }

    static func apply(candidate: HotKeyConfig,
                      current: HotKeyConfig,
                      register: (HotKeyConfig) -> HotKeyRegistrationResult) -> Outcome {
        guard candidate.isValid else {
            return Outcome(config: current, result: .invalidConfig, rolledBack: false, rollbackResult: nil)
        }
        let result = register(candidate)
        if result.isRegistered {
            return Outcome(config: candidate, result: .registered, rolledBack: false, rollbackResult: nil)
        }
        // 注册失败：把旧快捷键装回去，当前生效配置保持原值；回滚结果一并带回（不再 `_ =` 丢掉）
        if candidate != current {
            let rollback = register(current)
            return Outcome(config: current, result: result, rolledBack: true, rollbackResult: rollback)
        }
        return Outcome(config: current, result: result, rolledBack: false, rollbackResult: nil)
    }

    /// 注册失败时给用户看的一句话（中英走 L10n，其它语言走 L10nCatalog）。
    /// `rollbackFailed == true` 时明确提示「原快捷键也未能重新注册」，不能再说「已恢复原快捷键」。
    /// 这里只知道「Carbon 注册被拒」这一层原因；设置页会按整套绑定再归一次类（同方案撞键 / 系统保留 /
    /// 其他 App 占用，见 `HotKeyConflict.changeFailureMessage` / `schemeSwitchFailureMessage`）。
    static func failureMessage(for config: HotKeyConfig, rollbackFailed: Bool = false) -> String {
        if rollbackFailed {
            return L10n.t("快捷键 %@ 注册失败（%@），原快捷键也未能重新注册，请重启 tShot 或重设该快捷键。",
                          "Couldn't register %@ (%@), and the previous shortcut couldn't be restored either. Restart tShot or set it again.",
                          config.displayString, L10n.t("可能被其他 App 占用", "May be used by another app"))
        }
        return L10n.t("快捷键 %@ 注册失败（%@），已恢复原快捷键，请换一个组合。",
               "Couldn't register %@ (%@). Previous shortcut restored; try another combination.",
               config.displayString, L10n.t("可能被其他 App 占用", "May be used by another app"))
    }
}

/// 主进程全局热键的「录制暂停」状态机（纯逻辑，可单测）：
/// - 设置窗开始录新快捷键 → helper 发 `setHotKeysSuspended(true)` → 暂停全部热键；
/// - 录完 → helper 发 `false` → 恢复；
/// - **helper 在暂停期间退出（崩溃 / 被杀）** → `helperDidExit()` 把状态复位并返回 `.resumeAll`，
///   主进程据此自动恢复全部热键（否则下次开窗不会再补发 `false`，热键永久停用）；
/// - helper 正常退出（没在录）→ `.none`，不动热键（正常退出路径不变）。
struct HotKeySuspensionState: Equatable {
    enum Change: Equatable {
        /// 状态没变，不需要动热键（避免重复注册 / 自撞）
        case none
        /// 暂停全部全局热键
        case suspendAll
        /// 重新注册全部全局热键
        case resumeAll
    }

    private(set) var isSuspended = false

    /// helper 请求暂停 / 恢复；只有状态真正变化才返回动作
    mutating func setSuspended(_ suspended: Bool) -> Change {
        guard suspended != isSuspended else { return .none }
        isSuspended = suspended
        return suspended ? .suspendAll : .resumeAll
    }

    /// helper 退出：正在暂停（录制中崩溃 / 被杀）→ 自动恢复；否则什么都不做
    mutating func helperDidExit() -> Change {
        guard isSuspended else { return .none }
        isSuspended = false
        return .resumeAll
    }
}
