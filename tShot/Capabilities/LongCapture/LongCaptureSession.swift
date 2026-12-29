import CoreGraphics
import Foundation

/// 长截图会话状态机（纯 Swift，可单测）：
/// 把一帧一帧的选区画面变成「累进拼接 + 失败计数」。
/// 不负责抓帧、滚动和界面——那些在 LongCaptureController 里。
///
/// **支持向下 / 向上 / 向左 / 向右滚动**：垂直方向直接处理；水平方向把每帧（裁掉原画面顶/底固定栏后）
/// 转置成「内部纵向帧」复用同一套纵向配准 / 拼接管线，内部 `.down` 对应向右滚、内部 `.up` 对应向左滚；
/// 原画面左/右固定栏在转置后就是顶部/底部条带（吸顶栏留在最左一份、右/左侧栏按条带规则跳过/裁掉），最终导出
/// 再转置回原方向。向下 = 内容上移、新内容从底部进；向上 = 内容下移、新内容从顶部进
/// （新内容插在吸顶栏下方，吸顶栏仍只在长图最顶部保留一份）。
///
/// 两条刻意不做的取舍（宁可不拼，也不能重影 / 吞内容）：
/// 1. **不做「链式补偿」**：某一帧没拼上时，虽然它后面的帧可能和它对得上，但那一帧相对画布的位置是未知的，
///    链上去就是猜位移 —— 猜小了重影、猜大了丢内容。所以失败只留缺口（真实缺口只能靠更密的抓帧避免，
///    见 CapturePacer），画布不动，等下一帧直接和画布对齐。
/// 2. **固定元素（顶部吸顶栏 / 底部工具栏）不参与配准**：检测到的条带高度交给 ScrollStitch
///    （`StitchConfig.fixedBandLines` / `trailingFixedBandLines`），探针与整段比对都跳过它；
///    顶部条带只在首帧保留一次，底部条带从首帧和后续追加里都裁掉、绝不拼进长图；
///    位移一旦大到会把顶部条带又拼一遍（重叠区整个落在固定条带里）就判失败。
///
/// 反向滚动（如锁定向下后用户往上滚）：帧内容若已在画布中段（`isAlreadyCaptured` 全分辨率复核通过）
/// 就当 `.ignored` 不推进，不重复拼；对不上再按失败计数并提示。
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
    /// 第一次识别出内容位移后锁定（`.down` / `.up` / `.right` / `.left` 四向）
    private(set) var direction: ScrollDirection?
    /// 滚轮事件给的方向提示（`hintDirection`）：**不锁方向**，方向未定时只用来把该候选排到最前试；
    /// 预览面板在方向锁定前先显示它。帧配准仍会把候选都试一遍，提示错了也不影响结论
    private(set) var directionHint: ScrollDirection?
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
    /// 候选滚动方向（默认向下 / 向上 / 向右 / 向左 都试，按帧间带符号提示优先对应方向）
    let candidateDirections: [ScrollDirection]
    /// 向上锁定（垂直）时的顶部 / 底部固定条带高度：画布顶部吸顶栏结构按锁定高度维护
    private var upwardLockedBands: (leading: Int, trailing: Int)?
    /// 水平锁定后的内部顶部 / 底部条带 = 原画面左 / 右侧栏（转置后成为行条带）
    private var horizontalLockedBands: (leading: Int, trailing: Int)?
    /// 水平锁定后的帧转置缓冲（复用，避免每帧分配）
    private var horizontalFrameBuffer: CanvasBuffer?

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
         candidateDirections: [ScrollDirection] = [.down, .up, .right, .left]) {
        self.config = config
        self.candidateDirections = candidateDirections
    }

    /// 喂一个滚轮事件判定出的方向提示（`ScrollWheelDirectionMonitor` 用）：
    /// 只影响候选方向的尝试顺序，**不锁方向**——帧配准确认后才会真正 `direction = ...`；
    /// 方向已锁定时忽略；方向未定时提示可被后续事件改成别的方向
    mutating func hintDirection(_ direction: ScrollDirection) {
        guard self.direction == nil else { return }
        directionHint = direction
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
            // 画布沿用首帧视图的 RGB 色彩空间（帧缓冲来自源图色域：P3 屏保持 P3）；
            // 不知道 / 非 RGB → DeviceRGB（旧行为）
            let space = PixelColorSpace.output(orFallback: frame.colorSpace)
            let buffer = CanvasBuffer(width: frame.width, maxRows: max(frame.height, config.maxLength),
                                      colorSpace: space)
            guard buffer.append(frame) else { return .failed(.sizeMismatch) }
            canvas = buffer
            return .started
        }

        // 方向已锁定：按锁定的方向继续拼；向上 / 水平按锁定结构维护画布
        let detected = bands()
        if let direction {
            if direction.isHorizontal {
                return addHorizontalLocked(frame: frame, rawBands: detected, direction: direction)
            }
            let bands = direction == .up ? (upwardLockedBands ?? detected) : detected
            return appendWorking(frame: frame, internalDirection: direction, hintNewLines: hintNewLines,
                                 bands: bands, outputDirection: direction)
        }

        // 还没开始拼接前，画布就是首帧整幅（包含底部固定条带）；检测到底部条带后先把误收的底栏裁掉，
        // 让画布高度 = 有效帧高（后续所有顶栏/底栏都在配准与追加里跳过）。
        guard let buffer = canvas else { return .ignored }
        if detected.trailing > 0, buffer.height == frame.height, buffer.startRow == 0 {
            _ = buffer.dropTrailingRows(detected.trailing)
        }
        // 方向未定：在候选方向里试（垂直先试，水平后试；带符号提示优先试对应方向）
        var candidates = candidateDirections.filter {
            $0 == .down || $0 == .up || $0 == .right || $0 == .left
        }
        if candidates.isEmpty {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.lowConfidence(bestCost: .infinity))
        }
        if let hintNewLines {
            let hinted: ScrollDirection? = hintNewLines > 0 ? .down : (hintNewLines < 0 ? .up : nil)
            if let hinted, candidates.contains(hinted) {
                candidates.removeAll { $0 == hinted }
                candidates.insert(hinted, at: 0)
            }
        }
        // 滚轮事件提示优先级最高：用户刚往哪边滚就先试哪边（其它候选照旧都会试，提示不准也能锁对）
        if let directionHint, candidates.contains(directionHint) {
            candidates.removeAll { $0 == directionHint }
            candidates.insert(directionHint, at: 0)
        }
        let stitched = config.withFixedBands(leading: detected.leading, trailing: detected.trailing)
        var lastFailure: StitchFailure = .lowConfidence(bestCost: .infinity)
        var sawAmbiguous = false
        for candidate in candidates {
            if candidate.isHorizontal {
                if let result = tryHorizontalLock(frame: frame, rawCanvas: buffer,
                                                  rawBands: detected, candidate: candidate) {
                    return result
                }
                continue
            }
            switch ScrollStitch.align(frame: frame, canvas: buffer.view, direction: candidate,
                                      config: stitched, scratch: registrationScratch,
                                      hintNewLines: hintNewLines) {
            case .success(let alignment) where alignment.newLines > 0:
                if candidate == .up {
                    guard buffer.prepareUpward() else { continue }
                    upwardLockedBands = detected
                }
                direction = candidate
                return appendWorking(frame: frame, internalDirection: candidate,
                                     hintNewLines: hintNewLines, bands: detected,
                                     outputDirection: candidate)
            case .success:
                registrationScratch.noteCanvasUnchanged()
                return .ignored
            case .failure(let failure):
                lastFailure = failure
                if failure == .ambiguous { sawAmbiguous = true }
                registrationScratch.noteCanvasUnchanged()
            }
        }
        consecutiveFailures += 1
        registrationScratch.noteCanvasUnchanged()
        if sawAmbiguous {
            hasAlignmentRisk = true
            return .failed(.ambiguous)
        }
        return .failed(lastFailure)
    }

    /// 水平首次锁定（在转置坐标系里试向右 = 内部 `.down` / 向左 = 内部 `.up`）：
    /// 首帧原始画布转置为内部画布（裁掉原画面顶/底固定栏），当前帧同样转置；原画面左/右侧栏在转置后是行条带，
    /// 用两帧转置指纹检测出来交给纵向配准跳过。成功则替换画布并锁定方向；失败不动原画布、清空 scratch 缓存。
    private mutating func tryHorizontalLock(frame: CanvasView, rawCanvas: CanvasBuffer,
                                            rawBands: (leading: Int, trailing: Int),
                                            candidate: ScrollDirection) -> FrameResult? {
        let contentHeight = frame.height - rawBands.leading - rawBands.trailing
        let rawView = rawCanvas.view
        // 首帧画布已在候选前裁掉底部固定栏（若检测到）；这里只再裁原画面顶部固定栏
        let rawContentRows = rawView.height - rawBands.leading
        guard contentHeight > 0, frame.width > 0, rawContentRows == contentHeight else { return nil }
        let maxRows = max(frame.width, config.maxLength)
        // 转置画布沿用源帧 / 原画布的色彩空间（P3 屏保持 P3）；不知道 → DeviceRGB（旧行为）
        let space = PixelColorSpace.output(orFallback: frame.colorSpace ?? rawCanvas.colorSpace)
        let initial = CanvasBuffer(width: contentHeight, maxRows: maxRows, colorSpace: space)
        guard initial.replaceTransposed(with: rawView, topBand: rawBands.leading, bottomBand: 0) else {
            return nil
        }
        let current = CanvasBuffer(width: contentHeight, maxRows: maxRows, colorSpace: space)
        guard current.replaceTransposed(with: frame, topBand: rawBands.leading,
                                        bottomBand: rawBands.trailing) else { return nil }
        // 原画面左 / 右侧栏 → 转置后 T 帧顶部 / 底部条带（两帧指纹检测）
        let maxLines = max(1, frame.width / 2)
        let signatures = [FrameLineSignature(view: initial.view),
                          FrameLineSignature(view: current.view)].compactMap { $0 }
        let sideBands: (leading: Int, trailing: Int) = (
            leading: FixedBandDetector.leadingBand(signatures: signatures, maxLines: maxLines),
            trailing: FixedBandDetector.trailingBand(signatures: signatures, maxLines: maxLines)
        )
        let internalDirection: ScrollDirection = candidate == .right ? .down : .up
        let stitched = config.withFixedBands(leading: sideBands.leading, trailing: sideBands.trailing)
        // 初始内部画布若被检测到内部尾侧条带（原画面右侧栏），先裁掉再配准（与纵向首帧裁底栏一致）
        if sideBands.trailing > 0 {
            guard initial.dropTrailingRows(sideBands.trailing) else { return nil }
        }
        registrationScratch.invalidate()
        switch ScrollStitch.align(frame: current.view, canvas: initial.view,
                                  direction: internalDirection, config: stitched,
                                  scratch: registrationScratch, hintNewLines: nil) {
        case .success(let alignment) where alignment.newLines > 0:
            // 内部向上（向左滚）前先预留头部空间
            if internalDirection == .up {
                guard initial.prepareUpward() else { return nil }
            }
            canvas = initial
            direction = candidate
            horizontalLockedBands = sideBands
            horizontalFrameBuffer = current
            return appendWorking(frame: current.view, internalDirection: internalDirection,
                                 hintNewLines: nil, bands: sideBands, outputDirection: candidate)
        case .success:
            registrationScratch.noteCanvasUnchanged()
            return .ignored
        case .failure:
            registrationScratch.invalidate()
            return nil
        }
    }

    /// 水平已锁定后的每帧：裁原画面顶/底固定栏 → 转置 → 内部纵向配准/追加 → 结果方向映射回 right/left
    private mutating func addHorizontalLocked(frame: CanvasView, rawBands: (leading: Int, trailing: Int),
                                              direction: ScrollDirection) -> FrameResult {
        let contentHeight = frame.height - rawBands.leading - rawBands.trailing
        guard contentHeight > 0, frame.width > 0, let buffer = canvas,
              contentHeight == buffer.width,
              let locked = horizontalLockedBands else {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.sizeMismatch)
        }
        let maxRows = max(frame.width, buffer.maxRows)
        if horizontalFrameBuffer == nil || horizontalFrameBuffer?.width != contentHeight
            || (horizontalFrameBuffer?.maxRows ?? 0) < frame.width {
            horizontalFrameBuffer = CanvasBuffer(width: contentHeight, maxRows: maxRows,
                                                 colorSpace: PixelColorSpace.output(orFallback: frame.colorSpace ?? buffer.colorSpace))
        }
        guard let scratch = horizontalFrameBuffer,
              scratch.replaceTransposed(with: frame, topBand: rawBands.leading,
                                        bottomBand: rawBands.trailing) else {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.sizeMismatch)
        }
        let internalDirection: ScrollDirection = direction == .right ? .down : .up
        return appendWorking(frame: scratch.view, internalDirection: internalDirection,
                             hintNewLines: nil, bands: locked, outputDirection: direction)
    }

    /// 配准 + 拼接：内部纵向管线（向下尾部追加、向上吸顶栏之后前插；mmap/内存，零整幅拷贝、零整帧拷贝）。
    /// `bands`：本帧已算过的内部顶部 / 底部固定条带高度；`outputDirection` 是返回给调用方的原始方向
    private mutating func appendWorking(frame: CanvasView, internalDirection: ScrollDirection,
                                        hintNewLines: Int? = nil,
                                        bands: (leading: Int, trailing: Int),
                                        outputDirection: ScrollDirection) -> FrameResult {
        guard internalDirection == .down || internalDirection == .up else { return .ignored }
        let direction = internalDirection
        let stitched = config.withFixedBands(leading: bands.leading, trailing: bands.trailing)
        guard let buffer = canvas else { return .ignored }
        let alignment: StitchAlignment
        switch ScrollStitch.align(frame: frame, canvas: buffer.view, direction: direction,
                                  config: stitched, scratch: registrationScratch,
                                  hintNewLines: hintNewLines) {
        case .failure(let failure):
            // 反向滚动 / 滚回已拼过的段落：帧内容已在画布中段（全分辨率复核通过）→ 当没动忽略，不重复拼
            if isAlreadyCaptured(frame: frame, bands: bands) {
                registrationScratch.noteCanvasUnchanged()
                return .ignored
            }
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
        let appended: Bool
        switch direction {
        case .down:
            appended = buffer.appendDown(frame: frame, newLines: alignment.newLines,
                                         crossShift: alignment.crossShift,
                                         trailingBand: bands.trailing)
        case .up:
            appended = buffer.appendUp(frame: frame, newLines: alignment.newLines,
                                       topBand: bands.leading, trailingBand: bands.trailing,
                                       crossShift: alignment.crossShift)
        default:
            appended = false
        }
        guard appended else {
            consecutiveFailures += 1
            registrationScratch.noteCanvasUnchanged()
            return .failed(.sizeMismatch)
        }
        // 通知配准缓存下一帧 baseField 用增量维护（向下平移叠加尾行 / 向上直接取上一帧内容区）
        if direction == .up {
            registrationScratch.notePrepended(alignment.newLines)
        } else {
            registrationScratch.noteAppended(alignment.newLines)
        }
        consecutiveFailures = 0
        hasAlignmentRisk = false
        return .appended(direction: outputDirection, newLines: alignment.newLines)
    }

    // MARK: - 输出（原方向视图 / 预览）

    private var isHorizontalOutput: Bool { direction?.isHorizontal ?? false }

    /// 输出长图宽（像素，原方向）
    var outputPixelWidth: Int {
        guard let canvas else { return 0 }
        return isHorizontalOutput ? canvas.height : canvas.width
    }

    /// 输出长图高（像素，原方向）
    var outputPixelHeight: Int {
        guard let canvas else { return 0 }
        return isHorizontalOutput ? canvas.width : canvas.height
    }

    /// 原方向像素（单测 / 导出用）：水平滚时把内部转置画布转置回来
    func outputPixelBuffer() -> PixelBuffer? {
        guard let canvas else { return nil }
        return isHorizontalOutput ? ImageTranspose.transposed(canvas.view) : canvas.toPixelBuffer()
    }

    /// 导出原方向 CGImage：垂直直接零拷贝；水平做一次转置拷贝
    func makeOutputCGImage() -> CGImage? {
        guard let canvas else { return nil }
        return isHorizontalOutput ? canvas.makeTransposedCGImage() : canvas.makeCGImage()
    }

    /// 预览缩略图（原方向）：向下滚看底部、向上滚看顶部；水平滚按内部方向取最新一段再转置回原方向
    func makePreviewCGImage(pixelWidth: Int = 480, viewportAspect: CGFloat = 1) -> CGImage? {
        guard let canvas else { return nil }
        if isHorizontalOutput {
            let anchor: CanvasPreviewAnchor = direction == .left ? .top : .bottom
            guard let internalPreview = canvas.makePreviewCGImage(pixelWidth: pixelWidth,
                                                                   viewportAspect: viewportAspect,
                                                                   anchor: anchor) else { return nil }
            return ImageTranspose.transposedCGImage(from: internalPreview)
        }
        let anchor: CanvasPreviewAnchor = direction == .up ? .top : .bottom
        return canvas.makePreviewCGImage(pixelWidth: pixelWidth, viewportAspect: viewportAspect,
                                         anchor: anchor)
    }

    /// 帧内容区是否已完整存在于画布中段（反向滚动 / 滚回已截过的内容）：
    /// 用行指纹唯一命中投票找候选起点，再用与配准同一套全分辨率逐行复核（`ScrollStitch.regionsMatch`）确认，
    /// 宁可判失败也不误忽略新内容。
    private func isAlreadyCaptured(frame: CanvasView, bands: (leading: Int, trailing: Int)) -> Bool {
        guard let buffer = canvas else { return false }
        let canvasView = buffer.view
        let contentStart = bands.leading
        let contentHeight = frame.height - bands.trailing - bands.leading
        guard contentHeight > 2, frame.width == canvasView.width,
              canvasView.height >= contentHeight,
              canvasView.height >= contentStart + contentHeight else { return false }
        let frameHashes = FrameChangeProbe.lineSignatures(frame)
        let canvasHashes = FrameChangeProbe.lineSignatures(canvasView)
        guard frameHashes.count >= frame.height, canvasHashes.count == canvasView.height else { return false }
        var framePositions: [UInt64: Int] = [:]
        var frameRepeated = Set<UInt64>()
        for index in contentStart..<(contentStart + contentHeight) {
            if framePositions.updateValue(index, forKey: frameHashes[index]) != nil {
                frameRepeated.insert(frameHashes[index])
            }
        }
        var canvasPositions: [UInt64: Int] = [:]
        var canvasRepeated = Set<UInt64>()
        let scanStart = min(contentStart, canvasView.height)
        for index in scanStart..<canvasView.height {
            if canvasPositions.updateValue(index, forKey: canvasHashes[index]) != nil {
                canvasRepeated.insert(canvasHashes[index])
            }
        }
        var votes: [Int: Int] = [:]
        for index in contentStart..<(contentStart + contentHeight) {
            let hash = frameHashes[index]
            guard !frameRepeated.contains(hash), !canvasRepeated.contains(hash),
                  let canvasIndex = canvasPositions[hash] else { continue }
            // 帧第 contentStart 行（内容区顶部）对应画布第 startY 行
            let delta = canvasIndex - index
            let startY = contentStart + delta
            guard startY >= scanStart, startY + contentHeight <= canvasView.height else { continue }
            votes[delta, default: 0] += 1
        }
        let ranked = votes.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return abs(lhs.key) < abs(rhs.key)
        }
        for (delta, _) in ranked.prefix(4) {
            let startY = contentStart + delta
            guard startY >= scanStart, startY + contentHeight <= canvasView.height else { continue }
            if ScrollStitch.regionsMatch(frame: frame, frameStart: contentStart,
                                         canvas: canvasView, canvasStart: startY,
                                         lineCount: contentHeight, config: config) {
                return true
            }
        }
        return false
    }

    // MARK: - 固定元素（顶部吸顶栏 / 底部工具栏）

    /// 把这一帧的逐行指纹记进检测窗口（只留最近几帧，尺寸不一致的帧直接丢掉）。
    /// 垂直 / 内部纵向滚动只需行指纹，不计算列指纹。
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
