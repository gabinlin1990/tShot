import Foundation

/// 长图拼接核心算法（纯函数，不依赖任何系统框架，可单测）。
///
/// 背景：模拟滚动时「发出去的滚动量」不等于「App 实际滚了多少」（夹到底、取整、平滑动画…），
/// 所以位移只能从画面里量：
/// 1. 每步只滚不到一屏，保证相邻两帧有重叠；
/// 2. 拿新帧重叠侧的一段「行带」（probe）去已有画布的重叠侧滑窗找最佳对齐位置；
/// 3. 找准后算出重叠行数 k，`帧长 - k` 就是这一帧的真实位移；
/// 4. 把新帧里不重叠的那部分拼进画布。
///
/// 坐标约定：垂直滚动时「线」= 行，水平滚动时「线」= 列；第 0 行/列是图像顶部/最左侧。
enum ScrollStitch {

    // MARK: - 对外接口

    /// 只做配准（帧 / 画布都是只读视图：长截图 mmap 帧缓冲 + CanvasBuffer 画布，零拷贝）
    /// - `direction`: 只支持 `.down`（新内容从底部进）/ `.up`（新内容从顶部进）
    /// - `hintNewLines`: 带符号帧间位移提示（`FrameChangeProbe`：正 = 向下滚，负 = 向上滚）；
    ///   只在与 `direction` 一致时走提示快路径，猜错 / 没命中照旧退回完整搜索
    static func align(frame: CanvasView, canvas: CanvasView,
                      direction: ScrollDirection, config: StitchConfig = .default,
                      scratch: RegistrationScratch? = nil, hintNewLines: Int? = nil)
        -> Result<StitchAlignment, StitchFailure> {
        guard direction == .down || direction == .up else { return .failure(.sizeMismatch) }
        // 底部固定条带（底部工具栏）不属于滚动内容：有效帧高 = 帧高 - 底部条带，之后全部按有效帧高配准。
        let trailingBand = max(0, config.trailingFixedBandLines)
        guard trailingBand < frame.height else { return .failure(.sizeMismatch) }
        let frameLines = frame.height - trailingBand
        let canvasLines = canvas.height
        let frameLineLength = frame.width
        let canvasLineLength = canvas.width

        guard frameLines > 0, canvasLines > 0, frameLineLength > 0,
              frameLineLength == canvasLineLength,
              frameLines <= canvasLines else {
            return .failure(.sizeMismatch)
        }

        // 向下滚：新内容从底部进，与画布尾部对齐；
        // 向上滚：新内容从顶部进，与画布头部对齐（吸顶栏留在最顶，新内容插在其下方）
        let trailing = direction == .down

        // 顶部固定元素条带（吸顶栏）高度：比对的每一处都要跳过它；底部条带已从有效帧高里扣掉
        let band = max(0, config.fixedBandLines)

        // 0. 画面完全没动：整帧和「上一帧区域」（画布重叠侧）一致（固定条带那几行不比）。
        //    允许最多 1 行差异（光标闪烁之类的微小变化），避免停着阅读时被误判成失败。
        let sameFrameStart = band
        let sameCanvasStart = trailing ? canvasLines - frameLines + band : band
        let sameLineCount = frameLines - band
        if sameLineCount > 0 {
            let sameCost = regionCost(frame: frame, frameStart: sameFrameStart,
                                      canvas: canvas, canvasStart: sameCanvasStart,
                                      lineCount: sameLineCount, config: config,
                                      badLineLimit: 1)
            if sameCost.badLines <= 1, sameCost.mean <= config.maxMeanDiff {
                return .success(StitchAlignment(newLines: 0, cost: sameCost.mean))
            }
        }

        // 1. 候选重叠行数范围
        let maxK = min(frameLines - 1, canvasLines)
        let minK = max(1, config.minOverlap)
        guard maxK >= minK else { return .failure(.insufficientOverlap) }

        guard let context = BlockRegistration.Context(frame: frame, canvas: canvas,
                                                      direction: direction, config: config,
                                                      scratch: scratch) else {
            return .failure(.lowConfidence(bestCost: .infinity))
        }

        // 与方向一致的带符号提示 → 正向位移行数（向下滚提示为正，向上滚提示为负取反）
        let directionHint: Int? = {
            guard let hintNewLines else { return nil }
            if direction == .down, hintNewLines > 0 { return hintNewLines }
            if direction == .up, hintNewLines < 0 { return -hintNewLines }
            return nil
        }()

        // 2a. 有「快速位移估计」提示（帧间指纹）时：先在提示附近（半径随提示大小自适应）做同样的块级预检。
        //     命中且过了全分辨率复核就直接用；没命中退回下面完整窄带 → 全图兜底
        //     （结论与不开提示完全一致，只是快路径的搜索范围小 3~8 倍）
        if let hint = directionHint,
           case .matched(let approx, let radius, let crossShift) =
               context.search(mode: .narrow, focusNewLines: hint,
                              focusRadius: BlockRegistration.focusRadius(forHint: hint,
                                                                         frameLines: frameLines)),
           let alignment = refineAndValidate(frame: frame, canvas: canvas,
                                             config: config, direction: direction,
                                             approxNewLines: approx,
                                             radius: radius, crossShift: crossShift,
                                             band: band,
                                             frameLines: frameLines, canvasLines: canvasLines,
                                             maxK: maxK, minK: minK) {
            return .success(alignment)
        }

        // 2. 前缘窄带 ZNCC 预检 + 投票；可信则全分辨率精修 + 逐行色差复核
        if case .matched(let approx, let radius, let crossShift) = context.search(mode: .narrow),
           let alignment = refineAndValidate(frame: frame, canvas: canvas,
                                             config: config, direction: direction,
                                             approxNewLines: approx,
                                             radius: radius, crossShift: crossShift,
                                             band: band,
                                             frameLines: frameLines, canvasLines: canvasLines,
                                             maxK: maxK, minK: minK) {
            return .success(alignment)
        }

        // 3. 预检存疑 / 失败：取消方向前缘限制，整帧多模板兜底匹配，再做同一套全分辨率复核
        switch context.search(mode: .full) {
        case .matched(let approx, let radius, let crossShift):
            if let alignment = refineAndValidate(frame: frame, canvas: canvas,
                                                 config: config, direction: direction,
                                                 approxNewLines: approx,
                                                 radius: radius, crossShift: crossShift,
                                                 band: band,
                                                 frameLines: frameLines, canvasLines: canvasLines,
                                                 maxK: maxK, minK: minK) {
                return .success(alignment)
            }
            return .failure(.lowConfidence(bestCost: .infinity))
        case .ambiguous:
            return .failure(.ambiguous)
        case .none:
            return .failure(.lowConfidence(bestCost: .infinity))
        }
    }

    /// 全分辨率精修：在块级粗定位 ±radius 内找真正让「逐行色差 + 坏行占比」达标的位移。
    /// 降采样只用来定位，真正落地前必须过这道关（防止 1 像素量化误差拼重 / 吞行）。
    private static func refineAndValidate(frame: CanvasView, canvas: CanvasView,
                                          config: StitchConfig, direction: ScrollDirection,
                                          approxNewLines: Int, radius: Int, crossShift: Int,
                                          band: Int,
                                          frameLines: Int, canvasLines: Int,
                                          maxK: Int, minK: Int) -> StitchAlignment? {
        let lower = max(1, approxNewLines - radius)
        let upper = min(frameLines - 1, approxNewLines + radius,
                        frameLines - max(minK, band + 1))
        guard lower <= upper else { return nil }

        var ranked: [(newLines: Int, sampledMean: Double)] = []
        ranked.reserveCapacity(upper - lower + 1)
        for newLines in lower...upper {
            let k = frameLines - newLines
            guard k >= minK, k <= maxK, k > band else { continue }
            let contentCount = k - band
            guard contentCount > 0 else { continue }
            let (frameStart, canvasStart) = overlapStart(direction: direction,
                                                         band: band, newLines: newLines,
                                                         contentCount: contentCount,
                                                         frameLines: frameLines,
                                                         canvasLines: canvasLines, k: k)
            let mean = sampledMeanDiff(frame: frame, canvas: canvas,
                                       frameStart: frameStart, canvasStart: canvasStart,
                                       lineCount: contentCount,
                                       config: config, crossShift: crossShift)
            ranked.append((newLines, mean))
        }
        guard !ranked.isEmpty else { return nil }
        ranked.sort { lhs, rhs in
            if lhs.sampledMean != rhs.sampledMean { return lhs.sampledMean < rhs.sampledMean }
            return lhs.newLines < rhs.newLines
        }

        var best: StitchAlignment?
        for candidate in ranked.prefix(5) {
            let k = frameLines - candidate.newLines
            let contentCount = k - band
            guard contentCount > 0 else { continue }
            let (frameStart, canvasStart) = overlapStart(direction: direction,
                                                         band: band, newLines: candidate.newLines,
                                                         contentCount: contentCount,
                                                         frameLines: frameLines,
                                                         canvasLines: canvasLines, k: k)
            let allowedBad = max(1, Int(Double(contentCount) * config.badLineRatioLimit))
            // 坏行数超过容忍上限就直接早停（错候选通常前几十行就超限，整段扫描省掉）
            let detail = regionCost(frame: frame, frameStart: frameStart,
                                    canvas: canvas, canvasStart: canvasStart,
                                    lineCount: contentCount, config: config,
                                    crossShift: crossShift, badLineLimit: allowedBad)
            guard detail.badLines <= allowedBad, detail.mean <= config.maxMeanDiff else { continue }
            let alignment = StitchAlignment(newLines: candidate.newLines, cost: detail.mean,
                                            crossShift: crossShift)
            if best == nil || detail.mean < (best?.cost ?? .infinity) {
                best = alignment
            }
            if detail.mean <= 0.01 { break }   // 已经逐像素完全对齐，不用再试其它候选
        }
        return best
    }

    /// 重叠区起点的两套坐标：
    /// - 向下滚：帧从顶部跳过吸顶栏，画布对齐到尾部（画布尾 `frameLines` 行 = 上一帧视口，同样跳过吸顶栏）
    /// - 向上滚：帧跳过顶部吸顶栏与本次新内容（`band + newLines`），画布对齐到吸顶栏之后的内容头部
    private static func overlapStart(direction: ScrollDirection, band: Int, newLines: Int,
                                     contentCount: Int, frameLines: Int,
                                     canvasLines: Int, k: Int) -> (frameStart: Int, canvasStart: Int) {
        if direction == .down {
            return (band, canvasLines - k + band)
        }
        return (frameLines - contentCount, band)
    }

    /// 帧的一段内容与画布指定位置是否逐行对得上（「已拼过的内容」判定用；与配准同一套全分辨率复核门槛）
    static func regionsMatch(frame: CanvasView, frameStart: Int,
                             canvas: CanvasView, canvasStart: Int,
                             lineCount: Int, config: StitchConfig) -> Bool {
        guard lineCount > 0, frame.width == canvas.width, frame.width > 0,
              frameStart >= 0, canvasStart >= 0,
              frameStart + lineCount <= frame.height,
              canvasStart + lineCount <= canvas.height else { return false }
        let allowedBad = max(1, Int(Double(lineCount) * config.badLineRatioLimit))
        let detail = regionCost(frame: frame, frameStart: frameStart,
                                canvas: canvas, canvasStart: canvasStart,
                                lineCount: lineCount, config: config,
                                badLineLimit: allowedBad)
        return detail.badLines <= allowedBad && detail.mean <= config.maxMeanDiff
    }

    /// 精修排序用的快速抽查：最多均匀抽 64 条线算平均色差（全分辨率、不降采样；只用于排序，最终由 regionCost 全量复核）
    private static func sampledMeanDiff(frame: CanvasView, canvas: CanvasView,
                                        frameStart: Int, canvasStart: Int,
                                        lineCount: Int,
                                        config: StitchConfig, crossShift: Int = 0) -> Double {
        guard lineCount > 0 else { return 0 }
        let step = max(1, config.sampleStep)
        let lineLength = frame.width
        let framePosStride = 4
        let frameLineStride = frame.width * 4
        let canvasPosStride = 4
        let canvasLineStride = canvas.width * 4
        let posStart = crossShift < 0 ? -crossShift : 0
        let posEnd = crossShift > 0 ? lineLength - crossShift : lineLength
        guard posEnd > posStart else { return .infinity }
        let lineStep = max(1, lineCount / 64)
        var total = 0
        var samples = 0
        frame.pixels.withUnsafeBufferPointer { fp in
            canvas.pixels.withUnsafeBufferPointer { cp in
                var i = 0
                while i < lineCount {
                    var fIndex = (frameStart + i) * frameLineStride + (posStart + crossShift) * framePosStride
                    var cIndex = (canvasStart + i) * canvasLineStride + posStart * canvasPosStride
                    var pos = posStart
                    while pos < posEnd {
                        total += abs(Int(fp[fIndex]) - Int(cp[cIndex]))
                        total += abs(Int(fp[fIndex + 1]) - Int(cp[cIndex + 1]))
                        total += abs(Int(fp[fIndex + 2]) - Int(cp[cIndex + 2]))
                        samples += 3
                        pos += step
                        fIndex += step * framePosStride
                        cIndex += step * canvasPosStride
                    }
                    i += lineStep
                }
            }
        }
        return samples == 0 ? .infinity : Double(total) / Double(samples)
    }

    // MARK: - 像素比对

    /// 一段重叠区比对的结果
    private struct RegionCost {
        /// 整块逐通道平均绝对差（0-255）
        var mean: Double = 0
        /// 逐条「线」的平均绝对差里最差的那条
        var worstLine: Double = 0
        /// 平均绝对差超过 lineTolerance 的「线」条数（没对上的行/列）
        var badLines: Int = 0
    }

    /// 细算：返回整块平均差 + 逐条线的最差差 + 没对上的线条数。
    /// 「只看整块平均差」的坑：页面大片空白时，错位的文字行会被空白稀释掉（平均差照样很低），
    /// 于是拼歪了也不知道。这里逐条线算，错位时那一块文字行会明显超标。
    /// - Parameter badLineLimit: 坏行数超过它立即停止扫描（提前返回的 mean 不含剩余行，调用方先看 badLines 即可）
    private static func regionCost(frame: CanvasView, frameStart: Int,
                                   canvas: CanvasView, canvasStart: Int,
                                   lineCount: Int, config: StitchConfig,
                                   crossShift: Int = 0,
                                   badLineLimit: Int = Int.max) -> RegionCost {
        guard lineCount > 0 else { return RegionCost() }
        let step = max(1, config.sampleStep)
        let lineLength = frame.width

        // 内存布局（只支持垂直滚动）：“线”是行（换行 +width*4，沿行 +4）
        let framePosStride = 4
        let frameLineStride = frame.width * 4
        let canvasPosStride = 4
        let canvasLineStride = canvas.width * 4
        // 横向小偏移：只比两块都覆盖到的列（/行）
        let posStart = crossShift < 0 ? -crossShift : 0
        let posEnd = crossShift > 0 ? lineLength - crossShift : lineLength
        guard posEnd > posStart else { return RegionCost() }

        var total = 0
        var samples = 0
        var result = RegionCost()
        frame.pixels.withUnsafeBufferPointer { fp in
            canvas.pixels.withUnsafeBufferPointer { cp in
                for i in 0..<lineCount {
                    var lineTotal = 0
                    var lineSamples = 0
                    var fIndex = (frameStart + i) * frameLineStride + (posStart + crossShift) * framePosStride
                    var cIndex = (canvasStart + i) * canvasLineStride + posStart * canvasPosStride
                    var pos = posStart
                    while pos < posEnd {
                        lineTotal += abs(Int(fp[fIndex]) - Int(cp[cIndex]))
                        lineTotal += abs(Int(fp[fIndex + 1]) - Int(cp[cIndex + 1]))
                        lineTotal += abs(Int(fp[fIndex + 2]) - Int(cp[cIndex + 2]))
                        lineSamples += 3
                        pos += step
                        fIndex += step * framePosStride
                        cIndex += step * canvasPosStride
                    }
                    total += lineTotal
                    samples += lineSamples
                    let lineMean = lineSamples > 0 ? Double(lineTotal) / Double(lineSamples) : 0
                    if lineMean > result.worstLine { result.worstLine = lineMean }
                    if lineMean > config.lineTolerance {
                        result.badLines += 1
                        if result.badLines > badLineLimit { break }
                    }
                }
            }
        }
        result.mean = samples == 0 ? 0 : Double(total) / Double(samples)
        return result
    }
}
