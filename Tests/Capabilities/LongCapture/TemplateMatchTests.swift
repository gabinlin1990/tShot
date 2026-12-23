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
    let content = tmContent(width: W, height: 500)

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
    tmExpectEqual(sampler.sampleShifts.count, 1, "基准没有位移（占位 nil）")
    tmExpect(sampler.sampleShifts[0] == nil, "首张样本位移为 nil")

    // 同样的画面 → unchanged（dHash 判静止，丢弃）
    tmExpectEqual(sampler.consume(frame: base), .unchanged, "静止帧 → unchanged（丢弃）")
    tmExpectEqual(sampler.samples.count, 1, "丢弃后样本数不变")

    // 滚 96 行 → promoted
    tmExpectEqual(sampler.consume(frame: shifted96), .promoted(shiftY: 96), "滚 96 行 → 晋升新基准")
    tmExpectEqual(sampler.samples.count, 2, "样本变成 2 张（旧基准保留）")
    tmExpectEqual(sampler.hashes.count, 2, "dHash 也留 2 个")
    tmExpectEqual(sampler.sampleShifts.count, 2, "位移也留 2 个（跟样本对齐）")
    tmExpectEqual(sampler.sampleShifts[1]?.shiftY, 96, "晋升时算出的位移缓存在 sampleShifts")

    // 新基准又被滚（再滚 96）→ 再晋升
    let shifted192 = tmCrop(content, x: 0, y: 192, width: W, height: H)
    tmExpectEqual(sampler.consume(frame: shifted192), .promoted(shiftY: 96), "再滚 96 → 再晋升")
    tmExpectEqual(sampler.samples.count, 3, "样本 3 张")
    tmExpectEqual(sampler.sampleShifts.count, 3, "位移 3 个")
    tmExpectEqual(sampler.sampleShifts[2]?.shiftY, 96, "第 3 张样本位移 96")

    // 不相关 → rejected：不晋升基准，但成为 pending 临时帧（进画布尾部，后续可被替换）
    tmExpectEqual(sampler.consume(frame: unrelated), .rejected, "不相关画面 → rejected（不晋升）")
    tmExpectEqual(sampler.samples.count, 3, "rejected 不增加样本（基准列表不变）")
    tmExpect(sampler.pendingSample == unrelated, "rejected 的帧成为 pending 临时帧")
    tmExpectEqual(sampler.pendingHash, DHash.hash(unrelated), "pending 带 dHash")
    tmExpectEqual(sampler.lastShift?.shiftY, 96, "rejected 不改 lastShift")

    // 同一张不相关画面再来一次 → dHash 跟「最近看过的帧」（pending）一致 → unchanged，不重复替换
    tmExpectEqual(sampler.consume(frame: unrelated), .unchanged, "和 pending 同一张 → unchanged（不重复替换）")
    tmExpect(sampler.pendingSample == unrelated, "pending 保持不变")

    // 另一张不相关画面 → 顶掉旧 pending（替换，不累积）
    let unrelated2 = tmContent(width: W, height: H, seed: 77)
    tmExpectEqual(sampler.consume(frame: unrelated2), .rejected, "另一张不相关 → rejected")
    tmExpect(sampler.pendingSample == unrelated2, "新 rejected 替换旧 pending")
    tmExpectEqual(sampler.pendingHash, DHash.hash(unrelated2), "pendingHash 跟着替换")
    tmExpectEqual(sampler.sampleShifts.count, 3, "rejected 不影响已缓存的晋升位移")

    // 后面又正常滚了一屏 → 晋升新基准，pending 被新帧替换清空
    let shifted288 = tmCrop(content, x: 0, y: 288, width: W, height: H)
    tmExpectEqual(sampler.consume(frame: shifted288), .promoted(shiftY: 96), "pending 之后又能正常晋升")
    tmExpectEqual(sampler.samples.count, 4, "基准列表 4 张")
    tmExpectEqual(sampler.sampleShifts.count, 4, "新晋升位移也缓存了")
    tmExpectEqual(sampler.sampleShifts[3]?.shiftY, 96, "第 4 张样本位移 96")
    tmExpect(sampler.pendingSample == nil, "晋升帧替换掉 pending")
    tmExpect(sampler.pendingHash == nil, "pendingHash 清空")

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

    // pending 临时帧：全区模板匹配算位移，把底部新增行临时接在画布尾部；新的 pending 替换它；晋升帧替换掉它
    let pending1 = tmCrop(content, x: 0, y: 252, width: W, height: H)   // 相对 s2（y=192）滚 60：区域匹配不中
    let pending2 = tmCrop(content, x: 0, y: 264, width: W, height: H)   // 相对 s2 滚 72
    let pendingFail = tmContent(width: W, height: H, seed: 77)          // 全区也找不到
    tmExpect(LongCaptureShiftFinder.shift(from: s2, to: pending1, tuning: tuning) == nil,
             "pending1 区域模板匹配本来就不中")
    tmExpectEqual(LongCaptureShiftFinder.shift(from: s2, to: pending1, tuning: tuning, fullRegion: true)?.shiftY,
                  60, "pending1 走全区模板匹配能算出位移 60")
    tmExpectEqual(assembler.tick(samples: [base, s1, s2], pending: pending1,
                                 pendingHash: DHash.hash(pending1)), .replaced,
                  "pending 走全区匹配进画布尾部 → replaced")
    tmExpectEqual(assembler.canvas?.height, 312 + 60, "pending 只按位移补底部 60 行（不是整帧追加）")
    tmExpect(assembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: 312 + 60).pixels,
             "画布 = 稳定画布 + pending 底部新增 60 行")
    tmExpectEqual(assembler.tick(samples: [base, s1, s2], pending: pending1,
                                 pendingHash: DHash.hash(pending1)), .unchanged,
                  "同一个 pending 不重复改画布")
    tmExpectEqual(assembler.tick(samples: [base, s1, s2], pending: pending2,
                                 pendingHash: DHash.hash(pending2)), .replaced,
                  "新 pending 沿上一张 pending 继续往后拼 → replaced")
    tmExpectEqual(assembler.canvas?.height, 312 + 60 + 12, "pending2 相对 pending1 再补 12 行（60+12=72）")
    tmExpect(assembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: 312 + 72).pixels,
             "画布内容连续到 0..384 行")
    tmExpectEqual(assembler.tick(samples: [base, s1, s2], pending: pendingFail,
                                 pendingHash: DHash.hash(pendingFail)), .unchanged,
                  "全区也匹配不上的 pending → 不动画布")
    tmExpect(assembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: 312 + 72).pixels,
             "匹配不上的 pending 不污染已拼好的画布")
    let s3 = tmCrop(content, x: 0, y: 288, width: W, height: H)
    tmExpectEqual(assembler.tick(samples: [base, s1, s2, s3], pending: nil), .appended(96),
                  "晋升帧到来 → 正常拼 96 行并替换掉 pending")
    tmExpectEqual(assembler.canvas?.height, 312 + 96, "pending 尾帧被晋升帧替换（画布不叠加 pending）")
    tmExpect(assembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: 312 + 96).pixels,
             "临时 pending 被清掉，画布 == 稳定内容 0..408 行")

    // 采样阶段算好的位移直接复用：即使现算会匹配不上，也按缓存位移拼接（证明没有重复算）
    var cachedAssembler = LongCaptureAssembler(tuning: tuning)
    _ = cachedAssembler.tick(samples: [base])
    let cachedFrame = tmCrop(content, x: 0, y: 60, width: W, height: H)
    let cachedShift = LongCaptureShift(shiftY: 60, probeScore: 1, confirmScore: 1, matchedY: 42)
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: cachedFrame, tuning: tuning) == nil,
             "滚 60 行默认局部搜索本来匹配不上（证明拼接侧走缓存位移分支）")
    tmExpectEqual(cachedAssembler.tick(samples: [base, cachedFrame],
                                       shifts: [nil, cachedShift]),
                  .appended(60), "复用 sampler 缓存的位移 → 重叠区校验通过后直接拼 60 行")
    tmExpectEqual(cachedAssembler.canvas?.height, H + 60, "复用缓存位移后画布高 180")
    tmExpectEqual(cachedAssembler.matchedYBySample[1], 42, "缓存的 matchedY 也一并复用")
    tmExpect(cachedAssembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: H + 60).pixels,
             "复用缓存位移拼出的像素连续，无重复行")
    tmExpectEqual(cachedAssembler.tick(samples: [base, cachedFrame],
                                       shifts: [nil, cachedShift]), .unchanged,
                  "同一样本再 tick → 不重复拼")

    // ============================================================
    // MARK: - 5.1) 重叠去重校验（首帧 → 第二帧过渡必须校验重叠区，防重复拼接）
    // ============================================================

    tmExpect(LongCaptureOverlap.matches(base: base, current: s1, shiftY: 96,
                                        minScore: tuning.overlapScoreThreshold),
             "重叠区校验：正确位移（96）通过")
    tmExpect(LongCaptureOverlap.matches(base: base, current: tmNoise(s1),
                                        shiftY: 96, minScore: tuning.overlapScoreThreshold),
             "重叠区校验：轻微噪声仍通过")
    tmExpect(!LongCaptureOverlap.matches(base: base, current: unrelated, shiftY: 96,
                                         minScore: tuning.overlapScoreThreshold),
             "重叠区校验：不相关画面不通过")
    tmExpect(!LongCaptureOverlap.matches(base: base, current: base, shiftY: 24,
                                         minScore: tuning.overlapScoreThreshold),
             "重叠区校验：同帧伪造正位移不通过（防重复拼接）")
    tmExpect(LongCaptureOverlap.score(base: base, current: s1, shiftY: 0) == nil,
             "重叠区校验：shiftY=0 非法 → nil")
    tmExpect(LongCaptureOverlap.score(base: base, current: s1, shiftY: H) == nil,
             "重叠区校验：shiftY=H 非法 → nil")
    if let randomScore = LongCaptureOverlap.score(base: base, current: unrelated, shiftY: 96) {
        tmExpect(randomScore < tuning.overlapScoreThreshold,
                 "重叠区校验：尺寸一致但内容随机 → 分数低于阈值（实际 \(randomScore)）")
    } else {
        tmExpect(false, "重叠区校验：尺寸一致时应返回分数")
    }

    var firstAssembler = LongCaptureAssembler(tuning: tuning)
    tmExpectEqual(firstAssembler.tick(samples: [base]), .started, "首帧基准建立")
    tmExpectEqual(firstAssembler.tick(samples: [base, s1]), .appended(96),
                  "首帧→第二帧：重叠区校验通过 → 追加新增行")
    tmExpectEqual(firstAssembler.canvas?.height, H + 96,
                  "首帧→第二帧：画布高 = 首帧高 + 位移（重叠区不重复拼）")
    tmExpect(firstAssembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: H + 96).pixels,
             "首帧→第二帧：像素与原长内容逐像素一致、无重复行")

    var duplicateGuardAssembler = LongCaptureAssembler(tuning: tuning)
    _ = duplicateGuardAssembler.tick(samples: [base])
    let forgedShift = LongCaptureShift(shiftY: 24, probeScore: 1, confirmScore: 1, matchedY: 0)
    tmExpectEqual(duplicateGuardAssembler.tick(samples: [base, base], shifts: [nil, forgedShift]),
                  .unchanged,
                  "首帧→第二帧：缓存位移与重叠区不符 → 拒绝拼接")
    tmExpectEqual(duplicateGuardAssembler.canvas?.height, H,
                  "重叠区校验失败：画布保持基准高度，不重复拼接")

    // 长度上限
    var limitTuning = LongCaptureTuning()
    limitTuning.maxLength = 250
    var limited = LongCaptureAssembler(tuning: limitTuning)
    _ = limited.tick(samples: [base])
    tmExpectEqual(limited.tick(samples: [base, s1]), .appended(96), "120+96=216 ≤ 250 → 还能拼")
    tmExpectEqual(limited.tick(samples: [base, s1, s2]), .limitReached, "216+96=312 > 250 → limitReached")

    // ============================================================
    // MARK: - 6) 端到端模拟：最简单长文本连续滚动，拼出来的长图应像素级一致
    // ============================================================

    // 边界：位移大到确认带出画（区间上界 < 0）不能崩
    let shifted112 = tmCrop(content, x: 0, y: 112, width: W, height: H)
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: shifted112, tuning: tuning) == nil,
             "位移 112（局部确认带出画）→ nil 且不崩")
    tmExpect(LongCaptureShiftFinder.shift(from: base, to: shifted112, tuning: tuning,
                                          fullRegion: true) == nil,
             "位移 112（全区确认带出画）→ nil 且不崩")

    // 模拟连续滚动：每采样帧滚 scrollPerSample 行，逐帧 sampler + assembler，最后画布 == 原内容 0..480
    let simTotalScroll = 360
    for scrollPerSample in [8, 30, 60] {
        var simSampler = LongCaptureSampler(tuning: samplerTuning)
        var simAssembler = LongCaptureAssembler(tuning: tuning)
        var scrollY = 0
        var sawPromoted = false
        var sawRejected = false
        while true {
            let frame = tmCrop(content, x: 0, y: scrollY, width: W, height: H)
            switch simSampler.analyze(frame) {
            case .promoted:
                sawPromoted = true
            case .rejected:
                sawRejected = true
            default:
                break
            }
            _ = simAssembler.tick(samples: simSampler.samples,
                                  shifts: simSampler.sampleShifts,
                                  pending: simSampler.pendingSample,
                                  pendingHash: simSampler.pendingHash)
            if scrollY >= simTotalScroll { break }
            scrollY = min(simTotalScroll, scrollY + scrollPerSample)
        }
        let expectedH = H + simTotalScroll
        tmExpectEqual(simAssembler.canvas?.height, expectedH,
                      "长文本滚动 \(scrollPerSample)行/帧：拼出完整高度 \(expectedH)")
        tmExpect(simAssembler.canvas?.pixels == tmCrop(content, x: 0, y: 0, width: W, height: expectedH).pixels,
                 "长文本滚动 \(scrollPerSample)行/帧：画布像素与原长文本完全一致")
        tmExpect(sawRejected, "长文本滚动 \(scrollPerSample)行/帧：走过 pending 全区匹配路径")
        if scrollPerSample == 8 {
            tmExpect(sawPromoted, "长文本滚动 \(scrollPerSample)行/帧：也走过局部匹配晋升路径")
        }
    }

    if tmFailures == 0 {
        print("✅ 长截图模板匹配/dHash/采样/拼接 \(tmChecks) 项断言全部通过")
    } else {
        print("❌ 长截图模板匹配/dHash/采样/拼接 \(tmFailures)/\(tmChecks) 项断言失败")
    }
    return tmFailures
}
