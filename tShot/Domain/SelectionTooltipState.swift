import CoreGraphics
import Foundation

/// 工具栏悬停气泡的状态机（值类型，纯 Swift + CoreGraphics，有单测）。
///
/// 收拢原本散在 `SelectionView` 上的四个存储字段（`hoverTooltipText` / `hoverTooltipAnchor` /
/// `pendingTooltipText` / `pendingTooltipAnchor`）和 `updateHoverTooltip` 里的分支链，
/// 归纳成「隐藏 / 等待延迟上屏 / 已显示」三态：
/// - 隐藏态首次悬停：排一个 `delay` 秒的延迟，快速划过工具栏时气泡不闪烁；
/// - 已显示态切换按钮 / 滑块值变化：立即替换内容，不再延迟；
/// - 候选为空：收起（清已显示 + 清待上屏 + 撤掉延迟任务）。
///
/// 本类型只描述「该切到什么状态」，**不持有** `DispatchWorkItem` / `Timer`（调度器留在视图侧）：
/// 每次 `hover(_:)` 返回视图该执行的 `Effect`，延迟到点由视图回调 `pendingFired(_:)`。
struct SelectionTooltipState {
    /// 气泡内容：文案（标题 + 说明，可能含换行）+ 锚点矩形（工具栏按钮 / 滑块轨道的 frame）
    struct Content: Equatable {
        var text: String
        var anchor: CGRect

        init(text: String, anchor: CGRect) {
            self.text = text
            self.anchor = anchor
        }
    }

    /// 视图侧要执行的动作
    enum Effect: Equatable {
        case none
        /// 撤掉未到点的延迟任务（已显示的还是同一条，状态里 pending 已同步清掉）
        case cancelPending
        /// 立即上屏（气泡已经在屏上、内容变了）
        case show(Content)
        /// 取消旧延迟任务并排新的：延迟 `delay` 后回调 `pendingFired`
        case schedule(Content)
        /// 收起：取消延迟任务 + 清空已显示和待上屏
        case hide
    }

    /// 首次悬停的延迟（秒）：避免快速划过工具栏时气泡闪烁
    static let delay: TimeInterval = 0.12

    /// 已上屏的气泡（nil = 没显示）
    private(set) var shown: Content?
    /// 等待延迟上屏的气泡（nil = 没在等）
    private(set) var pending: Content?

    /// 隐藏态：既没显示也没在等延迟
    var isHidden: Bool { shown == nil && pending == nil }

    /// 鼠标悬停的候选气泡（nil = 不在工具栏按钮 / 滑块上）：推进状态机并返回视图该做的动作。
    /// 分支顺序与重构前的 `updateHoverTooltip` 完全一致。
    mutating func hover(_ content: Content?) -> Effect {
        guard let content else {
            pending = nil
            shown = nil
            return .hide
        }
        if shown == content {
            // 当前已显示的就是这条：撤掉旧延迟任务即可
            pending = nil
            return .cancelPending
        }
        if shown != nil {
            // 气泡已经在屏上：切换按钮 / 滑块值变化立即更新（不重复延迟）
            pending = nil
            shown = content
            return .show(content)
        }
        if pending != content {
            // 首次出现：取消旧延迟，排新的
            pending = content
            return .schedule(content)
        }
        // 已经在等这条了：什么都不做
        return .none
    }

    /// 延迟到点：只有「仍未显示」且「`pending` 还等于当时排期的那条」才上屏。
    /// 返回上屏的内容；返回 nil 表示这次到点已过期（内容被换掉 / 已经显示 / 已经收起），丢弃即可。
    mutating func pendingFired(_ content: Content) -> Content? {
        guard shown == nil, pending == content else { return nil }
        shown = content
        pending = nil
        return content
    }
}
