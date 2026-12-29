import Foundation

// 长截图块级配准内核（纯逻辑，可单测）。
//
// 思路：从画布与下一帧的重叠带里生成纹理块 → 在下一帧里做 ZNCC 匹配 → 按接缝位置投票。
// 预检只在下一帧顶部（滚动方向前缘）的窄带里搜；票数不足 / 离散 / 双峰时，再用整帧兜底搜索。
// 灰度降采样只负责快速定位，真正落地前由 `ScrollStitch` 在全分辨率做逐行色差 + 坏行占比复核，
// 避免降采样 1 像素误差把接缝拼重或吞行。

/// 匿名 mmap 的可复用大缓冲（`BlockRegistration` 的场 / 积分图 scratch 用）。
///
/// 为什么不用 Swift `Array` 或 `[Double](repeating:count:)`：
/// - 这些缓冲有 2~4MB，属于 malloc 的 large allocation；`free` 之后块留在 `Malloc Large (empty)`
///   里（页仍是 dirty、照样算进 footprint，系统不回收），长截图取消后就是十几 MB 的残留。
///   mmap 的页在 `munmap`（会话结束 scratch 释放）时立即还给系统。
/// - 容量只增不减：方向未定时一帧会轮试纵向 / 横向（转置）两种形状，固定底栏检测也会让帧高小幅
///   抖动；按精确大小重建会每帧重新分配。这里只在容量不够时重新 mmap，形状变小只覆写前缀。
///
/// 有效内容永远是前 `n` 项（由调用方按 `rows × cols` / `(rows+1) × (cols+1)` 算，`n <= capacity`）。
/// 借用方式与 `Array` 一致（`withUnsafeBufferPointer` / `withUnsafeMutableBufferPointer`），
/// 指针只在闭包内有效。新映射的页是零页（积分图第 0 行 / 第 0 列初始为 0 的前提）。
final class ScratchBuffer<T> {
    private var base: UnsafeMutablePointer<T>?
    private var mappedBytes: Int = 0
    /// 元素容量（按页向上取整后的字节数 / 元素步长，>= 申请的元素数）
    private(set) var capacity: Int = 0

    init(capacity: Int = 0) {
        if capacity > 0 { ensureCapacity(capacity) }
    }

    deinit {
        release()
    }

    /// 容量不足时重新映射（旧映射先 munmap）；容量够就什么也不做
    func ensureCapacity(_ needed: Int) {
        guard needed > capacity else { return }
        release()
        let stride = MemoryLayout<T>.stride
        let page = Int(getpagesize())
        let bytes = ((needed * stride) + page - 1) / page * page
        let mapped = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        precondition(mapped != MAP_FAILED, "ScratchBuffer mmap 失败")
        base = mapped!.assumingMemoryBound(to: T.self)
        mappedBytes = bytes
        capacity = bytes / stride
    }

    /// 立刻把页还给系统（会话结束 / `deinit` 时）；之后仍可继续 `ensureCapacity` 复用
    func release() {
        if let base {
            munmap(UnsafeMutableRawPointer(base), mappedBytes)
        }
        base = nil
        mappedBytes = 0
        capacity = 0
    }

    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<T>) -> R) -> R {
        guard let base else { return body(UnsafeBufferPointer(start: nil, count: 0)) }
        return body(UnsafeBufferPointer(start: base, count: capacity))
    }

    func withUnsafeMutableBufferPointer<R>(_ body: (UnsafeMutableBufferPointer<T>) -> R) -> R {
        guard let base else { return body(UnsafeMutableBufferPointer(start: nil, count: 0)) }
        return body(UnsafeMutableBufferPointer(start: base, count: capacity))
    }

    /// 仅在容量范围内使用（调用方保证 `index < capacity`）
    subscript(index: Int) -> T {
        get { base![index] }
        set { base![index] = newValue }
    }
}

/// 可复用的 Context 大数组（baseField / frameField 各 ~1MB + 两个积分图各 ~2MB）：
/// 长截图每帧都会建一次 Context，复用后不再每帧分配/释放 ~6MB（减少分配抖动与内存碎片）。
///
/// 容量只增不减（有效内容是前 `rows × cols` / `(rows+1) × (cols+1)` 项）：方向未定时一帧会轮试
/// 纵向 / 横向（转置）两种形状，固定底栏检测也会让帧高小幅抖动——容量按最大需求分配一次后，形状再变
/// 只覆写不重分配；形状与上次不一致时 `cachedGridLines/cachedGridCols` 不匹配，baseField 回退到整段
/// 降采样（不会读错行）。底层是 `ScratchBuffer`（mmap），会话结束释放时页立即还给系统。
///
/// 传入 scratch 构建的 `Context` 只是**借用**这些缓冲（引用同一份 mmap，不再有数组写时复制）：
/// 下一次用同一份 scratch 建 Context 会覆写内容，所以 Context 只在该次 `align` 调用里用、不要存起来跨帧。
final class RegistrationScratch {
    let baseField = ScratchBuffer<Float>()
    let frameField = ScratchBuffer<Float>()
    let integral = ScratchBuffer<Double>()
    let integralSq = ScratchBuffer<Double>()
    /// 候选块纹理筛选用（baseField 的横向 / 纵向梯度积分图）
    let textureH = ScratchBuffer<Double>()
    let textureV = ScratchBuffer<Double>()
    /// 上一帧成功追加的行数（-1 = 没有可用缓存；0 = 画布没变；>0 = 画布尾部追加了这么多行）
    var pendingAppend: Int = -1
    /// 上一帧成功在头部前插的行数（-1 = 没有可用缓存；0 = 画布没变；>0 = 画布头部插入了这么多行）
    var pendingPrepend: Int = -1
    /// 缓存 baseField 对应的画布总行数
    var cachedCanvasLines: Int = -1
    /// 缓存 baseField 对应的滚动方向（向下取画布尾 / 向上取画布头；方向不同不能复用）
    var cachedDirection: ScrollDirection?
    /// 缓存 baseField / frameField / 积分图对应的网格形状（行 × 列）：容量复用时形状变了必须重算 baseField
    var cachedGridLines: Int = 0
    var cachedGridCols: Int = 0

    /// 会话在「成功追加 n 行」后调用（下一次 Context 构建据此增量平移 baseField）
    func noteAppended(_ newLines: Int) {
        guard cachedCanvasLines >= 0, newLines > 0 else {
            resetPending()
            return
        }
        pendingAppend = newLines
        pendingPrepend = -1
    }

    /// 会话在「成功前插 n 行」后调用（下一次 Context 构建据此前移内容并插入新的顶部行）
    func notePrepended(_ newLines: Int) {
        guard cachedCanvasLines >= 0, newLines > 0 else {
            resetPending()
            return
        }
        pendingPrepend = newLines
        pendingAppend = -1
    }

    /// 会话在「这次没动画布」后调用（失败 / 忽略 / 到上限）：下次直接复用缓存 baseField
    func noteCanvasUnchanged() {
        if cachedCanvasLines >= 0 {
            pendingAppend = 0
            pendingPrepend = 0
        }
    }

    /// 坐标系 / 画布被替换（如水平候选换来转置画布）时丢弃缓存，别跨画布复用 baseField
    func invalidate() {
        pendingAppend = -1
        pendingPrepend = -1
        cachedCanvasLines = -1
        cachedDirection = nil
        cachedGridLines = 0
        cachedGridCols = 0
    }

    private func resetPending() {
        pendingAppend = -1
        pendingPrepend = -1
    }
}

enum BlockRegistration {

    // MARK: - 可单测的公式 / 几何

    /// 向下 / 向右（尾侧进新内容）的接缝公式：
    /// `seam = nextBlockTop + deltaBottom`，其中 `deltaBottom = baseHeight - baseBlockTop`
    ///（块顶到画布底边的距离）。下一帧中 seam 之后的行才是新内容。
    static func seamY(nextBlockStart: Int, deltaBottom: Int) -> Int {
        nextBlockStart + deltaBottom
    }

        /// 候选块几何校验：整块必须完全落在画布候选带内（不越界、不跨底边），且避开固定条带。
    static func geometryValid(line: Int, cross: Int, height: Int, width: Int,
                              contentStart: Int, contentEnd: Int, cols: Int) -> Bool {
        guard height > 0, width > 0, cols >= width else { return false }
        guard line >= contentStart, cross >= 0, cross + width <= cols else { return false }
        return line + height <= contentEnd
    }

    /// 帧间位移提示的搜索半径：基准 96 行；提示越大按一半提示放大（最多半帧），
    /// 避免快滚时真实位移超出固定窗口，提示快路径直接失效退化到完整搜索。
    static func focusRadius(forHint hintNewLines: Int, frameLines: Int) -> Int {
        let base = 96
        guard frameLines > 0 else { return base }
        let scaled = max(base, max(0, hintNewLines) / 2)
        return min(max(1, frameLines / 2), scaled)
    }

    // MARK: - 上下文

    enum SearchMode {
        case narrow   // 只在下一帧滚动方向前缘窄带搜索
        case full     // 整帧兜底
    }

    enum SearchResult {
        /// 找到了唯一、够可信的接缝（roll 方向保持像素级 1:1；调用方仍需全分辨率逐行复核；
        /// crossShift 为横向偏移，正数表示 next 画面向右/下偏了 crossShift 像素）
        case matched(newLines: Int, refineRadius: Int, crossShift: Int)
        /// 存在多峰 / 票数分散 / 接缝冲突
        case ambiguous
        /// 没有足够可信的块匹配
        case none
    }

    /// 一次配准用的只读上下文。字段 `baseField` / `frameField` / `frameIntegral` / `frameIntegralSq`
    /// 在传了 `scratch` 时是 scratch 缓冲的借用（同一份 mmap），只在该次 `align` 调用内有效。
    struct Context {
        let config: StitchConfig
        let direction: ScrollDirection
        let frameLines: Int
        let band: Int
        let ds: Int
        let gridLines: Int
        let gridCols: Int
        let baseField: ScratchBuffer<Float>
        let frameField: ScratchBuffer<Float>
        let frameIntegral: ScratchBuffer<Double>
        let frameIntegralSq: ScratchBuffer<Double>
        let blocks: [CandidateBlock]

        struct CandidateBlock {
            let line: Int        // 滚动方向像素坐标（1:1 全分辨率；画布候选带内，已避开固定条带）
            let cross: Int       // 横向降采样格坐标
            let height: Int
            let width: Int
            let deltaBottom: Int // 块顶到画布底边的距离（原像素）
            let texture: Double
            let values: [Float]
            let mean: Double
            let variance: Double
        }

        /// 内存 `PixelBuffer` 帧 + 画布入口（单测 / 旧路径）
        init?(frame: PixelBuffer, canvas: PixelBuffer, direction: ScrollDirection, config: StitchConfig,
              scratch: RegistrationScratch? = nil) {
            self.init(frameSource: frame, canvasSource: canvas, direction: direction, config: config, scratch: scratch)
        }

        /// 帧 `PixelBuffer` + 画布只读视图入口（单测）
        init?(frame: PixelBuffer, canvas: CanvasView, direction: ScrollDirection, config: StitchConfig,
              scratch: RegistrationScratch? = nil) {
            self.init(frameSource: frame, canvasSource: canvas, direction: direction, config: config, scratch: scratch)
        }

        /// 帧 / 画布都是只读视图入口（长截图：mmap 帧缓冲 + `CanvasBuffer.view`，都不复制）
        init?(frame: CanvasView, canvas: CanvasView, direction: ScrollDirection, config: StitchConfig,
              scratch: RegistrationScratch? = nil) {
            self.init(frameSource: frame, canvasSource: canvas, direction: direction, config: config, scratch: scratch)
        }

        private init?<F: PixelSource, C: PixelSource>(frameSource frame: F, canvasSource canvas: C,
                                                      direction: ScrollDirection, config: StitchConfig,
                                                      scratch: RegistrationScratch? = nil) {
            guard direction == .down || direction == .up else { return nil }
            // 帧底部的固定条带（底部工具栏）不参与配准：有效帧高 = 原帧高 - 底部条带。
            // 之后所有行坐标（baseField / frameField / contentStart..End / seam）都在「有效帧高」坐标系里。
            let trailingBand = max(0, config.trailingFixedBandLines)
            let pixelHeight = frame.pixelHeight
            let frameLines = pixelHeight - trailingBand
            let canvasWidth = canvas.pixelWidth
            let canvasHeight = canvas.pixelHeight
            let canvasLines = canvasHeight
            let frameLineLength = frame.pixelWidth
            let canvasLineLength = canvasWidth
            guard trailingBand < pixelHeight,
                  frameLines > 0, canvasLines > 0, frameLineLength > 0,
                  frameLineLength == canvasLineLength, frameLines <= canvasLines else { return nil }

            self.config = config
            self.direction = direction
            self.frameLines = frameLines
            self.band = max(0, config.fixedBandLines)

            // 基带来源：向下滚取画布尾部有效帧高；向上滚取画布头部有效帧高（吸顶栏 + 顶部内容区）
            let baseBandStart = direction == .down ? canvasLines - frameLines : 0
            // 只沿「横向」降采样（灰度块平均到约 256 列），滚动方向（线）保持 1:1 全分辨率：
            // 细文字行在降采样里一旦跨格就会丢失，而滚动方向的像素级对齐正是最关键的定位依据。
            let ds = max(1, (frameLineLength + 255) / 256)
            self.ds = ds
            let gridLines = max(1, frameLines)
            let gridCols = max(1, (frameLineLength + ds - 1) / ds)
            self.gridLines = gridLines
            self.gridCols = gridCols

            let baseField: ScratchBuffer<Float>
            let frameField: ScratchBuffer<Float>
            let integral: ScratchBuffer<Double>
            let integralSq: ScratchBuffer<Double>
            if let scratch {
                // 复用大缓冲：不再每帧分配/释放 ~6MB（调用方保证上一次 Context 已用完）。
                // 缓冲按容量复用（只增不减）：形状变了不重建，靠 cachedGridLines/Cols 判断 baseField 能否增量续用；
                // 形状一致时 baseField 还能跨帧增量维护：
                // - 向下：新 baseField = 旧 baseField 上移 n 行 + 上一帧 frameField 的末 n 行
                // - 向上：吸顶栏不动，新 baseField = 吸顶栏 + 上一帧 frameField 的顶部 n 行 + 旧内容下移 n 行
                let expectedCount = gridLines * gridCols
                let pendingShift = direction == .down ? scratch.pendingAppend : scratch.pendingPrepend
                let band = self.band
                let sameGrid = scratch.cachedGridLines == gridLines && scratch.cachedGridCols == gridCols
                    && scratch.baseField.capacity >= expectedCount
                    && scratch.frameField.capacity >= expectedCount
                let canReuseBase: Bool
                if direction == .down {
                    canReuseBase = sameGrid && pendingShift >= 0 && pendingShift < frameLines
                        && scratch.cachedDirection == direction
                        && scratch.cachedCanvasLines + pendingShift == canvasLines
                } else {
                    canReuseBase = sameGrid && pendingShift >= 0 && pendingShift < frameLines - band
                        && scratch.cachedDirection == direction
                        && scratch.cachedCanvasLines + pendingShift == canvasLines
                }
                if canReuseBase {
                    if pendingShift > 0 {
                        let stride = MemoryLayout<Float>.stride
                        if direction == .down {
                            scratch.baseField.withUnsafeMutableBufferPointer { bp in
                                scratch.frameField.withUnsafeBufferPointer { fp in
                                    let dst = bp.baseAddress!
                                    let src = fp.baseAddress!
                                    let keepRows = frameLines - pendingShift
                                    memmove(dst, dst + pendingShift * gridCols, keepRows * gridCols * stride)
                                    memcpy(dst + keepRows * gridCols, src + keepRows * gridCols,
                                           pendingShift * gridCols * stride)
                                }
                            }
                        } else {
                            // 向上：新画布顶部有效帧高 = 吸顶栏（保持画布原样）+ 上一帧视口内容区；
                            // 上一帧 frameField 的内容区正好是现在画布顶部的内容区（新内容 + 重叠旧内容）
                            scratch.baseField.withUnsafeMutableBufferPointer { bp in
                                scratch.frameField.withUnsafeBufferPointer { fp in
                                    let dst = bp.baseAddress!
                                    let src = fp.baseAddress!
                                    memcpy(dst + band * gridCols,
                                           src + band * gridCols,
                                           (frameLines - band) * gridCols * stride)
                                }
                            }
                        }
                    }
                } else {
                    canvas.withPixelBase { p in
                        Self.fillDownsampleGray(into: scratch.baseField, width: canvasWidth, pixels: p,
                                                lineStart: baseBandStart, lines: frameLines,
                                                lineLength: frameLineLength, ds: ds,
                                                gridLines: gridLines, gridCols: gridCols)
                    }
                }
                scratch.pendingAppend = -1     // 已消费；本次结果由会话重新通知
                scratch.pendingPrepend = -1
                scratch.cachedCanvasLines = canvasLines
                scratch.cachedDirection = direction
                scratch.cachedGridLines = gridLines
                scratch.cachedGridCols = gridCols
                frame.withPixelBase { p in
                    Self.fillDownsampleGray(into: scratch.frameField, width: frame.pixelWidth, pixels: p,
                                            lineStart: 0, lines: frameLines,
                                            lineLength: frameLineLength, ds: ds,
                                            gridLines: gridLines, gridCols: gridCols)
                }
                Self.fillIntegrals(scratch.frameField, rows: gridLines, cols: gridCols,
                                   integral: scratch.integral, integralSq: scratch.integralSq)
                baseField = scratch.baseField
                frameField = scratch.frameField
                integral = scratch.integral
                integralSq = scratch.integralSq
            } else {
                baseField = canvas.withPixelBase { p in
                    Self.downsampleGray(width: canvasWidth, pixels: p,
                                        lineStart: baseBandStart, lines: frameLines,
                                        lineLength: frameLineLength, ds: ds,
                                        gridLines: gridLines, gridCols: gridCols)
                }
                frameField = frame.withPixelBase { p in
                    Self.downsampleGray(width: frame.pixelWidth, pixels: p,
                                        lineStart: 0, lines: frameLines,
                                        lineLength: frameLineLength, ds: ds,
                                        gridLines: gridLines, gridCols: gridCols)
                }
                (integral, integralSq) = Self.makeIntegrals(frameField, rows: gridLines, cols: gridCols)
            }
            self.baseField = baseField
            self.frameField = frameField
            self.frameIntegral = integral
            self.frameIntegralSq = integralSq

            // 内容区（避开顶部固定条带；底部条带已在有效帧高里裁掉；线方向 1:1 像素）
            let contentStart = min(gridLines, self.band)
            let contentEnd = gridLines
            guard contentEnd - contentStart >= 2 else { return nil }

            let contentLines = max(1, contentEnd - contentStart)
            let blockHeight = max(4, min(16, gridLines / 16))
            let blockWidth = max(8, min(32, gridCols / 4))
            guard blockHeight >= 2, blockWidth >= 2,
                  contentEnd - contentStart >= blockHeight, gridCols >= blockWidth else { return nil }

            let lineStep = max(1, blockHeight / 2)
            let crossStep = max(1, blockWidth / 2)
            var linePositions: [Int] = []
            let maxLineTop = contentEnd - blockHeight
            var line = contentStart
            while line <= maxLineTop {
                linePositions.append(line)
                line += lineStep
            }
            if let last = linePositions.last, last != maxLineTop {
                linePositions.append(maxLineTop)
            }
            var crossPositions: [Int] = []
            let maxCrossLeft = gridCols - blockWidth
            var cross = 0
            while cross <= maxCrossLeft {
                crossPositions.append(cross)
                cross += crossStep
            }
            if let last = crossPositions.last, last != maxCrossLeft {
                crossPositions.append(maxCrossLeft)
            }

            // 候选块纹理：先建 baseField 的梯度积分图（横 |f[x+1]-f[x]| / 纵 |f[y+1]-f[y]|），
            // 每块纹理分 O(1) 查出来（原来 1700+ 个候选块 × 512 格逐格扫 ≈ 90 万次）
            let textureH: ScratchBuffer<Double>
            let textureV: ScratchBuffer<Double>
            if let scratch {
                Self.fillTextureIntegrals(baseField, rows: gridLines, cols: gridCols,
                                          hInt: scratch.textureH, vInt: scratch.textureV)
                textureH = scratch.textureH
                textureV = scratch.textureV
            } else {
                textureH = ScratchBuffer<Double>()
                textureV = ScratchBuffer<Double>()
                Self.fillTextureIntegrals(baseField, rows: gridLines, cols: gridCols,
                                          hInt: textureH, vInt: textureV)
            }
            var textured: [(line: Int, cross: Int, texture: Double)] = []
            textured.reserveCapacity(linePositions.count * crossPositions.count)
            for bl in linePositions {
                for bx in crossPositions {
                    guard geometryValid(line: bl, cross: bx, height: blockHeight, width: blockWidth,
                                        contentStart: contentStart, contentEnd: contentEnd, cols: gridCols) else {
                        continue
                    }
                    let texture = Self.textureFromIntegrals(h: textureH, v: textureV,
                                                            cols: gridCols, line: bl, cross: bx,
                                                            height: blockHeight, width: blockWidth)
                    guard texture >= 1.0 else { continue }
                    textured.append((bl, bx, texture))
                }
            }
            guard !textured.isEmpty else { return nil }

            // values / 均值 / 方差只为最终选中的 ≤32 块算（原来每个候选位置都算一遍 = 白算 1700+ × 512 格）
            textured.sort { lhs, rhs in
                if lhs.texture != rhs.texture { return lhs.texture > rhs.texture }
                if lhs.line != rhs.line { return lhs.line < rhs.line }
                return lhs.cross < rhs.cross
            }
            let zoneCount = 8
            let zoneSpan = max(1, contentLines / zoneCount)
            let maxPerZone = 4
            var chosen: [CandidateBlock] = []
            var zoneUsed = [Int](repeating: 0, count: zoneCount)
            for item in textured {
                let zone = min(zoneCount - 1, max(0, (item.line - contentStart) / zoneSpan))
                guard zoneUsed[zone] < maxPerZone else { continue }
                var values = [Float]()
                values.reserveCapacity(blockHeight * blockWidth)
                var sum = 0.0
                for y in 0..<blockHeight {
                    let rowBase = (item.line + y) * gridCols + item.cross
                    for x in 0..<blockWidth {
                        let v = baseField[rowBase + x]
                        values.append(v)
                        sum += Double(v)
                    }
                }
                let count = Double(values.count)
                let mean = sum / count
                var variance = 0.0
                for v in values {
                    let d = Double(v) - mean
                    variance += d * d
                }
                guard variance / count > 1e-4 else { continue }
                let baseBlockTopPx = item.line
                let deltaBottom = max(0, frameLines - baseBlockTopPx)
                chosen.append(CandidateBlock(line: item.line, cross: item.cross, height: blockHeight, width: blockWidth,
                                             deltaBottom: deltaBottom,
                                             texture: item.texture,
                                             values: values, mean: mean, variance: variance))
                zoneUsed[zone] += 1
                if chosen.count >= 32 { break }
            }
            self.blocks = chosen
        }

        // MARK: 匹配 / 投票

        /// - Parameters:
        ///   - focusNewLines: 快速位移估计提示（帧间指纹估出来的位移）；只在 `.narrow` 下生效：
        ///     每块只在「它大概会落在的位置 ± focusRadius 行」附近搜（范围小 3~8 倍）；没命中调用方会退回完整窄带/全图搜索
        func search(mode: SearchMode, focusNewLines: Int? = nil, focusRadius: Int = 96) -> SearchResult {
            let blockHeight = blocks.first?.height ?? 0
            let blockWidth = blocks.first?.width ?? 0
            guard blockHeight > 0, blockWidth > 0 else { return .none }

            // 下一帧里允许搜索的内容区（避开固定条带）
            let contentStart = min(gridLines, band)
            let contentEnd = gridLines
            let contentHeight = contentEnd - contentStart
            guard contentHeight >= blockHeight else { return .none }

            let searchStart: Int
            let searchEnd: Int // block top 的上界（含）
            switch mode {
            case .narrow:
                let bandHeight = max(blockHeight, Int(Double(contentHeight) * 0.4))
                if direction == .down {
                    // 向下滚：新内容从底部进，旧内容在画面上移 → 在帧顶部 40% 找
                    searchStart = contentStart
                    searchEnd = min(contentEnd - blockHeight, contentStart + bandHeight - blockHeight)
                } else {
                    // 向上滚：新内容从顶部进，旧内容在画面下移 → 在帧底部 40% 找
                    searchEnd = contentEnd - blockHeight
                    searchStart = max(contentStart, contentEnd - bandHeight)
                }
            case .full:
                searchStart = contentStart
                searchEnd = contentEnd - blockHeight
            }
            guard searchStart <= searchEnd else { return .none }

            let maxCrossCells = max(0, max(0, config.maxCrossAxisShiftPx) / ds)
            let maxCrossPx = max(0, config.maxCrossAxisShiftPx)
            let peakSeparation = max(1, blockHeight / 2)
            let bimodalMargin = 0.06
            let znccThreshold = 0.75
            let minVotes = 2
            let ambiguityRatio = 0.6

            struct Vote {
                let shiftPx: Int
                let crossCells: Int
                let score: Double
            }
            var votes: [Vote] = []
            var ambiguousBlocks = 0

            // 热循环（每帧 32 块 × 几百个位置 × 512 像素 ZNCC）：先拿数组基址去掉逐元素边界检查。
            // 指针只在 withUnsafeBufferPointer 闭包内有效：整个块匹配循环放进嵌套闭包，
            // 不让 baseAddress 逃出作用域（旧写法提前取到闭包外是未定义行为）。
            let integralStride = gridCols + 1
            let blockPixelCount = Double(blockHeight * blockWidth)
            // 只有 ≥ 这个分数的峰才可能参与「第二峰」判断（bestScore 至少 znccThreshold）
            let peakKeepThreshold = znccThreshold - bimodalMargin

            let focusHint: Int? = (mode == .narrow ? focusNewLines : nil)

            frameField.withUnsafeBufferPointer { fieldBuffer in
                frameIntegral.withUnsafeBufferPointer { integralBuffer in
                    frameIntegralSq.withUnsafeBufferPointer { integralSqBuffer in
                        guard let fieldBase = fieldBuffer.baseAddress,
                              let integralBase = integralBuffer.baseAddress,
                              let integralSqBase = integralSqBuffer.baseAddress else { return }
                        for block in blocks {
                            // 有提示时把这块的搜索窗口缩到「块顶 - 估计位移」附近；缩完为空就跳过这块
                            var blockSearchStart = searchStart
                            var blockSearchEnd = searchEnd
                            if let hint = focusHint {
                                let center = direction == .down ? block.line - hint : block.line + hint
                                blockSearchStart = max(searchStart, center - focusRadius)
                                blockSearchEnd = min(searchEnd, center + focusRadius)
                                if blockSearchStart > blockSearchEnd { continue }
                            }
                            var bestScore = -Double.infinity
                            var bestLine = 0
                            var bestCross = block.cross
                            var bestDxPx = 0
                            // 记录每个 (line, dx) 的得分，用于检测相距较远的第二峰
                            struct Peak {
                                let line: Int
                                let cross: Int
                                let score: Double
                            }
                            var peaks: [Peak] = []
                            peaks.reserveCapacity(64)

                            block.values.withUnsafeBufferPointer { blockValues in
                                let bv = blockValues.baseAddress!
                                for ny in blockSearchStart...blockSearchEnd {
                                    for dxCell in -maxCrossCells...maxCrossCells {
                                        let nx = block.cross + dxCell
                                        guard nx >= 0, nx + blockWidth <= gridCols else { continue }
                                        let a = ny * integralStride + nx
                                        let b = a + blockWidth
                                        let c = (ny + blockHeight) * integralStride + nx
                                        let d = c + blockWidth
                                        let sum = integralBase[d] - integralBase[b] - integralBase[c] + integralBase[a]
                                        let sumSq = integralSqBase[d] - integralSqBase[b] - integralSqBase[c] + integralSqBase[a]
                                        let windowMean = sum / blockPixelCount
                                        let windowVariance = sumSq / blockPixelCount - windowMean * windowMean
                                        guard windowVariance > 1e-4 else { continue }
                                        let windowVar = windowVariance * blockPixelCount
                                        let dxPx = abs(dxCell) * ds
                                        guard dxPx <= maxCrossPx else { continue }
                                        // ZNCC（内联 + 裸指针；公式与 BlockRegistration.zncc 完全一致）
                                        var dot = 0.0
                                        var k = 0
                                        for row in 0..<blockHeight {
                                            var fi = (ny + row) * gridCols + nx
                                            for _ in 0..<blockWidth {
                                                dot += Double(bv[k]) * Double(fieldBase[fi])
                                                k += 1
                                                fi += 1
                                            }
                                        }
                                        let numerator = dot - blockPixelCount * block.mean * windowMean
                                        let denominator = (block.variance * windowVar).squareRoot()
                                        guard denominator > 1e-9 else { continue }
                                        let score = numerator / denominator
                                        if score >= peakKeepThreshold {
                                            peaks.append(Peak(line: ny, cross: nx, score: score))
                                        }
                                        if score > bestScore {
                                            bestScore = score
                                            bestLine = ny
                                            bestCross = nx
                                            bestDxPx = dxPx
                                        }
                                    }
                                }
                            }
                            guard bestScore >= znccThreshold else { continue }
                            guard bestDxPx <= maxCrossPx else { continue }

                            // 双峰过滤：离最佳峰足够远的第二峰如果也很高 → 这个块不可信，丢弃
                            var secondPeak = -Double.infinity
                            for peak in peaks {
                                if abs(peak.line - bestLine) > peakSeparation {
                                    secondPeak = max(secondPeak, peak.score)
                                }
                            }
                            if secondPeak >= bestScore - bimodalMargin {
                                ambiguousBlocks += 1
                                continue
                            }

                            // 向下：seamY = nextTop + (frameLines - baseTop) → newLines = frameLines - seamY
                            // 向上：新内容从顶部进，旧内容下移 → newLines = nextTop - baseTop
                            let shiftPx: Int
                            if direction == .down {
                                let seam = BlockRegistration.seamY(nextBlockStart: bestLine, deltaBottom: block.deltaBottom)
                                guard seam < frameLines else { continue }
                                shiftPx = frameLines - seam
                            } else {
                                shiftPx = bestLine - block.line
                            }
                            guard shiftPx > 0 else { continue }
                            let crossCells = bestCross - block.cross
                            votes.append(Vote(shiftPx: shiftPx, crossCells: crossCells, score: bestScore))
                        }
                    }
                }
            }

            guard votes.count >= minVotes else {
                if ambiguousBlocks > 0 || (mode == .full && !votes.isEmpty) { return .ambiguous }
                return .none
            }

            // 按接缝位移投票，允许相邻 ±1 像素的微弱误差
            var counts: [Int: Int] = [:]
            for vote in votes {
                counts[vote.shiftPx, default: 0] += 1
            }
            let centers = Array(counts.keys).sorted()
            func countAt(_ value: Int) -> Int { counts[value] ?? 0 }
            func windowCount(_ center: Int) -> Int {
                countAt(center - 1) + countAt(center) + countAt(center + 1)
            }

            var topCenter = centers[0]
            var topCount = windowCount(topCenter)
            for center in centers.dropFirst() {
                let count = windowCount(center)
                if count > topCount || (count == topCount && countAt(center) > countAt(topCenter)) {
                    topCount = count
                    topCenter = center
                }
            }
            guard topCount >= minVotes else { return .ambiguous }

            let members = votes.filter { abs($0.shiftPx - topCenter) <= 1 }
            guard members.count >= minVotes else { return .ambiguous }
            let memberScore = members.reduce(0.0) { $0 + $1.score }
            let weightedShift = members.reduce(0.0) { $0 + Double($1.shiftPx) * $1.score } / max(memberScore, 1e-9)
            let shiftPx = Int(weightedShift.rounded())
            let weightedCross = members.reduce(0.0) { $0 + Double($1.crossCells) * $1.score } / max(memberScore, 1e-9)
            let crossShiftCells = Int(weightedCross.rounded())
            let remainder = votes.count - members.count

            // 票数分散 / 第二簇接近 → 存疑
            if remainder >= max(minVotes, Int((Double(members.count) * ambiguityRatio).rounded(.up))) {
                return .ambiguous
            }
            if Double(members.count) / Double(votes.count) < 0.6 {
                return .ambiguous
            }
            // 成员本身还要相对集中（不能只是 ±1 窗口凑出来的）
            let spread = (members.map { $0.shiftPx }.max() ?? shiftPx)
                - (members.map { $0.shiftPx }.min() ?? shiftPx)
            if spread > 2 { return .ambiguous }

            let newLines = shiftPx
            guard newLines > 0, newLines < frameLines else { return .ambiguous }
            return .matched(newLines: newLines, refineRadius: 3,
                            crossShift: crossShiftCells * ds)
        }

        // MARK: 灰度降采样 / 积分图

        private static func makeIntegrals(_ field: ScratchBuffer<Float>, rows: Int, cols: Int)
            -> (ScratchBuffer<Double>, ScratchBuffer<Double>) {
            let integral = ScratchBuffer<Double>()
            let integralSq = ScratchBuffer<Double>()
            fillIntegrals(field, rows: rows, cols: cols, integral: integral, integralSq: integralSq)
            return (integral, integralSq)
        }

        /// 写积分图到可复用缓冲：容量够就原地覆写前 `(rows+1)×(cols+1)` 项，形状变化不重新分配
        private static func fillIntegrals(_ field: ScratchBuffer<Float>, rows: Int, cols: Int,
                                          integral: ScratchBuffer<Double>, integralSq: ScratchBuffer<Double>) {
            let stride = cols + 1
            let count = (rows + 1) * stride
            integral.ensureCapacity(count)
            integralSq.ensureCapacity(count)
            field.withUnsafeBufferPointer { f in
                integral.withUnsafeMutableBufferPointer { ip in
                    integralSq.withUnsafeMutableBufferPointer { sp in
                        let fb = f.baseAddress!
                        let ib = ip.baseAddress!
                        let sb = sp.baseAddress!
                        // 复用缓冲可能换了行/列形状（或映射的是新页）：先清第 0 行 / 第 0 列（积分图公式依赖它们为 0）
                        for x in 0...cols {
                            ib[x] = 0
                            sb[x] = 0
                        }
                        for y in 0...rows {
                            ib[y * stride] = 0
                            sb[y * stride] = 0
                        }
                        for y in 0..<rows {
                            var rowSum = 0.0
                            var rowSumSq = 0.0
                            let srcBase = y * cols
                            let dstBase = (y + 1) * stride
                            let prevBase = y * stride
                            for x in 0..<cols {
                                let v = Double(fb[srcBase + x])
                                rowSum += v
                                rowSumSq += v * v
                                ib[dstBase + x + 1] = ib[prevBase + x + 1] + rowSum
                                sb[dstBase + x + 1] = sb[prevBase + x + 1] + rowSumSq
                            }
                        }
                    }
                }
            }
        }

        /// 建 baseField 的梯度积分图：
        /// - hInt / vInt 各是 (rows+1)×(cols+1) 的积分图；hInt 累计横向差 |f[x+1]-f[x]|，vInt 累计纵向差 |f[y+1]-f[y]|。
        /// - 越界的边按 0 处理（和原 textureScore 的 `if x+1 < maxCross` 条件等价）。
        private static func fillTextureIntegrals(_ field: ScratchBuffer<Float>, rows: Int, cols: Int,
                                                 hInt: ScratchBuffer<Double>, vInt: ScratchBuffer<Double>) {
            let stride = cols + 1
            let count = (rows + 1) * stride
            hInt.ensureCapacity(count)
            vInt.ensureCapacity(count)
            field.withUnsafeBufferPointer { f in
                hInt.withUnsafeMutableBufferPointer { hp in
                    vInt.withUnsafeMutableBufferPointer { vp in
                        let fb = f.baseAddress!
                        let hb = hp.baseAddress!
                        let vb = vp.baseAddress!
                        // 复用缓冲换了行列形状（或映射的是新页）时清第 0 行 / 第 0 列（积分图公式依赖）
                        for x in 0...cols {
                            hb[x] = 0
                            vb[x] = 0
                        }
                        for y in 0...rows {
                            hb[y * stride] = 0
                            vb[y * stride] = 0
                        }
                        for y in 0..<rows {
                            var hRow = 0.0
                            var vRow = 0.0
                            let src = y * cols
                            let dst = (y + 1) * stride
                            let prev = y * stride
                            let hasDown = y + 1 < rows
                            for x in 0..<cols {
                                if x + 1 < cols {
                                    hRow += Double(abs(fb[src + x + 1] - fb[src + x]))
                                }
                                if hasDown {
                                    vRow += Double(abs(fb[src + cols + x] - fb[src + x]))
                                }
                                hb[dst + x + 1] = hb[prev + x + 1] + hRow
                                vb[dst + x + 1] = vb[prev + x + 1] + vRow
                            }
                        }
                    }
                }
            }
        }

        /// 用积分图 O(1) 算一块的纹理分（= `textureScore` 的解析等价版；候选块保证不越界）
        private static func textureFromIntegrals(h: ScratchBuffer<Double>, v: ScratchBuffer<Double>, cols: Int,
                                                 line: Int, cross: Int, height: Int, width: Int) -> Double {
            let stride = cols + 1
            let hColsEnd = cross + width - 1      // 横向差只有 width-1 列
            let vRowsEnd = line + height - 1      // 纵向差只有 height-1 行
            var hSum = 0.0
            if hColsEnd > cross {
                hSum = h[(line + height) * stride + hColsEnd] - h[line * stride + hColsEnd]
                    - h[(line + height) * stride + cross] + h[line * stride + cross]
            }
            var vSum = 0.0
            if vRowsEnd > line {
                vSum = v[(line + height - 1) * stride + cross + width] - v[line * stride + cross + width]
                    - v[(line + height - 1) * stride + cross] + v[line * stride + cross]
            }
            let count = height * (width - 1) + (height - 1) * width
            return count > 0 ? (hSum + vSum) / Double(count) : 0
        }

        /// 把画布的一段（或整帧）按「线 × 横向」方向转成降采样灰度（`pixels` 直接给像素基址，零拷贝）。
        private static func downsampleGray(width: Int, pixels p: UnsafePointer<UInt8>,
                                          lineStart: Int, lines: Int,
                                          lineLength: Int, ds: Int,
                                          gridLines: Int, gridCols: Int) -> ScratchBuffer<Float> {
            let out = ScratchBuffer<Float>()
            fillDownsampleGray(into: out, width: width, pixels: p, lineStart: lineStart, lines: lines,
                               lineLength: lineLength, ds: ds, gridLines: gridLines, gridCols: gridCols)
            return out
        }

        /// 同 `downsampleGray`，但写进可复用缓冲（容量够就原地覆写前 `gridLines×gridCols` 项，0 分配）
        private static func fillDownsampleGray(into out: ScratchBuffer<Float>, width: Int, pixels p: UnsafePointer<UInt8>,
                                              lineStart: Int, lines: Int,
                                              lineLength: Int, ds: Int,
                                              gridLines: Int, gridCols: Int) {
            let count = gridLines * gridCols
            out.ensureCapacity(count)
            out.withUnsafeMutableBufferPointer { dst in
                let outBase = dst.baseAddress!
                let rowBytes = width * 4
                // 垂直滚动（唯一常用方向）：一行行顺序读像素（地址只加 4），比原逐格算 (y*width+x)*4 快
                for gy in 0..<min(gridLines, lines) {
                    let row = p + (lineStart + gy) * rowBytes
                    let dstRow = outBase + gy * gridCols
                    for gx in 0..<gridCols {
                        let col0 = gx * ds
                        let col1 = min(lineLength, col0 + ds)
                        guard col1 > col0 else { continue }
                        var sum = 0
                        var idx = col0 * 4
                        let end = col1 * 4
                        while idx < end {
                            sum += Int(row[idx]) * 299 + Int(row[idx + 1]) * 587
                                + Int(row[idx + 2]) * 114
                            idx += 4
                        }
                        dstRow[gx] = Float(sum) / Float((col1 - col0) * 1000)
                    }
                }
            }
        }
    }
}


/// 像素源抽象：`PixelBuffer`（堆数组）与 `CanvasView`（mmap 帧缓冲只读视图）都能提供像素基址，
/// 且只在闭包作用域内借用，避免把 `withUnsafeBufferPointer` 的指针逃逸出去。
private protocol PixelSource {
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    func withPixelBase<R>(_ body: (UnsafePointer<UInt8>) -> R) -> R
}

extension PixelBuffer: PixelSource {
    var pixelWidth: Int { width }
    var pixelHeight: Int { height }
    func withPixelBase<R>(_ body: (UnsafePointer<UInt8>) -> R) -> R {
        pixels.withUnsafeBufferPointer { buf in
            body(buf.baseAddress ?? CanvasView.emptyPointer)
        }
    }
}

extension CanvasView: PixelSource {
    var pixelWidth: Int { width }
    var pixelHeight: Int { height }
    func withPixelBase<R>(_ body: (UnsafePointer<UInt8>) -> R) -> R {
        body(base)
    }
}
