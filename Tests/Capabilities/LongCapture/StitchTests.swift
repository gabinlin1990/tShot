import Foundation
import CoreGraphics

private let tb = TestBed("StitchTests.swift")

// 长图拼接能力层单测：合成图像 → 算位移 → 拼画布（纯内存，不需要屏幕录制/界面）

/// 生成一张“虚拟长内容”：每个位置的像素都由坐标哈希出来，保证不同位置可区分（平移后能唯一对齐）
private func makeContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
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

/// 从大图里裁一块（左上原点）
private func cropBuffer(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
        let srcStart = ((y + row) * buffer.width + x) * 4
        let dstStart = row * width * 4
        data.replaceSubrange(dstStart..<dstStart + width * 4,
                             with: buffer.pixels[srcStart..<srcStart + width * 4])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 给 RGB 加一个小的确定性噪声（模拟截图压缩/轻微渲染差异），alpha 不动
private func addNoise(_ buffer: PixelBuffer, amount: Int = 2, seed: Int = 7) -> PixelBuffer {
    var data = buffer.pixels
    var i = 0
    var counter = UInt32(seed)
    while i < data.count {
        counter = counter &* 1664525 &+ 1013904223
        let delta = Int((counter >> 16) % UInt32(amount * 2 + 1)) - amount
        for channel in 0..<3 {
            let value = Int(data[i + channel]) + delta
            data[i + channel] = UInt8(max(0, min(255, value)))
        }
        i += 4
    }
    return PixelBuffer(width: buffer.width, height: buffer.height, pixels: data)
}


/// 比较两个 PixelBuffer（不一致时只报首个差异位置，不把整个数组打出来）
/// 跑长图拼接单测，返回失败断言数（0 = 全过）
func runStitchTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 帧宽 96、帧高 120；虚拟长内容 96 x 420
    let content = makeContent(width: 96, height: 420)
    let W = 96, H = 120

    func frame(y: Int) -> PixelBuffer {
        cropBuffer(content, x: 0, y: y, width: W, height: H)
    }

    // ============================================================
    // MARK: - 配准：单步位移（向下滚 48 像素）
    // ============================================================

    let f0 = frame(y: 0)
    let f1 = frame(y: 48)
    switch ScrollStitch.align(frame: f1, canvas: f0, direction: .down) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "向下滚 48 像素 → 算出的位移 = 48（不是我们发的值）")
        tb.expect(alignment.cost <= 0.01, "完全一致的画面重叠区色差 ≈ 0，实际 \(alignment.cost)")
    case .failure(let failure):
        tb.expect(false, "配准不该失败：\(failure)")
    }

    // ============================================================
    // MARK: - 垂直向下：单步拼接
    // ============================================================

    var stitcher = TestStitcher(direction: .down)
    tb.expectEqual(stitcher.add(f0), .started, "第一帧 → started")
    tb.expectEqual(stitcher.add(f1), .appended(newLines: 48), "第二帧 → 拼入 48 行")
    tb.expectBufferEqual(stitcher.image, cropBuffer(content, x: 0, y: 0, width: W, height: 168), "拼完的长图 == 内容 0..168 行（逐像素一致）")

    // ============================================================
    // MARK: - 垂直向下：多步累加（位移各不相同）
    // ============================================================

    var multi = TestStitcher(direction: .down)
    tb.expectEqual(multi.add(frame(y: 0)), .started, "多步：第 1 帧")
    tb.expectEqual(multi.add(frame(y: 45)), .appended(newLines: 45), "多步：第 2 帧位移 45")
    tb.expectEqual(multi.add(frame(y: 90)), .appended(newLines: 45), "多步：第 3 帧位移 45")
    tb.expectEqual(multi.add(frame(y: 140)), .appended(newLines: 50), "多步：第 4 帧位移 50")
    tb.expectBufferEqual(multi.image, cropBuffer(content, x: 0, y: 0, width: W, height: 260), "多步拼完 == 内容 0..260 行")

    // ============================================================
    // MARK: - 画面没动（到底了 / 没滚成）
    // ============================================================

    var still = TestStitcher(direction: .down)
    still.add(frame(y: 0))
    tb.expectEqual(still.add(frame(y: 0)), .unchanged, "同一帧再喂一次 → unchanged")
    tb.expectBufferEqual(still.image, f0, "unchanged 时画布不变")

    // 到底：最后一帧重复
    var atEnd = TestStitcher(direction: .down)
    atEnd.add(frame(y: 240))
    tb.expectEqual(atEnd.add(frame(y: 240)), .unchanged, "滚到底后重复帧 → unchanged")

    // ============================================================
    // MARK: - 噪声容忍：轻微渲染差异仍能对齐
    // ============================================================

    let noisy = addNoise(f1)
    switch ScrollStitch.align(frame: noisy, canvas: f0, direction: .down) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "带 ±2 噪声仍算出 48")
        tb.expect(alignment.cost > 0 && alignment.cost <= StitchConfig.default.maxMeanDiff,
                 "噪声后的色差在阈值内，实际 \(alignment.cost)")
    case .failure(let failure):
        tb.expect(false, "带轻微噪声不该失败：\(failure)")
    }

    // ============================================================
    // MARK: - 大片空白页面：整块平均差会被稀释，必须逐行判定（不乱拼 / 不误判没动）
    // ============================================================

    // 白底 + 稀疏内容块（模拟文章页：文字块之间是大片空白）
    var blankData = [UInt8](repeating: 250, count: W * 400 * 4)
    for i in stride(from: 3, to: blankData.count, by: 4) { blankData[i] = 255 }
    var bseed: UInt32 = 3
    func brnd() -> UInt8 { bseed = bseed &* 1664525 &+ 1013904223; return UInt8((bseed >> 16) & 0xFF) }
    for block in 0..<4 {
        let start = block * 100 + 10   // 每 100 行里只有 10 行有字，其余 90 行是空白
        for row in start..<(start + 10) {
            for x in 0..<W {
                let i = (row * W + x) * 4
                blankData[i] = brnd(); blankData[i + 1] = brnd(); blankData[i + 2] = brnd()
            }
        }
    }
    let blankPage = PixelBuffer(width: W, height: 400, pixels: blankData)
    func blankFrame(_ y: Int) -> PixelBuffer { cropBuffer(blankPage, x: 0, y: y, width: W, height: H) }

    // 滚 30 行：重叠区 90 行里大半是空白 —— 旧逻辑看整块平均差会被稀释
    switch ScrollStitch.align(frame: blankFrame(30), canvas: blankFrame(0), direction: .down) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 30, "空白页滚 30 行：不能被空白稀释判成「没动」或拼歪")
    case .failure(let failure):
        tb.expect(false, "空白页滚 30 行不该失败：\(failure)")
    }

    // 滚 60 行（重叠 60 行，内有 10 行文字）：同样要算出 60
    switch ScrollStitch.align(frame: blankFrame(60), canvas: blankFrame(0), direction: .down) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 60, "空白页滚 60 行要算对")
    case .failure(let failure):
        tb.expect(false, "空白页滚 60 行不该失败：\(failure)")
    }

    // 空白页多次累加拼接：拼完要和原页面逐像素一致
    var blankStitcher = TestStitcher(direction: .down)
    blankStitcher.add(blankFrame(0))
    tb.expectEqual(blankStitcher.add(blankFrame(30)), .appended(newLines: 30), "空白页第 2 帧")
    tb.expectEqual(blankStitcher.add(blankFrame(75)), .appended(newLines: 45), "空白页第 3 帧")
    tb.expectBufferEqual(blankStitcher.image, cropBuffer(blankPage, x: 0, y: 0, width: W, height: 195),
                        "空白页累加拼完 == 原页面 0..195 行")

    // ============================================================
    // MARK: - 失败场景
    // ============================================================

    // 滚过头：位移 110（重叠只有 10 行 < minOverlap 16）→ 配准不出，判失败，画布不动
    var overScrolled = TestStitcher(direction: .down)
    overScrolled.add(f0)
    let overOutcome = overScrolled.add(frame(y: 110))
    if case .failed(let failure) = overOutcome {
        tb.expect(true, "滚过头判失败")
        if case .lowConfidence = failure { tb.expect(true, "滚过头 → lowConfidence") }
        else { tb.expect(false, "滚过头应为 lowConfidence，实际 \(failure)") }
    } else {
        tb.expect(false, "滚过头应失败，实际 \(overOutcome)")
    }
    tb.expectBufferEqual(overScrolled.image, f0, "失败时画布不变")

    // 帧太小：连最小重叠都凑不够 → insufficientOverlap
    let tinyA = makeContent(width: 20, height: 8, seed: 1)
    let tinyB = makeContent(width: 20, height: 8, seed: 2)
    tb.expectEqual(ScrollStitch.align(frame: tinyB, canvas: tinyA, direction: .down),
                  .failure(.insufficientOverlap), "帧高 8 < minOverlap 16 → insufficientOverlap")

    // 不相关画面：完全不同的内容 → lowConfidence
    let unrelated = makeContent(width: W, height: H, seed: 99)
    let unrelatedOutcome = ScrollStitch.align(frame: unrelated, canvas: f0, direction: .down)
    if case .failure(.lowConfidence) = unrelatedOutcome {
        tb.expect(true, "不相关画面 → lowConfidence")
    } else {
        tb.expect(false, "不相关画面应 lowConfidence，实际 \(unrelatedOutcome)")
    }

    // 尺寸不一致（宽度不同）
    let wrongWidth = makeContent(width: 80, height: H, seed: 5)
    tb.expectEqual(ScrollStitch.align(frame: wrongWidth, canvas: f0, direction: .down),
                  .failure(.sizeMismatch), "宽度对不上 → sizeMismatch")

    // ============================================================
    // MARK: - 最大长度上限
    // ============================================================

    var limited = TestStitcher(direction: .down, config: StitchConfig(maxLength: 200))
    limited.add(frame(y: 0))                                    // 高 120
    tb.expectEqual(limited.add(frame(y: 48)), .appended(newLines: 48), "120 → 168，没超 200")
    tb.expectEqual(limited.add(frame(y: 96)), .limitReached, "168 + 48 = 216 > 200 → limitReached")
    tb.expectBufferEqual(limited.image, cropBuffer(content, x: 0, y: 0, width: W, height: 168), "limitReached 时画布保持 168 行")

    // ============================================================
    // MARK: - PixelBuffer ⇄ CGImage 互转（方向正确：第 0 行是顶部）
    // ============================================================

    // 2x2 直接构造 CGImage：上红下蓝（RGB 顺序，行优先）
    let rawTopRed: [UInt8] = [
        255, 0, 0, 255,   255, 0, 0, 255,   // 顶部一行红
        0, 0, 255, 255,   0, 0, 255, 255,   // 底部一行蓝
    ]
    if let provider = CGDataProvider(data: Data(rawTopRed) as CFData),
       let cg = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
       let buffer = PixelBuffer(cgImage: cg) {
        tb.expectEqual(buffer.width, 2, "CGImage → buffer 宽")
        tb.expectEqual(buffer.height, 2, "CGImage → buffer 高")
        tb.expectEqual(Array(buffer.pixels[0..<3]), [255, 0, 0], "第 0 行是图像顶部（红）")
        let bottom = buffer.byteOffset(x: 0, y: 1)
        tb.expectEqual(Array(buffer.pixels[bottom..<bottom + 3]), [0, 0, 255], "最后一行是图像底部（蓝）")
    } else {
        tb.expect(false, "CGImage → PixelBuffer 失败")
    }

    // 往返：buffer → CGImage → buffer 应该逐字节一致（不翻转、不串色）
    let sample = cropBuffer(content, x: 0, y: 0, width: 16, height: 12)
    if let cg = sample.makeCGImage(), let roundTrip = PixelBuffer(cgImage: cg) {
        tb.expectEqual(roundTrip, sample, "PixelBuffer → CGImage → PixelBuffer 往返一致")
        tb.expectEqual(cg.width, 16, "导出的 CGImage 宽")
        tb.expectEqual(cg.height, 12, "导出的 CGImage 高")
    } else {
        tb.expect(false, "PixelBuffer → CGImage 失败")
    }

    // 空尺寸保护
    tb.expect(PixelBuffer(width: 0, height: 0, pixels: []).makeCGImage() == nil, "0 尺寸不产出 CGImage")

    // 整数溢出 / 非法尺寸边界：安全返回 nil / 0，不触发算术 trap
    tb.expectEqual(PixelBuffer.rowByteCount(width: 3), 12, "行字节数 = width*4")
    tb.expect(PixelBuffer.rowByteCount(width: -1) == nil, "负宽行字节数 → nil")
    tb.expect(PixelBuffer.rowByteCount(width: Int.max) == nil, "width*4 溢出 → nil")
    tb.expectEqual(PixelBuffer.pixelByteCount(width: 2, height: 3), 24, "像素字节数 = width*height*4")
    tb.expect(PixelBuffer.pixelByteCount(width: Int.max, height: 2) == nil, "width*height 溢出 → nil")
    tb.expect(PixelBuffer.pixelByteCount(width: 1, height: Int.max) == nil, "width*height*4 溢出 → nil")
    tb.expect(PixelBuffer.pixelByteCount(width: -1, height: 1) == nil, "负尺寸 → nil")
    tb.expect(PixelBuffer(width: Int.max, height: 2, rgba: (0, 0, 0, 255)) == nil, "超大 rgba 构造 → nil")
    tb.expect(PixelBuffer(width: Int.max, height: 1, rgba: (0, 0, 0, 255)) == nil, "width*4 溢出的 rgba 构造 → nil")
    if let filled = PixelBuffer(width: 2, height: 1, rgba: (1, 2, 3, 4)) {
        tb.expectEqual(Array(filled.pixels), [1, 2, 3, 4, 1, 2, 3, 4], "rgba 构造按像素铺满")
    } else {
        tb.expect(false, "合法尺寸 rgba 构造应成功")
    }
    let zeroSize = PixelBuffer(width: 0, height: 0, pixels: [])
    tb.expectEqual(zeroSize.byteOffset(x: 0, y: 0), 0, "空缓冲 byteOffset = 0")
    tb.expectEqual(zeroSize.byteOffset(x: Int.max, y: Int.max), 0, "越界 / 溢出 byteOffset 安全返回 0")
    let twoByTwo = PixelBuffer(width: 2, height: 2, pixels: [UInt8](repeating: 0, count: 16))
    tb.expectEqual(twoByTwo.byteOffset(x: 1, y: 1), 12, "合法坐标 byteOffset 正确")
    tb.expectEqual(twoByTwo.byteOffset(x: 2, y: 0), 0, "x 越界 → 0")
    tb.expectEqual(twoByTwo.byteOffset(x: -1, y: 0), 0, "负 x → 0")
    tb.expectEqual(twoByTwo.byteOffset(x: 0, y: 2), 0, "y 越界 → 0")
    tb.expect(twoByTwo.makeCGImage() != nil, "正常尺寸 makeCGImage 成功")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 长图拼接 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长图拼接 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
