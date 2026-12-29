import CoreGraphics
import Foundation

private let tb = TestBed("LongCaptureCaptureTests.swift")

// 长截图抓帧侧单测（纯逻辑）：
// - 抓帧节奏 CapturePacer（滚太快就加密采样、画面没动就放慢）
// - 固定元素条带检测 FixedBandDetector（吸顶栏 / 底部工具栏 / 侧边栏）
// - 带固定条带的配准与拼接（ScrollStitch + LongCaptureSession）：能拼上、且绝不把固定条带重复拼进长图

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

/// 带固定底栏的选区画面：底部 `band` 行每帧都一样（底栏），上面是内容 rows [y, y + height - band)
private func capBottomStickyFrame(content: PixelBuffer, footer: PixelBuffer, y: Int, height: Int, band: Int) -> PixelBuffer {
    let rowBytes = content.width * 4
    let contentRows = height - band
    var data = [UInt8](repeating: 0, count: content.width * height * 4)
    for row in 0..<contentRows {
        let src = (y + row) * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: content.pixels[src..<(src + rowBytes)])
    }
    if band > 0 {
        for row in 0..<band {
            let src = row * rowBytes
            let dst = (contentRows + row) * rowBytes
            data.replaceSubrange(dst..<(dst + rowBytes), with: footer.pixels[src..<(src + rowBytes)])
        }
    }
    return PixelBuffer(width: content.width, height: height, pixels: data)
}

/// 期望长图：顶部吸顶栏 `topBand` 行 + 内容 rows [contentY, contentY + contentRows)
private func capHeaderContentFrame(content: PixelBuffer, header: PixelBuffer,
                                   contentY: Int, contentRows: Int, topBand: Int) -> PixelBuffer {
    let rowBytes = content.width * 4
    let height = topBand + contentRows
    var data = [UInt8](repeating: 0, count: content.width * height * 4)
    for row in 0..<topBand {
        let src = row * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: header.pixels[src..<(src + rowBytes)])
    }
    for row in 0..<contentRows {
        let src = (contentY + row) * rowBytes
        let dst = (topBand + row) * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: content.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: content.width, height: height, pixels: data)
}

/// 上下都有固定栏的选区画面：顶部 `topBand` 行吸顶栏、底部 `bottomBand` 行底栏逐帧一致，中间是内容 rows [y + row]
private func capBothStickyFrame(content: PixelBuffer, header: PixelBuffer, footer: PixelBuffer,
                               y: Int, height: Int, topBand: Int, bottomBand: Int) -> PixelBuffer {
    let rowBytes = content.width * 4
    var data = [UInt8](repeating: 0, count: content.width * height * 4)
    for row in 0..<topBand {
        let src = row * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: header.pixels[src..<(src + rowBytes)])
    }
    for row in topBand..<(height - bottomBand) {
        let src = (y + row) * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: content.pixels[src..<(src + rowBytes)])
    }
    for row in 0..<bottomBand {
        let src = row * rowBytes
        let dst = (height - bottomBand + row) * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: footer.pixels[src..<(src + rowBytes)])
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
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 抓帧节奏 CapturePacer
    // ============================================================

    var pacer = CapturePacer()
    tb.expectClose(pacer.interval, CapturePacer.normal, "初始用常态间隔")
    tb.expectClose(CapturePacer.normal, 0.045, "常态间隔 45ms（原来 90ms 的一半）")
    tb.expect(CapturePacer.fastest < CapturePacer.normal && CapturePacer.normal < CapturePacer.slowest,
              "节奏区间：最快 < 常态 < 最慢")

    // 拼不上 → 加密采样
    let afterFailure = pacer.adapt(to: .failed(.lowConfidence(bestCost: 30)))
    tb.expect(afterFailure < CapturePacer.normal, "拼不上 → 间隔变快（实际 \(afterFailure)）")
    tb.expectEqual(pacer.failStreak, 1, "失败计数 1")
    for _ in 0..<20 { pacer.adapt(to: .failed(.lowConfidence(bestCost: 30))) }
    tb.expectClose(pacer.interval, CapturePacer.fastest, "连续失败最多快到 fastest（不会更快）")
    tb.expect(pacer.interval >= CapturePacer.fastest, "间隔不低于 fastest")

    // 拼上 → 回到常态
    tb.expectClose(pacer.adapt(to: .appended(direction: .down, newLines: 40)), CapturePacer.normal, "拼上 → 回到常态间隔")
    tb.expectEqual(pacer.failStreak, 0, "拼上后失败计数清零")

    // 画面没动：前两次不变，连续 3 次以后放慢
    tb.expectClose(pacer.adapt(to: .ignored), CapturePacer.normal, "第一次没动仍用常态间隔")
    tb.expectClose(pacer.adapt(to: .ignored), CapturePacer.normal, "第二次没动仍用常态间隔")
    let slowed = pacer.adapt(to: .ignored)
    tb.expect(slowed > CapturePacer.normal, "连续 3 次没动 → 放慢（实际 \(slowed)）")
    for _ in 0..<20 { pacer.adapt(to: .ignored) }
    tb.expectClose(pacer.interval, CapturePacer.slowest, "放慢到 slowest 就不再慢下去")

    // 到长度上限：直接放慢，没必要再密采
    var limitPacer = CapturePacer()
    tb.expectClose(limitPacer.adapt(to: .limitReached), CapturePacer.slowest, "到上限 → 放到最慢")
    tb.expectClose(limitPacer.interval, CapturePacer.slowest, "到上限后保持最慢")

    // 首帧 started 也算「拼上了」
    var startPacer = CapturePacer(interval: CapturePacer.slowest)
    tb.expectClose(startPacer.adapt(to: .started), CapturePacer.normal, "首帧 → 回到常态间隔")

    // 间隔永远夹在区间内
    tb.expectEqual(CapturePacer.clamp(0), CapturePacer.fastest, "clamp 下限")
    tb.expectEqual(CapturePacer.clamp(99), CapturePacer.slowest, "clamp 上限")

    // 睡眠扣掉抓帧 + 配准耗时：真实周期 = 目标间隔（而不是目标 + 开销）
    tb.expectClose(CapturePacer.remainingDelay(target: 0.045, workElapsed: 0.02), 0.025,
                   "目标 45ms、抓帧+配准花了 20ms → 只补睡 25ms")
    tb.expectEqual(CapturePacer.remainingDelay(target: 0.045, workElapsed: 0.045), 0,
                   "开销刚好等于目标 → 不睡")
    tb.expectEqual(CapturePacer.remainingDelay(target: 0.045, workElapsed: 0.08), 0,
                   "开销超过目标 → 不睡，立刻下一帧")
    tb.expectClose(CapturePacer.remainingDelay(target: 0.045, workElapsed: -1), 0.045,
                   "负耗时按 0 处理")

    // ============================================================
    // MARK: - 速度自适应采样（快速对比位移 → 中庸的采样间隔）
    // ============================================================

    tb.expectClose(CapturePacer.targetShiftFraction, 0.25, "目标位移 = 帧长 1/4")
    if let steady = CapturePacer.interval(forShiftFraction: 0.25, elapsed: 0.08) {
        tb.expectClose(steady, 0.08, "位移 1/4 帧长、耗时 80ms → 间隔仍 80ms（刚好达标）")
    } else { tb.expect(false, "位移 1/4 应该能算出间隔") }
    if let faster = CapturePacer.interval(forShiftFraction: 0.5, elapsed: 0.08) {
        tb.expectClose(faster, 0.04, "滚快了（位移 1/2 帧长）→ 间隔减半")
    } else { tb.expect(false, "位移 1/2 应该能算出间隔") }
    tb.expectEqual(CapturePacer.interval(forShiftFraction: 1.5, elapsed: 0.08) ?? -1,
                   CapturePacer.fastest, "位移超过帧长 → 夹到最快")
    tb.expectEqual(CapturePacer.interval(forShiftFraction: 0.01, elapsed: 0.08) ?? -1,
                   CapturePacer.slowest, "位移很小 → 夹到最慢")
    tb.expect(CapturePacer.interval(forShiftFraction: 0.005, elapsed: 0.08) == nil,
              "位移太小（<1% 帧长）→ 不算速度（nil）")
    tb.expect(CapturePacer.interval(forShiftFraction: 0.5, elapsed: 0) == nil, "elapsed 0 → nil")

    var speedPacer = CapturePacer()
    tb.expectClose(speedPacer.adapt(toShiftFraction: 0.5, elapsed: 0.08), 0.04, "按速度更新间隔")
    tb.expectClose(speedPacer.interval, 0.04, "pacer.interval 跟着变")
    speedPacer.adapt(toShiftFraction: 0.005, elapsed: 0.08)
    tb.expectClose(speedPacer.interval, 0.04, "位移太小时保持当前间隔不变")

    // 快速对比：行指纹估位移
    let fcContent = capContent(width: 80, height: 400, seed: 5)
    let fc0 = capCrop(fcContent, x: 0, y: 0, width: 80, height: 100)
    let fc1 = capCrop(fcContent, x: 0, y: 30, width: 80, height: 100)
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: fc0, current: fc0), 0,
                   "同一帧 → 位移 0")
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: fc0, current: fc1), 30,
                   "向下滚 30 行 → 指纹估出 30")
    tb.expectEqual(FrameChangeProbe.estimateShift(previous: fc1, current: fc0), -30,
                   "向上滚 30 行 → -30（带符号，正数=向下）")
    tb.expectEqual(BlockRegistration.focusRadius(forHint: 48, frameLines: 2000), 96,
                   "小位移提示 → 基准 96 行搜索半径")
    tb.expectEqual(BlockRegistration.focusRadius(forHint: 600, frameLines: 2000), 300,
                   "提示 600 行 → 半径放大到 300（按提示一半）")
    tb.expectEqual(BlockRegistration.focusRadius(forHint: 9000, frameLines: 2000), 1000,
                   "提示很大 → 最多半帧（1000）")
    tb.expectEqual(BlockRegistration.focusRadius(forHint: 0, frameLines: 0), 96,
                   "无效帧高 → 基准 96")
    tb.expect(FrameChangeProbe.estimateShift(previous: fc0,
                                              current: capContent(width: 80, height: 100, seed: 99)) == nil,
              "完全不同的画面 → 估不出（nil）")
    tb.expect(FrameChangeProbe.estimateShift(previous: fc0,
                                              current: capCrop(fcContent, x: 0, y: 0, width: 70, height: 100)) == nil,
              "尺寸不一致 → nil")

    // ============================================================
    // MARK: - 有界帧队列 BoundedFrameQueue（抓帧与配准解耦）
    // ============================================================

    var queue = BoundedFrameQueue<Int>(capacity: 2)
    tb.expectEqual(queue.capacity, 2, "容量 2")
    tb.expect(queue.isEmpty && queue.hasSpace && queue.count == 0, "初始空队列、有空位")
    tb.expect(queue.dequeue() == nil, "空队列取不到帧 → nil")
    tb.expect(queue.enqueue(1), "第 1 帧投递成功")
    tb.expect(queue.enqueue(2), "第 2 帧投递成功")
    tb.expectEqual(queue.count, 2, "队列里有 2 帧")
    tb.expect(!queue.hasSpace, "满了 → 没有空位")
    tb.expect(!queue.enqueue(3), "满了再投 → 返回 false（不覆盖、不丢旧帧）")
    tb.expectEqual(queue.count, 2, "投递失败后队列长度不变")
    tb.expectEqual(queue.dequeue(), 1, "FIFO：先取到第 1 帧")
    tb.expect(queue.hasSpace, "取走一帧后又有空位")
    tb.expect(queue.enqueue(3), "有空位后第 3 帧投递成功")
    tb.expectEqual(queue.dequeue(), 2, "FIFO：接着取到第 2 帧")
    tb.expectEqual(queue.dequeue(), 3, "FIFO：最后取到第 3 帧")
    tb.expect(queue.isEmpty && queue.dequeue() == nil, "取空后 isEmpty、dequeue 为 nil")
    queue.enqueue(7)
    queue.enqueue(8)
    queue.removeAll()
    tb.expect(queue.isEmpty && queue.hasSpace, "removeAll 清空并腾出空位（暂停 / 结束用）")
    tb.expectEqual(BoundedFrameQueue<Int>(capacity: 0).capacity, 1, "容量下限 1（不会变成无界）")
    tb.expectEqual(BoundedFrameQueue<Int>(capacity: -3).capacity, 1, "负容量也夹到 1")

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
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], maxLines: H / 2),
                   40, "吸顶栏 40 行 → 检测出 40")

    // 画面没动（每帧一样）→ 不算固定元素
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 24), sticky(y: 24)], maxLines: H / 2),
                   0, "每帧完全一样（没在滚）→ 不判固定元素")
    // 普通内容（没有固定条带）
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [plain(y: 0), plain(y: 24)], maxLines: H / 2),
                   0, "普通滚动内容 → 没有固定条带")
    // 只有一帧 / 尺寸不一致 / 上限为 0
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0)], maxLines: H / 2), 0, "只有一帧 → 0")
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), plain(y: 24)], maxLines: H / 2),
                   0, "两帧尺寸一样但内容无关 → 0")
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), capCrop(content, x: 0, y: 24, width: 80, height: H)], maxLines: H / 2),
                   0, "帧宽不一致 → 0")
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], maxLines: 0),
                   0, "maxLines = 0 → 0")
    // 条带高度被 maxLines 截断
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [sticky(y: 0), sticky(y: 24)], maxLines: 10),
                   10, "固定条带被 maxLines 截到 10")

    // 纯色空白顶部：逐帧一致但没有内容可比对 → 不算固定条带
    let blankHeader = PixelBuffer(width: W, height: BAND, pixels: [UInt8](repeating: 255, count: W * BAND * 4))
    func stickyBlank(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: blankHeader, y: y, height: H, band: BAND) }
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [stickyBlank(y: 0), stickyBlank(y: 24)], maxLines: H / 2),
                   0, "纯色空白顶部逐帧一致 → 不算固定条带")
    // 空白 + 有内容混在一起 → 仍按固定条带算
    var mixedData = [UInt8](repeating: 255, count: W * BAND * 4)
    let mixedRowBytes = W * 4
    mixedData.replaceSubrange((20 * mixedRowBytes)..<(BAND * mixedRowBytes),
                              with: header.pixels[(20 * mixedRowBytes)..<(BAND * mixedRowBytes)])
    let mixedHeader = PixelBuffer(width: W, height: BAND, pixels: mixedData)
    func stickyMixed(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: mixedHeader, y: y, height: H, band: BAND) }
    tb.expectEqual(FixedBandDetector.leadingBand(frames: [stickyMixed(y: 0), stickyMixed(y: 24)], maxLines: H / 2),
                   40, "空白 + 有内容混在一起的固定条带 → 仍检测 40")

    // 指纹版（会话常驻只用指纹、不留整帧）：结论与整帧版一致，不需要水平方向时不计算列指纹
    let sigA = FrameLineSignature(frame: sticky(y: 0))!
    let sigB = FrameLineSignature(frame: sticky(y: 24))!
    tb.expectEqual(FixedBandDetector.leadingBand(signatures: [sigA, sigB], maxLines: H / 2),
                   40, "指纹版：吸顶栏 40 行")
    tb.expectEqual(FixedBandDetector.leadingBand(signatures: [sigB, sigB], maxLines: H / 2),
                   0, "指纹版：两帧完全一样（没在滚）→ 0")

    // 底部固定栏（底部工具栏）：从尾侧往中间数
    let footer = capContent(width: W, height: BAND, seed: 888)
    func bottomSticky(y: Int) -> PixelBuffer {
        capBottomStickyFrame(content: content, footer: footer, y: y, height: H, band: BAND)
    }
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [bottomSticky(y: 0), bottomSticky(y: 24)], maxLines: H / 2),
                   40, "底栏 40 行 → 检测出 40")
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [bottomSticky(y: 24), bottomSticky(y: 24)], maxLines: H / 2),
                   0, "底栏：每帧完全一样（没在滚）→ 0")
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [plain(y: 0), plain(y: 24)], maxLines: H / 2),
                   0, "底栏：普通滚动内容 → 没有固定条带")
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [bottomSticky(y: 0)], maxLines: H / 2),
                   0, "底栏：只有一帧 → 0")
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [bottomSticky(y: 0), bottomSticky(y: 24)], maxLines: 10),
                   10, "底栏：被 maxLines 截到 10")
    let blankFooter = PixelBuffer(width: W, height: BAND, pixels: [UInt8](repeating: 200, count: W * BAND * 4))
    func bottomStickyBlank(y: Int) -> PixelBuffer {
        capBottomStickyFrame(content: content, footer: blankFooter, y: y, height: H, band: BAND)
    }
    tb.expectEqual(FixedBandDetector.trailingBand(frames: [bottomStickyBlank(y: 0), bottomStickyBlank(y: 24)], maxLines: H / 2),
                   0, "底栏：纯色空白底栏 → 不算固定条带")
    let bsigA = FrameLineSignature(frame: bottomSticky(y: 0))!
    let bsigB = FrameLineSignature(frame: bottomSticky(y: 24))!
    tb.expectEqual(FixedBandDetector.trailingBand(signatures: [bsigA, bsigB], maxLines: H / 2),
                   40, "指纹版：底栏 40 行")
    tb.expectEqual(FixedBandDetector.trailingBand(signatures: [bsigB, bsigB], maxLines: H / 2),
                   0, "指纹版：底栏两帧完全一样（没在滚）→ 0")
    // ============================================================
    // MARK: - 带吸顶栏的配准：探针避开固定元素
    // ============================================================

    // 不知道有吸顶栏：探针虽然能报出 0 色差，但整段重叠比对会被顶栏那 40 行带偏 → 还是拼不上
    // （所以会话必须自己检测固定条带，见下面 LongCaptureSession 的用例）
    if case .failure = ScrollStitch.align(frame: sticky(y: 24), canvas: sticky(y: 0), direction: .down) {
        tb.expect(true, "不知道有吸顶栏 → 整段重叠比对被顶栏带偏，判失败")
    } else {
        tb.expect(false, "不知道有吸顶栏时不该配准成功（重叠区含 40 行固定顶栏）")
    }
    // 知道有 40 行吸顶栏：探针和比对都避开它 → 位移 24 量得出来
    switch ScrollStitch.align(frame: sticky(y: 24), canvas: sticky(y: 0), direction: .down,
                              config: StitchConfig.default.withFixedBand(40)) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 24, "知道吸顶栏 40 行 → 位移 24 量得出来")
    case .failure(let failure):
        tb.expect(false, "知道吸顶栏高度时位移 24 应该能配上：\(failure)")
    }

    // 大位移（位移 70，重叠只剩 50 行，其中 40 行被顶栏占住）：不知道有吸顶栏就量不出来
    let bigStep = sticky(y: 70)
    let bigStepCanvas = sticky(y: 0)
    if case .failure = ScrollStitch.align(frame: bigStep, canvas: bigStepCanvas, direction: .down) {
        tb.expect(true, "位移 70 且不知道有吸顶栏 → 量不出来（失败）")
    } else {
        tb.expect(false, "位移 70 且不知道有吸顶栏时不该配准成功")
    }
    // 知道固定条带高度（40）之后就能量出来
    switch ScrollStitch.align(frame: bigStep, canvas: bigStepCanvas, direction: .down,
                              config: StitchConfig.default.withFixedBand(40)) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 70, "知道吸顶栏 40 行 → 位移 70 也能量出来")
    case .failure(let failure):
        tb.expect(false, "知道吸顶栏高度时位移 70 应该能配上：\(failure)")
    }

    // 位移大到「拼进去会把顶栏又拼一遍」（重叠 30 行 < 顶栏 40 行）→ 必须失败，不能重影
    let tooBig = sticky(y: 90)
    if case .failure = ScrollStitch.align(frame: tooBig, canvas: bigStepCanvas, direction: .down,
                                          config: StitchConfig.default.withFixedBand(40)) {
        tb.expect(true, "重叠比顶栏还小（位移 90）→ 判失败，绝不把顶栏拼进长图")
    } else {
        tb.expect(false, "重叠比顶栏还小时应该失败")
    }
    var ghostCheck = TestStitcher(direction: .down, config: StitchConfig.default.withFixedBand(40))
    ghostCheck.add(sticky(y: 0))
    let ghostOutcome = ghostCheck.add(tooBig)
    if case .failed = ghostOutcome {
        tb.expect(ghostCheck.image == sticky(y: 0), "位移 90 判失败 → 画布一字不动（不会重影）")
    } else {
        tb.expect(false, "位移 90 应判失败，实际 \(ghostOutcome)")
    }

    // ============================================================
    // MARK: - 带底部固定栏的配准与拼接：底栏不进长图、不干扰重叠
    // ============================================================

    // 会话首帧会裁掉底栏：这里的「画布」应是有效内容区（H - BAND 行）
    let bottomTrimmedCanvas = capCrop(bottomSticky(y: 0), x: 0, y: 0, width: W, height: H - BAND)
    // 不知道有底栏：底栏混进重叠区 → 配准失败
    if case .failure = ScrollStitch.align(frame: bottomSticky(y: 24), canvas: bottomTrimmedCanvas, direction: .down) {
        tb.expect(true, "不知道有底栏 → 底栏污染重叠区，判失败")
    } else {
        tb.expect(false, "不知道底栏时不该配准成功")
    }
    // 知道底栏 40 行：按有效帧高 80 配准，位移 24 量得出来
    switch ScrollStitch.align(frame: bottomSticky(y: 24), canvas: bottomTrimmedCanvas, direction: .down,
                              config: StitchConfig.default.withFixedBands(leading: 0, trailing: BAND)) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 24, "知道底栏 40 行 → 位移 24 量得出来")
    case .failure(let failure):
        tb.expect(false, "知道底栏高度时位移 24 应该能配上：\(failure)")
    }
    // 位移 54：有效内容重叠只剩 26 行（>= minOverlap 16）仍能量出来
    switch ScrollStitch.align(frame: bottomSticky(y: 54), canvas: bottomTrimmedCanvas, direction: .down,
                              config: StitchConfig.default.withFixedBands(leading: 0, trailing: BAND)) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 54, "底栏页面大位移 54（有效重叠 26 行）仍能量出来")
    case .failure(let failure):
        tb.expect(false, "底栏页面位移 54 应该能配上：\(failure)")
    }
    // 位移 70：有效内容重叠只剩 10 行 < minOverlap → 失败（绝不把底栏当初新内容拼进去）
    if case .failure = ScrollStitch.align(frame: bottomSticky(y: 70), canvas: bottomTrimmedCanvas, direction: .down,
                                          config: StitchConfig.default.withFixedBands(leading: 0, trailing: BAND)) {
        tb.expect(true, "位移 70 有效重叠不足 16 行 → 判失败")
    } else {
        tb.expect(false, "底栏页面位移 70 应该判失败")
    }

    // 会话：自动检测底栏 + 首帧裁掉底栏 + 后续追加跳过底栏
    var bottomSession = LongCaptureSession()
    tb.expectEqual(bottomSession.add(bottomSticky(y: 0)), .started, "底栏页面首帧 → started")
    tb.expectEqual(bottomSession.add(bottomSticky(y: 24)), .appended(direction: .down, newLines: 24),
                   "底栏页面位移 24 拼入")
    tb.expectEqual(bottomSession.trailingFixedBandLines, BAND, "会话检测出底栏 40 行")
    tb.expectEqual(bottomSession.add(bottomSticky(y: 48)), .appended(direction: .down, newLines: 24),
                   "底栏页面再位移 24 拼入")
    let expectedBottomCanvas = capCrop(content, x: 0, y: 0, width: W, height: 48 + (H - BAND))
    tb.expectBufferEqual(bottomSession.canvas, expectedBottomCanvas,
                         "长图 = 内容 0..128 行（底栏不出现，也不重复拼）")
    tb.expectEqual(bottomSession.canvas?.height, 48 + (H - BAND), "长图高度不含底栏")

    // ============================================================
    // MARK: - 向上滚动：吸顶栏留在最顶，新内容插在其下方；反向滚回已拼内容忽略
    // ============================================================

    // 吸顶栏 + 向上滚：首帧 y=240 → 向上 48 到 y=192（可见内容 232..359 行）
    var upHeader = LongCaptureSession()
    tb.expectEqual(upHeader.add(sticky(y: 240)), .started, "向上吸顶栏：首帧 started")
    tb.expectEqual(upHeader.add(sticky(y: 192)), .appended(direction: .up, newLines: 48),
                   "向上吸顶栏：向上位移 48 拼入")
    tb.expectEqual(upHeader.direction, .up, "向上吸顶栏：方向锁定向上")
    tb.expectEqual(upHeader.fixedBandLines, BAND, "向上吸顶栏：检测出吸顶栏 40 行")
    tb.expectBufferEqual(upHeader.canvas,
                         capHeaderContentFrame(content: content, header: header,
                                               contentY: 232, contentRows: 128, topBand: BAND),
                         "向上吸顶栏：长图 = 吸顶栏 40 行 + 内容 232..360 行（吸顶栏只在最顶一份）")
    tb.expectEqual(upHeader.add(sticky(y: 144)), .appended(direction: .up, newLines: 48),
                   "向上吸顶栏：继续向上 48")
    tb.expectBufferEqual(upHeader.canvas,
                         capHeaderContentFrame(content: content, header: header,
                                               contentY: 184, contentRows: 176, topBand: BAND),
                         "向上吸顶栏：长图 = 吸顶栏 + 内容 184..360 行")

    // 反向滚回已拼过的内容 → ignored，绝不重复拼
    tb.expectEqual(upHeader.add(sticky(y: 240)), .ignored, "向上后反向滚回 y=240 → ignored")
    tb.expectEqual(upHeader.consecutiveFailures, 0, "反向已拼内容不算失败")
    tb.expectBufferEqual(upHeader.canvas,
                         capHeaderContentFrame(content: content, header: header,
                                               contentY: 184, contentRows: 176, topBand: BAND),
                         "反向 ignored 后长图不变")

    // 底栏 + 向上滚：底栏不拼进长图
    var upBottom = LongCaptureSession()
    tb.expectEqual(upBottom.add(bottomSticky(y: 240)), .started, "向上底栏：首帧 started")
    tb.expectEqual(upBottom.add(bottomSticky(y: 192)), .appended(direction: .up, newLines: 48),
                   "向上底栏：向上位移 48 拼入")
    tb.expectEqual(upBottom.trailingFixedBandLines, BAND, "向上底栏：检测出底栏 40 行")
    tb.expectBufferEqual(upBottom.canvas,
                         capCrop(content, x: 0, y: 192, width: W, height: 128),
                         "向上底栏：长图 = 内容 192..320 行（不含底栏）")

    // 吸顶栏 + 底栏 + 向上滚：顶栏留在最顶、底栏不进图
    let TOP = 20, BOTTOM = 20
    func bothSticky(y: Int) -> PixelBuffer {
        capBothStickyFrame(content: content, header: header, footer: footer,
                           y: y, height: H, topBand: TOP, bottomBand: BOTTOM)
    }
    var upBoth = LongCaptureSession()
    tb.expectEqual(upBoth.add(bothSticky(y: 240)), .started, "向上双栏：首帧 started")
    tb.expectEqual(upBoth.add(bothSticky(y: 216)), .appended(direction: .up, newLines: 24),
                   "向上双栏：向上位移 24 拼入")
    tb.expectEqual(upBoth.fixedBandLines, TOP, "向上双栏：检测出吸顶栏 20 行")
    tb.expectEqual(upBoth.trailingFixedBandLines, BOTTOM, "向上双栏：检测出底栏 20 行")
    tb.expectBufferEqual(upBoth.canvas,
                         capHeaderContentFrame(content: content, header: header,
                                               contentY: 236, contentRows: 104, topBand: TOP),
                         "向上双栏：长图 = 吸顶栏 20 行 + 内容 236..340 行（底栏不进图）")

    // ============================================================
    // MARK: - 会话：自动检测吸顶栏 + 拼接不重不漏
    // ============================================================

    var session = LongCaptureSession()
    tb.expectEqual(session.add(sticky(y: 0)), .started, "首帧 → started")
    tb.expectEqual(session.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "位移 24 拼入")
    tb.expectEqual(session.fixedBandLines, 40, "会话检测出吸顶栏 40 行")
    tb.expectEqual(session.add(sticky(y: 48)), .appended(direction: .down, newLines: 24), "再位移 24 拼入")
    tb.expectBufferEqual(session.canvas,
                         capStickyFrame(content: content, header: header, y: 0, height: 168, band: BAND),
                         "拼完的长图 = 吸顶栏 + 内容 40..168 行（逐像素一致，吸顶栏只出现一次）")

    // 画面停住（重复帧）时不判失败，之后再滚照样拼
    tb.expectEqual(session.add(sticky(y: 48)), .ignored, "重复帧 → ignored（不打扰用户）")
    tb.expectEqual(session.consecutiveFailures, 0, "重复帧不算失败")
    tb.expectEqual(session.add(sticky(y: 72)), .appended(direction: .down, newLines: 24), "停住之后再滚 24 仍能拼上")
    tb.expectBufferEqual(session.canvas, capStickyFrame(content: content, header: header, y: 0, height: 192, band: BAND),
                         "长图 = 吸顶栏 + 内容 40..192 行")

    // 每拼一次，长图里吸顶栏只应该有一份：第 2..(1+band) 行不是吸顶栏
    if let canvas = session.canvas {
        let body = capCrop(canvas, x: 0, y: BAND, width: W, height: BAND)
        tb.expect(body != header, "长图里吸顶栏只出现在最顶部一次（内容区没有第二份顶栏）")
    } else {
        tb.expect(false, "会话应该已经有画布")
    }

    // 会话在「不知道固定条带」的老配置下也能靠探针拼小位移
    var naive = LongCaptureSession(config: StitchConfig(fixedBandLines: 0), candidateDirections: [.down])
    naive.add(sticky(y: 0))
    tb.expectEqual(naive.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "老配置下小位移照样拼得上")
    tb.expectEqual(naive.fixedBandLines, 40, "会话自己检测出了吸顶栏（配置里没写）")

    // 画面停住（重复帧）多帧不误清固定条带
    for _ in 0..<5 {
        _ = session.add(sticky(y: 72))
        tb.expectEqual(session.fixedBandLines, 40, "重复帧（没在滚）不误清固定条带")
    }

    // 固定条带消失（滚到没有吸顶栏的段落）：滚动中连续 3 帧检测不到 → 清零，不再一直沿用旧高度
    var forgetting = LongCaptureSession()
    forgetting.add(sticky(y: 0))
    tb.expectEqual(forgetting.add(sticky(y: 24)), .appended(direction: .down, newLines: 24), "带条带正常拼入")
    tb.expectEqual(forgetting.fixedBandLines, 40, "先检测出 40")
    _ = forgetting.add(plain(y: 200))
    tb.expectEqual(forgetting.fixedBandLines, 40, "第 1 帧检测不到（可能没滚/过渡）→ 暂沿用")
    _ = forgetting.add(plain(y: 224))
    tb.expectEqual(forgetting.fixedBandLines, 40, "第 2 帧仍沿用")
    _ = forgetting.add(plain(y: 248))
    tb.expectEqual(forgetting.fixedBandLines, 0, "滚动中连续 3 帧检测不到 → 固定条带清零")

    // 固定条带变矮：检测到更小的新高度就跟着更新
    let header20 = capContent(width: W, height: 20, seed: 777)
    func sticky20(y: Int) -> PixelBuffer { capStickyFrame(content: content, header: header20, y: y, height: H, band: 20) }
    var shrinking = LongCaptureSession()
    shrinking.add(sticky(y: 0))
    _ = shrinking.add(sticky(y: 24))
    tb.expectEqual(shrinking.fixedBandLines, 40, "先检测出 40")
    for i in 0..<4 { _ = shrinking.add(sticky20(y: 120 + i * 24)) }
    tb.expectEqual(shrinking.fixedBandLines, 20, "条带变矮（20 行）→ 更新到 20")

    // ============================================================
    // MARK: - 暗色稀疏文字页（v1.0.12 回归：整块平均差被背景稀释 → 错位/重复拼接）
    // ============================================================

    let darkW = 120, darkH = 240
    let darkContent = capSparseContent(width: darkW, height: 1100, seed: 3)
    func darkFrame(y: Int) -> PixelBuffer { capCrop(darkContent, x: 0, y: y, width: darkW, height: darkH) }

    // 真实位移必须逐像素对齐；后续追加的行数必须刚好是位移量，重叠区不重复拼入
    var darkSession = LongCaptureSession(candidateDirections: [.down])
    tb.expectEqual(darkSession.add(darkFrame(y: 0)), .started, "暗色页首帧 → started")
    tb.expectEqual(darkSession.add(darkFrame(y: 96)), .appended(direction: .down, newLines: 96),
                  "暗色页滚动 96 行 → 拼入 96 行（不被背景稀释误判）")
    tb.expectBufferEqual(darkSession.canvas,
                         capCrop(darkContent, x: 0, y: 0, width: darkW, height: darkH + 96),
                         "暗色页首帧→第二帧：逐像素一致、无重复行")
    tb.expectEqual(darkSession.add(darkFrame(y: 214)), .appended(direction: .down, newLines: 118),
                  "暗色页继续滚动 118 行 → 拼入 118 行")
    tb.expectEqual(darkSession.add(darkFrame(y: 330)), .appended(direction: .down, newLines: 116),
                  "暗色页继续滚动 116 行 → 拼入 116 行")
    tb.expectEqual(darkSession.add(darkFrame(y: 450)), .appended(direction: .down, newLines: 120),
                  "暗色页半屏滚动 120 行 → 拼入 120 行")
    tb.expectBufferEqual(darkSession.canvas,
                         capCrop(darkContent, x: 0, y: 0, width: darkW, height: darkH + 450),
                         "暗色页连续多帧拼完：整张长图与源内容逐像素一致，无重影/无吞行")

    // 完全没重叠的一帧（跳了 500 行）：背景占 90% 以上也不能被当成「对上了」
    var darkJump = LongCaptureSession(candidateDirections: [.down])
    darkJump.add(darkFrame(y: 0))
    let jumpResult = darkJump.add(darkFrame(y: 500))
    if case .failed = jumpResult {
        tb.expect(true, "暗色页跳屏（无重叠）→ 判失败，不硬拼")
    } else {
        tb.expect(false, "暗色页跳屏应该判失败，实际 \(jumpResult)")
    }
    tb.expectBufferEqual(darkJump.canvas, darkFrame(y: 0), "暗色页跳屏失败 → 画布保持基准，不重复拼接")

    // ============================================================
    // MARK: - 首帧边框自检（ScreenRegionCapturer.hasOwnBorderEdge / BorderEdgeProbe）
    // ============================================================

    // 说明：判定只看最外 2 像素层、沿四边各均匀抽 24 点、单层单边 ≥60% 命中即算命中；
    // 现在只裁四条 2px 边带重绘采样（不再整帧拷贝成 RGBA 数组），这里覆盖边带采样与原规则的等价性。
    typealias CapRGBA = (r: UInt8, g: UInt8, b: UInt8, a: UInt8)
    let capBorderBlue: CapRGBA = (64, 158, 255, 255)
    let capDarkPixel: CapRGBA = (26, 26, 30, 255)

    func capBorderBuffer(width: Int = 40, height: Int = 30) -> PixelBuffer {
        PixelBuffer(width: width, height: height, rgba: capDarkPixel)!
    }
    func capSetPixel(_ buffer: inout PixelBuffer, x: Int, y: Int, _ rgba: CapRGBA) {
        let i = (y * buffer.width + x) * 4
        buffer.pixels[i] = rgba.r
        buffer.pixels[i + 1] = rgba.g
        buffer.pixels[i + 2] = rgba.b
        buffer.pixels[i + 3] = rgba.a
    }

    func capBorderImage(paintBlueEdge: Bool) -> CGImage {
        var buf = capBorderBuffer()
        if paintBlueEdge {
            for x in 0..<buf.width {
                for k in 0..<2 { capSetPixel(&buf, x: x, y: k, capBorderBlue) }
            }
        }
        return buf.makeCGImage()!
    }
    tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capBorderImage(paintBlueEdge: false)),
              "纯深色画面不误判边框")
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capBorderImage(paintBlueEdge: true)),
              "顶边出现自家边框蓝线 → 判命中（触发重抓）")

    // 四边任意一条带蓝线都判命中（每条边单独造一张图）
    for edge in ["top", "bottom", "left", "right"] {
        var buf = capBorderBuffer()
        switch edge {
        case "top": for x in 0..<buf.width { capSetPixel(&buf, x: x, y: 0, capBorderBlue) }
        case "bottom": for x in 0..<buf.width { capSetPixel(&buf, x: x, y: buf.height - 1, capBorderBlue) }
        case "left": for y in 0..<buf.height { capSetPixel(&buf, x: 0, y: y, capBorderBlue) }
        default: for y in 0..<buf.height { capSetPixel(&buf, x: buf.width - 1, y: y, capBorderBlue) }
        }
        tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(buf.makeCGImage()!),
                  "仅 \(edge) 边最外 1px 是边框蓝 → 判命中")
    }

    // 最外 2 像素层都算：只涂第 2 层（row 1）也命中；涂到第 3 层（row 2）不算
    var capLayer1 = capBorderBuffer()
    for x in 0..<capLayer1.width { capSetPixel(&capLayer1, x: x, y: 1, capBorderBlue) }
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capLayer1.makeCGImage()!),
              "蓝线落在第 2 像素层（row 1）→ 仍判命中")
    var capLayer2 = capBorderBuffer()
    for x in 0..<capLayer2.width { capSetPixel(&capLayer2, x: x, y: 2, capBorderBlue) }
    tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capLayer2.makeCGImage()!),
              "蓝线落在第 3 像素层（row 2）→ 不算边框")
    // 底边 / 左边 / 右边的第 2 层同理
    var capBottomLayer1 = capBorderBuffer()
    for x in 0..<capBottomLayer1.width { capSetPixel(&capBottomLayer1, x: x, y: capBottomLayer1.height - 2, capBorderBlue) }
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capBottomLayer1.makeCGImage()!),
              "底边倒数第 2 行是边框蓝 → 判命中")
    var capRightLayer1 = capBorderBuffer()
    for y in 0..<capRightLayer1.height { capSetPixel(&capRightLayer1, x: capRightLayer1.width - 2, y: y, capBorderBlue) }
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capRightLayer1.makeCGImage()!),
              "右边倒数第 2 列是边框蓝 → 判命中")

    // 60% 阈值：40 宽时采样列是 s*39/23；只涂前 N 个采样点
    let capSampleCols = (0..<24).map { $0 * 39 / 23 }
    var capAlmost = capBorderBuffer()
    for s in 0..<14 { capSetPixel(&capAlmost, x: capSampleCols[s], y: 0, capBorderBlue) }
    tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capAlmost.makeCGImage()!),
              "顶边 24 点命中 14 点（58.3%）→ 不到 60%，不判命中")
    var capEnough = capBorderBuffer()
    for s in 0..<15 { capSetPixel(&capEnough, x: capSampleCols[s], y: 0, capBorderBlue) }
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capEnough.makeCGImage()!),
              "顶边 24 点命中 15 点（62.5%）→ 命中")

    // 颜色容差边界：R/G ±40、B ±36
    for (label, rgba, expectHit) in [
        ("R 104（容差内）", (104, 158, 255, 255), true),
        ("R 105（容差外）", (105, 158, 255, 255), false),
        ("G 198（容差内）", (64, 198, 255, 255), true),
        ("G 199（容差外）", (64, 199, 255, 255), false),
        ("B 219（容差内）", (64, 158, 219, 255), true),
        ("B 218（容差外）", (64, 158, 218, 255), false),
    ] as [(String, CapRGBA, Bool)] {
        var buf = capBorderBuffer()
        for x in 0..<buf.width { capSetPixel(&buf, x: x, y: 0, rgba) }
        tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(buf.makeCGImage()!) == expectHit,
                  "边框蓝容差边界：\(label) → \(expectHit ? "命中" : "不命中")")
    }

    // 各种像素布局（BGRA 小端预乘 / RGBX / BGRX）与行尾填充（bytesPerRow 带 padding）
    func capRawImage(_ buf: PixelBuffer, format: String, bytesPerRow: Int) -> CGImage {
        let w = buf.width, h = buf.height
        var bytes = [UInt8](repeating: 0xAB, count: bytesPerRow * h) // 行尾填充区填脏字节
        for y in 0..<h {
            for x in 0..<w {
                let s = (y * w + x) * 4, d = y * bytesPerRow + x * 4
                let r = buf.pixels[s], g = buf.pixels[s + 1], b = buf.pixels[s + 2], a = buf.pixels[s + 3]
                switch format {
                case "bgra":
                    bytes[d] = b; bytes[d + 1] = g; bytes[d + 2] = r; bytes[d + 3] = a
                case "rgbx":
                    bytes[d] = r; bytes[d + 1] = g; bytes[d + 2] = b; bytes[d + 3] = 255
                default: // bgrx
                    bytes[d] = b; bytes[d + 1] = g; bytes[d + 2] = r; bytes[d + 3] = 255
                }
            }
        }
        var info: CGBitmapInfo
        switch format {
        case "bgra": info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        case "rgbx": info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        default: info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
    for format in ["bgra", "rgbx", "bgrx"] {
        for padding in [0, 16] {
            var blue = capBorderBuffer()
            for x in 0..<blue.width { capSetPixel(&blue, x: x, y: 0, capBorderBlue) }
            tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capRawImage(blue, format: format, bytesPerRow: 40 * 4 + padding)),
                      "\(format) 布局 + 行尾填充 \(padding) 字节：顶边蓝线仍判命中")
            let dark = capBorderBuffer()
            tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capRawImage(dark, format: format, bytesPerRow: 40 * 4 + padding)),
                      "\(format) 布局 + 行尾填充 \(padding) 字节：纯深色不误判")
        }
    }

    // 小图边界：宽或高 <8 直接不判命中；8×8 仍正常判
    var capTiny = PixelBuffer(width: 7, height: 8, rgba: capBorderBlue)!
    tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capTiny.makeCGImage()!), "7×8 小图不判命中")
    capTiny = PixelBuffer(width: 8, height: 7, rgba: capBorderBlue)!
    tb.expect(!ScreenRegionCapturer.hasOwnBorderEdge(capTiny.makeCGImage()!), "8×7 小图不判命中")
    var capEight = capBorderBuffer(width: 8, height: 8)
    for x in 0..<8 { capSetPixel(&capEight, x: x, y: 0, capBorderBlue) }
    tb.expect(ScreenRegionCapturer.hasOwnBorderEdge(capEight.makeCGImage()!), "8×8 顶边蓝线判命中")

    // 边带提取：只裁 2px 边带（不拷整帧），尺寸与像素内容正确
    var capBandsSource = capBorderBuffer()
    for x in 0..<40 { capSetPixel(&capBandsSource, x: x, y: 0, (90, 10, 20, 255)) }             // top 行 0
    for x in 0..<40 { capSetPixel(&capBandsSource, x: x, y: 29, (10, 90, 20, 255)) }            // bottom 行 29
    for y in 0..<30 { capSetPixel(&capBandsSource, x: 0, y: y, (10, 20, 90, 255)) }             // left 列 0
    for y in 0..<30 { capSetPixel(&capBandsSource, x: 39, y: y, (90, 20, 10, 255)) }            // right 列 39
    if let bands = BorderEdgeProbe.bands(from: capBandsSource.makeCGImage()!) {
        tb.expectEqual(bands.top.width, 40, "边带 top 宽 = 整幅宽")
        tb.expectEqual(bands.top.height, 2, "边带 top 高 = 2px")
        tb.expectEqual(bands.bottom.width, 40, "边带 bottom 宽 = 整幅宽")
        tb.expectEqual(bands.bottom.height, 2, "边带 bottom 高 = 2px")
        tb.expectEqual(bands.left.width, 2, "边带 left 宽 = 2px")
        tb.expectEqual(bands.left.height, 30, "边带 left 高 = 整幅高")
        tb.expectEqual(bands.right.width, 2, "边带 right 宽 = 2px")
        tb.expectEqual(bands.right.height, 30, "边带 right 高 = 整幅高")
        tb.expectEqual(bands.top.pixels.count, 40 * 2 * 4, "top 边带只有 2 行像素（整帧是 40×30）")
        tb.expectEqual(bands.left.pixels.count, 2 * 30 * 4, "left 边带只有 2 列像素")
        let topNear = bands.top.byteOffset(x: 1, y: 0)
        tb.expectEqual([bands.top.pixels[topNear], bands.top.pixels[topNear + 1], bands.top.pixels[topNear + 2]],
                       [90, 10, 20], "top 边带 (1,0) 像素 = 原图 (1,0) 顶边色")
        let bottomNear = bands.bottom.byteOffset(x: 38, y: 1)
        tb.expectEqual([bands.bottom.pixels[bottomNear], bands.bottom.pixels[bottomNear + 1], bands.bottom.pixels[bottomNear + 2]],
                       [10, 90, 20], "bottom 边带 (38,1) 像素 = 原图 (38,29) 底边色")
        let leftBottom = bands.left.byteOffset(x: 0, y: 29)
        tb.expectEqual([bands.left.pixels[leftBottom], bands.left.pixels[leftBottom + 1], bands.left.pixels[leftBottom + 2]],
                       [10, 20, 90], "left 边带左下角像素 = 原图 (0,29)")
        let rightTop = bands.right.byteOffset(x: 1, y: 0)
        tb.expectEqual([bands.right.pixels[rightTop], bands.right.pixels[rightTop + 1], bands.right.pixels[rightTop + 2]],
                       [90, 20, 10], "right 边带右上角像素 = 原图 (39,0)")
    } else {
        tb.expect(false, "40×30 图应能取出四条边带")
    }
    var capSmall = PixelBuffer(width: 7, height: 8, rgba: capBorderBlue)!
    tb.expect(BorderEdgeProbe.bands(from: capSmall.makeCGImage()!) == nil, "7×8 小图取不出边带（nil）")
    capSmall = PixelBuffer(width: 8, height: 7, rgba: capBorderBlue)!
    tb.expect(BorderEdgeProbe.bands(from: capSmall.makeCGImage()!) == nil, "8×7 小图取不出边带（nil）")

    if tb.failures == 0 {
        print("✅ 长截图抓帧 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图抓帧 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
