import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Cocoa

private let tb = TestBed("RecordingOverlayTests.swift")

// 录制叠加层（实时标注 / 键盘按键 / 摄像头画中画 / 音量表 / 设备选择）的纯逻辑与合成测试

func runRecordingOverlayTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 键盘按键文字（KeystrokeFormatter）
    // ============================================================

    tb.expectEqual(KeystrokeFormatter.label(keyCode: 0, characters: "a", modifierRaw: 0), "A",
                   "普通字母键显示大写")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 8, characters: "c", modifierRaw: KeystrokeFormatter.Modifiers.command.rawValue),
                   "⌘ C", "⌘C 组合键")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 0, characters: "a", modifierRaw: KeystrokeFormatter.Modifiers.command.rawValue | KeystrokeFormatter.Modifiers.shift.rawValue),
                   "⇧⌘ A", "修饰键按 ⌃ ⇧ ⌥ ⌘ 固定顺序，符号紧凑、键名前空一格")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 49, characters: " ", modifierRaw: 0), "Space",
                   "空格键显示 Space")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 36, characters: "\r", modifierRaw: 0), "↩",
                   "回车键显示 ↩")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 123, characters: nil, modifierRaw: 0), "←",
                   "方向键显示箭头")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 96, characters: nil, modifierRaw: 0), "F5",
                   "功能键显示 F5")
    tb.expectEqual(KeystrokeFormatter.label(keyCode: 3, characters: nil, modifierRaw: 0), "#3",
                   "没字符的普通键回退键码")
    tb.expect(KeystrokeFormatter.label(keyCode: 55, characters: nil,
                                       modifierRaw: KeystrokeFormatter.Modifiers.command.rawValue) == nil,
              "纯修饰键（⌘）本身不显示")
    tb.expect(KeystrokeFormatter.label(keyCode: 58, characters: nil, modifierRaw: 0) == nil,
              "纯修饰键（⌥）也不显示")

    // 淡出曲线：停留期内不透明，最后 fadeDuration 秒线性降到 0
    tb.expectClose(KeystrokeFormatter.opacity(age: 0), 1, "刚按下不透明")
    tb.expectClose(KeystrokeFormatter.opacity(age: 1.0), 1, "1 秒后仍不透明")
    tb.expectClose(KeystrokeFormatter.opacity(age: KeystrokeFormatter.displayDuration - KeystrokeFormatter.fadeDuration), 1,
                   "淡出起点仍为 1")
    tb.expectClose(KeystrokeFormatter.opacity(age: KeystrokeFormatter.displayDuration - KeystrokeFormatter.fadeDuration / 2), 0.5,
                   "淡出中点为 0.5")
    tb.expectClose(KeystrokeFormatter.opacity(age: KeystrokeFormatter.displayDuration), 0, "到期归 0")
    tb.expectClose(KeystrokeFormatter.opacity(age: 10), 0, "超时归 0")

    // 可见条目：过滤过期、最多 maxVisible 条、保持时间升序
    let now = Date()
    let entries = [
        KeystrokeEntry(label: "1", timestamp: now.addingTimeInterval(-5)),     // 过期
        KeystrokeEntry(label: "2", timestamp: now.addingTimeInterval(-1.0)),
        KeystrokeEntry(label: "3", timestamp: now.addingTimeInterval(-0.8)),
        KeystrokeEntry(label: "4", timestamp: now.addingTimeInterval(-0.6)),
        KeystrokeEntry(label: "5", timestamp: now.addingTimeInterval(-0.4)),
        KeystrokeEntry(label: "6", timestamp: now.addingTimeInterval(-0.2))
    ]
    let visible = KeystrokeFormatter.visibleEntries(entries, now: now)
    tb.expectEqual(visible.map(\.label), ["3", "4", "5", "6"], "过期条目被滤掉，只保留最新 maxVisible 条")
    tb.expectEqual(KeystrokeFormatter.visibleEntries([], now: now).count, 0, "空列表没有可见条目")

    // ============================================================
    // MARK: - 2) 叠加层几何（RecordingOverlayLayout）
    // ============================================================

    // 标注坐标变换：视图左下原点 → 像素左上原点
    let regionSize = CGSize(width: 400, height: 300)
    let pixelSize = RecordingPixelSize(width: 800, height: 600)
    let transform = RecordingOverlayLayout.annotationTransform(regionSize: regionSize, pixelSize: pixelSize)
    let bottomLeft = CGPoint(x: 0, y: 0).applying(transform)
    let topRight = CGPoint(x: 400, y: 300).applying(transform)
    tb.expectClose(bottomLeft.x, 0, "视图左下角 → 像素 x=0")
    tb.expectClose(bottomLeft.y, 600, "视图左下角 → 像素 y=画面高（左上原点）")
    tb.expectClose(topRight.x, 800, "视图右上角 → 像素 x=画面宽")
    tb.expectClose(topRight.y, 0, "视图右上角 → 像素 y=0")

    // 摄像头画中画：右下角、保持宽高比、在画面内
    let pip4x3 = RecordingOverlayLayout.cameraRect(pixelSize: pixelSize, videoAspect: 4.0 / 3.0)
    tb.expectClose(pip4x3.width, 800 * RecordingOverlayLayout.cameraWidthFraction, "画中画宽度 = 画面宽 × 24%")
    tb.expectClose(pip4x3.width / pip4x3.height, 4.0 / 3.0, "画中画保持 4:3 宽高比")
    tb.expect(pip4x3.maxX <= 800 && pip4x3.maxY <= 600, "画中画不超出画面")
    let margin = 600 * RecordingOverlayLayout.cameraMarginFraction
    tb.expectClose(pip4x3.maxX, 800 - margin, "画中画贴右边缘留白")
    tb.expectClose(pip4x3.maxY, 600 - margin, "画中画贴下边缘留白")
    let pip16x9 = RecordingOverlayLayout.cameraRect(pixelSize: pixelSize, videoAspect: 16.0 / 9.0)
    tb.expect(pip16x9.width > pip16x9.height, "16:9 摄像头为横向显示器")
    // 竖构图摄像头受最大高度限制（不会占满半屏）
    let pipPortrait = RecordingOverlayLayout.cameraRect(pixelSize: pixelSize, videoAspect: 9.0 / 16.0)
    tb.expect(pipPortrait.height <= 600 * RecordingOverlayLayout.cameraMaxHeightFraction + 0.001,
              "竖屏摄像头高度不超过画面 40%")
    tb.expect(pipPortrait.width <= 800, "竖屏画中画在画面内")
    tb.expectClose(RecordingOverlayLayout.cameraCornerRadius(for: pip4x3),
                   min(pip4x3.width, pip4x3.height) * 0.08, "圆角 = 短边 8%")

    // 按键胶囊：字号随画面高度缩放，尺寸随文字变宽，整排底部居中
    tb.expectClose(RecordingOverlayLayout.keystrokeFontSize(pixelSize: RecordingPixelSize(width: 1920, height: 1080)),
                   38.88, "1080p 字号 = 1080 × 3.6%", tolerance: 0.01)
    tb.expectEqual(RecordingOverlayLayout.keystrokeFontSize(pixelSize: RecordingPixelSize(width: 200, height: 100)), 14,
                   "小画面字号夹到最小 14")
    tb.expectEqual(RecordingOverlayLayout.keystrokeFontSize(pixelSize: RecordingPixelSize(width: 8000, height: 4000)), 64,
                   "超大画面字号夹到最大 64")
    let shortBadge = RecordingOverlayLayout.keystrokeBadgeSize(label: "A", fontSize: 20)
    let longBadge = RecordingOverlayLayout.keystrokeBadgeSize(label: "⇧ ⌘ Space", fontSize: 20)
    tb.expect(longBadge.width > shortBadge.width, "长按键文字胶囊更宽")
    tb.expectClose(shortBadge.height, 20 * 1.9, "胶囊高度 = 字号 × 1.9", tolerance: 0.01)
    let badgeRects = RecordingOverlayLayout.keystrokeRects(labels: ["A", "Space"], pixelSize: pixelSize)
    tb.expectEqual(badgeRects.count, 2, "两个按键两个胶囊")
    tb.expect(badgeRects.allSatisfy { CGRect(x: 0, y: 0, width: 800, height: 600).contains($0) },
              "按键胶囊都在画面内")
    tb.expect(badgeRects[1].minX >= badgeRects[0].maxX, "按键胶囊从左到右不重叠")
    let rowCenter = (badgeRects[0].minX + badgeRects[1].maxX) / 2
    tb.expectClose(rowCenter, 400, "整排水平居中", tolerance: 0.5)
    tb.expect(badgeRects[0].maxY < 600, "按键胶囊在画面下方留白之上")

    // ============================================================
    // MARK: - 3) 音量表（AudioLevelMeter）
    // ============================================================

    tb.expectClose(AudioLevelMeter.normalizedLevel(peakAmplitude: 0), 0, "静音电平 0")
    tb.expectClose(AudioLevelMeter.normalizedLevel(peakAmplitude: 1), 1, "满刻度电平 1")
    tb.expectClose(AudioLevelMeter.normalizedLevel(peakAmplitude: 0.01), 0.2, "0.01 振幅 = -40dB → (50-40)/50 = 0.2", tolerance: 0.001)
    tb.expectClose(AudioLevelMeter.normalizedLevel(peakAmplitude: 0.00001), 0, "-100dB 夹到 0")
    tb.expectEqual(AudioLevelMeter.litSegments(level: 0), 0, "电平 0 不点亮")
    tb.expectEqual(AudioLevelMeter.litSegments(level: 0.01), 1, "刚有电平点亮 1 段")
    tb.expectEqual(AudioLevelMeter.litSegments(level: 1), AudioLevelMeter.segmentCount, "满电平点亮全部 12 段")
    tb.expect(AudioLevelMeter.isWarningSegment(8), "第 9 段起为警示色")
    tb.expect(!AudioLevelMeter.isWarningSegment(7), "第 8 段仍是绿色")
    // 平滑：同 dt 下上升比回落快（一次跳变后的进度）
    let rising = AudioLevelMeter.smoothed(previous: 0, peakAmplitude: 1, elapsed: 0.02)
    let falling = AudioLevelMeter.smoothed(previous: 1, peakAmplitude: 0, elapsed: 0.02)
    tb.expect(rising > 1 - falling, "上升沿比回落沿更快接近目标")

    // ============================================================
    // MARK: - 4) 叠加状态柜（RecordingOverlayState）
    // ============================================================

    let state = RecordingOverlayState()
    tb.expect(!state.snapshot(now: now).hasContent, "空状态无叠加内容")
    let annotation = Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), lineWidth: 4)
    state.addAnnotation(annotation)
    tb.expectEqual(state.annotationCount, 1, "加了一条标注")
    tb.expect(state.snapshot(now: now).hasContent, "有标注就有叠加内容")
    tb.expect(state.undoLastAnnotation(), "撤销成功")
    tb.expect(!state.undoLastAnnotation(), "空了撤销返回 false")
    state.addAnnotation(annotation)
    state.addAnnotation(annotation)
    state.clearAnnotations()
    tb.expectEqual(state.annotationCount, 0, "清空标注")
    state.addKeystroke(KeystrokeEntry(label: "A", timestamp: now))
    tb.expectEqual(state.visibleKeystrokes(now: now).map(\.label), ["A"], "按键写进状态柜")
    state.reset()
    tb.expect(!state.snapshot(now: now).hasContent, "reset 清空全部叠加层")

    // ============================================================
    // MARK: - 5) 录制选项持久化（新字段 + 老快照回退）
    // ============================================================

    let suiteName = "tShot.tests.recordingOverlay"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defaults.removePersistentDomain(forName: suiteName)
        var options = RecordingOptions.default
        options.microphoneDeviceID = "mic-uid-123"
        options.liveAnnotation = true
        options.displaysKeystrokes = true
        options.showsCamera = true
        RecordingOptionsStore.save(options, defaults: defaults)
        let loaded = RecordingOptionsStore.load(defaults: defaults)
        tb.expectEqual(loaded.microphoneDeviceID, "mic-uid-123", "麦克风设备 ID 持久化")
        tb.expect(loaded.liveAnnotation && loaded.displaysKeystrokes && loaded.showsCamera, "三个叠加开关持久化")

        // 老快照（没有新字段）仍能解出来，新字段回退默认关
        let legacy = """
        {"version":1,"frameRate":24,"showsCursor":false,"quality":"hd","countdownSeconds":3,"capturesSystemAudio":true,"capturesMicrophone":true}
        """
        if let data = legacy.data(using: .utf8), let decoded = RecordingOptionsStore.options(fromSnapshot: data) {
            tb.expectEqual(decoded.frameRate, 24, "老快照帧率照常读出")
            tb.expectEqual(decoded.quality, .hd, "老快照清晰度照常读出")
            tb.expectEqual(decoded.microphoneDeviceID, nil, "老快照麦克风设备回退系统默认")
            tb.expect(!decoded.liveAnnotation && !decoded.displaysKeystrokes && !decoded.showsCamera,
                      "老快照三个叠加开关回退默认关")
        } else {
            tb.expect(false, "老快照应能解码")
        }
        defaults.removePersistentDomain(forName: suiteName)
    } else {
        tb.expect(false, "无法创建测试用 UserDefaults")
    }

    // ============================================================
    // MARK: - 6) 合成器（像素级：标注 / 按键 / 摄像头画中画）
    // ============================================================

    if let blueBuffer = makeBGRASampleBuffer(width: 80, height: 60, r: 0, g: 0, b: 255) {
        let compositorState = RecordingOverlayState()
        let compositor = RecordingCompositor(regionSize: CGSize(width: 80, height: 60), overlay: compositorState)
        tb.expect(compositor.composite(blueBuffer, now: Date()) == nil, "没有叠加内容时原样返回 nil")

        // 标注：视图坐标（y 向上）矩形 (10,10,20,20) → 像素 y 30...50
        compositorState.addAnnotation(Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                                 color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), lineWidth: 6))
        if let composited = compositor.composite(blueBuffer, now: Date()),
           let out = CMSampleBufferGetImageBuffer(composited) {
            let topEdge = pixelRGB(out, x: 20, y: 32)
            let bottomEdge = pixelRGB(out, x: 20, y: 49)
            let inside = pixelRGB(out, x: 20, y: 40)
            let flippedSpot = pixelRGB(out, x: 20, y: 20)
            tb.expect(topEdge.r > 150 && topEdge.b < 120, "标注上边烧进像素 y≈32（左上原点方向正确）")
            tb.expect(bottomEdge.r > 150 && bottomEdge.b < 120, "标注下边烧进像素 y≈49")
            tb.expect(inside.b > 200 && inside.r < 80, "标注内部保持原背景（只描边不填充）")
            tb.expect(flippedSpot.b > 200, "翻转位置没有误画（坐标方向没搞反）")
        } else {
            tb.expect(false, "有标注时应产出合成帧")
        }

        // 像素缓冲池复用：连续合成两帧时，后一帧不得覆盖仍在使用的上一帧缓冲
        if let first = compositor.composite(blueBuffer, now: Date()),
           let firstOut = CMSampleBufferGetImageBuffer(first) {
            compositorState.addAnnotation(Annotation(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                                     color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), lineWidth: 6))
            if let second = compositor.composite(blueBuffer, now: Date()),
               let secondOut = CMSampleBufferGetImageBuffer(second) {
                let firstTop = pixelRGB(firstOut, x: 20, y: 32)
                tb.expect(firstTop.r > 150 && firstTop.g < 120, "池复用：连续合成后上一帧缓冲内容不被覆盖")
                tb.expect(secondOut !== firstOut, "池复用：两帧同时存活时从池里取到不同缓冲")
            } else {
                tb.expect(false, "池复用：第二帧应能合成")
            }
        } else {
            tb.expect(false, "池复用：第一帧应能合成")
        }

        // 摄像头画中画：绿色小图叠到右下角
        compositorState.clearAnnotations()
        if let green = makeCGImage(width: 40, height: 30, r: 0, g: 255, b: 0) {
            compositorState.setCameraFrame(green)
            if let composited = compositor.composite(blueBuffer, now: Date()),
               let out = CMSampleBufferGetImageBuffer(composited) {
                let pip = RecordingOverlayLayout.cameraRect(pixelSize: RecordingPixelSize(width: 80, height: 60),
                                                             videoAspect: 4.0 / 3.0)
                let center = pixelRGB(out, x: Int(pip.midX), y: Int(pip.midY))
                tb.expect(center.g > 150 && center.b < 120, "摄像头画面烧进右下角画中画")
                let corner = pixelRGB(out, x: 5, y: 5)
                tb.expect(corner.b > 200 && corner.g < 80, "画中画之外的画面不变")
            } else {
                tb.expect(false, "有摄像头帧时应产出合成帧")
            }
        }

        // 键盘按键：底部居中出现胶囊
        compositorState.clearCameraFrame()
        compositorState.addKeystroke(KeystrokeEntry(label: "A", timestamp: Date()))
        if let composited = compositor.composite(blueBuffer, now: Date()),
           let out = CMSampleBufferGetImageBuffer(composited) {
            let rect = RecordingOverlayLayout.keystrokeRects(labels: ["A"],
                                                             pixelSize: RecordingPixelSize(width: 80, height: 60))[0]
            let pill = pixelRGB(out, x: Int(rect.minX + rect.height * 0.25), y: Int(rect.midY))
            tb.expect(pill.b < 220, "按键胶囊底色覆盖在画面上")
        } else {
            tb.expect(false, "有按键时应产出合成帧")
        }

        // 过期按键不再烧进画面（回到无内容 → 返回 nil）
        compositorState.clearKeystrokes()
        compositorState.addKeystroke(KeystrokeEntry(label: "A", timestamp: Date().addingTimeInterval(-10)))
        tb.expect(compositor.composite(blueBuffer, now: Date()) == nil, "过期按键不再合成")
    } else {
        tb.expect(false, "无法创建测试像素缓冲")
    }

    if tb.failures == 0 {
        print("✅ 录制叠加层与音量表 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 录制叠加层与音量表 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

// MARK: - 像素级测试辅助

private func makeBGRAFormatDescription(width: Int, height: Int) -> CMFormatDescription? {
    var formatDescription: CMFormatDescription?
    let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                                codecType: kCVPixelFormatType_32BGRA,
                                                width: Int32(width), height: Int32(height),
                                                extensions: nil,
                                                formatDescriptionOut: &formatDescription)
    return status == noErr ? formatDescription : nil
}

private func makeBGRASampleBuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> CMSampleBuffer? {
    guard let formatDescription = makeBGRAFormatDescription(width: width, height: height) else { return nil }
    var pixelBuffer: CVPixelBuffer?
    let createStatus = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                          nil, &pixelBuffer)
    guard createStatus == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    if let base = CVPixelBufferGetBaseAddress(buffer) {
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                row[x * 4 + 0] = b
                row[x * 4 + 1] = g
                row[x * 4 + 2] = r
                row[x * 4 + 3] = 255
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                    presentationTimeStamp: CMTime(value: 0, timescale: 30),
                                    decodeTimeStamp: .invalid)
    let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                          imageBuffer: buffer,
                                                          formatDescription: formatDescription,
                                                          sampleTiming: &timing,
                                                          sampleBufferOut: &sampleBuffer)
    return status == noErr ? sampleBuffer : nil
}

private func makeCGImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> CGImage? {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: data.count, by: 4) {
        data[index + 0] = r
        data[index + 1] = g
        data[index + 2] = b
        data[index + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

private func pixelRGB(_ buffer: CVImageBuffer, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return (0, 0, 0) }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
    return (row[x * 4 + 2], row[x * 4 + 1], row[x * 4 + 0])
}
