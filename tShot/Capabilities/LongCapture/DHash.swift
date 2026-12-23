import Foundation

/// dHash（差分哈希，纯逻辑，可单测）：判断「这一帧和上一帧是不是基本没变」。
/// 做法：统计成 9×8 的亮度块均值网格，每行相邻两格比较 → 8×8 = 64 位指纹；
/// 两帧指纹的汉明距离 ≤ 阈值 → 视为静止（丢弃这一帧，不触发拼接）。
enum DHash {

    /// 指纹网格：宽 9 列、高 8 行（每行比 8 次 → 64 位）
    static let gridWidth = 9
    static let gridHeight = 8

    /// 计算 64 位 dHash
    static func hash(_ image: PixelBuffer) -> UInt64 {
        guard image.width > 0, image.height > 0 else { return 0 }
        var cells = [Int](repeating: 0, count: gridWidth * gridHeight)
        var counts = [Int](repeating: 0, count: gridWidth * gridHeight)
        let p = image.pixels
        let W = image.width, H = image.height

        for y in 0..<H {
            let gy = min(gridHeight - 1, y * gridHeight / H)
            for x in 0..<W {
                let gx = min(gridWidth - 1, x * gridWidth / W)
                let i = (y * W + x) * 4
                let l = Int(p[i]) * 299 + Int(p[i + 1]) * 587 + Int(p[i + 2]) * 114
                let index = gy * gridWidth + gx
                cells[index] += l
                counts[index] += 1
            }
        }
        for i in 0..<cells.count where counts[i] > 0 {
            cells[i] /= counts[i]
        }

        var hash: UInt64 = 0
        var bit = 0
        for row in 0..<gridHeight {
            for col in 0..<(gridWidth - 1) {
                let left = cells[row * gridWidth + col]
                let right = cells[row * gridWidth + col + 1]
                if left > right {
                    hash |= (UInt64(1) << UInt64(bit))
                }
                bit += 1
            }
        }
        return hash
    }

    /// 两个指纹的汉明距离（不同位数）
    static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    /// 是否基本没变（汉明距离 ≤ maxDistance）
    static func isNearlySame(_ a: UInt64, _ b: UInt64, maxDistance: Int) -> Bool {
        hammingDistance(a, b) <= maxDistance
    }
}
