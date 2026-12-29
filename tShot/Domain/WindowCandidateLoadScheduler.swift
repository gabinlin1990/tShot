import Foundation

/// 遮罩「候选窗口列表」延后加载的状态机（纯逻辑，有单测）。
///
/// 遮罩上屏时同步调 `CGWindowListCopyWindowInfo` 首次冷调要 20–22ms（会推迟遮罩首帧显示），
/// 改成上屏后下一拍异步抓：
/// - `schedule()`：视图进窗口时排期一次延迟抓取，只排一次（已排期 / 已加载不重复）；
/// - `accepts(_:)`：延迟回调真正开查前先问一句，票号已被取消 / 被同步兜底顶替就别白查；
/// - `beginImmediate()`：鼠标事件比延迟回调先到时同步兜底（作废排期中的旧回调，只接受新票号）；
/// - `complete(_:)`：结果回来只接受当前票号并转入 `loaded`（缓存结果，之后不再查窗口列表；
///   查不到 / 空结果也算加载完成，失败降级为空候选，不在每次鼠标移动时反复重试）；
/// - `reschedule()`：参数变了（录屏选区排除自家窗口）作废旧回调重新排期；
/// - `cancel()`：关闭遮罩 / 视图离窗时作废正在等的回调（已缓存的结果保留）。
struct WindowCandidateLoadScheduler {
    /// 加载阶段：还没排期 / 正在等某张票号的加载完成 / 已加载（结果已缓存）
    enum Phase: Equatable {
        case idle
        case pending(token: Int)
        case loaded
    }

    private(set) var phase: Phase = .idle
    private var nextTokenValue = 0

    /// 结果已缓存（不再重复查询窗口列表）
    var isLoaded: Bool { phase == .loaded }

    /// 有排期中（或同步兜底中）的加载，结果还没回来
    var isPending: Bool {
        if case .pending = phase { return true }
        return false
    }

    private mutating func makeToken() -> Int {
        nextTokenValue += 1
        return nextTokenValue
    }

    /// 排期一次延迟加载：只有还没排期 / 没加载过才排，返回本次回调票号；已排期 / 已加载返回 nil（不重复查）
    mutating func schedule() -> Int? {
        guard phase == .idle else { return nil }
        let token = makeToken()
        phase = .pending(token: token)
        return token
    }

    /// 重新排期延迟加载（加载参数变了，例如录屏选区切换 `includeOwnWindows`）：
    /// 作废之前排期的旧回调，总是排一个新的，返回新票号
    mutating func reschedule() -> Int {
        let token = makeToken()
        phase = .pending(token: token)
        return token
    }

    /// 同步兜底：还没加载过就作废排期中的回调、返回这次同步加载的票号（回调旧票号会被丢弃）；已加载过返回 nil
    mutating func beginImmediate() -> Int? {
        guard phase != .loaded else { return nil }
        let token = makeToken()
        phase = .pending(token: token)
        return token
    }

    /// 该票号的延迟回调是否仍有效（未被取消 / 未被同步兜底或重排顶替 / 尚未加载完成）：无效就别再查窗口列表
    func accepts(_ token: Int) -> Bool {
        phase == .pending(token: token)
    }

    /// 加载结果回来（含失败降级出的空结果）：仍是当前有效票号才接受并转入已加载（调用方写入缓存），
    /// 返回 true；票号已过期（被取消 / 被顶替）返回 false，调用方丢弃这次结果
    @discardableResult
    mutating func complete(_ token: Int) -> Bool {
        guard case .pending(let active) = phase, active == token else { return false }
        phase = .loaded
        return true
    }

    /// 不发查询直接标记已加载（文档编辑窗口没有桌面候选 / 退化为空结果）
    mutating func markLoaded() {
        phase = .loaded
    }

    /// 取消（关闭遮罩 / 视图离开窗口）：作废正在等的延迟回调；已经缓存完成的结果保留
    mutating func cancel() {
        if case .pending = phase { phase = .idle }
    }
}
