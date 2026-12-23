import CoreGraphics
import Foundation

// 长截图抓帧侧单测（纯逻辑）：
// - 抓帧节奏 CapturePacer（滚太快就加密采样、画面没动就放慢）
// - 固定元素条带检测 FixedBandDetector（吸顶栏 / 底部工具栏 / 侧边栏）
// - 带固定条带的配准与拼接（ScrollStitch + LongCaptureSession）：能拼上、且绝不把固定条带重复拼进长图
private var capFailures = 0
private var capChecks = 0

private func capExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    capChecks += 1
    if !condition {
        capFailures += 1
        print("  ✗ LongCaptureCaptureTests.swift:\(line)  \(message)")
    }
}

private func capExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    capExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func capExpectClose(_ actual: Double, _ expected: Double, _ message: String, tolerance: Double = 0.0001, line: Int = #line) {
    capExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func capExpectBufferEqual(_ actual: PixelBuffer?, _ expected: PixelBuffer, _ message: String, line: Int = #line) {
    guard let actual else {
        capExpect(false, "\(message)：实际为 nil", line: line)
        return
    }
    guard actual.width == expected.width, actual.height == expected.height else {
        capExpect(false, "\(message)：尺寸期望 \(expected.width)x\(expected.height)，实际 \(actual.width)x\(actual.height)", line: line)
        return
    }
    if let first = actual.pixels.indices.first(where: { actual.pixels[$0] != expected.pixels[$0] }) {
        let pixel = first / 4
        capExpect(false, "\(message)：像素不一致，首个差异在 (\(pixel % actual.width), \(pixel / actual.width))", line: line)
        return
    }
    capExpect(true, message, line: line)
}

private func capExpectBufferEqual(_ actual: CanvasBuffer?, _ expected: PixelBuffer,
                                  _ message: String, line: Int = #line) {
    capExpectBufferEqual(actual?.toPixelBuffer(), expected, message, line: line)
}

private func capCrop(_ buffer: CanvasBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    capCrop(buffer.toPixelBuffer(), x: x, y: y, width: width, height: height)
}

/// 虚拟长内容：每个位置像素唯一（平移后能唯一对齐）
private func capContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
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

/// 带固定吸顶栏的选区画面：顶部 `band` 行每帧都一样（吸顶栏），下面是内容 rows [y + band, y + height)
private func capStickyFrame(content: PixelBuffer, header: PixelBuffer, y: Int, height: Int, band: Int) -> PixelBuffer {
    let rowBytes = content.width * 4
    var data = [UInt8](repeating: 0, count: content.width * height * 4)
    if band > 0 {
        data.replaceSubrange(0..<(band * rowBytes), with: header.pixels[0..<(band * rowBytes)])
    }
    for row in band..<height {
        let src = (y + row) * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: content.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: content.width, height: height, pixels: data)
}

/// 暗色 UI 长内容：90% 以上是近黑背景，只有稀疏的亮色「文字行」（复现浏览器暗色聊天/代码页）。
/// 这种内容下「整块平均亮度差」会被大片背景稀释，必须靠逐行比对才能区分真实位移和错位。
private func capSparseContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            data[i] = 18
            data[i + 1] = 19
            data[i + 2] = 24
            data[i + 3] = 255
        }
    }
    // 每 36 行一条「文字行」：其中 4 行有稀疏亮像素（约 1/4 列），其余全是背景
    for block in stride(from: 4, to: height - 4, by: 36) {
        let lineId = UInt32(truncatingIfNeeded: block / 36) &+ UInt32(truncatingIfNeeded: seed) &* 7919
        for row in 0..<4 {
            let y = block + row
            for x in 10..<(width - 10) {
                var h = UInt32(truncatingIfNeeded: x &* 374761393) &+ lineId &* 668265263 &+ UInt32(row &* 97)
                h = (h ^ (h >> 13)) &* 1274126177
                h = h ^ (h >> 16)
                guard (h & 0xFF) < 64 else { continue }
                let i = (y * width + x) * 4
                let v = UInt8(150 + (h >> 8) % 90)
                data[i] = v
                data[i + 1] = v
                data[i + 2] = v
            }
        }
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 从大图里裁一块（左上原点）
private func capCrop(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    let rowBytes = width * 4
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
        let src = ((y + row) * buffer.width + x) * 4
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: buffer.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 跑长截图抓帧侧单测，返回失败断言数（0 = 全过）
func runLongCaptureCaptureTests() -> Int {
    capFailures = 0
    capChecks = 0

    // ============================================================
    // MARK: - 抓帧节奏 CapturePacer
    // ============================================================

    var pacer = CapturePacer()
    capExpectClose(pacer.interval, CapturePacer.normal, "初始用常态间隔")
    capExpectClose(CapturePacer.normal, 0.045, "常态间隔 45ms（原来 90ms 的一半）")
    capExpect(CapturePacer.fastest < CapturePacer.normal && CapturePacer.normal < CapturePacer.slowest,
              "节奏区间：最快 < 常态 < 最慢")

    // 拼不上 → 加密采样
    let afterFailure = pacer.adapt(to: .failed(.lowConfidence(bestCost: 30)))
    capExpect(afterFailure < CapturePacer.normal, "拼不上 → 间隔变快（实际 \(afterFailure)）")
    capExpectEqual(pacer.failStreak, 1, "失败计数 1")
    for _ in 0..<20 { pacer.adapt(to: .failed(.lowConfidence(bestCost: 30))) }
    capExpectClose(pacer.interval, CapturePacer.fastest, "连续失败最多快到 fastest（不会更快）")
    capExpect(pacer.interval >= CapturePacer.fastest, "间隔不低于 fastest")

    // 拼上 → 回到常态
    capExpectClose(pacer.adapt(to: .appended(direction: .down, newLines: 40)), CapturePacer.normal, "拼上 → 回到常态间隔")
    capExpectEqual(pacer.failStreak, 0, "拼上后失败计数清零")

    // 画面没动：前两次不变，连续 3 次以后放慢
    capExpectClose(pacer.adapt(to: .ignored), CapturePacer.normal, "第一次没动仍用常态间隔")
    capExpectClose(pacer.adapt(to: .ignored), CapturePacer.normal, "第二次没动仍用常态间隔")
    let slowed = pacer.adapt(to: .ignored)
    capExpect(slowed > CapturePacer.normal, "连续 3 次没动 → 放慢（实际 \(slowed)）")
    for _ in 0..<20 { pacer.adapt(to: .ignored) }
    capExpectClose(pacer.interval, CapturePacer.slowest, "放慢到 slowest 就不再慢下去")

    // 到长度上限：直接放慢，没必要再密采
    var limitPacer = CapturePacer()
    capExpectClose(limitPacer.adapt(to: .limitReached), CapturePacer.slowest, "到上限 → 放到最慢")
    capExpectClose(limitPacer.interval, CapturePacer.slowest, "到上限后保持最慢")

    // 首帧 started 也算「拼上了」
    var startPacer = CapturePacer(interval: CapturePacer.slowest)
    capExpectClose(startPacer.adapt(to: .started), CapturePacer.normal, "首帧 → 回到常态间隔")

    // 间隔永远夹在区间内
    capExpectEqual(CapturePacer.clamp(0), CapturePacer.fastest, "clamp 下限")
    capExpectEqual(CapturePacer.clamp(99), CapturePacer.slowest, "clamp 上限")

    // ============================================================
    // MARK: - 速度自适应采样（快速对比位移 → 中庸的采样间隔）
    // ============================================================

    capExpectClose(CapturePacer.targetShiftFraction, 0.25, "目标位移 = 帧长 1/4")
    if let steady = CapturePacer.interval(forShiftFraction: 0.25, elapsed: 0.08) {
        capExpectClose(steady, 0.08, "位移 1/4 帧长、耗时 80ms → 间隔仍 80ms（刚好达标）")
    } else { capExpect(false, "位移 1/4 应该能算出间隔") }
    if let faster = CapturePacer.interval(forShiftFraction: 0.5, elapsed: 0.08) {
        capExpectClose(faster, 0.04, "滚快了（位移 1/2 帧长）→ 间隔减半")
    } else { capExpect(false, "位移 1/2 应该能算出间隔") }
    capExpectEqual(CapturePacer.interval(forShiftFraction: 1.5, elapsed: 0.08) ?? -1,
                   CapturePacer.fastest, "位移超过帧长 → 夹到最快")
    capExpectEqual(CapturePacer.interval(forShiftFraction: 0.01, elapsed: 0.08) ?? -1,
                   CapturePacer.slowest, "位移很小 → 夹到最慢")
    capExpect(CapturePacer.interval(forShiftFraction: 0.005, elapsed: 0.08) == nil,
              "位移太小（<1% 帧长）→ 不算速度（nil）")
    capExpect(CapturePacer.interval(forShiftFraction: 0.5, elapsed: 0) == nil, "elapsed 0 → nil")

    var speedPacer = CapturePacer()
    capExpectClose(speedPacer.adapt(toShiftFraction: 0.5, elapsed: 0.08), 0.04, "按速度更新间隔")
    capExpectClose(speedPacer.interval, 0.04, "pacer.interval 跟着变")
    speedPacer.adapt(toShiftFraction: 0.005, elapsed: 0.08)
    capExpectClose(speedPacer.interval, 0.04, "位移太小时保持当前间隔不变")

    // 快速对比：行指纹估位移
    let fcContent = capContent(width: 80, height: 400, seed: 5)
    let fc0 = capCrop(fcContent, x: 0, y: 0, width: 80, height: 100)
    let fc1 = capCrop(fcContent, x: 0, y: 30, width: 80, height: 100)
    capExpectEqual(FrameChangeProbe.estimateShift(previous: fc0, current: fc0, horizontal: false), 0,
                   "同一帧 → 位移 0")
    capExpectEqual(FrameChangeProbe.estimateShift(previous: fc0, current: fc1, horizontal: false), 30,
                   "向下滚 30 行 → 指纹估出 30")
    capExpectEqual(FrameChangeProbe.estimateShift(previous: fc1, current: fc0, horizontal: false), 30,
                   "向上滚 30 行 → 估出 30（绝对值）")
    capExpect(FrameChangeProbe.estimateShift(previous: fc0,
                                              current: capContent(width: 80, height: 100, seed: 99),
                                              horizontal: false) == nil,
              "完全不同的画面 → 估不出（nil）")
    capExpect(FrameChangeProbe.estimateShift(previous: fc0,
                                              current: capCrop(fcContent, x: 0, y: 0, width: 70, height: 100),
                                              horizontal: false) == nil,
              "尺寸不一致 → nil")
    // 水平方向：列指纹
    let fcWide = capContent(width: 400, height: 60, seed: 8)
    let fw0 = capCrop(fcWide, x: 0, y: 0, width: 100, height: 60)
    let fw1 = capCrop(fcWide, x: 25, y: 0, width: 100, height: 60)
    capExpectEqual(FrameChangeProbe.estimateShift(previous: fw0, current: fw1, horizontal: true), 25,
                   "向右滚 25 列 → 指纹估出 25")

    // ============================================================
    // MARK: - 固定元素条带检测 FixedBandDetector
    // ============================================================

    let W = 96, H = 120, BAND = 40
    let content = capContent(width: W, height: 420)
    let header = capContent(width: W, height: BAND, seed: 777)
    func sticky(y: Int) -> PixelBuffer {
        capStickyFrame(content: content, header: header, y: y, height: H, band: BAND)
    }
    func plain(y: Int) -> PixelBuffer { capCrop(content, x: 0, y: y, width: W, height: H) }

    // 吸顶栏：连续两帧在滚 → 数出 40 行固定条带
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], horizontal: false, maxLines: H / 2),
                   40, "吸顶栏 40 行 → 检测出 40")
    capExpectEqual(FixedBandDetector.trailingBand(frames: [sticky(y: 0), sticky(y: 24)], horizontal: false, maxLines: H / 2),
                   0, "同两帧的尾侧没有固定条带")

    // 画面没动（每帧一样）→ 不算固定元素
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 24), sticky(y: 24)], horizontal: false, maxLines: H / 2),
                   0, "每帧完全一样（没在滚）→ 不判固定元素")
    // 普通内容（没有固定条带）
    capExpectEqual(FixedBandDetector.leadingBand(frames: [plain(y: 0), plain(y: 24)], horizontal: false, maxLines: H / 2),
                   0, "普通滚动内容 → 没有固定条带")
    // 只有一帧 / 尺寸不一致 / 上限为 0
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0)], horizontal: false, maxLines: H / 2), 0, "只有一帧 → 0")
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), plain(y: 24)], horizontal: false, maxLines: H / 2),
                   0, "两帧尺寸一样但内容无关 → 0")
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), capCrop(content, x: 0, y: 24, width: 80, height: H)],
                                                 horizontal: false, maxLines: H / 2),
                   0, "帧宽不一致 → 0")
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], horizontal: false, maxLines: 0),
                   0, "maxLines = 0 → 0")
    // 条带高度被 maxLines 截断
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], horizontal: false, maxLines: 10),
                   10, "固定条带被 maxLines 截到 10")

    // 纯色空白顶部：逐帧一致但没有内容可比对 → 不算固定条带
    let blankHeader = PixelBuffer(width: W, height: BAND, pixels: [UInt8](repeating: 255, count: W * BAND * 4))
    func stickyBlank(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: blankHeader, y: y, height: H, band: BAND) }
    capExpectEqual(FixedBandDetector.leadingBand(frames: [stickyBlank(y: 0), stickyBlank(y: 24)],
                                                 horizontal: false, maxLines: H / 2),
                   0, "纯色空白顶部逐帧一致 → 不算固定条带")
    // 空白 + 有内容混在一起 → 仍按固定条带算
    var mixedData = [UInt8](repeating: 255, count: W * BAND * 4)
    let mixedRowBytes = W * 4
    mixedData.replaceSubrange((20 * mixedRowBytes)..<(BAND * mixedRowBytes),
                              with: header.pixels[(20 * mixedRowBytes)..<(BAND * mixedRowBytes)])
    let mixedHeader = PixelBuffer(width: W, height: BAND, pixels: mixedData)
    func stickyMixed(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: mixedHeader, y: y, height: H, band: BAND) }
    capExpectEqual(FixedBandDetector.leadingBand(frames: [stickyMixed(y: 0), stickyMixed(y: 24)],
                                                 horizontal: false, maxLines: H / 2),
                   40, "空白 + 有内容混在一起的固定条带 → 仍检测 40")

    // 底部固定工具栏（向上滚时新内容从顶部进来）
    func stickyBottom(y: Int) -> PixelBuffer {
        // 底部 band 行固定，上面是内容 [y, y + H - band)
        let rowBytes = W * 4
        var data = [UInt8](repeating: 0, count: W * H * 4)
        for row in 0..<(H - BAND) {
            let src = (y + row) * rowBytes
            let dst = row * rowBytes
            data.replaceSubrange(dst..<(dst + rowBytes), with: content.pixels[src..<(src + rowBytes)])
        }
        data.replaceSubrange((H - BAND) * rowBytes..<(H * rowBytes), with: header.pixels[0..<(BAND * rowBytes)])
        return PixelBuffer(width: W, height: H, pixels: data)
    }
    capExpectEqual(FixedBandDetector.trailingBand(frames: [stickyBottom(y: 200), stickyBottom(y: 176)],
                                                  horizontal: false, maxLines: H / 2),
                   40, "底部固定工具栏 40 行 → 尾侧检测出 40")
    capExpectEqual(FixedBandDetector.leadingBand(frames: [stickyBottom(y: 200), stickyBottom(y: 176)],
                                                 horizontal: false, maxLines: H / 2),
                   0, "底部固定工具栏不影响首侧检测")

    // 水平滚动：最左侧固定侧栏（列）
    let wideContent = capContent(width: 420, height: 96, seed: 5)
    let sideBar = capContent(width: 30, height: 96, seed: 888)
    func sidebarFrame(x: Int) -> PixelBuffer {
        var data = [UInt8](repeating: 0, count: 120 * 96 * 4)
        for row in 0..<96 {
            for col in 0..<30 {
                let dst = (row * 120 + col) * 4
                let src = (row * 30 + col) * 4
                data.replaceSubrange(dst..<(dst + 4), with: sideBar.pixels[src..<(src + 4)])
            }
            for col in 30..<120 {
                let dst = (row * 120 + col) * 4
                let src = (row * 420 + x + col) * 4
                data.replaceSubrange(dst..<(dst + 4), with: wideContent.pixels[src..<(src + 4)])
            }
        }
        return PixelBuffer(width: 120, height: 96, pixels: data)
    }
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sidebarFrame(x: 0), sidebarFrame(x: 24)],
                                                 horizontal: true, maxLines: 60),
                   30, "左侧固定侧栏 30 列 → 水平方向检测出 30")
    capExpectEqual(FixedBandDetector.leadingBand(frames: [sidebarFrame(x: 0), sidebarFrame(x: 24)],
                                                 horizontal: false, maxLines: 48),
                   0, "侧栏画面按垂直方向看不该判成顶部固定条带")

    // 指纹版（会话常驻只用指纹、不留整帧）：结论与整帧版一致，不需要水平方向时不计算列指纹
    let sigA = FrameLineSignature(frame: sticky(y: 0), includeColumns: false)!
    let sigB = FrameLineSignature(frame: sticky(y: 24), includeColumns: false)!
    capExpect(sigA.columnHashes == nil, "不检测水平方向时不算列指纹（省内存省计算）")
    capExpectEqual(FixedBandDetector.leadingBand(signatures: [sigA, sigB], horizontal: false, maxLines: H / 2),
                   40, "指纹版：吸顶栏 40 行")
    capExpectEqual(FixedBandDetector.trailingBand(signatures: [sigA, sigB], horizontal: false, maxLines: H / 2),
                   0, "指纹版：尾侧没有固定条带")
    capExpectEqual(FixedBandDetector.leadingBand(signatures: [sigB, sigB], horizontal: false, maxLines: H / 2),
                   0, "指纹版：两帧完全一样（没在滚）→ 0")
    let sigWideA = FrameLineSignature(frame: sidebarFrame(x: 0), includeColumns: true)!
    let sigWideB = FrameLineSignature(frame: sidebarFrame(x: 24), includeColumns: true)!
    capExpectEqual(FixedBandDetector.leadingBand(signatures: [sigWideA, sigWideB], horizontal: true, maxLines: 60),
                   30, "指纹版：左侧固定侧栏 30 列")

    // ============================================================
    // MARK: - 带吸顶栏的配准：探针避开固定元素
    // ============================================================

    // 不知道有吸顶栏：探针虽然能报出 0 色差，但整段重叠比对会被顶栏那 40 行带偏 → 还是拼不上
    // （所以会话必须自己检测固定条带，见下面 LongCaptureSession 的用例）
    if case .failure = ScrollStitch.align(frame: sticky(y: 24), canvas: sticky(y: 0), direction: .down) {
        capExpect(true, "不知道有吸顶栏 → 整段重叠比对被顶栏带偏，判失败")
    } else {
        capExpect(false, "不知道有吸顶栏时不该配准成功（重叠区含 40 行固定顶栏）")
    }
    // 知道有 40 行吸顶栏：探针和比对都避开它 → 位移 24 量得出来
    switch ScrollStitch.align(frame: sticky(y: 24), canvas: sticky(y: 0), direction: .down,
                              config: StitchConfig.default.withFixedBand(40)) {
    case .success(let alignment):
        capExpectEqual(alignment.newLines, 24, "知道吸顶栏 40 行 → 位移 24 量得出来")
    case .failure(let failure):
        capExpect(false, "知道吸顶栏高度时位移 24 应该能配上：\(failure)")
    }

    // 大位移（位移 70，重叠只剩 50 行，其中 40 行被顶栏占住）：不知道有吸顶栏就量不出来
    let bigStep = sticky(y: 70)
    let bigStepCanvas = sticky(y: 0)
    if case .failure = ScrollStitch.align(frame: bigStep, canvas: bigStepCanvas, direction: .down) {
        capExpect(true, "位移 70 且不知道有吸顶栏 → 量不出来（失败）")
    } else {
        capExpect(false, "位移 70 且不知道有吸顶栏时不该配准成功")
    }
    // 知道固定条带高度（40）之后就能量出来
    switch ScrollStitch.align(frame: bigStep, canvas: bigStepCanvas, direction: .down,
                              config: StitchConfig.default.withFixedBand(40)) {
    case .success(let alignment):
        capExpectEqual(alignment.newLines, 70, "知道吸顶栏 40 行 → 位移 70 也能量出来")
    case .failure(let failure):
        capExpect(false, "知道吸顶栏高度时位移 70 应该能配上：\(failure)")
    }

    // 位移大到「拼进去会把顶栏又拼一遍」（重叠 30 行 < 顶栏 40 行）→ 必须失败，不能重影
    let tooBig = sticky(y: 90)
    if case .failure = ScrollStitch.align(frame: tooBig, canvas: bigStepCanvas, direction: .down,
                                          config: StitchConfig.default.withFixedBand(40)) {
        capExpect(true, "重叠比顶栏还小（位移 90）→ 判失败，绝不把顶栏拼进长图")
    } else {
        capExpect(false, "重叠比顶栏还小时应该失败")
    }
    var ghostCheck = LongImageStitcher(direction: .down, config: StitchConfig.default.withFixedBand(40))
    ghostCheck.add(sticky(y: 0))
    let ghostOutcome = ghostCheck.add(tooBig)
    if case .failed = ghostOutcome {
        capExpect(ghostCheck.image == sticky(y: 0), "位移 90 判失败 → 画布一字不动（不会重影）")
    } else {
        capExpect(false, "位移 90 应判失败，实际 \(ghostOutcome)")
    }

    // ============================================================
    // MARK: - 会话：自动检测吸顶栏 + 拼接不重不漏
    // ============================================================

    var session = LongCaptureSession()
    capExpectEqual(session.add(sticky(y: 0)), .started, "首帧 → started")
    capExpectEqual(session.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "位移 24 拼入")
    capExpectEqual(session.fixedBandLines, 40, "会话检测出吸顶栏 40 行")
    capExpectEqual(session.add(sticky(y: 48)), .appended(direction: .down, newLines: 24), "再位移 24 拼入")
    capExpectBufferEqual(session.canvas,
                         capStickyFrame(content: content, header: header, y: 0, height: 168, band: BAND),
                         "拼完的长图 = 吸顶栏 + 内容 40..168 行（逐像素一致，吸顶栏只出现一次）")

    // 画面停住（重复帧）时不判失败，之后再滚照样拼
    capExpectEqual(session.add(sticky(y: 48)), .ignored, "重复帧 → ignored（不打扰用户）")
    capExpectEqual(session.consecutiveFailures, 0, "重复帧不算失败")
    capExpectEqual(session.add(sticky(y: 72)), .appended(direction: .down, newLines: 24), "停住之后再滚 24 仍能拼上")
    capExpectBufferEqual(session.canvas, capStickyFrame(content: content, header: header, y: 0, height: 192, band: BAND),
                         "长图 = 吸顶栏 + 内容 40..192 行")

    // 每拼一次，长图里吸顶栏只应该有一份：第 2..(1+band) 行不是吸顶栏
    if let canvas = session.canvas {
        let body = capCrop(canvas, x: 0, y: BAND, width: W, height: BAND)
        capExpect(body != header, "长图里吸顶栏只出现在最顶部一次（内容区没有第二份顶栏）")
    } else {
        capExpect(false, "会话应该已经有画布")
    }

    // 会话在「不知道固定条带」的老配置下也能靠探针拼小位移
    var naive = LongCaptureSession(config: StitchConfig(fixedBandLines: 0), candidateDirections: [.down])
    naive.add(sticky(y: 0))
    capExpectEqual(naive.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "老配置下小位移照样拼得上")
    capExpectEqual(naive.fixedBandLines, 40, "会话自己检测出了吸顶栏（配置里没写）")

    // 画面停住（重复帧）多帧不误清固定条带
    for _ in 0..<5 {
        _ = session.add(sticky(y: 72))
        capExpectEqual(session.fixedBandLines, 40, "重复帧（没在滚）不误清固定条带")
    }

    // 固定条带消失（滚到没有吸顶栏的段落）：滚动中连续 3 帧检测不到 → 清零，不再一直沿用旧高度
    var forgetting = LongCaptureSession()
    forgetting.add(sticky(y: 0))
    capExpectEqual(forgetting.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "带条带正常拼入")
    capExpectEqual(forgetting.fixedBandLines, 40, "先检测出 40")
    _ = forgetting.add(plain(y: 200))
    capExpectEqual(forgetting.fixedBandLines, 40, "第 1 帧检测不到（可能没滚/过渡）→ 暂沿用")
    _ = forgetting.add(plain(y: 224))
    capExpectEqual(forgetting.fixedBandLines, 40, "第 2 帧仍沿用")
    _ = forgetting.add(plain(y: 248))
    capExpectEqual(forgetting.fixedBandLines, 0, "滚动中连续 3 帧检测不到 → 固定条带清零")

    // 固定条带变矮：检测到更小的新高度就跟着更新
    let header20 = capContent(width: W, height: 20, seed: 777)
    func sticky20(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: header20, y: y, height: H, band: 20) }
    var shrinking = LongCaptureSession()
    shrinking.add(sticky(y: 0))
    _ = shrinking.add(sticky(y: 24))
    capExpectEqual(shrinking.fixedBandLines, 40, "先检测出 40")
    for i in 0..<4 { _ = shrinking.add(sticky20(y: 120 + i * 24)) }
    capExpectEqual(shrinking.fixedBandLines, 20, "条带变矮（20 行）→ 更新到 20")

    // ============================================================
    // MARK: - 暗色稀疏文字页（v1.0.12 回归：整块平均差被背景稀释 → 错位/重复拼接）
    // ============================================================

    let darkW = 120, darkH = 240
    let darkContent = capSparseContent(width: darkW, height: 1100, seed: 3)
    func darkFrame(y: Int) -> PixelBuffer { capCrop(darkContent, x: 0, y: y, width: darkW, height: darkH) }

    // 真实位移必须逐像素对齐；后续追加的行数必须刚好是位移量，重叠区不重复拼入
    var darkSession = LongCaptureSession(candidateDirections: [.down])
    capExpectEqual(darkSession.add(darkFrame(y: 0)), .started, "暗色页首帧 → started")
    capExpectEqual(darkSession.add(darkFrame(y: 96)), .appended(direction: .down, newLines: 96),
                  "暗色页滚动 96 行 → 拼入 96 行（不被背景稀释误判）")
    capExpectBufferEqual(darkSession.canvas,
                         capCrop(darkContent, x: 0, y: 0, width: darkW, height: darkH + 96),
                         "暗色页首帧→第二帧：逐像素一致、无重复行")
    capExpectEqual(darkSession.add(darkFrame(y: 214)), .appended(direction: .down, newLines: 118),
                  "暗色页继续滚动 118 行 → 拼入 118 行")
    capExpectEqual(darkSession.add(darkFrame(y: 330)), .appended(direction: .down, newLines: 116),
                  "暗色页继续滚动 116 行 → 拼入 116 行")
    capExpectEqual(darkSession.add(darkFrame(y: 450)), .appended(direction: .down, newLines: 120),
                  "暗色页半屏滚动 120 行 → 拼入 120 行")
    capExpectBufferEqual(darkSession.canvas,
                         capCrop(darkContent, x: 0, y: 0, width: darkW, height: darkH + 450),
                         "暗色页连续多帧拼完：整张长图与源内容逐像素一致，无重影/无吞行")

    // 完全没重叠的一帧（跳了 500 行）：背景占 90% 以上也不能被当成「对上了」
    var darkJump = LongCaptureSession(candidateDirections: [.down])
    darkJump.add(darkFrame(y: 0))
    let jumpResult = darkJump.add(darkFrame(y: 500))
    if case .failed = jumpResult {
        capExpect(true, "暗色页跳屏（无重叠）→ 判失败，不硬拼")
    } else {
        capExpect(false, "暗色页跳屏应该判失败，实际 \(jumpResult)")
    }
    capExpectBufferEqual(darkJump.canvas, darkFrame(y: 0), "暗色页跳屏失败 → 画布保持基准，不重复拼接")

    // ============================================================
    // MARK: - 首帧边框自检（ScreenRegionCapturer.hasOwnBorderEdge）
    // ============================================================

    func capBorderImage(paintBlueEdge: Bool) -> CGImage {
        var buf = PixelBuffer(width: 40, height: 30, rgba: (26, 26, 30, 255))
        if paintBlueEdge {
            for x in 0..<40 {
                for k in 0..<2 {
                    let i = (k * 40 + x) * 4
                    buf.pixels[i] = 64
                    buf.pixels[i + 1] = 158
                    buf.pixels[i + 2] = 255
                }
            }
        }
        return buf.makeCGImage()!
    }
    capExpect(!ScreenRegionCapturer.hasOwnBorderEdge(capBorderImage(paintBlueEdge: false)),
              "纯深色画面不误判边框")
    capExpect(ScreenRegionCapturer.hasOwnBorderEdge(capBorderImage(paintBlueEdge: true)),
              "顶边出现自家边框蓝线 → 判命中（触发重抓）")

    if capFailures == 0 {
        print("✅ 长截图抓帧 \(capChecks) 项断言全部通过")
    } else {
        print("❌ 长截图抓帧 \(capFailures)/\(capChecks) 项断言失败")
    }
    return capFailures
}
