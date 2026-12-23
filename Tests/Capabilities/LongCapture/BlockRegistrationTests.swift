import Foundation

// 块级 ZNCC 配准（BlockRegistration）+ dHash 静止判定 + 全图兜底 / 歧义风险单测
private var brFailures = 0
private var brChecks = 0

private func brExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    brChecks += 1
    if !condition {
        brFailures += 1
        print("  ✗ BlockRegistrationTests.swift:\(line)  \(message)")
    }
}

private func brExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    brExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func brExpectBufferEqual(_ actual: CanvasBuffer?, _ expected: PixelBuffer,
                                 _ message: String, line: Int = #line) {
    brExpectBufferEqual(actual?.toPixelBuffer(), expected, message, line: line)
}

private func brExpectClose(_ actual: Double, _ expected: Double, _ message: String,
                           tolerance: Double = 0.001, line: Int = #line) {
    brExpect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func brExpectBufferEqual(_ actual: PixelBuffer?, _ expected: PixelBuffer,
                                 _ message: String, line: Int = #line) {
    guard let actual else {
        brExpect(false, "\(message)：实际为 nil", line: line)
        return
    }
    guard actual.width == expected.width, actual.height == expected.height else {
        brExpect(false, "\(message)：尺寸期望 \(expected.width)x\(expected.height)，实际 \(actual.width)x\(actual.height)", line: line)
        return
    }
    if let first = actual.pixels.indices.first(where: { actual.pixels[$0] != expected.pixels[$0] }) {
        let pixel = first / 4
        brExpect(false, "\(message)：像素不一致，首个差异在 (\(pixel % actual.width), \(pixel / actual.width))", line: line)
        return
    }
    brExpect(true, message, line: line)
}

private func brContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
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

private func brCrop(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let rowBytes = width * 4
    for row in 0..<height {
        let src = ((y + row) * buffer.width + x) * 4
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: buffer.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 暗色稀疏文字页：背景近黑，每 36 行只有 4 行稀疏亮字（不同位置图案都不同）
private func brSparseContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for i in stride(from: 0, to: data.count, by: 4) {
        data[i] = 18
        data[i + 1] = 19
        data[i + 2] = 24
        data[i + 3] = 255
    }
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

/// 周期性重复卡片页：一段 80 行的图案原样重复（文字/卡片高度重复，配准有天生的多解风险）
private func brPeriodicContent(width: Int, height: Int, period: Int = 80) -> PixelBuffer {
    let tile = brContent(width: width, height: period, seed: 11)
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let rowBytes = width * 4
    for row in 0..<height {
        let srcRow = row % period
        let src = srcRow * rowBytes
        let dst = row * rowBytes
        data.replaceSubrange(dst..<(dst + rowBytes), with: tile.pixels[src..<(src + rowBytes)])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 顶部内容空、只有底部一小段有纹理的页面（用来迫使顶部窄带预检失败、走全图兜底）
private func brBottomTexturedContent(width: Int, height: Int, textureStart: Int) -> PixelBuffer {
    let full = brContent(width: width, height: height, seed: 23)
    var data = full.pixels
    for y in 0..<min(textureStart, height) {
        for x in 0..<width {
            let i = (y * width + x) * 4
            data[i] = 30
            data[i + 1] = 30
            data[i + 2] = 30
            data[i + 3] = 255
        }
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

private func brStickyFrame(content: PixelBuffer, header: PixelBuffer, y: Int, height: Int, band: Int) -> PixelBuffer {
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

func runBlockRegistrationTests() -> Int {
    brFailures = 0
    brChecks = 0

    // ============================================================
    // MARK: - 公式 / 几何 / 纹理 / ZNCC（纯函数）
    // ============================================================

    // seamY = nextBlockTop + deltaBottom（deltaBottom = baseH - baseBlockTop）
    // 向下滚 40：base 第 70 行出现在 next 第 30 行；deltaBottom = 120 - 70 = 50；seam = 30 + 50 = 80 = 120 - 40
    brExpectEqual(BlockRegistration.seamY(nextBlockStart: 30, deltaBottom: 50), 80, "向下滚动接缝公式")
    brExpectEqual(120 - BlockRegistration.seamY(nextBlockStart: 30, deltaBottom: 50), 40, "位移 = frameLines - seamY")
    // 向上滚 40：base 第 10 行出现在 next 第 50 行；deltaTop = 10；seam(位移) = 50 - 10 = 40
    brExpectEqual(BlockRegistration.seamYLeading(nextBlockStart: 50, deltaTop: 10), 40, "向上滚动接缝公式")

    // 几何校验：整块必须完全在候选带内、不越界
    brExpect(BlockRegistration.geometryValid(line: 10, cross: 0, height: 8, width: 20,
                                             contentStart: 0, contentEnd: 120, cols: 80),
             "块完全在带内 → 通过")
    brExpect(!BlockRegistration.geometryValid(line: 115, cross: 0, height: 8, width: 20,
                                              contentStart: 0, contentEnd: 120, cols: 80),
             "块跨底边 → 舍弃")
    brExpect(!BlockRegistration.geometryValid(line: 4, cross: 0, height: 8, width: 20,
                                              contentStart: 10, contentEnd: 120, cols: 80),
             "块跨候选带顶边 → 舍弃")
    brExpect(!BlockRegistration.geometryValid(line: 10, cross: 70, height: 8, width: 20,
                                              contentStart: 0, contentEnd: 120, cols: 80),
             "块跨右边界 → 舍弃")
    brExpect(!BlockRegistration.geometryValid(line: 10, cross: -1, height: 8, width: 20,
                                              contentStart: 0, contentEnd: 120, cols: 80),
             "负坐标 → 舍弃")
    brExpect(!BlockRegistration.geometryValid(line: 10, cross: 0, height: 0, width: 20,
                                              contentStart: 0, contentEnd: 120, cols: 80),
             "零高度块 → 舍弃")

    // 纹理强度：纯色块 = 0；有图案的块 > 0
    let flat = [Float](repeating: 0.5, count: 20 * 20)
    brExpectClose(BlockRegistration.textureScore(field: flat, rows: 20, cols: 20,
                                                 line: 0, cross: 0, height: 10, width: 10),
                  0, "纯色块纹理强度 = 0")
    var stripes = [Float](repeating: 0, count: 20 * 20)
    for y in 0..<20 where y % 2 == 0 {
        for x in 0..<20 { stripes[y * 20 + x] = 1 }
    }
    brExpect(BlockRegistration.textureScore(field: stripes, rows: 20, cols: 20,
                                            line: 0, cross: 0, height: 10, width: 10) > 0.4,
             "条纹块纹理强度明显 > 0")

    // ZNCC：完全一致 = 1；亮度整体平移（+偏移）仍 = 1；反相 = -1；无纹理窗口 → nil（不可判）
    var pattern = [Float](repeating: 0, count: 16)
    for i in 0..<16 { pattern[i] = Float((i * 7 + i / 4 * 3) % 11) - 5 }
    var mean = 0.0
    for v in pattern { mean += Double(v) }
    mean /= Double(pattern.count)
    var variance = 0.0
    for v in pattern { variance += (Double(v) - mean) * (Double(v) - mean) }
    brExpectClose(BlockRegistration.zncc(block: pattern, blockMean: mean, blockVar: variance,
                                         field: pattern, cols: 4, line: 0, cross: 0,
                                         height: 4, width: 4,
                                         windowMean: mean, windowVar: variance) ?? -2,
                  1, "ZNCC 完全一致 = 1")
    let brighter = pattern.map { $0 * 0.5 + 20 }
    var bMean = 0.0
    for v in brighter { bMean += Double(v) }
    bMean /= Double(brighter.count)
    var bVar = 0.0
    for v in brighter { bVar += (Double(v) - bMean) * (Double(v) - bMean) }
    brExpectClose(BlockRegistration.zncc(block: pattern, blockMean: mean, blockVar: variance,
                                         field: brighter, cols: 4, line: 0, cross: 0,
                                         height: 4, width: 4,
                                         windowMean: bMean, windowVar: bVar) ?? -2,
                  1, "ZNCC 对整体亮度/对比度变化不变（= 1）")
    let inverted = pattern.map { -$0 }
    brExpectClose(BlockRegistration.zncc(block: pattern, blockMean: mean, blockVar: variance,
                                         field: inverted, cols: 4, line: 0, cross: 0,
                                         height: 4, width: 4,
                                         windowMean: -mean, windowVar: variance) ?? 2,
                  -1, "ZNCC 反相 = -1")
    let flatWindow = [Float](repeating: 3, count: 16)
    brExpect(BlockRegistration.zncc(block: pattern, blockMean: mean, blockVar: variance,
                                    field: flatWindow, cols: 4, line: 0, cross: 0,
                                    height: 4, width: 4,
                                    windowMean: 3, windowVar: 0) == nil,
             "无纹理窗口（方差 0）→ nil，不参与投票")

    // ============================================================
    // MARK: - dHash 帧静止判定
    // ============================================================

    let frameContent = brContent(width: 120, height: 220, seed: 41)
    let frameA = brCrop(frameContent, x: 0, y: 0, width: 120, height: 160)
    let frameB = brCrop(frameContent, x: 0, y: 60, width: 120, height: 160)
    let hashA = DHash.hash(frameA)
    brExpectEqual(hashA, DHash.hash(frameA), "同一帧 dHash 稳定")
    brExpectEqual(DHash.hammingDistance(hashA, hashA), 0, "同一帧汉明距离 = 0")
    brExpect(DHash.isNearlyStatic(hashA, hashA), "同一帧 → 静止")
    brExpect(!DHash.isNearlyStatic(hashA, DHash.hash(frameB)), "滚动后画面变化 → 非静止")
    brExpectEqual(DHash.hammingDistance(hashA, DHash.hash(frameB)), DHash.hammingDistance(DHash.hash(frameB), hashA),
                  "汉明距离对称")
    // 光标闪烁级别的微小改动：只改一个像素 → dHash 不变 / 仍算静止
    var blinkPixels = frameA.pixels
    blinkPixels[0] = blinkPixels[0] == 255 ? 0 : 255
    let blink = PixelBuffer(width: frameA.width, height: frameA.height, pixels: blinkPixels)
    brExpect(DHash.isNearlyStatic(hashA, DHash.hash(blink), threshold: 2),
             "单像素闪烁 → dHash 仍在静止阈值内")
    brExpectEqual(DHash.hammingDistance(DHash.hash(PixelBuffer(width: 10, height: 10, rgba: (255, 255, 255, 255))),
                                        DHash.hash(PixelBuffer(width: 10, height: 10, rgba: (255, 255, 255, 255)))),
                  0, "空白帧 dHash 稳定 = 0 距离")
    brExpectEqual(DHash.hash(PixelBuffer(width: 0, height: 0, pixels: [])), 0, "空尺寸 dHash = 0")

    // ============================================================
    // MARK: - 块级配准：真实位移 / 暗色页 / 降采样量化精修
    // ============================================================

    let W = 140, H = 150
    let big = brContent(width: W, height: 600, seed: 3)
    func frame(y: Int) -> PixelBuffer { brCrop(big, x: 0, y: y, width: W, height: H) }

    // W=140/H=150 → 降采样 ds=2；滚 47（奇数）必须靠全分辨率精修落到 47，不能停在 46/48
    switch ScrollStitch.align(frame: frame(y: 47), canvas: frame(y: 0), direction: .down) {
    case .success(let alignment):
        brExpectEqual(alignment.newLines, 47, "ds=2 下降采样粗定位 + 全分辨率精修 → 精确 47（不是偶数 46/48）")
    case .failure(let failure):
        brExpect(false, "ds=2 滚动 47 不该失败：\(failure)")
    }
    var quantized = LongCaptureSession(candidateDirections: [.down])
    quantized.add(frame(y: 0))
    brExpectEqual(quantized.add(frame(y: 47)), .appended(direction: .down, newLines: 47), "量化精度：拼入 47 行")
    brExpectBufferEqual(quantized.canvas, brCrop(big, x: 0, y: 0, width: W, height: H + 47),
                        "量化精度：长图 = 0..197 行逐像素一致（无重复行 / 无吞行）")

    // 暗色稀疏文字页：连续多步滚动，块级 ZNCC 预检 + 全分辨率复核
    let darkW = 120, darkH = 220
    let darkContent = brSparseContent(width: darkW, height: 1000, seed: 5)
    func darkFrame(y: Int) -> PixelBuffer { brCrop(darkContent, x: 0, y: y, width: darkW, height: darkH) }
    var darkSession = LongCaptureSession(candidateDirections: [.down])
    darkSession.add(darkFrame(y: 0))
    brExpectEqual(darkSession.add(darkFrame(y: 36)), .appended(direction: .down, newLines: 36),
                  "暗色稀疏页滚动 36 行 → 拼入 36")
    brExpectEqual(darkSession.add(darkFrame(y: 108)), .appended(direction: .down, newLines: 72),
                  "暗色稀疏页滚动 72 行 → 拼入 72")
    brExpectEqual(darkSession.add(darkFrame(y: 180)), .appended(direction: .down, newLines: 72),
                  "暗色稀疏页滚动 72 行（第 3 步）→ 拼入 72")
    brExpectBufferEqual(darkSession.canvas, brCrop(darkContent, x: 0, y: 0, width: darkW, height: darkH + 180),
                        "暗色稀疏页多步拼接逐像素一致，无重影 / 无断层")
    brExpect(!darkSession.hasAlignmentRisk, "暗色页正常拼接 → 无对齐风险")

    // 暗色页跳屏（无重叠）：必须失败且画布不动
    var darkJump = LongCaptureSession(candidateDirections: [.down])
    darkJump.add(darkFrame(y: 0))
    let darkJumpResult = darkJump.add(darkFrame(y: 600))
    if case .failed = darkJumpResult {
        brExpect(true, "暗色页跳屏 → 失败不硬拼")
    } else {
        brExpect(false, "暗色页跳屏应失败，实际 \(darkJumpResult)")
    }
    brExpectBufferEqual(darkJump.canvas, darkFrame(y: 0), "暗色页跳屏失败 → 画布保持原样")

    // ============================================================
    // MARK: - 窄带预检失败 → 全图多模板兜底（取消顶部范围限制）
    // ============================================================

    // H=200 的帧里只有底部 20 行有纹理：base = 0..200，next = 100..300。
    // 有纹理的块全在 base 175..200（next 75..100），落在 next 顶部 40% 窄带（top ≤ 68）之外。
    let fallbackH = 200
    let fallbackContent = brBottomTexturedContent(width: 120, height: 420, textureStart: 175)
    let fbBase = brCrop(fallbackContent, x: 0, y: 0, width: 120, height: fallbackH)
    let fbNext = brCrop(fallbackContent, x: 0, y: 100, width: 120, height: fallbackH)
    if let context = BlockRegistration.Context(frame: fbNext, canvas: fbBase,
                                               direction: .down, config: .default) {
        brExpect(context.blocks.count > 0, "底部纹理页能筛选出带纹理的候选块")
        switch context.search(mode: .narrow) {
        case .matched:
            brExpect(false, "只搜 next 顶部窄带不该命中（纹理块在窄带之外）")
        default:
            brExpect(true, "顶部窄带预检未直接命中 → 交给全图兜底")
        }
        switch context.search(mode: .full) {
        case .matched(let approx, _, _):
            brExpect(abs(approx - 100) <= 2, "全图兜底找到真实位移 100（粗定位 \(approx)）")
        case .ambiguous:
            brExpect(false, "全图兜底不该判歧义")
        case .none:
            brExpect(false, "全图兜底应命中底部纹理块")
        }
    } else {
        brExpect(false, "底部纹理页应能构造块级上下文")
    }
    switch ScrollStitch.align(frame: fbNext, canvas: fbBase, direction: .down) {
    case .success(let alignment):
        brExpectEqual(alignment.newLines, 100, "窄带失手 → 全图兜底 + 全分辨率复核 → 精确 100")
    case .failure(let failure):
        brExpect(false, "底部纹理页滚动 100 应靠全图兜底成功：\(failure)")
    }

    // 窄带预检直接命中（普通页面）：不应破坏原有对齐
    let normalBase = frame(y: 0)
    let normalNext = frame(y: 47)
    if let context = BlockRegistration.Context(frame: normalNext, canvas: normalBase,
                                               direction: .down, config: .default),
       case .matched(let approx, _, let crossShift) = context.search(mode: .narrow) {
        brExpect(abs(approx - 47) <= 2, "顶部窄带预检即可粗定位 47（粗定位 \(approx)）")
        brExpectEqual(crossShift, 0, "纯垂直滚动 → dx 偏移 = 0")
    } else {
        brExpect(false, "正常页面顶部窄带预检应命中")
    }

    // ============================================================
    // MARK: - 横向偏移限制（dx 超标拒绝）
    // ============================================================

    // 下一帧同时向下滚 40 行、向右偏 8 像素：默认 maxCrossAxisShiftPx=4 → 拒绝；放宽到 8 → 通过
    let crossContent = brContent(width: 160, height: 500, seed: 61)
    let crossBase = brCrop(crossContent, x: 8, y: 0, width: 120, height: 150)
    let crossNext = brCrop(crossContent, x: 0, y: 40, width: 120, height: 150)
    let strict = ScrollStitch.align(frame: crossNext, canvas: crossBase, direction: .down)
    if case .success(let alignment) = strict {
        brExpect(false, "dx 偏移 8 像素超过默认上限 4，不该对齐成功（实际 \(alignment.newLines)）")
    } else {
        brExpect(true, "dx 偏移超标 → 拒绝，不硬拼")
    }
    var looseConfig = StitchConfig.default
    looseConfig.maxCrossAxisShiftPx = 8
    switch ScrollStitch.align(frame: crossNext, canvas: crossBase, direction: .down, config: looseConfig) {
    case .success(let alignment):
        brExpectEqual(alignment.newLines, 40, "放宽 dx 上限到 8 → 正确对齐 40")
    case .failure(let failure):
        brExpect(false, "放宽 dx 上限后应该能对齐：\(failure)")
    }

    // ============================================================
    // MARK: - 固定条带（吸顶栏）：块级配准同样不把顶栏当内容
    // ============================================================

    let stickyW = 120, stickyH = 160, stickyBand = 40
    let stickyContent = brContent(width: stickyW, height: 600, seed: 13)
    let stickyHeader = brContent(width: stickyW, height: stickyBand, seed: 77)
    func sticky(_ y: Int) -> PixelBuffer {
        brStickyFrame(content: stickyContent, header: stickyHeader, y: y, height: stickyH, band: stickyBand)
    }
    var stickySession = LongCaptureSession(candidateDirections: [.down])
    brExpectEqual(stickySession.add(sticky(0)), .started, "带吸顶栏首帧 → started")
    brExpectEqual(stickySession.add(sticky(32)), .appended(direction: .down, newLines: 32),
                  "带吸顶栏滚 32 → 拼入 32（块来自内容区，不拿顶栏投票）")
    brExpectEqual(stickySession.fixedBandLines, stickyBand, "会话检测出吸顶栏 40")
    brExpectEqual(stickySession.add(sticky(72)), .appended(direction: .down, newLines: 40),
                  "大位移 40 + 吸顶栏 → 仍能拼入 40")
    brExpectBufferEqual(stickySession.canvas,
                        brStickyFrame(content: stickyContent, header: stickyHeader,
                                      y: 0, height: stickyH + 72, band: stickyBand),
                        "带吸顶栏拼完 = 顶栏 + 内容 40..232 行（顶栏只出现一次）")

    // ============================================================
    // MARK: - 高度重复 / 周期性内容：多解 → 标存疑（ambiguous），不猜、不破坏画布
    // ============================================================

    let periodW = 120, periodH = 180
    let periodic = brPeriodicContent(width: periodW, height: 900, period: 80)
    func periodicFrame(y: Int) -> PixelBuffer { brCrop(periodic, x: 0, y: y, width: periodW, height: periodH) }
    let periodicResult = ScrollStitch.align(frame: periodicFrame(y: 20), canvas: periodicFrame(y: 0),
                                            direction: .down)
    brExpectEqual(periodicResult, .failure(.ambiguous),
                  "周期内容存在多个同分对齐峰（隔一个周期）→ ambiguous，不硬选最大票")
    var periodicSession = LongCaptureSession(candidateDirections: [.down])
    periodicSession.add(periodicFrame(y: 0))
    brExpectEqual(periodicSession.add(periodicFrame(y: 100)), .failed(.ambiguous),
                  "周期内容会话 → failed(ambiguous)")
    brExpect(periodicSession.hasAlignmentRisk, "ambiguous → 标记对齐风险（提示用户，不强行拼）")
    brExpectBufferEqual(periodicSession.canvas, periodicFrame(y: 0), "ambiguous 时画布保持原样")

    // 破掉周期性后恢复：顶 160 行与周期帧位移 20 完全一致，底 20 行换成唯一纹理 → 唯一解 20
    let uniqueTail = brContent(width: 120, height: 20, seed: 777)
    var recoverData = [UInt8](repeating: 0, count: 120 * 180 * 4)
    let recoverRowBytes = 120 * 4
    let recoverTop = periodicFrame(y: 20)
    for row in 0..<160 {
        recoverData.replaceSubrange(row * recoverRowBytes..<(row * recoverRowBytes + recoverRowBytes),
                                    with: recoverTop.pixels[row * recoverRowBytes..<(row * recoverRowBytes + recoverRowBytes)])
    }
    for row in 0..<20 {
        let dst = (160 + row) * recoverRowBytes
        recoverData.replaceSubrange(dst..<(dst + recoverRowBytes),
                                    with: uniqueTail.pixels[row * recoverRowBytes..<(row * recoverRowBytes + recoverRowBytes)])
    }
    let recoverFrame = PixelBuffer(width: 120, height: 180, pixels: recoverData)
    brExpectEqual(periodicSession.add(recoverFrame), .appended(direction: .down, newLines: 20),
                  "唯一纹理打破周期歧义后恢复正常拼接（拼入 20 行）")
    brExpect(!periodicSession.hasAlignmentRisk, "恢复成功拼接后对齐风险清除")

    // 人工构造的歧义结果：会话标记对齐风险，画布不动；之后正常帧拼上后风险清除
    var riskSession = LongCaptureSession(candidateDirections: [.down])
    let riskContent = brContent(width: 120, height: 500, seed: 31)
    let riskBase = brCrop(riskContent, x: 0, y: 0, width: 120, height: 140)
    riskSession.add(riskBase)
    let riskUnrelated = brContent(width: 120, height: 140, seed: 902)
    let riskOutcome = riskSession.add(riskUnrelated)
    if case .failed = riskOutcome {
        brExpect(true, "完全无关帧 → 失败")
    } else {
        brExpect(false, "完全无关帧应失败，实际 \(riskOutcome)")
    }
    brExpect(!riskSession.hasAlignmentRisk, "普通低置信失败不设对齐风险（只有 ambiguous 才设）")
    brExpectBufferEqual(riskSession.canvas, riskBase, "失败后画布保持原样，可继续重试")
    let recover = riskSession.add(brCrop(riskContent, x: 0, y: 30, width: 120, height: 140))
    brExpectEqual(recover, .appended(direction: .down, newLines: 30), "失败后下一帧正常恢复拼接")
    brExpect(!riskSession.hasAlignmentRisk, "恢复正常后风险标记清除")

    if brFailures == 0 {
        print("✅ 块级 ZNCC 配准 \(brChecks) 项断言全部通过")
    } else {
        print("❌ 块级 ZNCC 配准 \(brFailures)/\(brChecks) 项断言失败")
    }
    return brFailures
}
