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

    /// 快速估位移：这一帧相对上一帧内容移动了多少行（绝对值；~0.3ms）。
    /// - Returns: 0 = 没动；nil = 尺寸不一致 / 太短，估不出
    static func estimateShift(previous: CanvasView, current: CanvasView) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        return estimateShift(previous: lineSignatures(previous), current: lineSignatures(current))
    }

    /// 已有行指纹时的位移估计（流式抓帧：指纹直接从 `CVPixelBuffer` 算，帧不拷进内存）
    /// - Returns: 0 = 没动；nil = 行数不一致 / 太短 / 匹配度太低，估不出
    static func estimateShift(previous: [UInt64], current: [UInt64]) -> Int? {
        let lines = previous.count
        guard lines >= 4, current.count == lines else { return nil }
        if previous == current { return 0 }

        var bestShift = 0
        var bestScore = 0.0
        let maxShift = max(1, (lines * 3) / 4)
        for d in 1...maxShift {
            // 向下 / 向右 滚：上一帧第 i 条线跑到这一帧第 i + d 条线
            let forward = matchRatio(previous, current, delta: d)
            // 向上 / 向左 滚：这一帧第 i 条线对应上一帧第 i + d 条线
            let backward = matchRatio(previous, current, delta: -d)
            if forward > bestScore { bestScore = forward; bestShift = d }
            if backward > bestScore { bestScore = backward; bestShift = d }
            if bestScore >= 0.9 { break }   // 已经很确定就不往下扫了（省时间）
        }
        // 匹配度太低 = 内容变得更加 unrecognizable，估不出（交给 ScrollStitch 判失败）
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
