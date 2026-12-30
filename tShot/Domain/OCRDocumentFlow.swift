import Foundation

/// 连续识别（结果追加）的文档状态机（纯逻辑，不碰 AppKit / 文件，可单测）。
///
/// 语义：
/// - 连续多次选区识别，每次识别 = 一个 segment（独立 id / 自己的识别结果 / 两段式状态 / 草稿保护 / 失败提示）；
/// - 多段按顺序追加到同一份结果里（`combinedRawText` / `combinedMergedText`）；
/// - 两段式（先 fast 后 accurate）**按段处理**：精确档结果只替换它自己那一段；
///   如果用户已经动过（选中 / 复制 / 翻译）那一段显示中的快速结果 → 先压着（held），
///   点「精确识别」才把压着的精确结果换上屏（其它段不受影响）；
/// - 同一时间最多只有一段在等精确档（主进程用串行队列跑识别）。
struct OCRDocumentFlow: Equatable {
    enum Status: Equatable {
        /// 快速结果已显示，等精确档
        case pendingAccurate
        /// 终态（精确结果已上屏 / 单段一次性结果）
        case final
        /// 精确结果已到，但用户动过这一段 → 先压着，点「精确识别」才替换
        case heldAccurate
        /// 精确档失败 / 被取消 / 没有文字：保留快速结果，可重试
        case failed
    }

    struct Segment: Equatable {
        let id: Int
        /// 当前显示用的识别结果（快速或已替换的精确结果）
        var result: OCRResult
        /// 原始文本（按阅读顺序逐行；含条码前缀）
        var rawText: String
        /// 智能合段后的文本（按行框几何算出来的段落）
        var mergedText: String
        var status: Status
        /// 用户在等精确档期间动过这一段（选中 / 复制 / 翻译）
        var engaged: Bool = false
        /// 压着的精确结果（仅 `heldAccurate` 时有值）
        var held: OCRResult?
        var heldMergedText: String?
        /// 提示文案（失败 / 取消原因）
        var notice: String?
    }

    enum AccurateOutcome: Equatable {
        case applied(segmentID: Int)
        case held(segmentID: Int)
        case failed(segmentID: Int, message: String)
        case ignored
    }

    private(set) var segments: [Segment] = []
    private(set) var nextID = 1
    /// 正在等精确档的那一段（串行：同一时间最多一段）
    private(set) var activeSegmentID: Int?

    var isEmpty: Bool { segments.isEmpty }
    var hasHeldAccurate: Bool { segments.contains { $0.held != nil } }
    var failedSegmentIDs: [Int] { segments.filter { $0.status == .failed }.map(\.id) }

    /// 是否还在等精确档（当前活跃段 pending）
    var isAwaitingAccurate: Bool {
        guard let id = activeSegmentID, let seg = segment(id) else { return false }
        return seg.status == .pendingAccurate
    }

    func segment(_ id: Int) -> Segment? {
        segments.first { $0.id == id }
    }

    /// 所有段拼成的原始文本（段间换行）
    var combinedRawText: String {
        segments.map(\.rawText).joined(separator: "\n")
    }

    /// 所有段拼成的合段文本（段间换行）
    var combinedMergedText: String {
        segments.map(\.mergedText).joined(separator: "\n")
    }

    /// 面板最终显示文本（派生视图，纯函数）：所有段的当前原始文本 + 智能合段开关 + 标点态。
    /// 每段只保存识别源文（raw / 合段），这里每次从源文重新派生——来回切标点 / 合段都无损。
    func derivedText(mergeParagraphs: Bool, punctuation: OCRPunctuationMode) -> String {
        OCRTextFormatter.deriveText(rawText: combinedRawText, mergedText: combinedMergedText,
                                    mergeParagraphs: mergeParagraphs, punctuation: punctuation)
    }

    /// 最新一段的条码提示 / 链接（面板顶部提示与「打开链接」用）
    var latestBarcodeNotice: String? {
        segments.last(where: { $0.result.barcodeNotice != nil })?.result.barcodeNotice
    }

    var latestLinkURL: URL? {
        segments.last(where: { $0.result.openableURL != nil })?.result.openableURL
    }

    var latestIsBarcode: Bool {
        segments.last(where: { !$0.result.barcodes.isEmpty }) != nil
    }

    /// 面板上该显示的提示（优先：等精确档 / 有压着的结果 / 失败原因）
    var panelNotice: String? {
        if isAwaitingAccurate {
            return L10n.t("正在精确识别…", "Running accurate OCR…")
        }
        if hasHeldAccurate {
            return L10n.t("精确识别已完成，点「精确识别」替换当前文本",
                          "Accurate OCR is ready — click “Accurate OCR” to replace the text")
        }
        if let notice = segments.last(where: { $0.notice != nil })?.notice, !notice.isEmpty {
            return notice
        }
        return nil
    }

    /// 追加一段（一次选区识别的快速结果 / 一次性结果）
    @discardableResult
    mutating func beginSegment(result: OCRResult, mergedText: String, pendingAccurate: Bool) -> Int {
        let id = nextID
        nextID += 1
        let status: Status = pendingAccurate ? .pendingAccurate : .final
        segments.append(Segment(id: id, result: result, rawText: result.displayText,
                                mergedText: mergedText, status: status))
        if pendingAccurate { activeSegmentID = id }
        return id
    }

    /// 把单次识别已显示的结果提升成连续文档的第 0 段（面板打开后再开「连续识别」 / 点「重新识别」时）
    mutating func promote(result: OCRResult, rawText: String, mergedText: String) {
        guard segments.isEmpty else { return }
        let id = nextID
        nextID += 1
        segments.append(Segment(id: id, result: result, rawText: rawText, mergedText: mergedText,
                                status: .final))
    }

    /// 用户动了界面（选中 / 复制 / 翻译）：只影响当前正在等精确档的那一段
    mutating func userDidEngage() {
        guard let id = activeSegmentID,
              let index = segments.firstIndex(where: { $0.id == id }),
              segments[index].status == .pendingAccurate else { return }
        segments[index].engaged = true
    }

    /// 精确档结果到了：只作用于 `segmentID` 那一段
    mutating func accurateArrived(segmentID id: Int, result: OCRResult, mergedText: String) -> AccurateOutcome {
        guard let index = segments.firstIndex(where: { $0.id == id }),
              segments[index].status == .pendingAccurate else { return .ignored }
        if activeSegmentID == id { activeSegmentID = nil }
        if result.displayText.isEmpty {
            let message = L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                 "Accurate OCR found no text; keeping the fast result")
            segments[index].status = .failed
            segments[index].notice = message
            return .failed(segmentID: id, message: message)
        }
        if segments[index].engaged {
            segments[index].status = .heldAccurate
            segments[index].held = result
            segments[index].heldMergedText = mergedText
            return .held(segmentID: id)
        }
        segments[index].result = result
        segments[index].rawText = result.displayText
        segments[index].mergedText = mergedText
        segments[index].status = .final
        segments[index].notice = nil
        return .applied(segmentID: id)
    }

    /// 精确档失败（helper 报错 / 超时 / 被终止）：保留快速文本 + 失败提示，可重试
    @discardableResult
    mutating func accurateFailed(segmentID id: Int, message: String) -> Bool {
        guard let index = segments.firstIndex(where: { $0.id == id }),
              segments[index].status == .pendingAccurate else { return false }
        if activeSegmentID == id { activeSegmentID = nil }
        segments[index].status = .failed
        segments[index].notice = message
        return true
    }

    /// 用户点「取消」：停止等该段精确档，保留快速文本 + 提示，可重试
    @discardableResult
    mutating func userCancelled(segmentID id: Int) -> Bool {
        guard let index = segments.firstIndex(where: { $0.id == id }),
              segments[index].status == .pendingAccurate else { return false }
        if activeSegmentID == id { activeSegmentID = nil }
        segments[index].status = .failed
        segments[index].notice = L10n.t("已取消精确识别，显示快速结果",
                                        "Accurate OCR cancelled; showing the fast result")
        return true
    }

    /// 点「精确识别」：把所有压着的精确结果换上屏（返回替换了几段）
    @discardableResult
    mutating func applyHeldAccurate() -> Int {
        var count = 0
        for index in segments.indices where segments[index].held != nil {
            if let held = segments[index].held {
                segments[index].result = held
                segments[index].rawText = held.displayText
                if let merged = segments[index].heldMergedText {
                    segments[index].mergedText = merged
                }
            }
            segments[index].held = nil
            segments[index].heldMergedText = nil
            segments[index].status = .final
            segments[index].notice = nil
            count += 1
        }
        return count
    }

    /// 重试某段的精确识别：标记回等精确档（清掉失败提示）
    @discardableResult
    mutating func markRetry(segmentID id: Int) -> Bool {
        guard let index = segments.firstIndex(where: { $0.id == id }),
              segments[index].status == .failed else { return false }
        segments[index].status = .pendingAccurate
        segments[index].notice = nil
        // 用户主动点「精确识别」重试 = 同意替换：清掉之前的「动过」标记
        segments[index].engaged = false
        activeSegmentID = id
        return true
    }

    mutating func clear() {
        segments.removeAll()
        activeSegmentID = nil
        nextID = 1
    }
}
