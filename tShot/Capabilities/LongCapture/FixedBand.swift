import Foundation

/// 一帧的「按线指纹」：只保存每行/每列除 alpha 外（R,G,B）的 64 位哈希。
/// 固定元素条带检测只需要判断「同一位置的多帧是否逐像素一致」，
/// 会话不必把最近几帧完整像素（每帧十几~几十 MB）都留在内存里 —— 每帧指纹只有几十 KB。
/// 完整原图只留控制器手里的「上一帧」（去重 / 位移估计用）。
struct FrameLineSignature: Equatable {
    let width: Int
    let height: Int
    /// 每行指纹（垂直滚动检测用）
    let rowHashes: [UInt64]
    /// 每行整行是否同一颜色（纯色空白行：逐帧一致但不算固定条带内容）
    let rowUniform: [Bool]
    /// 每列指纹（水平滚动检测用）；不需要水平方向时传 nil，不计算也不占内存
    let columnHashes: [UInt64]?
    /// 每列整列是否同一颜色（纯色空白列）
    let columnUniform: [Bool]?

    init?(frame: PixelBuffer, includeColumns: Bool) {
        let w = frame.width
        let h = frame.height
        guard w > 0, h > 0, frame.pixels.count == w * h * 4 else { return nil }
        self.width = w
        self.height = h
        let rows = frame.pixels.withUnsafeBufferPointer { buf in
            Self.rowLines(base: buf.baseAddress!, width: w, height: h)
        }
        self.rowHashes = rows.hashes
        self.rowUniform = rows.uniform
        if includeColumns {
            let columns = frame.pixels.withUnsafeBufferPointer { buf in
                Self.columnLines(base: buf.baseAddress!, width: w, height: h)
            }
            self.columnHashes = columns.hashes
            self.columnUniform = columns.uniform
        } else {
            self.columnHashes = nil
            self.columnUniform = nil
        }
    }

    /// 帧视图入口（长截图抓帧用 mmap 帧缓冲时走这里，不拷像素）
    init?(view: CanvasView, includeColumns: Bool) {
        let w = view.width
        let h = view.height
        guard w > 0, h > 0 else { return nil }
        self.width = w
        self.height = h
        let rows = Self.rowLines(base: view.base, width: w, height: h)
        self.rowHashes = rows.hashes
        self.rowUniform = rows.uniform
        if includeColumns {
            let columns = Self.columnLines(base: view.base, width: w, height: h)
            self.columnHashes = columns.hashes
            self.columnUniform = columns.uniform
        } else {
            self.columnHashes = nil
            self.columnUniform = nil
        }
    }

    // MARK: - 指纹计算（FNV-1a 变体：每个像素把 R,G,B 三个字节并成一个数参与混合，忽略 alpha）

    private static let basis: UInt64 = 0xcbf29ce484222325
    private static let prime: UInt64 = 0x100000001b3

    @inline(__always)
    private static func rgb(_ base: UnsafePointer<UInt8>, _ index: Int) -> UInt32 {
        UInt32(base[index])
            | (UInt32(base[index + 1]) << 8)
            | (UInt32(base[index + 2]) << 16)
    }

    private static func rowLines(base: UnsafePointer<UInt8>, width: Int, height: Int)
        -> (hashes: [UInt64], uniform: [Bool]) {
        var out = [UInt64](repeating: 0, count: height)
        var uniform = [Bool](repeating: true, count: height)
        let rowBytes = width * 4
        for y in 0..<height {
            var hash = basis
            var firstRGB: UInt32 = 0
            var constant = true
            let rowStart = y * rowBytes
            var offset = 0
            while offset < rowBytes {
                let value = rgb(base, rowStart + offset)
                if offset == 0 {
                    firstRGB = value
                } else if value != firstRGB {
                    constant = false
                }
                hash = (hash ^ UInt64(value)) &* prime
                offset += 4
            }
            out[y] = hash
            uniform[y] = constant
        }
        return (out, uniform)
    }

    private static func columnLines(base: UnsafePointer<UInt8>, width: Int, height: Int)
        -> (hashes: [UInt64], uniform: [Bool]) {
        var out = [UInt64](repeating: 0, count: width)
        var uniform = [Bool](repeating: true, count: width)
        let rowBytes = width * 4
        for x in 0..<width {
            var hash = basis
            var firstRGB: UInt32 = 0
            var constant = true
            var row = base + x * 4
            for y in 0..<height {
                let value = rgb(row, 0)
                if y == 0 {
                    firstRGB = value
                } else if value != firstRGB {
                    constant = false
                }
                hash = (hash ^ UInt64(value)) &* prime
                row += rowBytes
            }
            out[x] = hash
            uniform[x] = constant
        }
        return (out, uniform)
    }
}

/// 固定元素（吸顶栏 / 悬浮按钮 / 底部工具栏）条带检测（纯函数，不依赖系统框架，可单测）。
///
/// 背景：长截图时页面上常常有「不管怎么滚都在屏幕同一位置」的条带（吸顶导航栏、底部工具条）。
/// 它们每一帧都一模一样，会让拼接算法误判（探针比到固定内容上）甚至把固定条带重复拼进长图（重影）。
///
/// 判定规则（只看连续几帧的像素，不需要知道页面结构）：
/// 1. 从首侧（或尾侧）往中间数，数出「在所有帧里逐像素一致」的连续条带高度 h；
/// 2. h 之后的下一行在某一帧里不一样 → 说明内容确实在滚动（整屏都没动的情况返回 0）；
/// 3. h 达到整帧高度（所有帧完全一样）→ 没在滚，返回 0；h 超过 maxLines → 截到 maxLines；
/// 4. 条带里至少得有一条「有内容」的线（不是纯色空白）：整段纯色页边距 / 空白背景逐帧一致，
///    但没有可比对的纹理，不算固定条带。空白 + 真内容混在一起的条带按有内容算。
enum FixedBandDetector {

    /// 首侧固定条带的高度（线数）：垂直滚动时是顶部条带（吸顶栏），水平滚动时是最左侧条带
    /// - Parameters:
    ///   - frames: 最近的几帧选区画面（至少 2 帧；尺寸需一致，否则返回 0）
    ///   - horizontal: true = 水平滚动（条带是列），false = 垂直滚动（条带是行）
    ///   - maxLines: 允许的最大条带高度（一般取帧长的一半：再高就没有可比对的内容了）
    static func leadingBand(frames: [PixelBuffer], horizontal: Bool, maxLines: Int) -> Int {
        let signatures = frames.compactMap { FrameLineSignature(frame: $0, includeColumns: horizontal) }
        guard signatures.count == frames.count else { return 0 }
        return leadingBand(signatures: signatures, horizontal: horizontal, maxLines: maxLines)
    }

    /// 尾侧固定条带的高度（线数）：垂直滚动时是底部条带（底部工具栏），水平滚动时是最右侧条带
    static func trailingBand(frames: [PixelBuffer], horizontal: Bool, maxLines: Int) -> Int {
        let signatures = frames.compactMap { FrameLineSignature(frame: $0, includeColumns: horizontal) }
        guard signatures.count == frames.count else { return 0 }
        return trailingBand(signatures: signatures, horizontal: horizontal, maxLines: maxLines)
    }

    /// 指纹版（会话用，不保留整帧像素）：判定规则与 `PixelBuffer` 版完全一致
    static func leadingBand(signatures: [FrameLineSignature], horizontal: Bool, maxLines: Int) -> Int {
        band(signatures: signatures, horizontal: horizontal, maxLines: maxLines, fromTail: false)
    }

    static func trailingBand(signatures: [FrameLineSignature], horizontal: Bool, maxLines: Int) -> Int {
        band(signatures: signatures, horizontal: horizontal, maxLines: maxLines, fromTail: true)
    }

    private static func band(signatures: [FrameLineSignature], horizontal: Bool,
                             maxLines: Int, fromTail: Bool) -> Int {
        guard signatures.count >= 2, maxLines > 0 else { return 0 }
        let first = signatures[0]
        let lines = horizontal ? first.width : first.height
        let lineLength = horizontal ? first.height : first.width
        guard lines >= 2, lineLength >= 1 else { return 0 }
        // 所有帧的尺寸必须一致，否则没法逐行比
        for signature in signatures.dropFirst()
        where signature.width != first.width || signature.height != first.height {
            return 0
        }
        let hashLists = signatures.map { horizontal ? ($0.columnHashes ?? []) : $0.rowHashes }
        guard hashLists.allSatisfy({ $0.count == lines }) else { return 0 }

        var band = 0
        for offset in 0..<lines {
            let line = fromTail ? lines - 1 - offset : offset
            let reference = hashLists[0][line]
            var isStatic = true
            for hashes in hashLists.dropFirst() where hashes[line] != reference {
                isStatic = false
                break
            }
            if !isStatic { break }
            band += 1
        }
        // 所有帧完全一样（没在滚动）/ 没数到任何固定行 → 没有可用的固定条带
        guard band > 0, band < lines else { return 0 }
        let effective = min(band, maxLines)
        // 条带范围内至少一条线在参考帧里不是纯色（有真实内容可比对）；整段纯空白不算固定条带
        let uniform = horizontal ? (first.columnUniform ?? []) : first.rowUniform
        guard uniform.count == lines else { return effective }
        let range = fromTail ? (lines - effective)..<lines : 0..<effective
        guard range.contains(where: { !uniform[$0] }) else { return 0 }
        return effective
    }
}
