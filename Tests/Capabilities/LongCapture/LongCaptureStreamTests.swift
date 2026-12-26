import CoreMedia
import Foundation

private let tb = TestBed("LongCaptureStreamTests.swift")

// 长截图「流式抓帧」侧单测（纯逻辑）：
// - 隐藏调试开关 LongCaptureStreamFeature（环境变量 > defaults > 默认开启）
// - PTS 环缓冲 StreamFrameRing（有界、挤掉最旧的、中间帧挑选、清空）
// - 选帧 / 补拼决策 StreamFramePolicy（位移攒到 1/8 帧高才处理，没有上限分支；只有重叠不足 / 置信不足才补拼）
// - 会话诊断计数 LongCaptureStats（流式收帧 / 选中 / 处理 / 拼入 / 失败分类 / 中间帧补回 + 轮询收帧单列 + 一条汇总）
// - 行 / 列指纹版位移估计（流帧直接按像素区算，不拷进内存；按滚动轴选指纹）
// - 管线 StreamFramePipeline（环 + 指纹缓存 + 选帧 / 补拼 / 重试 / 丢弃 + 提示复用）
// - 端到端模拟（驱动**真实**的 `StreamFramePipeline`）：跳过太密的帧 → 大跳失败 → 按时间顺序用中间帧补拼
//   → 重试原帧 → 画布逐像素一致；横向滚动同理；回退轮询后 skipped 不把轮询帧算进去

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


/// 引用计数版 payload（验「环里攥着的帧真的被释放」）：初始化 +1、deinit -1。
/// 用它才能测出「没选中的旧帧只从计数里消失、CVPixelBuffer 还攥着不放」这类生命周期问题。
private final class TrackedPayload {
    let buffer: PixelBuffer
    static var live = 0

    init(_ buffer: PixelBuffer) {
        self.buffer = buffer
        Self.live += 1
    }

    deinit { Self.live -= 1 }
}

/// 消费端模拟：**驱动真实的 `StreamFramePipeline`**（不再在测试里照抄一遍 drain 循环），
/// 只把「像素喂给会话」这一步接到真实的 `LongCaptureSession` 上 —— 接线与
/// `LongCaptureController` 一一对应（`isHorizontal` 看会话锁定的方向、指纹按轴向取、
/// `feed` 里记 `processed` / `record(result)` 就像 `stitchOnWorkQueue` 那样）
private final class StreamHarness {
    private(set) var session: LongCaptureSession
    /// 强制指定滚动轴（nil = 看会话自己锁定的方向）：用来单独验「横向会话按列指纹选帧」
    var horizontalOverride: Bool?
    /// 每次喂帧时管线给的位移提示（验证「选帧算好的位移直接复用成 hint，不重算」）
    private(set) var feedHints: [Int?] = []
    /// 每次喂帧喂进去的是环里第几号帧（看补拼 / 重试的顺序对不对）
    private(set) var fedFrameIDs: [Int] = []
    /// 每次喂帧拿到的会话结果（按喂帧顺序）
    private(set) var feedResults: [LongCaptureSession.FrameResult] = []
    /// 模拟暂停 / 结束
    var stopped = false

    /// 惰性建：闭包里要读 `self.session`（值类型，必须在 init 完成后才能引用）
    private(set) lazy var pipeline = StreamFramePipeline<PixelBuffer>(
        isHorizontal: { [unowned self] in
            self.horizontalOverride ?? (self.session.direction?.isHorizontal == true)
        },
        signatures: { frame, horizontal in
            horizontal
                ? FrameChangeProbe.columnSignatures(frame.payload.view)
                : FrameChangeProbe.lineSignatures(frame.payload.view)
        },
        frameLines: { frame, horizontal in
            horizontal ? frame.payload.width : frame.payload.height
        },
        feed: { [unowned self] frame, hint in self.recordFeed(frame: frame, hint: hint) },
        shouldStop: { [unowned self] in self.stopped }
    )

    init(candidateDirections: [ScrollDirection] = [.down]) {
        self.session = LongCaptureSession(candidateDirections: candidateDirections)
    }

    /// 喂一帧给会话（对应控制器里的 `feedStreamFrame` → `stitchOnWorkQueue`：记处理数 / 结果分类）
    private func recordFeed(frame: StreamFrameRing<PixelBuffer>.Frame,
                            hint: Int?) -> LongCaptureSession.FrameResult {
        pipeline.stats.processed += 1
        feedHints.append(hint)
        fedFrameIDs.append(frame.id)
        // `LongCaptureSession.add(PixelBuffer)` 没有提示入口，借像素数组的只读视图走 `CanvasView` 版
        let result = frame.payload.pixels.withUnsafeBufferPointer { buf in
            session.add(CanvasView(base: buf.baseAddress ?? CanvasView.emptyPointer,
                                   width: frame.payload.width,
                                   height: frame.payload.height),
                        hintNewLines: hint)
        }
        pipeline.stats.record(result)
        feedResults.append(result)
        return result
    }

    /// 收帧（相当于 SCStream 回调：只进环，不拷像素）
    func receive(pts: CMTime, frame: PixelBuffer) {
        _ = pipeline.enqueue(pts: pts, payload: frame)
    }

    /// 消费环里能处理的帧，返回消费掉了几帧（对应控制器 `drainStreamOnWorkQueue`：
    /// 一轮轮消费到「没有够位移的帧」为止）
    @discardableResult
    func drain() -> Int {
        var consumed = 0
        while pipeline.consumeNextReadyFrame() { consumed += 1 }
        return consumed
    }

    /// 丢掉环里所有帧 + 上一帧状态（暂停 / 恢复 / 结束 / 回退，对应 `discardStreamFrames`）
    func discard() {
        pipeline.reset()
    }

    /// 回退轮询后的一帧轮询抓帧：对应控制器 `drainFramesOnWorkQueue` 的 `stats.polled += 1`
    /// + `stitchOnWorkQueue`（这里简化成直接喂会话：本用例只看统计口径）
    @discardableResult
    func poll(_ frame: PixelBuffer) -> LongCaptureSession.FrameResult {
        pipeline.stats.polled += 1
        pipeline.stats.processed += 1
        let result = session.add(frame)
        pipeline.stats.record(result)
        return result
    }

    /// 流不可用 → 回退轮询（控制器里是 `stats.fallbacks += 1`）
    func recordFallback() {
        pipeline.stats.fallbacks += 1
    }

    var canvas: PixelBuffer? { session.outputPixelBuffer() }
    var stats: LongCaptureStats { pipeline.stats }
    var pendingCount: Int { pipeline.pendingCount }
    /// 最近一次喂帧拿到的结果
    var lastResult: LongCaptureSession.FrameResult? { feedResults.last }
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
#if !DEBUG
        tb.expect(LongCaptureStreamFeature.isEnabled(defaults: defaults),
                  "非 DEBUG 生产入口恒默认开启（忽略 UserDefaults 调试键）")
#endif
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
    // 位移再大也只有「门槛」没有「上限」：3/4、整帧都照样处理（拼不上的判定与中间帧补拼交给会话）
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 900, frameLines: 1200), .process,
                   "位移 3/4 帧高 → 照样处理（交给会话判失败 + 用中间帧补拼）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 1190, frameLines: 1200), .process,
                   "位移接近整帧 → 照样处理（让会话判失败再用中间帧补拼）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: 1200, frameLines: 1200), .process,
                   "位移正好一整帧（重叠为 0）→ 照样处理，没有「超过上限就等」的分支")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -30, frameLines: 1200), .skip,
                   "负位移（向上 / 向左滚）幅度太小 → 照样跳过")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -150, frameLines: 1200), .process,
                   "负位移刚好 1/8 帧高 → 处理（按幅度挑帧，方向交给会话）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -900, frameLines: 1200), .process,
                   "负位移 3/4 帧高 → 照样处理（同样没有上限分支）")
    tb.expectEqual(StreamFramePolicy.decide(shiftLines: -1200, frameLines: 1200), .process,
                   "负位移一整帧 → 照样处理")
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
    tb.expectEqual(stats.polled, 0, "没走轮询时轮询收帧数 0")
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
    tb.expect(!summary.contains("轮询收帧"), "纯流式会话的汇总不出现轮询收帧数")
    tb.expect(!summary.contains("\n"), "汇总只有一行（不刷屏）")

    // 回退轮询后：轮询帧单记在 `polled`，不掺进流式的「收帧 / 跳过」口径
    // （旧写法把轮询帧也加进 received，于是 skipped = received - selected 把每一帧轮询帧都算成「跳过」）
    var mixed = LongCaptureStats()
    mixed.received = 10
    mixed.selected = 6
    mixed.polled = 7
    tb.expectEqual(mixed.skipped, 4, "跳过只算流式里没被选中的帧（10 收帧 - 6 选中），轮询帧不计入")
    tb.expectContains(mixed.summary, "跳过 4", "混跑汇总的跳过数只含流式被跳过的帧")
    tb.expectContains(mixed.summary, "轮询收帧 7", "走过轮询时汇总带上轮询收帧数")
    // 漏算保护：selected 万一超过 received（脏数据），skipped 不出现负数
    mixed.received = 3
    mixed.selected = 5
    tb.expectEqual(mixed.skipped, 0, "selected 超过 received 时跳过数夹到 0（不出现负数）")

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
    // MARK: - 端到端：太密的帧跳过 → 大跳失败 → 中间帧补拼 → 重试成功，无重复 / 无错位
    // （驱动真实的 `StreamFramePipeline` + 真实的 `LongCaptureSession`）
    // ============================================================

    let simW = 64, simH = 160
    let simContent = streamContent(width: simW, height: 500, seed: 3)
    func simFrame(_ y: Int) -> PixelBuffer { streamCrop(simContent, y: y, width: simW, height: simH) }

    let sim = StreamHarness()
    // 基准帧（位移未知 → 直接处理，建画布）
    sim.receive(pts: pts(1), frame: simFrame(0))
    tb.expectEqual(sim.drain(), 1, "基准帧被消费")
    tb.expectEqual(sim.lastResult, .started, "基准帧 → started")
    tb.expectBufferEqual(sim.canvas, streamCrop(simContent, y: 0, width: simW, height: simH), "画布 = 基准帧")
    tb.expectEqual(sim.stats.processed, 1, "处理了 1 帧")
    tb.expectEqual(sim.pendingCount, 0, "处理完的帧从环里丢掉（不留像素缓冲）")
    tb.expect(sim.feedHints == [nil], "首帧没有位移提示（还没处理过帧）")

    // 两帧太密（位移 8 / 16 行 = 帧高 5% / 10%，都低于 1/8）：留在环里，先不拷像素
    sim.receive(pts: pts(2), frame: simFrame(8))
    sim.receive(pts: pts(3), frame: simFrame(16))
    tb.expectEqual(sim.drain(), 0, "位移太小（<1/8 帧高）→ 这一轮不消费任何帧")
    tb.expectEqual(sim.stats.processed, 1, "太密的帧不拷像素、不喂会话")
    tb.expectEqual(sim.pendingCount, 2, "太密的帧留在环里（之后当中间帧补拼素材）")
    tb.expectEqual(sim.stats.skipped, 2, "两帧太密 → 记 2 帧跳过")

    // 紧接着一次大跳（位移 152 行 = 95% 帧高，重叠只剩 8 行）：这一帧要处理 → 会话判失败
    sim.receive(pts: pts(4), frame: simFrame(152))
    tb.expectEqual(sim.drain(), 1, "大跳帧被选中消费")
    tb.expect(sim.lastResult?.grewCanvas == true,
              "大跳帧先失败，但用中间帧补拼后重试拼上了（实际 \(String(describing: sim.lastResult))）")
    tb.expectEqual(sim.stats.failureTotal, 1, "大跳帧第一次失败被计数 1 次")
    tb.expectEqual(sim.stats.backfillFrames, 2, "补拼按时间顺序喂了 2 个中间帧（pts 2、pts 3）")
    tb.expectEqual(sim.stats.backfillRecovered, 1, "补拼后重试原帧成功 → 补回 1 次")
    tb.expectEqual(sim.stats.processed, 5,
                   "处理帧数 = 基准 + 大跳帧第一次 + 2 中间帧 + 重试（1 + 1 + 2 + 1）")
    tb.expectEqual(sim.stats.selected, 2, "选中处理 2 帧（基准 + 大跳帧）")
    tb.expectEqual(sim.stats.received, 4, "收帧数 = 进环的 4 帧（含被跳过的两帧）")
    tb.expectEqual(sim.stats.skipped, 2, "跳过的 2 帧 = 太密没拷像素的那两帧")
    tb.expectEqual(sim.pendingCount, 0, "补拼用的中间帧随原帧一起从环里丢掉")
    // 喂帧顺序 = 大跳帧（第一次）→ 中间帧按时间序 → 重试原帧（入环序号 1 是基准帧）
    tb.expect(sim.fedFrameIDs == [1, 4, 2, 3, 4],
              "喂帧顺序：大跳帧 → 中间帧 pts2 / pts3（时间序）→ 重试原帧（实际 \(sim.fedFrameIDs)）")
    // 画布必须是「内容 0..312 逐像素一致」：无重复行、无错位、没吞内容
    tb.expectBufferEqual(sim.canvas, streamCrop(simContent, y: 0, width: simW, height: 152 + simH),
                         "补拼后画布 = 内容 0..312 逐像素一致（无重复 / 无错位）")

    // ---- 选帧算好的位移被复用成配准提示（不重复算一遍指纹位移）----
    let hintCase = StreamHarness()
    hintCase.receive(pts: pts(1), frame: simFrame(0))
    hintCase.drain()
    hintCase.receive(pts: pts(2), frame: simFrame(40))   // 40 / 160 = 1/4 帧高
    tb.expectEqual(hintCase.drain(), 1, "位移 1/4 帧高的帧被选中")
    tb.expect(hintCase.feedHints == [nil, 40],
              "选帧时算出的位移（40）原样当提示传下去（实际 \(hintCase.feedHints)）")
    tb.expectEqual(hintCase.lastResult, .appended(direction: .down, newLines: 40),
                   "复用提示不改变结论：照样拼入 40 行")

    // 没有中间帧时的大跳：只失败一次，不补拼、不硬拼（画布保持原样）
    let lonely = StreamHarness()
    lonely.receive(pts: pts(1), frame: simFrame(0))
    lonely.drain()
    let beforeJump = lonely.canvas
    lonely.receive(pts: pts(2), frame: simFrame(152))
    tb.expectEqual(lonely.drain(), 1, "没有中间帧的大跳也被选中（交给会话判）")
    if case .failed? = lonely.lastResult {
        tb.expect(true, "中间没有过渡帧的大跳 → 判失败")
    } else {
        tb.expect(false, "中间没有过渡帧的大跳应该判失败，实际 \(String(describing: lonely.lastResult))")
    }
    tb.expectEqual(lonely.stats.backfillFrames, 0, "环里没有中间帧 → 不补拼")
    tb.expectEqual(lonely.stats.backfillRecovered, 0, "没有补回")
    tb.expect(lonely.canvas == beforeJump, "失败后画布一字不动（不硬拼、不猜位移）")

    // 暂停 / 恢复：环里的旧帧全丢掉，恢复后的第一帧不和暂停前拼（不会拼进暂停期旧画面）
    let paused = StreamHarness()
    paused.receive(pts: pts(1), frame: simFrame(0))
    paused.drain()
    tb.expectBufferEqual(paused.canvas, streamCrop(simContent, y: 0, width: simW, height: simH), "暂停前画布正常")
    paused.receive(pts: pts(2), frame: simFrame(8))
    paused.receive(pts: pts(3), frame: simFrame(16))
    paused.discard()   // 对应 promptSave / resumeAfterSavePanel 的 `resetFrameState` → `pipeline.reset()`
    tb.expectEqual(paused.pendingCount, 0, "暂停时环里的帧全部丢掉")
    let pauseCanvas = paused.canvas
    // 恢复后：新帧的位移参照重新开始（不把暂停期旧帧当中间帧补进去）
    paused.receive(pts: pts(100), frame: simFrame(20))
    tb.expectEqual(paused.drain(), 1, "恢复后第一帧被消费")
    tb.expect(paused.lastResult?.grewCanvas == true, "恢复后第一帧正常拼入")
    tb.expectEqual(paused.stats.backfillFrames, 0, "恢复后不会拿暂停期的旧帧补拼")
    tb.expectBufferEqual(paused.canvas, streamCrop(simContent, y: 0, width: simW, height: 20 + simH),
                         "画布 = 内容 0..180（暂停期旧帧没被拼进去）")
    tb.expect(pauseCanvas != nil, "暂停期间画布一直留着")
    // 再喂一帧一模一样的：位移 0 → 管线自己就跳过了（不白拷像素）
    paused.receive(pts: pts(101), frame: simFrame(20))
    tb.expectEqual(paused.drain(), 0, "和上一帧一模一样（位移 0）→ 跳过，不喂会话")
    tb.expectEqual(paused.stats.processed, 2, "处理帧数不涨（基准 + 恢复后第一帧）")
    tb.expectEqual(paused.pendingCount, 1, "位移 0 的帧留在环里（够位移之前一直留着）")

    // ============================================================
    // MARK: - 静止画面不攥住 SCStream 的采样缓冲（没选中帧时环里只留最新两帧）
    // 回归：环里的帧每帧攥着一块 CVPixelBuffer，采样缓冲池被占满后 SCStream 直接停摆 ——
    // 画面静止时 shift == 0 全被 skip、一帧都不会被消费，环里越攒越多，之后怎么滚都没帧进来
    // ============================================================

    let idle = StreamHarness()
    idle.receive(pts: pts(1), frame: simFrame(0))
    tb.expectEqual(idle.drain(), 1, "静止画面：基准帧被消费")
    // 画面不动：后面几帧一模一样 → 位移 0 → 全被跳过，一帧都不会被消费
    for index in 2...7 {
        idle.receive(pts: pts(index), frame: simFrame(0))
    }
    tb.expectEqual(idle.drain(), 0, "静止画面：位移 0 的帧全部跳过（不喂会话）")
    tb.expectEqual(idle.pendingCount, 2, "没选中帧时环里只留最新两帧（不把 CVPixelBuffer 攒满缓冲池）")
    tb.expectEqual(idle.stats.processed, 1, "静止期间只处理过基准帧")
    // 静止之后画面终于动了：留着的最新两帧 + 新帧照着原逻辑选帧拼入
    idle.receive(pts: pts(8), frame: simFrame(40))
    tb.expectEqual(idle.drain(), 1, "静止之后画面动了：位移攒够 → 照常选中")
    tb.expectEqual(idle.lastResult, .appended(direction: .down, newLines: 40), "静止之后照常拼入 40 行")
    tb.expectEqual(idle.pendingCount, 0, "拼完环里不留帧")
    tb.expectBufferEqual(idle.canvas, streamCrop(simContent, y: 0, width: simW, height: 40 + simH),
                         "静止之后画布 = 内容 0..200 逐像素一致")

    // 只留最新两帧仍够给大跳当补拼素材：4 帧都太密（位移 4/8/12/16 < 20 = 1/8 帧高）→ 只留位移 12、16 两帧
    let trimmed = StreamHarness()
    trimmed.receive(pts: pts(1), frame: simFrame(0))
    trimmed.drain()
    for (offset, y) in [4, 8, 12, 16].enumerated() {
        trimmed.receive(pts: pts(offset + 2), frame: simFrame(y))
    }
    tb.expectEqual(trimmed.drain(), 0, "4 帧都太密 → 一帧都不选")
    tb.expectEqual(trimmed.pendingCount, 2, "只留最新两帧（位移 12、16 的两帧）")
    trimmed.receive(pts: pts(6), frame: simFrame(152))
    tb.expectEqual(trimmed.drain(), 1, "大跳帧（位移 152）被选中")
    tb.expect(trimmed.lastResult?.grewCanvas == true,
              "留下的两帧够补拼：大跳照样拼回（实际 \(String(describing: trimmed.lastResult))）")
    tb.expectEqual(trimmed.stats.backfillFrames, 2, "补拼喂了留下的 2 帧")
    tb.expectEqual(trimmed.stats.backfillRecovered, 1, "补拼后重试原帧成功")
    tb.expectBufferEqual(trimmed.canvas, streamCrop(simContent, y: 0, width: simW, height: 152 + simH),
                         "补拼后画布 = 内容 0..312 逐像素一致")

    // ---- 引用计数 payload：验「没被选中的旧帧真的被释放」（不是只把 pendingCount 变小）----
    TrackedPayload.live = 0
    var trackedFeeds = 0
    let trackedPipeline = StreamFramePipeline<TrackedPayload>(
        isHorizontal: { false },
        signatures: { frame, _ in FrameChangeProbe.lineSignatures(frame.payload.buffer.view) },
        frameLines: { frame, _ in frame.payload.buffer.height },
        feed: { _, _ in trackedFeeds += 1; return nil },
        shouldStop: { false }
    )
    // 6 帧一模一样的画面：第一帧被选中（还没基准），其余 5 帧位移 0 全跳过 → 只留最新两帧
    for index in 1...6 {
        _ = trackedPipeline.enqueue(pts: pts(index), payload: TrackedPayload(simFrame(0)))
    }
    var trackedConsumed = 0
    while trackedPipeline.consumeNextReadyFrame() { trackedConsumed += 1 }
    tb.expectEqual(trackedConsumed, 1, "引用计数 payload：只消费了 1 帧（基准帧）")
    tb.expectEqual(trackedFeeds, 1, "引用计数 payload：只喂过 1 次会话")
    tb.expectEqual(trackedPipeline.pendingCount, 2, "引用计数 payload：环里只留最新两帧")
    tb.expectEqual(TrackedPayload.live, 2,
                   "旧帧的像素引用真的被释放（只有环里留下的 2 帧 payload 还活着，实际 \(TrackedPayload.live)）")
    // 画面动了：位移 40 行 → 选中拼入；选中的帧和环里留下的旧帧之后都释放掉
    _ = trackedPipeline.enqueue(pts: pts(7), payload: TrackedPayload(simFrame(40)))
    tb.expect(trackedPipeline.consumeNextReadyFrame(), "引用计数 payload：位移够的新帧被选中")
    tb.expectEqual(trackedPipeline.pendingCount, 0, "引用计数 payload：拼完环里不留帧")
    tb.expectEqual(TrackedPayload.live, 0, "拼完环里不留任何 payload（选中的帧也释放了）")
    // 暂停 / 结束的 reset 也要把环里 payload 放掉
    _ = trackedPipeline.enqueue(pts: pts(8), payload: TrackedPayload(simFrame(40)))
    _ = trackedPipeline.enqueue(pts: pts(9), payload: TrackedPayload(simFrame(48)))
    tb.expectEqual(TrackedPayload.live, 2, "两帧在环里（2 个 payload 活着）")
    trackedPipeline.reset()
    tb.expectEqual(TrackedPayload.live, 0, "reset 后环里的 payload 全部释放")

    // ============================================================
    // MARK: - 流停摆看门狗 StreamWatchdog（超时没有任何 sample 回调 → 判停摆、回退轮询）
    // ============================================================

    var watchdog = StreamWatchdog(startedAt: 10)
    tb.expect(!watchdog.isSilent(at: 11.5), "起流后 1.5 秒内没有回调 → 不算停摆")
    tb.expect(!watchdog.isSilent(at: 11.99), "还差 0.01 秒到阈值 → 不算停摆")
    tb.expect(watchdog.isSilent(at: 12.0), "起流后满 2 秒没任何回调 → 判停摆")
    watchdog.noteCallback(at: 12.5)
    tb.expect(!watchdog.isSilent(at: 13.0), "有回调就重新计时")
    tb.expect(!watchdog.isSilent(at: 14.49), "从最后一次回调起 1.99 秒 → 不算停摆")
    tb.expect(watchdog.isSilent(at: 14.5), "从最后一次回调起满 2 秒 → 判停摆")
    tb.expectEqual(StreamWatchdog.silenceTimeout, 2.0, "停摆阈值 2 秒")
    tb.expectEqual(StreamWatchdog.checkInterval, 0.5, "看门狗检查间隔 0.5 秒")

    // ============================================================
    // MARK: - 横向滚动：会话锁定 .right 后按列指纹选帧，流程与垂直一致
    // ============================================================

    let hsW = 160, hsH = 64
    let hsContent = streamContent(width: 500, height: hsH, seed: 23)
    func hsFrame(_ x: Int) -> PixelBuffer { streamColumnCrop(hsContent, x: x, width: hsW, height: hsH) }

    let hs = StreamHarness(candidateDirections: [.down, .up, .right, .left])
    hs.receive(pts: pts(1), frame: hsFrame(0))
    tb.expectEqual(hs.drain(), 1, "横向：基准帧被消费")
    tb.expectEqual(hs.lastResult, .started, "横向：基准帧 → started")
    tb.expect(hs.feedHints == [nil], "横向：基准帧没有位移提示")
    // 第二帧：方向还没锁定（会话在选择之后才识别），位移按行指纹估不出来 → 交给会话 → 锁成 .right
    hs.receive(pts: pts(2), frame: hsFrame(24))
    tb.expectEqual(hs.drain(), 1, "横向：第二帧被消费（方向未定，交给会话判断）")
    tb.expectEqual(hs.session.direction, .right, "横向：会话锁定向右")
    tb.expectBufferEqual(hs.canvas, streamColumnCrop(hsContent, x: 0, width: 24 + hsW, height: hsH),
                         "横向：画布 = 内容 0..184 列")
    // 第三帧：指纹轴向从行换成列（上一帧的基准是行指纹）→ 当没有基准，这一帧交给会话 → 拼入 8 列
    hs.receive(pts: pts(3), frame: hsFrame(32))
    tb.expectEqual(hs.drain(), 1, "横向：换轴向后的第一帧当没有基准 → 交给会话")
    tb.expect(hs.feedHints == [nil, nil, nil], "横向：轴向刚切换那帧没有提示")
    tb.expectBufferEqual(hs.canvas, streamColumnCrop(hsContent, x: 0, width: 32 + hsW, height: hsH),
                         "横向：画布 = 内容 0..192 列")
    // 第四 / 五帧：基准已是列指纹 → 位移 8 / 16 列（占列宽 5% / 10%）→ 太密跳过。
    // 若还在用行指纹，这两帧会算出 nil 被当成「估不出 → 交给会话」，白拷两次像素
    hs.receive(pts: pts(4), frame: hsFrame(40))
    hs.receive(pts: pts(5), frame: hsFrame(48))
    tb.expectEqual(hs.drain(), 0, "横向：位移 8 / 16 列（<1/8 列宽）→ 列指纹判为太密 → 跳过")
    tb.expectEqual(hs.pendingCount, 2, "横向：太密的帧留在环里当补拼素材")
    // 大跳（相对上一处理帧 152 列，重叠只剩 8 列）→ 处理 → 失败 → 中间帧补拼 → 重试成功
    hs.receive(pts: pts(6), frame: hsFrame(184))
    tb.expectEqual(hs.drain(), 1, "横向：大跳帧被消费")
    tb.expectEqual(hs.stats.selected, 4, "横向：选中 4 帧（基准 + 锁方向 + 换轴向 + 大跳帧）")
    tb.expectEqual(hs.stats.skipped, 2, "横向：跳过 2 帧（太密的那两帧）")
    tb.expectEqual(hs.stats.failureTotal, 1, "横向：大跳帧第一次失败被计数 1 次")
    tb.expectEqual(hs.stats.backfillFrames, 2, "横向：补拼按时间序喂了 2 个中间帧")
    tb.expectEqual(hs.stats.backfillRecovered, 1, "横向：补拼后重试原帧成功 → 补回 1 次")
    tb.expectBufferEqual(hs.canvas, streamColumnCrop(hsContent, x: 0, width: 184 + hsW, height: hsH),
                         "横向：补拼后画布 = 内容 0..344 列逐像素一致")

    // 轴向由注入的 isHorizontal 决定（控制器的判据 = 会话锁定的方向）：强制横向下，
    // 连第二帧的 8 列位移也能被列指纹认出来并跳过
    let forced = StreamHarness(candidateDirections: [.down, .up, .right, .left])
    forced.horizontalOverride = true
    forced.receive(pts: pts(1), frame: hsFrame(0))
    tb.expectEqual(forced.drain(), 1, "强制横向：基准帧被消费")
    forced.receive(pts: pts(2), frame: hsFrame(8))
    tb.expectEqual(forced.drain(), 0, "强制横向：位移 8/160 列 → 列指纹判为太密 → 跳过（行指纹会算成 nil 而误处理）")
    tb.expectEqual(forced.pendingCount, 1, "强制横向：太密的帧留在环里")

    // ============================================================
    // MARK: - 回退轮询后的统计口径：轮询帧单记 polled，不污染流式的「跳过」
    // ============================================================

    let fallback = StreamHarness()
    fallback.receive(pts: pts(1), frame: simFrame(0))
    fallback.receive(pts: pts(2), frame: simFrame(8))
    fallback.receive(pts: pts(3), frame: simFrame(16))
    fallback.drain()   // 只处理基准帧，两帧太密的留在环里
    tb.expectEqual(fallback.stats.received, 3, "流式收帧 3 帧")
    tb.expectEqual(fallback.stats.selected, 1, "只选中基准帧（两帧太密留着）")
    tb.expectEqual(fallback.stats.skipped, 2, "两帧太密 → 跳过 2")
    // 流被系统停掉 → 回退轮询：控制器丢掉环里的流帧（`discardStreamFrames`），之后逐帧走轮询
    fallback.discard()
    fallback.recordFallback()
    for _ in 0..<5 { fallback.poll(simFrame(24)) }
    tb.expectEqual(fallback.stats.skipped, 2, "回退轮询后跳过数不变（轮询帧不算「被选帧跳过」）")
    tb.expectEqual(fallback.stats.polled, 5, "轮询收帧 5 帧单列")
    tb.expectEqual(fallback.stats.received, 3, "轮询帧不进流式收帧数")
    tb.expectEqual(fallback.stats.processed, 6, "处理帧数 = 基准 1 + 轮询 5（两条路径共用一份）")
    let mixedSummary = fallback.stats.summary
    tb.expectContains(mixedSummary, "收帧 3", "汇总里的收帧数只含流式")
    tb.expectContains(mixedSummary, "跳过 2", "汇总里的跳过数只含流式被跳过的帧")
    tb.expectContains(mixedSummary, "轮询收帧 5", "汇总里带上轮询收帧数")
    tb.expectContains(mixedSummary, "回退轮询 1 次", "汇总里带上回退次数")

    if tb.failures == 0 {
        print("✅ 长截图流式抓帧 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图流式抓帧 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
