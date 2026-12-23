import CoreGraphics
import Foundation

// 画布存储（CanvasBuffer：mmap 临时文件 / 内存后端）单测：
// 追加、就地追加（含横向偏移）、缩略预览、零拷贝 CGImage 的生命周期、兜底内存后端
private var canvasFailures = 0
private var canvasChecks = 0

private func cbExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    canvasChecks += 1
    if !condition {
        canvasFailures += 1
        print("  ✗ CanvasBufferTests.swift:\(line)  \(message)")
    }
}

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
    canvasFailures = 0
    canvasChecks = 0

    let W = 12, H = 8
    let frame = cbContent(width: W, height: H, seed: 1)

    // MARK: - 基本追加 / 视图 / toPixelBuffer / ==

    let buffer = CanvasBuffer(width: W, maxRows: 40)
    cbExpect(buffer.isMapped, "默认后端应为 mmap 临时文件")
    cbExpect(buffer.append(frame), "首帧 append 成功")
    cbExpect(buffer.height == H, "高度 = 首帧高")
    cbExpect(buffer.view.width == W && buffer.view.height == H, "view 尺寸正确")
    cbExpect(buffer.toPixelBuffer() == frame, "toPixelBuffer 与首帧逐像素一致")
    cbExpect(buffer == frame, "== 与首帧一致")
    cbExpect(!(buffer == cbContent(width: W, height: H, seed: 9)), "== 对不同内容为 false")
    let nilBuffer: CanvasBuffer? = nil
    cbExpect(nilBuffer == nil, "nil == nil")
    cbExpect(!(nilBuffer == frame), "nil != 内容")

    // MARK: - appendDown（向下滚就地追加；crossShift = 0 与偏移）

    let nextRows = cbContent(width: W, height: 3, seed: 7)
    var expectedPixels = frame.pixels + nextRows.pixels
    cbExpect(buffer.appendDown(frame: nextRows, newLines: 3, crossShift: 0), "appendDown 3 行成功")
    cbExpect(buffer.height == H + 3, "高度 +3")
    cbExpect(buffer.equals(PixelBuffer(width: W, height: H + 3, pixels: expectedPixels)),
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
    cbExpect(buffer.appendDown(frame: shiftedRows, newLines: 2, crossShift: 1), "appendDown 带 crossShift 成功")
    expectedPixels += shiftedData
    cbExpect(buffer.equals(PixelBuffer(width: W, height: H + 5, pixels: expectedPixels)),
             "crossShift=1 的追加结果与按列对齐一致")

    // 超上限：拒绝且高度不变
    let beforeHeight = buffer.height
    let huge = cbContent(width: W, height: 40, seed: 3)
    cbExpect(!buffer.appendDown(frame: huge, newLines: 40, crossShift: 0), "超过 maxRows 的行应被拒绝")
    cbExpect(buffer.height == beforeHeight, "拒绝后高度不变")

    // MARK: - mmap 帧缓冲：replace(with: CGImage) / 视图版 append / appendDown

    let frameCanvas = CanvasBuffer(width: W, maxRows: H)
    if let cgFrame = frame.makeCGImage() {
        cbExpect(frameCanvas.replace(with: cgFrame), "replace(with: CGImage) 成功")
        cbExpect(frameCanvas.equals(frame), "replace 后像素与原帧一致")
    } else {
        cbExpect(false, "makeCGImage 失败")
    }
    let viewCanvas = CanvasBuffer(width: W, maxRows: 20)
    cbExpect(viewCanvas.append(frame.view), "append(CanvasView) 成功")
    cbExpect(viewCanvas.equals(frame), "append(CanvasView) 与首帧逐像素一致")
    cbExpect(viewCanvas.appendDown(frame: nextRows.view, newLines: 3, crossShift: 0), "appendDown(CanvasView) 成功")
    cbExpect(viewCanvas.height == H + 3, "appendDown(CanvasView) 高度 +3")

    // MARK: - 缩略预览 / CGImage

    if let cg = buffer.makeCGImage() {
        cbExpect(cg.width == W && cg.height == beforeHeight, "CGImage 尺寸 = 画布尺寸")
        // 零拷贝 provider：通过 CGImage 读回来应与画布一致
        if let roundtrip = PixelBuffer(cgImage: cg) {
            cbExpect(roundtrip == buffer.toPixelBuffer(), "CGImage 读回像素 = 画布内容")
        } else {
            cbExpect(false, "CGImage 读回失败")
        }
    } else {
        cbExpect(false, "makeCGImage 失败")
    }

    if let preview = buffer.makePreviewCGImage(pixelWidth: 6, viewportAspect: 1) {
        cbExpect(preview.width == 6, "缩略预览宽度 = 视口像素宽（不再被最长边压窄）")
        cbExpect(preview.height == 6, "缩略预览高度按视口比例封顶")
    } else {
        cbExpect(false, "makePreviewCGImage 失败")
    }
    // 细长画布：只输出底部视口大小的切片（裁掉顶部，保留最新拼上的内容）
    let tallPreviewBuffer = CanvasBuffer(width: 4, maxRows: 16)
    _ = tallPreviewBuffer.append(cbContent(width: 4, height: 8, seed: 2))
    let tallSrc = tallPreviewBuffer.toPixelBuffer()
    if let tallPreview = tallPreviewBuffer.makePreviewCGImage(pixelWidth: 4, viewportAspect: 1),
       let tallOut = PixelBuffer(cgImage: tallPreview) {
        cbExpect(tallPreview.width == 4 && tallPreview.height == 4, "长画布预览 = 视口大小（不生成整条长缩略）")
        let lastOutRow = Array(tallOut.pixels[(3 * 4 * 4)..<(4 * 4 * 4)])
        let lastSrcRow = Array(tallSrc.pixels[(7 * 4 * 4)..<(8 * 4 * 4)])
        cbExpect(lastOutRow == lastSrcRow, "预览取的是画布最底部（最新拼上的内容）")
    } else {
        cbExpect(false, "长画布 makePreviewCGImage 失败")
    }
    if let shortPreview = tallPreviewBuffer.makePreviewCGImage(pixelWidth: 4, viewportAspect: 4) {
        cbExpect(shortPreview.width == 4 && shortPreview.height == 8, "矮画布不裁：输出整张比例缩略")
    } else {
        cbExpect(false, "矮画布 makePreviewCGImage 失败")
    }

    // 零拷贝 CGImage 的生命周期：画布对象释放后，图像仍可读（provider 持有画布）
    var image: CGImage?
    do {
        let scoped = CanvasBuffer(width: W, maxRows: 16)
        _ = scoped.append(frame)
        image = scoped.makeCGImage()
    }
    cbExpect(image != nil, "作用域外 CGImage 仍有值")
    if let image, let back = PixelBuffer(cgImage: image) {
        cbExpect(back == frame, "画布释放后 CGImage 像素仍有效（provider 保活了 backing）")
    } else {
        cbExpect(false, "画布释放后 CGImage 读回失败")
    }

    // MARK: - 兜底内存后端（TSHOT_CANVAS_RAM=1 语义）等价

    setenv("TSHOT_CANVAS_RAM", "1", 1)
    cbExpect(CanvasBuffer.forceMemoryBackend, "环境变量开关生效")
    let ram = CanvasBuffer(width: W, maxRows: 40)
    unsetenv("TSHOT_CANVAS_RAM")
    cbExpect(!ram.isMapped, "兜底应走内存后端")
    cbExpect(ram.append(frame), "内存后端 append")
    cbExpect(ram.appendDown(frame: nextRows, newLines: 3, crossShift: 0), "内存后端 appendDown")
    cbExpect(ram.equals(PixelBuffer(width: W, height: H + 3, pixels: frame.pixels + nextRows.pixels)),
             "内存后端结果与 mmap 一致")
    if let ramImage = ram.makeCGImage(), let back = PixelBuffer(cgImage: ramImage) {
        cbExpect(back == ram.toPixelBuffer(), "内存后端 CGImage 读回一致")
    } else {
        cbExpect(false, "内存后端 CGImage 失败")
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
    cbExpect(ok, "内存后端连续扩容 append 均成功")
    cbExpect(grow.height == 260, "内存后端增高 260（跨多轮 realloc）")
    cbExpect(grow.equals(PixelBuffer(width: W, height: 260, pixels: expectBig)), "内存后端扩容后内容一致")
    _ = big

    // MARK: - 结果

    if canvasFailures == 0 {
        print("✅ 画布存储（CanvasBuffer）\(canvasChecks) 项断言全部通过")
    } else {
        print("❌ 画布存储（CanvasBuffer）\(canvasFailures)/\(canvasChecks) 项断言失败")
    }
    return canvasFailures
}
