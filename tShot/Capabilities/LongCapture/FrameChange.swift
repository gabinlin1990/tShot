import Foundation

/// 「快速对比图片变化」（纯逻辑，可单测）：不算色差、不做滑窗精算，只给每条「线」算个指纹
/// （抽样 24 个像素哈希），再拿指纹序列对一下就能估出「这一帧内容移动了几条线」。
/// 用途：估滚动速度 → 算采样间隔（见 `CapturePacer`）。
/// 真正的配准（找分界点、判重影）仍然由 `ScrollStitch` 做。
enum FrameChangeProbe {

    /// 每条线抽样多少个像素做指纹
    static let signatureSamples = 24

    /// 每条线的指纹（长度 = 行数；只支持垂直滚动的行指纹，每行抽 24 个像素做 FNV 哈希）
    static func lineSignatures(_ view: CanvasView) -> [UInt64] {
        lineSignatures(base: view.base, width: view.width, height: view.height, bytesPerRow: view.width * 4)
    }

    /// 直接从像素区算行指纹（长度 = 行数）。
    /// - Parameter bytesPerRow: 每行字节数，可以带填充（`SCStream` 的 `CVPixelBuffer` 行字节数可能 > width×4）
    /// - 不要求字节序是 RGBA：同一路帧布局一致就能比出位移，所以 32BGRA 的流帧可以直接算
    ///   （流式抓帧选帧时不必先把像素拷进 mmap 帧缓冲）
    static func lineSignatures(base: UnsafePointer<UInt8>, width: Int, height: Int,
                               bytesPerRow: Int) -> [UInt64] {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return [] }
        let samples = max(1, min(signatureSamples, width))
        var signatures = [UInt64](repeating: 0, count: height)
        for line in 0..<height {
            var h: UInt64 = 1469598103934665603
            let rowStart = line * bytesPerRow
            for s in 0..<samples {
                let pos = samples == 1 ? 0 : s * (width - 1) / (samples - 1)
                let index = rowStart + pos * 4
                h = (h ^ UInt64(base[index])) &* 1099511628211
                h = (h ^ UInt64(base[index + 1])) &* 1099511628211
                h = (h ^ UInt64(base[index + 2])) &* 1099511628211
            }
            signatures[line] = h
        }
        return signatures
    }

    /// 每条线的指纹（长度 = 列数；横向滚动用：每列抽 24 个像素做 FNV 哈希）。
    /// 与行指纹同一套位移估计（`estimateShift(previous:current:)`）——列索引当「线号」，向右滚就是正的。
    static func columnSignatures(_ view: CanvasView) -> [UInt64] {
        columnSignatures(base: view.base, width: view.width, height: view.height, bytesPerRow: view.width * 4)
    }

    /// 直接从像素区算列指纹（长度 = 列数）。
    /// - Parameter bytesPerRow: 每行字节数，可以带填充（`SCStream` 的 `CVPixelBuffer` 行字节数可能 > width×4）
    static func columnSignatures(base: UnsafePointer<UInt8>, width: Int, height: Int,
                                 bytesPerRow: Int) -> [UInt64] {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return [] }
        let samples = max(1, min(signatureSamples, height))
        var signatures = [UInt64](repeating: 0, count: width)
        for column in 0..<width {
            var h: UInt64 = 1469598103934665603
            for s in 0..<samples {
                let y = samples == 1 ? 0 : s * (height - 1) / (samples - 1)
                let index = y * bytesPerRow + column * 4
                h = (h ^ UInt64(base[index])) &* 1099511628211
                h = (h ^ UInt64(base[index + 1])) &* 1099511628211
                h = (h ^ UInt64(base[index + 2])) &* 1099511628211
            }
            signatures[column] = h
        }
        return signatures
    }

    /// 快速估位移：这一帧相对上一帧内容移动了多少行（带符号，对应 `ScrollStitch` 的 `newLines`）。
    /// - Returns: 正数 = 向下滚（内容上移，新内容从底部进）；负数 = 向上滚（内容下移）；0 = 没动；nil = 估不出
    ///
    /// 实现：先给每条线算指纹；用「两帧里都只出现一次」的行指纹做位移投票（O(行数)），
    /// 再对得票最高的少数候选按完整 overlap 比例复核（保留原来的 0.35 置信门槛与 tie-break）。
    /// 指纹几乎全是重复行（纯色页 / 周期纹理）时不投票，退回原来的逐位移扫描兜底。
    static func estimateShift(previous: CanvasView, current: CanvasView) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        return estimateShift(previous: lineSignatures(previous), current: lineSignatures(current))
    }

    /// 按滚动轴估位移（长截图配准提示用）：垂直用行指纹（正 = 向下滚），横向用列指纹（正 = 向右滚）。
    /// 轴向必须跟着会话锁定的方向走 —— 横向滚动的两帧在行指纹上几乎没有位移，
    /// 拿行指纹算出来的「位移」全是噪声，提示和速度估计都会错。
    /// - Returns: 正数 = 向下 / 向右滚；负数 = 向上 / 向左滚；0 = 没动；nil = 估不出
    static func estimateShift(previous: CanvasView, current: CanvasView, horizontal: Bool) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        guard horizontal else { return estimateShift(previous: previous, current: current) }
        return estimateShift(previous: columnSignatures(previous), current: columnSignatures(current))
    }

    /// 已有行指纹时的位移估计（流式抓帧：指纹直接从 `CVPixelBuffer` 算，帧不拷进内存）
    /// - Returns: 0 = 没动；nil = 行数不一致 / 太短 / 匹配度太低，估不出
    static func estimateShift(previous: [UInt64], current: [UInt64]) -> Int? {
        let lines = previous.count
        guard lines >= 4, current.count == lines else { return nil }
        if previous == current { return 0 }

        let maxShift = max(1, (lines * 3) / 4)

        // 唯一行指纹 → 投票：上一帧第 i 行跑到当前帧第 j 行 → 内容上移了 i - j 行（向下滚为正）
        var previousPositions: [UInt64: Int] = [:]
        var duplicatePrevious = Set<UInt64>()
        previousPositions.reserveCapacity(lines)
        for (index, hash) in previous.enumerated() {
            if previousPositions.updateValue(index, forKey: hash) != nil {
                duplicatePrevious.insert(hash)
            }
        }
        var currentPositions: [UInt64: Int] = [:]
        var duplicateCurrent = Set<UInt64>()
        currentPositions.reserveCapacity(lines)
        for (index, hash) in current.enumerated() {
            if currentPositions.updateValue(index, forKey: hash) != nil {
                duplicateCurrent.insert(hash)
            }
        }
        var votes: [Int: Int] = [:]
        for (previousIndex, hash) in previous.enumerated()
        where !duplicatePrevious.contains(hash) && !duplicateCurrent.contains(hash) {
            guard let currentIndex = currentPositions[hash] else { continue }
            let delta = previousIndex - currentIndex
            let magnitude = abs(delta)
            guard magnitude > 0, magnitude <= maxShift else { continue }
            votes[delta, default: 0] += 1
        }

        // 得票最高的若干候选（只对它们做完整 overlap 比例复核；每条 O(行数)）
        let ranked = votes.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let lhsMagnitude = abs(lhs.key)
            let rhsMagnitude = abs(rhs.key)
            if lhsMagnitude != rhsMagnitude { return lhsMagnitude < rhsMagnitude }
            return lhs.key > rhs.key
        }
        let candidateSet = Set(ranked.prefix(12).map(\.key))
        if candidateSet.isEmpty {
            return bruteForceShift(previous, current, maxShift: maxShift)
        }

        // 与旧实现同一套 tie-break：小位移优先、同一位移先向下后向上、score 严格大于才替换。
        // matchRatio 的 delta = 当前帧行号 - 上一帧行号，和 newLines（= 上一帧行号 - 当前帧行号）符号相反
        var bestShift = 0
        var bestScore = 0.0
        for d in 1...maxShift {
            for newLines in [d, -d] where candidateSet.contains(newLines) {
                let score = matchRatio(previous, current, delta: -newLines)
                if score > bestScore {
                    bestScore = score
                    bestShift = newLines
                }
            }
            if bestScore >= 0.9 { break }
        }
        guard bestScore >= 0.35 else { return nil }
        return bestShift
    }

    /// 兜底：重复行太多（唯一行投票没有候选）时退回逐位移扫描（O(行数²)，只在退化页面触发）
    private static func bruteForceShift(_ a: [UInt64], _ b: [UInt64], maxShift: Int) -> Int? {
        var bestShift = 0
        var bestScore = 0.0
        for d in 1...maxShift {
            for newLines in [d, -d] {
                let score = matchRatio(a, b, delta: -newLines)
                if score > bestScore {
                    bestScore = score
                    bestShift = newLines
                }
            }
            if bestScore >= 0.9 { break }
        }
        guard bestScore >= 0.35 else { return nil }
        return bestShift
    }

    /// 指纹匹配比例：b[i + delta] 与 a[i] 相等的比例（delta > 0 表示 b 的下移）
    private static func matchRatio(_ a: [UInt64], _ b: [UInt64], delta: Int) -> Double {
        let n = a.count
        let count = n - abs(delta)
        guard count > 0 else { return 0 }
        var matched = 0
        if delta >= 0 {
            for i in 0..<count where a[i] == b[i + delta] { matched += 1 }
        } else {
            for i in 0..<count where a[i - delta] == b[i] { matched += 1 }
        }
        return Double(matched) / Double(count)
    }
}
