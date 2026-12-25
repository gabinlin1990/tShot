import CoreGraphics
import Foundation

private let tb = TestBed("CanvasBufferTests.swift")

// 画布存储（CanvasBuffer：mmap 临时文件 / 内存后端）单测：
// 追加、就地追加（含横向偏移）、缩略预览、零拷贝 CGImage 的生命周期、兜底内存后端

private func cbContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ seed &* 2246822519)
            h = (h ^ (h >> 13)) &* 1274126177
            h = h ^ (h >> 16)
            data[i] = UInt8(h & 0xFF)
            data[i + 1] = UInt8((h >> 8) & 0xFF)
            data[i + 2] = UInt8((h >> 16) & 0xFF)
            data[i + 3] = 255
        }
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

func runCanvasBufferTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let W = 12, H = 8
    let frame = cbContent(width: W, height: H, seed: 1)

    // MARK: - 基本追加 / 视图 / toPixelBuffer / ==

    let buffer = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(buffer.isMapped, "默认后端应为 mmap 临时文件")
    tb.expect(buffer.append(frame), "首帧 append 成功")
    tb.expect(buffer.height == H, "高度 = 首帧高")
    tb.expect(buffer.view.width == W && buffer.view.height == H, "view 尺寸正确")
    tb.expect(buffer.toPixelBuffer() == frame, "toPixelBuffer 与首帧逐像素一致")
    tb.expect(buffer == frame, "== 与首帧一致")
    tb.expect(!(buffer == cbContent(width: W, height: H, seed: 9)), "== 对不同内容为 false")
    let nilBuffer: CanvasBuffer? = nil
    tb.expect(nilBuffer == nil, "nil == nil")
    tb.expect(!(nilBuffer == frame), "nil != 内容")

    // MARK: - appendDown（向下滚就地追加；crossShift = 0 与偏移）

    let nextRows = cbContent(width: W, height: 3, seed: 7)
    var expectedPixels = frame.pixels + nextRows.pixels
    tb.expect(buffer.appendDown(frame: nextRows, newLines: 3, crossShift: 0), "appendDown 3 行成功")
    tb.expect(buffer.height == H + 3, "高度 +3")
    tb.expect(buffer.equals(PixelBuffer(width: W, height: H + 3, pixels: expectedPixels)),
             "appendDown 结果 = 原画布 + 新帧底部 3 行")

    // 带横向偏移：新行第 x 列取新帧第 clamp(x + 1) 列
    let shiftedRows = cbContent(width: W, height: 2, seed: 11)
    var shiftedData: [UInt8] = []
    for r in 0..<2 {
        for x in 0..<W {
            let sx = max(0, min(W - 1, x + 1))
            let src = (r * W + sx) * 4
            shiftedData.append(contentsOf: shiftedRows.pixels[src..<(src + 4)])
        }
    }
    tb.expect(buffer.appendDown(frame: shiftedRows, newLines: 2, crossShift: 1), "appendDown 带 crossShift 成功")
    expectedPixels += shiftedData
    tb.expect(buffer.equals(PixelBuffer(width: W, height: H + 5, pixels: expectedPixels)),
             "crossShift=1 的追加结果与按列对齐一致")

    // 擦掉末尾几行（首帧发现底栏后去掉误收的底栏）
    let dropping = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(dropping.append(frame), "drop 用例首帧 append")
    tb.expect(dropping.dropTrailingRows(3), "dropTrailingRows(3) 成功")
    tb.expectEqual(dropping.height, H - 3, "丢掉 3 行后高度 = 5")
    let trimmedExpected = PixelBuffer(width: W, height: H - 3,
                                      pixels: Array(frame.pixels[0..<((H - 3) * W * 4)]))
    tb.expect(dropping.equals(trimmedExpected), "保留的是前 5 行")
    tb.expect(!dropping.dropTrailingRows(99), "dropTrailingRows 超过高度 → 拒绝")
    tb.expectEqual(dropping.height, H - 3, "拒绝后高度不变")

    // appendDown 带底部固定条带：追加内容区底部 newLines 行，跳过末尾 trailingBand 行
    let withFooter = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(withFooter.append(frame), "底栏用例首帧 append")
    let footerFrame = cbContent(width: W, height: 10, seed: 21)
    tb.expect(withFooter.appendDown(frame: footerFrame, newLines: 3, crossShift: 0, trailingBand: 2),
              "appendDown 带 trailingBand 成功")
    let expectedContentRows = PixelBuffer(width: W, height: 10, pixels: footerFrame.pixels)
    let picked = (10 - 2 - 3)..<(10 - 2)  // rows 5..<8：内容区底部 3 行，跳过末尾 2 行底栏
    var footerExpected = frame.pixels
    footerExpected += Array(expectedContentRows.pixels[(picked.lowerBound * W * 4)..<(picked.upperBound * W * 4)])
    tb.expect(withFooter.equals(PixelBuffer(width: W, height: H + 3, pixels: footerExpected)),
              "带 trailingBand 的追加 = 画布 + 帧 rows 5..<8（不含底栏 2 行）")

    // 超上限：拒绝且高度不变
    let beforeHeight = buffer.height
    let huge = cbContent(width: W, height: 40, seed: 3)
    tb.expect(!buffer.appendDown(frame: huge, newLines: 40, crossShift: 0), "超过 maxRows 的行应被拒绝")
    tb.expect(buffer.height == beforeHeight, "拒绝后高度不变")

    // MARK: - mmap 帧缓冲：replace(with: CGImage) / 视图版 append / appendDown

    let frameCanvas = CanvasBuffer(width: W, maxRows: H)
    if let cgFrame = frame.makeCGImage() {
        tb.expect(frameCanvas.replace(with: cgFrame), "replace(with: CGImage) 成功")
        tb.expect(frameCanvas.equals(frame), "replace 后像素与原帧一致")
    } else {
        tb.expect(false, "makeCGImage 失败")
    }
    let viewCanvas = CanvasBuffer(width: W, maxRows: 20)
    tb.expect(viewCanvas.append(frame.view), "append(CanvasView) 成功")
    tb.expect(viewCanvas.equals(frame), "append(CanvasView) 与首帧逐像素一致")
    tb.expect(viewCanvas.appendDown(frame: nextRows.view, newLines: 3, crossShift: 0), "appendDown(CanvasView) 成功")
    tb.expect(viewCanvas.height == H + 3, "appendDown(CanvasView) 高度 +3")

    // MARK: - 缩略预览 / CGImage

    if let cg = buffer.makeCGImage() {
        tb.expect(cg.width == W && cg.height == beforeHeight, "CGImage 尺寸 = 画布尺寸")
        // 零拷贝 provider：通过 CGImage 读回来应与画布一致
        if let roundtrip = PixelBuffer(cgImage: cg) {
            tb.expect(roundtrip == buffer.toPixelBuffer(), "CGImage 读回像素 = 画布内容")
        } else {
            tb.expect(false, "CGImage 读回失败")
        }
    } else {
        tb.expect(false, "makeCGImage 失败")
    }

    if let preview = buffer.makePreviewCGImage(pixelWidth: 6, viewportAspect: 1) {
        tb.expect(preview.width == 6, "缩略预览宽度 = 视口像素宽（不再被最长边压窄）")
        tb.expect(preview.height == 6, "缩略预览高度按视口比例封顶")
    } else {
        tb.expect(false, "makePreviewCGImage 失败")
    }
    // 细长画布：只输出底部视口大小的切片（裁掉顶部，保留最新拼上的内容）
    let tallPreviewBuffer = CanvasBuffer(width: 4, maxRows: 16)
    _ = tallPreviewBuffer.append(cbContent(width: 4, height: 8, seed: 2))
    let tallSrc = tallPreviewBuffer.toPixelBuffer()
    if let tallPreview = tallPreviewBuffer.makePreviewCGImage(pixelWidth: 4, viewportAspect: 1),
       let tallOut = PixelBuffer(cgImage: tallPreview) {
        tb.expect(tallPreview.width == 4 && tallPreview.height == 4, "长画布预览 = 视口大小（不生成整条长缩略）")
        let lastOutRow = Array(tallOut.pixels[(3 * 4 * 4)..<(4 * 4 * 4)])
        let lastSrcRow = Array(tallSrc.pixels[(7 * 4 * 4)..<(8 * 4 * 4)])
        tb.expect(lastOutRow == lastSrcRow, "预览取的是画布最底部（最新拼上的内容）")
    } else {
        tb.expect(false, "长画布 makePreviewCGImage 失败")
    }
    if let shortPreview = tallPreviewBuffer.makePreviewCGImage(pixelWidth: 4, viewportAspect: 4) {
        tb.expect(shortPreview.width == 4 && shortPreview.height == 8, "矮画布不裁：输出整张比例缩略")
    } else {
        tb.expect(false, "矮画布 makePreviewCGImage 失败")
    }

    // 零拷贝 CGImage 的生命周期：画布对象释放后，图像仍可读（provider 持有画布）
    var image: CGImage?
    do {
        let scoped = CanvasBuffer(width: W, maxRows: 16)
        _ = scoped.append(frame)
        image = scoped.makeCGImage()
    }
    tb.expect(image != nil, "作用域外 CGImage 仍有值")
    if let image, let back = PixelBuffer(cgImage: image) {
        tb.expect(back == frame, "画布释放后 CGImage 像素仍有效（provider 保活了 backing）")
    } else {
        tb.expect(false, "画布释放后 CGImage 读回失败")
    }

    // MARK: - 兜底内存后端（TSHOT_CANVAS_RAM=1 语义）等价

    setenv("TSHOT_CANVAS_RAM", "1", 1)
    tb.expect(CanvasBuffer.forceMemoryBackend, "环境变量开关生效")
    let ram = CanvasBuffer(width: W, maxRows: 40)
    unsetenv("TSHOT_CANVAS_RAM")
    tb.expect(!ram.isMapped, "兜底应走内存后端")
    tb.expect(ram.append(frame), "内存后端 append")
    tb.expect(ram.appendDown(frame: nextRows, newLines: 3, crossShift: 0), "内存后端 appendDown")
    tb.expect(ram.equals(PixelBuffer(width: W, height: H + 3, pixels: frame.pixels + nextRows.pixels)),
             "内存后端结果与 mmap 一致")
    if let ramImage = ram.makeCGImage(), let back = PixelBuffer(cgImage: ramImage) {
        tb.expect(back == ram.toPixelBuffer(), "内存后端 CGImage 读回一致")
    } else {
        tb.expect(false, "内存后端 CGImage 失败")
    }

    // 超出初始容量（触发内存后端 realloc）仍正确
    let big = CanvasBuffer(width: W, maxRows: 20)
    // 上面这个还是 mmap（环境变量已撤）；构造内存后端大增长用一句话包一下
    setenv("TSHOT_CANVAS_RAM", "1", 1)
    let grow = CanvasBuffer(width: W, maxRows: 300)
    unsetenv("TSHOT_CANVAS_RAM")
    var expectBig = [UInt8]()
    var ok = true
    for i in 0..<20 {
        let rows = cbContent(width: W, height: 13, seed: i + 100)
        ok = ok && grow.appendDown(frame: rows, newLines: 13, crossShift: 0)
        expectBig += rows.pixels
    }
    tb.expect(ok, "内存后端连续扩容 append 均成功")
    tb.expect(grow.height == 260, "内存后端增高 260（跨多轮 realloc）")
    tb.expect(grow.equals(PixelBuffer(width: W, height: 260, pixels: expectBig)), "内存后端扩容后内容一致")
    _ = big

    // MARK: - 结果

    if tb.failures == 0 {
        print("✅ 画布存储（CanvasBuffer）\(tb.checks) 项断言全部通过")
    } else {
        print("❌ 画布存储（CanvasBuffer）\(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
