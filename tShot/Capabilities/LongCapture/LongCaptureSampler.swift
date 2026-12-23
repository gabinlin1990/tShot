import Foundation

/// 长截图采样 / 拼接的调参（都有默认值，可按需改）
struct LongCaptureTuning: Equatable, Sendable {
    /// 录屏流里每 N 帧分析一帧（1 = 每帧）
    var sampleEveryFrames: Int = 2
    /// dHash 汉明距离 ≤ 它 → 「基本没变」，这一帧丢弃
    var staticDHashDistance: Int = 3
    /// 基准底部的小选区个数
    var probeCount: Int = 3
    /// 小选区宽 / 高（占帧宽 / 帧高的比例）
    var probeWidthFraction: Double = 0.18
    var probeHeightFraction: Double = 0.08
    /// 小选区只在「当前图的上面这个比例」里找
    var searchBandFraction: Double = 0.15
    /// 确认用的「基准底部整块」高度（占帧高比例）
    var confirmBandFraction: Double = 0.15
    /// 模板匹配分数下限（1 = 完全一致）
    var matchScoreThreshold: Double = 0.9
    /// 拼接前重叠区一致性校验的分数下限（1 = 完全一致）；略低于模板匹配阈值，容忍少量动态内容/固定元素
    var overlapScoreThreshold: Double = 0.85
    /// 定时拼接间隔（秒）
    var stitchInterval: TimeInterval = 0.8
    /// 长图最大长度（像素，沿拼接方向）
    var maxLength: Int = 30000
    /// 录屏采样流的帧率（SCStream 的帧率）
    var streamFrameRate: Int = 15
}

/// 「基准 → 当前帧」的位移匹配结果
struct LongCaptureShift: Equatable, Sendable {
    /// 向下滚了多少像素（= 该补进画布的新内容高度）
    let shiftY: Int
    /// 小选区模板匹配的最高分
    let probeScore: Double
    /// 底部整块确认匹配分数
    let confirmScore: Double
    /// 基准底部整块在当前图里匹配到的 y（缓存用）
    let matchedY: Int
}

/// 位移匹配（纯逻辑）：长截图只支持向下滚动。
/// 1. 基准底部取 probeCount 个小选区（水平分布）→ 到当前图上面 searchBandFraction 那一条里模板匹配；
/// 2. 分数最高的那个候选 → 再用「基准底部整块（confirmBandFraction）」在当前图里做确认匹配；
/// 3. 两次都过阈值 → 位移 = 基准带顶部 y − 确认匹配到的 y。
/// `fullRegion = true` 时第 1 步改成整幅图搜（pending 临时帧兜底用）。
enum LongCaptureShiftFinder {

    static func shift(from base: PixelBuffer, to frame: PixelBuffer,
                      tuning: LongCaptureTuning, fullRegion: Bool = false) -> LongCaptureShift? {
        let W = base.width, H = base.height
        guard W > 0, H > 0, frame.width == W, frame.height == H else { return nil }

        let probeW = max(1, Int(Double(W) * tuning.probeWidthFraction))
        let probeH = max(1, Int(Double(H) * tuning.probeHeightFraction))
        let probeY = max(0, H - probeH)
        let searchFraction = fullRegion ? 1.0 : tuning.searchBandFraction
        let searchH = max(1, min(H, Int(Double(H) * searchFraction)))
        let searchY = 0..<searchH

        let probeCount = max(1, tuning.probeCount)
        var bestProbe: TemplateMatch?
        for i in 0..<probeCount {
            let x: Int = probeCount == 1 ? (W - probeW) / 2 : i * max(0, W - probeW) / (probeCount - 1)
            let probe = LongCaptureCrop.crop(base, x: x, y: probeY, width: probeW, height: probeH)
            guard probe.width > 0, probe.height > 0 else { continue }
            guard let match = TemplateMatcher.find(template: probe, in: frame, searchY: searchY) else { continue }
            if bestProbe == nil || match.score > bestProbe!.score { bestProbe = match }
        }
        guard let bestProbe, bestProbe.score >= tuning.matchScoreThreshold else { return nil }

        // 候选位移（小选区顶部在基准里的 y − 当前图里匹配到的 y）
        let candidateShift = probeY - bestProbe.y
        guard candidateShift > 0, candidateShift < H else { return nil }

        // 确认：基准底部整块 → 当前图（在候选位移附近找，快且稳）
        let bandH = max(1, min(H, Int(Double(H) * tuning.confirmBandFraction)))
        let bandY = H - bandH
        let band = LongCaptureCrop.crop(base, x: 0, y: bandY, width: W, height: bandH)
        guard band.height > 0 else { return nil }
        let targetY = bandY - candidateShift
        let margin = max(2, bandH / 8)
        let confirmLow = max(0, targetY - margin)
        let confirmHigh = min(H, targetY + margin + 1)
        guard confirmLow < confirmHigh else { return nil }
        let confirmYRange = confirmLow..<confirmHigh
        guard let confirm = TemplateMatcher.find(template: band, in: frame, searchY: confirmYRange),
              confirm.score >= tuning.matchScoreThreshold else { return nil }

        let shift = bandY - confirm.y
        guard shift > 0, shift < H else { return nil }
        // 重叠区复核：base 的 [shift, H) 行必须和 current 的 [0, H-shift) 行一致，
        // 防止重复内容/错位命中造成后续重复拼接
        guard LongCaptureOverlap.matches(base: base, current: frame, shiftY: shift,
                                         minScore: tuning.overlapScoreThreshold) else { return nil }
        return LongCaptureShift(shiftY: shift, probeScore: bestProbe.score,
                                confirmScore: confirm.score, matchedY: confirm.y)
    }
}

/// 长截图采样判定（纯逻辑）：录屏流里每帧喂进来，按 `sampleEveryFrames` 隔帧分析：
/// 1. 第一帧 → 基准（成为 samples[0]）；
/// 2. 之后先用 dHash 对比最近看过的帧：基本没变 → 丢弃；
/// 3. 变了 → `LongCaptureShiftFinder` 模板匹配（小选区→确认）→ 通过 → 当前帧晋升为新基准
///    （旧基准保留在 samples 里，清掉 pending）→ 循环；
/// 4. 变了但模板没中 → 保留为 pending 临时帧（不晋升基准、后续帧继续跟基准对），
///    拼接到画布尾部；后续新帧会替换它（新 pending 顶掉旧 pending，晋升帧顶掉并清空）。
struct LongCaptureSampler {
    enum Decision: Equatable, Sendable {
        /// 还没到采样帧（sampleEveryFrames）
        case skipped
        /// 第一帧 → 成为基准
        case baseline
        /// dHash 基本没变 → 丢弃
        case unchanged
        /// 通过模板匹配 → 晋升为新基准
        case promoted(shiftY: Int)
        /// 变了但模板匹配没过（滚太快 / 画面大变化）→ 成为 pending 临时帧，不晋升基准
        case rejected
    }

    let tuning: LongCaptureTuning
    /// 被保留下来的采样图（第一张是基准，之后每一张都是晋升过的新基准）
    private(set) var samples: [PixelBuffer] = []
    /// 对应每张采样的 dHash
    private(set) var hashes: [UInt64] = []
    /// 对应每张样本晋升时的位移（samples[0] 为 nil）：拼接直接复用，不再重复做局部模板匹配
    private(set) var sampleShifts: [LongCaptureShift?] = []
    /// 「dHash 变了、但模板匹配没过」的临时帧：**先保留，不晋升成基准**；
    /// 会临时接在画布尾部，后续新帧（新的 rejected 或 promoted）会替换它。
    private(set) var pendingSample: PixelBuffer?
    /// pendingSample 对应的 dHash
    private(set) var pendingHash: UInt64?
    /// 最近一次晋升时算出的位移
    private(set) var lastShift: LongCaptureShift?
    /// 最近一次分析过的帧的 dHash（基准 or 保留的 pending 帧）：dHash 对比用
    private var lastSeenHash: UInt64?
    private var frameCounter = 0
    /// 统计：丢弃的静止帧、失败帧
    private(set) var discardedStaticCount = 0
    private(set) var rejectedCount = 0

    init(tuning: LongCaptureTuning = LongCaptureTuning()) {
        self.tuning = tuning
    }

    mutating func consume(frame: PixelBuffer) -> Decision {
        frameCounter += 1
        let every = max(1, tuning.sampleEveryFrames)
        if frameCounter % every != 0 { return .skipped }
        return analyze(frame)
    }

    /// 分析一帧（调用方已经按 `sampleEveryFrames` 隔帧抽好样，比如录屏流回调里做）
    mutating func analyze(_ frame: PixelBuffer) -> Decision {
        let hash = DHash.hash(frame)
        guard let baseline = samples.last else {
            samples = [frame]
            hashes = [hash]
            sampleShifts = [nil]
            lastSeenHash = hash
            return .baseline
        }

        // 和「最近看过的一帧」（基准 or 保留的 pending 帧）比 dHash：基本没变 → 丢弃（也避免 pending 里堆重复帧）
        if let seen = lastSeenHash, DHash.isNearlySame(seen, hash, maxDistance: tuning.staticDHashDistance) {
            discardedStaticCount += 1
            return .unchanged
        }

        guard let shift = LongCaptureShiftFinder.shift(from: baseline, to: frame, tuning: tuning) else {
            // 变了但模板匹配没过：保留为 pending 临时帧（替换旧 pending），不晋升基准；后续帧继续跟基准对
            rejectedCount += 1
            pendingSample = frame
            pendingHash = hash
            lastSeenHash = hash
            return .rejected
        }
        samples.append(frame)
        hashes.append(hash)
        sampleShifts.append(shift)
        pendingSample = nil
        pendingHash = nil
        lastSeenHash = hash
        lastShift = shift
        return .promoted(shiftY: shift.shiftY)
    }
}

/// 定时拼接（纯逻辑）：每 tick 读一次被保留下来的采样图，只把新晋升的样本接进画布。
/// - 晋升样本直接复用 `LongCaptureSampler.sampleShifts` 里已算好的位移（不重复做局部模板匹配），
///   没带位移时（单测手动喂样本）才兜底现算；坐标（`matchedYBySample`）缓存下来：同一样本对不重复处理；
/// - pending 临时帧（模板没中的那一张）用**全区模板匹配**相对画布最底部那一帧（可能是上一张 pending）
///   算位移，把底部新增行接进画布：新 pending 基于上一张 pending 继续往后拼（不用等晋升基准）；
///   晋升帧到来时用稳定画布对齐并清掉 pending；
/// - 采样图没变化（没有新样本 / pending 没变）→ 不重新拼接；
/// - 超过 maxLength → 停止拼接（返回 .limitReached）。
struct LongCaptureAssembler {
    enum TickResult: Equatable, Sendable {
        /// 没变化（没有新样本）→ 不动画布
        case unchanged
        /// 首帧基准到：画布建立
        case started
        /// 拼进了新内容（appended = 这次加的行数）
        case appended(Int)
        /// 画布尾部的 pending 临时帧被新 pending 替换（或被晋升帧替换掉）
        case replaced
        /// 到长度上限
        case limitReached
    }

    let tuning: LongCaptureTuning
    /// 对外展示的画布（稳定样本拼出的内容 + 可能接在尾部的 pending 临时帧）
    private(set) var canvas: PixelBuffer?
    /// 已接进画布的样本数（= 1 + 已处理的转移数）
    private(set) var stitchedSamples = 0
    /// 缓存：样本 i（i ≥ 1）接到 i-1 时，基准底部整块在样本 i 里匹配到的 y
    private(set) var matchedYBySample: [Int: Int] = [:]
    private(set) var hitLimit = false
    /// 稳定样本拼出来的画布（不含 pending 临时帧）
    private var committedCanvas: PixelBuffer?
    /// 画布最底部对应的那一帧（稳定样本或最近一次成功拼进来的 pending）：下一个 pending 全区匹配的基准
    private var lastCanvasFrame: PixelBuffer?
    /// 最近处理过的 pending 标记（nil = 没有 pending）；同一个 pending 不重复匹配
    private var attachedPendingToken: UInt64?

    init(tuning: LongCaptureTuning = LongCaptureTuning()) {
        self.tuning = tuning
    }

    /// 定时调用（比如 0.8s 一次）：`samples` 是已晋升的稳定样本；`shifts` 是对应晋升位移
    /// （采样阶段已算过，直接复用）；`pending` 是当前模板没中的临时帧。
    /// pending 用全区模板匹配相对画布最底部的帧算位移，把底部新增行接进画布；
    /// 新的 pending 继续往后拼，晋升帧到来时按稳定画布对齐并清掉 pending。
    mutating func tick(samples: [PixelBuffer],
                       shifts: [LongCaptureShift?] = [],
                       pending: PixelBuffer? = nil,
                       pendingHash: UInt64? = nil) -> TickResult {
        guard !samples.isEmpty else { return .unchanged }
        let pendingToken = pending.map { pendingHash ?? DHash.hash($0) }

        if committedCanvas == nil {
            committedCanvas = samples[0]
            canvas = samples[0]
            lastCanvasFrame = samples[0]
            stitchedSamples = 1
            attachedPendingToken = nil
            if let pending, pendingToken != nil {
                _ = appendPendingIfMatched(pending)
            }
            attachedPendingToken = pendingToken
            return .started
        }

        guard !hitLimit else { return .limitReached }

        var appendedTotal = 0
        var reachedLimit = false
        while stitchedSamples < samples.count {
            guard let committed = committedCanvas else { break }
            let index = stitchedSamples
            let prev = samples[index - 1]
            let current = samples[index]
            let shift: LongCaptureShift
            if index < shifts.count, let cached = shifts[index] {
                shift = cached
            } else {
                guard let computed = LongCaptureShiftFinder.shift(from: prev, to: current, tuning: tuning) else {
                    break   // 这一对没匹配上：先停在这，下次 tick 再试
                }
                shift = computed
            }
            // 拼接侧重叠去重校验（首帧→第二帧以及后续每一对）：base 的 [shiftY, H) 行
            // 必须和 current 的 [0, H-shiftY) 行一致才追加 current 底部新增的 shiftY 行；
            // 重叠区不重复拼入，校验失败不追加，防止伪造位移/重复帧造成重复拼接
            guard LongCaptureOverlap.matches(base: prev, current: current, shiftY: shift.shiftY,
                                             minScore: tuning.overlapScoreThreshold) else {
                break
            }
            matchedYBySample[index] = shift.matchedY
            guard committed.height + shift.shiftY <= tuning.maxLength else {
                hitLimit = true
                reachedLimit = true
                break
            }
            committedCanvas = Self.appendingBottom(of: current, lines: shift.shiftY, to: committed)
            appendedTotal += shift.shiftY
            stitchedSamples += 1
            lastCanvasFrame = current
        }
        if appendedTotal > 0, let committed = committedCanvas {
            // 有稳定晋升样本：画布对齐回稳定画布，pending 链不再往上叠
            canvas = committed
            lastCanvasFrame = samples[stitchedSamples - 1]
        }

        let pendingChanged = pendingToken != attachedPendingToken
        var pendingAccepted = false
        if pendingChanged {
            attachedPendingToken = pendingToken
            if let pending, pendingToken != nil {
                pendingAccepted = appendPendingIfMatched(pending)
            }
        }
        if appendedTotal > 0 { return .appended(appendedTotal) }
        if pendingAccepted { return .replaced }
        if reachedLimit { return .limitReached }
        return .unchanged
    }

    /// pending 走全区模板匹配，相对画布最底部的帧算位移，把底部新增行接进画布
    private mutating func appendPendingIfMatched(_ pending: PixelBuffer) -> Bool {
        guard let base = lastCanvasFrame, let currentCanvas = canvas,
              let shift = LongCaptureShiftFinder.shift(from: base, to: pending,
                                                       tuning: tuning, fullRegion: true) else {
            return false
        }
        let remaining = tuning.maxLength - currentCanvas.height
        guard remaining > 0 else { return false }
        let lines = min(shift.shiftY, remaining)
        guard lines > 0 else { return false }
        canvas = Self.appendingBottom(of: pending, lines: lines, to: currentCanvas)
        lastCanvasFrame = pending
        return true
    }

    /// 把 current 最底下 lines 行接到 base 底部（向下滚动：新内容在底部）
    private static func appendingBottom(of current: PixelBuffer, lines: Int, to base: PixelBuffer) -> PixelBuffer {
        guard lines > 0 else { return base }
        let rowBytes = base.width * 4
        let clamped = min(lines, current.height)
        var pixels = base.pixels
        pixels.append(contentsOf: current.pixels.suffix(clamped * rowBytes))
        return PixelBuffer(width: base.width, height: base.height + clamped, pixels: pixels)
    }
}
