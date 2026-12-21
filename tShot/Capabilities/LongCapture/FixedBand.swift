import Foundation

/// 固定元素（吸顶栏 / 悬浮按钮 / 底部工具栏）条带检测（纯函数，不依赖系统框架，可单测）。
///
/// 背景：长截图时页面上常常有「不管怎么滚都在屏幕同一位置」的条带（吸顶导航栏、底部工具条）。
/// 它们每一帧都一模一样，会让拼接算法误判（探针比到固定内容上）甚至把固定条带重复拼进长图（重影）。
///
/// 判定规则（只看连续几帧的像素，不需要知道页面结构）：
/// 1. 从首侧（或尾侧）往中间数，数出「在所有帧里逐像素一致」的连续条带高度 h；
/// 2. h 之后的下一行在某一帧里不一样 → 说明内容确实在滚动（整屏都没动的情况返回 0）；
/// 3. h 达到整帧高度（所有帧完全一样）→ 没在滚，返回 0；h 超过 maxLines → 截到 maxLines。
enum FixedBandDetector {

    /// 首侧固定条带的高度（线数）：垂直滚动时是顶部条带（吸顶栏），水平滚动时是最左侧条带
    /// - Parameters:
    ///   - frames: 最近的几帧选区画面（至少 2 帧；尺寸需一致，否则返回 0）
    ///   - horizontal: true = 水平滚动（条带是列），false = 垂直滚动（条带是行）
    ///   - maxLines: 允许的最大条带高度（一般取帧长的一半：再高就没有可比对的内容了）
    static func leadingBand(frames: [PixelBuffer], horizontal: Bool, maxLines: Int) -> Int {
        band(frames: frames, horizontal: horizontal, maxLines: maxLines, fromTail: false)
    }

    /// 尾侧固定条带的高度（线数）：垂直滚动时是底部条带（底部工具栏），水平滚动时是最右侧条带
    static func trailingBand(frames: [PixelBuffer], horizontal: Bool, maxLines: Int) -> Int {
        band(frames: frames, horizontal: horizontal, maxLines: maxLines, fromTail: true)
    }

    private static func band(frames: [PixelBuffer], horizontal: Bool,
                             maxLines: Int, fromTail: Bool) -> Int {
        guard frames.count >= 2, maxLines > 0 else { return 0 }
        let lines = horizontal ? frames[0].width : frames[0].height
        let lineLength = horizontal ? frames[0].height : frames[0].width
        guard lines >= 2, lineLength >= 1 else { return 0 }
        // 所有帧的尺寸必须一致，否则没法逐行比
        for frame in frames.dropFirst() where frame.width != frames[0].width || frame.height != frames[0].height {
            return 0
        }

        var band = 0
        for offset in 0..<lines {
            let line = fromTail ? lines - 1 - offset : offset
            guard lineIsStatic(frames: frames, line: line, horizontal: horizontal, lineLength: lineLength) else {
                break
            }
            band += 1
        }
        // 所有帧完全一样（没在滚动）/ 没数到任何固定行 → 没有可用的固定条带
        guard band > 0, band < lines else { return 0 }
        return min(band, maxLines)
    }

    /// 这一条「线」在所有帧里是否逐字节一致（忽略 alpha）
    private static func lineIsStatic(frames: [PixelBuffer], line: Int,
                                     horizontal: Bool, lineLength: Int) -> Bool {
        guard let first = frames.first else { return false }
        let base = lineOffset(of: first, line: line, horizontal: horizontal)
        return first.pixels.withUnsafeBufferPointer { reference in
            for frame in frames.dropFirst() {
                let other = lineOffset(of: frame, line: line, horizontal: horizontal)
                let same = frame.pixels.withUnsafeBufferPointer { candidate -> Bool in
                    for position in 0..<lineLength {
                        let a = base + position * stride(of: first, horizontal: horizontal)
                        let b = other + position * stride(of: frame, horizontal: horizontal)
                        if reference[a] != candidate[b]
                            || reference[a + 1] != candidate[b + 1]
                            || reference[a + 2] != candidate[b + 2] { return false }
                    }
                    return true
                }
                if !same { return false }
            }
            return true
        }
    }

    /// 某条线在 pixels 数组里的起始字节下标
    private static func lineOffset(of buffer: PixelBuffer, line: Int, horizontal: Bool) -> Int {
        // 垂直滚动时「线」是行：换行 +width*4；水平滚动时「线」是列：换列 +4
        horizontal ? line * 4 : line * buffer.width * 4
    }

    /// 沿一条线往前走一个像素的字节步长
    private static func stride(of buffer: PixelBuffer, horizontal: Bool) -> Int {
        // 垂直滚动：沿行 +4；水平滚动：沿列 +width*4
        horizontal ? buffer.width * 4 : 4
    }
}
