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

    // 转置覆盖写入 / 原方向输出：T[row=源x][col=源y]；转置两次还原
    let tSource = CanvasBuffer(width: W, maxRows: 16)
    let tFrame = cbContent(width: W, height: 8, seed: 51)
    tb.expect(tSource.append(tFrame), "转置用例源帧 append")
    let tDest = CanvasBuffer(width: 8, maxRows: 16)
    tb.expect(tDest.replaceTransposed(with: tSource.view, topBand: 0, bottomBand: 0),
              "replaceTransposed 成功")
    tb.expectEqual(tDest.width, 8, "转置后宽 = 源高")
    tb.expectEqual(tDest.height, W, "转置后高 = 源宽")
    var expectedTransposed = [UInt8](repeating: 0, count: tFrame.pixels.count)
    for y in 0..<8 {
        for x in 0..<W {
            let src = (y * W + x) * 4
            let dst = (x * 8 + y) * 4
            for c in 0..<4 { expectedTransposed[dst + c] = tFrame.pixels[src + c] }
        }
    }
    tb.expect(tDest.equals(PixelBuffer(width: 8, height: W, pixels: expectedTransposed)),
              "replaceTransposed 像素布局 = 转置矩阵")
    let transposedBack = ImageTranspose.transposed(tDest.view)
    tb.expect(transposedBack == tFrame, "ImageTranspose 转置两次还原源帧")
    if let tCG = tDest.makeTransposedCGImage(), let tBack = PixelBuffer(cgImage: tCG) {
        tb.expect(tBack == tFrame, "makeTransposedCGImage 导出回原方向")
    } else {
        tb.expect(false, "makeTransposedCGImage 失败")
    }
    if let tPreview = tDest.makePreviewCGImage(pixelWidth: 4, viewportAspect: 1),
       let tPreviewBack = ImageTranspose.transposedCGImage(from: tPreview) {
        tb.expect(tPreviewBack.width > 0 && tPreviewBack.height > 0, "预览转置换向成功")
    } else {
        tb.expect(false, "预览转置换向失败")
    }

    // 向上滚：prepareUpward 把首帧挪到末尾留头部空间；appendUp 把新内容插在吸顶栏之后（吸顶栏只保留第一份）
    let upFrame = cbContent(width: W, height: 10, seed: 31)
    let upSource = CanvasBuffer(width: W, maxRows: 12)
    tb.expect(upSource.append(upFrame), "向上用例新帧 append")
    let upBuf = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(upBuf.append(frame), "向上用例首帧 append")
    tb.expect(upBuf.prepareUpward(), "prepareUpward 成功")
    tb.expectEqual(upBuf.startRow, 32, "首帧 8 行挪到 maxRows 40 末尾 → startRow = 32")
    tb.expect(upBuf.appendUp(frame: upSource.view, newLines: 3, topBand: 2, trailingBand: 2),
              "appendUp：newLines 3、吸顶栏 2、底栏 2")
    let rb = W * 4
    var expectedUp = Array(frame.pixels[0..<(2 * rb)])
    expectedUp += Array(upFrame.pixels[(2 * rb)..<(5 * rb)])
    expectedUp += Array(frame.pixels[(2 * rb)..<(8 * rb)])
    tb.expect(upBuf.equals(PixelBuffer(width: W, height: 11, pixels: expectedUp)),
              "appendUp 结果 = 原吸顶栏 2 行 + 新帧内容 rows 2..<5 + 旧内容 rows 2..<8")
    tb.expectEqual(upBuf.startRow, 29, "前插 3 行后 startRow 前移 3（32 → 29）")
    let upFrame2 = cbContent(width: W, height: 8, seed: 41)
    let upSource2 = CanvasBuffer(width: W, maxRows: 8)
    tb.expect(upSource2.append(upFrame2), "向上第二帧 append")
    tb.expect(upBuf.appendUp(frame: upSource2.view, newLines: 2, topBand: 2, trailingBand: 0),
              "再 appendUp 2 行")
    var expectedUp2 = Array(frame.pixels[0..<(2 * rb)])
    expectedUp2 += Array(upFrame2.pixels[(2 * rb)..<(4 * rb)])
    expectedUp2 += Array(expectedUp[(2 * rb)..<expectedUp.count])
    tb.expect(upBuf.equals(PixelBuffer(width: W, height: 13, pixels: expectedUp2)),
              "多次前插：吸顶栏仍是首帧那 2 行，新内容按最新在前插入吸顶栏后")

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
    // 向上滚：预览取画布最顶部（吸顶栏 + 最新内容）
    if let topPreview = tallPreviewBuffer.makePreviewCGImage(pixelWidth: 4, viewportAspect: 1,
                                                              anchor: .top),
       let topOut = PixelBuffer(cgImage: topPreview) {
        let firstOutRow = Array(topOut.pixels[0..<(4 * 4)])
        let firstSrcRow = Array(tallSrc.pixels[0..<(4 * 4)])
        tb.expect(firstOutRow == firstSrcRow, "anchor .top 预览取画布最顶部")
    } else {
        tb.expect(false, "top 预览生成失败")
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

    // MARK: - 导出快照不可变（写时复制：导出后画布继续 append / memmove / realloc 不改写已导出图）

    let cowSource = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(cowSource.append(frame), "COW 用例首帧 append")
    if let snapshot = cowSource.makeCGImage() {
        tb.expect(cowSource.appendDown(frame: nextRows, newLines: 3, crossShift: 0), "导出后画布仍可继续 append")
        if let snapBack = PixelBuffer(cgImage: snapshot) {
            tb.expect(snapBack == frame, "导出后继续 append 不改写已导出 CGImage")
        } else {
            tb.expect(false, "COW 快照读回失败")
        }
        tb.expect(cowSource.equals(PixelBuffer(width: W, height: H + 3,
                                               pixels: frame.pixels + nextRows.pixels)),
                  "COW 后画布本身内容正确")
    } else {
        tb.expect(false, "COW 导出失败")
    }

    let cowUp = CanvasBuffer(width: W, maxRows: 40)
    tb.expect(cowUp.append(frame), "COW 向上用例首帧")
    if let upSnapshot = cowUp.makeCGImage() {
        tb.expect(cowUp.prepareUpward(), "导出后 prepareUpward 触发写时复制并成功")
        if let upBack = PixelBuffer(cgImage: upSnapshot) {
            tb.expect(upBack == frame, "prepareUpward memmove 不改写已导出图像")
        } else {
            tb.expect(false, "COW 向上快照读回失败")
        }
    } else {
        tb.expect(false, "COW 向上导出失败")
    }

    // 导出后再次导出（没有写入）共享同一份存储，互相不干扰
    let cowTwice = CanvasBuffer(width: W, maxRows: 16)
    tb.expect(cowTwice.append(frame), "COW 双导出首帧")
    if let imgA = cowTwice.makeCGImage(), let imgB = cowTwice.makeCGImage(),
       let backA = PixelBuffer(cgImage: imgA), let backB = PixelBuffer(cgImage: imgB) {
        tb.expect(backA == frame && backB == frame, "连续两次导出均可读且一致")
    } else {
        tb.expect(false, "COW 连续导出失败")
    }

    // PixelBuffer 导出后改写源数组（触发 Array CoW）不应影响已导出图像
    var mutableSource = cbContent(width: W, height: 4, seed: 77)
    if let pbImage = mutableSource.makeCGImage() {
        mutableSource.pixels[0] = mutableSource.pixels[0] &+ 1
        if let pbBack = PixelBuffer(cgImage: pbImage) {
            tb.expect(pbBack == cbContent(width: W, height: 4, seed: 77),
                      "PixelBuffer 导出后改写源数组不影响已导出图像（CoW）")
        } else {
            tb.expect(false, "PixelBuffer CoW 快照读回失败")
        }
    } else {
        tb.expect(false, "PixelBuffer CoW 导出失败")
    }

    // MARK: - appendUp 边界校验 / ImageTranspose 乘法溢出

    let upGuard = CanvasBuffer(width: W, maxRows: 10)
    let smallUpFrame = cbContent(width: W, height: 6, seed: 61)
    tb.expect(upGuard.append(smallUpFrame), "appendUp 边界用例首帧")
    tb.expect(upGuard.prepareUpward(), "appendUp 边界用例 prepareUpward")
    let tallBandSource = CanvasBuffer(width: W, maxRows: 20)
    tb.expect(tallBandSource.append(cbContent(width: W, height: 12, seed: 62)), "appendUp 边界用例源帧")
    tb.expect(!upGuard.appendUp(frame: tallBandSource.view, newLines: 1, topBand: 10, trailingBand: 0),
              "topBand 超过当前画布高度 / 超 maxRows → appendUp 拒绝")
    tb.expectEqual(upGuard.height, 6, "appendUp 拒绝后高度不变")
    tb.expect(upGuard.appendUp(frame: tallBandSource.view, newLines: 1, topBand: 0, trailingBand: 0,
                               crossShift: 1), "合法的 appendUp 仍可执行")
    tb.expectEqual(upGuard.height, 7, "合法 appendUp 后高度 +1")

    let overflowView = CanvasView(base: CanvasView.emptyPointer,
                                  width: Int.max / 2, height: Int.max / 2)
    let overflowTransposed = ImageTranspose.transposed(overflowView)
    tb.expect(overflowTransposed.width == 0 && overflowTransposed.height == 0 &&
              overflowTransposed.pixels.isEmpty,
              "ImageTranspose 尺寸乘法溢出时返回空图而不崩溃")

    // MARK: - 兜底内存后端（纯函数按环境变量解析 / init 可注入；Release 生产开关不读环境变量）

    tb.expect(CanvasBuffer.forceMemoryBackend(environment: ["TSHOT_CANVAS_RAM": "1"]),
              "纯函数识别 TSHOT_CANVAS_RAM=1")
    tb.expect(!CanvasBuffer.forceMemoryBackend(environment: [:]),
              "纯函数缺环境变量 → false")
    tb.expect(!CanvasBuffer.forceMemoryBackend(environment: ["TSHOT_CANVAS_RAM": "true"]),
              "纯函数只认 1")
    let ram = CanvasBuffer(width: W, maxRows: 40, forceMemory: true)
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

    // 内存后端 + 向上插入：prepareUpward 预分配 maxRows 并挪到末尾，appendUp 结果与 mmap 一致
    let ramUp = CanvasBuffer(width: W, maxRows: 40, forceMemory: true)
    tb.expect(!ramUp.isMapped, "内存后端向上画布")
    tb.expect(ramUp.append(frame), "内存后端向上首帧")
    tb.expect(ramUp.prepareUpward(), "内存后端 prepareUpward")
    tb.expectEqual(ramUp.startRow, 32, "内存后端 startRow = 32")
    tb.expect(ramUp.appendUp(frame: upSource.view, newLines: 3, topBand: 2, trailingBand: 2),
              "内存后端 appendUp")
    tb.expect(ramUp.equals(PixelBuffer(width: W, height: 11, pixels: expectedUp)),
              "内存后端 appendUp 结果与 mmap 一致")
    if let ramUpImage = ramUp.makeCGImage(), let ramUpBack = PixelBuffer(cgImage: ramUpImage) {
        tb.expect(ramUpBack == ramUp.toPixelBuffer(), "内存后端向上画布 CGImage 读回一致")
    } else {
        tb.expect(false, "内存后端向上画布 CGImage 失败")
    }

    // 内存后端导出后再扩容（realloc）：旧存储被快照保留，已导出 CGImage 内容不变
    let cowRam = CanvasBuffer(width: W, maxRows: 300, forceMemory: true)
    tb.expect(cowRam.append(frame), "COW 内存后端首帧")
    if let ramSnapshot = cowRam.makeCGImage() {
        var ramAppendOK = true
        for i in 0..<20 {
            let rows = cbContent(width: W, height: 13, seed: i + 200)
            ramAppendOK = ramAppendOK && cowRam.appendDown(frame: rows, newLines: 13, crossShift: 0)
        }
        tb.expect(ramAppendOK, "COW 内存后端导出后扩容追加成功")
        if let ramBack = PixelBuffer(cgImage: ramSnapshot) {
            tb.expect(ramBack == frame, "内存后端 realloc 不改写已导出 CGImage")
        } else {
            tb.expect(false, "COW 内存后端快照读回失败")
        }
    } else {
        tb.expect(false, "COW 内存后端导出失败")
    }

    // 超出初始容量（触发内存后端 realloc）仍正确
    let big = CanvasBuffer(width: W, maxRows: 20)
    // 上面这个还是 mmap（未注入强制内存）；构造内存后端大增长
    let grow = CanvasBuffer(width: W, maxRows: 300, forceMemory: true)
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

    // MARK: - 一次性渲染输出（renderImage：mmap 画布，与旧堆上 CGContext 逐字节一致；支持 BGRA 布局）

    let rW = 13, rH = 9
    let renderInput = cbContent(width: rW, height: rH, seed: 77)
    let device = CGColorSpaceCreateDeviceRGB()
    if let renderInputImage = renderInput.makeCGImage() {
        let mappedRGBA = CanvasBuffer.renderImage(width: rW, height: rH, colorSpace: device) { ctx in
            ctx.interpolationQuality = .none
            ctx.clear(CGRect(x: 0, y: 0, width: rW, height: rH))
            ctx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
        }
        let heapRGBAImage: CGImage? = {
            guard let ctx = CGContext(data: nil, width: rW, height: rH, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: device,
                                      bitmapInfo: CanvasBuffer.defaultBitmapInfo.rawValue) else { return nil }
            ctx.interpolationQuality = .none
            ctx.clear(CGRect(x: 0, y: 0, width: rW, height: rH))
            ctx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
            return ctx.makeImage()
        }()
        tb.expect(mappedRGBA != nil, "renderImage 应导出 RGBA 图")
        if let mappedRGBA, let heapRGBAImage {
            tb.expectEqual(mappedRGBA.width, rW, "renderImage 输出宽 = 传入宽")
            tb.expectEqual(mappedRGBA.height, rH, "renderImage 输出高 = 传入高")
            tb.expect(mappedRGBA.colorSpace == device, "renderImage 保留传入色域（DeviceRGB）")
            tb.expect(mappedRGBA.bitmapInfo == CanvasBuffer.defaultBitmapInfo,
                      "renderImage 默认位图布局仍是 premultipliedLast")
            tb.expectEqual(PixelBuffer(cgImage: mappedRGBA)?.pixels,
                           PixelBuffer(cgImage: heapRGBAImage)?.pixels,
                           "renderImage 输出像素与旧堆上 context 逐字节一致")
        }

        // P3 色域透传 + 像素与旧堆上 P3 context 一致
        if let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
            let mappedP3 = CanvasBuffer.renderImage(width: rW, height: rH, colorSpace: p3) { ctx in
                ctx.interpolationQuality = .none
                ctx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
            }
            let heapP3: CGImage? = {
                guard let ctx = CGContext(data: nil, width: rW, height: rH, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: p3,
                                          bitmapInfo: CanvasBuffer.defaultBitmapInfo.rawValue) else { return nil }
                ctx.interpolationQuality = .none
                ctx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
                return ctx.makeImage()
            }()
            tb.expect(mappedP3?.colorSpace == p3, "renderImage 输出带传入的 P3 色域")
            if let mappedP3, let heapP3 {
                tb.expectEqual(PixelBuffer(cgImage: mappedP3)?.pixels,
                               PixelBuffer(cgImage: heapP3)?.pixels,
                               "renderImage P3 输出像素与旧堆上 context 逐字节一致")
            } else {
                tb.expect(false, "renderImage P3 对比应成功")
            }
        }

        // BGRA 位图布局（CGImageCompactCopy 用）：布局位与原始字节和旧堆上 context 一致
        let bgraInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)
        let bgraCanvas = CanvasBuffer(width: rW, maxRows: rH, colorSpace: device, bitmapInfo: bgraInfo)
        if let bgraCtx = bgraCanvas.makeRenderContext() {
            bgraCtx.interpolationQuality = .none
            bgraCtx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
            bgraCanvas.finishRender()
            if let bgraImage = bgraCanvas.makeCGImage(),
               let refBgraCtx = CGContext(data: nil, width: rW, height: rH, bitsPerComponent: 8,
                                          bytesPerRow: rW * 4, space: device, bitmapInfo: bgraInfo.rawValue),
               let refBgraBase = refBgraCtx.data,
               let bgraData = bgraImage.dataProvider?.data {
                refBgraCtx.interpolationQuality = .none
                refBgraCtx.draw(renderInputImage, in: CGRect(x: 0, y: 0, width: rW, height: rH))
                tb.expect(bgraImage.bitmapInfo == bgraInfo, "BGRA 画布导出保留 BGRA 预乘位图布局")
                let refBytes = [UInt8](UnsafeBufferPointer(start: refBgraBase.assumingMemoryBound(to: UInt8.self),
                                                           count: rW * rH * 4))
                tb.expectEqual([UInt8](bgraData as Data), refBytes,
                               "BGRA 画布输出原始字节与旧堆上 context 逐字节一致")
            } else {
                tb.expect(false, "BGRA 画布导出 / 参照应成功")
            }
        } else {
            tb.expect(false, "BGRA 空画布应能建渲染 context")
        }
    } else {
        tb.expect(false, "渲染输入图应能建立")
    }

    // 零尺寸直接返回 nil，不回调绘制
    var didDrawZero = false
    let zeroOut = CanvasBuffer.renderImage(width: 0, height: rH, colorSpace: device) { _ in didDrawZero = true }
    tb.expect(zeroOut == nil, "renderImage 零宽 → nil")
    tb.expect(!didDrawZero, "renderImage 零尺寸不回调绘制")

    // MARK: - 结果

    if tb.failures == 0 {
        print("✅ 画布存储（CanvasBuffer）\(tb.checks) 项断言全部通过")
    } else {
        print("❌ 画布存储（CanvasBuffer）\(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
