import Foundation

// 长截图新方案（模板匹配 + dHash + 录屏采样判定 + 定时拼接）单测：纯逻辑，纯内存
private var tmFailures = 0
private var tmChecks = 0

private func tmExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    tmChecks += 1
    if !condition {
        tmFailures += 1
        print("  ✗ TemplateMatchTests.swift:\(line)  \(message)")
    }
}

private func tmExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    tmExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 虚拟长内容（每行像素唯一，能唯一对齐）
private func tmContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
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

private func tmCrop(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    LongCaptureCrop.crop(buffer, x: x, y: y, width: width, height: height)
}

private func tmNoise(_ buffer: PixelBuffer, amount: Int = 2, seed: Int = 11) -> PixelBuffer {
    var data = buffer.pixels
    var i = 0
    var counter = UInt32(seed)
    while i < data.count {
        counter = counter &* 1664525 &+ 1013904223
        let delta = Int((counter >> 16) % UInt32(amount * 2 + 1)) - amount
        for channel in 0..<3 {
            data[i + channel] = UInt8(max(0, min(255, Int(data[i + channel]) + delta)))
        }
        i += 4
    }
    return PixelBuffer(width: buffer.width, height: buffer.height, pixels: data)
}

/// 跑模板匹配 / dHash / 采样器 / 装配器单测
func runTemplateMatchTests() -> Int {
    tmFailures = 0
    tmChecks = 0

    let W = 96
    let H = 120
    let content = tmContent(width: W, height: 400)

    // ============================================================
    // MARK: - 1) 模板匹配 TemplateMatcher（原生实现，输出 x/y + 分数）
    // ============================================================

    let frame = tmCrop(content, x: 0, y: 0, width: W, height: H)
    let template = tmCrop(content, x: 12, y: 40, width: 30, height: 20)
    if let match = TemplateMatcher.find(template: template, in: frame) {
        tmExpectEqual(match.x, 12, "模板匹配：x 坐标")
        tmExpectEqual(match.y, 40, "模板匹配：y 坐标")
        tmExpect(match.score > 0.999, "完全一致 → 分数 ≈ 1（实际 \(match.score)）")
    } else {
        tmExpect(false, "模板匹配应该找得到")
    }

    // 带噪声也能找到
    if let match = TemplateMatcher.find(template: template, in: tmNoise(frame)) {
        tmExpectEqual(match.x, 12, "带噪声仍找得到 x")
        tmExpectEqual(match.y, 40, "带噪声仍找得到 y")
    } else {
        tmExpect(false, "带噪声应该找得到")
    }

    // searchY 限定范围：真值在 40，限定 0..<20 找不到（分数低，用 minScore 过滤）
    tmExpect(TemplateMatcher.find(template: template, in: frame, searchY: 0..<20, minScore: 0.9) == nil,
             "searchY 限定 0..<20 → 找不到")
    if let match = TemplateMatcher.find(template: template, in: frame, searchY: 30..<60, minScore: 0.9) {
        tmExpectEqual(match.y, 40, "searchY 限定 30..<60 → 找得到 y=40")
    } else {
        tmExpect(false, "searchY 限定 30..<60 应该找得到")
    }

    // 完全不同的图 → 高分匹配不存在
    let unrelated = tmContent(width: W, height: H, seed: 99)
    tmExpect(TemplateMatcher.find(template: template, in: unrelated, minScore: 0.9) == nil,
             "不相关画面 → 找不到高分匹配")

    // 模板比图大 → nil
    tmExpect(TemplateMatcher.find(template: frame, in: template) == nil, "模板比图大 → nil")

    // 纯白页面：也能理解（分数够高但不是 1 → 因为空白一样……这里只测不崩）
    let white = PixelBuffer(width: W, height: H, rgba: (255, 255, 255, 255))
    let whiteTpl = PixelBuffer(width: 10, height: 10, rgba: (255, 255, 255, 255))
    if let match = TemplateMatcher.find(template: whiteTpl, in: white) {
        tmExpectEqual(match.x, 0, "全白页面匹配到 (0,0)（同分取先遇到的）")
        tmExpectEqual(match.y, 0, "全白页面匹配到 (0,0)")
    } else {
        tmExpect(false, "全白页面也应该能匹配出位置")
    }

    // ============================================================
    // MARK: - 2) dHash（判断采样图是否静止没变）
    // ============================================================

    let h0 = DHash.hash(frame)
    tmExpectEqual(DHash.hammingDistance(h0, h0), 0, "同一张图 dHash 距离 0")
    tmExpect(DHash.isNearlySame(h0, DHash.hash(tmNoise(frame)), maxDistance: 3),
             "轻微噪声 → dHash 仍判为基本没变")
    let shifted = tmCrop(content, x: 0, y: 40, width: W, height: H)
    let hShifted = DHash.hash(shifted)
    tmExpect(!DHash.isNearlySame(h0, hShifted, maxDistance: 3), "滚了 40 行 → dHash 判为有变化")
    tmExpect(DHash.hammingDistance(h0, hShifted) > 3, "滚了 40 行 → 汉明距离大于阈值")

    // ============================================================
    // MARK: - 3) 位移匹配 LongCaptureShiftFinder（基准底部小选区 → 当前图上面 15% → 整块确认）
    // ============================================================

    // 帧高 120：小选区在基准底部（y=111..120），要在当前图上面 15%（18 行）里出现，
    // 位移得在 111-17=94 … 111 之间（滚一大屏）。
    let base = tmCrop(content, x: 0, y: 0, width: W, height: H)
    let shifted96 = tmCrop(content, x: 0, y: 96, width: W, height: H)   // 向下滚 96 行
    let tuning = LongCaptureTuning()
    if let shift = LongCaptureShiftFinder.shift(from: base, to: shifted96, tuning: tuning) {
        tmExpectEqual(shift.shiftY, 96, "滚 96 行 → 算出的位移 96")
        tmExpect(shift.confirmScore >= tuning.matchScoreThreshold, "确认匹配分数过阈值")
        tmExpect(shift.matchedY == H - Int(Double(H) * tuning.confirmBandFraction) - 96,
                 "matchedY = 基准带顶部 y − 位移")
        tmExpect(shift.probeScore >= tuning.matchScoreThreshold, "小选区匹配分数过阈值")
    } else {
        tmExpect(false, "滚 96 行应该能匹配到位移")
    }

    // 小位移（滚 60 行，底部小选区不会出现在当前图上面 15% 里）→ nil：
    // 想支持小步滚动就把 searchBandFraction 调大（1.0 = 整图搜）
    let shifted60 = tmCrop(content, x: 0, y: 60, width: W, height: H)
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: shifted60, tuning: tuning) == nil,
             "滚 60 行（上面 15% 里找不到底部小选区）→ nil")
    var wideTuning = LongCaptureTuning()
    wideTuning.searchBandFraction = 1.0
    if let shift = LongCaptureShiftFinder.shift(from: base, to: shifted60, tuning: wideTuning) {
        tmExpectEqual(shift.shiftY, 60, "searchBandFraction=1.0（整图找）→ 滚 60 也算得出来")
    } else {
        tmExpect(false, "searchBandFraction=1.0 时滚 60 行应该能算出位移")
    }

    // 画面没动 → 位移 0 → 不返回（必须 > 0）
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: base, tuning: tuning) == nil,
             "同一张图 → 不算位移（nil）")

    // 不相关 → nil
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: unrelated, tuning: tuning) == nil,
             "不相关画面 → nil")

    // ============================================================
    // MARK: - 4) 采样判定 LongCaptureSampler（dHash 丢静止帧 + 模板匹配晋升基准）
    // ============================================================

    var skipsampler = LongCaptureSampler(tuning: tuning)
    // 默认 sampleEveryFrames=2：第 1 帧 skipped，第 2 帧才分析
    tmExpectEqual(skipsampler.consume(frame: base), .skipped, "每 2 帧取 1 帧：第 1 帧跳过")
    tmExpectEqual(skipsampler.consume(frame: base), .baseline, "第 2 帧 → 基准")
    tmExpectEqual(skipsampler.consume(frame: base), .skipped, "第 3 帧又跳过")
    tmExpectEqual(skipsampler.samples.count, 1, "1 张样本")

    // 后面的序列每帧都分析（sampleEveryFrames = 1）
    var samplerTuning = tuning
    samplerTuning.sampleEveryFrames = 1
    var sampler = LongCaptureSampler(tuning: samplerTuning)
    tmExpectEqual(sampler.consume(frame: base), .baseline, "首帧 → 基准")

    // 同样的画面 → unchanged（dHash 判静止，丢弃）
    tmExpectEqual(sampler.consume(frame: base), .unchanged, "静止帧 → unchanged（丢弃）")
    tmExpectEqual(sampler.samples.count, 1, "丢弃后样本数不变")

    // 滚 96 行 → promoted
    tmExpectEqual(sampler.consume(frame: shifted96), .promoted(shiftY: 96), "滚 96 行 → 晋升新基准")
    tmExpectEqual(sampler.samples.count, 2, "样本变成 2 张（旧基准保留）")
    tmExpectEqual(sampler.hashes.count, 2, "dHash 也留 2 个")

    // 新基准又被滚（再滚 96）→ 再晋升
    let shifted192 = tmCrop(content, x: 0, y: 192, width: W, height: H)
    tmExpectEqual(sampler.consume(frame: shifted192), .promoted(shiftY: 96), "再滚 96 → 再晋升")
    tmExpectEqual(sampler.samples.count, 3, "样本 3 张")

    // 不相关 → rejected
    tmExpectEqual(sampler.consume(frame: unrelated), .rejected, "不相关画面 → rejected（不晋升）")
    tmExpectEqual(sampler.samples.count, 3, "rejected 不增加样本")

    // ============================================================
    // MARK: - 5) 定时拼接 LongCaptureAssembler（只拼新样本；缓存匹配坐标；没变化不重拼）
    // ============================================================

    var assembler = LongCaptureAssembler(tuning: tuning)
    tmExpectEqual(assembler.tick(samples: []), .unchanged, "没有样本 → unchanged")
    tmExpectEqual(assembler.tick(samples: [base]), .started, "首帧 → started（画布建立）")
    tmExpectEqual(assembler.tick(samples: [base]), .unchanged, "没有新样本 → unchanged（不重拼）")

    let s1 = tmCrop(content, x: 0, y: 96, width: W, height: H)   // 滚 96
    tmExpectEqual(assembler.tick(samples: [base, s1]), .appended(96), "新样本滚 96 → 拼 96 行")
    tmExpectEqual(assembler.canvas?.height, H + 96, "画布高度 120 → 216")
    tmExpect(assembler.matchedYBySample[1] != nil, "缓存了这次模板匹配的 y 坐标")
    tmExpect(assembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: H + 96).pixels,
             "拼完的像素 == 原内容 0..216 行")
    tmExpectEqual(assembler.tick(samples: [base, s1]), .unchanged, "样本没变化 → 不再重新拼接")
    tmExpectEqual(assembler.matchedYBySample.count, 1, "缓存的匹配坐标没被重复写")

    // 再来一张：再滚 96
    let s2 = tmCrop(content, x: 0, y: 192, width: W, height: H)
    tmExpectEqual(assembler.tick(samples: [base, s1, s2]), .appended(96), "再拼 96 行")
    tmExpectEqual(assembler.canvas?.height, H + 96 + 96, "画布高度 312")
    tmExpectEqual(assembler.matchedYBySample.count, 2, "缓存了两对匹配坐标")

    // 长度上限
    var limitTuning = LongCaptureTuning()
    limitTuning.maxLength = 250
    var limited = LongCaptureAssembler(tuning: limitTuning)
    _ = limited.tick(samples: [base])
    tmExpectEqual(limited.tick(samples: [base, s1]), .appended(96), "120+96=216 ≤ 250 → 还能拼")
    tmExpectEqual(limited.tick(samples: [base, s1, s2]), .limitReached, "216+96=312 > 250 → limitReached")

    if tmFailures == 0 {
        print("✅ 长截图模板匹配/dHash/采样/拼接 \(tmChecks) 项断言全部通过")
    } else {
        print("❌ 长截图模板匹配/dHash/采样/拼接 \(tmFailures)/\(tmChecks) 项断言失败")
    }
    return tmFailures
}
