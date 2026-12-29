import CoreGraphics
import Darwin
import Foundation

/// 画布像素的只读视图（借用像素区，不持有、不复制）：布局与 `PixelBuffer` 一致
///（RGBA8 行优先，第 0 行是图像顶部）。供 `ScrollStitch` / `BlockRegistration` 直接扫描，
/// 这样算法既吃内存里的 `PixelBuffer`（单测），也吃 `CanvasBuffer`（长截图真实画布），零拷贝。
///
/// 安全前提：`base` 只是借用指针，不持有底层存储。只在底层 `PixelBuffer` / `CanvasBuffer`
/// 存活且不被改写（`CanvasBuffer` 导出快照后会写时复制换存储，原型指针仅在原存储存活期内有效）
/// 的作用域里临时使用；不要长期保存 `CanvasView` 跨帧 / 跨线程 / 跨改写使用。
struct CanvasView {
    let base: UnsafePointer<UInt8>
    let width: Int
    let height: Int
    /// 像素色彩空间（画布 / 帧缓冲自带的色域；单测直接构造的借用视图不关心时 nil = 未知 / 按 DeviceRGB 处理）
    let colorSpace: CGColorSpace?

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

    init(base: UnsafePointer<UInt8>, width: Int, height: Int, colorSpace: CGColorSpace? = nil) {
        self.base = base
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
    }

    /// 从内存里的 `PixelBuffer` 借指针（旧 API / 单测用；借用期间 `PixelBuffer` 只读、地址稳定）。
    /// 注意：指针只在当前借用作用域有效，调用方必须保证 `pixelBuffer` 在使用期间不被改写 / 释放，
    /// 且得到的 `CanvasView` 不长期持有（Swift `withUnsafeBufferPointer` 的指针不保证跨闭包有效）。
    init(pixelBuffer: PixelBuffer) {
        self.width = pixelBuffer.width
        self.height = pixelBuffer.height
        self.colorSpace = pixelBuffer.colorSpace
        if !pixelBuffer.pixels.isEmpty,
           let base = pixelBuffer.pixels.withUnsafeBufferPointer({ $0.baseAddress }) {
            self.base = base
        } else {
            self.base = CanvasView.emptyPointer
        }
    }
}

/// 画布底层像素存储（mmap 映射 / 堆内存）。由 `CanvasBuffer` 持有，导出快照时通过 ARC
/// 交给 `CGDataProvider` 共享持有；`CanvasBuffer` 在共享后首次写入前会克隆新存储（写时复制），
/// 因此已导出的 `CGImage` 指向的内存不会被后续 append / memmove / realloc 改写或释放。
private final class CanvasStorage {
    var pointer: UnsafeMutableRawPointer
    var byteCapacity: Int
    var rowCapacity: Int
    let isMapped: Bool
    /// 已被 `makeCGImage()` 借给 `CGDataProvider`（之后写入前必须克隆）
    var isShared = false

    init(pointer: UnsafeMutableRawPointer, byteCapacity: Int, rowCapacity: Int, isMapped: Bool) {
        self.pointer = pointer
        self.byteCapacity = byteCapacity
        self.rowCapacity = rowCapacity
        self.isMapped = isMapped
    }

    deinit {
        if isMapped {
            munmap(pointer, byteCapacity)
        } else {
            free(pointer)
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
    /// 画布像素的色彩空间（`replace(with:)` 的绘制上下文与 `makeCGImage()` 导出的色域都用它）。
    /// 默认 `DeviceRGB`（旧行为）；长截图 / 帧缓冲传入源图的 RGB 色彩空间（P3 屏保持 P3）。
    let colorSpace: CGColorSpace
    /// 位图布局（`makeRenderContext()` 的像素布局与 `makeCGImage()` 导出的 `CGImage.bitmapInfo`）。
    /// 默认 RGBA8 预乘（与画布 / 旧 `CGContext(data: nil, ..., bitmapInfo: premultipliedLast)` 一致）；
    /// 非默认布局只用于一次性渲染输出（如 `CGImageCompactCopy` 的 BGRA 预乘拷贝），
    /// 不要用它走按 RGBA 解释像素的追加 / 算法接口。
    let bitmapInfo: CGBitmapInfo
    static let defaultBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    private(set) var height: Int = 0
    /// 活动画布在底层映射里的起始行（占位/预留头部用）：默认 0（向下滚动尾部追加），
    /// 向上滚动准备后放到映射末尾留出头部的预备空间（`prepareUpward`），之后从前端插入
    private(set) var startRow: Int = 0

    /// 底层像素存储（映射或内存；nil = 内存后端尚未分配）。导出快照时与 CGImage 共享，
    /// 写入前写时复制，见 `CanvasStorage`。
    private var storage: CanvasStorage?
    /// 向上插入时暂存旧吸顶栏行（每帧复用，避免反复分配）
    private var headerScratch: [UInt8] = []

    /// 是否是 mmap 后端（诊断/单测用）
    var isMapped: Bool { storage?.isMapped ?? false }

    /// 兜底/诊断：`TSHOT_CANVAS_RAM=1` 强制走内存后端。
    /// 纯函数（显式传 environment，测试用；Release 同样保留供单测）。
    static func forceMemoryBackend(environment: [String: String]) -> Bool {
        environment["TSHOT_CANVAS_RAM"] == "1"
    }

    /// 生产读取入口：Release 不读进程环境变量（调试开关被编译剔除），恒走默认 mmap 后端
    static var forceMemoryBackend: Bool {
#if DEBUG
        forceMemoryBackend(environment: ProcessInfo.processInfo.environment)
#else
        false
#endif
    }

    init(width: Int, maxRows: Int, forceMemory: Bool = CanvasBuffer.forceMemoryBackend,
         colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
         bitmapInfo: CGBitmapInfo = CanvasBuffer.defaultBitmapInfo) {
        self.width = max(0, width)
        self.rowBytes = self.width * 4
        self.maxRows = max(0, maxRows)
        self.colorSpace = colorSpace
        self.bitmapInfo = bitmapInfo
        if !forceMemory, let map = Self.makeMapping(rowBytes: rowBytes, maxRows: self.maxRows) {
            self.storage = CanvasStorage(pointer: map.pointer, byteCapacity: map.size,
                                         rowCapacity: self.maxRows, isMapped: true)
        } else {
            self.storage = nil
        }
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
        storage?.pointer.assumingMemoryBound(to: UInt8.self)
    }

    /// 活动画布首行（含 startRow 偏移）
    private var activeBase: UnsafeMutablePointer<UInt8>? {
        guard let base = writableBase else { return nil }
        return base.advanced(by: startRow * rowBytes)
    }

    private func flushActive() {
        guard let storage, storage.isMapped, storage.byteCapacity > 0, height > 0 else { return }
        let mappedPointer = storage.pointer
        let mappedBytes = storage.byteCapacity
        let byteOffset = startRow * rowBytes
        let page = Int(getpagesize())
        let alignedOffset = byteOffset - (byteOffset % page)
        let lead = byteOffset - alignedOffset
        let length = min(mappedBytes - alignedOffset, lead + height * rowBytes)
        guard length > 0 else { return }
        // 让内核尽早把文件页回写（干净页不计 footprint）；异步提示，不阻塞
        msync(mappedPointer.advanced(by: alignedOffset), length, MS_ASYNC)
    }

    /// 写时复制：当前存储若已被导出快照共享，克隆一份新存储后再写。
    /// 克隆只复制当前活动内容（保留 `startRow` 布局），旧存储继续由 CGImage 的 provider 持有。
    private func ensureUniqueStorage() -> Bool {
        guard let current = storage, current.isShared else { return true }
        guard startRow >= 0, height >= 0, startRow + height <= current.rowCapacity else { return false }
        let newStorage: CanvasStorage
        if current.isMapped {
            guard let map = Self.makeMapping(rowBytes: rowBytes, maxRows: maxRows) else { return false }
            newStorage = CanvasStorage(pointer: map.pointer, byteCapacity: map.size,
                                       rowCapacity: maxRows, isMapped: true)
        } else {
            let neededRows = max(1, max(current.rowCapacity, startRow + height))
            let (bytes, overflow) = neededRows.multipliedReportingOverflow(by: rowBytes)
            guard !overflow, bytes > 0, let raw = malloc(bytes) else { return false }
            newStorage = CanvasStorage(pointer: raw, byteCapacity: bytes,
                                       rowCapacity: neededRows, isMapped: false)
        }
        let (byteCount, overflow) = (startRow + height).multipliedReportingOverflow(by: rowBytes)
        guard !overflow, byteCount <= newStorage.byteCapacity else { return false }
        if height > 0 {
            let offset = startRow * rowBytes
            memcpy(newStorage.pointer.advanced(by: offset), current.pointer.advanced(by: offset),
                   height * rowBytes)
        }
        storage = newStorage
        return true
    }

    private func ensureWritable(rows: Int) -> Bool {
        guard rows >= 0, rows <= maxRows else { return false }
        if rows == 0 { return true }
        guard ensureUniqueStorage() else { return false }
        if let storage, storage.isMapped { return true }
        if let storage, rows <= storage.rowCapacity { return true }
        let currentCapacity = storage?.rowCapacity ?? 0
        var cap = min(maxRows, max(256, currentCapacity))
        while cap < rows {
            let doubled = cap.multipliedReportingOverflow(by: 2)
            if doubled.overflow { cap = maxRows; break }
            let grown = min(maxRows, doubled.partialValue)
            guard grown > cap else { return false }
            cap = grown
        }
        guard cap >= rows else { return false }
        let (bytes, overflow) = cap.multipliedReportingOverflow(by: rowBytes)
        guard !overflow, bytes > 0 else { return false }
        if let storage {
            guard let grown = realloc(storage.pointer, bytes) else { return false }
            storage.pointer = grown
            storage.byteCapacity = bytes
            storage.rowCapacity = cap
        } else {
            guard let raw = malloc(bytes) else { return false }
            storage = CanvasStorage(pointer: raw, byteCapacity: bytes,
                                    rowCapacity: cap, isMapped: false)
        }
        return true
    }

    // MARK: - 读视图

    /// 算法层读的只读视图（不拷贝；从活动首行 `startRow` 开始）
    var view: CanvasView {
        CanvasView(base: activeBase.map { UnsafePointer($0) } ?? CanvasView.emptyPointer,
                   width: width, height: height, colorSpace: colorSpace)
    }

    // MARK: - 追加

    /// 直接追加一行行像素：`count` 必须是 `rowBytes` 的整数倍
    @discardableResult
    func appendRows(_ source: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard rowBytes > 0, count >= 0, count % rowBytes == 0 else { return false }
        let newRows = count / rowBytes
        guard startRow + height + newRows <= maxRows else { return false }
        guard ensureWritable(rows: startRow + height + newRows), let storage = writableBase else { return false }
        if count > 0 {
            memcpy(storage + (startRow + height) * rowBytes, source, count)
        }
        height += newRows
        flushActive()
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

    /// 向上滚动前把现有内容挪到映射末尾，留出头部空间供 `appendUp` 向前插新内容（只搬一次内容，之后不再整幅移动）
    @discardableResult
    func prepareUpward() -> Bool {
        guard rowBytes > 0, height > 0, height <= maxRows else { return false }
        let targetStart = maxRows - height
        if targetStart == startRow { return true }
        guard ensureWritable(rows: maxRows), let storage = writableBase else { return false }
        let source = storage + startRow * rowBytes
        let destination = storage + targetStart * rowBytes
        if source != destination {
            memmove(destination, source, height * rowBytes)
        }
        startRow = targetStart
        flushActive()
        return true
    }

    /// 向上滚（内容下移，新内容从顶部进）：把 `frame` 内容区顶部 `newLines` 行插到画布吸顶栏之后。
    /// - Parameters:
    ///   - topBand: 帧顶部固定条带（吸顶栏）高度：新内容从 `[topBand, topBand + newLines)` 取；
    ///     画布最顶部的吸顶栏行保持一份，只随插入整体往前挪（搬 `topBand` 行，不搬正文）
    ///   - trailingBand: 帧底部固定条带高度（底栏不参与内容/配准）
    /// - 画布逻辑顺序始终是 `[吸顶栏][最新顶部内容][旧内容...]`，`startRow` 只往前移 `newLines` 行
    @discardableResult
    func appendUp(frame: CanvasView, newLines: Int, topBand: Int = 0, trailingBand: Int = 0,
                  crossShift: Int = 0) -> Bool {
        guard frame.width == width, newLines > 0, height + newLines <= maxRows,
              topBand >= 0, trailingBand >= 0, trailingBand < frame.height,
              topBand <= height,
              topBand + newLines <= frame.height - trailingBand,
              startRow >= newLines,
              startRow + topBand + newLines <= maxRows else { return false }
        // 写入前确保存储可写且未与导出快照共享（写时复制）
        guard ensureWritable(rows: startRow + height) else { return false }
        guard let storage = writableBase else { return false }
        let oldStart = startRow
        let headerBytes = topBand * rowBytes
        if headerBytes > 0 {
            if headerScratch.count != headerBytes {
                headerScratch = [UInt8](repeating: 0, count: headerBytes)
            }
            headerScratch.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, storage + oldStart * rowBytes, headerBytes)
            }
        }
        let newStart = oldStart - newLines
        let newContentStart = newStart + topBand
        let frameContentStart = frame.base + topBand * rowBytes
        if crossShift == 0 {
            memcpy(storage + newContentStart * rowBytes, frameContentStart, newLines * rowBytes)
        } else {
            for row in 0..<newLines {
                let srcRow = frameContentStart + row * rowBytes
                let dstRow = storage + (newContentStart + row) * rowBytes
                for x in 0..<width {
                    let sx = max(0, min(width - 1, x + crossShift))
                    let si = sx * 4
                    let di = x * 4
                    dstRow[di] = srcRow[si]
                    dstRow[di + 1] = srcRow[si + 1]
                    dstRow[di + 2] = srcRow[si + 2]
                    dstRow[di + 3] = srcRow[si + 3]
                }
            }
        }
        if headerBytes > 0 {
            headerScratch.withUnsafeBytes { src in
                guard let srcBase = src.baseAddress else { return }
                memcpy(storage + newStart * rowBytes, srcBase, headerBytes)
            }
        }
        startRow = newStart
        height += newLines
        flushActive()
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
        guard frameWidth == width, newLines > 0, startRow + height + newLines <= maxRows,
              trailingBand >= 0, trailingBand < frameHeight else { return false }
        let contentEndRow = frameHeight - trailingBand
        guard newLines <= contentEndRow else { return false }
        let firstFrameRow = contentEndRow - newLines
        let newBytes = newLines * rowBytes
        if crossShift == 0 {
            return appendRows(frameBase + firstFrameRow * rowBytes, count: newBytes)
        }
        // 有横向偏移：逐行按画布列对齐后再追加
        guard ensureWritable(rows: startRow + height + newLines), let storage = writableBase else { return false }
        let dstBase = storage + (startRow + height) * rowBytes
        for r in 0..<newLines {
            let srcRow = frameBase + (firstFrameRow + r) * rowBytes
            let dstRow = dstBase + r * rowBytes
            for x in 0..<width {
                let sx = max(0, min(width - 1, x + crossShift))
                let si = sx * 4
                let di = x * 4
                dstRow[di] = srcRow[si]
                dstRow[di + 1] = srcRow[si + 1]
                dstRow[di + 2] = srcRow[si + 2]
                dstRow[di + 3] = srcRow[si + 3]
            }
        }
        height += newLines
        flushActive()
        return true
    }

    /// 用转置后的像素覆盖写入（水平滚帧 → 内部纵向管线）：源视图裁掉顶部 `topBand` / 底部 `bottomBand` 行后转置，
    /// 目标宽 = 源内容高、目标高 = 源宽；映射 `dst[row = 源列 x][col = 源内容行 y - topBand] = source[y][x]`。
    /// 要求 `width == source.height - topBand - bottomBand` 且 `source.width <= maxRows`。
    @discardableResult
    func replaceTransposed(with source: CanvasView, topBand: Int, bottomBand: Int) -> Bool {
        guard width > 0, rowBytes > 0, source.width > 0, source.height > 0,
              topBand >= 0, bottomBand >= 0, topBand + bottomBand < source.height,
              source.height - topBand - bottomBand == width,
              source.width <= maxRows else { return false }
        // 先确保可写（写时复制克隆会用旧 startRow 拷内容），再重置 startRow
        guard ensureWritable(rows: source.width), let storage = writableBase else { return false }
        startRow = 0
        let sourceRowBytes = source.width * 4
        let sourceRows = source.height - topBand - bottomBand
        for y in 0..<sourceRows {
            let sourceRow = source.base + (topBand + y) * sourceRowBytes
            for x in 0..<source.width {
                let src = sourceRow + x * 4
                let dst = storage + x * rowBytes + y * 4
                dst[0] = src[0]
                dst[1] = src[1]
                dst[2] = src[2]
                dst[3] = src[3]
            }
        }
        height = source.width
        flushActive()
        return true
    }

    /// 把内部转置画布输出回原方向（水平滚导出用；写到独立的 mmap 画布再零拷贝导出，
    /// 不再额外申请一整幅堆数组，输出尺寸乘法溢出时直接返回 nil）
    func makeTransposedCGImage() -> CGImage? {
        guard width > 0, height > 0, let base = activeBase else { return nil }
        let outW = height
        let outH = width
        let (outRowBytes, rowOverflow) = outW.multipliedReportingOverflow(by: 4)
        let (outBytes, byteOverflow) = outRowBytes.multipliedReportingOverflow(by: outH)
        guard !rowOverflow, !byteOverflow, outBytes > 0 else { return nil }
        // 输出走同款 CanvasBuffer 后端（mmap 临时文件；环境变量强制内存后端时退化 malloc）
        let output = CanvasBuffer(width: outW, maxRows: outH, colorSpace: colorSpace)
        guard output.width == outW, output.rowBytes == outRowBytes,
              output.ensureWritable(rows: outH), let dstBase = output.writableBase else { return nil }
        for row in 0..<height {
            let sourceRow = base + row * rowBytes
            // 内部 row = 原图 x 列；写到原图第 y 行第 x 列
            for col in 0..<width {
                let src = sourceRow + col * 4
                let dstIndex = (col * outW + row) * 4
                dstBase[dstIndex] = src[0]
                dstBase[dstIndex + 1] = src[1]
                dstBase[dstIndex + 2] = src[2]
                dstBase[dstIndex + 3] = src[3]
            }
        }
        output.height = outH
        output.flushActive()
        return output.makeCGImage()
    }

    /// 一次性输出位图（导出渲染用）：把整块画布（0 行起、`maxRows` 行高）当作一张 RGBA8 预乘位图的画布，
    /// 返回建在画布存储上的 `CGContext`（像素布局与 `PixelBuffer` / `makeCGImage` 一致，色域 = `colorSpace`）。
    /// 画完调 `finishRender()` 再 `makeCGImage()` 零拷贝导出。mmap 后端下像素是文件映射页：不走堆分配，
    /// 渲染 4K 导出图不再在 phys_footprint 里多出 31.7MB，释放后也不留 Malloc Large 块。
    /// 空画布（还没写入任何内容）才可调用；否则返回 nil。调用方之后就不要再往这块画布写别的。
    func makeRenderContext() -> CGContext? {
        guard rowBytes > 0, maxRows > 0, height == 0, startRow == 0 else { return nil }
        guard ensureWritable(rows: maxRows), let base = writableBase else { return nil }
        return CGContext(
            data: base,
            width: width,
            height: maxRows,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        )
    }

    /// 一次性整幅渲染输出（合成 / 裁剪遮罩 / 拼接 / 壁纸底板 / 紧致拷贝用）：
    /// 像素放进 mmap 画布，`makeRenderContext()` 建画布上的 `CGContext` 交给 `draw` 画，
    /// `finishRender()` 后 `makeCGImage()` 零拷贝导出 —— 4K 一张约 31.7MB 不进堆 / phys_footprint，
    /// 图释放后也不留 Malloc Large 块。
    /// 建不出映射（极端尺寸）时退回旧做法：堆上 `CGContext(data: nil, bytesPerRow: 0)`（行为一致）。
    /// - Parameters:
    ///   - colorSpace: 输出位图色域（调用方沿用源图 / 屏色域，非 RGB 先回退）
    ///   - bitmapInfo: 位图布局，默认 RGBA8 预乘；BGRA 预乘拷贝传 `premultipliedFirst + byteOrder32Little`
    static func renderImage(width: Int, height: Int, colorSpace: CGColorSpace,
                            bitmapInfo: CGBitmapInfo = CanvasBuffer.defaultBitmapInfo,
                            draw: (CGContext) -> Void) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let canvas = CanvasBuffer(width: width, maxRows: height, colorSpace: colorSpace,
                                  bitmapInfo: bitmapInfo)
        if let context = canvas.makeRenderContext() {
            draw(context)
            canvas.finishRender()
            if let image = canvas.makeCGImage() { return image }
        }
        // 兜底：与旧实现完全相同的堆上上下文（bytesPerRow: 0 让 CG 自己选对齐）
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }
        draw(context)
        return context.makeImage()
    }

    /// 一次性输出位图画完：整幅（0 行起 `maxRows` 行）标为有效内容并异步回写（mmap 文件页变干净页）。
    func finishRender() {
        guard height == 0, maxRows > 0, rowBytes > 0 else { return }
        height = maxRows
        flushActive()
    }

    /// 覆盖写入一张 CGImage（长截图抓帧用：把新帧画进复用的 mmap 帧缓冲，不再每帧 malloc 10MB）。
    /// 尺寸必须与缓冲一致（宽 == width、高 <= maxRows）；写完重置 height = 图像高（写从映射首行开始）。
    @discardableResult
    func replace(with image: CGImage) -> Bool {
        guard width > 0, image.width == width, image.height > 0, image.height <= maxRows else { return false }
        // 先确保可写（写时复制克隆会用旧 startRow 拷内容），再重置 startRow
        guard ensureWritable(rows: image.height), let base = writableBase else { return false }
        startRow = 0
        height = image.height
        // 画布色彩空间（默认 DeviceRGB = 旧行为；帧缓冲按源图色域建，P3 帧不转换）
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        flushActive()
        return true
    }

    /// 与另一块同尺寸画布/帧缓冲逐字节比较（长截图帧去重用；比较各自活动内容）
    func matches(_ other: CanvasBuffer) -> Bool {
        guard width == other.width, height == other.height else { return false }
        let count = height * rowBytes
        if count == 0 { return true }
        guard let a = activeBase, let b = other.activeBase else { return false }
        return memcmp(UnsafeRawPointer(a), UnsafeRawPointer(b), count) == 0
    }

    // MARK: - 导出 / 预览 / 相等比较

    /// 整幅像素拷出来（罕见方向重建 / 单测对比用；日常路径不要调）
    func toPixelBuffer() -> PixelBuffer {
        let count = height * rowBytes
        var pixels = [UInt8](repeating: 0, count: count)
        if count > 0, let base = activeBase {
            pixels.withUnsafeMutableBytes { _ = memcpy($0.baseAddress!, base, count) }
        }
        return PixelBuffer(width: width, height: height, pixels: pixels, colorSpace: colorSpace)
    }

    /// 与一张 `PixelBuffer` 逐字节比较（单测 / 等值断言用）
    func equals(_ other: PixelBuffer) -> Bool {
        guard other.width == width, other.height == height else { return false }
        let count = height * rowBytes
        guard count > 0, let base = activeBase else { return other.pixels.isEmpty }
        guard other.pixels.count == count else { return false }
        return other.pixels.withUnsafeBufferPointer { buf in
            memcmp(UnsafeRawPointer(base), UnsafeRawPointer(buf.baseAddress!), count) == 0
        }
    }

    /// 像素缓冲 → CGImage（最终产出长图时用）。**导出快照不可变**：
    /// - 与当前画布共享底层存储（不拷贝像素），但把存储标为共享；之后画布任何写入
    ///   （append / appendUp / prepareUpward 的 memmove / 内存后端 realloc）前先写时复制克隆，
    ///   所以返回的 CGImage 内容永远保持导出那一刻的像素，不会悬垂也不会被后续拼接改写；
    /// - provider 通过 ARC 持有存储对象，画布 / 会话释放后图像仍可安全编码读取。
    func makeCGImage() -> CGImage? {
        guard width > 0, height > 0, let storage, let base = activeBase else { return nil }
        let (count, overflow) = height.multipliedReportingOverflow(by: rowBytes)
        guard !overflow, count > 0 else { return nil }
        let (activeOffset, offsetOverflow) = startRow.multipliedReportingOverflow(by: rowBytes)
        guard !offsetOverflow, activeOffset + count <= storage.byteCapacity else { return nil }
        storage.isShared = true
        let info = Unmanaged.passRetained(storage).toOpaque()
        guard let provider = CGDataProvider(
            dataInfo: info,
            data: UnsafeRawPointer(base),
            size: count,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<CanvasStorage>.fromOpaque(info).release()
            }
        ) else {
            Unmanaged<CanvasStorage>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// 缩略预览图（长截图左侧预览面板用）：按面板视口实际像素尺寸出图，清晰度对齐视口。
    /// - 宽固定 `pixelWidth`（面板视口宽 × 屏幕缩放），不再按「最长边」压 —— 细长画布之前会被压成
    ///   几十像素宽再拉满 240pt 视口，糊成一片；
    /// - 高度最多 `pixelWidth * viewportAspect`（视口高）：画布比视口高时按 `anchor` 只输出
    ///   最底部（向下滚：预览最新拼上的内容）或最顶部（向上滚：最新内容在吸顶栏下方）这一段；
    ///   画布比视口矮时输出整张缩略；
    /// - 最近邻抽样，不拷整幅画布，内存 ≈ 一块视口（约 1MB）。
    func makePreviewCGImage(pixelWidth: Int = 480, viewportAspect: CGFloat = 1,
                            anchor: CanvasPreviewAnchor = .bottom) -> CGImage? {
        guard width > 0, height > 0, pixelWidth > 0, viewportAspect > 0, let base = activeBase else { return nil }
        let outW = pixelWidth
        let scale = Double(outW) / Double(width)
        let fullOutH = max(1, Int((Double(height) * scale).rounded()))
        let maxOutH = max(1, Int((Double(outW) * Double(viewportAspect)).rounded()))
        let outH = min(fullOutH, maxOutH)
        // 画布比视口高：输出的是整张缩略图的顶部 / 底部 outH 行（源像素起始位置按比例倒推）
        let srcTop: Double
        if outH == fullOutH {
            srcTop = 0
        } else if anchor == .top {
            srcTop = 0
        } else {
            srcTop = max(0, Double(height) - Double(outH) * Double(height) / Double(fullOutH))
        }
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
        return PixelBuffer(width: outW, height: outH, pixels: out, colorSpace: colorSpace).makeCGImage()
    }
}

/// 纯像素转置工具（水平滚横向管线复用纵向配准 / 预览导出换向用；不依赖第三方库）
enum ImageTranspose {
    /// 转置一个行优先 RGBA 视图：`dst.width = src.height`、`dst.height = src.width`
    /// 尺寸 / 字节数乘法溢出时返回 0×0 空图（避免分配巨量内存或乘法 trap）。
    static func transposed(_ source: CanvasView) -> PixelBuffer {
        let outW = source.height
        let outH = source.width
        let clampedW = max(0, outW)
        let clampedH = max(0, outH)
        guard outW > 0, outH > 0 else {
            return PixelBuffer(width: clampedW, height: clampedH, pixels: [])
        }
        let (pixelCount, pixelsOverflow) = outW.multipliedReportingOverflow(by: outH)
        let (byteCount, bytesOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        let (sourceRowBytes, rowBytesOverflow) = outH.multipliedReportingOverflow(by: 4)
        guard !pixelsOverflow, !bytesOverflow, !rowBytesOverflow, byteCount > 0 else {
            return PixelBuffer(width: 0, height: 0, pixels: [])
        }
        var pixels = [UInt8](repeating: 0, count: byteCount)
        pixels.withUnsafeMutableBytes { dstRaw in
            guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for row in 0..<source.height {
                let sourceRow = source.base + row * sourceRowBytes
                for col in 0..<source.width {
                    let src = sourceRow + col * 4
                    let dstIndex = (col * outW + row) * 4
                    dst[dstIndex] = src[0]
                    dst[dstIndex + 1] = src[1]
                    dst[dstIndex + 2] = src[2]
                    dst[dstIndex + 3] = src[3]
                }
            }
        }
        // 转置不改色彩空间：跟随源视图的色域（不知道就 DeviceRGB = 旧行为）
        return PixelBuffer(width: outW, height: outH, pixels: pixels,
                           colorSpace: source.colorSpace ?? CGColorSpaceCreateDeviceRGB())
    }

    /// CGImage 转置（小预览图换向用）：解码 → 转置 → 编码
    static func transposedCGImage(from image: CGImage) -> CGImage? {
        guard let buffer = PixelBuffer(cgImage: image) else { return nil }
        let pixels = buffer.pixels
        return pixels.withUnsafeBufferPointer { buf -> CGImage? in
            let base = buf.baseAddress ?? CanvasView.emptyPointer
            let view = CanvasView(base: base, width: buffer.width, height: buffer.height,
                                  colorSpace: buffer.colorSpace)
            return transposed(view).makeCGImage()
        }
    }
}

/// 长图预览采样锚点（画布比面板视口高时取顶部还是底部那一段）
enum CanvasPreviewAnchor: Equatable, Sendable {
    /// 向下滚：最新拼上的内容在底部
    case bottom
    /// 向上滚：最新拼上的内容在顶部（吸顶栏下方）
    case top
}

/// 单测友好：`session.canvas == 某张 PixelBuffer`
func == (lhs: CanvasBuffer?, rhs: PixelBuffer?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (left?, right?): return left.equals(right)
    default: return false
    }
}
