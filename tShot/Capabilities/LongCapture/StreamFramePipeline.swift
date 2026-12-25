import CoreMedia
import Foundation

/// 流式抓帧的**消费侧**管线（纯逻辑，不依赖 AppKit / UI / 像素缓冲类型，可单测）：
/// 持有 PTS 环、指纹缓存（按入环序号 + 轴向）、上次已处理帧的 PTS 与指纹、流式诊断计数，
/// 并实现完整的 drain 决策循环：
/// 「消费环 → 按位移选帧 → 喂帧 → 拼不上时按时间序补拼中间帧 → 重试原帧 → dropUpTo」。
///
/// 为什么要单独拎出来：这些状态全挤在 `LongCaptureController` 里时，端到端行为（太密的帧跳过、
/// 大跳失败后用中间帧补拼、暂停丢弃旧帧）只能在测试里照抄一遍循环来验；现在控制器只负责
/// 「收帧回调转交 / 把像素画进 mmap 帧缓冲 / 刷预览 / 回退轮询」，行为全在这里被真实地测到。
///
/// 线程分工（与控制器里的约定一一对应）：
/// - `enqueue`（流回调线程，任意线程）只碰环和「是否已排过消费」标记，内部 `lock` 保护；
/// - 其余成员（`consumeNextReadyFrame` / `reset` / `stats`）**只在消费线程上读写**
///   （`LongCaptureController.workQueue`，串行队列），因此不再额外加锁 —— 和 `LongCaptureSession`
///   一样，线程纪律由调用方保证。
///
/// `Payload` 是泛型：控制器用 `CVPixelBuffer`（不拷像素就能算指纹），单测用 `PixelBuffer`。
/// 依赖（取指纹、取滚动轴帧长、把 payload 喂给会话、当前是否横向、是否该停手）全部用闭包注入，
/// 管线自己不认识像素缓冲。
final class StreamFramePipeline<Payload> {
    typealias Frame = StreamFrameRing<Payload>.Frame

    // MARK: 注入的依赖

    /// 当前会话识别出的滚动轴是不是横向（已锁定 .left / .right）。会话一锁定方向就立刻改变选帧用的
    /// 指纹轴向，所以每轮消费都重新问一次，不能缓存。
    private let isHorizontal: () -> Bool
    /// 一帧某个轴向的指纹（行指纹 / 列指纹）；`nil` = 这帧算不出（像素格式不认识 / 尺寸非法）→ 跳过它
    private let signatures: (Frame, Bool) -> [UInt64]?
    /// 一帧在滚动轴方向的「帧长」（行高 / 列宽）：算位移比例的分母
    private let frameLines: (Frame, Bool) -> Int
    /// 把一帧交给会话（拷像素 + 去重 + 配准拼接），返回会话结果；`nil` = 这帧没真的喂进去
    /// （暂停 / 结束 / 画不进帧缓冲）。`shiftLines` 是选帧时已算好的位移提示，不必再算一遍。
    private let feed: (Frame, Int?) -> LongCaptureSession.FrameResult?
    /// 暂停或结束了？中间帧补拼途中遇到就停手（不能把暂停期间的帧拼进恢复后的画布）
    private let shouldStop: () -> Bool

    // MARK: 状态

    /// 环的锁：流回调 `enqueue` 与消费线程取帧之间唯一共享的部分
    private let lock = NSLock()
    private var ring: StreamFrameRing<Payload>
    /// 已经排了一次消费任务（60fps 下不必每帧都往 workQueue 抛一次）
    private var drainScheduled = false

    /// 指纹缓存：同一帧在 60fps 下会被反复比较（选帧时每帧都要比一次），指认一次就够
    private struct SignatureKey: Hashable {
        let frameID: Int
        let horizontal: Bool
    }
    private var signatureCache: [SignatureKey: [UInt64]] = [:]
    /// 上次真正喂给会话的那一帧的 PTS：中间帧补拼只认它之后、当前帧之前的帧（只在消费线程上读写）
    private var lastProcessedPTS: CMTime?
    /// 上次处理帧的指纹：估下一帧位移用；`lastSignaturesHorizontal` 记住它是行指纹（垂直）还是
    /// 列指纹（横向）——换了轴向就当没有基准，下一帧直接处理（只在消费线程上读写）
    private var lastSignatures: [UInt64]?
    private var lastSignaturesHorizontal = false

    /// 本会话的诊断计数（与控制器共用一份，只在消费线程上读写）：
    /// 流式字段（收帧 / 选中 / 中间帧补拼）由管线自己记；处理 / 拼入 / 失败分类 / 轮询收帧 / 回退
    /// 由控制器在同一个消费线程上记。
    var stats = LongCaptureStats()

    init(capacity: Int = StreamFramePolicy.ringCapacity,
         isHorizontal: @escaping () -> Bool,
         signatures: @escaping (Frame, Bool) -> [UInt64]?,
         frameLines: @escaping (Frame, Bool) -> Int,
         feed: @escaping (Frame, Int?) -> LongCaptureSession.FrameResult?,
         shouldStop: @escaping () -> Bool) {
        self.ring = StreamFrameRing<Payload>(capacity: capacity)
        self.isHorizontal = isHorizontal
        self.signatures = signatures
        self.frameLines = frameLines
        self.feed = feed
        self.shouldStop = shouldStop
    }

    /// 环里当前有几帧（诊断 / 测试用；要在消费线程上读）
    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ring.count
    }

    // MARK: - 收帧（流回调线程）

    /// 把回调来的一帧塞进有界 PTS 环（不拷像素）。
    /// - Returns: true = 需要排一次消费任务（环里原本没有待排的消费）；false = 已经排过 / 没入环
    @discardableResult
    func enqueue(pts: CMTime, payload: Payload) -> Bool {
        lock.lock()
        ring.append(pts: pts, payload: payload)
        let needSchedule = !drainScheduled
        if needSchedule { drainScheduled = true }
        lock.unlock()
        return needSchedule
    }

    // MARK: - 消费（消费线程）

    /// 消费环里「攒够位移」的那一帧：按位移选帧 → 喂帧 → 拼不上时按时间序补拼中间帧 → 重试原帧 → dropUpTo。
    /// 没有够位移的帧时只留最新两帧像素（其余立刻放掉，别攥着 SCStream 的采样缓冲把它憋停）。
    /// - Returns: true = 消费掉了一帧（调用方可以继续看环里还有没有下一帧）；
    ///   false = 环里没有够位移的帧（最新两帧留下当候选 / 补拼素材，更旧的已放掉）或环已空。
    @discardableResult
    func consumeNextReadyFrame() -> Bool {
        let horizontal = isHorizontal()
        let snapshot = lock.withLock { () -> (frames: [Frame], enqueued: Int) in
            drainScheduled = false   // 放开排期：消费期间新到的帧会再排一次
            return (ring.frames, ring.enqueuedCount)
        }
        // 收帧数直接取环的累计入环数（单调递增、`removeAll` 也不归零）—— 不需要「取大值」兜底
        stats.received = snapshot.enqueued
        pruneSignatureCache(keeping: snapshot.frames)
        let pending = lastProcessedPTS.map { after in
            snapshot.frames.filter { CMTimeCompare($0.pts, after) > 0 }
        } ?? snapshot.frames
        guard let chosen = selectFrame(from: pending, horizontal: horizontal) else {
            // 没攒够位移的帧不能一直攥在环里：环里每一帧都持有 SCStream 交来的 `CVPixelBuffer`，
            // 而 SCStream 的采样缓冲池只有几块 —— 被我们攥满之后流就直接停摆、再也不回调新帧。
            // 画面静止时（所有帧 shift == 0，全被 skip）正好踩中：一帧都不会被消费，环里越攒越多，
            // 之后用户怎么滚都没有帧进来，画布永远停在首帧（方向提示却照常显示）。
            // 只留最新两帧：它们仍是相对 `lastSignatures` 累计位移最大的候选帧，也给大跳时当中间补拼素材。
            if pending.count > StreamFramePolicy.maxPendingWithoutSelection {
                let cutoff = pending[pending.count - StreamFramePolicy.maxPendingWithoutSelection - 1]
                lock.withLock { _ = ring.dropUpTo(cutoff.pts) }
            }
            return false
        }
        consume(chosen.frame, shiftLines: chosen.shiftLines, horizontal: horizontal)
        return true
    }

    /// 丢掉环里所有帧 + 「上次已处理帧」状态（暂停 / 恢复 / 结束 / 回退时用：
    /// 不能把暂停期间的旧帧拼进恢复后的画布）。累计收帧数（`stats.received`）保持不动。
    func reset() {
        lock.lock()
        ring.removeAll()
        drainScheduled = false
        lock.unlock()
        lastProcessedPTS = nil
        lastSignatures = nil
        lastSignaturesHorizontal = false
        signatureCache.removeAll()
    }

    // MARK: - 选帧 / 喂帧

    /// 从待处理帧里挑一帧：位移攒到 ≥ 1/8 帧长才处理（太密的帧留在环里当补拼素材）。
    /// - Returns: nil = 都还太密（等后面的帧攒够位移）
    private func selectFrame(from pending: [Frame], horizontal: Bool) -> (frame: Frame, shiftLines: Int?)? {
        for frame in pending {
            guard let current = cachedSignatures(for: frame, horizontal: horizontal) else { continue }
            let shift: Int?
            if let previous = lastSignatures, lastSignaturesHorizontal == horizontal {
                shift = FrameChangeProbe.estimateShift(previous: previous, current: current)
            } else {
                shift = nil
            }
            if StreamFramePolicy.decide(shiftLines: shift,
                                        frameLines: frameLines(frame, horizontal)) == .process {
                return (frame, shift)
            }
        }
        return nil
    }

    /// 处理选中的那一帧：喂原帧 → 拼不上且环里还有「上次已处理帧之后、这一帧之前」的中间帧时，
    /// 按时间顺序把中间帧逐帧喂给会话（每帧都走正常配准 / 校验，**不猜位移、不做链式位置推断**），
    /// 中间帧真的补上了内容再重试原来那帧。
    private func consume(_ frame: Frame, shiftLines: Int?, horizontal: Bool) {
        let previousPTS = lastProcessedPTS
        stats.selected += 1
        var result = feedAt(frame, hint: shiftLines, horizontal: horizontal)
        if case .failed(let failure)? = result {
            let intermediates = lock.withLock { ring.intermediates(after: previousPTS, before: frame.pts) }
            if StreamFramePolicy.shouldBackfill(failure: failure, intermediateCount: intermediates.count) {
                var canvasGrew = false
                for middle in intermediates {
                    guard !shouldStop() else { break }
                    stats.backfillFrames += 1
                    if feedAt(middle, hint: nil, horizontal: horizontal)?.grewCanvas == true { canvasGrew = true }
                }
                // 中间帧真的补上了内容才重试原帧（否则重试必然还是同样的失败，白花一次配准）。
                // 重试不给提示：画布尾部现在是最后一个中间帧，选帧时那个位移的基准已经不对了，
                // 让上层按画布重新估一次更准
                if canvasGrew, !shouldStop() {
                    result = feedAt(frame, hint: nil, horizontal: horizontal)
                    if result?.grewCanvas == true { stats.backfillRecovered += 1 }
                }
            }
        }
        // 无论成没成，这一帧都算「处理过了」：环里不比它新的帧不再当中间帧用（否则会反复补拼同一帧）
        lastProcessedPTS = frame.pts
        lock.withLock { _ = ring.dropUpTo(frame.pts) }
    }

    /// 喂一帧给会话，并把「上次处理帧的指纹」更新成它（下次选帧拿它当位移基准）
    private func feedAt(_ frame: Frame, hint: Int?, horizontal: Bool) -> LongCaptureSession.FrameResult? {
        if let current = cachedSignatures(for: frame, horizontal: horizontal) {
            lastSignatures = current
            lastSignaturesHorizontal = horizontal
        }
        return feed(frame, hint)
    }

    /// 一帧的指纹（按入环序号 + 轴向缓存，同一帧不重复算）
    private func cachedSignatures(for frame: Frame, horizontal: Bool) -> [UInt64]? {
        let key = SignatureKey(frameID: frame.id, horizontal: horizontal)
        if let cached = signatureCache[key] { return cached }
        guard let computed = signatures(frame, horizontal) else { return nil }
        signatureCache[key] = computed
        return computed
    }

    /// 丢掉已经不在环里的指纹缓存（环最多 8 帧，顺手 prune 一下）
    private func pruneSignatureCache(keeping frames: [Frame]) {
        guard signatureCache.count > frames.count else { return }
        let alive = Set(frames.map(\.id))
        signatureCache = signatureCache.filter { alive.contains($0.key.frameID) }
    }
}
