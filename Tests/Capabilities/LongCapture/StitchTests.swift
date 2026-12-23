import Foundation
import CoreGraphics

// 长图拼接能力层单测：合成图像 → 算位移 → 拼画布（纯内存，不需要屏幕录制/界面）
private var stitchFailures = 0
private var stitchChecks = 0

private func stExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    stitchChecks += 1
    if !condition {
        stitchFailures += 1
        print("  ✗ StitchTests.swift:\(line)  \(message)")
    }
}

private func stExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    stExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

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
private func stExpectBufferEqual(_ actual: PixelBuffer?, _ expected: PixelBuffer, _ message: String, line: Int = #line) {
    guard let actual else {
        stExpect(false, "\(message)：实际为 nil", line: line)
        return
    }
    guard actual.width == expected.width, actual.height == expected.height else {
        stExpect(false, "\(message)：尺寸期望 \(expected.width)x\(expected.height)，实际 \(actual.width)x\(actual.height)", line: line)
        return
    }
    if let first = actual.pixels.indices.first(where: { actual.pixels[$0] != expected.pixels[$0] }) {
        let pixel = first / 4
        stExpect(false, "\(message)：像素不一致，首个差异在 (\(pixel % actual.width), \(pixel / actual.width))，实际 \(actual.pixels[first]) 期望 \(expected.pixels[first])", line: line)
        return
    }
    stExpect(true, message, line: line)
}

/// 跑长图拼接单测，返回失败断言数（0 = 全过）
func runStitchTests() -> Int {
    stitchFailures = 0
    stitchChecks = 0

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
        stExpectEqual(alignment.newLines, 48, "向下滚 48 像素 → 算出的位移 = 48（不是我们发的值）")
        stExpect(alignment.cost <= 0.01, "完全一致的画面重叠区色差 ≈ 0，实际 \(alignment.cost)")
    case .failure(let failure):
        stExpect(false, "配准不该失败：\(failure)")
    }

    // ============================================================
    // MARK: - 垂直向下：单步拼接
    // ============================================================

    var stitcher = LongImageStitcher(direction: .down)
    stExpectEqual(stitcher.add(f0), .started, "第一帧 → started")
    stExpectEqual(stitcher.add(f1), .appended(newLines: 48), "第二帧 → 拼入 48 行")
    stExpectBufferEqual(stitcher.image, cropBuffer(content, x: 0, y: 0, width: W, height: 168), "拼完的长图 == 内容 0..168 行（逐像素一致）")

    // ============================================================
    // MARK: - 垂直向下：多步累加（位移各不相同）
    // ============================================================

    var multi = LongImageStitcher(direction: .down)
    stExpectEqual(multi.add(frame(y: 0)), .started, "多步：第 1 帧")
    stExpectEqual(multi.add(frame(y: 45)), .appended(newLines: 45), "多步：第 2 帧位移 45")
    stExpectEqual(multi.add(frame(y: 90)), .appended(newLines: 45), "多步：第 3 帧位移 45")
    stExpectEqual(multi.add(frame(y: 140)), .appended(newLines: 50), "多步：第 4 帧位移 50")
    stExpectBufferEqual(multi.image, cropBuffer(content, x: 0, y: 0, width: W, height: 260), "多步拼完 == 内容 0..260 行")

    // ============================================================
    // MARK: - 画面没动（到底了 / 没滚成）
    // ============================================================

    var still = LongImageStitcher(direction: .down)
    still.add(frame(y: 0))
    stExpectEqual(still.add(frame(y: 0)), .unchanged, "同一帧再喂一次 → unchanged")
    stExpectBufferEqual(still.image, f0, "unchanged 时画布不变")

    // 到底：最后一帧重复
    var atEnd = LongImageStitcher(direction: .down)
    atEnd.add(frame(y: 240))
    stExpectEqual(atEnd.add(frame(y: 240)), .unchanged, "滚到底后重复帧 → unchanged")

    // ============================================================
    // MARK: - 噪声容忍：轻微渲染差异仍能对齐
    // ============================================================

    let noisy = addNoise(f1)
    switch ScrollStitch.align(frame: noisy, canvas: f0, direction: .down) {
    case .success(let alignment):
        stExpectEqual(alignment.newLines, 48, "带 ±2 噪声仍算出 48")
        stExpect(alignment.cost > 0 && alignment.cost <= StitchConfig.default.maxMeanDiff,
                 "噪声后的色差在阈值内，实际 \(alignment.cost)")
    case .failure(let failure):
        stExpect(false, "带轻微噪声不该失败：\(failure)")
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
        stExpectEqual(alignment.newLines, 30, "空白页滚 30 行：不能被空白稀释判成「没动」或拼歪")
    case .failure(let failure):
        stExpect(false, "空白页滚 30 行不该失败：\(failure)")
    }

    // 滚 60 行（重叠 60 行，内有 10 行文字）：同样要算出 60
    switch ScrollStitch.align(frame: blankFrame(60), canvas: blankFrame(0), direction: .down) {
    case .success(let alignment):
        stExpectEqual(alignment.newLines, 60, "空白页滚 60 行要算对")
    case .failure(let failure):
        stExpect(false, "空白页滚 60 行不该失败：\(failure)")
    }

    // 空白页多次累加拼接：拼完要和原页面逐像素一致
    var blankStitcher = LongImageStitcher(direction: .down)
    blankStitcher.add(blankFrame(0))
    stExpectEqual(blankStitcher.add(blankFrame(30)), .appended(newLines: 30), "空白页第 2 帧")
    stExpectEqual(blankStitcher.add(blankFrame(75)), .appended(newLines: 45), "空白页第 3 帧")
    stExpectBufferEqual(blankStitcher.image, cropBuffer(blankPage, x: 0, y: 0, width: W, height: 195),
                        "空白页累加拼完 == 原页面 0..195 行")

    // ============================================================
    // MARK: - 失败场景
    // ============================================================

    // 滚过头：位移 110（重叠只有 10 行 < minOverlap 16）→ 配准不出，判失败，画布不动
    var overScrolled = LongImageStitcher(direction: .down)
    overScrolled.add(f0)
    let overOutcome = overScrolled.add(frame(y: 110))
    if case .failed(let failure) = overOutcome {
        stExpect(true, "滚过头判失败")
        if case .lowConfidence = failure { stExpect(true, "滚过头 → lowConfidence") }
        else { stExpect(false, "滚过头应为 lowConfidence，实际 \(failure)") }
    } else {
        stExpect(false, "滚过头应失败，实际 \(overOutcome)")
    }
    stExpectBufferEqual(overScrolled.image, f0, "失败时画布不变")

    // 帧太小：连最小重叠都凑不够 → insufficientOverlap
    let tinyA = makeContent(width: 20, height: 8, seed: 1)
    let tinyB = makeContent(width: 20, height: 8, seed: 2)
    stExpectEqual(ScrollStitch.align(frame: tinyB, canvas: tinyA, direction: .down),
                  .failure(.insufficientOverlap), "帧高 8 < minOverlap 16 → insufficientOverlap")

    // 不相关画面：完全不同的内容 → lowConfidence
    let unrelated = makeContent(width: W, height: H, seed: 99)
    let unrelatedOutcome = ScrollStitch.align(frame: unrelated, canvas: f0, direction: .down)
    if case .failure(.lowConfidence) = unrelatedOutcome {
        stExpect(true, "不相关画面 → lowConfidence")
    } else {
        stExpect(false, "不相关画面应 lowConfidence，实际 \(unrelatedOutcome)")
    }

    // 尺寸不一致（宽度不同）
    let wrongWidth = makeContent(width: 80, height: H, seed: 5)
    stExpectEqual(ScrollStitch.align(frame: wrongWidth, canvas: f0, direction: .down),
                  .failure(.sizeMismatch), "宽度对不上 → sizeMismatch")

    // ============================================================
    // MARK: - 垂直向上：新内容从顶部进来，往前拼
    // ============================================================

    var up = LongImageStitcher(direction: .up)
    stExpectEqual(up.add(frame(y: 240)), .started, "向上滚：从 240 开始")
    stExpectEqual(up.add(frame(y: 192)), .appended(newLines: 48), "向上滚 48 → 顶部拼 48 行")
    stExpectEqual(up.add(frame(y: 144)), .appended(newLines: 48), "再向上滚 48")
    stExpectBufferEqual(up.image, cropBuffer(content, x: 0, y: 144, width: W, height: 216), "向上滚拼完 == 内容 144..360 行")

    // ============================================================
    // MARK: - 水平方向（向右 / 向左）
    // 虚拟长内容 420 x 96，帧 120 x 96
    // ============================================================

    let wide = makeContent(width: 420, height: 96)

    func wideFrame(x: Int) -> PixelBuffer {
        cropBuffer(wide, x: x, y: 0, width: 120, height: 96)
    }

    var toRight = LongImageStitcher(direction: .right)
    stExpectEqual(toRight.add(wideFrame(x: 0)), .started, "向右滚：第 1 帧")
    stExpectEqual(toRight.add(wideFrame(x: 48)), .appended(newLines: 48), "向右滚 48 → 右侧拼 48 列")
    stExpectEqual(toRight.add(wideFrame(x: 96)), .appended(newLines: 48), "向右再滚 48")
    stExpectBufferEqual(toRight.image, cropBuffer(wide, x: 0, y: 0, width: 216, height: 96), "向右滚拼完 == 内容 0..216 列")

    var toLeft = LongImageStitcher(direction: .left)
    stExpectEqual(toLeft.add(wideFrame(x: 240)), .started, "向左滚：从 240 开始")
    stExpectEqual(toLeft.add(wideFrame(x: 192)), .appended(newLines: 48), "向左滚 48 → 左侧拼 48 列")
    stExpectEqual(toLeft.add(wideFrame(x: 144)), .appended(newLines: 48), "再向左滚 48")
    stExpectBufferEqual(toLeft.image, cropBuffer(wide, x: 144, y: 0, width: 216, height: 96), "向左滚拼完 == 内容 144..360 列")

    // 水平方向画面没动
    var rightStill = LongImageStitcher(direction: .right)
    rightStill.add(wideFrame(x: 0))
    stExpectEqual(rightStill.add(wideFrame(x: 0)), .unchanged, "水平同帧 → unchanged")

    // 水平方向配准失败（换了张完全不同的图）
    let unrelatedWide = makeContent(width: 120, height: 96, seed: 321)
    let rightFail = ScrollStitch.align(frame: unrelatedWide, canvas: wideFrame(x: 0), direction: .right)
    if case .failure(.lowConfidence) = rightFail {
        stExpect(true, "水平不相关画面 → lowConfidence")
    } else {
        stExpect(false, "水平不相关画面应 lowConfidence，实际 \(rightFail)")
    }

    // ============================================================
    // MARK: - 最大长度上限
    // ============================================================

    var limited = LongImageStitcher(direction: .down, config: StitchConfig(maxLength: 200))
    limited.add(frame(y: 0))                                    // 高 120
    stExpectEqual(limited.add(frame(y: 48)), .appended(newLines: 48), "120 → 168，没超 200")
    stExpectEqual(limited.add(frame(y: 96)), .limitReached, "168 + 48 = 216 > 200 → limitReached")
    stExpectBufferEqual(limited.image, cropBuffer(content, x: 0, y: 0, width: W, height: 168), "limitReached 时画布保持 168 行")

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
        stExpectEqual(buffer.width, 2, "CGImage → buffer 宽")
        stExpectEqual(buffer.height, 2, "CGImage → buffer 高")
        stExpectEqual(Array(buffer.pixels[0..<3]), [255, 0, 0], "第 0 行是图像顶部（红）")
        let bottom = buffer.byteOffset(x: 0, y: 1)
        stExpectEqual(Array(buffer.pixels[bottom..<bottom + 3]), [0, 0, 255], "最后一行是图像底部（蓝）")
    } else {
        stExpect(false, "CGImage → PixelBuffer 失败")
    }

    // 往返：buffer → CGImage → buffer 应该逐字节一致（不翻转、不串色）
    let sample = cropBuffer(content, x: 0, y: 0, width: 16, height: 12)
    if let cg = sample.makeCGImage(), let roundTrip = PixelBuffer(cgImage: cg) {
        stExpectEqual(roundTrip, sample, "PixelBuffer → CGImage → PixelBuffer 往返一致")
        stExpectEqual(cg.width, 16, "导出的 CGImage 宽")
        stExpectEqual(cg.height, 12, "导出的 CGImage 高")
    } else {
        stExpect(false, "PixelBuffer → CGImage 失败")
    }

    // 空尺寸保护
    stExpect(PixelBuffer(width: 0, height: 0, pixels: []).makeCGImage() == nil, "0 尺寸不产出 CGImage")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if stitchFailures == 0 {
        print("✅ 长图拼接 \(stitchChecks) 项断言全部通过")
    } else {
        print("❌ 长图拼接 \(stitchFailures)/\(stitchChecks) 项断言失败")
    }
    return stitchFailures
}
