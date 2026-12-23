import CoreGraphics
import Foundation

// 长截图「自动滚动」的纯逻辑单测：步长 / 节奏 / 失败自适应 / 自动停止 / 权限判定 / 事件坐标
private var asFailures = 0
private var asChecks = 0

private func asExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    asChecks += 1
    if !condition {
        asFailures += 1
        print("  ✗ AutoScrollPlanTests.swift:\(line)  \(message)")
    }
}

private func asExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    asChecks += 1
    if actual != expected {
        asFailures += 1
        print("  ✗ AutoScrollPlanTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

private func asExpectClose(_ actual: Double, _ expected: Double, _ message: String,
                           line: Int = #line) {
    asChecks += 1
    if abs(actual - expected) > 0.000_001 {
        asFailures += 1
        print("  ✗ AutoScrollPlanTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

private func asExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String,
                           line: Int = #line) {
    asExpectClose(Double(actual), Double(expected), message, line: line)
}

func runAutoScrollPlanTests() -> Int {
    asFailures = 0
    asChecks = 0

    let healthy = AutoScrollPlan.Feedback()

    // ============================================================
    // MARK: - 节奏常量：都是合理值（不会 0 间隔空转 / 步长越界）
    // ============================================================

    let policy = AutoScrollPolicy.default
    asExpect(policy.minLines >= 1, "最小步长至少 1 行")
    asExpect(policy.minLines <= policy.baseLines, "最小步长不超过基准步长")
    asExpect(policy.baseLines <= policy.maxLines, "基准步长不超过最大步长")
    asExpect(policy.burstSteps >= 1, "一轮至少 1 步")
    asExpect(policy.stepInterval > 0, "步间隔为正")
    asExpect(policy.pauseAfterBurst > policy.stepInterval, "一轮之后的停顿比步间隔长（让配准追上）")
    asExpect(policy.holdAfterFailure > policy.stepInterval, "拼不上时停得更久")
    asExpect(policy.failureStopThreshold >= 2, "连续失败阈值至少 2")
    asExpect(policy.recoveryStep >= 0, "步长恢复增量非负")

    // ============================================================
    // MARK: - 正常节奏：连续几步小步滚动 → 停顿一下 → 继续
    // ============================================================

    var plan = AutoScrollPlan()
    asExpectEqual(plan.lines, policy.baseLines, "初始步长 = 基准步长")
    asExpectEqual(plan.totalSteps, 0, "初始还没发过")

    for step in 1...policy.burstSteps {
        let action = plan.next(healthy)
        asExpectEqual(action, .scroll(lines: policy.baseLines, after: policy.stepInterval),
                      "第 \(step) 步：按基准步长滚一小步")
        asExpectEqual(plan.totalSteps, step, "totalSteps 跟着累加")
    }
    // 一轮发满 → 停顿（不发事件），停顿时间 = pauseAfterBurst
    asExpectEqual(plan.next(healthy), .wait(after: policy.pauseAfterBurst), "一轮之后停顿等配准")
    asExpectEqual(plan.stepsInBurst, 0, "停顿后这一轮清零")
    asExpectEqual(plan.totalSteps, policy.burstSteps, "停顿那一拍不算一步")
    // 停顿结束后继续下一轮
    asExpectEqual(plan.next(healthy), .scroll(lines: policy.baseLines, after: policy.stepInterval),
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
    asExpect(!stopped, "画面正常时不该自动停止")
    asExpect(!outOfRange, "步长始终夹在 minLines...maxLines")
    asExpect(longRun.totalSteps > 0, "长跑确实发过步")

    // ============================================================
    // MARK: - 连续失败：先放慢（步长减半 + 停久一点），不是立刻停
    // ============================================================

    var failing = AutoScrollPlan()
    _ = failing.next(healthy)
    _ = failing.next(healthy)
    asExpectEqual(failing.stepsInBurst, 2, "先正常发了两步")
    asExpectEqual(failing.next(.init(consecutiveFailures: 1)), .wait(after: policy.holdAfterFailure),
                  "上一帧没拼上 → 这一拍不发事件，停顿更久")
    asExpectEqual(failing.stepsInBurst, 0, "失败后这一轮作废")
    asExpectEqual(failing.lines, policy.baseLines / 2, "失败一次步长减半")
    asExpectEqual(failing.next(healthy), .scroll(lines: policy.baseLines / 2, after: policy.stepInterval),
                  "恢复后用更小的步长继续")

    asExpectEqual(failing.next(.init(consecutiveFailures: 1)), .wait(after: policy.holdAfterFailure),
                  "再失败一次：继续停")
    asExpectEqual(failing.lines, max(policy.minLines, policy.baseLines / 4), "步长再减半")

    // 继续失败：步长不会掉到 minLines 以下，也不会提前停
    for _ in 0..<(policy.failureStopThreshold - 1) {
        let action = failing.next(.init(consecutiveFailures: 1))
        asExpectEqual(action, .wait(after: policy.holdAfterFailure), "没到阈值只停顿不停止")
        asExpect(failing.lines >= policy.minLines, "步长不低于 minLines")
    }

    // ============================================================
    // MARK: - 连续失败到阈值 → 自动停止
    // ============================================================

    var givingUp = AutoScrollPlan()
    _ = givingUp.next(healthy)
    let threshold = policy.failureStopThreshold
    asExpectEqual(givingUp.next(.init(consecutiveFailures: threshold)),
                  .stop(.tooManyFailures(threshold)), "连续失败到阈值 → 自动停止")
    asExpectEqual(givingUp.next(.init(consecutiveFailures: threshold + 3)),
                  .stop(.tooManyFailures(threshold + 3)), "再多失败几次仍然是停止")

    // ============================================================
    // MARK: - 到长度上限 / 对齐有歧义 → 直接停止（优先于失败）
    // ============================================================

    var atLimit = AutoScrollPlan()
    asExpectEqual(atLimit.next(.init(consecutiveFailures: 0, isAtLimit: true)),
                  .stop(.reachedLimit), "到最大长度上限 → 停止")
    asExpectEqual(atLimit.next(.init(consecutiveFailures: threshold, isAtLimit: true)),
                  .stop(.reachedLimit), "到上限优先于失败计数")
    asExpectEqual(atLimit.totalSteps, 0, "停止那一拍不再计数")

    var risky = AutoScrollPlan()
    asExpectEqual(risky.next(.init(consecutiveFailures: 1, hasAlignmentRisk: true)),
                  .stop(.alignmentRisk), "对齐有歧义 → 停止，不再滚")
    asExpectEqual(risky.next(.init(isAtLimit: true, hasAlignmentRisk: true)),
                  .stop(.reachedLimit), "上限判断在前")

    // ============================================================
    // MARK: - 步长恢复：每完成一轮不失败的滚动，慢慢回到基准步长
    // ============================================================

    var recovering = AutoScrollPlan()
    _ = recovering.next(.init(consecutiveFailures: 1))   // lines → 4
    asExpectEqual(recovering.lines, policy.baseLines / 2, "先掉到一半")
    _ = recovering.next(.init(consecutiveFailures: 1))   // lines → 2（minLines）
    asExpectEqual(recovering.lines, policy.minLines, "再掉到 minLines")
    // 跑完整的一轮（burstSteps 步 + 1 拍停顿）→ 步长 +recoveryStep
    for _ in 0..<policy.burstSteps { _ = recovering.next(healthy) }
    _ = recovering.next(healthy)
    asExpectEqual(recovering.lines, policy.minLines + policy.recoveryStep, "一轮没失败：步长回升一档")
    // 再多跑几轮，最多回到基准，不会超过
    for _ in 0..<(policy.burstSteps + 1) * 20 {
        _ = recovering.next(healthy)
        asExpect(recovering.lines <= policy.recoveryCap, "恢复不超过 recoveryCap")
    }
    asExpectEqual(recovering.lines, policy.recoveryCap, "多轮之后回到基准步长")

    // ============================================================
    // MARK: - 步长夹取（参数被调歪也不越界）
    // ============================================================

    asExpectEqual(policy.clampLines(0), policy.minLines, "0 行 → 夹到 minLines")
    asExpectEqual(policy.clampLines(-5), policy.minLines, "负数 → 夹到 minLines")
    asExpectEqual(policy.clampLines(9_999), policy.maxLines, "超大 → 夹到 maxLines")
    asExpectEqual(policy.clampLines(policy.baseLines), policy.baseLines, "基准值原样返回")

    var weird = AutoScrollPolicy()
    weird.baseLines = 8
    weird.minLines = 10
    weird.maxLines = 4
    asExpectEqual(weird.clampLines(8), 10, "min 比 base 大时以 min 为准")
    asExpectEqual(weird.recoveryCap, 10, "recoveryCap 也不低于 minLines")

    // ============================================================
    // MARK: - 权限判定：没授权就不开始（第一次带系统弹窗，之后只开系统设置）
    // ============================================================

    asExpectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: true, didPromptBefore: false),
                  .start, "已授权 → 直接开始")
    asExpectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: true, didPromptBefore: true),
                  .start, "已授权（不管之前弹没弹过）→ 直接开始")
    asExpectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: false, didPromptBefore: false),
                  .needsPermission(promptSystemDialog: true), "第一次没授权 → 弹系统授权引导")
    asExpectEqual(AutoScrollStartOutcome.resolve(isAccessibilityTrusted: false, didPromptBefore: true),
                  .needsPermission(promptSystemDialog: false), "之后再点 → 只打开系统设置页")

    // ============================================================
    // MARK: - 自动停止原因的中英文案（用户主动停 / 流程结束不提示）
    // ============================================================

    L10n.language = .simplifiedChinese
    asExpect(AccessibilityLabels.autoScrollStopReason(.userRequested) == nil, "用户主动停：不提示")
    asExpect(AccessibilityLabels.autoScrollStopReason(.finished) == nil, "流程结束：不提示")
    asExpect(AccessibilityLabels.autoScrollStopReason(.reachedLimit)?.contains("最大长度") == true,
             "中文：到上限提示")
    asExpect(AccessibilityLabels.autoScrollStopReason(.alignmentRisk)?.contains("对齐") == true,
             "中文：对齐风险提示")
    asExpect(AccessibilityLabels.autoScrollStopReason(.tooManyFailures(4))?.contains("4") == true,
             "中文：连续失败提示带次数")
    asExpect(AccessibilityLabels.autoScrollPermissionNeeded().contains("辅助功能"),
             "中文：缺权限提示说清是辅助功能")
    asExpectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: false), "自动滚动",
                  "中文：按钮未开始时是「自动滚动」")
    asExpectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: true), "停止滚动",
                  "中文：按钮进行中是「停止滚动」")

    L10n.language = .english
    asExpectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: false), "Auto Scroll",
                  "英文：按钮未开始")
    asExpectEqual(AccessibilityLabels.previewAutoScrollButton(isScrolling: true), "Stop Scrolling",
                  "英文：按钮进行中")
    asExpect(AccessibilityLabels.autoScrollPermissionNeeded().contains("Accessibility"),
             "英文：缺权限提示说清 Accessibility")
    asExpect(AccessibilityLabels.autoScrollStopReason(.reachedLimit)?.contains("Max length") == true,
             "英文：到上限提示")
    L10n.language = .simplifiedChinese

    // ============================================================
    // MARK: - 事件落点：选区中心 → CGEvent 全局坐标（左上原点，y 向下）
    // ============================================================

    let screenHeight: CGFloat = 900
    // 主屏中部：Cocoa y 300...500（中点 400）→ CG y = 900 - 400 = 500
    let center = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 100, y: 300, width: 400, height: 200),
        primaryScreenHeight: screenHeight)
    asExpectClose(center.x, 300, "落点 x = 选区中心 x")
    asExpectClose(center.y, 500, "落点 y = 主屏高 - 选区中心 y")

    // 选区贴屏幕顶部（Cocoa maxY = 900）→ CG y 靠上（接近 0）
    let top = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 0, y: 800, width: 100, height: 100),
        primaryScreenHeight: screenHeight)
    asExpectClose(top.y, 50, "贴顶选区的落点在屏幕上方")

    // 第二块屏（在主屏上方：Cocoa y 900...1200）→ CG y 为负，仍然是同一条全局轴
    let above = AutoScrollGeometry.eventLocation(
        forCocoaGlobalRect: CGRect(x: 200, y: 900, width: 100, height: 200),
        primaryScreenHeight: screenHeight)
    asExpectClose(above.y, -100, "上方的第二块屏：y 变为负值（同一坐标系）")
    asExpectClose(above.x, 250, "x 不受 y 翻转影响")

    // 落点必须严格在选区内部（滚动事件才会命中被拍的那个 App 的窗口）
    let selection = CGRect(x: 400, y: 200, width: 500, height: 300)
    let inside = AutoScrollGeometry.eventLocation(forCocoaGlobalRect: selection,
                                                  primaryScreenHeight: screenHeight)
    let flippedRect = CGRect(x: selection.minX,
                             y: screenHeight - selection.maxY,
                             width: selection.width, height: selection.height)
    asExpect(flippedRect.contains(inside), "翻转后的落点仍落在选区内部")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if asFailures == 0 {
        print("✅ 自动滚动决策 \(asChecks) 项断言全部通过")
    } else {
        print("❌ 自动滚动决策 \(asFailures)/\(asChecks) 项断言失败")
    }
    return asFailures
}
