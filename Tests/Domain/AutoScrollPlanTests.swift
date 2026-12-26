import CoreGraphics
import Foundation

private let tb = TestBed("AutoScrollPlanTests.swift")

// 长截图「自动滚动」的纯逻辑单测：步长 / 节奏 / 失败自适应 / 自动停止 / 权限判定 / 事件坐标

func runAutoScrollPlanTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let healthy = AutoScrollPlan.Feedback()

    // ============================================================
    // MARK: - 节奏常量：都是合理值（不会 0 间隔空转 / 步长越界）
    // ============================================================

    let policy = AutoScrollPolicy.default
    tb.expect(policy.minLines >= 1, "最小步长至少 1 行")
    tb.expect(policy.minLines <= policy.baseLines, "最小步长不超过基准步长")
    tb.expect(policy.baseLines <= policy.maxLines, "基准步长不超过最大步长")
    tb.expectClose(policy.targetShiftFraction, 0.25, "目标单步位移 = 帧高 1/4（与 CapturePacer 对齐）")
    tb.expect(policy.burstSteps >= 1, "一轮至少 1 步")
    tb.expect(policy.stepInterval > 0, "步间隔为正")
    tb.expect(policy.pauseAfterBurst > policy.stepInterval, "一轮之后的停顿比步间隔长（让配准追上）")
    tb.expect(policy.holdAfterFailure > policy.stepInterval, "拼不上时停得更久")
    tb.expect(policy.failureStopThreshold >= 2, "连续失败阈值至少 2")
    tb.expect(policy.recoveryStep >= 0, "步长恢复增量非负")

    // ============================================================
    // MARK: - 正常节奏：连续几步小步滚动 → 停顿一下 → 继续
    // ============================================================

    var plan = AutoScrollPlan()
    tb.expectEqual(plan.lines, policy.baseLines, "初始步长 = 基准步长")
    tb.expectEqual(plan.totalSteps, 0, "初始还没发过")

    for step in 1...policy.burstSteps {
        let action = plan.next(healthy)
        tb.expectEqual(action, .scroll(lines: policy.baseLines, after: policy.stepInterval),
                      "第 \(step) 步：按基准步长滚一小步")
        tb.expectEqual(plan.totalSteps, step, "totalSteps 跟着累加")
    }
    // 一轮发满 → 停顿（不发事件），停顿时间 = pauseAfterBurst
    tb.expectEqual(plan.next(healthy), .wait(after: policy.pauseAfterBurst), "一轮之后停顿等配准")
    tb.expectEqual(plan.stepsInBurst, 0, "停顿后这一轮清零")
    tb.expectEqual(plan.totalSteps, policy.burstSteps, "停顿那一拍不算一步")
    // 停顿结束后继续下一轮
    tb.expectEqual(plan.next(healthy), .scroll(lines: policy.baseLines, after: policy.stepInterval),
                  "停顿之后继续滚")

    // 健康状态下长时间运行：永不自动停止，步长不越界
    var longRun = AutoScrollPlan()
    var stopped = false
    var outOfRange = false
    for _ in 0..<500 {
        switch longRun.next(healthy) {
        case .scroll(let lines, _):
            if lines < policy.minLines || lines > policy.maxLines { outOfRange = true }
        case .wait:
            break
        case .stop:
            stopped = true
        }
    }
    tb.expect(!stopped, "画面正常时不该自动停止")
    tb.expect(!outOfRange, "步长始终夹在 minLines...maxLines")
    tb.expect(longRun.totalSteps > 0, "长跑确实发过步")

    // ============================================================
    // MARK: - 连续失败：先放慢（步长减半 + 停久一点），不是立刻停
    // ============================================================

    var failing = AutoScrollPlan()
    _ = failing.next(healthy)
    _ = failing.next(healthy)
    tb.expectEqual(failing.stepsInBurst, 2, "先正常发了两步")
    tb.expectEqual(failing.next(.init(consecutiveFailures: 1)), .wait(after: policy.holdAfterFailure),
                  "上一帧没拼上 → 这一拍不发事件，停顿更久")
    tb.expectEqual(failing.stepsInBurst, 0, "失败后这一轮作废")
    tb.expectEqual(failing.lines, policy.baseLines / 2, "失败一次步长减半")
    tb.expectEqual(failing.respondedFailureCount, 1, "记住已经为第 1 次连续失败停过一拍")

    // 同一个失败数第二拍（停过一拍但画面没动、没有新帧来清失败）：
    // 必须用减半后的步长试探，不能一直等 —— 不滚 → 画面不动 → 永远等不到新帧清零失败 → 卡死
    tb.expectEqual(failing.next(.init(consecutiveFailures: 1)),
                  .scroll(lines: policy.baseLines / 2, after: policy.stepInterval),
                  "同一个失败数不再干等 → 用当前（已减半）步长探一步")
    tb.expectEqual(failing.lines, policy.baseLines / 2, "试探那一拍不再重复减半")
    tb.expectEqual(failing.respondedFailureCount, 1, "试探不改变失败计数记忆")
    tb.expectEqual(failing.next(.init(consecutiveFailures: 1)), .wait(after: policy.holdAfterFailure),
                  "同一失败数只试探一次：再下一拍回到等待（反馈滞后时不会每拍都发滚）")

    tb.expectEqual(failing.next(.init(consecutiveFailures: 2)), .wait(after: policy.holdAfterFailure),
                  "试探又拼不上（失败数 1→2）：新的失败数 → 再停一拍")
    tb.expectEqual(failing.lines, max(policy.minLines, policy.baseLines / 4), "新失败再减半")
    tb.expectEqual(failing.next(.init(consecutiveFailures: 2)),
                  .scroll(lines: max(policy.minLines, policy.baseLines / 4), after: policy.stepInterval),
                  "同一个第 2 次失败也只停一拍，接着用小步长试探")
    tb.expectEqual(failing.next(healthy),
                  .scroll(lines: max(policy.minLines, policy.baseLines / 4), after: policy.stepInterval),
                  "拼上了（失败清零）→ 用当前小步长继续")
    tb.expectEqual(failing.respondedFailureCount, 0, "失败清零后失败记忆归零")

    // 失败数逐次累加（每次都是新失败）：每档都是「先停一拍、再试探」，步长不低于 minLines、不到阈值不停
    var climbing = AutoScrollPlan()
    _ = climbing.next(healthy)
    var probes = 0
    for failures in 1...(policy.failureStopThreshold - 1) {
        let first = climbing.next(.init(consecutiveFailures: failures))
        tb.expectEqual(first, .wait(after: policy.holdAfterFailure), "第 \(failures) 次失败：先停一拍")
        tb.expect(climbing.lines >= policy.minLines, "第 \(failures) 次失败：步长不低于 minLines")
        let second = climbing.next(.init(consecutiveFailures: failures))
        if case .scroll(let lines, let after) = second {
            tb.expectEqual(lines, climbing.lines, "第 \(failures) 次失败：试探用的就是当前步长")
            tb.expectEqual(after, policy.stepInterval, "第 \(failures) 次失败：试探间隔 = stepInterval")
            probes += 1
        } else {
            tb.expect(false, "第 \(failures) 次失败：同一失败数第二拍应是小步试探，实际 \(second)")
        }
    }
    tb.expectEqual(probes, policy.failureStopThreshold - 1, "不到阈值前每档失败都还能试探滚动")

    // 失败清零后记忆归零：下一次再失败仍然是「先停一拍」而不是直接试探
    var relapsed = AutoScrollPlan()
    _ = relapsed.next(healthy)
    _ = relapsed.next(.init(consecutiveFailures: 1))
    _ = relapsed.next(healthy)
    tb.expectEqual(relapsed.respondedFailureCount, 0, "拼上（失败清零）后失败记忆归零")
    tb.expectEqual(relapsed.next(.init(consecutiveFailures: 1)), .wait(after: policy.holdAfterFailure),
                  "下一次单次失败仍先停一拍，不直接试探")

    // ============================================================
    // MARK: - 连续失败到阈值 → 自动停止
    // ============================================================

    var givingUp = AutoScrollPlan()
    _ = givingUp.next(healthy)
    let threshold = policy.failureStopThreshold
    tb.expectEqual(givingUp.next(.init(consecutiveFailures: threshold)),
                  .stop(.tooManyFailures(threshold)), "连续失败到阈值 → 自动停止")
    tb.expectEqual(givingUp.next(.init(consecutiveFailures: threshold + 3)),
                  .stop(.tooManyFailures(threshold + 3)), "再多失败几次仍然是停止")

    // ============================================================
    // MARK: - 画布不再增长（页面滚到底）→ 连续一段时间无进度自动停止
    // ============================================================

    let noProgressThreshold = policy.noProgressStopAfter
    tb.expect(noProgressThreshold >= 2, "无进度停止窗口至少 2 秒（开滚到首帧拼出来有一整条链路）")

    // 第一拍只记基准；之后时间累计到窗口 → 停
    var stuck = AutoScrollPlan()
    var stuckSawScroll = false
    var stuckStop: AutoScrollPlan.Action?
    var stuckCalls = 0
    while stuckStop == nil, stuckCalls < 200 {
        stuckCalls += 1
        let action = stuck.next(.init(canvasHeightPx: 1000))
        if case .scroll = action { stuckSawScroll = true }
        if case .stop = action { stuckStop = action }
    }
    tb.expect(stuckSawScroll, "到停止前还在正常发滚动（不是一开始就停）")
    if case .stop(.noProgress(let seconds)) = stuckStop {
        tb.expect(seconds == Int(noProgressThreshold),
                  "画布高度一直不涨到窗口 → 无进度停止，原因里的秒数 ≈ 窗口（实际 \(seconds)）")
    } else {
        tb.expect(false, "画布高度一直不涨 → 应该以 .noProgress 停下，实际 \(String(describing: stuckStop))")
    }
    tb.expect(stuck.noProgressElapsed >= noProgressThreshold, "无进度计时到了窗口才停")
    tb.expect(stuck.noProgressElapsed < noProgressThreshold + policy.pauseAfterBurst,
              "计时不会远远超过窗口（最多多排一拍）")
    tb.expect(stuck.totalSteps > 0, "窗口内确实还在发滚动")

    // 回归：旧实现按「12 拍」计数——一轮 4 步（每步 70ms）+ 轮间停顿 0.5s ≈ 1.6–1.9 秒就判「已滚到底」。
    // 开滚后第一帧要「页面动 → 帧攒够位移被挑中 → 配准 → 快照同步」才拼进画布（真机几百毫秒），
    // 于是刚开自动滚动就立刻误停。按秒算以后：1.9 秒还没到窗口，这段时间里不该停。
    var warmingUp = AutoScrollPlan()
    var stoppedWhileWarming = false
    var warmingCalls = 0
    while warmingUp.noProgressElapsed < 1.9, warmingCalls < 100 {
        warmingCalls += 1
        if case .stop = warmingUp.next(.init(canvasHeightPx: 1000, viewportHeightPx: 1000)) {
            stoppedWhileWarming = true
            break
        }
    }
    tb.expect(!stoppedWhileWarming, "开滚后 1.9 秒内还没拼出新帧不该判「已滚到底」")
    tb.expect(warmingUp.noProgressElapsed >= 1.9, "确实跑过了 1.9 秒")

    // 同一条节拍下，旧的「12 拍」只走过约 1.6 秒：说明按拍数计本来就不等价于任何固定时长
    var twelveBeats = AutoScrollPlan()
    for _ in 0..<12 {
        _ = twelveBeats.next(.init(canvasHeightPx: 1000, viewportHeightPx: 1000))
    }
    tb.expectClose(twelveBeats.noProgressElapsed, 1.63, "12 拍 ≈ 1.63 秒（4×70ms + 0.5s 停顿的节奏）")
    tb.expect(twelveBeats.noProgressElapsed < noProgressThreshold, "旧阈值 12 拍远够不到现在的按秒窗口")

    // 中途长高一次 → 计时清零，重新开始
    var progressRecovering = AutoScrollPlan()
    _ = progressRecovering.next(.init(canvasHeightPx: 1000))
    while progressRecovering.noProgressElapsed < noProgressThreshold - 1 {
        _ = progressRecovering.next(.init(canvasHeightPx: 1000))
    }
    tb.expect(progressRecovering.noProgressElapsed > 0, "没长高时无进度计时在走")
    let afterGrowth = progressRecovering.next(.init(canvasHeightPx: 1200))
    tb.expectEqual(progressRecovering.noProgressElapsed, 0, "画布长高 → 无进度计时清零")
    if case .stop = afterGrowth { tb.expect(false, "刚长高不该停") }

    // 高度一直有增长：跑很久也不该因无进度停止
    var growing = AutoScrollPlan()
    var growingStopped = false
    var growingHeight = 1000
    for _ in 0..<200 {
        growingHeight += 16
        if case .stop = growing.next(.init(canvasHeightPx: growingHeight)) { growingStopped = true }
    }
    tb.expect(!growingStopped, "画布一直在长 → 不因无进度停止")
    tb.expectEqual(growing.noProgressElapsed, 0, "一直在长时无进度计时始终为 0")

    // 拿不到画布尺寸（nil）不参与判断：连无进度计时都不开始走
    var unknownHeight = AutoScrollPlan()
    var unknownStopped = false
    for _ in 0..<200 {
        if case .stop = unknownHeight.next(.init()) { unknownStopped = true }
    }
    tb.expect(!unknownStopped, "高度未知时不触发无进度停止")
    tb.expectEqual(unknownHeight.noProgressElapsed, 0, "高度未知时无进度计时不走")

    // ============================================================
    // MARK: - 到长度上限 / 对齐有歧义 → 直接停止（优先于失败）
    // ============================================================

    var atLimit = AutoScrollPlan()
    tb.expectEqual(atLimit.next(.init(consecutiveFailures: 0, isAtLimit: true)),
                  .stop(.reachedLimit), "到最大长度上限 → 停止")
    tb.expectEqual(atLimit.next(.init(consecutiveFailures: threshold, isAtLimit: true)),
                  .stop(.reachedLimit), "到上限优先于失败计数")
    tb.expectEqual(atLimit.totalSteps, 0, "停止那一拍不再计数")

    var risky = AutoScrollPlan()
    tb.expectEqual(risky.next(.init(consecutiveFailures: 1, hasAlignmentRisk: true)),
                  .stop(.alignmentRisk), "对齐有歧义 → 停止，不再滚")
    tb.expectEqual(risky.next(.init(isAtLimit: true, hasAlignmentRisk: true)),
                  .stop(.reachedLimit), "上限判断在前")

    // ============================================================
    // MARK: - 步长恢复：每完成一轮不失败的滚动，慢慢回到基准步长
    // ============================================================

    var recovering = AutoScrollPlan()
    _ = recovering.next(.init(consecutiveFailures: 1))   // lines → 4（第 1 次失败：停一拍）
    tb.expectEqual(recovering.lines, policy.baseLines / 2, "先掉到一半")
    _ = recovering.next(.init(consecutiveFailures: 2))   // lines → 2（新失败 2：再停一拍、减半）
    tb.expectEqual(recovering.lines, policy.minLines, "再掉到 minLines")
    // 跑完整的一轮（burstSteps 步 + 1 拍停顿）→ 步长 +recoveryStep
    for _ in 0..<policy.burstSteps { _ = recovering.next(healthy) }
    _ = recovering.next(healthy)
    tb.expectEqual(recovering.lines, policy.minLines + policy.recoveryStep, "一轮没失败：步长回升一档")
    // 再多跑几轮，最多回到基准，不会超过
    for _ in 0..<(policy.burstSteps + 1) * 20 {
        _ = recovering.next(healthy)
        tb.expect(recovering.lines <= policy.recoveryCap, "恢复不超过 recoveryCap")
    }
    tb.expectEqual(recovering.lines, policy.recoveryCap, "多轮之后回到基准步长")

    // ============================================================
    // MARK: - 闭环步长：按选区帧高定目标，实测 lines→像素 校正（停顿后结算）
    // ============================================================

    let viewportH = 1000
    // 还没实测换算：先用基准步长 8 行
    var closed = AutoScrollPlan()
    tb.expectEqual(closed.next(.init(canvasHeightPx: viewportH, viewportHeightPx: viewportH)),
                   .scroll(lines: policy.baseLines, after: policy.stepInterval),
                   "还没实测换算 → 先用基准步长")
    tb.expectEqual(closed.pixelsPerLine, nil, "第一次推进前还没量到换算")

    // 一轮途中画布涨了也不立刻结算：此刻反馈里还有在途滚动行没落地，
    // 直接拿增量 / 行数会把每行像素算小 → 目标步长被放大（反馈滞后的老毛病）
    tb.expectEqual(closed.next(.init(canvasHeightPx: viewportH + 200, viewportHeightPx: viewportH)),
                   .scroll(lines: policy.baseLines, after: policy.stepInterval),
                   "一轮还没发满 → 继续按基准步长")
    tb.expectEqual(closed.pixelsPerLine, nil, "途中（没停顿过）不结算换算")
    _ = closed.next(.init(canvasHeightPx: viewportH + 400, viewportHeightPx: viewportH))
    _ = closed.next(.init(canvasHeightPx: viewportH + 600, viewportHeightPx: viewportH))
    tb.expectEqual(closed.next(.init(canvasHeightPx: viewportH + 800, viewportHeightPx: viewportH)),
                   .wait(after: policy.pauseAfterBurst), "发满一轮 → 停顿等配准追上")
    tb.expectEqual(closed.pixelsPerLine, nil, "停顿那一拍还不结算（给在途帧落地的机会）")

    // 整轮停顿后结算：一轮 4×8=32 行、画布共涨 800px → 25px/行；
    // 目标位移 = 1000 × 1/4 = 250px → 250 / 25 = 10 行/步
    let closedMeasured = AutoScrollPlan.Feedback(canvasHeightPx: viewportH + 800,
                                                 viewportHeightPx: viewportH)
    tb.expectEqual(closed.next(closedMeasured), .scroll(lines: 10, after: policy.stepInterval),
                   "停顿后结算：实测 25px/行 + 1000px 帧高 → 目标 250px → 10 行/步")
    tb.expectClose(closed.pixelsPerLine ?? 0, 25, "lines→像素 = 800px / 32 行 = 25")

    // 失败：步长减半，恢复期间不直接跳回闭环目标
    tb.expectEqual(closed.next(.init(consecutiveFailures: 1, canvasHeightPx: viewportH + 800,
                                     viewportHeightPx: viewportH)),
                   .wait(after: policy.holdAfterFailure), "失败 → 停顿（步长减半）")
    tb.expectEqual(closed.lines, 5, "10 行失败 → 减半到 5 行")
    tb.expectEqual(closed.next(closedMeasured), .scroll(lines: 5, after: policy.stepInterval),
                   "退避中先按减半步长 5 行继续")
    for _ in 0..<(policy.burstSteps - 1) { _ = closed.next(closedMeasured) }
    tb.expectEqual(closed.next(closedMeasured), .wait(after: policy.pauseAfterBurst), "发满一轮 → 停顿")
    tb.expectEqual(closed.lines, 7, "一轮没失败：5 + recoveryStep 2 = 7（逐步回到闭环目标 10）")

    // 同一换算（25px/行）下更大选区：2000px 帧高 → 目标 500px → 20 行/步
    var bigViewport = AutoScrollPlan()
    for i in 0..<policy.burstSteps {
        _ = bigViewport.next(.init(canvasHeightPx: 2000 + i * 200, viewportHeightPx: 2000))
    }
    _ = bigViewport.next(.init(canvasHeightPx: 2000 + policy.burstSteps * 200, viewportHeightPx: 2000))
    tb.expectEqual(bigViewport.next(.init(canvasHeightPx: 2000 + policy.burstSteps * 200, viewportHeightPx: 2000)),
                   .scroll(lines: 20, after: policy.stepInterval),
                   "2000px 选区（同一 25px/行）→ 目标 500px → 20 行/步")
    // 超过最大步长时夹到 maxLines
    var cappedViewport = AutoScrollPlan()
    for i in 0..<policy.burstSteps {
        _ = cappedViewport.next(.init(canvasHeightPx: 4000 + i * 200, viewportHeightPx: 4000))
    }
    _ = cappedViewport.next(.init(canvasHeightPx: 4000 + policy.burstSteps * 200, viewportHeightPx: 4000))
    tb.expectEqual(cappedViewport.next(.init(canvasHeightPx: 4000 + policy.burstSteps * 200, viewportHeightPx: 4000)),
                   .scroll(lines: policy.maxLines, after: policy.stepInterval),
                   "4000px 选区目标 1000px（40 行）→ 夹到 maxLines")

    // ============================================================
    // MARK: - 步长夹取（参数被调歪也不越界）
    // ============================================================

    tb.expectEqual(policy.clampLines(0), policy.minLines, "0 行 → 夹到 minLines")
    tb.expectEqual(policy.clampLines(-5), policy.minLines, "负数 → 夹到 minLines")
    tb.expectEqual(policy.clampLines(9_999), policy.maxLines, "超大 → 夹到 maxLines")
    tb.expectEqual(policy.clampLines(policy.baseLines), policy.baseLines, "基准值原样返回")

    var weird = AutoScrollPolicy()
    weird.baseLines = 8
    weird.minLines = 10
    weird.maxLines = 4
    tb.expectEqual(weird.clampLines(8), 10, "min 比 base 大时以 min 为准")
    tb.expectEqual(weird.recoveryCap, 10, "recoveryCap 也不低于 minLines")

    // ============================================================
    // MARK: - 权限判定：没授权就不开始（第一次带系统弹窗，之后只开系统设置）
    // ============================================================

    tb.expectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: true, didPromptBefore: false),
                  .start, "已授权 → 直接开始")
    tb.expectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: true, didPromptBefore: true),
                  .start, "已授权（不管之前弹没弹过）→ 直接开始")
    tb.expectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: false, didPromptBefore: false),
                  .needsPermission(promptSystemDialog: true), "第一次没授权 → 弹系统授权引导")
    tb.expectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: false, didPromptBefore: true),
                  .needsPermission(promptSystemDialog: false), "之后再点 → 只打开系统设置页")

    // ============================================================
    // MARK: - 自动停止原因的中英文案（用户主动停 / 流程结束不提示）
    // ============================================================

    L10n.language = .simplifiedChinese
    tb.expect(AccessibilityLabels.autoScrollStopReason(.userRequested) == nil, "用户主动停：不提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.finished) == nil, "流程结束：不提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.reachedLimit)?.contains("最大长度") == true,
             "中文：到上限提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.alignmentRisk)?.contains("对齐") == true,
             "中文：对齐风险提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.tooManyFailures(4))?.contains("4") == true,
             "中文：连续失败提示带次数")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.cursorLeftSelection)?.contains("移出选区") == true,
             "中文：光标离开选区提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.noProgress(3))?.contains("3") == true,
             "中文：无进度提示带秒数")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.noProgress(3))?.contains("秒") == true,
             "中文：无进度提示按秒计（不是拍数）")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.noProgress(3))?.contains("滚到底") == true,
             "中文：无进度提示说明可能已滚到底")
    tb.expect(AccessibilityLabels.autoScrollPermissionNeeded().contains("辅助功能"),
             "中文：缺权限提示说清是辅助功能")
    tb.expectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: false), "自动滚动",
                  "中文：按钮未开始时是「自动滚动」")
    tb.expectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: true), "停止滚动",
                  "中文：按钮进行中是「停止滚动」")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: false), "Auto Scroll",
                  "英文：按钮未开始")
    tb.expectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: true), "Stop Scrolling",
                  "英文：按钮进行中")
    tb.expect(AccessibilityLabels.autoScrollPermissionNeeded().contains("Accessibility"),
             "英文：缺权限提示说清 Accessibility")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.reachedLimit)?.contains("Max length") == true,
             "英文：到上限提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.cursorLeftSelection)?.contains("selection") == true,
             "英文：光标离开选区提示")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.noProgress(3))?.contains("bottom") == true,
             "英文：无进度提示说明可能已滚到底")
    tb.expect(AccessibilityLabels.autoScrollStopReason(.noProgress(3))?.contains("3s") == true,
             "英文：无进度提示按秒计（3s）")
    L10n.language = .simplifiedChinese

    // ============================================================
    // MARK: - 事件落点：选区中心 → CGEvent 全局坐标（左上原点，y 向下）
    // ============================================================

    let screenHeight: CGFloat = 900
    // 主屏中部：Cocoa y 300...500（中点 400）→ CG y = 900 - 400 = 500
    let center = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 100, y: 300, width: 400, height: 200),
        primaryScreenHeight: screenHeight)
    tb.expectClose(center.x, 300, "落点 x = 选区中心 x")
    tb.expectClose(center.y, 500, "落点 y = 主屏高 - 选区中心 y")

    // 选区贴屏幕顶部（Cocoa maxY = 900）→ CG y 靠上（接近 0）
    let top = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 0, y: 800, width: 100, height: 100),
        primaryScreenHeight: screenHeight)
    tb.expectClose(top.y, 50, "贴顶选区的落点在屏幕上方")

    // 第二块屏（在主屏上方：Cocoa y 900...1200）→ CG y 为负，仍然是同一条全局轴
    let above = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 200, y: 900, width: 100, height: 200),
        primaryScreenHeight: screenHeight)
    tb.expectClose(above.y, -100, "上方的第二块屏：y 变为负值（同一坐标系）")
    tb.expectClose(above.x, 250, "x 不受 y 翻转影响")

    // 落点必须严格在选区内部（滚动事件才会命中被拍的那个 App 的窗口）
    let selection = CGRect(x: 400, y: 200, width: 500, height: 300)
    let inside = AutoScrollGeometry.eventLocation(forCocoaGlobalRect: selection,
                                                  primaryScreenHeight: screenHeight)
    let flippedRect = CGRect(x: selection.minX,
                             y: screenHeight - selection.maxY,
                             width: selection.width, height: selection.height)
    tb.expect(flippedRect.contains(inside), "翻转后的落点仍落在选区内部")
    let eventRect = AutoScrollGeometry.eventRect(forCocoaGlobalRect: selection,
                                                 primaryScreenHeight: screenHeight)
    tb.expectEqual(eventRect, flippedRect, "选区矩形换算到 CG 坐标与翻转后的矩形一致")
    tb.expect(eventRect.contains(inside), "换算后的选区矩形包含事件落点")
    tb.expect(!eventRect.contains(CGPoint(x: selection.minX - 1, y: inside.y)),
              "选区左侧 1pt 已在选区外（判断光标移出选区）")

    // ============================================================
    // MARK: - 功能开关（默认隐藏，后台可配置） + 隐藏布局/无障碍
    // ============================================================

    let suiteName = "AutoScrollFeatureTests.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defaults.removePersistentDomain(forName: suiteName)
        tb.expect(AutoScrollFeature.isEnabled(defaults: defaults, environment: [:]),
                  "默认开启（预览面板显示自动滚动按钮）")
        AutoScrollFeature.setEnabled(false, defaults: defaults)
        tb.expect(!AutoScrollFeature.isEnabled(defaults: defaults, environment: [:]),
                  "defaults 关闭后隐藏按钮")
        tb.expect(AutoScrollFeature.isEnabled(defaults: defaults, environment: ["TSHOT_AUTO_SCROLL": "1"]),
                  "环境变量 1 覆盖开启")
        AutoScrollFeature.setEnabled(true, defaults: defaults)
        tb.expect(AutoScrollFeature.isEnabled(defaults: defaults, environment: [:]),
                  "defaults 开启后生效")
        tb.expect(!AutoScrollFeature.isEnabled(defaults: defaults, environment: ["TSHOT_AUTO_SCROLL": "0"]),
                  "环境变量 0 覆盖关闭")
        tb.expect(AutoScrollFeature.isEnabled(defaults: defaults, environment: ["TSHOT_AUTO_SCROLL": "TRUE"]),
                  "环境变量 true/大小写不敏感")
        tb.expect(!AutoScrollFeature.isEnabled(defaults: defaults, environment: ["TSHOT_AUTO_SCROLL": "off"]),
                  "环境变量 off = 关")
        // 纯函数调试钩子（显式 environment；不依赖 -D DEBUG 编译条件）
        tb.expectEqual(AutoScrollFeature.debugAutostartDelay(
            environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "1"]), 1,
            "debugAutostartDelay 解析环境变量")
        tb.expect(AutoScrollFeature.debugAutostartDelay(
            environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "-1"]) == nil,
            "debugAutostartDelay 负值忽略")
        tb.expect(AutoScrollFeature.debugAutostartDelay(environment: [:]) == nil,
                  "debugAutostartDelay 缺省 nil")
        tb.expectEqual(AutoScrollFeature.debugAutostopSeconds(
            environment: ["TSHOT_AUTO_SCROLL_SECONDS": "20"]), 20,
            "debugAutostopSeconds 解析正数")
        tb.expect(AutoScrollFeature.debugAutostopSeconds(
            environment: ["TSHOT_AUTO_SCROLL_SECONDS": "0"]) == nil,
            "debugAutostopSeconds 非正数忽略")
#if !DEBUG
        AutoScrollFeature.setEnabled(false, defaults: defaults)
        tb.expect(AutoScrollFeature.isEnabled(defaults: defaults),
                  "非 DEBUG 生产入口恒默认开启（忽略环境变量 / UserDefaults 调试键）")
#endif
        defaults.removePersistentDomain(forName: suiteName)
    } else {
        tb.expect(false, "创建独立 UserDefaults suite 失败")
    }

    // 调试钩子纯函数保留给测试（生产读取点由 #if DEBUG 包住；解析口径仍可单测）
    tb.expectEqual(AutoScrollFeature.debugAutostartDelay(
        environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "1"]), TimeInterval(1),
        "AUTOSTART=1 → 1 秒后自动开始")
    tb.expectEqual(AutoScrollFeature.debugAutostartDelay(
        environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": " 2.5 "]), TimeInterval(2.5),
        "AUTOSTART 支持空白与小数")
    tb.expectEqual(AutoScrollFeature.debugAutostartDelay(
        environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "0"]), TimeInterval(0),
        "AUTOSTART=0 → 立即自动开始")
    tb.expect(AutoScrollFeature.debugAutostartDelay(environment: [:]) == nil,
              "未设 AUTOSTART → 不自动开始")
    tb.expect(AutoScrollFeature.debugAutostartDelay(
        environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "-1"]) == nil,
        "AUTOSTART 负数 → 忽略")
    tb.expect(AutoScrollFeature.debugAutostartDelay(
        environment: ["TSHOT_AUTO_SCROLL_AUTOSTART": "abc"]) == nil,
        "AUTOSTART 非法值 → 忽略")
    tb.expectEqual(AutoScrollFeature.debugAutostopSeconds(
        environment: ["TSHOT_AUTO_SCROLL_SECONDS": "20"]), TimeInterval(20),
        "AUTOSTOP=20 → 跑 20 秒后自己停")
    tb.expect(AutoScrollFeature.debugAutostopSeconds(
        environment: ["TSHOT_AUTO_SCROLL_SECONDS": "0"]) == nil,
        "AUTOSTOP=0 → 不停")
    tb.expect(AutoScrollFeature.debugAutostopSeconds(
        environment: ["TSHOT_AUTO_SCROLL_SECONDS": "-3"]) == nil,
        "AUTOSTOP 负数 → 忽略")
    tb.expect(AutoScrollFeature.debugAutostopSeconds(environment: [:]) == nil,
              "未设 AUTOSTOP → 不自动停")

    let hiddenSize = LongCapturePreviewLayout.panelSize(showsAutoScroll: false)
    tb.expectEqual(hiddenSize.width, LongCapturePreviewLayout.panelSize.width, "隐藏自动滚动不改面板宽")
    tb.expectClose(hiddenSize.height, LongCapturePreviewLayout.panelSize.height - LongCapturePreviewLayout.autoScrollRowHeight,
                   "隐藏自动滚动的面板高 = 少一行自动滚动")
    let hiddenRects = LongCapturePreviewLayout.rects(in: CGRect(origin: .zero, size: hiddenSize), showsAutoScroll: false)
    tb.expectEqual(hiddenRects.autoScrollButton, .zero, "隐藏时自动滚动按钮为零矩形")
    tb.expectClose(hiddenRects.preview.height, 240, "隐藏自动滚动后预览视口仍 240 高")
    tb.expect(hiddenRects.status.minY > hiddenRects.finishButton.maxY, "状态行仍在按钮行上方")
    let hiddenItems = AccessibilityItems.previewItems(bounds: CGRect(origin: .zero, size: hiddenSize),
                                                      canFinish: false, statusText: "等待画面…",
                                                      warningText: nil, direction: nil,
                                                      showsAutoScroll: false)
    tb.expect(!hiddenItems.contains { $0.id == "preview.autoScroll" }, "隐藏时无障碍元素清单不含自动滚动")
    tb.expectEqual(hiddenItems.count, 7, "隐藏时：标题 + 方向 + 状态 + 4 个按钮 = 7 个元素")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 自动滚动决策 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 自动滚动决策 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
