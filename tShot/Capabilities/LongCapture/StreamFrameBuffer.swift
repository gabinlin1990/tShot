import CoreMedia
import Foundation

/// 流式抓帧的 PTS 环缓冲（纯逻辑，可单测）。
///
/// 为什么要有环：`SCStream` 以 ~60fps 连续回调，**不能每帧都拷像素 + 配准**（白耗 CPU，
/// 一帧 1920×1200 的 32BGRA 就是 9MB），也**不能把中间帧全丢了**（相邻两帧重叠不足时会拼不上）。
/// 所以：
/// - 回调侧只把 `(PTS, 负载)` 塞进环，有界（满了挤掉最旧的），不滞留过多像素缓冲；
/// - 消费侧（workQueue）按位移挑帧，只把决定处理的那帧拷进复用的 mmap 帧缓冲；
/// - 拼不上时，环里「上次已处理帧之后、当前帧之前」的中间帧还在，可以按时间顺序逐帧补拼。
///
/// 纯值类型，跨线程访问由调用方加锁（见 `LongCaptureController.ringLock`）。
struct StreamFrameRing<Payload> {
    /// 环里的一帧：入环序号（PTS 相同也能区分先后）+ 采集时间戳 + 负载
    struct Frame {
        let id: Int
        let pts: CMTime
        let payload: Payload
    }

    let capacity: Int
    /// 环里的帧，按 PTS 升序（入环顺序）
    private(set) var frames: [Frame] = []
    /// 本会话累计入环帧数（统计「收帧数」用，**不**随 `removeAll` 归零）
    private(set) var enqueuedCount = 0
    private var nextID = 1

    init(capacity: Int = StreamFramePolicy.ringCapacity) {
        self.capacity = max(1, capacity)
    }

    var count: Int { frames.count }
    var isEmpty: Bool { frames.isEmpty }
    var newest: Frame? { frames.last }

    /// 入环（满了先挤掉最旧的一帧），返回新入环的那一帧
    @discardableResult
    mutating func append(pts: CMTime, payload: Payload) -> Frame {
        while frames.count >= capacity { frames.removeFirst() }
        let frame = Frame(id: nextID, pts: pts, payload: payload)
        nextID += 1
        enqueuedCount += 1
        frames.append(frame)
        return frame
    }

    /// 丢掉 PTS 不晚于 `pts` 的帧（这些帧已经处理过 / 不可能再当中间帧），返回丢掉的帧数
    @discardableResult
    mutating func dropUpTo(_ pts: CMTime) -> Int {
        let before = frames.count
        frames.removeAll { CMTimeCompare($0.pts, pts) <= 0 }
        return before - frames.count
    }

    /// 还没处理过（PTS 晚于 `after`）的帧，按时间顺序；`after == nil` = 一帧都没处理过
    func pending(after: CMTime?) -> [Frame] {
        guard let after else { return frames }
        return frames.filter { CMTimeCompare($0.pts, after) > 0 }
    }

    /// 中间帧候选：`after` 之后、`before` 之前的帧，按时间顺序（升序）。
    /// `after == nil` = 还没处理过任何帧（环里所有比 `before` 早的帧都算）
    func intermediates(after: CMTime?, before: CMTime) -> [Frame] {
        frames.filter { frame in
            if let after, CMTimeCompare(frame.pts, after) <= 0 { return false }
            return CMTimeCompare(frame.pts, before) < 0
        }
    }

    /// 清空（暂停 / 恢复 / 结束 / 回退时丢掉旧帧；`enqueuedCount` 保持累计）
    mutating func removeAll() {
        frames.removeAll()
    }
}

/// 流式抓帧的选帧 / 中间帧补拼决策（纯逻辑，可单测）。
enum StreamFramePolicy {
    /// 环里最多留几帧（60fps 下 ≈ 130ms 历史；1920×1200 的 32BGRA 一帧约 9MB，8 帧 ≈ 70MB 上限）
    static let ringCapacity = 8
    /// 位移攒到帧高的这个比例才处理这一帧。目标仍是 `CapturePacer.targetShiftFraction`（1/4 帧高），
    /// 但 60fps 下逐帧位移小得多：超过 1/8 就足够配准（留 7/8 重叠），再等只会把环里能当补拼素材的
    /// 中间帧挤掉；低于 1/8 先不拷像素，等位移攒够。
    /// 位移再大也只有这一个门槛（没有「上限」）：超过半帧、甚至接近整帧照样送去处理，
    /// 拼不上的判定和中间帧补拼由会话与 `shouldBackfill` 负责 —— 选帧侧多设一道上限只会
    /// 把「本来就该交给会话判」的帧无限期留在环里
    static let minimumShiftFraction = 0.125

    enum Decision: Equatable {
        /// 位移太小（画面几乎没动）：留在环里，等后面的帧攒够位移
        case skip
        /// 拿去拷像素 + 喂会话
        case process
    }

    /// 选帧决策：只有一个门槛（`minimumShiftFraction`）—— 位移攒够了就处理，攒不够就留在环里等后面几帧。
    /// 位移特别大（快没重叠 / 几乎整屏都变了）也照样处理：交给会话判失败再用中间帧补拼，
    /// 比在选帧侧凭空设一道「上限」更可控（那种上限和门槛判断等价，只是多一处误导）。
    /// - Parameter shiftLines: 相对「上次已处理帧」的**带符号**位移估计（正 = 向下 / 向右滚，负 = 向上 / 向左滚）；
    ///   只看幅度（`abs`），方向交给会话；nil = 估不出 / 还没处理过帧
    /// - Parameter frameLines: 滚动轴方向的帧长（行高 / 列宽）
    static func decide(shiftLines: Int?, frameLines: Int) -> Decision {
        guard frameLines > 0 else { return .process }
        guard let shiftLines else { return .process }   // 估不出（内容变化太大 / 尺寸变了）：交给会话判断
        let fraction = Double(abs(shiftLines)) / Double(frameLines)
        guard fraction > 0 else { return .skip }       // 和上次已处理的帧一模一样
        return fraction >= minimumShiftFraction ? .process : .skip
    }

    /// 没有攒够位移的帧时，环里最多留几帧像素（其余立刻放掉）。
    /// 环里的帧每帧攥着一块 SCStream 交来的 `CVPixelBuffer`，而采样缓冲池只有几块 ——
    /// 攥满之后 SCStream 直接停摆、再也不回调新帧（画面静止时全被 skip、一帧都不会被消费，正好踩中）。
    /// 留最新两帧：仍是相对上次已处理帧累计位移最大的候选，也给大跳时当中间补拼素材；再多就又会占满缓冲池。
    static let maxPendingWithoutSelection = 2

    /// 拼不上时要不要用中间帧补拼。
    /// 只有「重叠不足 / 置信不足」这类**靠更密的帧能救**的失败才补；尺寸不一致（帧和画布对不上）
    /// 与歧义（重复内容，宁可不拼）补了也没用，白花 CPU 还可能多出一次失败计数。
    static func shouldBackfill(failure: StitchFailure, intermediateCount: Int) -> Bool {
        guard intermediateCount > 0 else { return false }
        switch failure {
        case .insufficientOverlap, .lowConfidence: return true
        case .sizeMismatch, .ambiguous: return false
        }
    }
}

/// 流式抓帧「停摆」看门狗（纯逻辑可单测）：SCStream 正常时以 ~60fps 回调（包括 idle 状态帧），
/// 一旦超过 `silenceTimeout` 没有任何 sample 回调，就认为流停摆了（比如采样缓冲池被别的因素占满 /
/// 系统把流挂起）—— 上层据此回退轮询抓帧，不让长截图整个卡死在首帧。
/// 时间基准用单调时钟（`ProcessInfo.systemUptime`），不怕系统时间跳变。
struct StreamWatchdog {
    /// 多久没有任何 sample 回调算停摆：正常回调间隔 ~16ms，留足余量不被偶发抖动误判
    static let silenceTimeout: TimeInterval = 2.0
    /// 看门狗检查间隔
    static let checkInterval: TimeInterval = 0.5

    /// 最近一次「有生命迹象」的时刻：起流时刻，或最近一次 sample 回调
    private(set) var lastAliveAt: TimeInterval

    init(startedAt uptime: TimeInterval) {
        self.lastAliveAt = uptime
    }

    /// 收到一次 sample 回调（任何状态、包括被过滤掉的 idle 帧都算流还活着）
    mutating func noteCallback(at uptime: TimeInterval) {
        lastAliveAt = uptime
    }

    /// 到 `uptime` 为止是否已静默满阈值（没有任何回调 ≥ `silenceTimeout`）
    func isSilent(at uptime: TimeInterval) -> Bool {
        uptime - lastAliveAt >= Self.silenceTimeout
    }
}

/// 长截图每会话的诊断计数（纯逻辑，可单测）：会话结束只打一条汇总，不逐帧刷屏。
/// 轮询抓帧与流式抓帧共用一份（处理 / 拼入 / 失败分类两边都记），但**收帧口径分开**：
/// - `received` / `selected` / `skipped` 只说流式抓帧（进环的帧数 / 选中处理的帧数 / 被跳过的帧数）；
/// - `polled` 只说回退后轮询抓到的帧数 —— 轮询帧不是被「选帧」挑出来的，混进 `received`
///   会让 `skipped = received - selected` 把每一帧轮询帧都算成「跳过」，诊断数字就没意义了。
struct LongCaptureStats: Equatable {
    /// 收帧数（流式）：进环的完整帧（`SCFrameStatus == .complete`），`removeAll` 也不归零（累计口径）
    var received = 0
    /// 选帧时选中处理的帧数（流式专用：`received - selected` 就是被跳过的帧数）
    var selected = 0
    /// 轮询收帧数（回退轮询 / 关掉流式开关时抓到的帧）：不参与 `skipped` 口径
    var polled = 0
    /// 处理帧数：真正拷进帧缓冲并喂给 `LongCaptureSession` 的帧（含中间帧补拼与重试）
    var processed = 0
    /// 拼入次数：会话接受了并让画布长高（首帧 + 追加）
    var appended = 0
    /// 画面没动（和上一帧一样）
    var ignored = 0
    /// 到最大长度上限
    var limitReached = 0
    /// 拼不上的失败分类计数
    var sizeMismatch = 0
    var insufficientOverlap = 0
    var lowConfidence = 0
    var ambiguous = 0
    /// 中间帧补拼：喂了几帧、补回几次（补拼后重试原帧成功）
    var backfillFrames = 0
    var backfillRecovered = 0
    /// 回退到轮询抓帧的次数（流起不来 / 中途被系统停掉）
    var fallbacks = 0

    /// 流式抓帧里没处理的帧数（位移太小被跳过的 + 暂停时丢弃的）；轮询帧不计入
    var skipped: Int { max(0, received - selected) }
    var failureTotal: Int { sizeMismatch + insufficientOverlap + lowConfidence + ambiguous }

    /// 记一帧喂给会话的结果
    mutating func record(_ result: LongCaptureSession.FrameResult) {
        switch result {
        case .started, .appended: appended += 1
        case .ignored: ignored += 1
        case .limitReached: limitReached += 1
        case .failed(let failure): record(failure)
        }
    }

    /// 记一次拼接失败（按分类计数）
    mutating func record(_ failure: StitchFailure) {
        switch failure {
        case .sizeMismatch: sizeMismatch += 1
        case .insufficientOverlap: insufficientOverlap += 1
        case .lowConfidence: lowConfidence += 1
        case .ambiguous: ambiguous += 1
        }
    }

    /// 会话结束时打进日志的一行汇总（轮询帧数只在真的走过轮询时出现，不必给纯流式会话添噪音）
    var summary: String {
        "长截图抓帧汇总：收帧 \(received) / 跳过 \(skipped)"
            + (polled > 0 ? " / 轮询收帧 \(polled)" : "")
            + " / 处理 \(processed) / 拼入 \(appended)"
            + " / 没动 \(ignored) / 上限 \(limitReached)"
            + " / 失败 \(failureTotal)（重叠不足 \(insufficientOverlap)、置信不足 \(lowConfidence)"
            + "、尺寸不符 \(sizeMismatch)、歧义 \(ambiguous)）"
            + " / 中间帧补拼 \(backfillFrames) 帧、补回 \(backfillRecovered) 次"
            + " / 回退轮询 \(fallbacks) 次"
    }
}

extension LongCaptureSession.FrameResult {
    /// 这一帧真的让画布长高了（首帧建画布 / 追加了新内容）
    var grewCanvas: Bool {
        switch self {
        case .started, .appended: return true
        case .ignored, .limitReached, .failed: return false
        }
    }
}
