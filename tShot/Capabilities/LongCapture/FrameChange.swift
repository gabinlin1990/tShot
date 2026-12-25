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
        let lineCount = view.height
        let lineLength = view.width
        guard lineCount > 0, lineLength > 0 else { return [] }
        let lineStride = view.width * 4
        let samples = max(1, min(signatureSamples, lineLength))

        var signatures = [UInt64](repeating: 0, count: lineCount)
        let p = view.base
        for line in 0..<lineCount {
            var h: UInt64 = 1469598103934665603
            for s in 0..<samples {
                let pos = samples == 1 ? 0 : s * (lineLength - 1) / (samples - 1)
                let index = line * lineStride + pos * 4
                h = (h ^ UInt64(p[index])) &* 1099511628211
                h = (h ^ UInt64(p[index + 1])) &* 1099511628211
                h = (h ^ UInt64(p[index + 2])) &* 1099511628211
            }
            signatures[line] = h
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
        let a = lineSignatures(previous)
        let b = lineSignatures(current)
        let lines = a.count
        guard lines >= 4, b.count == lines else { return nil }
        if a == b { return 0 }

        let maxShift = max(1, (lines * 3) / 4)

        // 唯一行指纹 → 投票：上一帧第 i 行跑到当前帧第 j 行 → 内容上移了 i - j 行（向下滚为正）
        var previousPositions: [UInt64: Int] = [:]
        var duplicatePrevious = Set<UInt64>()
        previousPositions.reserveCapacity(lines)
        for (index, hash) in a.enumerated() {
            if previousPositions.updateValue(index, forKey: hash) != nil {
                duplicatePrevious.insert(hash)
            }
        }
        var currentPositions: [UInt64: Int] = [:]
        var duplicateCurrent = Set<UInt64>()
        currentPositions.reserveCapacity(lines)
        for (index, hash) in b.enumerated() {
            if currentPositions.updateValue(index, forKey: hash) != nil {
                duplicateCurrent.insert(hash)
            }
        }
        var votes: [Int: Int] = [:]
        for (previousIndex, hash) in a.enumerated()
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
            return bruteForceShift(a, b, maxShift: maxShift)
        }

        // 与旧实现同一套 tie-break：小位移优先、同一位移先向下后向上、score 严格大于才替换。
        // matchRatio 的 delta = 当前帧行号 - 上一帧行号，和 newLines（= 上一帧行号 - 当前帧行号）符号相反
        var bestShift = 0
        var bestScore = 0.0
        for d in 1...maxShift {
            for newLines in [d, -d] where candidateSet.contains(newLines) {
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
