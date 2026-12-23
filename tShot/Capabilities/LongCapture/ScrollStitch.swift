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

    /// 只做配准，不改画布。返回这一帧相对画布的真实位移（newLines = 0 表示没动）。
    static func align(frame: PixelBuffer, canvas: PixelBuffer,
                      direction: ScrollDirection, config: StitchConfig = .default)
        -> Result<StitchAlignment, StitchFailure> {
        let horizontal = direction.isHorizontal
        let frameLines = horizontal ? frame.width : frame.height
        let canvasLines = horizontal ? canvas.width : canvas.height
        let frameLineLength = horizontal ? frame.height : frame.width
        let canvasLineLength = horizontal ? canvas.height : canvas.width

        guard frameLines > 0, canvasLines > 0, frameLineLength > 0,
              frameLineLength == canvasLineLength,
              frameLines <= canvasLines else {
            return .failure(.sizeMismatch)
        }

        // 新内容从哪一侧进来：down / right = 尾侧（画布尾端是上一帧），up / left = 首侧
        let trailing = (direction == .down || direction == .right)

        // 固定元素条带（检测出来的吸顶栏 / 底部工具栏）高度：比对的每一处都要跳过它 ——
        // 它每帧都一样，跟画布上的滚动内容对不上，算进去只会把真实匹配也判失败
        let band = max(0, config.fixedBandLines)

        // 0. 画面完全没动：整帧和「上一帧区域」（画布重叠侧）一致（固定条带那几行不比）
        //    判定用「最差一行 / 没对上的行数」而不是整块平均差 —— 页面大片空白时平均差会被稀释，
        //    内容明明滚了却判成「没动」（这一帧就被丢掉，后面也就拼不上了）
        let edgeStart = trailing ? canvasLines - frameLines : 0
        let sameFrameStart = trailing ? band : 0
        let sameCanvasStart = edgeStart + (trailing ? band : 0)
        let sameLineCount = frameLines - band
        if sameLineCount > 0 {
            let sameCost = regionCost(frame: frame, frameStart: sameFrameStart,
                                      canvas: canvas, canvasStart: sameCanvasStart,
                                      lineCount: sameLineCount, horizontal: horizontal, config: config)
            if sameCost.badLines == 0, sameCost.mean <= config.maxMeanDiff {
                return .success(StitchAlignment(newLines: 0, cost: sameCost.mean))
            }
        }

        // 1. 候选重叠行数 k：帧尾/帧首 k 条线 vs 画布首/尾 k 条线
        //    k 最大是帧长-1（帧长 = 没动，上面已排除），最小是 minOverlap
        let maxK = min(frameLines - 1, canvasLines)
        let minK = max(1, config.minOverlap)
        guard maxK >= minK else { return .failure(.insufficientOverlap) }

        var best: StitchAlignment?
        var bestCost = Double.infinity
        var bestProbeCost = Double.infinity

        // 位移不能大到把固定条带又拼进长图：k <= band 时重叠区整个落在固定条带里，
        // 量不出真实位移（探针没内容可比），而且拼进去就是重影
        let probeBudget = max(config.probeLines, 1)

        for k in stride(from: maxK, through: minK, by: -1) {
            // k 是递减的：一旦重叠区全落到固定条带里，后面更小的 k 也一样，直接停
            guard k > band else { break }

            // 重叠区起点：尾侧从画布尾部倒推 k 行；首侧从帧尾倒推 k 行
            let frameStart: Int
            let canvasStart: Int
            if trailing {
                frameStart = 0
                canvasStart = canvasLines - k
            } else {
                frameStart = frameLines - k
                canvasStart = 0
            }

            // 粗筛：只比重叠区里的一小段（probeLines 条线）。
            // 探针取「紧挨新内容」的那一段重叠：尾侧（down / right）取重叠区的最后几条线，
            // 首侧（up / left）取最前几条线。因为固定元素永远在新帧的另一头（顶栏在帧首、
            // 底栏在帧尾），拿它去画布上找位置只会全盘失配 —— 这正是「有吸顶栏就拼不上」的原因。
            let probeFrameStart: Int
            let probeCanvasStart: Int
            let probeCount: Int
            if trailing {
                probeFrameStart = max(k - probeBudget, band)          // 帧首的 band 条线是固定元素，跳过
                probeCount = min(probeBudget, k - probeFrameStart)
                probeCanvasStart = canvasStart + (probeFrameStart - frameStart)
            } else {
                probeFrameStart = frameStart
                probeCount = min(probeBudget, k - band)               // 帧尾的 band 条线同理
                probeCanvasStart = canvasStart
            }
            guard probeCount >= 1 else { continue }
            let probeCost = meanDiff(frame: frame, frameStart: probeFrameStart,
                                     canvas: canvas, canvasStart: probeCanvasStart,
                                     lineCount: probeCount, horizontal: horizontal, config: config)
            bestProbeCost = min(bestProbeCost, probeCost)
            guard probeCost <= config.maxMeanDiff else { continue }

            // 精算：整个重叠区比一遍（固定条带那 band 行不算：它们本来就和画布对不上，
            // 算进去会把大位移的正确匹配也判失败 —— 这正是「滚快一点、露出更多内容就拼不上」的原因）。
            // 判定不能只看整块平均差：大片空白会把平均差稀释，错位的候选也能混过去（拼歪）
            let detail = regionCost(frame: frame, frameStart: frameStart + (trailing ? band : 0),
                                    canvas: canvas, canvasStart: canvasStart + (trailing ? band : 0),
                                    lineCount: k - band, horizontal: horizontal, config: config)
            let allowedBad = max(1, Int(Double(max(k - band, 1)) * config.badLineRatioLimit))
            guard detail.badLines <= allowedBad, detail.mean <= config.maxMeanDiff else { continue }
            // 多个候选都达标时取色差最小的；完全并列时保留先遇到的（k 更大 = 位移更小）
            if detail.mean < bestCost {
                bestCost = detail.mean
                best = StitchAlignment(newLines: frameLines - k, cost: detail.mean)
            }
        }

        if let best { return .success(best) }
        return .failure(.lowConfidence(bestCost: bestProbeCost.isFinite ? bestProbeCost : bestCost))
    }

    /// 把新帧拼进画布：配准 → 把不重叠部分拼到对应侧 → 返回新画布。
    /// 失败 / 没动 / 超上限时，原画布原样返回。
    static func append(frame: PixelBuffer, to canvas: PixelBuffer,
                       direction: ScrollDirection, config: StitchConfig = .default)
        -> (outcome: StitchOutcome, canvas: PixelBuffer) {
        switch align(frame: frame, canvas: canvas, direction: direction, config: config) {
        case .failure(let failure):
            return (.failed(failure), canvas)

        case .success(let alignment):
            guard alignment.newLines > 0 else {
                return (.unchanged, canvas)
            }
            let currentLength = direction.isHorizontal ? canvas.width : canvas.height
            guard currentLength + alignment.newLines <= config.maxLength else {
                return (.limitReached, canvas)
            }
            let mergedCanvas = merged(frame: frame, canvas: canvas,
                                      direction: direction, newLines: alignment.newLines)
            return (.appended(newLines: alignment.newLines), mergedCanvas)
        }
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
    private static func regionCost(frame: PixelBuffer, frameStart: Int,
                                   canvas: PixelBuffer, canvasStart: Int,
                                   lineCount: Int, horizontal: Bool, config: StitchConfig) -> RegionCost {
        guard lineCount > 0 else { return RegionCost() }
        let step = max(1, config.sampleStep)
        let lineLength = horizontal ? frame.height : frame.width

        // 内存布局：垂直时“线”是行（换行 +width*4，沿行 +4）；水平时“线”是列（换列 +4，沿列 +width*4）
        // 帧和画布宽度可能不同（水平拼接后画布更宽），所以两边的跨度要分开算
        let framePosStride = horizontal ? frame.width * 4 : 4
        let frameLineStride = horizontal ? 4 : frame.width * 4
        let canvasPosStride = horizontal ? canvas.width * 4 : 4
        let canvasLineStride = horizontal ? 4 : canvas.width * 4

        var total = 0
        var samples = 0
        var result = RegionCost()
        frame.pixels.withUnsafeBufferPointer { fp in
            canvas.pixels.withUnsafeBufferPointer { cp in
                for i in 0..<lineCount {
                    var lineTotal = 0
                    var lineSamples = 0
                    var fIndex = (frameStart + i) * frameLineStride
                    var cIndex = (canvasStart + i) * canvasLineStride
                    var pos = 0
                    while pos < lineLength {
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
                    if lineMean > config.lineTolerance { result.badLines += 1 }
                }
            }
        }
        result.mean = samples == 0 ? 0 : Double(total) / Double(samples)
        return result
    }

    /// 比较 frame 的 [frameStart, frameStart+lineCount) 条线 与 canvas 的 [canvasStart, ...) 条线，
    /// 返回逐通道平均绝对差（0-255，忽略 alpha）。
    private static func meanDiff(frame: PixelBuffer, frameStart: Int,
                                 canvas: PixelBuffer, canvasStart: Int,
                                 lineCount: Int, horizontal: Bool, config: StitchConfig) -> Double {
        guard lineCount > 0 else { return 0 }
        let step = max(1, config.sampleStep)
        let lineLength = horizontal ? frame.height : frame.width

        // 内存布局：垂直时“线”是行（换行 +width*4，沿行 +4）；水平时“线”是列（换列 +4，沿列 +width*4）
        // 帧和画布宽度可能不同（水平拼接后画布更宽），所以两边的跨度要分开算
        let framePosStride = horizontal ? frame.width * 4 : 4
        let frameLineStride = horizontal ? 4 : frame.width * 4
        let canvasPosStride = horizontal ? canvas.width * 4 : 4
        let canvasLineStride = horizontal ? 4 : canvas.width * 4

        var total = 0
        var samples = 0
        frame.pixels.withUnsafeBufferPointer { fp in
            canvas.pixels.withUnsafeBufferPointer { cp in
                for i in 0..<lineCount {
                    var fIndex = (frameStart + i) * frameLineStride
                    var cIndex = (canvasStart + i) * canvasLineStride
                    var pos = 0
                    while pos < lineLength {
                        total += abs(Int(fp[fIndex]) - Int(cp[cIndex]))
                        total += abs(Int(fp[fIndex + 1]) - Int(cp[cIndex + 1]))
                        total += abs(Int(fp[fIndex + 2]) - Int(cp[cIndex + 2]))
                        samples += 3
                        pos += step
                        fIndex += step * framePosStride
                        cIndex += step * canvasPosStride
                    }
                }
            }
        }
        return samples == 0 ? 0 : Double(total) / Double(samples)
    }

    // MARK: - 拼接

    /// 只取新帧里不重叠的部分，拼到画布的对应侧。
    /// 调用前保证：尺寸匹配、1 <= newLines < 帧长。
    private static func merged(frame: PixelBuffer, canvas: PixelBuffer,
                               direction: ScrollDirection, newLines: Int) -> PixelBuffer {
        if !direction.isHorizontal {
            // 垂直：整块字节层面拼接，行是连续的
            let rowBytes = canvas.width * 4
            let newBytes = newLines * rowBytes
            var pixels: [UInt8] = []
            pixels.reserveCapacity((canvas.height + newLines) * rowBytes)
            switch direction {
            case .down:
                // 画布在上，新帧底部 newLines 行接在下面
                pixels.append(contentsOf: canvas.pixels)
                pixels.append(contentsOf: frame.pixels.suffix(newBytes))
            default: // .up
                // 新帧顶部 newLines 行接在上面，画布在下
                pixels.append(contentsOf: frame.pixels.prefix(newBytes))
                pixels.append(contentsOf: canvas.pixels)
            }
            return PixelBuffer(width: canvas.width, height: canvas.height + newLines, pixels: pixels)
        }

        // 水平：逐行拼列
        let newWidth = canvas.width + newLines
        let height = canvas.height
        var pixels = [UInt8](repeating: 0, count: newWidth * height * 4)
        let canvasRowBytes = canvas.width * 4
        let newRowBytes = newLines * 4
        for y in 0..<height {
            let canvasRow = y * canvas.width * 4
            let frameRow = y * frame.width * 4
            let outRow = y * newWidth * 4
            switch direction {
            case .right:
                // 画布在左，新帧最右 newLines 列接在右边
                pixels.replaceSubrange(outRow..<outRow + canvasRowBytes,
                                       with: canvas.pixels[canvasRow..<canvasRow + canvasRowBytes])
                let frameStart = frameRow + (frame.width - newLines) * 4
                pixels.replaceSubrange(outRow + canvasRowBytes..<outRow + canvasRowBytes + newRowBytes,
                                       with: frame.pixels[frameStart..<frameStart + newRowBytes])
            default: // .left
                // 新帧最左 newLines 列接在左边，画布在右
                pixels.replaceSubrange(outRow..<outRow + newRowBytes,
                                       with: frame.pixels[frameRow..<frameRow + newRowBytes])
                pixels.replaceSubrange(outRow + newRowBytes..<outRow + newRowBytes + canvasRowBytes,
                                       with: canvas.pixels[canvasRow..<canvasRow + canvasRowBytes])
            }
        }
        return PixelBuffer(width: newWidth, height: height, pixels: pixels)
    }
}
