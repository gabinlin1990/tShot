import Foundation

private let tb = TestBed("LongCaptureSessionTests.swift")

// 长截图会话状态机单测：自动识别方向、累进拼接、失败计数、上限

private func lcContent(width: Int, height: Int, seed: Int = 0) -> PixelBuffer {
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

private func lcCrop(_ buffer: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
        let src = ((y + row) * buffer.width + x) * 4
        let dst = row * width * 4
        data.replaceSubrange(dst..<dst + width * 4, with: buffer.pixels[src..<src + width * 4])
    }
    return PixelBuffer(width: width, height: height, pixels: data)
}

/// 跑长截图会话状态机单测，返回失败断言数（0 = 全过）
func runLongCaptureSessionTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let content = lcContent(width: 96, height: 420)
    let W = 96, H = 120
    func frame(y: Int) -> PixelBuffer { lcCrop(content, x: 0, y: y, width: W, height: H) }

    // ============================================================
    // MARK: - 首帧 / 没动
    // ============================================================

    var s = LongCaptureSession()
    tb.expectEqual(s.add(frame(y: 0)), .started, "第一帧 → started")
    tb.expect(s.canvas == frame(y: 0), "画布 = 第一帧")
    tb.expect(s.direction == nil, "方向还没定")
    tb.expectEqual(s.consecutiveFailures, 0, "没有失败")

    tb.expectEqual(s.add(frame(y: 0)), .ignored, "同一帧再来 → ignored")
    tb.expectEqual(s.consecutiveFailures, 0, "没动不算失败")

    // ============================================================
    // MARK: - 自动识别方向：向下
    // ============================================================

    tb.expectEqual(s.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "位移 48 → 识别为向下滚并拼入")
    tb.expectEqual(s.direction, .down, "方向锁定为向下")
    tb.expect(s.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168), "画布 == 内容 0..168 行")

    // 锁定后继续同一方向，不再重复探测
    tb.expectEqual(s.add(frame(y: 96)), .appended(direction: .down, newLines: 48), "继续向下 48")
    tb.expect(s.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 216), "画布 == 内容 0..216 行")

    // 向下锁定后反向滚回已拼过的上方内容 → 已在画布中段，当没动忽略，不重复拼
    tb.expectEqual(s.add(frame(y: 0)), .ignored, "向下后反向滚回 y=0 → ignored")
    tb.expectEqual(s.consecutiveFailures, 0, "向下反向已拼内容不算失败")
    tb.expect(s.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 216), "向下反向 ignored 画布不变")

    // ============================================================
    // MARK: - 直接锁定向下（自动滚动：方向已知，不用四向猜）
    // ============================================================

    var locked = LongCaptureSession()
    tb.expectEqual(locked.add(frame(y: 0)), .started, "锁定向下：首帧 started")
    tb.expect(locked.lockDirectionDown(), "自动滚动开始：直接锁定向下（返回 true）")
    tb.expectEqual(locked.direction, .down, "方向立刻是向下，不用等下一帧去识别")
    tb.expectEqual(locked.add(frame(y: 48)), .appended(direction: .down, newLines: 48),
                   "锁定后第一段滚动画面的结果与自动识别一致")
    tb.expect(locked.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168),
              "锁定向下的画布 == 内容 0..168 行")
    tb.expect(!locked.lockDirectionDown(), "已经锁上就不再改（返回 false）")

    // 首帧之前就锁上：首帧照常建画布，之后直接按向下拼（不再走候选方向）
    var earlyLocked = LongCaptureSession()
    tb.expect(earlyLocked.lockDirectionDown(), "首帧之前也能先锁定向下")
    tb.expectEqual(earlyLocked.add(frame(y: 0)), .started, "先锁定也能正常建立画布")
    tb.expectEqual(earlyLocked.add(frame(y: 48)), .appended(direction: .down, newLines: 48),
                   "先锁定：第一段滚动直接按向下拼入")
    tb.expect(earlyLocked.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168),
              "先锁定的画布 == 内容 0..168 行")

    // 已经锁定了别的方向（用户先手动滚过）→ 不强行改
    var manualUp = LongCaptureSession()
    _ = manualUp.add(frame(y: 240))
    tb.expectEqual(manualUp.add(frame(y: 192)), .appended(direction: .up, newLines: 48), "先手动向上滚 → 锁定向上下")
    tb.expect(!manualUp.lockDirectionDown(), "已锁定向上时调锁定向下 → 不动（返回 false）")
    tb.expectEqual(manualUp.direction, .up, "方向仍是向上")

    // ============================================================
    // MARK: - 自动识别方向：向上（新内容从顶部进）
    // ============================================================

    var up = LongCaptureSession()
    tb.expectEqual(up.add(frame(y: 240)), .started, "向上：从 240 开始")
    tb.expectEqual(up.add(frame(y: 192)), .appended(direction: .up, newLines: 48),
                   "向上位移 48 → 识别为向上滚并拼入")
    tb.expectEqual(up.direction, .up, "方向锁定为向上")
    tb.expectBufferEqual(up.canvas, lcCrop(content, x: 0, y: 192, width: W, height: 168),
                         "向上画布 == 内容 192..360 行（逐像素一致）")
    tb.expectEqual(up.add(frame(y: 144)), .appended(direction: .up, newLines: 48), "继续向上 48")
    tb.expectBufferEqual(up.canvas, lcCrop(content, x: 0, y: 144, width: W, height: 216),
                         "继续向上画布 == 内容 144..360 行")

    // 锁定向上后反向滚回已拼过的内容 → 已在画布中段，当没动忽略，不重复拼
    tb.expectEqual(up.add(frame(y: 240)), .ignored, "反向滚回已拼内容 → ignored（不重复拼）")
    tb.expectEqual(up.consecutiveFailures, 0, "反向已拼内容不算失败")
    tb.expectBufferEqual(up.canvas, lcCrop(content, x: 0, y: 144, width: W, height: 216),
                         "反向 ignored 画布不变")

    // 水平方向：向右 / 向左自动识别（转置复用纵向管线，输出转回原方向）
    let wide = lcContent(width: 420, height: 96)
    func wideFrame(x: Int) -> PixelBuffer { lcCrop(wide, x: x, y: 0, width: 120, height: 96) }

    var right = LongCaptureSession()
    tb.expectEqual(right.add(wideFrame(x: 0)), .started, "向右：首帧 started")
    tb.expectEqual(right.add(wideFrame(x: 48)), .appended(direction: .right, newLines: 48),
                   "向右滚 48 → 拼入（方向 .right）")
    tb.expectEqual(right.direction, .right, "方向锁定为向右")
    tb.expectBufferEqual(right.outputPixelBuffer(),
                         lcCrop(wide, x: 0, y: 0, width: 168, height: 96),
                         "向右画布原方向 == 内容 0..168 列 × 96 行")
    tb.expectEqual(right.outputPixelWidth, 168, "向右输出宽 168")
    tb.expectEqual(right.outputPixelHeight, 96, "向右输出高 96")
    tb.expectEqual(right.add(wideFrame(x: 96)), .appended(direction: .right, newLines: 48),
                   "继续向右 48")
    tb.expectBufferEqual(right.outputPixelBuffer(),
                         lcCrop(wide, x: 0, y: 0, width: 216, height: 96),
                         "继续向右画布 == 内容 0..216 列")
    // 反向滚回已拼过的内容 → ignored
    tb.expectEqual(right.add(wideFrame(x: 0)), .ignored, "向右后反向滚回 x=0 → ignored")
    tb.expectEqual(right.consecutiveFailures, 0, "向右反向不算失败")

    var left = LongCaptureSession()
    tb.expectEqual(left.add(wideFrame(x: 240)), .started, "向左：首帧 started")
    tb.expectEqual(left.add(wideFrame(x: 192)), .appended(direction: .left, newLines: 48),
                   "向左滚 48 → 拼入（方向 .left）")
    tb.expectEqual(left.direction, .left, "方向锁定为向左")
    tb.expectBufferEqual(left.outputPixelBuffer(),
                         lcCrop(wide, x: 192, y: 0, width: 168, height: 96),
                         "向左画布原方向 == 内容 192..360 列")

    // 水平 + 原画面固定左右侧栏：转置后是顶部/底部条带，左侧栏只留最左一份、右侧栏不拼进长图
    let HBAR_H = 96, HFRAME_W = 160, HL = 20, HR = 16, HMID = HFRAME_W - HL - HR
    let leftBar = lcContent(width: HL, height: HBAR_H, seed: 11)
    let rightBar = lcContent(width: HR, height: HBAR_H, seed: 12)
    func hStickyFrame(x: Int) -> PixelBuffer {
        let rowBytes = HFRAME_W * 4
        var data = [UInt8](repeating: 0, count: HFRAME_W * HBAR_H * 4)
        for y in 0..<HBAR_H {
            let dst = y * rowBytes
            data.replaceSubrange(dst..<(dst + HL * 4),
                                 with: leftBar.pixels[(y * HL * 4)..<((y + 1) * HL * 4)])
            let midSrc = (y * wide.width + x) * 4
            data.replaceSubrange((dst + HL * 4)..<(dst + HL * 4 + HMID * 4),
                                 with: wide.pixels[midSrc..<(midSrc + HMID * 4)])
            let rightDst = dst + HL * 4 + HMID * 4
            data.replaceSubrange(rightDst..<(rightDst + HR * 4),
                                 with: rightBar.pixels[(y * HR * 4)..<((y + 1) * HR * 4)])
        }
        return PixelBuffer(width: HFRAME_W, height: HBAR_H, pixels: data)
    }
    func expectedHSticky(startX: Int = 0, contentCols: Int) -> PixelBuffer {
        let outW = HL + contentCols
        var data = [UInt8](repeating: 0, count: outW * HBAR_H * 4)
        let outRowBytes = outW * 4
        for y in 0..<HBAR_H {
            let dst = y * outRowBytes
            data.replaceSubrange(dst..<(dst + HL * 4),
                                 with: leftBar.pixels[(y * HL * 4)..<((y + 1) * HL * 4)])
            let src = (y * wide.width + startX) * 4
            data.replaceSubrange((dst + HL * 4)..<(dst + HL * 4 + contentCols * 4),
                                 with: wide.pixels[src..<(src + contentCols * 4)])
        }
        return PixelBuffer(width: outW, height: HBAR_H, pixels: data)
    }
    var hSticky = LongCaptureSession()
    tb.expectEqual(hSticky.add(hStickyFrame(x: 0)), .started, "水平侧栏：首帧 started")
    tb.expectEqual(hSticky.add(hStickyFrame(x: 24)), .appended(direction: .right, newLines: 24),
                   "水平侧栏：向右滚 24 拼入")
    tb.expectEqual(hSticky.outputPixelWidth, HL + HMID + 24, "水平侧栏：输出宽 = 左侧栏 + 内容")
    tb.expectBufferEqual(hSticky.outputPixelBuffer(), expectedHSticky(contentCols: HMID + 24),
                         "水平侧栏：左侧栏只留最左一份，中间内容续拼、右侧栏不拼进长图")

    // 水平侧栏 + 向左滚：新内容插在左侧栏之后，左侧栏仍只一份
    var hStickyLeft = LongCaptureSession()
    tb.expectEqual(hStickyLeft.add(hStickyFrame(x: 120)), .started, "水平侧栏向左：首帧 started")
    tb.expectEqual(hStickyLeft.add(hStickyFrame(x: 96)), .appended(direction: .left, newLines: 24),
                   "水平侧栏向左：向左滚 24 拼入")
    tb.expectBufferEqual(hStickyLeft.outputPixelBuffer(),
                         expectedHSticky(startX: 96, contentCols: HMID + 24),
                         "水平侧栏向左：左侧栏一份 + 内容 96..244 列")

    // 水平滚动 + 原画面顶部/底部固定栏：裁掉后只拼中间内容（条带不重复出现）
    let HTOP = 20, HBOTTOM = 12
    let hHeader = lcContent(width: 120, height: HTOP, seed: 31)
    let hFooter = lcContent(width: 120, height: HBOTTOM, seed: 32)
    func hTopBottomFrame(x: Int) -> PixelBuffer {
        let rowBytes = 120 * 4
        var data = [UInt8](repeating: 0, count: 120 * 96 * 4)
        for row in 0..<HTOP {
            let src = row * rowBytes
            data.replaceSubrange(src..<(src + rowBytes), with: hHeader.pixels[src..<(src + rowBytes)])
        }
        for row in HTOP..<(96 - HBOTTOM) {
            let src = (row * wide.width + x) * 4
            let dst = row * rowBytes
            data.replaceSubrange(dst..<(dst + rowBytes), with: wide.pixels[src..<(src + rowBytes)])
        }
        for row in 0..<HBOTTOM {
            let src = row * rowBytes
            let dst = (96 - HBOTTOM + row) * rowBytes
            data.replaceSubrange(dst..<(dst + rowBytes), with: hFooter.pixels[src..<(src + rowBytes)])
        }
        return PixelBuffer(width: 120, height: 96, pixels: data)
    }
    // 期望：wide 内容 rows 20..<84、cols 0..<168（高 64、宽 168）
    func expectedHTopBottom() -> PixelBuffer {
        let outW = 168, outH = 96 - HTOP - HBOTTOM
        var data = [UInt8](repeating: 0, count: outW * outH * 4)
        for y in 0..<outH {
            let src = ((HTOP + y) * wide.width) * 4
            let dst = (y * outW) * 4
            data.replaceSubrange(dst..<(dst + outW * 4), with: wide.pixels[src..<(src + outW * 4)])
        }
        return PixelBuffer(width: outW, height: outH, pixels: data)
    }
    var hTopBottom = LongCaptureSession()
    tb.expectEqual(hTopBottom.add(hTopBottomFrame(x: 0)), .started, "水平顶/底栏：首帧 started")
    tb.expectEqual(hTopBottom.add(hTopBottomFrame(x: 48)), .appended(direction: .right, newLines: 48),
                   "水平顶/底栏：向右滚 48 拼入")
    tb.expectEqual(hTopBottom.fixedBandLines, HTOP, "水平顶/底栏：检测出顶部固定栏 20 行")
    tb.expectEqual(hTopBottom.trailingFixedBandLines, HBOTTOM, "水平顶/底栏：检测出底部固定栏 12 行")
    tb.expectBufferEqual(hTopBottom.outputPixelBuffer(), expectedHTopBottom(),
                         "水平顶/底栏：长图只拼中间内容（宽 168 × 高 64）")

    // ============================================================
    // MARK: - 拼不上：失败计数 & 计数清零
    // ============================================================

    var failing = LongCaptureSession()
    failing.add(frame(y: 0))
    let unrelated = lcContent(width: W, height: H, seed: 99)
    let firstFail = failing.add(unrelated)
    if case .failed(.lowConfidence) = firstFail {
        tb.expect(true, "不相关画面 → failed(lowConfidence)")
    } else {
        tb.expect(false, "不相关画面应 lowConfidence，实际 \(firstFail)")
    }
    tb.expectEqual(failing.consecutiveFailures, 1, "失败计数 = 1")
    tb.expect(failing.direction == nil, "失败不该锁定方向")
    tb.expect(failing.canvas == frame(y: 0), "失败不改画布")

    _ = failing.add(unrelated)
    tb.expectEqual(failing.consecutiveFailures, 2, "再次失败 → 2")

    // 之后正常滚一帧：方向仍能识别、计数清零
    tb.expectEqual(failing.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "恢复后正常拼入")
    tb.expectEqual(failing.consecutiveFailures, 0, "成功后失败计数清零")
    tb.expectEqual(failing.direction, .down, "此时锁定方向")

    // 已锁定方向后拼不上
    let afterLockedFail = failing.add(lcContent(width: W, height: H, seed: 5))
    if case .failed = afterLockedFail {
        tb.expect(true, "锁定方向后拼不上 → failed")
    } else {
        tb.expect(false, "锁定方向后拼不上应 failed，实际 \(afterLockedFail)")
    }
    tb.expectEqual(failing.consecutiveFailures, 1, "锁定后失败计数 = 1")

    // ============================================================
    // MARK: - 非法帧
    // ============================================================

    var bad = LongCaptureSession()
    tb.expectEqual(bad.add(PixelBuffer(width: 0, height: 0, pixels: [])), .failed(.sizeMismatch), "0 尺寸帧 → sizeMismatch")

    // ============================================================
    // MARK: - 最大长度上限
    // ============================================================

    var limited = LongCaptureSession(config: StitchConfig(maxLength: 200))
    tb.expectEqual(limited.add(frame(y: 0)), .started, "上限：首帧 120")
    tb.expectEqual(limited.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "上限：168")
    tb.expectEqual(limited.add(frame(y: 96)), .limitReached, "216 > 200 → limitReached")
    tb.expect(limited.isAtLimit, "标记已到上限")
    tb.expect(limited.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168), "到上限后画布保持 168 行")
    tb.expectEqual(limited.add(frame(y: 144)), .limitReached, "到上限后再滚仍是 limitReached")

    // ============================================================
    // MARK: - 位移提示（hint）与 Context scratch 复用
    // ============================================================

    switch ScrollStitch.align(frame: frame(y: 48), canvas: frame(y: 0), direction: .down, hintNewLines: 48) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "hint 猜对 → 快路径仍对齐 48")
    case .failure(let failure):
        tb.expect(false, "hint 猜对不该失败：\(failure)")
    }
    // hint 猜错（300 行开外）：快路径没命中 → 自动退回完整搜索，仍对齐 48
    switch ScrollStitch.align(frame: frame(y: 48), canvas: frame(y: 0), direction: .down, hintNewLines: 300) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "hint 猜错 → 退回完整搜索仍对齐 48")
    case .failure(let failure):
        tb.expect(false, "hint 猜错不该失败：\(failure)")
    }
    // 向上：带符号提示（负 = 向上）同样走快路径；结果对齐 48
    switch ScrollStitch.align(frame: frame(y: 192), canvas: frame(y: 240), direction: .up,
                              hintNewLines: -48) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "向上 hint -48 → 对齐 48")
    case .failure(let failure):
        tb.expect(false, "向上 hint 不该失败：\(failure)")
    }
    // 方向不匹配的提示不启用快路径（向下传负提示仍能靠完整搜索对齐）
    switch ScrollStitch.align(frame: frame(y: 192), canvas: frame(y: 240), direction: .up,
                              hintNewLines: 48) {
    case .success(let alignment):
        tb.expectEqual(alignment.newLines, 48, "向上方向收到正提示 → 忽略提示仍对齐 48")
    case .failure(let failure):
        tb.expect(false, "向上方向收到反向提示不该失败：\(failure)")
    }

    // 同一份 scratch 连续复用两轮：结果一致（数组复写不串数据）
    let scratch = RegistrationScratch()
    let firstRun = ScrollStitch.align(frame: frame(y: 48), canvas: frame(y: 0), direction: .down,
                                      scratch: scratch, hintNewLines: 48)
    let secondRun = ScrollStitch.align(frame: frame(y: 96), canvas: frame(y: 48), direction: .down,
                                       scratch: scratch, hintNewLines: 48)
    if case .success(let a) = firstRun, case .success(let b) = secondRun {
        tb.expectEqual(a.newLines, 48, "scratch 第 1 轮对齐 48")
        tb.expectEqual(b.newLines, 48, "scratch 第 2 轮对齐 48")
    } else {
        tb.expect(false, "scratch 复用两轮都应成功")
    }

    // ============================================================
    // MARK: - 滚轮事件方向提示（只排候选 / 面板先显示，不锁方向）
    // ============================================================

    var hinted = LongCaptureSession()
    tb.expectEqual(hinted.add(frame(y: 0)), .started, "滚轮提示：首帧 started")
    hinted.hintDirection(.up)
    tb.expect(hinted.direction == nil, "滚轮提示不直接锁方向")
    tb.expectEqual(hinted.directionHint, .up, "滚轮提示记下向上")
    tb.expectEqual(hinted.add(frame(y: 48)), .appended(direction: .down, newLines: 48),
                   "提示向上但内容实际向下 → 帧配准照常锁定向下")
    tb.expectEqual(hinted.direction, .down, "帧配准锁定 = 向下")
    hinted.hintDirection(.left)
    tb.expectEqual(hinted.directionHint, .up, "已锁定方向后滚轮提示不再改")

    var hintedRight = LongCaptureSession()
    tb.expectEqual(hintedRight.add(wideFrame(x: 0)), .started, "横向提示：首帧 started")
    hintedRight.hintDirection(.right)
    tb.expect(hintedRight.direction == nil, "横向提示不锁方向")
    tb.expectEqual(hintedRight.add(wideFrame(x: 48)), .appended(direction: .right, newLines: 48),
                   "提示向右 + 内容右移 48 → 帧配准锁定向右")
    tb.expectEqual(hintedRight.direction, .right, "横向锁定 = 向右")

    // ============================================================
    // MARK: - 滚轮增量 → 方向（ScrollEventDirectionResolver）
    // ============================================================

    var resolver = ScrollEventDirectionResolver()
    tb.expect(resolver.add(deltaX: 0, deltaY: -1.5, precise: true) == nil, "精细滚轮：1.5 点还不够阈值不报")
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: -3, precise: true), .down, "累计 -4.5 点 → 向下")
    tb.expect(resolver.add(deltaX: 0, deltaY: -4, precise: true) == nil, "同向继续不重复报")
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: 4, precise: true), .up, "反向 4 点 → 改报向上")
    tb.expect(resolver.add(deltaX: 0, deltaY: -3, precise: true) == nil, "反向只 3 点又不够阈值")
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: -2, precise: true), .down, "反向累计 5 点 → 再报告向下")

    resolver.reset()
    tb.expectEqual(resolver.add(deltaX: 5, deltaY: 1, precise: true), .left, "dx 正向为主 → 向左")
    tb.expectEqual(resolver.add(deltaX: -6, deltaY: 0, precise: true), .right, "dx 负向 → 向右")
    resolver.reset()
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: -1, precise: false), .down, "普通滚轮一格（1 行）就报向下")
    resolver.reset()
    tb.expectEqual(resolver.add(deltaX: 2, deltaY: -4, precise: true), .down, "主轴取幅度大的轴（纵向为主）")
    resolver.reset()
    tb.expect(resolver.add(deltaX: 0, deltaY: -3, precise: true) == nil, "先 -3 点未够阈值")
    tb.expect(resolver.add(deltaX: 0, deltaY: 3, precise: true) == nil, "反向抵消回 0 → 不报")
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: 5, precise: true), .up, "抵消后重新攒 5 点 → 向上")
    resolver.reset()
    tb.expect(resolver.add(deltaX: .nan, deltaY: -10, precise: true) == nil, "NaN 增量直接忽略")
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: -5, precise: true), .down, "忽略脏值后正常判定向下")
    resolver.reset()
    tb.expectEqual(resolver.add(deltaX: 0, deltaY: -4, precise: true), .down, "reset 后同向可重新上报")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 长截图会话 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图会话 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
