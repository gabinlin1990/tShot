import CoreGraphics
import Darwin
import Foundation

/// 画布像素的只读视图（借用像素区，不持有、不复制）：布局与 `PixelBuffer` 一致
///（RGBA8 行优先，第 0 行是图像顶部）。供 `ScrollStitch` / `BlockRegistration` 直接扫描，
/// 这样算法既吃内存里的 `PixelBuffer`（单测），也吃 `CanvasBuffer`（长截图真实画布），零拷贝。
struct CanvasView {
    let base: UnsafePointer<UInt8>
    let width: Int
    let height: Int

    /// 与 `PixelBuffer.pixels` 同形的只读接口：`withUnsafeBufferPointer` 直接把整个像素区包成指针，不拷贝。
    var pixels: Bytes { Bytes(base: base, count: width * height * 4) }

    struct Bytes {
        let base: UnsafePointer<UInt8>
        let count: Int

        func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
            try body(UnsafeBufferPointer(start: base, count: count))
        }
    }

    /// 给零尺寸 / 空缓冲一个合法占位指针（尺寸 0 时算法会先被 guard 拦下，永不读它）
    static let emptyPointer: UnsafePointer<UInt8> = {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        p.initialize(to: 0)
        return UnsafePointer(p)
    }()

    init(base: UnsafePointer<UInt8>, width: Int, height: Int) {
        self.base = base
        self.width = width
        self.height = height
    }

    /// 从内存里的 `PixelBuffer` 借指针（旧 API / 单测用；借用期间 `PixelBuffer` 只读、地址稳定）
    init(pixelBuffer: PixelBuffer) {
        self.width = pixelBuffer.width
        self.height = pixelBuffer.height
        if !pixelBuffer.pixels.isEmpty,
           let base = pixelBuffer.pixels.withUnsafeBufferPointer({ $0.baseAddress }) {
            self.base = base
        } else {
            self.base = CanvasView.emptyPointer
        }
    }
}

/// 长图画布存储（全分辨率 RGBA8，行优先）：按行追加，**不会整幅重分配**。
///
/// 后端：
/// - `.mapped`（默认）：临时文件 + `mmap`。`ftruncate` 到 `maxRows` 长（稀疏，不占实际磁盘），
///   映射地址固定、边写边长；**建完立即 `unlink`**（进程崩了也不留文件）。
///   写进文件页缓存的数据回写后是干净页：不计入物理 footprint，长图再长也不吃内存，
///   长截图结束释放后也不会像 malloc 大块那样留下"不还的页"。
/// - `.memory`（兜底）：`mmap` / 建文件失败，或环境变量 `TSHOT_CANVAS_RAM=1` 时退回 malloc。
///
/// 为什么不用 `[UInt8]` 直接 append：Swift 数组扩容要「旧的 + 新的」并存整幅拷贝，而且实测
/// 释放后 footprint 也不还 —— 1920 宽涨到 30000 行时 footprint 到 453MB（≈内容 2 倍）。
final class CanvasBuffer {
    let width: Int
    let rowBytes: Int
    let maxRows: Int
    private(set) var height: Int = 0

    /// mmap 基址/长度（内存后端为 nil/0）
    private let mappedPointer: UnsafeMutableRawPointer?
    private let mappedBytes: Int
    /// 内存后端指针与已分配行数
    private var memory: UnsafeMutableRawPointer?
    private var memoryCapacityRows: Int = 0

    /// 是否是 mmap 后端（诊断/单测用）
    var isMapped: Bool { mappedPointer != nil }

    /// 兜底/诊断：`TSHOT_CANVAS_RAM=1` 强制走内存后端
    static var forceMemoryBackend: Bool {
        ProcessInfo.processInfo.environment["TSHOT_CANVAS_RAM"] == "1"
    }

    init(width: Int, maxRows: Int) {
        self.width = max(0, width)
        self.rowBytes = self.width * 4
        self.maxRows = max(0, maxRows)
        if !Self.forceMemoryBackend, let map = Self.makeMapping(rowBytes: rowBytes, maxRows: self.maxRows) {
            self.mappedPointer = map.pointer
            self.mappedBytes = map.size
        } else {
            self.mappedPointer = nil
            self.mappedBytes = 0
        }
    }

    deinit {
        if let mappedPointer { munmap(mappedPointer, mappedBytes) }
        if let memory { free(memory) }
    }

    // MARK: - 后端

    private static func makeMapping(rowBytes: Int, maxRows: Int) -> (pointer: UnsafeMutableRawPointer, size: Int)? {
        guard rowBytes > 0, maxRows > 0 else { return nil }
        let (size, overflow) = rowBytes.multipliedReportingOverflow(by: maxRows)
        guard !overflow, size > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-canvas-\(UUID().uuidString).bin")
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        defer { unlink(url.path) }
        guard ftruncate(fd, off_t(size)) == 0 else {
            close(fd)
            return nil
        }
        let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        close(fd)
        guard p != MAP_FAILED, let pointer = p else { return nil }
        return (pointer, size)
    }

    private var writableBase: UnsafeMutablePointer<UInt8>? {
        if let mappedPointer { return mappedPointer.assumingMemoryBound(to: UInt8.self) }
        return memory?.assumingMemoryBound(to: UInt8.self)
    }

    private func ensureWritable(rows: Int) -> Bool {
        if mappedPointer != nil { return rows <= maxRows }
        if rows <= memoryCapacityRows { return true }
        var cap = max(256, memoryCapacityRows)
        while cap < rows { cap = min(maxRows, cap * 2) }
        if cap < rows { cap = rows }
        guard cap > memoryCapacityRows else { return false }
        guard let grown = realloc(memory, cap * rowBytes) else { return false }
        memory = grown
        memoryCapacityRows = cap
        return true
    }

    // MARK: - 读视图

    /// 算法层读的只读视图（不拷贝）
    var view: CanvasView {
        CanvasView(base: writableBase.map { UnsafePointer($0) } ?? CanvasView.emptyPointer,
                   width: width, height: height)
    }

    // MARK: - 追加

    /// 直接追加一行行像素：`count` 必须是 `rowBytes` 的整数倍
    @discardableResult
    func appendRows(_ source: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard rowBytes > 0, count >= 0, count % rowBytes == 0 else { return false }
        let newRows = count / rowBytes
        guard height + newRows <= maxRows else { return false }
        guard ensureWritable(rows: height + newRows), let dst = writableBase else { return false }
        if count > 0 {
            memcpy(dst + height * rowBytes, source, count)
        }
        height += newRows
        if mappedPointer != nil, height > 0 {
            // 让内核尽早把文件页回写（干净页不计 footprint）；异步提示，不阻塞
            msync(UnsafeMutableRawPointer(dst), height * rowBytes, MS_ASYNC)
        }
        return true
    }

    /// 追加整张 `PixelBuffer`（必须同宽；首帧 / 罕见方向重建时用）
    @discardableResult
    func append(_ buffer: PixelBuffer) -> Bool {
        guard buffer.width == width, buffer.height > 0, !buffer.pixels.isEmpty else { return false }
        return buffer.pixels.withUnsafeBufferPointer { appendRows($0.baseAddress!, count: $0.count) }
    }

    /// 追加整张帧视图（长截图用 mmap 帧缓冲时走这里，零拷贝）
    @discardableResult
    func append(_ frame: CanvasView) -> Bool {
        guard frame.width == width, frame.height > 0, frame.height <= maxRows else { return false }
        return appendRows(frame.base, count: frame.height * rowBytes)
    }

    /// 丢掉画布末尾若干行（只用于首帧发现底部固定条带后去掉误收进去的底栏；之后的重写从新高度开始）
    @discardableResult
    func dropTrailingRows(_ count: Int) -> Bool {
        guard count > 0, count <= height else { return false }
        height -= count
        return true
    }

    /// 向下滚就地追加：把 `frame` 内容区底部 `newLines` 行（或按 `crossShift` 对齐后）写到画布尾部。
    /// `trailingBand` = 帧底部固定条带高度（如底部工具栏）：新内容在该条带上方，追加时从
    /// `[frameHeight - trailingBand - newLines, frameHeight - trailingBand)` 取行，底栏绝不拼进长图。
    @discardableResult
    func appendDown(frame: PixelBuffer, newLines: Int, crossShift: Int = 0,
                    trailingBand: Int = 0) -> Bool {
        return frame.pixels.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return false }
            return appendDown(frameBase: base, frameWidth: frame.width, frameHeight: frame.height,
                              newLines: newLines, crossShift: crossShift, trailingBand: trailingBand)
        }
    }

    /// 向下滚就地追加（帧视图版：长截图 mmap 帧缓冲零拷贝）
    @discardableResult
    func appendDown(frame: CanvasView, newLines: Int, crossShift: Int = 0,
                    trailingBand: Int = 0) -> Bool {
        return appendDown(frameBase: frame.base, frameWidth: frame.width, frameHeight: frame.height,
                          newLines: newLines, crossShift: crossShift, trailingBand: trailingBand)
    }

    private func appendDown(frameBase: UnsafePointer<UInt8>, frameWidth: Int, frameHeight: Int,
                            newLines: Int, crossShift: Int, trailingBand: Int) -> Bool {
        guard frameWidth == width, newLines > 0, height + newLines <= maxRows,
              trailingBand >= 0, trailingBand < frameHeight else { return false }
        let contentEndRow = frameHeight - trailingBand
        guard newLines <= contentEndRow else { return false }
        let firstFrameRow = contentEndRow - newLines
        let newBytes = newLines * rowBytes
        if crossShift == 0 {
            return appendRows(frameBase + firstFrameRow * rowBytes, count: newBytes)
        }
        // 有横向偏移：逐行按画布列对齐后再追加
        guard ensureWritable(rows: height + newLines), let dst = writableBase else { return false }
        let dstBase = dst + height * rowBytes
        for r in 0..<newLines {
            let srcRow = (firstFrameRow + r) * rowBytes
            let dstRow = r * rowBytes
            for x in 0..<width {
                let sx = max(0, min(width - 1, x + crossShift))
                let si = srcRow + sx * 4
                let di = dstRow + x * 4
                dstBase[di] = frameBase[si]
                dstBase[di + 1] = frameBase[si + 1]
                dstBase[di + 2] = frameBase[si + 2]
                dstBase[di + 3] = frameBase[si + 3]
            }
        }
        height += newLines
        if mappedPointer != nil {
            msync(UnsafeMutableRawPointer(dst), height * rowBytes, MS_ASYNC)
        }
        return true
    }

    /// 覆盖写入一张 CGImage（长截图抓帧用：把新帧画进复用的 mmap 帧缓冲，不再每帧 malloc 10MB）。
    /// 尺寸必须与缓冲一致（宽 == width、高 <= maxRows）；写完重置 height = 图像高。
    @discardableResult
    func replace(with image: CGImage) -> Bool {
        guard width > 0, image.width == width, image.height > 0, image.height <= maxRows,
              let base = writableBase else { return false }
        height = image.height
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        if mappedPointer != nil {
            msync(UnsafeMutableRawPointer(base), height * rowBytes, MS_ASYNC)
        }
        return true
    }

    /// 与另一块同尺寸画布/帧缓冲逐字节比较（长截图帧去重用）
    func matches(_ other: CanvasBuffer) -> Bool {
        guard width == other.width, height == other.height else { return false }
        let count = height * rowBytes
        if count == 0 { return true }
        guard let a = writableBase, let b = other.writableBase else { return false }
        return memcmp(UnsafeRawPointer(a), UnsafeRawPointer(b), count) == 0
    }

    // MARK: - 导出 / 预览 / 相等比较

    /// 整幅像素拷出来（罕见方向重建 / 单测对比用；日常路径不要调）
    func toPixelBuffer() -> PixelBuffer {
        let count = height * rowBytes
        var pixels = [UInt8](repeating: 0, count: count)
        if count > 0, let base = writableBase {
            pixels.withUnsafeMutableBytes { _ = memcpy($0.baseAddress!, base, count) }
        }
        return PixelBuffer(width: width, height: height, pixels: pixels)
    }

    /// 与一张 `PixelBuffer` 逐字节比较（单测 / 等值断言用）
    func equals(_ other: PixelBuffer) -> Bool {
        guard other.width == width, other.height == height else { return false }
        let count = height * rowBytes
        guard count > 0, let base = writableBase else { return other.pixels.isEmpty }
        guard other.pixels.count == count else { return false }
        return other.pixels.withUnsafeBufferPointer { buf in
            memcmp(UnsafeRawPointer(base), UnsafeRawPointer(buf.baseAddress!), count) == 0
        }
    }

    /// 像素缓冲 → CGImage（最终产出长图时用）。**零拷贝**：provider 直接借映射内存，
    /// 并 retain 自己直到 CGImage 释放（所以 `finish()` 清掉会话后图像仍可安全编码读取）。
    func makeCGImage() -> CGImage? {
        guard width > 0, height > 0, let base = writableBase else { return nil }
        let count = height * rowBytes
        let info = Unmanaged.passRetained(self).toOpaque()
        guard let provider = CGDataProvider(
            dataInfo: info,
            data: UnsafeRawPointer(base),
            size: count,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<CanvasBuffer>.fromOpaque(info).release()
            }
        ) else {
            Unmanaged<CanvasBuffer>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// 缩略预览图（长截图左侧预览面板用）：按面板视口实际像素尺寸出图，清晰度对齐视口。
    /// - 宽固定 `pixelWidth`（面板视口宽 × 屏幕缩放），不再按「最长边」压 —— 细长画布之前会被压成
    ///   几十像素宽再拉满 240pt 视口，糊成一片；
    /// - 高度最多 `pixelWidth * viewportAspect`（视口高）：画布比视口高时**只输出最底部这一段**
    ///   （预览贴底显示最新拼上的内容），画布比视口矮时输出整张缩略；
    /// - 最近邻抽样，不拷整幅画布，内存 ≈ 一块视口（约 1MB）。
    func makePreviewCGImage(pixelWidth: Int = 480, viewportAspect: CGFloat = 1) -> CGImage? {
        guard width > 0, height > 0, pixelWidth > 0, viewportAspect > 0, let base = writableBase else { return nil }
        let outW = pixelWidth
        let scale = Double(outW) / Double(width)
        let fullOutH = max(1, Int((Double(height) * scale).rounded()))
        let maxOutH = max(1, Int((Double(outW) * Double(viewportAspect)).rounded()))
        let outH = min(fullOutH, maxOutH)
        // 画布比视口高：输出的是整张缩略图的底部 outH 行（源像素起始位置按比例倒推）
        let srcTop: Double = outH == fullOutH
            ? 0
            : max(0, Double(height) - Double(outH) * Double(height) / Double(fullOutH))
        var out = [UInt8](repeating: 0, count: outW * outH * 4)
        // 最近邻采样：列偏移只算一次，内层用原始指针 4 字节整像素搬运（无数组边界检查）
        let srcColumns = (0..<outW).map { min(width - 1, $0 * width / outW) * 4 }
        let srcBase = UnsafeRawPointer(base)
        out.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            for y in 0..<outH {
                let sy = min(height - 1, max(0, Int(srcTop + Double(y) * Double(height) / Double(fullOutH))))
                let srcRow = srcBase + sy * rowBytes
                let dstRow = dstBase + y * outW * 4
                for x in 0..<outW {
                    let pixel = srcRow.loadUnaligned(fromByteOffset: srcColumns[x], as: UInt32.self)
                    dstRow.storeBytes(of: pixel, toByteOffset: x * 4, as: UInt32.self)
                }
            }
        }
        return PixelBuffer(width: outW, height: outH, pixels: out).makeCGImage()
    }
}

/// 单测友好：`session.canvas == 某张 PixelBuffer`
func == (lhs: CanvasBuffer?, rhs: PixelBuffer?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (left?, right?): return left.equals(right)
    default: return false
    }
}
