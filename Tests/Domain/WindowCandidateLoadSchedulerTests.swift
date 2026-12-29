import Foundation

private let tb = TestBed("WindowCandidateLoadSchedulerTests.swift")

/// 跑遮罩候选窗口列表延后加载状态机（WindowCandidateLoadScheduler）单测，返回失败断言数（0 = 全过）
func runWindowCandidateLoadSchedulerTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 初始：没排期、没加载
    var state = WindowCandidateLoadScheduler()
    tb.expectEqual(state.phase, .idle, "初始是 idle")
    tb.expect(!state.isLoaded, "初始未加载")
    tb.expect(!state.isPending, "初始没有排期中的加载")

    // 排期延迟加载：返回票号，进入 pending
    let first = state.schedule()
    tb.expect(first != nil, "idle 排期返回票号")
    tb.expectEqual(state.phase, .pending(token: first ?? -1), "排期后进入 pending(票号)")
    tb.expect(state.isPending, "排期后 isPending")
    tb.expect(!state.isLoaded, "排期后还没加载完成")
    tb.expect(state.accepts(first ?? -1), "当前票号的回调有效")

    // 已排期不重复排（多屏每个视图各自排自己的一次；同一个视图只排一次）
    tb.expect(state.schedule() == nil, "已排期时重复 schedule 返回 nil（不重复查）")
    tb.expectEqual(state.phase, .pending(token: first ?? -1), "重复排期不改票号")

    // 延迟回调开查前检查票号：别的票号无效
    tb.expect(!state.accepts((first ?? 0) + 999), "非当前票号无效")
    tb.expect(!state.accepts(0), "票号 0 无效")

    // 延迟回调结果回来：接受并转 loaded（结果写缓存）
    tb.expect(state.complete(first ?? -1), "当前票号的延迟结果被接受")
    tb.expectEqual(state.phase, .loaded, "完成后进入 loaded")
    tb.expect(state.isLoaded, "完成后 isLoaded")
    tb.expect(!state.isPending, "完成后不再 pending")

    // 已加载：结果缓存，不再排期 / 不再同步重查 / 旧票号作废
    tb.expect(state.schedule() == nil, "已加载后 schedule 返回 nil")
    tb.expect(state.beginImmediate() == nil, "已加载后同步兜底也不重查")
    tb.expect(!state.accepts(first ?? -1), "已加载后旧票号不再有效")
    tb.expect(!state.complete(first ?? -1), "已加载后重复完成被丢弃")
    tb.expectEqual(state.phase, .loaded, "重复完成不改变已加载状态")

    // 已加载后 cancel 保留缓存（关遮罩清理不会把已读到的结果状态弄丢）
    state.cancel()
    tb.expectEqual(state.phase, .loaded, "已加载后 cancel 保留 loaded")
    tb.expect(state.isLoaded, "已加载后 cancel 后仍 isLoaded")

    // ——— 同步兜底：鼠标事件先于延迟回调到达 ———
    var fallback = WindowCandidateLoadScheduler()
    let deferred = fallback.schedule() ?? -1
    let immediate = fallback.beginImmediate()
    tb.expect(immediate != nil, "pending 时同步兜底返回新票号")
    tb.expect(immediate != deferred, "同步兜底换新票号，顶替旧排期")
    tb.expect(!fallback.accepts(deferred), "被顶替的旧延迟回调无效（不再白查窗口列表）")
    tb.expect(fallback.accepts(immediate ?? -1), "同步兜底的新票号有效")
    tb.expect(!fallback.complete(deferred), "旧延迟回调迟到的结果被丢弃")
    tb.expect(!fallback.isLoaded, "丢弃旧结果后仍未加载")
    tb.expect(fallback.complete(immediate ?? -1), "同步兜底结果被接受")
    tb.expect(fallback.isLoaded, "同步兜底完成后已加载")

    // 还没排期就直接同步兜底（比如视图进窗口前就来了鼠标事件）
    var immediateOnly = WindowCandidateLoadScheduler()
    let direct = immediateOnly.beginImmediate()
    tb.expect(direct != nil, "idle 时也能直接同步兜底")
    tb.expect(immediateOnly.complete(direct ?? -1), "idle 同步结果被接受")
    tb.expect(immediateOnly.isLoaded, "idle 同步完成后已加载")
    tb.expect(immediateOnly.schedule() == nil, "已加载后不再排延迟")

    // ——— 取消（关闭遮罩 / 视图离窗）：丢弃迟到回调，之后可重新排期 ———
    var cancelled = WindowCandidateLoadScheduler()
    let token = cancelled.schedule() ?? -1
    cancelled.cancel()
    tb.expectEqual(cancelled.phase, .idle, "取消 pending 回到 idle")
    tb.expect(!cancelled.isPending, "取消后不 pending")
    tb.expect(!cancelled.isLoaded, "取消后不算已加载")
    tb.expect(!cancelled.accepts(token), "取消后迟到回调无效")
    tb.expect(!cancelled.complete(token), "取消后迟到结果被丢弃")
    tb.expectEqual(cancelled.phase, .idle, "丢弃迟到结果后仍 idle")
    // 取消可重复调用（关窗多次 / 视图先 cancel 再离窗）
    cancelled.cancel()
    tb.expectEqual(cancelled.phase, .idle, "重复 cancel 仍 idle")
    // 取消后重新排期（视图重新进窗口 / 再次展示遮罩）可用新票号
    let again = cancelled.schedule()
    tb.expect(again != nil, "取消后可重新排期")
    tb.expect((again ?? -1) != token, "重新排期换新票号")
    tb.expect(cancelled.accepts(again ?? -1), "重新排期票号有效")
    tb.expect(!cancelled.accepts(token), "重新排期后旧票号仍无效")
    tb.expect(cancelled.complete(again ?? -1), "重新排期结果被接受")

    // ——— 重新排期（录屏选区切换 includeOwnWindows）：作废旧回调，旧结果不覆盖新结果 ———
    var reload = WindowCandidateLoadScheduler()
    let staleToken = reload.schedule() ?? -1
    let freshToken = reload.reschedule()
    tb.expect(freshToken != staleToken, "重新排期换新票号")
    tb.expect(reload.accepts(freshToken), "新票号有效")
    tb.expect(!reload.accepts(staleToken), "旧票号失效")
    tb.expect(!reload.complete(staleToken), "旧票号迟到的结果被丢弃（不覆盖新结果）")
    tb.expect(!reload.isLoaded, "旧结果被丢弃后未加载")
    tb.expect(reload.complete(freshToken), "新票号结果被接受")
    tb.expect(reload.isLoaded, "新结果完成后已加载")
    // 已加载后重新排期（强制重抓）：回到 pending 新票号
    let forced = reload.reschedule()
    tb.expectEqual(reload.phase, .pending(token: forced), "已加载后重新排期进入 pending")
    tb.expect(!reload.isLoaded, "重新排期期间不算已加载")
    tb.expect(!reload.complete(freshToken), "重新排期后上一次结果的重复回调被丢弃")
    tb.expect(reload.complete(forced), "重新排期结果被接受")
    tb.expect(reload.isLoaded, "重新排期完成后已加载")

    // ——— 失败降级：空结果也标记加载完成，之后不再反复查 ———
    var failed = WindowCandidateLoadScheduler()
    let failToken = failed.schedule() ?? -1
    tb.expect(failed.complete(failToken), "空结果的完成同样被接受（失败降级为空候选）")
    tb.expect(failed.isLoaded, "空结果后标记已加载（不每次鼠标移动重试）")
    tb.expect(failed.schedule() == nil, "空结果后不再排期")
    tb.expect(failed.beginImmediate() == nil, "空结果后不再同步重查")

    // ——— 文档编辑窗口：不发查询直接标记已加载（空候选），之后 schedule 不排 ———
    var editor = WindowCandidateLoadScheduler()
    editor.markLoaded()
    tb.expect(editor.isLoaded, "markLoaded 后已加载")
    tb.expect(!editor.isPending, "markLoaded 后不 pending")
    tb.expect(editor.schedule() == nil, "markLoaded 后不排延迟")
    tb.expect(editor.beginImmediate() == nil, "markLoaded 后不重查")

    // 值语义：拷一份互不影响（每个遮罩视图各持一份自己的状态）
    var original = WindowCandidateLoadScheduler()
    let originalToken = original.schedule() ?? -1
    var copy = original
    tb.expect(copy.complete(originalToken), "拷贝完成自己的加载")
    tb.expect(copy.isLoaded, "拷贝 loaded")
    tb.expect(!original.isLoaded, "拷贝完成不影响原件")
    tb.expect(original.accepts(originalToken), "原件自己的回调仍有效")
    tb.expect(original.complete(originalToken), "原件自己的结果仍能完成")

    // 票号单调递增不冲突（大量排期 / 取消 / 重排不串号）
    var many = WindowCandidateLoadScheduler()
    var seen = Set<Int>()
    var duplicates = false
    for _ in 0..<200 {
        let t = many.reschedule()
        if seen.contains(t) { duplicates = true }
        seen.insert(t)
        many.cancel()
    }
    tb.expect(!duplicates, "200 次重新排期的票号互不重复")

    if tb.failures == 0 {
        print("✅ WindowCandidateLoadScheduler \(tb.checks) 项断言全部通过")
    } else {
        print("❌ WindowCandidateLoadScheduler \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
