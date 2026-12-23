import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 冻结屏快照（低内存版）：屏上的原始截图只保留「降采样预览图 + 分块 PNG 压缩数据」。
///
/// 为什么这么拆：
/// - 遮罩/选区期间只需要显示冻结画面；1x 预览（最长边 ≤ 1920）不把 4K 原图常驻内存；
/// - 放大镜取色、选区 OCR、确认裁剪按需解码命中的 512×512 方块（LRU 缓存少量块）；
/// - 确认出图只解码选区覆盖的方块并拼成裁剪图，不把整屏原图解码进内存；
/// - 遮罩窗口 `MaskWindow.colorSpace = .sRGB` 把窗口 backing 从 16-bit RGhA 63 MB 降到 8-bit BGRA 32 MB。
///
/// 存储全部走内存映射临时文件（照 `CanvasBuffer` 的做法，建完即 unlink）：
/// - 预览图像素在图映射内存里（`MappedMemory`），CGImage 零拷贝指过去；
/// - 分块 PNG 顺序写进临时文件，再只读映射，按需从映射区切片解码；
/// 这样遮罩开着时也不占堆内存 / footprint（页可回收），关遮罩后整体映射立即释放。
///
/// 纯 CoreGraphics / ImageIO，不依赖 AppKit，可单测。
final class ScreenSnapshot {
    /// 分块大小（像素）；512 兼顾随机访问解码速度与缓存体积
    static let defaultTileSize = 512
    /// 预览图最长边上限（像素）；1920 → 16:9 约 8 MB
    static let defaultMaxPreviewLongSide = 1920
    /// 同时缓存的解码方块数上限（512×512×4B ≈ 1 MB/块）
    static let tileCacheLimit = 4

    let pixelWidth: Int
    let pixelHeight: Int
    /// 降采样预览图（按最长边上限缩放；宽高比与原图一致）
    let previewImage: CGImage
    let tileSize: Int
    let columns: Int
    let rows: Int
    /// 分块 PNG 压缩数据的只读映射（临时文件 unlink 后仍有效）
    private let tilesMapping: MappedMemory
    /// 每块在映射区里的偏移 / 长度
    private let tileRanges: [(offset: Int, length: Int)]
    /// 所有分块压缩后的总字节数
    private let compressedBytes: Int
    private let colorSpace: CGColorSpace
    private var cachedTiles: [Int: CGImage] = [:]
    private var cacheOrder: [Int] = []

    var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }
    /// 压缩后的方块总数 / 总字节数（诊断 / 单测用）
    var tileCount: Int { tileRanges.count }
    var compressedByteCount: Int { compressedBytes }

    /// 从整屏截图生成低内存快照。
    /// - Parameters:
    ///   - image: 原始像素尺寸的冻结截图（初始化完成后调用方即可释放它）
    ///   - maxPreviewLongSide: 预览图最长边像素上限（默认 1920）
    ///   - tileSize: 分块大小（默认 512）
    init?(image: CGImage,
          maxPreviewLongSide: Int = ScreenSnapshot.defaultMaxPreviewLongSide,
          tileSize: Int = ScreenSnapshot.defaultTileSize) {
        guard image.width > 0, image.height > 0, tileSize > 0 else { return nil }
        let width = image.width
        let height = image.height
        let space: CGColorSpace
        if let source = image.colorSpace, source.model == .rgb {
            space = source
        } else if let sRGB = CGColorSpace(name: CGColorSpace.sRGB) {
            space = sRGB
        } else {
            space = CGColorSpaceCreateDeviceRGB()
        }

        // 预览图：等比缩到最长边 ≤ maxPreviewLongSide（不放大）；像素直接画进 mmap 缓冲
        let longSide = max(width, height)
        let scale = min(1, CGFloat(max(maxPreviewLongSide, 1)) / CGFloat(longSide))
        let previewW = max(Int((CGFloat(width) * scale).rounded()), 1)
        let previewH = max(Int((CGFloat(height) * scale).rounded()), 1)
        let previewRowBytes = previewW * 4
        guard let previewMap = MappedMemory.allocate(size: previewRowBytes * previewH),
              let previewCtx = CGContext(
                data: previewMap.raw,
                width: previewW,
                height: previewH,
                bitsPerComponent: 8,
                bytesPerRow: previewRowBytes,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        previewCtx.interpolationQuality = .medium
        previewCtx.draw(image, in: CGRect(x: 0, y: 0, width: previewW, height: previewH))
        previewMap.flush()
        guard let preview = previewMap.makeCGImage(width: previewW, height: previewH, colorSpace: space) else {
            return nil
        }

        // 分块压缩：每块独立 PNG，顺序写到临时文件里，再只读映射（不驻堆内存）
        let cols = (width + tileSize - 1) / tileSize
        let rowCount = (height + tileSize - 1) / tileSize
        let tilesPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-tiles-\(UUID().uuidString).bin").path
        let fd = open(tilesPath, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        var ranges: [(offset: Int, length: Int)] = []
        ranges.reserveCapacity(cols * rowCount)
        var totalBytes = 0
        var writeFailed = false
        for row in 0..<rowCount {
            for col in 0..<cols {
                let x = col * tileSize
                let y = row * tileSize
                let w = min(tileSize, width - x)
                let h = min(tileSize, height - y)
                guard let tile = image.cropping(to: CGRect(x: x, y: y, width: w, height: h)),
                      let data = Self.pngData(tile) else {
                    writeFailed = true
                    break
                }
                let written = data.withUnsafeBytes { Self.writeAll(fd: fd, bytes: $0) }
                guard written else {
                    writeFailed = true
                    break
                }
                ranges.append((offset: totalBytes, length: data.count))
                totalBytes += data.count
            }
            if writeFailed { break }
        }
        if writeFailed || totalBytes <= 0 {
            close(fd)
            unlink(tilesPath)
            return nil
        }
        guard let mapping = MappedMemory.mapReadOnlyClosing(fileDescriptor: fd, size: totalBytes,
                                                             unlinkPath: tilesPath) else {
            return nil
        }

        self.pixelWidth = width
        self.pixelHeight = height
        self.previewImage = preview
        self.tileSize = tileSize
        self.columns = cols
        self.rows = rowCount
        self.tilesMapping = mapping
        self.tileRanges = ranges
        self.compressedBytes = totalBytes
        self.colorSpace = space
    }

    /// 丢弃已解码的方块缓存（遮罩关掉 / 不再取色时调用；压缩分块映射保留给合成裁剪用）
    func releaseCaches() {
        cachedTiles.removeAll()
        cacheOrder.removeAll()
    }

    // MARK: - 按需解码

    /// 取某个像素的 sRGB 颜色（放大镜 / C 取色用；命中缓存不重复解码）
    func sample(atPixel pixel: (x: Int, y: Int)) -> ColorMagnifier.Sample? {
        guard pixel.x >= 0, pixel.y >= 0,
              pixel.x < pixelWidth, pixel.y < pixelHeight else { return nil }
        let col = pixel.x / tileSize
        let row = pixel.y / tileSize
        guard let tile = tileImage(at: row * columns + col) else { return nil }
        return ColorMagnifier.sample(from: tile, pixel: (x: pixel.x - col * tileSize,
                                                          y: pixel.y - row * tileSize))
    }

    /// 按原始像素矩形取图（左上原点坐标）：只解码相交的方块并拼成目标尺寸的 CGImage。
    /// 供放大镜取样、选区 OCR、确认裁剪使用；空 / 越界 → nil。
    func croppedImage(pixelRect: CGRect) -> CGImage? {
        guard !pixelRect.isNull, pixelRect.width > 0, pixelRect.height > 0 else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let clipped = pixelRect.intersection(canvas)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        let minX = max(Int(clipped.minX.rounded(.down)), 0)
        let minY = max(Int(clipped.minY.rounded(.down)), 0)
        let maxX = min(Int(clipped.maxX.rounded(.up)), pixelWidth)
        let maxY = min(Int(clipped.maxY.rounded(.up)), pixelHeight)
        let outW = maxX - minX
        let outH = maxY - minY
        guard outW > 0, outH > 0 else { return nil }

        let colStart = minX / tileSize
        let colEnd = (maxX - 1) / tileSize
        let rowStart = minY / tileSize
        let rowEnd = (maxY - 1) / tileSize

        // 命中单块：直接裁方块（最快路径）
        if colStart == colEnd, rowStart == rowEnd {
            let tileX = colStart * tileSize
            let tileY = rowStart * tileSize
            guard let tile = tileImage(at: rowStart * columns + colStart) else { return nil }
            return tile.cropping(to: CGRect(x: minX - tileX, y: minY - tileY,
                                            width: outW, height: outH))
        }

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        for row in rowStart...rowEnd {
            for col in colStart...colEnd {
                let tileX = col * tileSize
                let tileY = row * tileSize
                let tileW = min(tileSize, pixelWidth - tileX)
                let tileH = min(tileSize, pixelHeight - tileY)
                let inter = CGRect(x: tileX, y: tileY, width: tileW, height: tileH)
                    .intersection(CGRect(x: minX, y: minY, width: outW, height: outH))
                guard inter.width > 0, inter.height > 0,
                      let tile = tileImage(at: row * columns + col),
                      let sub = tile.cropping(to: CGRect(x: inter.minX - CGFloat(tileX),
                                                         y: inter.minY - CGFloat(tileY),
                                                         width: inter.width,
                                                         height: inter.height)) else { continue }
                // 像素坐标左上原点、CGContext 左下原点：翻 y 后画入
                let dest = CGRect(x: inter.minX - CGFloat(minX),
                                  y: CGFloat(outH) - (inter.maxY - CGFloat(minY)),
                                  width: inter.width,
                                  height: inter.height)
                ctx.draw(sub, in: dest)
            }
        }
        return ctx.makeImage()
    }

    private func tileImage(at index: Int) -> CGImage? {
        if let hit = cachedTiles[index] { return hit }
        guard index >= 0, tileRanges.indices.contains(index) else { return nil }
        let range = tileRanges[index]
        // 从 mmap 分区拷出这一小块（压缩后只有几十 KB）再交给 ImageIO 解码
        let data = Data(bytes: tilesMapping.raw + range.offset, count: range.length)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cachedTiles[index] = image
        cacheOrder.append(index)
        while cacheOrder.count > Self.tileCacheLimit {
            let evicted = cacheOrder.removeFirst()
            cachedTiles.removeValue(forKey: evicted)
        }
        return image
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func writeAll(fd: Int32, bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return true }
        var written = 0
        while written < bytes.count {
            let n = write(fd, base + written, bytes.count - written)
            if n <= 0 { return false }
            written += n
        }
        return true
    }
}

/// 内存映射临时文件（建完立即 unlink，进程退出/映射释放自动回收）：替代大块堆缓冲。
/// 写页可异步 msync 回写干净页，不长期计入 footprint。
private final class MappedMemory {
    let raw: UnsafeMutableRawPointer
    let size: Int

    private init(raw: UnsafeMutableRawPointer, size: Int) {
        self.raw = raw
        self.size = size
    }

    deinit {
        munmap(raw, size)
    }

    /// 新建一块可写的匿名映射临时文件（已 unlink，不会留文件）
    static func allocate(size: Int) -> MappedMemory? {
        guard size > 0 else { return nil }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-map-\(UUID().uuidString).bin").path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        unlink(path)
        defer { close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else { return nil }
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              p != MAP_FAILED else { return nil }
        return MappedMemory(raw: p, size: size)
    }

    /// 把已经写好的临时文件只读映射进来（内部负责 unlink + 关 fd）
    static func mapReadOnlyClosing(fileDescriptor fd: Int32, size: Int, unlinkPath: String) -> MappedMemory? {
        unlink(unlinkPath)
        guard size > 0 else {
            close(fd)
            return nil
        }
        let p = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0)
        close(fd)
        guard let p, p != MAP_FAILED else { return nil }
        return MappedMemory(raw: p, size: size)
    }

    /// 提示内核尽早把写过的页回写（异步，不阻塞）
    func flush() {
        msync(raw, size, MS_ASYNC)
    }

    /// 零拷贝 CGImage：provider 借映射内存并 retain 自己，直到图像释放才 munmap
    func makeCGImage(width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        let count = width * 4 * height
        guard width > 0, height > 0, count > 0, count <= size else { return nil }
        let info = Unmanaged.passRetained(self).toOpaque()
        guard let provider = CGDataProvider(
            dataInfo: info,
            data: UnsafeRawPointer(raw),
            size: count,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<MappedMemory>.fromOpaque(info).release()
            }
        ) else {
            Unmanaged<MappedMemory>.fromOpaque(info).release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
