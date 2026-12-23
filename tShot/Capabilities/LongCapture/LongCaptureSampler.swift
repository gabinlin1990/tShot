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
enum LongCaptureShiftFinder {

    static func shift(from base: PixelBuffer, to frame: PixelBuffer,
                      tuning: LongCaptureTuning) -> LongCaptureShift? {
        let W = base.width, H = base.height
        guard W > 0, H > 0, frame.width == W, frame.height == H else { return nil }

        let probeW = max(1, Int(Double(W) * tuning.probeWidthFraction))
        let probeH = max(1, Int(Double(H) * tuning.probeHeightFraction))
        let probeY = max(0, H - probeH)
        let searchH = max(1, min(H, Int(Double(H) * tuning.searchBandFraction)))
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
        let confirmYRange = max(0, targetY - margin)..<min(H, targetY + margin + 1)
        guard let confirm = TemplateMatcher.find(template: band, in: frame, searchY: confirmYRange),
              confirm.score >= tuning.matchScoreThreshold else { return nil }

        let shift = bandY - confirm.y
        guard shift > 0, shift < H else { return nil }
        return LongCaptureShift(shiftY: shift, probeScore: bestProbe.score,
                                confirmScore: confirm.score, matchedY: confirm.y)
    }
}

/// 长截图采样判定（纯逻辑）：录屏流里每帧喂进来，按 `sampleEveryFrames` 隔帧分析：
/// 1. 第一帧 → 基准（成为 samples[0]）；
/// 2. 之后先用 dHash 对比上一张基准：基本没变 → 丢弃；
/// 3. 变了 → `LongCaptureShiftFinder` 模板匹配（小选区→确认）→ 通过 → 当前帧晋升为新基准
///    （旧基准保留在 samples 里）→ 循环。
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
        /// 变了但模板匹配没过（滚太快 / 画面大变化）
        case rejected
    }

    let tuning: LongCaptureTuning
    /// 被保留下来的采样图（第一张是基准，之后每一张都是晋升过的新基准）
    private(set) var samples: [PixelBuffer] = []
    /// 对应每张采样的 dHash
    private(set) var hashes: [UInt64] = []
    /// 最近一次晋升时算出的位移
    private(set) var lastShift: LongCaptureShift?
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
        guard let baseline = samples.last, let lastHash = hashes.last else {
            samples = [frame]
            hashes = [DHash.hash(frame)]
            return .baseline
        }

        let hash = DHash.hash(frame)
        if DHash.isNearlySame(lastHash, hash, maxDistance: tuning.staticDHashDistance) {
            discardedStaticCount += 1
            return .unchanged
        }

        guard let shift = LongCaptureShiftFinder.shift(from: baseline, to: frame, tuning: tuning) else {
            rejectedCount += 1
            return .rejected
        }
        samples.append(frame)
        hashes.append(hash)
        lastShift = shift
        return .promoted(shiftY: shift.shiftY)
    }
}

/// 定时拼接（纯逻辑）：每 tick 读一次被保留下来的采样图，只把新晋升的样本接进画布。
/// - 模板匹配的坐标（`matchedYBySample`）缓存下来：同一样本对不重复匹配；
/// - 采样图没变化（没有新样本）→ 不重新拼接；
/// - 超过 maxLength → 停止拼接（返回 .limitReached）。
struct LongCaptureAssembler {
    enum TickResult: Equatable, Sendable {
        /// 没变化（没有新样本）→ 不动画布
        case unchanged
        /// 首帧基准到：画布建立
        case started
        /// 拼进了新内容（appended = 这次加的行数）
        case appended(Int)
        /// 到长度上限
        case limitReached
    }

    let tuning: LongCaptureTuning
    private(set) var canvas: PixelBuffer?
    /// 已接进画布的样本数（= 1 + 已处理的转移数）
    private(set) var stitchedSamples = 0
    /// 缓存：样本 i（i ≥ 1）接到 i-1 时，基准底部整块在样本 i 里匹配到的 y
    private(set) var matchedYBySample: [Int: Int] = [:]
    private(set) var hitLimit = false

    init(tuning: LongCaptureTuning = LongCaptureTuning()) {
        self.tuning = tuning
    }

    /// 定时调用（比如 0.8s 一次）
    mutating func tick(samples: [PixelBuffer]) -> TickResult {
        guard !samples.isEmpty else { return .unchanged }
        if canvas == nil {
            canvas = samples[0]
            stitchedSamples = 1
            return .started
        }
        guard !hitLimit else { return .limitReached }
        guard stitchedSamples < samples.count else { return .unchanged }

        var appendedTotal = 0
        while stitchedSamples < samples.count {
            let index = stitchedSamples
            let prev = samples[index - 1]
            let current = samples[index]
            guard let shift = LongCaptureShiftFinder.shift(from: prev, to: current, tuning: tuning) else {
                break   // 这一对没匹配上：先停在这，下次 tick 再试
            }
            matchedYBySample[index] = shift.matchedY
            let currentHeight = canvas?.height ?? 0
            guard currentHeight + shift.shiftY <= tuning.maxLength else {
                hitLimit = true
                if appendedTotal > 0 { return .appended(appendedTotal) }
                return .limitReached
            }
            appendBottom(of: current, lines: shift.shiftY)
            appendedTotal += shift.shiftY
            stitchedSamples += 1
        }
        return appendedTotal > 0 ? .appended(appendedTotal) : .unchanged
    }

    /// 把 current 最底下 lines 行接到画布底部（向下滚动：新内容在底部）
    private mutating func appendBottom(of current: PixelBuffer, lines: Int) {
        guard let canvas, lines > 0 else { return }
        let rowBytes = canvas.width * 4
        var pixels = canvas.pixels
        pixels.append(contentsOf: current.pixels.suffix(lines * rowBytes))
        self.canvas = PixelBuffer(width: canvas.width, height: canvas.height + lines, pixels: pixels)
    }
}
