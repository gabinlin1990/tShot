import Foundation

private let tb = TestBed("AutoScrollLoopTests.swift")

// 长截图「自动滚动」闭环仿真单测（虚拟时钟，不占屏、不需要真机）：
//
// 已有的 `AutoScrollPlanTests` 是开环的：手动喂零延迟、即时可见的 Feedback。
// 真机上反馈要经过「发滚轮 → 页面动（有生效延迟）→ 抓帧 → workQueue 配准（有耗时、可能失败）→
// makeSnapshot 把状态同步给 autoScrollQueue」，比滚动事件晚一两拍。这里把
// `AutoScrollPlan` + `CapturePacer` 放进同一条虚拟时间轴、首尾相接闭环运行：
//   tick 排期（autoScrollQueue）→ 发滚动 → 页面滚动（延迟生效）
//   → 抓帧（按 CapturePacer 间隔）→ 配准处理（串行、耗时、可失败）→ 画布长高
//   → 反馈发布（可滞后）→ 下一拍 tick 读到
//
// 覆盖：健康页面能滚到底并由「无进度」自动停；反馈滞后 / 配准慢 / 每行像素数不同仍收敛；
// 偶发一帧拼不上不会卡死（停一拍 → 减半步长试探 → 恢复基准步长）；连续拼不上及时停。

// MARK: - 虚拟世界

private struct ClosedLoopWorld {
    /// 选区（视口）像素高
    var viewportHeight: Int = 1600
    /// 可滚动文档总像素高
    var documentHeight: Int = 1600 * 12
    /// 1 行滚轮 ≈ 多少像素
    var pxPerLine: Double = 40
    /// 滚轮事件发出 → 页面位移生效的延迟（秒）
    var scrollDelay: TimeInterval = 0.02
    /// 一帧配准处理耗时（秒）
    var frameProcessDelay: TimeInterval = 0.045
    /// 画布更新 → 反馈对 autoScrollQueue 可见的额外滞后（秒）
    var feedbackPublishDelay: TimeInterval = 0
    /// 相邻两帧位移超过它 → 配准失败（重叠不够）
    var failShiftPx: Int = 1200
    /// 相邻两帧位移不超过它 → 当「没动」忽略（dHash 近似静止）
    var idleShiftPx: Int = 3
    var policy: AutoScrollPolicy = .default
    /// 强制这些帧号（从 0 起，含首帧）配准失败：模拟偶发拼不上
    var forcedFailFrames: Set<Int> = []
    /// 从这一帧起所有帧都失败：模拟一直拼不上
    var failFromFrame: Int? = nil
    /// 仿真时间上限（防死循环）
    var maxSimulatedTime: TimeInterval = 90
    /// 非 nil 时按这个种子给配准耗时 / 抓帧间隔 / 计时器加确定性抖动 + 偶发卡顿（属性测试用）；
    /// nil = 完全确定的理想时序（所有固定场景保持原样）
    var jitterSeed: UInt64? = nil
}

/// 确定性 64 位伪随机（SplitMix64）：同一种子 → 同一串数，CI 上可复现
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// 0..1 均匀分布
    mutating func unit() -> Double { Double(next() >> 11) / Double(UInt64.max >> 11) }
    /// low...high 均匀分布
    mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * unit() }
}

private struct ClosedLoopResult {
    var stopReason: AutoScrollStopReason?
    var endTime: TimeInterval = 0
    var canvasHeight = 0
    var scrollOffset = 0.0
    var reachedBottom = false
    var tickCount = 0
    var scrollTicks = 0
    var waitTicks = 0
    var waitWithFailures = 0
    var emittedLines = 0
    var capturedFrames = 0
    var appendedFrames = 0
    var failedFrames = 0
    var ignoredFrames = 0
    var maxFrameShift = 0
    var finalLines: Int32 = 0
    var linesEverDropped = false
    var timedOut = false
}

/// 事件驱动的离散仿真：每一步推进到下一个事件时刻，按固定顺序处理
/// 滚动生效 → 反馈可见 → 配准完成帧 → tick → 抓帧。
private final class ClosedLoopSimulator {
    let world: ClosedLoopWorld
    var plan: AutoScrollPlan
    var pacer = CapturePacer()
    let maxScroll: Double
    var now: TimeInterval = 0

    // 页面
    var scrollOffset = 0.0
    var pendingScrolls: [(at: TimeInterval, deltaPx: Double)] = []

    // 抓帧 / 配准（workQueue 串行）
    var nextCaptureAt: TimeInterval = 0.02
    var lastCaptureOffset: Double?
    var lastProcessedCaptureAt: TimeInterval?
    var frameCounter = 0
    var pendingFrames: [(index: Int, captureAt: TimeInterval, shiftPx: Int, readyAt: TimeInterval)] = []
    var workFreeAt: TimeInterval = 0

    // 画布与反馈
    var canvasHeight = 0
    var consecutiveFailures = 0
    var pendingFeedback: [(at: TimeInterval, feedback: AutoScrollPlan.Feedback)] = []
    var visibleFeedback = AutoScrollPlan.Feedback()

    // tick（autoScrollQueue）
    var nextTickAt: TimeInterval? = 0.15
    /// 抖动源（world.jitterSeed 非 nil 时启用）
    var rng: SplitMix64?

    var result = ClosedLoopResult()

    init(world: ClosedLoopWorld) {
        self.world = world
        self.plan = AutoScrollPlan(policy: world.policy)
        self.maxScroll = Double(max(0, world.documentHeight - world.viewportHeight))
        self.rng = world.jitterSeed.map { SplitMix64(seed: $0) }
    }

    func run() -> ClosedLoopResult {
        var iterations = 0
        while result.stopReason == nil, iterations < 200_000 {
            iterations += 1
            var next = Double.infinity
            if let s = pendingScrolls.first { next = min(next, s.at) }
            next = min(next, nextCaptureAt)
            if let f = pendingFrames.first { next = min(next, f.readyAt) }
            if let fb = pendingFeedback.first { next = min(next, fb.at) }
            if let t = nextTickAt { next = min(next, t) }
            guard next.isFinite else { break }
            now = max(now, next)
            if now > world.maxSimulatedTime { result.timedOut = true; break }

            while let s = pendingScrolls.first, s.at <= now + 1e-9 {
                pendingScrolls.removeFirst()
                scrollOffset = min(maxScroll, scrollOffset + s.deltaPx)
            }
            while let f = pendingFeedback.first, f.at <= now + 1e-9 {
                pendingFeedback.removeFirst()
                visibleFeedback = f.feedback
            }
            while let fr = pendingFrames.first, fr.readyAt <= now + 1e-9 {
                pendingFrames.removeFirst()
                process(fr)
            }
            if let t = nextTickAt, t <= now + 1e-9 {
                nextTickAt = nil
                tick()
            }
            if nextCaptureAt <= now + 1e-9 {
                capture()
            }
        }
        result.endTime = now
        result.canvasHeight = canvasHeight
        result.scrollOffset = scrollOffset
        result.reachedBottom = scrollOffset >= maxScroll - 0.5
        result.finalLines = plan.lines
        return result
    }

    private func capture() {
        // 帧间位移 = 这一帧和上一帧抓到的页面位置差（≈「快速对比」估到的位移）
        let shift = lastCaptureOffset.map { Int((scrollOffset - $0).rounded()) } ?? 0
        lastCaptureOffset = scrollOffset
        var processDelay = world.frameProcessDelay
        if var rng {
            processDelay *= rng.range(0.7, 1.3)
            self.rng = rng
        }
        let readyAt = max(now, workFreeAt) + processDelay
        workFreeAt = readyAt
        pendingFrames.append((frameCounter, now, shift, readyAt))
        frameCounter += 1
        result.capturedFrames += 1
        result.maxFrameShift = max(result.maxFrameShift, shift)
        if var rng {
            let jitter = rng.range(0.8, 1.2)
            // 偶发抓帧慢半拍（系统繁忙 / 抓屏超时）：约 4%
            let stall: TimeInterval = rng.unit() < 0.04 ? rng.range(0.06, 0.18) : 0
            self.rng = rng
            nextCaptureAt = now + pacer.interval * jitter + stall
        } else {
            nextCaptureAt = now + pacer.interval
        }
    }

    private func process(_ frame: (index: Int, captureAt: TimeInterval, shiftPx: Int, readyAt: TimeInterval)) {
        enum Kind { case started, appended, failed, ignored }
        let shift = frame.shiftPx
        let kind: Kind
        if canvasHeight == 0 {
            canvasHeight = world.viewportHeight
            consecutiveFailures = 0
            kind = .started
        } else if world.forcedFailFrames.contains(frame.index)
                    || (world.failFromFrame.map { frame.index >= $0 } ?? false)
                    || shift >= world.failShiftPx {
            consecutiveFailures += 1
            kind = .failed
            result.failedFrames += 1
        } else if shift <= world.idleShiftPx {
            kind = .ignored
            result.ignoredFrames += 1
        } else {
            canvasHeight += shift
            consecutiveFailures = 0
            kind = .appended
            result.appendedFrames += 1
        }
        // 反馈发布：控制器在 makeSnapshot 里把会话状态同步给 autoScrollQueue（可滞后）
        pendingFeedback.append((now + world.feedbackPublishDelay,
                                AutoScrollPlan.Feedback(consecutiveFailures: consecutiveFailures,
                                                        isAtLimit: false,
                                                        hasAlignmentRisk: false,
                                                        canvasHeightPx: canvasHeight,
                                                        viewportHeightPx: world.viewportHeight)))
        // 抓帧节奏适配：估到位移按位移比例，否则按结果（与控制器一致）
        let elapsed = lastProcessedCaptureAt.map { frame.captureAt - $0 } ?? CapturePacer.normal
        lastProcessedCaptureAt = frame.captureAt
        if kind != .started, shift > 0, world.viewportHeight > 0 {
            pacer.adapt(toShiftFraction: Double(shift) / Double(world.viewportHeight), elapsed: elapsed)
        } else if kind == .ignored {
            pacer.adapt(to: .ignored)
        } else if kind == .failed {
            pacer.adapt(to: .failed(.insufficientOverlap))
        }
    }

    /// 计时器 leeway 抖动（0~10ms，对应控制器 schedule 的 leeway）；无抖动源时为 0
    private func nextTimerJitter() -> TimeInterval {
        guard var rng else { return 0 }
        let jitter = rng.range(0, 0.01)
        self.rng = rng
        return jitter
    }

    private func tick() {
        result.tickCount += 1
        let linesBefore = plan.lines
        let action = plan.next(visibleFeedback)
        if plan.lines < linesBefore { result.linesEverDropped = true }
        switch action {
        case .scroll(let lines, let after):
            result.scrollTicks += 1
            result.emittedLines += Int(lines)
            pendingScrolls.append((now + world.scrollDelay, Double(lines) * world.pxPerLine))
            nextTickAt = now + after + nextTimerJitter()
        case .wait(let after):
            result.waitTicks += 1
            if visibleFeedback.consecutiveFailures > 0 { result.waitWithFailures += 1 }
            nextTickAt = now + after + nextTimerJitter()
        case .stop(let reason):
            result.stopReason = reason
        }
    }
}

private func runLoop(_ world: ClosedLoopWorld) -> ClosedLoopResult {
    ClosedLoopSimulator(world: world).run()
}

private func isNoProgress(_ reason: AutoScrollStopReason?) -> Bool {
    if case .noProgress = reason { return true }
    return false
}

private func isTooManyFailures(_ reason: AutoScrollStopReason?) -> Bool {
    if case .tooManyFailures = reason { return true }
    return false
}

func runAutoScrollLoopTests() -> Int {
    tb.failures = 0
    tb.checks = 0
    let policy = AutoScrollPolicy.default

    // ============================================================
    // MARK: - 健康页面：闭环一路滚到底，由「无进度」自动停
    // ============================================================

    let healthyWorld = ClosedLoopWorld()
    let healthy = runLoop(healthyWorld)
    tb.expect(isNoProgress(healthy.stopReason),
              "健康页面：停了也应该是 .noProgress，实际 \(String(describing: healthy.stopReason))")
    tb.expect(healthy.reachedBottom, "健康页面：仿真结束时页面已滚到底")
    tb.expect(!healthy.timedOut, "健康页面：不会跑到仿真时间上限")
    tb.expectEqual(healthy.failedFrames, 0, "健康页面：一帧都不该拼不上")
    let targetLines = Int32((Double(healthyWorld.viewportHeight) * policy.targetShiftFraction
        / healthyWorld.pxPerLine).rounded())
    tb.expect(abs(healthy.finalLines - targetLines) <= 2,
              "健康页面：闭环步长收敛到目标 \(targetLines) 行附近（实际 \(healthy.finalLines)）")
    tb.expect(!healthy.linesEverDropped, "健康页面：步长从未被减半")
    tb.expectEqual(healthy.waitWithFailures, 0, "健康页面：没有一次失败停顿")
    tb.expect(healthy.tickCount > 20, "健康页面：确实跑了足够多拍（\(healthy.tickCount)）")
    tb.expect(healthy.scrollTicks > 20, "健康页面：确实发了足够多滚动（\(healthy.scrollTicks)）")
    tb.expect(healthy.endTime > 3, "健康页面：不是一上来就误停（\(healthy.endTime)s）")
    tb.expect(healthy.endTime < 30, "健康页面：在合理时间内完成（\(healthy.endTime)s）")
    tb.expect(healthy.canvasHeight >= healthyWorld.documentHeight - healthyWorld.viewportHeight,
              "健康页面：画布至少覆盖文档除首屏外的生长（\(healthy.canvasHeight)/\(healthyWorld.documentHeight)）")
    tb.expect(healthy.canvasHeight <= healthyWorld.documentHeight,
              "健康页面：画布不会超过文档总高（\(healthy.canvasHeight)/\(healthyWorld.documentHeight)）")

    // ============================================================
    // MARK: - 反馈滞后 / 配准慢：仍能跑完，不误停、不降步长
    // ============================================================

    var lagCases: [(name: String, world: ClosedLoopWorld)] = []
    for lag in [0.0, 0.06, 0.12, 0.25] {
        for process in [0.045, 0.08] {
            var w = ClosedLoopWorld()
            w.feedbackPublishDelay = lag
            w.frameProcessDelay = process
            lagCases.append(("反馈滞后 \(Int(lag * 1000))ms + 配准 \(Int(process * 1000))ms", w))
        }
    }
    for (name, w) in lagCases {
        let r = runLoop(w)
        tb.expect(isNoProgress(r.stopReason), "\(name)：应跑到无进度自动停，实际 \(String(describing: r.stopReason))")
        tb.expect(r.reachedBottom, "\(name)：应滚到底")
        tb.expect(!r.timedOut, "\(name)：不应超时")
        tb.expectEqual(r.failedFrames, 0, "\(name)：不该出现失败帧")
        tb.expect(r.finalLines >= policy.minLines && r.finalLines <= policy.maxLines,
                  "\(name)：步长夹在上下限内（实际 \(r.finalLines)）")
        tb.expect(r.endTime < 40, "\(name)：时间不应失控（\(r.endTime)s）")
    }

    // ============================================================
    // MARK: - 每行滚多少像素不同（不同 App 的滚轮灵敏度）：仍能跑完
    // ============================================================

    for pxPerLine in [20.0, 40.0, 60.0] {
        var w = ClosedLoopWorld()
        w.pxPerLine = pxPerLine
        let r = runLoop(w)
        tb.expect(isNoProgress(r.stopReason), "pxPerLine=\(Int(pxPerLine))：应无进度停，实际 \(String(describing: r.stopReason))")
        tb.expect(r.reachedBottom, "pxPerLine=\(Int(pxPerLine))：应滚到底")
        tb.expectEqual(r.failedFrames, 0, "pxPerLine=\(Int(pxPerLine))：不应拼不上")
        let target = (Double(w.viewportHeight) * policy.targetShiftFraction / pxPerLine).rounded()
        tb.expect(abs(Double(r.finalLines) - target) <= max(2, target * 0.25),
                  "pxPerLine=\(Int(pxPerLine))：闭环步长接近目标 \(Int(target)) 行（实际 \(r.finalLines)）")
    }

    // ============================================================
    // MARK: - 短页面（只有 2 屏可滚）：很快由无进度停在底部
    // ============================================================

    var shortWorld = ClosedLoopWorld()
    shortWorld.documentHeight = shortWorld.viewportHeight * 3
    let short = runLoop(shortWorld)
    tb.expect(isNoProgress(short.stopReason), "短页面：应无进度停，实际 \(String(describing: short.stopReason))")
    tb.expect(short.reachedBottom, "短页面：应滚到底")
    tb.expectEqual(short.failedFrames, 0, "短页面：不应拼不上")
    tb.expect(short.endTime < 10, "短页面：应在短时间内停（\(short.endTime)s）")

    // ============================================================
    // MARK: - 偶发单帧拼不上：不卡死（回归：曾会一直等失败清零 → 无进度误停在中途）
    // ============================================================

    var singleFailureCases: [(String, ClosedLoopWorld)] = []
    for frame in [5, 10, 15, 20, 25, 30, 35, 40] {
        var w = ClosedLoopWorld()
        w.forcedFailFrames = [frame]
        singleFailureCases.append(("失败帧 \(frame) / 无滞后", w))
        var lagged = w
        lagged.feedbackPublishDelay = 0.12
        singleFailureCases.append(("失败帧 \(frame) / 滞后 120ms", lagged))
    }
    for (name, w) in singleFailureCases {
        let r = runLoop(w)
        tb.expect(isNoProgress(r.stopReason), "\(name)：应滚到底后无进度停，实际 \(String(describing: r.stopReason))")
        tb.expect(r.reachedBottom, "\(name)：不能被一次失败卡在中途（偏移 \(Int(r.scrollOffset))/\(Int(Double(w.documentHeight - w.viewportHeight)))）")
        tb.expect(!r.timedOut, "\(name)：不应超时")
        tb.expectEqual(r.failedFrames, 1, "\(name)：只应失败强制的那一帧")
        tb.expect(r.finalLines >= policy.baseLines && r.finalLines <= policy.maxLines,
                  "\(name)：恢复后步长回到基准以上（实际 \(r.finalLines)）")
    }

    // 偶发两次（隔得开）：中间能正常恢复并继续滚到底
    var twoFailures = ClosedLoopWorld()
    twoFailures.forcedFailFrames = [5, 40]
    twoFailures.feedbackPublishDelay = 0.12
    let two = runLoop(twoFailures)
    tb.expect(isNoProgress(two.stopReason), "两次偶发失败：应无进度停，实际 \(String(describing: two.stopReason))")
    tb.expect(two.reachedBottom, "两次偶发失败：应仍滚到底")
    tb.expectEqual(two.failedFrames, 2, "两次偶发失败：只失败强制的那两帧")
    tb.expect(two.finalLines >= policy.baseLines && two.finalLines <= policy.maxLines,
              "两次偶发失败：最后步长恢复到基准以上（实际 \(two.finalLines)）")

    // ============================================================
    // MARK: - 连续拼不上：到阈值就停（tooManyFailures），不空转到无进度
    // ============================================================

    for lag in [0.0, 0.2] {
        var w = ClosedLoopWorld()
        w.failFromFrame = 10
        w.feedbackPublishDelay = lag
        let r = runLoop(w)
        tb.expect(isTooManyFailures(r.stopReason),
                  "连续失败（滞后 \(Int(lag * 1000))ms）：应停在 tooManyFailures，实际 \(String(describing: r.stopReason))")
        tb.expect(!r.reachedBottom, "连续失败：不应装成滚到底")
        tb.expect(r.failedFrames >= policy.failureStopThreshold, "连续失败：失败帧数达到阈值才停")
        tb.expect(r.endTime < 6, "连续失败：应及时停，不空转（\(r.endTime)s）")
        tb.expect(!r.timedOut, "连续失败：不应超时")
    }

    // ============================================================
    // MARK: - 随机世界属性测试（确定性种子：抖动 + 偶发卡顿 + 随机尺寸/参数）
    // ============================================================

    // 每个种子生成一个世界：视口 800~1600px、文档 3~10 屏、每行 15~60px、
    // 反馈滞后 0~200ms、配准 30~100ms，再叠上计时器 leeway / 抓帧间隔 / 配准耗时抖动与偶发卡顿。
    // 断言不变量：不超时；最终停在 noProgress 且**必须真的滚到了底**（旧 bug 就是没到底却报 noProgress）；
    // 画布覆盖文档；步长在 [minLines, maxLines] 内。
    for seed in UInt64(1)...24 {
        var rng = SplitMix64(seed: seed)
        var w = ClosedLoopWorld()
        w.viewportHeight = Int(rng.range(800, 1600).rounded())
        w.documentHeight = w.viewportHeight * Int(rng.range(3, 10).rounded())
        w.pxPerLine = rng.range(15, 60)
        w.scrollDelay = rng.range(0.01, 0.04)
        w.frameProcessDelay = rng.range(0.03, 0.10)
        w.feedbackPublishDelay = rng.range(0, 0.20)
        w.failShiftPx = Int(Double(w.viewportHeight) * 0.75)
        w.jitterSeed = seed
        let r = runLoop(w)
        let tag = "随机世界 seed=\(seed) vh=\(w.viewportHeight) doc=\(w.documentHeight) pxLine=\(Int(w.pxPerLine)) lag=\(Int(w.feedbackPublishDelay * 1000))ms"
        tb.expect(!r.timedOut, "\(tag)：不应超时（t=\(r.endTime)）")
        tb.expect(isNoProgress(r.stopReason), "\(tag)：应无进度停，实际 \(String(describing: r.stopReason))")
        tb.expect(r.reachedBottom, "\(tag)：报无进度就必须真的滚到底（偏移 \(Int(r.scrollOffset))/\(Int(Double(w.documentHeight - w.viewportHeight)))）")
        if r.failedFrames == 0 {
            tb.expect(r.canvasHeight >= w.documentHeight - w.viewportHeight,
                      "\(tag)：无失败帧时画布覆盖文档（\(r.canvasHeight)/\(w.documentHeight)）")
        } else {
            // 失败帧按设计会留缺口（不猜位移），只要求画布确实长起来了
            tb.expect(r.canvasHeight > w.viewportHeight, "\(tag)：有失败帧但画布仍在增长（\(r.canvasHeight)）")
        }
        tb.expect(r.finalLines >= policy.minLines && r.finalLines <= policy.maxLines,
                  "\(tag)：步长夹在上下限内（\(r.finalLines)）")
    }

    // ============================================================
    // MARK: - 参数扫掠：默认附近稳健区 + 过密节拍的兜底行为
    // ============================================================

    // 苛刻世界：反馈滞后 150ms + 配准 80ms + 每行 50px + 抖动。
    // - stepInterval 0.07 / 0.12（默认及更慢）属稳健区：各 holdAfterFailure × burstSteps 都应滚到底后无进度停
    //   （允许偶发失败帧，但失败后要能恢复继续滚）；
    // - stepInterval 0.05（比抓帧/配准周期还密）：不要求成功，但只允许「到底无进度停」或「及时 tooManyFailures 收工」，
    //   不允许卡住 / 超时 / 没到底却报无进度（实测 0.05 下多拍滚动会叠进同一帧 → 连续拼不上，靠阈值兜底）。
    var sweepStable = 0
    var sweepDegraded = 0
    for stepInterval in [0.05, 0.07, 0.12] {
        for holdAfterFailure in [0.5, 0.9] {
            for burstSteps in [3, 4, 6] {
                var p = AutoScrollPolicy()
                p.stepInterval = stepInterval
                p.holdAfterFailure = holdAfterFailure
                p.burstSteps = burstSteps
                var w = ClosedLoopWorld()
                w.feedbackPublishDelay = 0.15
                w.frameProcessDelay = 0.08
                w.pxPerLine = 50
                w.policy = p
                w.jitterSeed = 1000 &+ UInt64(sweepStable + sweepDegraded)
                let r = runLoop(w)
                let tag = "扫掠 step=\(stepInterval) hold=\(holdAfterFailure) burst=\(burstSteps)"
                tb.expect(!r.timedOut, "\(tag)：不应超时")
                tb.expect(r.finalLines >= p.minLines && r.finalLines <= p.maxLines,
                          "\(tag)：步长夹在上下限内（\(r.finalLines)）")
                if isNoProgress(r.stopReason) {
                    tb.expect(r.reachedBottom, "\(tag)：报无进度就必须真的滚到底")
                } else {
                    tb.expect(isTooManyFailures(r.stopReason),
                              "\(tag)：只允许无进度 / 连续失败两种收工原因（实际 \(String(describing: r.stopReason))）")
                }
                if stepInterval >= 0.07 {
                    tb.expect(isNoProgress(r.stopReason), "\(tag)（稳健区）：应无进度停，实际 \(String(describing: r.stopReason))")
                    tb.expect(r.reachedBottom, "\(tag)（稳健区）：应滚到底")
                    sweepStable += 1
                } else {
                    sweepDegraded += 1
                }
            }
        }
    }
    tb.expectEqual(sweepStable, 12, "稳健区扫掠 2×2×3 = 12 档")
    tb.expectEqual(sweepDegraded, 6, "过密节拍（0.05）兜底行为扫掠 1×2×3 = 6 档")

    // ============================================================
    // MARK: - 可选：真机遥测拟合出的世界回灌仿真（`analyze.py --world-out`）
    // ============================================================
    // 平时不设 TSHOT_WORLD_JSON → 0 条断言（CI / docs 计数不变）。
    // 设了就把真机实测的选区高 / 每行像素 / 反馈滞后 / 文档高灌进同一个仿真跑一轮。
    if let path = ProcessInfo.processInfo.environment["TSHOT_WORLD_JSON"],
       let data = FileManager.default.contents(atPath: path),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        var w = ClosedLoopWorld()
        if let vh = obj["viewportHeightPx"] as? Int, vh > 100 { w.viewportHeight = vh }
        if let px = obj["pixelsPerLine"] as? Double, px > 1 { w.pxPerLine = px }
        if let lag = obj["feedbackLagMs"] as? Double, lag >= 0 { w.feedbackPublishDelay = lag / 1000 }
        if let doc = obj["documentHeightPx"] as? Int, doc > w.viewportHeight * 2 { w.documentHeight = doc }
        w.failShiftPx = Int(Double(w.viewportHeight) * 0.75)
        let r = runLoop(w)
        let tag = "实测世界回灌（vh=\(w.viewportHeight) px/行=\(Int(w.pxPerLine)) lag=\(Int(w.feedbackPublishDelay * 1000))ms doc=\(w.documentHeight)）"
        tb.expect(!r.timedOut, "\(tag)：不应超时")
        tb.expect(isNoProgress(r.stopReason) || isTooManyFailures(r.stopReason),
                  "\(tag)：应正常收工（实际 \(String(describing: r.stopReason))）")
        if isNoProgress(r.stopReason) {
            tb.expect(r.reachedBottom, "\(tag)：报无进度就必须真的滚到底")
        }
        tb.expect(r.finalLines >= policy.minLines && r.finalLines <= policy.maxLines,
                  "\(tag)：步长夹在上下限内（\(r.finalLines)）")
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 自动滚动闭环仿真 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 自动滚动闭环仿真 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
