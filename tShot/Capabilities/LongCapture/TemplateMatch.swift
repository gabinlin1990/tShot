import Foundation

/// 模板匹配结果：模板左上角在「被搜图」里的坐标 + 相似度分数（1 = 完全一致）
struct TemplateMatch: Equatable, Sendable {
    let x: Int
    let y: Int
    let score: Double
}

/// macOS 原生模板匹配（纯逻辑、无第三方依赖）：在 image 里找 template 最可能的位置。
/// 输出 (x, y) + 分数 —— 长截图向下滚动，y 就是拼接要用的位移依据。
///
/// 实现：亮度化（0.299/0.587/0.114）→ 抽样粗搜（大范围、步长大、取样点少）→
/// 在粗搜最优附近细搜（步长 1）→ 取相似度最高的位置。
/// 分数 = 1 − 平均绝对亮度差 / 255（完全相同 = 1，完全不相关 ≈ 0.5 上下）。
enum TemplateMatcher {

    /// 在 image 里找 template。
    /// - Parameters:
    ///   - searchX: 允许的候选左上角 x 范围（nil = 整幅宽）
    ///   - searchY: 允许的候选左上角 y 范围（nil = 整幅高）
    ///   - minScore: 低于它的结果直接当作没找到
    static func find(template: PixelBuffer, in image: PixelBuffer,
                     searchX: Range<Int>? = nil, searchY: Range<Int>? = nil,
                     minScore: Double = 0) -> TemplateMatch? {
        let tw = template.width, th = template.height
        let W = image.width, H = image.height
        guard tw > 0, th > 0, tw <= W, th <= H else { return nil }

        let xLo = max(0, searchX?.lowerBound ?? 0)
        let xHi = min(W - tw, (searchX?.upperBound ?? W) - 1)
        let yLo = max(0, searchY?.lowerBound ?? 0)
        let yHi = min(H - th, (searchY?.upperBound ?? H) - 1)
        guard xLo <= xHi, yLo <= yHi else { return nil }

        let tLuma = luma(of: template)
        let iLuma = luma(of: image)

        // 取样步长（模板内最多约 24×24 个点，够区分且便宜）
        let sx = max(1, tw / 24)
        let sy = max(1, th / 24)
        // 粗搜候选步长
        let coarse = max(1, min(tw, th) / 10)

        func score(at x: Int, _ y: Int) -> Double {
            meanAbsDiff(template: tLuma, tw: tw, th: th, sx: sx, sy: sy,
                        image: iLuma, W: W, at: x, y: y)
        }

        var xs = Array(stride(from: xLo, through: xHi, by: coarse))
        if xs.last != xHi { xs.append(xHi) }
        var ys = Array(stride(from: yLo, through: yHi, by: coarse))
        if ys.last != yHi { ys.append(yHi) }

        var bestX = xs[0], bestY = ys[0]
        var bestScore = -Double.infinity
        for y in ys {
            for x in xs {
                let s = score(at: x, y)
                if s > bestScore { bestScore = s; bestX = x; bestY = y }
            }
        }

        // 细搜：在粗搜最优附近 ±coarse 范围内步长 1（边界内）
        let rxLo = max(xLo, bestX - coarse), rxHi = min(xHi, bestX + coarse)
        let ryLo = max(yLo, bestY - coarse), ryHi = min(yHi, bestY + coarse)
        for y in ryLo...ryHi {
            for x in rxLo...rxHi {
                let s = score(at: x, y)
                if s > bestScore { bestScore = s; bestX = x; bestY = y }
            }
        }

        guard bestScore >= minScore else { return nil }
        return TemplateMatch(x: bestX, y: bestY, score: bestScore)
    }

    /// 亮度数组（行优先）
    static func luma(of buffer: PixelBuffer) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: buffer.width * buffer.height)
        let p = buffer.pixels
        let count = buffer.width * buffer.height
        for i in 0..<count {
            let b = i * 4
            out[i] = UInt8((Int(p[b]) * 299 + Int(p[b + 1]) * 587 + Int(p[b + 2]) * 114) / 1000)
        }
        return out
    }

    /// 模板在 (x, y) 处与图的相似度（1 - 平均绝对差 / 255）
    private static func meanAbsDiff(template: [UInt8], tw: Int, th: Int, sx: Int, sy: Int,
                                    image: [UInt8], W: Int, at x: Int, y: Int) -> Double {
        var total = 0
        var samples = 0
        var ty = 0
        while ty < th {
            let tRow = ty * tw
            let iRow = (y + ty) * W + x
            var tx = 0
            while tx < tw {
                total += abs(Int(template[tRow + tx]) - Int(image[iRow + tx]))
                samples += 1
                tx += sx
            }
            ty += sy
        }
        guard samples > 0 else { return 0 }
        return 1.0 - Double(total) / Double(samples) / 255.0
    }
}

/// 长截图拼接前的重叠区一致性校验（纯逻辑，防重复 / 错位拼接）。
/// 向下滚动 shiftY 行时：base 的 [shiftY, H) 行应和 current 的 [0, H - shiftY) 行是同一块内容。
/// 用抽样亮度平均绝对差算分数（与 TemplateMatcher 同口径）；少量动态内容/固定元素不会误杀，
/// 错位、伪造位移或重复帧会明显掉分。只有校验通过，拼接侧才把 current 底部 shiftY 行追加进画布，
/// 重叠区不会重复拼入。
enum LongCaptureOverlap {
    /// 重叠区相似度（0...1）；尺寸不一致或 shiftY 不在 (0, H) 内返回 nil
    static func score(base: PixelBuffer, current: PixelBuffer, shiftY: Int) -> Double? {
        let W = base.width, H = base.height
        guard W > 0, H > 0,
              current.width == W, current.height == H,
              shiftY > 0, shiftY < H else { return nil }
        let overlap = H - shiftY
        // 最多各抽 ~48 行 × ~48 列，足够区分错位/重复帧，成本远低于模板匹配
        let stepX = max(1, W / 48)
        let stepY = max(1, overlap / 48)
        let basePixels = base.pixels
        let currentPixels = current.pixels
        var total = 0
        var samples = 0
        var y = 0
        while y < overlap {
            let baseRow = (shiftY + y) * W
            let currentRow = y * W
            var x = 0
            while x < W {
                let bi = (baseRow + x) * 4
                let ci = (currentRow + x) * 4
                let bl = Int(basePixels[bi]) * 299 + Int(basePixels[bi + 1]) * 587 + Int(basePixels[bi + 2]) * 114
                let cl = Int(currentPixels[ci]) * 299 + Int(currentPixels[ci + 1]) * 587 + Int(currentPixels[ci + 2]) * 114
                total += abs(bl - cl)
                samples += 1
                x += stepX
            }
            y += stepY
        }
        guard samples > 0 else { return nil }
        let meanDiff = Double(total) / Double(samples) / 1000.0
        return max(0, 1.0 - meanDiff / 255.0)
    }

    /// 重叠区相似度是否达到下限（参数非法一律不通过）
    static func matches(base: PixelBuffer, current: PixelBuffer, shiftY: Int, minScore: Double) -> Bool {
        guard let score = score(base: base, current: current, shiftY: shiftY) else { return false }
        return score >= minScore
    }
}

/// 从 PixelBuffer 里裁一块（长截图采样/拼接用的小工具）
enum LongCaptureCrop {
    static func crop(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
        let w = max(0, min(width, buffer.width - x))
        let h = max(0, min(height, buffer.height - y))
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let rowBytes = w * 4
        for row in 0..<h {
            let src = ((y + row) * buffer.width + x) * 4
            data.replaceSubrange(row * rowBytes..<(row + 1) * rowBytes,
                                 with: buffer.pixels[src..<src + rowBytes])
        }
        return PixelBuffer(width: w, height: h, pixels: data)
    }
}
