import Foundation

/// 长截图块级配准内核（纯逻辑，可单测）。
///
/// 思路：从画布与下一帧的重叠带里生成纹理块 → 在下一帧里做 ZNCC 匹配 → 按接缝位置投票。
/// 预检只在下一帧顶部（滚动方向前缘）的窄带里搜；票数不足 / 离散 / 双峰时，再用整帧兜底搜索。
/// 灰度降采样只负责快速定位，真正落地前由 `ScrollStitch` 在全分辨率做逐行色差 + 坏行占比复核，
/// 避免降采样 1 像素误差把接缝拼重或吞行。
/// 可复用的 Context 大数组（baseField / frameField 各 ~1MB + 两个积分图各 ~2MB）：
/// 长截图每帧都会建一次 Context，复用后不再每帧 malloc/free ~6MB（减少分配抖动与内存碎片）。
final class RegistrationScratch {
    var baseField: [Float] = []
    var frameField: [Float] = []
    var integral: [Double] = []
    var integralSq: [Double] = []
    /// 候选块纹理筛选用（baseField 的横向 / 纵向梯度积分图）
    var textureH: [Double] = []
    var textureV: [Double] = []
    /// 上一帧成功追加的行数（-1 = 没有可用缓存；0 = 画布没变；>0 = 画布尾部追加了这么多行）
    var pendingAppend: Int = -1
    /// 缓存 baseField 对应的画布总行数
    var cachedCanvasLines: Int = -1

    /// 会话在「成功追加 n 行」后调用（下一次 Context 构建据此增量平移 baseField）
    func noteAppended(_ newLines: Int) {
        guard cachedCanvasLines >= 0, newLines > 0 else {
            pendingAppend = -1
            return
        }
        pendingAppend = newLines
    }

    /// 会话在「这次没动画布」后调用（失败 / 忽略 / 到上限）：下次直接复用缓存 baseField
    func noteCanvasUnchanged() {
        if cachedCanvasLines >= 0 { pendingAppend = 0 }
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

    /// 向上 / 向左（首侧进新内容）的接缝公式：`seam = nextBlockTop - deltaTop`
    ///（块顶到画布顶边的距离），seam 之前的行是新内容。
    static func seamYLeading(nextBlockStart: Int, deltaTop: Int) -> Int {
        nextBlockStart - deltaTop
    }

    /// 候选块几何校验：整块必须完全落在画布候选带内（不越界、不跨底边），且避开固定条带。
    static func geometryValid(line: Int, cross: Int, height: Int, width: Int,
                              contentStart: Int, contentEnd: Int, cols: Int) -> Bool {
        guard height > 0, width > 0, cols >= width else { return false }
        guard line >= contentStart, cross >= 0, cross + width <= cols else { return false }
        return line + height <= contentEnd
    }

    /// 梯度纹理强度：块内相邻像素灰度差绝对值的平均（0 = 纯色，越大纹理越强）。
    static func textureScore(field: [Float], rows: Int, cols: Int,
                             line: Int, cross: Int, height: Int, width: Int) -> Double {
        guard height >= 2, width >= 2 else { return 0 }
        var total: Double = 0
        var count = 0
        let maxLine = min(line + height, rows)
        let maxCross = min(cross + width, cols)
        for y in line..<maxLine {
            let rowBase = y * cols
            for x in cross..<maxCross {
                let v = field[rowBase + x]
                if x + 1 < maxCross {
                    total += Double(abs(field[rowBase + x + 1] - v))
                    count += 1
                }
                if y + 1 < maxLine {
                    total += Double(abs(field[rowBase + cols + x] - v))
                    count += 1
                }
            }
        }
        return count == 0 ? 0 : total / Double(count)
    }

    /// 零均值归一化互相关。返回 nil 表示任一块方差太小（无纹理，不可判）。
    static func zncc(block: [Float], blockMean: Double, blockVar: Double,
                     field: [Float], cols: Int,
                     line: Int, cross: Int, height: Int, width: Int,
                     windowMean: Double, windowVar: Double) -> Double? {
        guard blockVar > 1e-6, windowVar > 1e-6 else { return nil }
        var dot = 0.0
        var index = 0
        for y in 0..<height {
            var fIndex = (line + y) * cols + cross
            for _ in 0..<width {
                dot += Double(block[index]) * Double(field[fIndex])
                index += 1
                fIndex += 1
            }
        }
        let n = Double(height * width)
        let numerator = dot - n * blockMean * windowMean
        let denominator = (blockVar * windowVar).squareRoot()
        guard denominator > 1e-9 else { return nil }
        return numerator / denominator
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

    struct Context {
        let direction: ScrollDirection
        let config: StitchConfig
        let horizontal: Bool
        let frameLines: Int
        let band: Int
        let ds: Int
        let gridLines: Int
        let gridCols: Int
        let baseField: [Float]
        let frameField: [Float]
        let frameIntegral: [Double]
        let frameIntegralSq: [Double]
        let blocks: [CandidateBlock]

        struct CandidateBlock {
            let line: Int        // 滚动方向像素坐标（1:1 全分辨率；画布候选带内，已避开固定条带）
            let cross: Int       // 横向降采样格坐标
            let height: Int
            let width: Int
            let deltaBottom: Int // 仅 trailing：块顶到画布底边的距离（原像素）
            let deltaTop: Int    // 仅 leading：块顶到画布顶边的距离（原像素）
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
            let horizontal = direction.isHorizontal
            let frameLines = horizontal ? frame.pixelWidth : frame.pixelHeight
            let canvasWidth = canvas.pixelWidth
            let canvasHeight = canvas.pixelHeight
            let canvasLines = horizontal ? canvasWidth : canvasHeight
            let frameLineLength = horizontal ? frame.pixelHeight : frame.pixelWidth
            let canvasLineLength = horizontal ? canvasHeight : canvasWidth
            guard frameLines > 0, canvasLines > 0, frameLineLength > 0,
                  frameLineLength == canvasLineLength, frameLines <= canvasLines else { return nil }

            self.direction = direction
            self.config = config
            self.horizontal = horizontal
            self.frameLines = frameLines
            self.band = max(0, config.fixedBandLines)

            let trailing = (direction == .down || direction == .right)
            let baseBandStart = trailing ? canvasLines - frameLines : 0
            // 只沿「横向」降采样（灰度块平均到约 256 列），滚动方向（线）保持 1:1 全分辨率：
            // 细文字行在降采样里一旦跨格就会丢失，而滚动方向的像素级对齐正是最关键的定位依据。
            let ds = max(1, (frameLineLength + 255) / 256)
            self.ds = ds
            let gridLines = max(1, frameLines)
            let gridCols = max(1, (frameLineLength + ds - 1) / ds)
            self.gridLines = gridLines
            self.gridCols = gridCols

            let baseField: [Float]
            let frameField: [Float]
            let integral: [Double]
            let integralSq: [Double]
            if let scratch {
                // 复用大数组：不再每帧分配/释放 ~6MB（调用方保证上一次 Context 已用完）。
                // baseField（画布尾部 frameLines 行的降采样）还能跨帧增量维护：滚动方向（行）1:1 不降采样，
                // 上一帧追加了 n 行 → 新 baseField = 旧 baseField 上移 n 行 + 上一帧 frameField 的末 n 行（逐位精确，不扫画布）。
                let expectedCount = gridLines * gridCols
                let shift = scratch.pendingAppend
                let canReuseBase = shift >= 0 && shift < frameLines
                    && scratch.cachedCanvasLines + shift == canvasLines
                    && scratch.baseField.count == expectedCount
                    && scratch.frameField.count == expectedCount
                if canReuseBase {
                    if shift > 0 {
                        let stride = MemoryLayout<Float>.stride
                        scratch.baseField.withUnsafeMutableBufferPointer { bp in
                            scratch.frameField.withUnsafeBufferPointer { fp in
                                let dst = bp.baseAddress!
                                let src = fp.baseAddress!
                                let keepRows = frameLines - shift
                                memmove(dst, dst + shift * gridCols, keepRows * gridCols * stride)
                                memcpy(dst + keepRows * gridCols, src + keepRows * gridCols,
                                       shift * gridCols * stride)
                            }
                        }
                    }
                } else {
                    canvas.withPixelBase { p in
                        Self.fillDownsampleGray(into: &scratch.baseField, width: canvasWidth, pixels: p,
                                                lineStart: baseBandStart, lines: frameLines,
                                                lineLength: frameLineLength, ds: ds,
                                                gridLines: gridLines, gridCols: gridCols,
                                                horizontal: horizontal)
                    }
                }
                scratch.pendingAppend = -1     // 已消费；本次结果由会话重新通知
                scratch.cachedCanvasLines = canvasLines
                frame.withPixelBase { p in
                    Self.fillDownsampleGray(into: &scratch.frameField, width: frame.pixelWidth, pixels: p,
                                            lineStart: 0, lines: frameLines,
                                            lineLength: frameLineLength, ds: ds,
                                            gridLines: gridLines, gridCols: gridCols,
                                            horizontal: horizontal)
                }
                Self.fillIntegrals(scratch.frameField, rows: gridLines, cols: gridCols,
                                   integral: &scratch.integral, integralSq: &scratch.integralSq)
                baseField = scratch.baseField
                frameField = scratch.frameField
                integral = scratch.integral
                integralSq = scratch.integralSq
            } else {
                baseField = canvas.withPixelBase { p in
                    Self.downsampleGray(width: canvasWidth, pixels: p,
                                        lineStart: baseBandStart, lines: frameLines,
                                        lineLength: frameLineLength, ds: ds,
                                        gridLines: gridLines, gridCols: gridCols,
                                        horizontal: horizontal)
                }
                frameField = frame.withPixelBase { p in
                    Self.downsampleGray(width: frame.pixelWidth, pixels: p,
                                        lineStart: 0, lines: frameLines,
                                        lineLength: frameLineLength, ds: ds,
                                        gridLines: gridLines, gridCols: gridCols,
                                        horizontal: horizontal)
                }
                (integral, integralSq) = Self.makeIntegrals(frameField, rows: gridLines, cols: gridCols)
            }
            self.baseField = baseField
            self.frameField = frameField
            self.frameIntegral = integral
            self.frameIntegralSq = integralSq

            // 内容区（避开固定条带；线方向 1:1 像素）
            let contentStart: Int
            let contentEnd: Int
            if trailing {
                contentStart = min(gridLines, self.band)
                contentEnd = gridLines
            } else {
                contentStart = 0
                contentEnd = max(0, gridLines - self.band)
            }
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
            var textureH: [Double] = []
            var textureV: [Double] = []
            if let scratch {
                Self.fillTextureIntegrals(baseField, rows: gridLines, cols: gridCols,
                                          hInt: &scratch.textureH, vInt: &scratch.textureV)
                textureH = scratch.textureH
                textureV = scratch.textureV
            } else {
                Self.fillTextureIntegrals(baseField, rows: gridLines, cols: gridCols,
                                          hInt: &textureH, vInt: &textureV)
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
                let deltaBottom = trailing ? max(0, frameLines - baseBlockTopPx) : 0
                let deltaTop = trailing ? 0 : baseBlockTopPx
                chosen.append(CandidateBlock(line: item.line, cross: item.cross, height: blockHeight, width: blockWidth,
                                             deltaBottom: deltaBottom, deltaTop: deltaTop,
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
        func search(mode: SearchMode, focusNewLines: Int? = nil, focusRadius: Int = 64) -> SearchResult {
            let trailing = (direction == .down || direction == .right)
            let blockHeight = blocks.first?.height ?? 0
            let blockWidth = blocks.first?.width ?? 0
            guard blockHeight > 0, blockWidth > 0 else { return .none }

            // 下一帧里允许搜索的内容区（避开固定条带）
            let contentStart = trailing ? min(gridLines, band) : 0
            let contentEnd = trailing ? gridLines : max(0, gridLines - band)
            let contentHeight = contentEnd - contentStart
            guard contentHeight >= blockHeight else { return .none }

            let searchStart: Int
            let searchEnd: Int // block top 的上界（含）
            switch mode {
            case .narrow:
                let bandHeight = max(blockHeight, Int(Double(contentHeight) * 0.4))
                if trailing {
                    searchStart = contentStart
                    searchEnd = min(contentEnd - blockHeight, contentStart + bandHeight - blockHeight)
                } else {
                    searchStart = max(contentStart, contentEnd - bandHeight)
                    searchEnd = contentEnd - blockHeight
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

            // 热循环（每帧 32 块 × 几百个位置 × 512 像素 ZNCC）：先拿数组基址去掉逐元素边界检查
            let fieldBase = frameField.withUnsafeBufferPointer { $0.baseAddress! }
            let integralBase = frameIntegral.withUnsafeBufferPointer { $0.baseAddress! }
            let integralSqBase = frameIntegralSq.withUnsafeBufferPointer { $0.baseAddress! }
            let integralStride = gridCols + 1
            let blockPixelCount = Double(blockHeight * blockWidth)
            // 只有 ≥ 这个分数的峰才可能参与「第二峰」判断（bestScore 至少 znccThreshold）
            let peakKeepThreshold = znccThreshold - bimodalMargin

            let focusHint: Int? = (mode == .narrow ? focusNewLines : nil)

            for block in blocks {
                // 有提示时把这块的搜索窗口缩到「块顶 - 估计位移」附近；缩完为空就跳过这块
                var blockSearchStart = searchStart
                var blockSearchEnd = searchEnd
                if let hint = focusHint {
                    let center = block.line - hint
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

                let shiftPx: Int
                if trailing {
                    // seamY = nextTop + (frameLines - baseTop) → newLines = frameLines - seamY
                    let seam = BlockRegistration.seamY(nextBlockStart: bestLine, deltaBottom: block.deltaBottom)
                    guard seam < frameLines else { continue }
                    shiftPx = frameLines - seam
                } else {
                    // 向上/向左：newLines = nextTop - baseTop
                    shiftPx = BlockRegistration.seamYLeading(nextBlockStart: bestLine, deltaTop: block.deltaTop)
                    guard shiftPx > 0, shiftPx < frameLines else { continue }
                }
                guard shiftPx > 0 else { continue }
                let crossCells = bestCross - block.cross
                votes.append(Vote(shiftPx: shiftPx, crossCells: crossCells, score: bestScore))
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

        private func windowStats(line: Int, cross: Int, height: Int, width: Int) -> (mean: Double, variance: Double)? {
            guard line >= 0, cross >= 0, line + height <= gridLines, cross + width <= gridCols else { return nil }
            let stride = gridCols + 1
            let a = line * stride + cross
            let b = line * stride + cross + width
            let c = (line + height) * stride + cross
            let d = (line + height) * stride + cross + width
            let count = Double(height * width)
            let sum = frameIntegral[d] - frameIntegral[b] - frameIntegral[c] + frameIntegral[a]
            let sumSq = frameIntegralSq[d] - frameIntegralSq[b] - frameIntegralSq[c] + frameIntegralSq[a]
            let mean = sum / count
            let variance = max(0, sumSq / count - mean * mean)
            guard variance > 1e-4 else { return nil }
            return (mean, variance * count)
        }

        private static func makeIntegrals(_ field: [Float], rows: Int, cols: Int) -> ([Double], [Double]) {
            var integral: [Double] = []
            var integralSq: [Double] = []
            fillIntegrals(field, rows: rows, cols: cols, integral: &integral, integralSq: &integralSq)
            return (integral, integralSq)
        }

        /// 写积分图到可复用数组（第 0 行/第 0 列必须保持 0：首次分配时已是 0，之后只覆写内部，不再清）
        private static func fillIntegrals(_ field: [Float], rows: Int, cols: Int,
                                          integral: inout [Double], integralSq: inout [Double]) {
            let stride = cols + 1
            let count = (rows + 1) * stride
            if integral.count != count || integralSq.count != count {
                integral = [Double](repeating: 0, count: count)
                integralSq = [Double](repeating: 0, count: count)
            }
            field.withUnsafeBufferPointer { f in
                integral.withUnsafeMutableBufferPointer { ip in
                    integralSq.withUnsafeMutableBufferPointer { sp in
                        let fb = f.baseAddress!
                        let ib = ip.baseAddress!
                        let sb = sp.baseAddress!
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
        private static func fillTextureIntegrals(_ field: [Float], rows: Int, cols: Int,
                                                 hInt: inout [Double], vInt: inout [Double]) {
            let stride = cols + 1
            let count = (rows + 1) * stride
            if hInt.count != count || vInt.count != count {
                hInt = [Double](repeating: 0, count: count)
                vInt = [Double](repeating: 0, count: count)
            }
            field.withUnsafeBufferPointer { f in
                hInt.withUnsafeMutableBufferPointer { hp in
                    vInt.withUnsafeMutableBufferPointer { vp in
                        let fb = f.baseAddress!
                        let hb = hp.baseAddress!
                        let vb = vp.baseAddress!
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
        private static func textureFromIntegrals(h: [Double], v: [Double], cols: Int,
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
                                          gridLines: Int, gridCols: Int,
                                          horizontal: Bool) -> [Float] {
            var out: [Float] = []
            fillDownsampleGray(into: &out, width: width, pixels: p, lineStart: lineStart, lines: lines,
                               lineLength: lineLength, ds: ds, gridLines: gridLines, gridCols: gridCols,
                               horizontal: horizontal)
            return out
        }

        /// 同 `downsampleGray`，但写进可复用的数组（容量/尺寸一致时原地覆写，0 分配）
        private static func fillDownsampleGray(into out: inout [Float], width: Int, pixels p: UnsafePointer<UInt8>,
                                              lineStart: Int, lines: Int,
                                              lineLength: Int, ds: Int,
                                              gridLines: Int, gridCols: Int,
                                              horizontal: Bool) {
            let count = gridLines * gridCols
            if out.count != count { out = [Float](repeating: 0, count: count) }
            out.withUnsafeMutableBufferPointer { dst in
                let outBase = dst.baseAddress!
                let rowBytes = width * 4
                if !horizontal {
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
                } else {
                    for gy in 0..<gridLines {
                        guard gy < lines else { break }
                        let x = lineStart + gy
                        for gx in 0..<gridCols {
                            let col0 = gx * ds
                            let col1 = min(lineLength, col0 + ds)
                            guard col1 > col0 else { continue }
                            var sum = 0
                            var col = col0
                            while col < col1 {
                                let index = (col * width + x) * 4
                                sum += Int(p[index]) * 299 + Int(p[index + 1]) * 587
                                    + Int(p[index + 2]) * 114
                                col += 1
                            }
                            outBase[gy * gridCols + gx] = Float(sum) / Float((col1 - col0) * 1000)
                        }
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
