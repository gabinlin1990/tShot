import Foundation

/// 长截图会话状态机（纯 Swift，可单测）：
/// 把一帧一帧的选区画面变成「累进拼接 + 失败计数」。
/// 不负责抓帧、滚动和界面——那些在 LongCaptureController 里。
///
/// **只支持向下滚动**（内容上移、新内容从底部进来）：用户滚动长页面都是往下看，
/// 向上 / 向左 / 向右不再支持（不再保留那些方向的全幅重建分支）。
///
/// 两条刻意不做的取舍（宁可不拼，也不能重影 / 吞内容）：
/// 1. **不做「链式补偿」**：某一帧没拼上时，虽然它后面的帧可能和它对得上，但那一帧相对画布的位置是未知的，
///    链上去就是猜位移 —— 猜小了重影、猜大了丢内容。所以失败只留缺口（真实缺口只能靠更密的抓帧避免，
///    见 CapturePacer），画布不动，等下一帧直接和画布对齐。
/// 2. **固定元素（顶部吸顶栏 / 底部工具栏）不参与配准**：检测到的条带高度交给 ScrollStitch
///    （`StitchConfig.fixedBandLines` / `trailingFixedBandLines`），探针与整段比对都跳过它；
///    顶部条带只在首帧保留一次，底部条带从首帧和后续追加里都裁掉、绝不拼进长图；
///    位移一旦大到会把顶部条带又拼一遍（重叠区整个落在固定条带里）就判失败。
struct LongCaptureSession {
    enum FrameResult: Equatable {
        /// 第一帧：画布建立
        case started
        /// 拼入了一段新内容（direction = 滚动的方向，newLines = 实测位移）
        case appended(direction: ScrollDirection, newLines: Int)
        /// 画面没动（不算失败，不打扰用户）
        case ignored
        /// 这一帧拼不上（滚太快、画面变化太大等）
        case failed(StitchFailure)
        /// 超过最大长度上限
        case limitReached
    }

    /// 画布（`CanvasBuffer`：mmap 临时文件 / 内存后端；不整幅重分配，不占常驻内存）
    private(set) var canvas: CanvasBuffer?
    /// Context 大数组复用（不每帧分配/释放 ~6MB）
    private var registrationScratch = RegistrationScratch()
    /// 第一次识别出内容位移后锁定（只支持向下滚动，锁定值恒为 `.down`）
    private(set) var direction: ScrollDirection?
    /// 连续拼不上的次数（成功后清零）
    private(set) var consecutiveFailures = 0
    /// 是否已经到最大长度上限
    private(set) var isAtLimit = false
    /// 检测出来的顶部固定元素条带（吸顶栏）高度，0 = 没有
    private(set) var fixedBandLines = 0
    /// 检测出来的底部固定元素条带（底部工具栏）高度，0 = 没有
    private(set) var trailingFixedBandLines = 0
    /// 最近一次对齐全靠兜底或出现歧义：画布保留原样，UI 可提示对齐风险
    private(set) var hasAlignmentRisk = false

    let config: StitchConfig
    /// 候选滚动方向（仅为兼容旧调用/单测保留；**只支持 `.down`**，其它方向会被忽略）
    let candidateDirections: [ScrollDirection]

    /// 最近几帧的逐行指纹（检测固定元素条带用：只在「同一位置好几帧都一样、而下面内容在变」时才算固定元素）。
    /// 只存几十 KB 的哈希，不保留整帧像素 —— 常驻内存只有画布 + 控制器手里的 mmap 帧缓冲
    private var recentSignatures: [FrameLineSignature] = []
    /// 最近一次检测到的顶部固定条带高度：没在滚的帧看不出固定元素，保留上次结果
    private var leadingBand = 0
    /// 最近一次检测到的底部固定条带高度：没在滚的帧看不出固定元素，保留上次结果
    private var trailingBand = 0
    /// 画面在滚动却连续检测不到顶部 / 底部固定条带的次数：够数就清零（条带消失 / 滚到了没有条带的段落）
    private var leadingBandMisses = 0
    private var trailingBandMisses = 0
    /// 检测固定元素时最多回看几帧
    private static let detectionWindow = 4
    /// 滚动中连续几帧检测不到固定条带 → 认为条带已消失，清零旧高度
    private static let bandForgetAfter = 3

    init(config: StitchConfig = .default,
         candidateDirections: [ScrollDirection] = [.down]) {
        self.config = config
        self.candidateDirections = candidateDirections
    }

    /// 喂一帧新画面（`PixelBuffer` 入口：单测 / 旧路径）
    @discardableResult
    mutating func add(_ frame: PixelBuffer) -> FrameResult {
        return frame.pixels.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress ?? CanvasView.emptyPointer
            return add(CanvasView(base: base, width: frame.width, height: frame.height))
        }
    }

    /// 喂一帧新画面（只读视图入口：长截图用 mmap 帧缓冲，零拷贝）
    /// - Parameter hintNewLines: 帧间快速估计的位移（`FrameChangeProbe`），用来把块搜索缩小到提示附近
    ///   （没命中会照旧退回完整搜索，结论不变）
    @discardableResult
    mutating func add(_ frame: CanvasView, hintNewLines: Int? = nil) -> FrameResult {
        guard frame.width > 0, frame.height > 0 else {
            registrationScratch.noteCanvasUnchanged()
            return .failed(.sizeMismatch)
        }
        remember(frame)

        if canvas == nil {
            let buffer = CanvasBuffer(width: frame.width, maxRows: max(frame.height, config.maxLength))
            guard buffer.append(frame) else { return .failed(.sizeMismatch) }
            canvas = buffer
            return .started
        }

        // 方向已锁定（恒为向下）：只按向下拼
        let detected = bands()
        if direction != nil {
            return append(frame: frame, direction: .down, hintNewLines: hintNewLines,
                          bands: detected)
        }

        // 方向未定：只支持向下滚动，其它方向不再尝试
        guard candidateDirections.contains(.down) else {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.lowConfidence(bestCost: .infinity))
        }
        // 还没开始拼接前，画布就是首帧整幅（包含底部固定条带）；检测到底部条带后先把误收的底栏裁掉，
        // 让画布高度 = 有效帧高（后续所有顶栏/底栏都在配准与追加里跳过）。
        if detected.trailing > 0, let buffer = canvas, buffer.height == frame.height {
            _ = buffer.dropTrailingRows(detected.trailing)
        }
        let stitched = config.withFixedBands(leading: detected.leading, trailing: detected.trailing)
        switch ScrollStitch.align(frame: frame, canvas: canvas!.view, direction: .down, config: stitched,
                                  scratch: registrationScratch, hintNewLines: hintNewLines) {
        case .success(let alignment) where alignment.newLines > 0:
            direction = .down
            return append(frame: frame, direction: .down, hintNewLines: hintNewLines, bands: detected)
        case .success:
            registrationScratch.noteCanvasUnchanged()
            return .ignored
        case .failure(let failure):
            consecutiveFailures += 1
            if failure == .ambiguous { hasAlignmentRisk = true }
            registrationScratch.noteCanvasUnchanged()
            return .failed(failure)
        }
    }

    /// 配准 + 拼接：向下滚直接往 `CanvasBuffer` 尾部追加新行（mmap/内存，零整幅拷贝、零整帧拷贝）。
    /// `bands`：本帧已算过的顶部 / 底部固定条带高度（一帧只检测一次，避免重复累计 miss）
    private mutating func append(frame: CanvasView, direction: ScrollDirection,
                                 hintNewLines: Int? = nil,
                                 bands: (leading: Int, trailing: Int)) -> FrameResult {
        guard direction == .down else { return .ignored }
        let stitched = config.withFixedBands(leading: bands.leading, trailing: bands.trailing)
        guard let buffer = canvas else { return .ignored }
        let alignment: StitchAlignment
        switch ScrollStitch.align(frame: frame, canvas: buffer.view, direction: .down, config: stitched,
                                  scratch: registrationScratch, hintNewLines: hintNewLines) {
        case .failure(let failure):
            consecutiveFailures += 1
            if failure == .ambiguous { hasAlignmentRisk = true }
            registrationScratch.noteCanvasUnchanged()
            return .failed(failure)
        case .success(let result):
            guard result.newLines > 0 else {
                registrationScratch.noteCanvasUnchanged()
                return .ignored
            }
            alignment = result
        }

        guard buffer.height + alignment.newLines <= stitched.maxLength else {
            isAtLimit = true
            registrationScratch.noteCanvasUnchanged()
            return .limitReached
        }
        guard buffer.appendDown(frame: frame, newLines: alignment.newLines,
                                crossShift: alignment.crossShift,
                                trailingBand: bands.trailing) else {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.sizeMismatch)
        }
        // 画布尾部追加了 n 行：通知配准缓存，下一帧 baseField 用增量平移而不是重扫画布
        registrationScratch.noteAppended(alignment.newLines)
        consecutiveFailures = 0
        hasAlignmentRisk = false
        return .appended(direction: .down, newLines: alignment.newLines)
    }

    // MARK: - 固定元素（顶部吸顶栏 / 底部工具栏）

    /// 把这一帧的逐行指纹记进检测窗口（只留最近几帧，尺寸不一致的帧直接丢掉）。
    /// 只支持向下滚动 → 只需要行指纹，不计算列指纹。
    private mutating func remember(_ frame: CanvasView) {
        guard let signature = FrameLineSignature(view: frame) else { return }
        if let last = recentSignatures.last,
           last.width != signature.width || last.height != signature.height {
            recentSignatures.removeAll()
        }
        recentSignatures.append(signature)
        if recentSignatures.count > Self.detectionWindow {
            recentSignatures.removeFirst(recentSignatures.count - Self.detectionWindow)
        }
    }

    /// 顶部 / 底部固定条带高度：从最近几帧的指纹里检测。
    /// - 检测到（> 0）→ 记下新高度（变矮 / 变高都跟着更新）
    /// - 检测不到但最近帧画面没动（没在滚）→ 看不出条带是正常的，沿用上次结果
    /// - 检测不到且画面确实在滚 → 条带可能已消失 / 缩没了；连续 `bandForgetAfter` 帧后清零
    private mutating func bands() -> (leading: Int, trailing: Int) {
        guard recentSignatures.count >= 2 else { return (leadingBand, trailingBand) }
        let frameLines = recentSignatures[0].height
        // 固定条带超过半屏就没有可比对的内容了，截一半
        let maxLines = frameLines / 2
        guard maxLines > 0 else { return (leadingBand, trailingBand) }
        // 画面没动（所有帧一样）→ 检测不出来不算「条带消失」
        let firstRows = recentSignatures[0].rowHashes
        let scrolling = recentSignatures.dropFirst().contains { $0.rowHashes != firstRows }
        let leadingDetected = FixedBandDetector.leadingBand(signatures: recentSignatures, maxLines: maxLines)
        let leading = Self.updatedBand(stored: leadingBand, misses: leadingBandMisses,
                                       detected: leadingDetected, scrolling: scrolling)
        leadingBand = leading.height
        leadingBandMisses = leading.misses
        let trailingDetected = FixedBandDetector.trailingBand(signatures: recentSignatures, maxLines: maxLines)
        let trailing = Self.updatedBand(stored: trailingBand, misses: trailingBandMisses,
                                        detected: trailingDetected, scrolling: scrolling)
        trailingBand = trailing.height
        trailingBandMisses = trailing.misses
        fixedBandLines = leadingBand
        trailingFixedBandLines = trailingBand
        return (leadingBand, trailingBand)
    }

    private static func updatedBand(stored: Int, misses: Int, detected: Int,
                                    scrolling: Bool) -> (height: Int, misses: Int) {
        if detected > 0 { return (detected, 0) }
        guard scrolling else { return (stored, misses) }
        let nextMisses = misses + 1
        guard nextMisses >= bandForgetAfter else { return (stored, nextMisses) }
        return (0, 0)
    }
}
