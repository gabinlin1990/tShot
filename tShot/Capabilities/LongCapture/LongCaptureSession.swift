import Foundation

/// 长截图会话状态机（纯 Swift，可单测）：
/// 把一帧一帧的选区画面变成「自动识别滚动方向 + 累进拼接 + 失败计数」。
/// 不负责抓帧、滚动和界面——那些在 LongCaptureController 里。
///
/// 两条刻意不做的取舍（宁可不拼，也不能重影 / 吞内容）：
/// 1. **不做「链式补偿」**：某一帧没拼上时，虽然它后面的帧可能和它对得上，但那一帧相对画布的位置是未知的，
///    链上去就是猜位移 —— 猜小了重影、猜大了丢内容。所以失败只留缺口（真实缺口只能靠更密的抓帧避免，
///    见 CapturePacer），画布不动，等下一帧直接和画布对齐。
/// 2. **固定元素（吸顶栏 / 底部工具栏）不裁掉，只是不让它参与配准**：检测到的条带高度交给
///    ScrollStitch（`StitchConfig.fixedBandLines`），探针与整段比对都跳过它；位移一旦大到会把这条带
///    又拼一遍（重叠区整个落在固定条带里）就判失败，绝不把它重复拼进长图。
struct LongCaptureSession {
    enum FrameResult: Equatable {
        /// 第一帧：画布建立
        case started
        /// 拼入了一段新内容（direction = 锁定的滚动方向，newLines = 实测位移）
        case appended(direction: ScrollDirection, newLines: Int)
        /// 画面没动 / 还看不出方向（不算失败，不打扰用户）
        case ignored
        /// 这一帧拼不上（滚太快、画面变化太大等）
        case failed(StitchFailure)
        /// 超过最大长度上限
        case limitReached
    }

    /// 画布（`CanvasBuffer`：mmap 临时文件 / 内存后端；不整幅重分配，不占常驻内存）
    private(set) var canvas: CanvasBuffer?
    /// 第一次识别出内容位移后锁定，整个会话不再变
    private(set) var direction: ScrollDirection?
    /// 连续拼不上的次数（成功后清零）
    private(set) var consecutiveFailures = 0
    /// 是否已经到最大长度上限
    private(set) var isAtLimit = false
    /// 检测出来的固定元素条带（吸顶栏 / 底部工具栏）高度，0 = 没有
    private(set) var fixedBandLines = 0
    /// 最近一次对齐全靠兜底或出现歧义：画布保留原样，UI 可提示对齐风险
    private(set) var hasAlignmentRisk = false

    let config: StitchConfig
    /// 还没锁定方向时，逐个尝试的方向（默认先竖后横：下、上、右、左）
    let candidateDirections: [ScrollDirection]

    /// 最近几帧的逐行/逐列指纹（检测固定元素条带用：只在「同一位置好几帧都一样、而下面内容在变」时才算固定元素）。
    /// 只存几十 KB 的哈希，不保留整帧像素 —— 常驻内存只有画布 + 控制器手里的上一帧
    private var recentSignatures: [FrameLineSignature] = []
    /// 最近一次检测到的首侧（down / right）固定条带高度：没在滚的帧看不出固定元素，保留上次结果
    private var leadingBand = 0
    /// 最近一次检测到的尾侧（up / left）固定条带高度
    private var trailingBand = 0
    /// 检测固定元素时最多回看几帧
    private static let detectionWindow = 4

    init(config: StitchConfig = .default,
         candidateDirections: [ScrollDirection] = [.down, .up, .right, .left]) {
        self.config = config
        self.candidateDirections = candidateDirections
    }

    /// 喂一帧新画面
    @discardableResult
    mutating func add(_ frame: PixelBuffer) -> FrameResult {
        guard frame.width > 0, frame.height > 0 else { return .failed(.sizeMismatch) }
        remember(frame)

        if canvas == nil {
            let buffer = CanvasBuffer(width: frame.width, maxRows: max(frame.height, config.maxLength))
            guard buffer.append(frame) else { return .failed(.sizeMismatch) }
            canvas = buffer
            return .started
        }

        // 方向已锁定：只按这个方向拼
        if let locked = direction {
            return append(frame: frame, direction: locked)
        }

        // 方向未定：逐个候选方向试配准，第一个能算出正位移的就锁它
        var firstFailure: StitchFailure?
        var ambiguous = false
        var sawStill = false
        for candidate in candidateDirections {
            let stitched = config.withFixedBand(band(for: candidate))
            switch ScrollStitch.align(frame: frame, canvas: canvas!.view, direction: candidate, config: stitched) {
            case .success(let alignment) where alignment.newLines > 0:
                direction = candidate
                return append(frame: frame, direction: candidate)
            case .success:
                sawStill = true
            case .failure(let failure):
                if failure == .ambiguous { ambiguous = true }
                if firstFailure == nil { firstFailure = failure }
            }
        }
        if sawStill { return .ignored }
        consecutiveFailures += 1
        if ambiguous {
            hasAlignmentRisk = true
            return .failed(.ambiguous)
        }
        return .failed(firstFailure ?? .lowConfidence(bestCost: .infinity))
    }

    /// 配准 + 拼接：向下滚直接往 `CanvasBuffer` 尾部追加新行（mmap/内存，零整幅拷贝）；
    /// 其它方向（罕见）走旧的 PixelBuffer 整块重建再装回画布
    private mutating func append(frame: PixelBuffer, direction: ScrollDirection) -> FrameResult {
        let stitched = config.withFixedBand(band(for: direction))
        guard let buffer = canvas else { return .ignored }
        let alignment: StitchAlignment
        switch ScrollStitch.align(frame: frame, canvas: buffer.view, direction: direction, config: stitched) {
        case .failure(let failure):
            consecutiveFailures += 1
            if failure == .ambiguous { hasAlignmentRisk = true }
            return .failed(failure)
        case .success(let result):
            guard result.newLines > 0 else { return .ignored }
            alignment = result
        }

        let currentLength = direction.isHorizontal ? buffer.width : buffer.height
        guard currentLength + alignment.newLines <= stitched.maxLength else {
            isAtLimit = true
            return .limitReached
        }

        if direction == .down {
            guard buffer.appendDown(frame: frame, newLines: alignment.newLines,
                                    crossShift: alignment.crossShift) else {
                consecutiveFailures += 1
                return .failed(.sizeMismatch)
            }
            consecutiveFailures = 0
            hasAlignmentRisk = false
            return .appended(direction: direction, newLines: alignment.newLines)
        }

        // 非向下方向：整块重建（旧算法），再转回 CanvasBuffer
        let (outcome, newCanvas) = ScrollStitch.append(frame: frame, to: buffer.toPixelBuffer(),
                                                       direction: direction, config: stitched)
        switch outcome {
        case .appended(let newLines):
            let rebuilt = CanvasBuffer(width: newCanvas.width, maxRows: max(newCanvas.height, config.maxLength))
            guard rebuilt.append(newCanvas) else {
                consecutiveFailures += 1
                return .failed(.sizeMismatch)
            }
            canvas = rebuilt
            consecutiveFailures = 0
            hasAlignmentRisk = false
            return .appended(direction: direction, newLines: newLines)
        case .limitReached:
            isAtLimit = true
            return .limitReached
        case .failed(let failure):
            consecutiveFailures += 1
            if failure == .ambiguous { hasAlignmentRisk = true }
            return .failed(failure)
        case .unchanged, .started:
            return .ignored
        }
    }

    // MARK: - 固定元素（吸顶栏 / 底部工具栏）

    /// 把这一帧的逐行/逐列指纹记进检测窗口（只留最近几帧，尺寸不一致的帧直接丢掉）
    private mutating func remember(_ frame: PixelBuffer) {
        // 只有还可能用水平方向时才计算列指纹（锁定垂直滚动后省掉一半哈希计算）
        let needsColumns = (direction?.isHorizontal ?? false)
            || (direction == nil && candidateDirections.contains { $0.isHorizontal })
        guard let signature = FrameLineSignature(frame: frame, includeColumns: needsColumns) else { return }
        if let last = recentSignatures.last,
           last.width != signature.width || last.height != signature.height {
            recentSignatures.removeAll()
        }
        recentSignatures.append(signature)
        if recentSignatures.count > Self.detectionWindow {
            recentSignatures.removeFirst(recentSignatures.count - Self.detectionWindow)
        }
    }

    /// 某个方向下的固定条带高度：从最近几帧的指纹里检测，检测到就记住（没在滚的时候检测不出来，沿用上次结果）
    private mutating func band(for direction: ScrollDirection) -> Int {
        let horizontal = direction.isHorizontal
        let isLeading = (direction == .down || direction == .right)
        let stored = isLeading ? leadingBand : trailingBand
        guard recentSignatures.count >= 2 else { return stored }
        let frameLines = horizontal ? recentSignatures[0].width : recentSignatures[0].height
        // 固定条带超过半屏就没有可比对的内容了，截一半
        let maxLines = frameLines / 2
        guard maxLines > 0 else { return stored }
        let detected = isLeading
            ? FixedBandDetector.leadingBand(signatures: recentSignatures, horizontal: horizontal, maxLines: maxLines)
            : FixedBandDetector.trailingBand(signatures: recentSignatures, horizontal: horizontal, maxLines: maxLines)
        guard detected > 0 else { return stored }
        if isLeading { leadingBand = detected } else { trailingBand = detected }
        fixedBandLines = max(leadingBand, trailingBand)
        return detected
    }

}
