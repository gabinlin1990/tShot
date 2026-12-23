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

    /// 只做配准，不改画布（`PixelBuffer` 画布入口：单测 / 旧路径；内部转成只读视图走同一套逻辑）。
    static func align(frame: PixelBuffer, canvas: PixelBuffer,
                      direction: ScrollDirection, config: StitchConfig = .default,
                      scratch: RegistrationScratch? = nil, hintNewLines: Int? = nil)
        -> Result<StitchAlignment, StitchFailure> {
        guard !canvas.pixels.isEmpty else {
            return align(frame: frame,
                         canvas: CanvasView(base: CanvasView.emptyPointer, width: canvas.width, height: canvas.height),
                         direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
        }
        return canvas.pixels.withUnsafeBufferPointer { buf in
            align(frame: frame,
                  canvas: CanvasView(base: buf.baseAddress!, width: canvas.width, height: canvas.height),
                  direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
        }
    }

    /// 只做配准，不改画布。返回这一帧相对画布的真实位移（newLines = 0 表示没动）。
    /// - Parameter canvas: 画布只读视图（`CanvasBuffer.view`；不复制整幅画布）
    static func align(frame: PixelBuffer, canvas: CanvasView,
                      direction: ScrollDirection, config: StitchConfig = .default,
                      scratch: RegistrationScratch? = nil, hintNewLines: Int? = nil)
        -> Result<StitchAlignment, StitchFailure> {
        guard !frame.pixels.isEmpty else {
            return align(frame: CanvasView(base: CanvasView.emptyPointer, width: frame.width, height: frame.height),
                         canvas: canvas, direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
        }
        return frame.pixels.withUnsafeBufferPointer { buf in
            align(frame: CanvasView(base: buf.baseAddress!, width: frame.width, height: frame.height),
                  canvas: canvas, direction: direction, config: config, scratch: scratch, hintNewLines: hintNewLines)
        }
    }

    /// 只做配准（帧 / 画布都是只读视图：长截图 mmap 帧缓冲 + CanvasBuffer 画布，零拷贝）
    static func align(frame: CanvasView, canvas: CanvasView,
                      direction: ScrollDirection, config: StitchConfig = .default,
                      scratch: RegistrationScratch? = nil, hintNewLines: Int? = nil)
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

        // 固定元素条带（检测出来的吸顶栏 / 底部工具栏）高度：比对的每一处都要跳过它
        let band = max(0, config.fixedBandLines)

        // 0. 画面完全没动：整帧和「上一帧区域」（画布重叠侧）一致（固定条带那几行不比）。
        //    允许最多 1 行差异（光标闪烁之类的微小变化），避免停着阅读时被误判成失败。
        let edgeStart = trailing ? canvasLines - frameLines : 0
        let sameFrameStart = trailing ? band : 0
        let sameCanvasStart = edgeStart + (trailing ? band : 0)
        let sameLineCount = frameLines - band
        if sameLineCount > 0 {
            let sameCost = regionCost(frame: frame, frameStart: sameFrameStart,
                                      canvas: canvas, canvasStart: sameCanvasStart,
                                      lineCount: sameLineCount, horizontal: horizontal, config: config,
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

        // 2a. 有「快速位移估计」提示（帧间指纹，~0.3ms）时：先只在提示 ±96 行里做同样的块级预检。
        //     命中且过了全分辨率复核就直接用；没命中退回下面完整窄带 → 全图兜底
        //     （结论与不开提示完全一致，只是快路径的搜索范围小 3~8 倍）
        if let hintNewLines, hintNewLines > 0,
           case .matched(let approx, let radius, let crossShift) =
               context.search(mode: .narrow, focusNewLines: hintNewLines),
           let alignment = refineAndValidate(frame: frame, canvas: canvas, direction: direction,
                                             config: config, approxNewLines: approx,
                                             radius: radius, crossShift: crossShift,
                                             trailing: trailing, band: band,
                                             frameLines: frameLines, canvasLines: canvasLines,
                                             maxK: maxK, minK: minK) {
            return .success(alignment)
        }

        // 2. 顶部窄带 ZNCC 预检 + 投票；可信则全分辨率精修 + 逐行色差复核
        if case .matched(let approx, let radius, let crossShift) = context.search(mode: .narrow),
           let alignment = refineAndValidate(frame: frame, canvas: canvas, direction: direction,
                                             config: config, approxNewLines: approx,
                                             radius: radius, crossShift: crossShift,
                                             trailing: trailing, band: band,
                                             frameLines: frameLines, canvasLines: canvasLines,
                                             maxK: maxK, minK: minK) {
            return .success(alignment)
        }

        // 3. 预检存疑 / 失败：取消顶部限制，整帧多模板兜底匹配，再做同一套全分辨率复核
        switch context.search(mode: .full) {
        case .matched(let approx, let radius, let crossShift):
            if let alignment = refineAndValidate(frame: frame, canvas: canvas, direction: direction,
                                                 config: config, approxNewLines: approx,
                                                 radius: radius, crossShift: crossShift,
                                                 trailing: trailing, band: band,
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
                                          direction: ScrollDirection, config: StitchConfig,
                                          approxNewLines: Int, radius: Int, crossShift: Int,
                                          trailing: Bool, band: Int,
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
            let frameStart = trailing ? band : frameLines - k
            let canvasStart = trailing ? canvasLines - k + band : 0
            let mean = sampledMeanDiff(frame: frame, canvas: canvas,
                                       frameStart: frameStart, canvasStart: canvasStart,
                                       lineCount: contentCount, horizontal: direction.isHorizontal,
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
            let frameStart = trailing ? band : frameLines - k
            let canvasStart = trailing ? canvasLines - k + band : 0
            let contentCount = k - band
            guard contentCount > 0 else { continue }
            let allowedBad = max(1, Int(Double(contentCount) * config.badLineRatioLimit))
            // 坏行数超过容忍上限就直接早停（错候选通常前几十行就超限，整段扫描省掉）
            let detail = regionCost(frame: frame, frameStart: frameStart,
                                    canvas: canvas, canvasStart: canvasStart,
                                    lineCount: contentCount,
                                    horizontal: direction.isHorizontal, config: config,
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

    /// 精修排序用的快速抽查：最多均匀抽 64 条线算平均色差（全分辨率、不降采样；只用于排序，最终由 regionCost 全量复核）
    private static func sampledMeanDiff(frame: CanvasView, canvas: CanvasView,
                                        frameStart: Int, canvasStart: Int,
                                        lineCount: Int, horizontal: Bool,
                                        config: StitchConfig, crossShift: Int = 0) -> Double {
        guard lineCount > 0 else { return 0 }
        let step = max(1, config.sampleStep)
        let lineLength = horizontal ? frame.height : frame.width
        let framePosStride = horizontal ? frame.width * 4 : 4
        let frameLineStride = horizontal ? 4 : frame.width * 4
        let canvasPosStride = horizontal ? canvas.width * 4 : 4
        let canvasLineStride = horizontal ? 4 : canvas.width * 4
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
                                      direction: direction, newLines: alignment.newLines,
                                      crossShift: alignment.crossShift)
            return (.appended(newLines: alignment.newLines), mergedCanvas)
        }
    }

    // MARK: - 就地拼接（省内存）

    /// 就地把新帧拼进画布：**向下滚**的尾侧追加走零拷贝（只 append 新行，不重拷整幅画布）；
    /// 其它方向退回整块重建（`merged`）。
    /// - 前置：调用前已 `align` 出 `newLines > 0`；`canvas` 必须是唯一引用
    ///   （调用方别留副本 —— 否则 Swift 数组 CoW 会在 append 时整幅复制，白改）。
    static func appendInPlace(frame: PixelBuffer, canvas: inout PixelBuffer,
                              direction: ScrollDirection, newLines: Int, crossShift: Int = 0) {
        guard direction == .down, newLines > 0 else {
            canvas = merged(frame: frame, canvas: canvas, direction: direction,
                            newLines: newLines, crossShift: crossShift)
            return
        }
        let width = canvas.width
        let rowBytes = width * 4
        let newBytes = newLines * rowBytes
        if crossShift == 0 {
            let start = frame.pixels.count - newBytes
            canvas.pixels.append(contentsOf: frame.pixels[start..<frame.pixels.count])
        } else {
            // 有横向小偏移：按画布列对齐后再 append
            var newRows = [UInt8](repeating: 0, count: newBytes)
            let firstFrameRow = frame.height - newLines
            frame.pixels.withUnsafeBufferPointer { fp in
                newRows.withUnsafeMutableBufferPointer { np in
                    for r in 0..<newLines {
                        let srcRow = (firstFrameRow + r) * rowBytes
                        let dstRow = r * rowBytes
                        for x in 0..<width {
                            let sx = max(0, min(width - 1, x + crossShift))
                            let si = srcRow + sx * 4
                            let di = dstRow + x * 4
                            np[di] = fp[si]
                            np[di + 1] = fp[si + 1]
                            np[di + 2] = fp[si + 2]
                            np[di + 3] = fp[si + 3]
                        }
                    }
                }
            }
            canvas.pixels.append(contentsOf: newRows)
        }
        canvas.height += newLines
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
                                   lineCount: Int, horizontal: Bool, config: StitchConfig,
                                   crossShift: Int = 0,
                                   badLineLimit: Int = Int.max) -> RegionCost {
        guard lineCount > 0 else { return RegionCost() }
        let step = max(1, config.sampleStep)
        let lineLength = horizontal ? frame.height : frame.width

        // 内存布局：垂直时“线”是行（换行 +width*4，沿行 +4）；水平时“线”是列（换列 +4，沿列 +width*4）
        // 帧和画布宽度可能不同（水平拼接后画布更宽），所以两边的跨度要分开算
        let framePosStride = horizontal ? frame.width * 4 : 4
        let frameLineStride = horizontal ? 4 : frame.width * 4
        let canvasPosStride = horizontal ? canvas.width * 4 : 4
        let canvasLineStride = horizontal ? 4 : canvas.width * 4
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

    // MARK: - 拼接

    /// 只取新帧里不重叠的部分，拼到画布的对应侧。
    /// 调用前保证：尺寸匹配、1 <= newLines < 帧长。
    private static func merged(frame: PixelBuffer, canvas: PixelBuffer,
                               direction: ScrollDirection, newLines: Int,
                               crossShift: Int = 0) -> PixelBuffer {
        if !direction.isHorizontal {
            // 垂直：整块字节层面拼接，行是连续的
            let width = canvas.width
            let rowBytes = width * 4
            let newBytes = newLines * rowBytes
            var pixels: [UInt8] = []
            pixels.reserveCapacity((canvas.height + newLines) * rowBytes)
            if crossShift == 0 {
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
            } else {
                // 有横向小偏移：把新行按 canvas 的列对齐后再接上（输出列 x 取新帧列 x + crossShift）
                var newRows = [UInt8](repeating: 0, count: newBytes)
                let firstFrameRow = direction == .down ? frame.height - newLines : 0
                frame.pixels.withUnsafeBufferPointer { fp in
                    newRows.withUnsafeMutableBufferPointer { np in
                        for r in 0..<newLines {
                            let srcRow = (firstFrameRow + r) * rowBytes
                            let dstRow = r * rowBytes
                            for x in 0..<width {
                                let sx = max(0, min(width - 1, x + crossShift))
                                let si = srcRow + sx * 4
                                let di = dstRow + x * 4
                                np[di] = fp[si]
                                np[di + 1] = fp[si + 1]
                                np[di + 2] = fp[si + 2]
                                np[di + 3] = fp[si + 3]
                            }
                        }
                    }
                }
                if direction == .down {
                    pixels.append(contentsOf: canvas.pixels)
                    pixels.append(contentsOf: newRows)
                } else {
                    pixels.append(contentsOf: newRows)
                    pixels.append(contentsOf: canvas.pixels)
                }
            }
            return PixelBuffer(width: width, height: canvas.height + newLines, pixels: pixels)
        }

        // 水平：逐行拼列
        let newWidth = canvas.width + newLines
        let height = canvas.height
        var pixels = [UInt8](repeating: 0, count: newWidth * height * 4)
        let canvasRowBytes = canvas.width * 4
        let newRowBytes = newLines * 4
        for y in 0..<height {
            let canvasRow = y * canvas.width * 4
            let frameRowY = crossShift == 0 ? y : max(0, min(height - 1, y + crossShift))
            let frameRow = frameRowY * frame.width * 4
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
