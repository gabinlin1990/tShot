import Foundation

/// 两段式 OCR（先快速档、再精确档）在主进程侧的状态机（纯逻辑，不碰 AppKit / Vision，可单测）。
///
/// 一次两段式识别 = 一个 `OCRStagedFlow` 实例。调用方把 helper 的阶段结果喂进 `fastArrived` /
/// `accurateArrived` / `accurateFailed`，按返回的 `Action` 执行副作用（弹面板、送精确结果、杀 helper…）；
/// 用户取消 / 关窗 / 新一轮识别顶掉时调用 `userCancelled()` / `closePanel()`。
///
/// 关键不变式：
/// - `fast` 先到 → 立刻弹面板（带「正在精确识别…」），HUD 收起；快速档没认出内容则不弹，等精确档
/// - `accurate` 后到 → 会话还在就把结果交给面板（面板再按草稿策略决定替换还是先压着）
/// - **取消 / 关窗之后进入终态：所有后到的阶段结果（含与取消并发的精确结果）一律丢弃（返回空动作）**
/// - 取消时告诉调用方 `cancelHelper`（终止 helper 尽快退出），关窗时再加上 `discardRetryState`
struct OCRStagedFlow: Equatable {
    enum Phase: Equatable {
        /// 第一段未出结果（或快速档没认出内容，仍在等精确档）
        case waitingFast
        /// 快速结果已上屏，精确档还在 helper 里算
        case showingFast
        /// 快速结果留屏、精确档已结束（失败 / 没文字 / 被取消），「精确识别」可重试
        case fastOnly
        /// 终态：精确结果已交付（或两段都没出结果 / 面板已关）
        case finished
    }

    enum Action: Equatable {
        /// 收起进度提示（HUD）
        case hideHUD
        /// 弹结果面板：快速结果 + 「正在精确识别…」+ 取消按钮（精确结果稍后经 `upgradeToAccurate` 送来）
        case presentFast(OCRResult)
        /// 精确结果送到已打开的面板（面板自己按草稿策略决定直接替换还是先压着）
        case upgradeToAccurate(OCRResult)
        /// 面板保留快速结果并提示（精确档失败 / 没识别到文字），「精确识别」可重试
        case keepFastWithNotice(String)
        /// 第一段没出可展示的结果：精确结果直接作为最终结果弹面板
        case presentAccurate(OCRResult)
        /// 两段都没出结果：把错误文案交给上层
        case presentFinalError(String)
        /// 终止 helper（取消 / 关窗 / 被新一轮顶掉）
        case cancelHelper
        /// 不再需要保留选区图 / 重试状态
        case discardRetryState
    }

    private(set) var phase: Phase = .waitingFast
    /// 精确阶段已被用户取消（之后到的精确结果一律丢弃）
    private(set) var accurateAborted = false
    /// 面板已关闭 / 流程被顶掉（之后到的任何阶段结果一律丢弃）
    private(set) var closed = false

    /// 是否还在等精确档结果（`waitingFast` / `showingFast` 且没被取消 / 关掉）
    var isAwaitingAccurate: Bool {
        !closed && !accurateAborted && (phase == .waitingFast || phase == .showingFast)
    }

    /// 快速档结果到达
    mutating func fastArrived(_ result: OCRResult) -> [Action] {
        guard !closed, !accurateAborted, phase == .waitingFast else { return [] }
        // 快速档没认出任何内容：先不弹面板，继续等精确档（精确档成功了直接当最终结果弹）
        guard !result.displayText.isEmpty else { return [] }
        phase = .showingFast
        return [.hideHUD, .presentFast(result)]
    }

    /// 快速档失败：不单独提示，继续等精确档（精确档成功会直接作为最终结果弹出）
    mutating func fastFailed() -> [Action] {
        []
    }

    /// 精确档结果到达
    mutating func accurateArrived(_ result: OCRResult) -> [Action] {
        guard !closed, !accurateAborted else { return [] }
        switch phase {
        case .showingFast:
            guard !result.displayText.isEmpty else {
                phase = .fastOnly
                return [.keepFastWithNotice(L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                   "Accurate OCR found no text; keeping the fast result"))]
            }
            phase = .finished
            return [.upgradeToAccurate(result)]
        case .waitingFast:
            guard !result.displayText.isEmpty else {
                phase = .finished
                return [.hideHUD, .presentFinalError(L10n.t("没有识别到文字", "No text recognized"))]
            }
            phase = .finished
            return [.hideHUD, .presentAccurate(result)]
        case .fastOnly, .finished:
            return []
        }
    }

    /// 精确档失败（helper 报错 / 超时 / 崩溃 / 提前退出）：`reason` 是给用户看的原因（不带「精确识别失败：」前缀）
    mutating func accurateFailed(_ reason: String) -> [Action] {
        guard !closed, !accurateAborted else { return [] }
        switch phase {
        case .showingFast:
            phase = .fastOnly
            return [.keepFastWithNotice(L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", reason))]
        case .waitingFast:
            phase = .finished
            return [.hideHUD, .presentFinalError(reason)]
        case .fastOnly, .finished:
            return []
        }
    }

    /// 用户点「取消」（面板上取消精确识别）：保留快速结果，终止 helper，之后到的精确结果丢弃
    mutating func userCancelled() -> [Action] {
        guard !closed, !accurateAborted else { return [] }
        switch phase {
        case .showingFast:
            accurateAborted = true
            phase = .fastOnly
            return [.cancelHelper]
        case .waitingFast:
            accurateAborted = true
            phase = .finished
            return [.cancelHelper]
        case .fastOnly, .finished:
            return []
        }
    }

    /// 结果面板关闭 / 被新一轮识别顶掉：终止 helper、丢弃重试状态；之后到的结果一律丢弃
    mutating func closePanel() -> [Action] {
        guard !closed else { return [] }
        let active = !accurateAborted && (phase == .waitingFast || phase == .showingFast)
        closed = true
        phase = .finished
        return active ? [.cancelHelper, .discardRetryState] : [.discardRetryState]
    }
}
