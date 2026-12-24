import Foundation
import CoreGraphics

private let tb = TestBed("SelectionTooltipStateTests.swift")

// 工具栏悬停气泡状态机（SelectionTooltipState）单测：
// 隐藏 / 延迟待上屏 / 已显示三态之间的每一条分支（与重构前的 updateHoverTooltip 逐条对应）。

/// 跑工具栏悬停气泡状态机单测，返回失败断言数（0 = 全过）
func runSelectionTooltipStateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let first = SelectionTooltipState.Content(text: "标注\n拖拽画方框", anchor: CGRect(x: 10, y: 20, width: 30, height: 40))
    let second = SelectionTooltipState.Content(text: "粗细\n拖拽调整", anchor: CGRect(x: 60, y: 20, width: 30, height: 40))
    // 同一个按钮上文案变了（比如改了「确认动作」设置）：锚点相同也算内容变了
    let sameAnchorOtherText = SelectionTooltipState.Content(text: "确认\n回车或双击", anchor: first.anchor)

    // 初始：隐藏态（没显示、也没在等延迟）
    var state = SelectionTooltipState()
    tb.expect(state.shown == nil, "初始没有已显示的气泡")
    tb.expect(state.pending == nil, "初始没有待上屏的延迟")
    tb.expect(state.isHidden, "初始是隐藏态")
    tb.expectEqual(SelectionTooltipState.delay, 0.12, "首次悬停延迟 0.12s")

    // 候选首现（隐藏态）→ 排延迟，不上屏
    tb.expectEqual(state.hover(first), .schedule(first), "候选首现 → 排延迟")
    tb.expectEqual(state.pending, first, "待上屏 = 首现候选")
    tb.expect(state.shown == nil, "排延迟时还没上屏")
    tb.expect(!state.isHidden, "有 pending 就不算隐藏态")

    // pending 相同：重复 hover 不再排新的（快速划过不反复重置延迟）
    tb.expectEqual(state.hover(first), .none, "pending 相同的重复 hover → 什么都不做")
    tb.expectEqual(state.pending, first, "重复 hover 后 pending 不变")
    tb.expect(state.shown == nil, "重复 hover 仍没上屏")

    // 延迟到点：上屏 + 清 pending
    tb.expectEqual(state.pendingFired(first), first, "延迟到点 → 上屏")
    tb.expectEqual(state.shown, first, "到点后 shown = 当时排期那条")
    tb.expect(state.pending == nil, "到点后 pending 清空")
    tb.expect(!state.isHidden, "已显示不算隐藏态")

    // 已显示后同一条延迟再到点：丢弃，不重复上屏
    tb.expect(state.pendingFired(first) == nil, "已显示后延迟再到点 → 丢弃")

    // 已显示 + 同一内容 → 只撤延迟任务
    tb.expectEqual(state.hover(first), .cancelPending, "已显示同一内容 → 只撤延迟任务")
    tb.expectEqual(state.shown, first, "同内容 hover 后 shown 不变")
    tb.expect(state.pending == nil, "同内容 hover 不留 pending")

    // 已显示 + 内容变了 → 立即替换（不经过延迟）
    tb.expectEqual(state.hover(second), .show(second), "已显示但内容变了 → 立即上屏")
    tb.expectEqual(state.shown, second, "立即替换后 shown = 新内容")
    tb.expect(state.pending == nil, "立即替换后不留 pending")
    // 同锚点但文案变了也算变了
    tb.expectEqual(state.hover(sameAnchorOtherText), .show(sameAnchorOtherText), "同锚点换文案也算内容变了 → 立即上屏")
    tb.expectEqual(state.shown, sameAnchorOtherText, "同锚点换文案后 shown = 新文案")

    // 候选为空 → 收起（清已显示）
    tb.expectEqual(state.hover(nil), .hide, "候选为空 → 收起")
    tb.expect(state.shown == nil, "收起后没有已显示")
    tb.expect(state.pending == nil, "收起后没有 pending")
    tb.expect(state.isHidden, "收起后回到隐藏态")

    // 收起后再 hover → 重新走延迟（不直接上屏）
    tb.expectEqual(state.hover(first), .schedule(first), "收起后再 hover → 重新排延迟")
    tb.expect(state.shown == nil, "重新排延迟时还没上屏")
    tb.expectEqual(state.pending, first, "重新排延迟后 pending = 该候选")

    // pending 期间换成另一条：取消旧的、重新排新的
    tb.expectEqual(state.hover(second), .schedule(second), "pending 换成另一条 → 重新排延迟")
    tb.expectEqual(state.pending, second, "pending = 新那条")
    tb.expect(state.shown == nil, "换 pending 时还没上屏")

    // 旧那条的延迟任务到点（内容已被换掉）→ 丢弃，不上屏、不动新 pending
    tb.expect(state.pendingFired(first) == nil, "旧延迟到点但 pending 已换成另一条 → 丢弃")
    tb.expect(state.shown == nil, "丢弃旧延迟后仍没上屏")
    tb.expectEqual(state.pending, second, "丢弃旧延迟不会动新的 pending")

    // pending 期间收起：pending 一并清掉，随后延迟到点同样丢弃
    tb.expectEqual(state.hover(nil), .hide, "pending 期间候选为空 → 收起")
    tb.expect(state.pending == nil, "收起清掉 pending")
    tb.expect(state.pendingFired(second) == nil, "收起后延迟再到点 → 丢弃")
    tb.expect(state.shown == nil, "收起后延迟到点也不会上屏")

    // 值语义：拷一份互不影响（每个视图各持一份自己的气泡状态）
    var original = SelectionTooltipState()
    tb.expectEqual(original.hover(first), .schedule(first), "原件排延迟")
    var copy = original
    tb.expectEqual(copy.pendingFired(first), first, "拷贝的延迟到点上屏")
    tb.expectEqual(copy.shown, first, "拷贝上屏后 shown = 该内容")
    tb.expect(original.shown == nil, "拷贝上屏不影响原件（原件仍隐藏）")
    tb.expectEqual(original.pending, first, "拷贝上屏不影响原件 pending")
    tb.expectEqual(original.pendingFired(first), first, "原件自己的延迟照样能上屏")

    if tb.failures == 0 {
        print("✅ SelectionTooltipState \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionTooltipState \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
