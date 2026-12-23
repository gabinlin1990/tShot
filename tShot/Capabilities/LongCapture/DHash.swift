import Foundation

/// 帧间静止判定用的 9×8 差分哈希（dHash，纯逻辑，可单测）。
/// 只用于「明显没动」的空闲检测（跳过近重复帧 / 放慢抓帧），不触发长截图自动结束。
enum DHash {
    /// 两个哈希的汉明距离（0...64）
    static func hammingDistance(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }

    /// 计算 64 位 dHash：把画面压成 9 列 × 8 行灰度，每行比较相邻两列的明暗。
    static func hash(_ buffer: PixelBuffer) -> UInt64 {
        buffer.pixels.withUnsafeBufferPointer { p in
            hash(CanvasView(base: p.baseAddress ?? CanvasView.emptyPointer,
                            width: buffer.width, height: buffer.height))
        }
    }

    /// 帧视图版（长截图抓帧用 mmap 帧缓冲时走这里）
    /// 每格（9×8）最多抽 4×4 个点算平均亮度 —— 比较的是格子间明暗相对关系，
    /// 没必要为 72 个格子扫整张图 200 万像素（实测 7ms → 亚毫秒）。
    static func hash(_ view: CanvasView) -> UInt64 {
        let width = view.width
        let height = view.height
        guard width > 0, height > 0 else { return 0 }
        let cols = 9
        let rows = 8
        let sampleCols = 4
        let sampleRows = 4
        var cells = [Double](repeating: 0, count: rows * cols)
        let p = view.base
        for gy in 0..<rows {
            // 与原先逐像素分格规则一致：row(y) = min(rows-1, y*rows/height) 的每个格子覆盖的行区间
            let yStart = (gy * height + rows - 1) / rows
            let yEnd = ((gy + 1) * height + rows - 1) / rows
            for gx in 0..<cols {
                let xStart = (gx * width + cols - 1) / cols
                let xEnd = ((gx + 1) * width + cols - 1) / cols
                guard yStart < yEnd, xStart < xEnd else { continue }
                let ys = min(yEnd - yStart, sampleRows)
                let xs = min(xEnd - xStart, sampleCols)
                var sum = 0.0
                for iy in 0..<ys {
                    let y = ys == 1 ? yStart : yStart + iy * (yEnd - yStart - 1) / (ys - 1)
                    let rowBase = y * width * 4
                    for ix in 0..<xs {
                        let x = xs == 1 ? xStart : xStart + ix * (xEnd - xStart - 1) / (xs - 1)
                        let index = rowBase + x * 4
                        sum += Double(Int(p[index]) * 299 + Int(p[index + 1]) * 587
                            + Int(p[index + 2]) * 114) / 1000.0
                    }
                }
                cells[gy * cols + gx] = sum / Double(xs * ys)
            }
        }
        var value: UInt64 = 0
        var bit = 0
        for row in 0..<rows {
            for col in 0..<(cols - 1) {
                if cells[row * cols + col + 1] > cells[row * cols + col] {
                    value |= UInt64(1) << UInt64(bit)
                }
                bit += 1
            }
        }
        return value
    }

    /// 两帧是否近似静止：dHash 汉明距离在阈值内（默认 ≤2 位，容忍光标闪烁等微小变化）。
    static func isNearlyStatic(_ lhs: UInt64, _ rhs: UInt64, threshold: Int = 2) -> Bool {
        hammingDistance(lhs, rhs) <= threshold
    }
}
