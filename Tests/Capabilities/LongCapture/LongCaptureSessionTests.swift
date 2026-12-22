import Foundation

// 长截图会话状态机单测：自动识别方向、累进拼接、失败计数、上限
private var sessionLcFailures = 0
private var sessionLcChecks = 0

private func lcExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    sessionLcChecks += 1
    if !condition {
        sessionLcFailures += 1
        print("  ✗ LongCaptureSessionTests.swift:\(line)  \(message)")
    }
}

private func lcExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    lcExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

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
    sessionLcFailures = 0
    sessionLcChecks = 0

    let content = lcContent(width: 96, height: 420)
    let W = 96, H = 120
    func frame(y: Int) -> PixelBuffer { lcCrop(content, x: 0, y: y, width: W, height: H) }

    // ============================================================
    // MARK: - 首帧 / 没动
    // ============================================================

    var s = LongCaptureSession()
    lcExpectEqual(s.add(frame(y: 0)), .started, "第一帧 → started")
    lcExpect(s.canvas == frame(y: 0), "画布 = 第一帧")
    lcExpect(s.direction == nil, "方向还没定")
    lcExpectEqual(s.consecutiveFailures, 0, "没有失败")

    lcExpectEqual(s.add(frame(y: 0)), .ignored, "同一帧再来 → ignored")
    lcExpectEqual(s.consecutiveFailures, 0, "没动不算失败")

    // ============================================================
    // MARK: - 自动识别方向：向下
    // ============================================================

    lcExpectEqual(s.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "位移 48 → 识别为向下滚并拼入")
    lcExpectEqual(s.direction, .down, "方向锁定为向下")
    lcExpect(s.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168), "画布 == 内容 0..168 行")

    // 锁定后继续同一方向，不再重复探测
    lcExpectEqual(s.add(frame(y: 96)), .appended(direction: .down, newLines: 48), "继续向下 48")
    lcExpect(s.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 216), "画布 == 内容 0..216 行")

    // ============================================================
    // MARK: - 自动识别方向：向上
    // ============================================================

    var up = LongCaptureSession()
    lcExpectEqual(up.add(frame(y: 240)), .started, "向上：从 240 开始")
    lcExpectEqual(up.add(frame(y: 192)), .appended(direction: .up, newLines: 48), "内容上移 → 识别为向上滚")
    lcExpectEqual(up.direction, .up, "方向锁定为向上")
    lcExpect(up.canvas == lcCrop(content, x: 0, y: 192, width: W, height: 168), "向上拼完 == 内容 192..360 行")

    // ============================================================
    // MARK: - 自动识别方向：水平向右
    // ============================================================

    let wide = lcContent(width: 420, height: 96)
    func wideFrame(x: Int) -> PixelBuffer { lcCrop(wide, x: x, y: 0, width: 120, height: 96) }

    var right = LongCaptureSession()
    right.add(wideFrame(x: 0))
    lcExpectEqual(right.add(wideFrame(x: 48)), .appended(direction: .right, newLines: 48), "横向位移 → 识别为向右滚")
    lcExpectEqual(right.direction, .right, "方向锁定为向右")
    lcExpect(right.canvas == lcCrop(wide, x: 0, y: 0, width: 168, height: 96), "向右拼完 == 内容 0..168 列")

    // ============================================================
    // MARK: - 拼不上：失败计数 & 计数清零
    // ============================================================

    var failing = LongCaptureSession()
    failing.add(frame(y: 0))
    let unrelated = lcContent(width: W, height: H, seed: 99)
    let firstFail = failing.add(unrelated)
    if case .failed(.lowConfidence) = firstFail {
        lcExpect(true, "不相关画面 → failed(lowConfidence)")
    } else {
        lcExpect(false, "不相关画面应 lowConfidence，实际 \(firstFail)")
    }
    lcExpectEqual(failing.consecutiveFailures, 1, "失败计数 = 1")
    lcExpect(failing.direction == nil, "失败不该锁定方向")
    lcExpect(failing.canvas == frame(y: 0), "失败不改画布")

    _ = failing.add(unrelated)
    lcExpectEqual(failing.consecutiveFailures, 2, "再次失败 → 2")

    // 之后正常滚一帧：方向仍能识别、计数清零
    lcExpectEqual(failing.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "恢复后正常拼入")
    lcExpectEqual(failing.consecutiveFailures, 0, "成功后失败计数清零")
    lcExpectEqual(failing.direction, .down, "此时锁定方向")

    // 已锁定方向后拼不上
    let afterLockedFail = failing.add(lcContent(width: W, height: H, seed: 5))
    if case .failed = afterLockedFail {
        lcExpect(true, "锁定方向后拼不上 → failed")
    } else {
        lcExpect(false, "锁定方向后拼不上应 failed，实际 \(afterLockedFail)")
    }
    lcExpectEqual(failing.consecutiveFailures, 1, "锁定后失败计数 = 1")

    // ============================================================
    // MARK: - 非法帧
    // ============================================================

    var bad = LongCaptureSession()
    lcExpectEqual(bad.add(PixelBuffer(width: 0, height: 0, pixels: [])), .failed(.sizeMismatch), "0 尺寸帧 → sizeMismatch")

    // ============================================================
    // MARK: - 最大长度上限
    // ============================================================

    var limited = LongCaptureSession(config: StitchConfig(maxLength: 200))
    lcExpectEqual(limited.add(frame(y: 0)), .started, "上限：首帧 120")
    lcExpectEqual(limited.add(frame(y: 48)), .appended(direction: .down, newLines: 48), "上限：168")
    lcExpectEqual(limited.add(frame(y: 96)), .limitReached, "216 > 200 → limitReached")
    lcExpect(limited.isAtLimit, "标记已到上限")
    lcExpect(limited.canvas == lcCrop(content, x: 0, y: 0, width: W, height: 168), "到上限后画布保持 168 行")
    lcExpectEqual(limited.add(frame(y: 144)), .limitReached, "到上限后再滚仍是 limitReached")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if sessionLcFailures == 0 {
        print("✅ 长截图会话 \(sessionLcChecks) 项断言全部通过")
    } else {
        print("❌ 长截图会话 \(sessionLcFailures)/\(sessionLcChecks) 项断言失败")
    }
    return sessionLcFailures
}
