import Foundation

private let tb = TestBed("AutoScrollTickerTests.swift")

// 自动滚动「一拍」的接线决策（AutoScrollTicker）单测：
// 控制器 autoScrollTick 的优先级与转发——已结束 > 暂停重试 > 光标移出 > 计划决策；
// 以及暂停 / 光标移出这一拍不推进计划状态、正常拍与计划给的动作 / 间隔一一对应。

func runAutoScrollTickerTests() -> Int {
    tb.failures = 0
    tb.checks = 0
    let policy = AutoScrollPolicy.default
    let healthy = AutoScrollPlan.Feedback(canvasHeightPx: 1000, viewportHeightPx: 1000)

    // ============================================================
    // MARK: - 正常一拍：转发计划的 scroll / wait / stop + 对应间隔
    // ============================================================

    var ticker = AutoScrollTicker()
    tb.expectEqual(ticker.tick(.init(feedback: healthy)),
                   .scroll(lines: policy.baseLines, nextDelay: policy.stepInterval),
                   "正常一拍：按计划发基准步长，下一拍间隔 = stepInterval")
    tb.expectEqual(ticker.plan.totalSteps, 1, "计划状态跟着推进（totalSteps = 1）")

    // 发满一轮 → wait(pauseAfterBurst)，间隔与计划一致
    for _ in 1..<policy.burstSteps {
        _ = ticker.tick(.init(feedback: healthy))
    }
    tb.expectEqual(ticker.plan.totalSteps, policy.burstSteps, "一轮共发 burstSteps 步")
    tb.expectEqual(ticker.tick(.init(feedback: healthy)), .wait(nextDelay: policy.pauseAfterBurst),
                   "发满一轮：转发计划的停顿，间隔 = pauseAfterBurst")
    tb.expectEqual(ticker.tick(.init(feedback: healthy)),
                   .scroll(lines: policy.baseLines, nextDelay: policy.stepInterval),
                   "停顿结束后继续滚")

    // 计划判定停止：到上限 / 对齐歧义 / 连续失败到阈值
    var atLimit = AutoScrollTicker()
    tb.expectEqual(atLimit.tick(.init(feedback: .init(isAtLimit: true))),
                   .stop(.reachedLimit), "到最大长度上限 → 收工（reachedLimit）")
    var risky = AutoScrollTicker()
    tb.expectEqual(risky.tick(.init(feedback: .init(hasAlignmentRisk: true))),
                   .stop(.alignmentRisk), "对齐有歧义 → 收工（alignmentRisk）")
    var givingUp = AutoScrollTicker()
    tb.expectEqual(givingUp.tick(.init(feedback: .init(consecutiveFailures: policy.failureStopThreshold))),
                   .stop(.tooManyFailures(policy.failureStopThreshold)),
                   "连续失败到阈值 → 收工（tooManyFailures）")

    // ============================================================
    // MARK: - 失败 → 减半停顿 / 同一失败数第二拍小步试探（策略语义原样透传）
    // ============================================================

    var failing = AutoScrollTicker()
    _ = failing.tick(.init(feedback: healthy))
    let failedInput = AutoScrollPlan.Feedback(consecutiveFailures: 1, canvasHeightPx: 1000, viewportHeightPx: 1000)
    tb.expectEqual(failing.tick(.init(feedback: failedInput)),
                   .wait(nextDelay: policy.holdAfterFailure),
                   "反馈有失败：这一拍只等（间隔 = holdAfterFailure），不发滚")
    tb.expectEqual(failing.plan.lines, policy.baseLines / 2, "失败后计划步长减半")
    tb.expectEqual(failing.tick(.init(feedback: failedInput)),
                   .scroll(lines: policy.baseLines / 2, nextDelay: policy.stepInterval),
                   "同一失败数第二拍：用小步长试探（不透传成第二次等待）")
    tb.expectEqual(failing.tick(.init(feedback: failedInput)),
                   .wait(nextDelay: policy.holdAfterFailure),
                   "同一失败数只探一次：第三拍回到等待")

    // 无进度（画布高度一直不变）持续到时间窗口 → 收工（按秒算，不按拍数）
    var stuck = AutoScrollTicker()
    var stop: AutoScrollTicker.Decision?
    var ticks = 0
    while stop == nil, ticks < 400 {
        ticks += 1
        let decision = stuck.tick(.init(feedback: healthy))
        if case .stop = decision { stop = decision }
    }
    if case .stop(.noProgress(let seconds))? = stop {
        tb.expectEqual(seconds, Int(policy.noProgressStopAfter),
                       "画布高度连续 \(policy.noProgressStopAfter) 秒没长 → 收工（noProgress，原因带秒数）")
    } else {
        tb.expect(false, "画布高度一直不变 → 应该以 .noProgress 停下，实际 \(String(describing: stop))")
    }
    tb.expect(stuck.plan.noProgressElapsed >= policy.noProgressStopAfter, "无进度计时到了窗口才收工")
    tb.expect(ticks > 12, "按秒计：收工前跑了不止旧阈值 12 拍（ticks = \(ticks)）")

    // ============================================================
    // MARK: - 优先级与「不推进计划状态」
    // ============================================================

    // 已结束最优先：同时暂停 + 光标在选区外，仍然先停表
    var finished = AutoScrollTicker()
    tb.expectEqual(finished.tick(.init(isFinished: true, isPaused: true, cursorLeftSelection: true,
                                       feedback: healthy)),
                   .finish, "会话已结束最优先 → finish（哪怕同时暂停 / 光标移出）")
    tb.expectEqual(finished.plan.totalSteps, 0, "finish 不推进计划状态")

    // 暂停：延后固定 0.3s，这一拍不发滚、不动计划状态
    var paused = AutoScrollTicker()
    tb.expectEqual(AutoScrollTicker.pausedRetryDelay, 0.3, "暂停重试间隔固定 0.3s")
    tb.expectEqual(paused.tick(.init(isPaused: true, feedback: healthy)),
                   .pauseRetry(after: 0.3), "暂停中 → 延后 0.3s 再看")
    tb.expectEqual(paused.tick(.init(isPaused: true, cursorLeftSelection: true, feedback: healthy)),
                   .pauseRetry(after: 0.3), "暂停优先于光标移出（保存面板关掉前不判接管）")
    tb.expectEqual(paused.plan.totalSteps, 0, "暂停那几拍不推进计划状态")

    // 退出暂停后照常开滚
    tb.expectEqual(paused.tick(.init(isPaused: false, feedback: healthy)),
                   .scroll(lines: policy.baseLines, nextDelay: policy.stepInterval),
                   "退出暂停 → 恢复正常滚动")
    tb.expectEqual(paused.plan.totalSteps, 1, "恢复后计划状态接着走（totalSteps = 1）")

    // 光标移出选区：立刻收工，且不推进计划状态（不问计划）
    var cursorLeft = AutoScrollTicker()
    tb.expectEqual(cursorLeft.tick(.init(cursorLeftSelection: true, feedback: healthy)),
                   .stop(.cursorLeftSelection), "光标移出选区 → 立刻收工（cursorLeftSelection）")
    tb.expectEqual(cursorLeft.plan.totalSteps, 0, "光标移出那一拍不推进计划状态")
    tb.expectEqual(cursorLeft.tick(.init(cursorLeftSelection: false, feedback: healthy)),
                   .scroll(lines: policy.baseLines, nextDelay: policy.stepInterval),
                   "光标回到选区内（如用户挪回来）还能继续滚")

    // 光标还没停进选区中心（parkCursor 挂在主线程 asyncAfter 上，主线程忙时会被推迟）：
    // 先等它落地，别把「光标还停在自动滚动按钮上」误判成用户把鼠标移出了选区，也别提前发滚
    var parking = AutoScrollTicker()
    tb.expectEqual(AutoScrollTicker.cursorParkRetryDelay, 0.03, "等光标停好的重试间隔 0.03s")
    tb.expectEqual(parking.tick(.init(cursorLeftSelection: true, feedback: healthy, isCursorParked: false)),
                   .wait(nextDelay: 0.03), "光标还没停好（还在按钮上）→ 先等，不判移出选区")
    tb.expectEqual(parking.plan.totalSteps, 0, "等光标落地那拍不推进计划状态")
    tb.expectEqual(parking.tick(.init(cursorLeftSelection: false, feedback: healthy, isCursorParked: true)),
                   .scroll(lines: policy.baseLines, nextDelay: policy.stepInterval),
                   "光标停好后就照常开滚")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 自动滚动一拍接线 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 自动滚动一拍接线 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
