import Foundation

/// 「快速对比图片变化」（纯逻辑，可单测）：不算色差、不做滑窗精算，只给每条「线」算个指纹
/// （抽样 24 个像素哈希），再拿指纹序列对一下就能估出「这一帧内容移动了几条线」。
/// 用途：估滚动速度 → 算采样间隔（见 `CapturePacer`）。
/// 真正的配准（找分界点、判重影）仍然由 `ScrollStitch` 做。
enum FrameChangeProbe {

    /// 每条线抽样多少个像素做指纹
    static let signatureSamples = 24

    /// 每条线的指纹（长度 = 线数）。线 = 行（垂直滚动）/ 列（水平滚动）。
    static func lineSignatures(_ buffer: PixelBuffer, horizontal: Bool) -> [UInt64] {
        buffer.pixels.withUnsafeBufferPointer { p in
            let view = CanvasView(base: p.baseAddress ?? CanvasView.emptyPointer,
                                  width: buffer.width, height: buffer.height)
            return lineSignatures(view, horizontal: horizontal)
        }
    }

    /// 帧视图版指纹（长截图抓帧用 mmap 帧缓冲时走这里）
    static func lineSignatures(_ view: CanvasView, horizontal: Bool) -> [UInt64] {
        let lineCount = horizontal ? view.width : view.height
        let lineLength = horizontal ? view.height : view.width
        guard lineCount > 0, lineLength > 0 else { return [] }
        let posStride = horizontal ? view.width * 4 : 4
        let lineStride = horizontal ? 4 : view.width * 4
        let samples = max(1, min(signatureSamples, lineLength))

        var signatures = [UInt64](repeating: 0, count: lineCount)
        let p = view.base
        for line in 0..<lineCount {
            var h: UInt64 = 1469598103934665603
            for s in 0..<samples {
                let pos = samples == 1 ? 0 : s * (lineLength - 1) / (samples - 1)
                let index = line * lineStride + pos * posStride
                h = (h ^ UInt64(p[index])) &* 1099511628211
                h = (h ^ UInt64(p[index + 1])) &* 1099511628211
                h = (h ^ UInt64(p[index + 2])) &* 1099511628211
            }
            signatures[line] = h
        }
        return signatures
    }

    /// 快速估位移：这一帧相对上一帧内容移动了多少条线（绝对值）。
    /// - Returns: 0 = 没动；nil = 尺寸不一致 / 太短，估不出
    static func estimateShift(previous: PixelBuffer, current: PixelBuffer,
                              horizontal: Bool) -> Int? {
        previous.pixels.withUnsafeBufferPointer { pb in
            current.pixels.withUnsafeBufferPointer { cb in
                let p = CanvasView(base: pb.baseAddress ?? CanvasView.emptyPointer,
                                   width: previous.width, height: previous.height)
                let c = CanvasView(base: cb.baseAddress ?? CanvasView.emptyPointer,
                                   width: current.width, height: current.height)
                return estimateShift(previous: p, current: c, horizontal: horizontal)
            }
        }
    }

    /// 帧视图版位移估计
    static func estimateShift(previous: CanvasView, current: CanvasView,
                              horizontal: Bool) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        let a = lineSignatures(previous, horizontal: horizontal)
        let b = lineSignatures(current, horizontal: horizontal)
        let lines = a.count
        guard lines >= 4, b.count == lines else { return nil }
        if a == b { return 0 }

        var bestShift = 0
        var bestScore = 0.0
        let maxShift = max(1, (lines * 3) / 4)
        for d in 1...maxShift {
            // 向下 / 向右 滚：上一帧第 i 条线跑到这一帧第 i + d 条线
            let forward = matchRatio(a, b, delta: d)
            // 向上 / 向左 滚：这一帧第 i 条线对应上一帧第 i + d 条线
            let backward = matchRatio(a, b, delta: -d)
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
