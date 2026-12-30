import Foundation

/// 结果面板在两段式 OCR 下的展示 / 草稿保护策略（纯逻辑，不碰 AppKit，可单测）。
///
/// 两段式：面板先拿快速档结果上屏，同时标「正在精确识别…」+「取消」；精确档结果后到。
/// 草稿保护：面板只读、不能改字，但用户可能**已经选中了一段文字、复制了、或开了翻译**——
/// 这些都算「用户已经在用快速结果了」。此时精确结果**不得覆盖**面板上的文本，而是先压着
/// （`heldAccurate`），提示行告诉用户点「精确识别」替换；点了才把压着的精确结果换上屏。
/// 用户没动过（没选中 / 没复制 / 没翻译）→ 精确结果直接替换（`apply`）。
struct OCRPanelStageState: Equatable {
    enum Mode: Equatable {
        /// 一次性结果（旧的单段路径 / 精确结果已上屏）：没有悬着的精确识别
        case finalResult
        /// 快速结果在屏上，精确档进行中：转圈 + 「正在精确识别…」+「取消」
        case awaitingAccurate
        /// 精确结果已到，但用户已经选中 / 复制 / 翻译了快速结果 → 先压着，点「精确识别」才替换
        case heldAccurate
        /// 精确档失败 / 被取消 / 没识别到文字：保留快速结果 + 提示，「精确识别」可重试
        case fastOnly
    }

    /// 让「用户在动这份文本了」的交互
    enum Engagement: Equatable {
        case selectionChanged
        case copied
        case translationToggled
    }

    /// 精确结果的内容（与 `OCRResult` 解耦，面板只吃展示字段）
    struct AccuratePayload: Equatable {
        var text: String
        /// 智能合段后的文本（带行框几何算出来的段落；nil = 退回 text）
        var mergedText: String?
        var linkURL: URL?
        var isBarcode: Bool
        var barcodeNotice: String?

        init(text: String, mergedText: String? = nil, linkURL: URL? = nil,
             isBarcode: Bool = false, barcodeNotice: String? = nil) {
            self.text = text
            self.mergedText = mergedText
            self.linkURL = linkURL
            self.isBarcode = isBarcode
            self.barcodeNotice = barcodeNotice
        }
    }

    /// 精确结果后到的处理决定
    enum Decision: Equatable {
        /// 直接替换面板文本
        case apply(AccuratePayload)
        /// 先不覆盖（用户已动过），压着等用户点「精确识别」
        case hold(AccuratePayload)
        /// 保留快速结果 + 提示（精确档失败 / 没识别到文字），「精确识别」可重试
        case showFastOnly(message: String)
        /// 不该处理（没在等精确结果 / 已压着 / 已终态）
        case ignore
    }

    /// 点「精确识别」的结果
    enum RefineAction: Equatable {
        /// 把压着的精确结果换上屏（不再是「重试」）
        case applyHeld(AccuratePayload)
        /// 进入（重试的）等待态：请服务层重跑精确档
        case requestRetry
        /// 现在不需要动作（正在等 / 已经终态）
        case none
    }

    private(set) var mode: Mode
    /// 用户在等待期间有没有动过快速结果（选中 / 复制 / 翻译）
    private(set) var userEngaged = false
    /// 压着的精确结果（仅 `heldAccurate` 时有值）
    private(set) var held: AccuratePayload?

    /// `twoPhase == true`：两段式（快速结果先上屏、等精确结果）；false：一次性结果
    init(twoPhase: Bool) {
        mode = twoPhase ? .awaitingAccurate : .finalResult
    }

    /// 用户动了快速结果：只在「还在等精确结果」时有意义（其它状态本来就没有悬着的覆盖风险）
    mutating func userDidEngage(_ engagement: Engagement) {
        guard mode == .awaitingAccurate else { return }
        userEngaged = true
    }

    /// 精确结果到了
    mutating func accurateArrived(_ payload: AccuratePayload) -> Decision {
        guard mode == .awaitingAccurate else { return .ignore }
        guard !payload.text.isEmpty else {
            mode = .fastOnly
            return .showFastOnly(message: L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                  "Accurate OCR found no text; keeping the fast result"))
        }
        if userEngaged {
            mode = .heldAccurate
            held = payload
            return .hold(payload)
        }
        mode = .finalResult
        return .apply(payload)
    }

    /// 精确档失败（含重试失败）
    mutating func accurateFailed(_ message: String) -> Decision {
        guard mode == .awaitingAccurate else { return .ignore }
        mode = .fastOnly
        return .showFastOnly(message: message)
    }

    /// 用户点「取消」：停止等精确结果，保留快速结果（返回是否真的取消了）
    mutating func userCancelled() -> Bool {
        guard mode == .awaitingAccurate else { return false }
        mode = .fastOnly
        return true
    }

    /// 用户点「精确识别」：压着的精确结果直接用；否则进入重试等待态（请服务层重跑精确档）
    mutating func refineTapped() -> RefineAction {
        switch mode {
        case .heldAccurate:
            guard let held else { return .none }
            self.held = nil
            mode = .finalResult
            return .applyHeld(held)
        case .fastOnly:
            mode = .awaitingAccurate
            // 用户主动要求重跑精确档 = 同意替换：清掉之前的「动过」标记（重试期间再动会重新记上）
            userEngaged = false
            return .requestRetry
        case .awaitingAccurate, .finalResult:
            return .none
        }
    }
}
