import CoreMedia
import Foundation

private let tb = TestBed("LongCaptureStreamTests.swift")

// 长截图「流式抓帧」侧单测（纯逻辑）：
// - 隐藏调试开关 LongCaptureStreamFeature（环境变量 > defaults > 默认开启）
// - PTS 环缓冲 StreamFrameRing（有界、挤掉最旧的、中间帧挑选、清空）
// - 选帧 / 补拼决策 StreamFramePolicy（位移攒到 1/8 帧高才处理；只有重叠不足 / 置信不足才补拼）
// - 会话诊断计数 LongCaptureStats（收帧 / 处理 / 拼入 / 失败分类 / 中间帧补回 + 一条汇总）
// - 行指纹版位移估计（流帧直接按像素区算，不拷进内存）
// - 端到端模拟：跳过太密的帧 → 大跳失败 → 按时间顺序用中间帧补拼 → 重试原帧 → 画布逐像素一致

/// 虚拟长内容：每个位置像素唯一（平移后能唯一对齐）
private func streamContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ seed &* 2246822519)
            h = (h ^ (h >> 13)) &* 1274126177
            h = h ^ (h >> 16)
            data[i] = UInt8(h & 0xFF)
            data[i + 1] = UInt8((h >> 8) & 0xFF)
            data[i + 2] = UInt8((h >> 16) & 0xFF)
            data[i + 3] = 255
        }
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 从大图里裁一块（左上原点）
private func streamCrop(_ buffer: PixelBuffer, y: Int, width: Int, height: Int) -> PixelBuffer {
    let rowBytes = width * 4
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
        let src = ((y + row) * buffer.width) * 4
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: buffer.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 从大图里按列裁一块（横向滚动测试用）：列 x..<x+width，整高 height
private func streamColumnCrop(_ buffer: PixelBuffer, x: Int, width: Int, height: Int) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let fullRowBytes = buffer.width * 4
    let rowBytes = width * 4
    for row in 0..<height {
        let src = row * fullRowBytes + x * 4
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: buffer.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}


/// 消费端模拟：与 `LongCaptureController` 的流式消费逻辑一一对应（只是把 `CVPixelBuffer` 换成 `PixelBuffer`）：
/// 按位移挑帧 → 只处理选中的帧 → 拼不上时按时间顺序用环里的中间帧补拼 → 再重试原帧。
private struct StreamSimulation {
    typealias Frame = StreamFrameRing<PixelBuffer>.Frame

    var ring = StreamFrameRing<PixelBuffer>()
    var session = LongCaptureSession(candidateDirections: [.down])
    var lastProcessedPTS: CMTime?
    var lastSignatures: [UInt64]?
    var stats = LongCaptureStats()

    var canvas: PixelBuffer? { session.canvas?.toPixelBuffer() }

    /// 收帧（相当于 SCStream 回调：只进环，不拷像素）
    mutating func receive(pts: CMTime, frame: PixelBuffer) {
        ring.append(pts: pts, payload: frame)
    }

    /// 丢掉环里所有帧（暂停 / 恢复 / 结束 / 回退，对应 `discardStreamFrames`）
    mutating func discard() {
        ring.removeAll()
        lastProcessedPTS = nil
        lastSignatures = nil
    }

    /// 消费一次环：按位移挑一帧处理；nil = 环里没有够位移的帧
    @discardableResult
    mutating func drain() -> LongCaptureSession.FrameResult? {
        stats.received = max(stats.received, ring.enqueuedCount)
        let pending = ring.pending(after: lastProcessedPTS)
        guard let chosen = select(from: pending) else { return nil }
        return consume(chosen)
    }

    private func select(from pending: [Frame]) -> Frame? {
        for frame in pending {
            let signatures = FrameChangeProbe.lineSignatures(frame.payload.view)
            let shift = lastSignatures.flatMap {
                FrameChangeProbe.estimateShift(previous: $0, current: signatures)
            }
            if StreamFramePolicy.decide(shiftLines: shift, frameLines: frame.payload.height) == .process {
                return frame
            }
        }
        return nil
    }

    private mutating func feed(_ frame: Frame) -> LongCaptureSession.FrameResult {
        stats.processed += 1
        lastSignatures = FrameChangeProbe.lineSignatures(frame.payload.view)
        let result = session.add(frame.payload)
        stats.record(result)
        return result
    }

    private mutating func consume(_ frame: Frame) -> LongCaptureSession.FrameResult {
        let previousPTS = lastProcessedPTS
        stats.selected += 1
        var result = feed(frame)
        if case .failed(let failure) = result {
            let intermediates = ring.intermediates(after: previousPTS, before: frame.pts)
            if StreamFramePolicy.shouldBackfill(failure: failure, intermediateCount: intermediates.count) {
                var canvasGrew = false
                for middle in intermediates {
                    stats.backfillFrames += 1
                    if feed(middle).grewCanvas { canvasGrew = true }
                }
                if canvasGrew {
                    result = feed(frame)
                    if result.grewCanvas { stats.backfillRecovered += 1 }
                }
            }
        }
        lastProcessedPTS = frame.pts
        ring.dropUpTo(frame.pts)
        return result
    }
}

/// 跑长截图流式抓帧单测，返回失败断言数（0 = 全过）
func runLongCaptureStreamTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 隐藏调试开关 LongCaptureStreamFeature
    // ============================================================

    tb.expectEqual(LongCaptureStreamFeature.defaultsKey, "tShot.longCapture.streamCapture", "defaults key")
    tb.expectEqual(LongCaptureStreamFeature.environmentKey, "TSHOT_LONG_CAPTURE_STREAM", "环境变量名")
    tb.expect(LongCaptureStreamFeature.defaultEnabled, "默认开启流式抓帧")

    let suiteName = "LongCaptureStreamFeatureTests.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defaults.removePersistentDomain(forName: suiteName)
        // 没配过任何东西 → 默认走流
        tb.expect(LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: [:]),
                  "未配置时默认开启流式抓帧")
        // defaults 关掉 → 走原轮询路径
        LongCaptureStreamFeature.setEnabled(false, defaults: defaults)
        tb.expect(!LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: [:]),
                  "defaults 设为 false → 回退轮询抓帧")
        // 环境变量优先于 defaults
        tb.expect(LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: ["TSHOT_LONG_CAPTURE_STREAM": "1"]),
                  "环境变量 1 覆盖 defaults 的 false")
        tb.expect(LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: ["TSHOT_LONG_CAPTURE_STREAM": "TRUE"]),
                  "环境变量 true 大小写不敏感")
        tb.expect(!LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: ["TSHOT_LONG_CAPTURE_STREAM": "  "]),
                  "空白环境变量不算配置（回落到 defaults 的 false）")
        LongCaptureStreamFeature.setEnabled(true, defaults: defaults)
        tb.expect(LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: [:]),
                  "defaults 设为 true → 走流")
        tb.expect(!LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: ["TSHOT_LONG_CAPTURE_STREAM": "0"]),
                  "环境变量 0 关闭流式抓帧")
        tb.expect(!LongCaptureStreamFeature.isEnabled(defaults: defaults, environment: ["TSHOT_LONG_CAPTURE_STREAM": "off"]),
                  "环境变量 off = 关")
        tb.expect(LongCaptureStreamFeature.parseBool("yes"), "parseBool yes")
        tb.expect(!LongCaptureStreamFeature.parseBool("no"), "parseBool no")
        defaults.removePersistentDomain(forName: suiteName)
    } else {
        tb.expect(false, "创建独立 UserDefaults suite 失败")
    }

    // ============================================================
    // MARK: - PTS 环缓冲 StreamFrameRing
    // ============================================================

    func pts(_ value: Int) -> CMTime { CMTime(value: CMTimeValue(value), timescale: 60) }

    var ring = StreamFrameRing<String>(capacity: 3)
    tb.expectEqual(ring.capacity, 3, "容量 3")
    tb.expect(ring.isEmpty && ring.count == 0 && ring.newest == nil, "初始空环")
    tb.expectEqual(StreamFrameRing<Int>().capacity, StreamFramePolicy.ringCapacity, "默认容量 = 环上限（8）")
    tb.expectEqual(StreamFramePolicy.ringCapacity, 8, "环上限 8 帧（有界，不滞留过多像素缓冲）")
    tb.expectEqual(StreamFrameRing<Int>(capacity: 0).capacity, 1, "容量下限 1（不会变成无界）")

    let f1 = ring.append(pts: pts(1), payload: "a")
    let f2 = ring.append(pts: pts(2), payload: "b")
    tb.expect(f1.id != f2.id && f1.id < f2.id, "入环序号单调递增")
    tb.expectEqual(ring.count, 2, "两帧在环里")
    tb.expectEqual(ring.newest?.payload, "b", "newest 是最后入环的帧")
    tb.expectEqual(ring.enqueuedCount, 2, "累计入环 2 帧")

    ring.append(pts: pts(3), payload: "c")
    ring.append(pts: pts(4), payload: "d")
    tb.expectEqual(ring.count, 3, "满了挤掉最旧的（仍只有 3 帧）")
    tb.expectEqual(ring.frames.first?.payload, "b", "最旧的 a 被挤掉")
    tb.expectEqual(ring.enqueuedCount, 4, "累计入环 4 帧（被挤掉的也算收到过）")

    // 待处理 / 中间帧挑选（严格大于 after、严格小于 before，按时间升序）
    tb.expectEqual(ring.pending(after: nil).map(\.payload), ["b", "c", "d"], "没有已处理帧 → 全都是待处理")
    tb.expectEqual(ring.pending(after: pts(2)).map(\.payload), ["c", "d"], "已处理 pts 2 → 之后的两帧")
    tb.expectEqual(ring.pending(after: pts(4)).count, 0, "已处理到最新 → 没有待处理帧")
    tb.expectEqual(ring.intermediates(after: pts(1), before: pts(4)).map(\.payload), ["b", "c"],
                   "中间帧：上次已处理之后、当前帧之前的帧（按时间顺序）")
    tb.expectEqual(ring.intermediates(after: nil, before: pts(3)).map(\.payload), ["b"],
                   "还没处理过帧时：比当前帧早的都算中间帧")
    tb.expectEqual(ring.intermediates(after: pts(2), before: pts(3)).count, 0,
                   "相邻帧之间没有中间帧")
    tb.expectEqual(ring.intermediates(after: pts(3), before: pts(2)).count, 0, "after 晚于 before → 空")

    // 丢掉已处理的帧
    tb.expectEqual(ring.dropUpTo(pts(2)), 1, "dropUpTo 丢掉 1 帧（含 pts 2 自己）")
    tb.expectEqual(ring.frames.map(\.payload), ["c", "d"], "dropUpTo 只留比它新的")
    tb.expectEqual(ring.dropUpTo(pts(9)), 2, "dropUpTo 更大的 pts：全丢")
    tb.expect(ring.isEmpty, "全丢后 isEmpty")
    tb.expectEqual(ring.enqueuedCount, 4, "enqueuedCount 是累计值，不随丢弃归零")

    ring.append(pts: pts(10), payload: "e")
    ring.removeAll()
    tb.expect(ring.isEmpty && ring.enqueuedCount == 5, "removeAll 清空帧但保留累计收帧数（暂停 / 恢复用）")

    // 相同 PTS 也能区分先后（靠入环序号）
    var samePTS = StreamFrameRing<Int>(capacity: 4)
    let s1 = samePTS.append(pts: pts(7), payload: 1)
    let s2 = samePTS.append(pts: pts(7), payload: 2)
    tb.expect(s1.id != s2.id, "相同 PTS 的两帧入环序号不同")
    tb.expectEqual(samePTS.count, 2, "相同 PTS 两帧都在环里")

    // ============================================================
    // MARK: - 选帧决策 StreamFramePolicy
    // ============================================================

    tb.expectClose(StreamFramePolicy.minimumShiftFraction, 0.125, "最小位移 = 帧高 1/8")
    tb.expectClose(StreamFramePolicy.maximumShiftFraction, 0.75, "最大位移阈值 = 帧高 3/4")
    tb.expect(StreamFramePolicy.minimumShiftFraction < CapturePacer.targetShiftFraction,
              "最小位移要低于目标位移（1/4 帧高），否则永远达不到目标")

    tb.expectEqual(StreamFramePolicy.decide(shiftLines: nil, frameLines: 1200), .process,
                   "估不出位移（还没处理过帧 / 内容变化太大）→ 交给会话判断")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 0, frameLines: 1200), .skip,
                   "和上次已处理帧一模一样 → 跳过（不白拷像素）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 1, frameLines: 1200), .skip,
                   "位移 1/1200 → 太密，跳过")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 149, frameLines: 1200), .skip,
                   "位移 149/1200（≈1/8 以下）→ 跳过")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 150, frameLines: 1200), .process,
                   "位移刚好 1/8 帧高 → 处理")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 300, frameLines: 1200), .process,
                   "位移 1/4 帧高（目标）→ 处理")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 900, frameLines: 1200), .process,
                   "位移 3/4 帧高 → 处理（快没重叠了，交给会话 + 补拼）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 1190, frameLines: 1200), .process,
                   "位移接近整帧 → 照样处理（让会话判失败再用中间帧补拼）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -30, frameLines: 1200), .skip,
                   "负位移（向上 / 向左滚）幅度太小 → 照样跳过")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -150, frameLines: 1200), .process,
                   "负位移刚好 1/8 帧高 → 处理（按幅度挑帧，方向交给会话）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -900, frameLines: 1200), .process,
                   "负位移 3/4 帧高 → 处理")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 30, frameLines: 0), .process,
                   "帧高非法（0）→ 照样处理，交给会话报 sizeMismatch")

    // 补拼决策：只有「重叠不足 / 置信不足」这类靠更密的帧能救的失败才补
    tb.expect(StreamFramePolicy.shouldBackfill(failure: .insufficientOverlap, intermediateCount: 2),
              "重叠不足 + 环里有中间帧 → 补拼")
    tb.expect(StreamFramePolicy.shouldBackfill(failure: .lowConfidence(bestCost: 30), intermediateCount: 1),
              "置信不足 + 环里有中间帧 → 补拼")
    tb.expect(!StreamFramePolicy.shouldBackfill(failure: .insufficientOverlap, intermediateCount: 0),
              "重叠不足但环里没有中间帧 → 没得补")
    tb.expect(StreamFramePolicy.shouldBackfill(failure: .lowConfidence(bestCost: .infinity), intermediateCount: 5),
              "置信不足 + 5 个中间帧 → 补拼")
    tb.expect(!StreamFramePolicy.shouldBackfill(failure: .sizeMismatch, intermediateCount: 4),
              "尺寸不符（帧和画布对不上）→ 补拼也没用")
    tb.expect(!StreamFramePolicy.shouldBackfill(failure: .ambiguous, intermediateCount: 4),
              "歧义（重复内容，宁可不拼）→ 不补拼")

    // ============================================================
    // MARK: - 会话诊断计数 LongCaptureStats
    // ============================================================

    var stats = LongCaptureStats()
    tb.expectEqual(stats.processed, 0, "初始处理帧数 0")
    tb.expect(stats.summary.contains("收帧 0"), "空前汇总也能打")
    stats.record(.started)
    stats.record(.appended(direction: .down, newLines: 40))
    stats.record(.ignored)
    stats.record(.limitReached)
    stats.record(.failed(.insufficientOverlap))
    stats.record(.failed(.lowConfidence(bestCost: 12)))
    stats.record(.failed(.lowConfidence(bestCost: 20)))
    stats.record(.failed(.sizeMismatch))
    stats.record(.failed(.ambiguous))
    tb.expectEqual(stats.appended, 2, "拼入次数：started + appended")
    tb.expectEqual(stats.ignored, 1, "没动计数")
    tb.expectEqual(stats.limitReached, 1, "上限计数")
    tb.expectEqual(stats.insufficientOverlap, 1, "重叠不足计数")
    tb.expectEqual(stats.lowConfidence, 2, "置信不足计数")
    tb.expectEqual(stats.sizeMismatch, 1, "尺寸不符计数")
    tb.expectEqual(stats.ambiguous, 1, "歧义计数")
    tb.expectEqual(stats.failureTotal, 5, "失败总数")
    stats.received = 20
    stats.selected = 12
    tb.expectEqual(stats.skipped, 8, "跳过帧数 = 收帧 - 选中处理")
    stats.processed = 14
    stats.backfillFrames = 3
    stats.backfillRecovered = 1
    stats.fallbacks = 1
    let summary = stats.summary
    tb.expectContains(summary, "收帧 20", "汇总带收帧数")
    tb.expectContains(summary, "跳过 8", "汇总带跳过数")
    tb.expectContains(summary, "处理 14", "汇总带处理帧数")
    tb.expectContains(summary, "拼入 2", "汇总带拼入次数")
    tb.expectContains(summary, "失败 5", "汇总带失败总数")
    tb.expectContains(summary, "重叠不足 1", "汇总带失败分类（重叠不足）")
    tb.expectContains(summary, "置信不足 2", "汇总带失败分类（置信不足）")
    tb.expectContains(summary, "尺寸不符 1", "汇总带失败分类（尺寸不符）")
    tb.expectContains(summary, "歧义 1", "汇总带失败分类（歧义）")
    tb.expectContains(summary, "中间帧补拼 3 帧、补回 1 次", "汇总带中间帧补拼与补回")
    tb.expectContains(summary, "回退轮询 1 次", "汇总带回退次数")
    tb.expect(!summary.contains("\n"), "汇总只有一行（不刷屏）")

    tb.expect(LongCaptureSession.FrameResult.started.grewCanvas, "started 让画布长高")
    tb.expect(LongCaptureSession.FrameResult.appended(direction: .down, newLines: 5).grewCanvas,
              "appended 让画布长高")
    tb.expect(!LongCaptureSession.FrameResult.ignored.grewCanvas, "ignored 不算长高")
    tb.expect(!LongCaptureSession.FrameResult.limitReached.grewCanvas, "limitReached 不算长高")
    tb.expect(!LongCaptureSession.FrameResult.failed(.lowConfidence(bestCost: 1)).grewCanvas, "失败不算长高")

    // ============================================================
    // MARK: - 流帧的行指纹 / 位移估计（不拷进内存直接算）
    // ============================================================

    let probeContent = streamContent(width: 64, height: 400, seed: 11)
    let probeA = streamCrop(probeContent, y: 0, width: 64, height: 120)
    let probeB = streamCrop(probeContent, y: 30, width: 64, height: 120)

    // 像素区版与视图版结果一致（bytesPerRow == width*4 时）
    let viewSignatures = FrameChangeProbe.lineSignatures(probeA.view)
    let rawSignatures: [UInt64] = probeA.pixels.withUnsafeBufferPointer { buf in
        FrameChangeProbe.lineSignatures(base: buf.baseAddress!, width: 64, height: 120, bytesPerRow: 64 * 4)
    }
    tb.expectEqual(rawSignatures.count, 120, "行指纹条数 = 行数")
    tb.expect(rawSignatures == viewSignatures, "像素区版与视图版行指纹完全一致")

    // 带行填充（流帧 CVPixelBuffer 的 bytesPerRow 可能大于 width*4）：指纹要跳过填充字节
    let paddedRowBytes = 64 * 4 + 32
    var padded = [UInt8](repeating: 0xEE, count: paddedRowBytes * 120)
    for row in 0..<120 {
        let src = row * 64 * 4
        padded.replaceSubrange((row * paddedRowBytes)..<(row * paddedRowBytes + 64 * 4),
                               with: probeA.pixels[src..<(src + 64 * 4)])
    }
    let paddedSignatures: [UInt64] = padded.withUnsafeBufferPointer { buf in
        FrameChangeProbe.lineSignatures(base: buf.baseAddress!, width: 64, height: 120, bytesPerRow: paddedRowBytes)
    }
    tb.expect(paddedSignatures == viewSignatures, "带行填充的指纹与紧凑布局一致（跳过填充字节）")
    tb.expect(FrameChangeProbe.lineSignatures(base: padded.withUnsafeBufferPointer { $0.baseAddress! },
                                              width: 64, height: 120, bytesPerRow: 8).isEmpty,
              "bytesPerRow 小于 width*4 → 拒绝（返回空）")
    tb.expect(FrameChangeProbe.lineSignatures(base: padded.withUnsafeBufferPointer { $0.baseAddress! },
                                              width: 0, height: 120, bytesPerRow: paddedRowBytes).isEmpty,
              "宽度 0 → 返回空")

    // 已有指纹的位移估计（流式抓帧选帧用）
    let sigA = FrameChangeProbe.lineSignatures(probeA.view)
    let sigB = FrameChangeProbe.lineSignatures(probeB.view)
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: sigA, current: sigA), 0, "同一帧指纹 → 位移 0")
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: sigA, current: sigB), 30, "指纹版：位移 30 行")
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: sigB, current: sigA), -30, "指纹版：反向位移带符号（负 = 向上 / 向左）")
    let sigOther = FrameChangeProbe.lineSignatures(streamContent(width: 64, height: 120, seed: 99).view)
    tb.expect(FrameChangeProbe.estimateShift(previous: sigA, current: sigOther) == nil,
              "完全不同的画面 → 估不出（nil）")
    tb.expect(FrameChangeProbe.estimateShift(previous: sigA, current: Array(sigA.prefix(60))) == nil,
              "行数不一致 → nil")
    tb.expect(FrameChangeProbe.estimateShift(previous: Array(sigA.prefix(3)), current: Array(sigA.prefix(3))) == nil,
              "行数太少（<4）→ nil")

    // ---- 列指纹（横向滚动用）：列号当「线号」，向右滚为正 ----
    let wideContent = streamContent(width: 400, height: 64, seed: 17)
    let colPrev = streamColumnCrop(wideContent, x: 0, width: 120, height: 64)
    let colCur = streamColumnCrop(wideContent, x: 30, width: 120, height: 64)
    let colViewSigs = FrameChangeProbe.columnSignatures(colPrev.view)
    let colRawSigs: [UInt64] = colPrev.pixels.withUnsafeBufferPointer { buf in
        FrameChangeProbe.columnSignatures(base: buf.baseAddress!, width: 120, height: 64, bytesPerRow: 120 * 4)
    }
    tb.expectEqual(colViewSigs.count, 120, "列指纹条数 = 列数（不是行数）")
    tb.expect(colRawSigs == colViewSigs, "像素区版与视图版列指纹完全一致")
    tb.expect(FrameChangeProbe.columnSignatures(base: padded.withUnsafeBufferPointer { $0.baseAddress! },
                                                width: 64, height: 120, bytesPerRow: 8).isEmpty,
              "列指纹同样拒绝 bytesPerRow < width*4")
    let colSigA = FrameChangeProbe.columnSignatures(colPrev.view)
    let colSigB = FrameChangeProbe.columnSignatures(colCur.view)
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: colSigA, current: colSigB), 30,
                   "列指纹版：向右滚 30 列 → +30")
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: colSigB, current: colSigA), -30,
                   "列指纹版：向左滚 30 列 → -30")
    tb.expectEqual(StreamFramePolicy.decide(
        shiftLines: FrameChangeProbe.estimateShift(previous: colSigA, current: colSigB),
        frameLines: 120), .process, "横向滚动位移 30/120 列 → 按列宽算幅度处理")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -2, frameLines: 120), .skip,
                   "横向只挪 2/120 列 → 太密跳过（带符号按幅度判）")

    // ============================================================
    // MARK: - 端到端模拟：太密的帧跳过 → 大跳失败 → 中间帧补拼 → 重试成功，无重复 / 无错位
    // ============================================================

    let simW = 64, simH = 160
    let simContent = streamContent(width: simW, height: 500, seed: 3)
    func simFrame(_ y: Int) -> PixelBuffer { streamCrop(simContent, y: y, width: simW, height: simH) }

    var sim = StreamSimulation()
    // 基准帧（位移未知 → 直接处理，建画布）
    sim.receive(pts: pts(1), frame: simFrame(0))
    tb.expectEqual(sim.drain(), .started, "基准帧 → started")
    tb.expectBufferEqual(sim.canvas, streamCrop(simContent, y: 0, width: simW, height: simH), "画布 = 基准帧")
    tb.expectEqual(sim.stats.processed, 1, "处理了 1 帧")
    tb.expectEqual(sim.ring.count, 0, "处理完的帧从环里丢掉（不留像素缓冲）")

    // 两帧太密（位移 8 / 16 行 = 帧高 5% / 10%，都低于 1/8）：留在环里，先不拷像素
    sim.receive(pts: pts(2), frame: simFrame(8))
    sim.receive(pts: pts(3), frame: simFrame(16))
    tb.expectEqual(sim.drain(), nil, "位移太小（<1/8 帧高）→ 这一轮不处理任何帧")
    tb.expectEqual(sim.stats.processed, 1, "太密的帧不拷像素、不喂会话")
    tb.expectEqual(sim.ring.count, 2, "太密的帧留在环里（之后当中间帧补拼素材）")

    // 紧接着一次大跳（位移 152 行 = 95% 帧高，重叠只剩 8 行）：这一帧要处理 → 会话判失败
    sim.receive(pts: pts(4), frame: simFrame(152))
    let jumpResult = sim.drain()
    tb.expect(jumpResult?.grewCanvas == true,
              "大跳帧先失败，但用中间帧补拼后重试拼上了（实际 \(String(describing: jumpResult))）")
    tb.expectEqual(sim.stats.failureTotal, 1, "大跳帧第一次失败被计数 1 次")
    tb.expectEqual(sim.stats.backfillFrames, 2, "补拼按时间顺序喂了 2 个中间帧（pts 2、pts 3）")
    tb.expectEqual(sim.stats.backfillRecovered, 1, "补拼后重试原帧成功 → 补回 1 次")
    tb.expectEqual(sim.stats.processed, 5,
                   "处理帧数 = 基准 + 大跳帧第一次 + 2 中间帧 + 重试（1 + 1 + 2 + 1）")
    tb.expectEqual(sim.stats.selected, 2, "选中处理 2 帧（基准 + 大跳帧）")
    tb.expectEqual(sim.stats.received, 4, "收帧数 = 进环的 4 帧（含被跳过的两帧）")
    tb.expectEqual(sim.stats.skipped, 2, "跳过的 2 帧 = 太密没拷像素的那两帧")
    tb.expectEqual(sim.ring.count, 0, "补拼用的中间帧随原帧一起从环里丢掉")
    // 画布必须是「内容 0..312 逐像素一致」：无重复行、无错位、没吞内容
    tb.expectBufferEqual(sim.canvas, streamCrop(simContent, y: 0, width: simW, height: 152 + simH),
                         "补拼后画布 = 内容 0..312 逐像素一致（无重复 / 无错位）")

    // 没有中间帧时的大跳：只失败一次，不补拼、不硬拼（画布保持原样）
    var lonely = StreamSimulation()
    lonely.receive(pts: pts(1), frame: simFrame(0))
    lonely.drain()
    let beforeJump = lonely.canvas
    lonely.receive(pts: pts(2), frame: simFrame(152))
    let lonelyResult = lonely.drain()
    if case .failed = lonelyResult {
        tb.expect(true, "中间没有过渡帧的大跳 → 判失败")
    } else {
        tb.expect(false, "中间没有过渡帧的大跳应该判失败，实际 \(String(describing: lonelyResult))")
    }
    tb.expectEqual(lonely.stats.backfillFrames, 0, "环里没有中间帧 → 不补拼")
    tb.expectEqual(lonely.stats.backfillRecovered, 0, "没有补回")
    tb.expect(lonely.canvas == beforeJump, "失败后画布一字不动（不硬拼、不猜位移）")

    // 暂停 / 恢复：环里的旧帧全丢掉，恢复后的第一帧不和暂停前拼（不会拼进暂停期旧画面）
    var paused = StreamSimulation()
    paused.receive(pts: pts(1), frame: simFrame(0))
    paused.drain()
    tb.expectBufferEqual(paused.canvas, streamCrop(simContent, y: 0, width: simW, height: simH), "暂停前画布正常")
    paused.receive(pts: pts(2), frame: simFrame(8))
    paused.receive(pts: pts(3), frame: simFrame(16))
    paused.discard()   // 对应 promptSave / resumeAfterSavePanel 里的 discardStreamFrames
    tb.expect(paused.ring.isEmpty, "暂停时环里的帧全部丢掉")
    tb.expect(paused.lastProcessedPTS == nil, "暂停时清掉「已处理 PTS」")
    let pauseCanvas = paused.canvas
    // 恢复后：新帧的位移参照重新开始（不把暂停期旧帧当中间帧补进去）
    paused.receive(pts: pts(100), frame: simFrame(20))
    tb.expect(paused.drain()?.grewCanvas == true, "恢复后第一帧正常拼入")
    tb.expectEqual(paused.stats.backfillFrames, 0, "恢复后不会拿暂停期的旧帧补拼")
    tb.expectBufferEqual(paused.canvas, streamCrop(simContent, y: 0, width: simW, height: 20 + simH),
                         "画布 = 内容 0..180（暂停期旧帧没被拼进去）")
    tb.expect(pauseCanvas != nil, "暂停期间画布一直留着")

    if tb.failures == 0 {
        print("✅ 长截图流式抓帧 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图流式抓帧 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
