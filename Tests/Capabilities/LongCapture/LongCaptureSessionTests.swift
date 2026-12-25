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

    // 水平方向仍不支持
    let wide = lcContent(width: 420, height: 96)
    func wideFrame(x: Int) -> PixelBuffer { lcCrop(wide, x: x, y: 0, width: 120, height: 96) }

    var right = LongCaptureSession()
    right.add(wideFrame(x: 0))
    let rightResult = right.add(wideFrame(x: 48))
    if case .appended = rightResult {
        tb.expect(false, "水平位移不应拼入，实际 \(rightResult)")
    } else {
        tb.expect(true, "水平位移不拼入")
    }
    tb.expect(right.direction == nil, "方向不锁定为水平")
    tb.expect(right.canvas == wideFrame(x: 0), "水平失败画布保持首帧不变")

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
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 长截图会话 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 长截图会话 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
