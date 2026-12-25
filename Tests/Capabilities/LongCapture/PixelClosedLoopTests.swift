import Foundation

private let tb = TestBed("PixelClosedLoopTests.swift")

// 像素级闭环测试：不是「阈值世界」的近真仿真，而是把真实配准接进自动滚动闭环——
// 合成长页面（确定性纹理）→ 按虚拟时钟抓「视口大小的帧」→ 真 `LongCaptureSession.add` 配准拼接
// → 真 `AutoScrollPlan` 按真实结果（拼上 / 拼不上 / 画布高度）决定滚多少 → 页面按每行像素滚动。
// 覆盖：真实配准算出的位移能被策略的实测换算对齐、一路滚到底由无进度停、全程不误报失败。

private func makePage(width: Int, height: Int) -> PixelBuffer {
    // 每行一个确定性指纹：行号编码 + 伪随机字符纹理（保证上下行都有梯度、ZNCC 能对齐）
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var seed: UInt32 = 0x1234_5678
    for y in 0..<height {
        seed = seed &* 1664525 &+ 1013904223 &+ UInt32(truncatingIfNeeded: y &* 2654435761)
        for x in 0..<width {
            seed = seed &* 1664525 &+ 1013904223
            let text = (seed >> 24) < 190   // ~75% 有纹理的「字」
            let bar = (y % 24) == 0 && x < 8 ? 255 : 0   // 每 24 行一条行首标记
            let value = UInt8(max(bar, text ? Int(seed >> 16 & 0xFF) : 245))
            let i = (y * width + x) * 4
            pixels[i] = value
            pixels[i + 1] = value &+ UInt8((y &* 7) & 0x1F)
            pixels[i + 2] = 255 &- value
            pixels[i + 3] = 255
        }
    }
    return PixelBuffer(width: width, height: height, pixels: pixels)
}

private func cropPage(_ page: PixelBuffer, y: Int, width: Int, height: Int) -> PixelBuffer {
    let top = max(0, min(page.height - height, y))
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
        let src = ((top + row) * page.width) * 4
        pixels.replaceSubrange(row * width * 4..<row * width * 4 + width * 4,
                               with: page.pixels[src..<src + width * 4])
    }
    return PixelBuffer(width: width, height: height, pixels: pixels)
}

func runPixelClosedLoopTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let W = 96, H = 120
    let documentHeight = H * 6
    let pxPerLine: Double = 4
    let page = makePage(width: W, height: documentHeight)
    let maxScroll = documentHeight - H
    let policy = AutoScrollPolicy.default

    // 虚拟时钟闭环（真实配准，无理想化规则）
    var plan = AutoScrollPlan(policy: policy)
    var session = LongCaptureSession(config: .default)
    var feedback = AutoScrollPlan.Feedback(canvasHeightPx: 0, viewportHeightPx: H)

    var now: TimeInterval = 0
    var offset = 0.0                       // 页面已滚像素
    var pendingScrollDelta = 0.0
    var scrollApplyAt: TimeInterval? = nil
    var nextCaptureAt: TimeInterval = 0.02
    var nextTickAt: TimeInterval = 0.15
    var lastCapturedOffset = 0.0
    var started = false

    var ticks = 0, scrolls = 0, captured = 0, appended = 0, failed = 0, ignored = 0
    var stopReason: AutoScrollStopReason?
    var lastCapturedAt: TimeInterval?
    var pacer = CapturePacer()

    while stopReason == nil, now < 60 {
        // 下一个事件时刻
        var next = min(nextCaptureAt, nextTickAt)
        if let apply = scrollApplyAt { next = min(next, apply) }
        now = max(now, next)

        if let apply = scrollApplyAt, apply <= now + 1e-9 {
            scrollApplyAt = nil
            offset = min(Double(maxScroll), offset + pendingScrollDelta)
        }
        if nextTickAt <= now + 1e-9 {
            ticks += 1
            switch plan.next(feedback) {
            case .scroll(let lines, let after):
                scrolls += 1
                pendingScrollDelta = Double(lines) * pxPerLine
                scrollApplyAt = now + 0.02
                nextTickAt = now + after
            case .wait(let after):
                nextTickAt = now + after
            case .stop(let reason):
                stopReason = reason
            }
        }
        if nextCaptureAt <= now + 1e-9 {
            captured += 1
            let y = Int(offset.rounded())
            let frame = cropPage(page, y: y, width: W, height: H)
            let shift = y - Int(lastCapturedOffset.rounded())
            let result = session.add(frame)
            lastCapturedOffset = Double(y)
            switch result {
            case .started:
                started = true
            case .appended(_, let newLines):
                appended += 1
                _ = newLines
            case .failed:
                failed += 1
            case .ignored:
                ignored += 1
            case .limitReached:
                break
            }
            // 反馈同步（与控制器 makeSnapshot 一致：取会话当前真实状态）
            feedback = AutoScrollPlan.Feedback(consecutiveFailures: session.consecutiveFailures,
                                               isAtLimit: session.isAtLimit,
                                               hasAlignmentRisk: session.hasAlignmentRisk,
                                               canvasHeightPx: session.canvas?.height ?? 0,
                                               viewportHeightPx: H)
            // 抓帧节奏（真实策略的位移比例适配）
            let elapsed = lastCapturedAt.map { now - $0 } ?? CapturePacer.normal
            lastCapturedAt = now
            if shift > 0 {
                pacer.adapt(toShiftFraction: Double(shift) / Double(H), elapsed: elapsed)
            } else {
                pacer.adapt(to: .ignored)
            }
            nextCaptureAt = now + pacer.interval
        }
    }

    // ============================================================
    // MARK: - 断言：真实配准驱动的闭环
    // ============================================================

    tb.expect(started, "首帧建立画布")
    tb.expectEqual(failed, 0, "真实配准全程不该拼不上（每步位移远小于重叠上限）")
    tb.expect(!session.hasAlignmentRisk, "不该出现对齐歧义")
    tb.expect(appended >= 5, "真实配准确实拼入了多段（\(appended) 帧）")
    tb.expect(ignored > 0, "滚到底后画面没动 → 有 ignored 帧（\(ignored)）")
    tb.expect(scrolls > 5, "确实发了多拍滚动（\(scrolls) 拍）")
    tb.expect(isNoProgressReason(stopReason),
              "最终由无进度停（实际 \(String(describing: stopReason))）")
    tb.expect(offset >= Double(maxScroll) - 0.5, "页面确实滚到了底（\(Int(offset))/\(maxScroll)）")
    tb.expect((session.canvas?.height ?? 0) >= documentHeight - H * 2,
              "真实拼出的画布高度接近文档高（\(session.canvas?.height ?? 0)/\(documentHeight)）")
    tb.expect(plan.lines >= policy.minLines && plan.lines <= policy.maxLines,
              "闭环步长夹在上下限内（\(plan.lines)）")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 自动滚动像素级闭环 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 自动滚动像素级闭环 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

private func isNoProgressReason(_ reason: AutoScrollStopReason?) -> Bool {
    if case .noProgress = reason { return true }
    return false
}
