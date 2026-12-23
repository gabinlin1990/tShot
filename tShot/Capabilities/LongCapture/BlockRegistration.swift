import Foundation

/// 长截图块级配准内核（纯逻辑，可单测）。
///
/// 思路：从画布与下一帧的重叠带里生成纹理块 → 在下一帧里做 ZNCC 匹配 → 按接缝位置投票。
/// 预检只在下一帧顶部（滚动方向前缘）的窄带里搜；票数不足 / 离散 / 双峰时，再用整帧兜底搜索。
/// 灰度降采样只负责快速定位，真正落地前由 `ScrollStitch` 在全分辨率做逐行色差 + 坏行占比复核，
/// 避免降采样 1 像素误差把接缝拼重或吞行。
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
        let frame: PixelBuffer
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

        private enum CanvasSource {
            case buffer(PixelBuffer)
            case view(CanvasView)
        }

        /// 内存 `PixelBuffer` 画布入口（单测 / 旧路径）
        init?(frame: PixelBuffer, canvas: PixelBuffer, direction: ScrollDirection, config: StitchConfig) {
            self.init(frame: frame, source: .buffer(canvas), direction: direction, config: config)
        }

        /// 画布只读视图入口（长截图：`CanvasBuffer.view`，不复制整幅画布）
        init?(frame: PixelBuffer, canvas: CanvasView, direction: ScrollDirection, config: StitchConfig) {
            self.init(frame: frame, source: .view(canvas), direction: direction, config: config)
        }

        private init?(frame: PixelBuffer, source: CanvasSource,
                      direction: ScrollDirection, config: StitchConfig) {
            let horizontal = direction.isHorizontal
            let frameLines = horizontal ? frame.width : frame.height
            let canvasWidth: Int
            let canvasHeight: Int
            switch source {
            case .buffer(let buffer):
                canvasWidth = buffer.width
                canvasHeight = buffer.height
            case .view(let view):
                canvasWidth = view.width
                canvasHeight = view.height
            }
            let canvasLines = horizontal ? canvasWidth : canvasHeight
            let frameLineLength = horizontal ? frame.height : frame.width
            let canvasLineLength = horizontal ? canvasHeight : canvasWidth
            guard frameLines > 0, canvasLines > 0, frameLineLength > 0,
                  frameLineLength == canvasLineLength, frameLines <= canvasLines else { return nil }
            self.frame = frame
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

            // 像素指针只在 withUnsafeBufferPointer 闭包内使用（不逃逸，避免借用悬空）
            let baseField: [Float]
            switch source {
            case .buffer(let buffer):
                baseField = buffer.pixels.withUnsafeBufferPointer { p in
                    Self.downsampleGray(width: canvasWidth,
                                        pixels: p.baseAddress ?? CanvasView.emptyPointer,
                                        lineStart: baseBandStart, lines: frameLines,
                                        lineLength: frameLineLength, ds: ds,
                                        gridLines: gridLines, gridCols: gridCols,
                                        horizontal: horizontal)
                }
            case .view(let view):
                baseField = Self.downsampleGray(width: canvasWidth, pixels: view.base,
                                                lineStart: baseBandStart, lines: frameLines,
                                                lineLength: frameLineLength, ds: ds,
                                                gridLines: gridLines, gridCols: gridCols,
                                                horizontal: horizontal)
            }
            let frameField = frame.pixels.withUnsafeBufferPointer { p in
                Self.downsampleGray(
                    width: frame.width, pixels: p.baseAddress ?? CanvasView.emptyPointer,
                    lineStart: 0,
                    lines: frameLines,
                    lineLength: frameLineLength,
                    ds: ds,
                    gridLines: gridLines,
                    gridCols: gridCols,
                    horizontal: horizontal
                )
            }
            self.baseField = baseField
            self.frameField = frameField

            let (integral, integralSq) = Self.makeIntegrals(frameField, rows: gridLines, cols: gridCols)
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

            var raw: [CandidateBlock] = []
            for bl in linePositions {
                for bx in crossPositions {
                    guard geometryValid(line: bl, cross: bx, height: blockHeight, width: blockWidth,
                                        contentStart: contentStart, contentEnd: contentEnd, cols: gridCols) else {
                        continue
                    }
                    let texture = BlockRegistration.textureScore(field: baseField, rows: gridLines, cols: gridCols,
                                                    line: bl, cross: bx, height: blockHeight, width: blockWidth)
                    guard texture >= 1.0 else { continue }
                    var values = [Float]()
                    values.reserveCapacity(blockHeight * blockWidth)
                    var sum = 0.0
                    for y in 0..<blockHeight {
                        let rowBase = (bl + y) * gridCols + bx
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
                    let baseBlockTopPx = bl
                    let deltaBottom = trailing ? max(0, frameLines - baseBlockTopPx) : 0
                    let deltaTop = trailing ? 0 : baseBlockTopPx
                    raw.append(CandidateBlock(line: bl, cross: bx, height: blockHeight, width: blockWidth,
                                              deltaBottom: deltaBottom, deltaTop: deltaTop,
                                              texture: texture,
                                              values: values, mean: mean, variance: variance))
                }
            }
            guard !raw.isEmpty else { return nil }

            // 控制候选块数量（最多 32 个），按滚动方向切成 8 个带，每带保留纹理最强的若干块，
            // 保证大位移（真正重叠只剩画布尾部很窄一段）时也有块落在重叠区里。
            let zoneCount = 8
            let zoneSpan = max(1, contentLines / zoneCount)
            let maxPerZone = 4
            let sorted = raw.sorted { lhs, rhs in
                if lhs.texture != rhs.texture { return lhs.texture > rhs.texture }
                if lhs.line != rhs.line { return lhs.line < rhs.line }
                return lhs.cross < rhs.cross
            }
            var chosen: [CandidateBlock] = []
            var zoneUsed = [Int](repeating: 0, count: zoneCount)
            for block in sorted {
                let zone = min(zoneCount - 1, max(0, (block.line - contentStart) / zoneSpan))
                guard zoneUsed[zone] < maxPerZone else { continue }
                zoneUsed[zone] += 1
                chosen.append(block)
                if chosen.count >= 32 { break }
            }
            self.blocks = chosen
        }

        // MARK: 匹配 / 投票

        func search(mode: SearchMode) -> SearchResult {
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

            for block in blocks {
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
                peaks.reserveCapacity((searchEnd - searchStart + 1) * (2 * maxCrossCells + 1))

                for ny in searchStart...searchEnd {
                    for dxCell in -maxCrossCells...maxCrossCells {
                        let nx = block.cross + dxCell
                        guard nx >= 0, nx + blockWidth <= gridCols else { continue }
                        guard let window = windowStats(line: ny, cross: nx, height: blockHeight, width: blockWidth) else {
                            continue
                        }
                        let dxPx = abs(dxCell) * ds
                        guard dxPx <= maxCrossPx else { continue }
                        guard let score = BlockRegistration.zncc(block: block.values, blockMean: block.mean,
                                                    blockVar: block.variance,
                                                    field: frameField, cols: gridCols,
                                                    line: ny, cross: nx,
                                                    height: blockHeight, width: blockWidth,
                                                    windowMean: window.mean, windowVar: window.variance) else {
                            continue
                        }
                        peaks.append(Peak(line: ny, cross: nx, score: score))
                        if score > bestScore {
                            bestScore = score
                            bestLine = ny
                            bestCross = nx
                            bestDxPx = dxPx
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
            let stride = cols + 1
            var integral = [Double](repeating: 0, count: (rows + 1) * stride)
            var integralSq = [Double](repeating: 0, count: (rows + 1) * stride)
            for y in 0..<rows {
                var rowSum = 0.0
                var rowSumSq = 0.0
                let srcBase = y * cols
                let dstBase = (y + 1) * stride
                let prevBase = y * stride
                for x in 0..<cols {
                    let v = Double(field[srcBase + x])
                    rowSum += v
                    rowSumSq += v * v
                    integral[dstBase + x + 1] = integral[prevBase + x + 1] + rowSum
                    integralSq[dstBase + x + 1] = integralSq[prevBase + x + 1] + rowSumSq
                }
            }
            return (integral, integralSq)
        }

        /// 把画布的一段（或整帧）按「线 × 横向」方向转成降采样灰度（`pixels` 直接给像素基址，零拷贝）。
        private static func downsampleGray(width: Int, pixels p: UnsafePointer<UInt8>,
                                          lineStart: Int, lines: Int,
                                          lineLength: Int, ds: Int,
                                          gridLines: Int, gridCols: Int,
                                          horizontal: Bool) -> [Float] {
            var out = [Float](repeating: 0, count: gridLines * gridCols)
            for gy in 0..<gridLines {
                guard gy < lines else { break }
                let line = gy   // 线方向保持 1:1 全分辨率，不做平均
                for gx in 0..<gridCols {
                    let col0 = gx * ds
                    let col1 = min(lineLength, col0 + ds)
                    guard col1 > col0 else { continue }
                    var sum = 0
                    for col in col0..<col1 {
                        let x: Int
                        let y: Int
                        if horizontal {
                            x = lineStart + line
                            y = col
                        } else {
                            x = col
                            y = lineStart + line
                        }
                        let index = (y * width + x) * 4
                        sum += Int(p[index]) * 299 + Int(p[index + 1]) * 587
                            + Int(p[index + 2]) * 114
                    }
                    out[gy * gridCols + gx] = Float(sum) / Float((col1 - col0) * 1000)
                }
            }
            return out
        }
    }
}
