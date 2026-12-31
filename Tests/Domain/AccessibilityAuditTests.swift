import Cocoa
import CoreGraphics

private let tb = TestBed("AccessibilityAuditTests.swift")

// 补充一轮无障碍检查（纯逻辑层）：
// 1) Increase Contrast / Reduce Transparency → PanelStyle 调色板与面板几何
// 2) 键盘焦点：历史截图网格导航、录制控制条焦点循环 / 按键映射、录屏预览裁剪条微调
// 3) 录屏 / 历史 / OCR 浮窗的 VoiceOver 标签与元素清单

private func gray(_ color: NSColor) -> (white: CGFloat, alpha: CGFloat) {
    let converted = color.usingColorSpace(.genericGray) ?? color
    return (converted.whiteComponent, converted.alphaComponent)
}

func runAccessibilityAuditTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    // ============================================================
    // MARK: - 1) PanelStyle：Increase Contrast / Reduce Transparency
    // ============================================================

    let normal = PanelStyle.palette(increaseContrast: false, reduceTransparency: false)
    let reduceTransparency = PanelStyle.palette(increaseContrast: false, reduceTransparency: true)
    let increaseContrast = PanelStyle.palette(increaseContrast: true, reduceTransparency: false)
    let both = PanelStyle.palette(increaseContrast: true, reduceTransparency: true)
    let srgb = { (color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) in
        let converted = color.usingColorSpace(.sRGB) ?? color
        return (converted.redComponent, converted.greenComponent, converted.blueComponent, converted.alphaComponent)
    }

    let normalFill = srgb(normal.fillColor)
    tb.expectClose(normalFill.r, 0x17 / 255.0, "常态底色冷灰蓝 R #17", tolerance: 0.002)
    tb.expectClose(normalFill.g, 0x1C / 255.0, "常态底色冷灰蓝 G #1C", tolerance: 0.002)
    tb.expectClose(normalFill.b, 0x24 / 255.0, "常态底色冷灰蓝 B #24", tolerance: 0.002)
    tb.expectClose(normalFill.a, 0.94, "常态底色 alpha 0.94（略透）")
    tb.expectClose(srgb(normal.borderColor).a, 0.20, "常态边框 alpha 0.20")
    tb.expectEqual(normal.borderWidth, 1, "常态边框 1pt")
    tb.expect(normal.highlightColor != nil, "常态保留顶部轻微高光渐变")
    tb.expectClose(srgb(normal.buttonFillColor).a, 0.13, "常态按钮底色 0.13")
    tb.expectClose(srgb(normal.buttonHoverFillColor).a, 0.26, "常态按钮悬停 0.26")
    tb.expectClose(srgb(normal.textSecondary).a, 0.66, "常态次要文字 0.66")
    tb.expectClose(normal.focusRingWidth, 2, "常态焦点环 2pt")
    tb.expect(normal.focusRingColor.isEqual(normal.accentInkColor), "常态焦点环用主题强调墨色")

    // Reduce Transparency：底色 / 按钮全部不透明，去掉顶部半透明高光与内阴影
    tb.expectClose(srgb(reduceTransparency.fillColor).a, 1.0, "降低透明度：面板底色完全不透明")
    tb.expect(reduceTransparency.highlightColor == nil, "降低透明度：去掉顶部半透明高光渐变")
    tb.expect(reduceTransparency.shadeColor == nil, "降低透明度：去掉底部内阴影")
    tb.expectClose(srgb(reduceTransparency.borderColor).a, 0.34, "降低透明度：边框提高到 0.34")
    tb.expectClose(srgb(reduceTransparency.buttonFillColor).a, 0.18, "降低透明度：按钮底色更实")
    tb.expectClose(srgb(reduceTransparency.buttonHoverFillColor).a, 0.36, "降低透明度：按钮悬停更实")
    tb.expectClose(srgb(reduceTransparency.textSecondary).a, 0.78, "降低透明度：次要文字提高到 0.78")
    tb.expectEqual(reduceTransparency.borderWidth, 1, "降低透明度：边框仍 1pt")

    // Increase Contrast：不透明更深底 + 粗亮边框 + 文字 / 禁用态 / 焦点环全部增强 + 去阴影装饰
    let icFill = srgb(increaseContrast.fillColor)
    tb.expectClose(icFill.r, 0x0C / 255.0, "增强对比度：底色更深 R #0C", tolerance: 0.002)
    tb.expectClose(icFill.g, 0x10 / 255.0, "增强对比度：底色更深 G #10", tolerance: 0.002)
    tb.expectClose(icFill.b, 0x16 / 255.0, "增强对比度：底色更深 B #16", tolerance: 0.002)
    tb.expectClose(icFill.a, 1.0, "增强对比度：底色完全不透明")
    tb.expectClose(srgb(increaseContrast.borderColor).a, 0.88, "增强对比度：边框 alpha 0.88")
    tb.expectClose(increaseContrast.borderWidth, 2, "增强对比度：边框加粗到 2pt")
    tb.expect(increaseContrast.highlightColor == nil, "增强对比度：去掉顶部渐变")
    tb.expect(increaseContrast.shadeColor == nil, "增强对比度：去掉底部内阴影")
    tb.expect(increaseContrast.shadowColor == nil, "增强对比度：去掉外柔影装饰")
    tb.expectClose(srgb(increaseContrast.buttonFillColor).a, 0.28, "增强对比度：按钮底色 0.28")
    tb.expectClose(srgb(increaseContrast.buttonHoverFillColor).a, 0.58, "增强对比度：按钮悬停 0.58")
    tb.expectClose(srgb(increaseContrast.textSecondary).a, 0.96, "增强对比度：次要文字 0.96")
    tb.expectClose(srgb(increaseContrast.textMuted).a, 0.86, "增强对比度：弱文字 0.86")
    tb.expectClose(srgb(increaseContrast.textDisabled).a, 0.66, "增强对比度：禁用文字 0.66")
    tb.expectClose(srgb(increaseContrast.trackFillColor).a, 0.48, "增强对比度：滑轨底色 0.48")
    tb.expectClose(increaseContrast.focusRingWidth, 3, "增强对比度：焦点环加粗到 3pt")
    tb.expect(srgb(increaseContrast.textSecondary).a > srgb(normal.textSecondary).a,
             "增强对比度：次要文字对比度高于常态")
    tb.expect(srgb(increaseContrast.borderColor).a > srgb(normal.borderColor).a,
             "增强对比度：边框对比度高于常态")

    // 两个选项同时开：沿用增强对比度的高对比配色，且保持不透明
    tb.expectClose(srgb(both.fillColor).a, 1.0, "同时开启：保持不透明")
    tb.expectClose(both.borderWidth, 2, "同时开启：边框仍 2pt")
    tb.expect(both.highlightColor == nil, "同时开启：无高光渐变")
    tb.expect(both.shadowColor == nil, "同时开启：无外柔影")

    // 绘制缓存 key 必须能区分选项，缓存才会及时失效
    tb.expectEqual(PanelStyle.DisplayOptions.standard.key, "n-op", "默认显示选项 key")
    tb.expectEqual(PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: false).key, "hc-op",
                   "增强对比度 key")
    tb.expectEqual(PanelStyle.DisplayOptions(increaseContrast: false, reduceTransparency: true).key, "n-rt",
                   "降低透明度 key")
    tb.expect(PanelStyle.DisplayOptions.current == PanelStyle.DisplayOptions.current,
             "读取当前系统显示选项是稳定值")

    // 面板路径内缩 = 边框宽的一半（增强对比度 2pt → 1pt，不画出界）
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
    let path1 = PanelStyle.panelPath(in: bounds, borderWidth: 1)
    let path2 = PanelStyle.panelPath(in: bounds, borderWidth: 2)
    tb.expectClose(path1.bounds.minX, 0.5, "1pt 边框路径内缩 0.5")
    tb.expectClose(path2.bounds.minX, 1.0, "2pt 边框路径内缩 1")
    tb.expectClose(path2.bounds.width, bounds.width - 2, "2pt 边框路径宽度少 2")

    // ============================================================
    // MARK: - 2) 键盘焦点：历史截图网格导航
    // ============================================================

    tb.expect(HistoryGridNavigation.destination(from: 0, count: 0, move: .right) == nil,
              "空网格没有可聚焦项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 0, count: 7, move: .right), 1, "右移 1 项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 2, count: 7, move: .right), 3, "第 2 项右移到下一行首")
    tb.expectEqual(HistoryGridNavigation.destination(from: 0, count: 7, move: .left), 0, "最左再左移夹住")
    tb.expectEqual(HistoryGridNavigation.destination(from: 6, count: 7, move: .right), 6, "最右再右移夹住")
    tb.expectEqual(HistoryGridNavigation.destination(from: 1, count: 7, move: .down), 4, "下移一行（+3）")
    tb.expectEqual(HistoryGridNavigation.destination(from: 1, count: 7, move: .up), 1, "首行上移停在同列")
    tb.expectEqual(HistoryGridNavigation.destination(from: 7, count: 9, move: .up), 4, "第二行上移回第一行")
    tb.expectEqual(HistoryGridNavigation.destination(from: 7, count: 9, move: .down), 7, "末行下移停在同列")
    tb.expectEqual(HistoryGridNavigation.destination(from: 0, count: 4, move: .down), 3, "下一行不满时落到最后一列可用的项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 4, count: 7, move: .pageDown), 6, "PageDown 夹在最后一项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 2, count: 7, move: .pageUp), 0, "PageUp 夹在第一项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 5, count: 9, move: .first), 0, "Home 跳到第一项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 1, count: 9, move: .last), 8, "End 跳到最后一项")
    tb.expectEqual(HistoryGridNavigation.destination(from: 99, count: 5, move: .left), 3, "越界起点先夹回范围")
    tb.expectEqual(HistoryGridNavigation.destination(from: 0, count: 1, move: .down), 0, "单项网格任意方向仍停在唯一项")

    // ============================================================
    // MARK: - 3) 键盘焦点：录制控制条
    // ============================================================

    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .ready),
                   [.start, .frameRate, .quality, .countdown, .sound, .microphone, .cursor,
                    .liveAnnotation, .keystrokes, .camera, .cancel],
                   "就绪态焦点顺序 = 从左到右 11 个控件")
    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .countdown), [.cancel],
                   "倒计时态只有取消按钮可聚焦")
    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .recording), [.stop],
                   "录制态只有停止按钮可聚焦")

    // 没摄像头（镜头置灰）时焦点跳过「镜头」，不会停在灰掉的开关上
    let noCameraButtons = RecordingControlKeyboard.activeButtons(for: .ready, cameraEnabled: false)
    tb.expectEqual(noCameraButtons, [.start, .frameRate, .quality, .countdown, .sound, .microphone, .cursor,
                                     .liveAnnotation, .keystrokes, .cancel],
                   "没摄像头：就绪态焦点顺序跳过置灰的镜头（10 个控件）")
    tb.expect(!noCameraButtons.contains(.camera), "没摄像头：焦点列表不含镜头")
    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .ready, cameraEnabled: true),
                   RecordingControlKeyboard.activeButtons(for: .ready), "有摄像头：焦点顺序与默认一致（含镜头）")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .keystrokes, buttons: noCameraButtons, forward: true),
                   .cancel, "没摄像头：按键 → 取消（跳过镜头）")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .cancel, buttons: noCameraButtons, forward: false),
                   .keystrokes, "没摄像头：取消反向 → 按键（跳过镜头）")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .camera, buttons: noCameraButtons, forward: true),
                   .start, "焦点停在已置灰的镜头上时回退到第一个")
    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .countdown, cameraEnabled: false), [.cancel],
                   "倒计时态不受摄像头开关影响")
    tb.expectEqual(RecordingControlKeyboard.activeButtons(for: .recording, cameraEnabled: false), [.stop],
                   "录制态不受摄像头开关影响")

    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 48, shift: false), .next, "Tab = 下一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 48, shift: true), .previous, "Shift+Tab = 上一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 124, shift: false), .next, "右方向键 = 下一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 125, shift: false), .next, "下方向键 = 下一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 123, shift: false), .previous, "左方向键 = 上一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 126, shift: false), .previous, "上方向键 = 上一个")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 49, shift: false), .activate, "空格 = 触发")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 36, shift: false), .activate, "回车 = 触发")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 76, shift: false), .activate, "小键盘回车 = 触发")
    tb.expectEqual(RecordingControlKeyboard.command(keyCode: 53, shift: false), .cancel, "Esc = 取消")
    tb.expect(RecordingControlKeyboard.command(keyCode: 0, shift: false) == nil, "字母 A 不拦截（交回系统）")

    let readyButtons = RecordingControlKeyboard.activeButtons(for: .ready)
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: nil, buttons: readyButtons, forward: true), .start,
                   "无焦点时 Tab 落在开始录制")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: nil, buttons: readyButtons, forward: false), .cancel,
                   "无焦点时 Shift+Tab 落在最后一个取消")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .start, buttons: readyButtons, forward: true),
                   .frameRate, "开始录制 → 帧率")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .cursor, buttons: readyButtons, forward: true),
                   .liveAnnotation, "光标 → 实时标注")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .camera, buttons: readyButtons, forward: true),
                   .cancel, "摄像头画中画 → 取消")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .cancel, buttons: readyButtons, forward: true),
                   .start, "末尾 Tab 循环回开始录制")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .start, buttons: readyButtons, forward: false),
                   .cancel, "开头 Shift+Tab 循环回取消")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .countdown, buttons: readyButtons, forward: false),
                   .quality, "中间项反向到前一个")
    tb.expectEqual(RecordingControlKeyboard.nextFocus(current: .stop, buttons: [.cancel], forward: true), .cancel,
                   "当前焦点不在当前阶段列表时回退到第一个")
    tb.expect(RecordingControlKeyboard.nextFocus(current: .cancel, buttons: [], forward: true) == nil,
              "空列表没有焦点")

    // ============================================================
    // MARK: - 4) 键盘 / VoiceOver：录屏裁剪区间微调与几何
    // ============================================================

    let trimBase = RecordingTrim(start: 2, end: 6)     // 10 秒原片
    tb.expectEqual(trimBase.nudging(.start, by: 0.1, totalDuration: 10), RecordingTrim(start: 2.1, end: 6),
                   "起点 +0.1 秒")
    tb.expectEqual(trimBase.nudging(.end, by: -0.1, totalDuration: 10), RecordingTrim(start: 2, end: 5.9),
                   "终点 -0.1 秒")
    tb.expectEqual(RecordingTrim(start: 0, end: 6).nudging(.start, by: -0.1, totalDuration: 10),
                   RecordingTrim(start: 0, end: 6), "起点往左夹在 0")
    tb.expectEqual(RecordingTrim(start: 2, end: 10).nudging(.end, by: 0.1, totalDuration: 10),
                   RecordingTrim(start: 2, end: 10), "终点往右夹在片尾")
    tb.expectEqual(RecordingTrim(start: 5.7, end: 6).nudging(.start, by: 0.5, totalDuration: 10),
                   RecordingTrim(start: 5.5, end: 6), "起点不能越过终点（保留最短 0.5 秒）")
    tb.expectEqual(RecordingTrim(start: 2, end: 2.3).nudging(.end, by: -0.5, totalDuration: 10),
                   RecordingTrim(start: 2, end: 2.5), "终点不能越过起点（保留最短 0.5 秒）")
    tb.expectEqual(RecordingTrim(start: 2, end: 6).nudging(.start, by: 0, totalDuration: 10), trimBase,
                   "步长 0 不改区间")
    tb.expectEqual(RecordingTrim(start: 0, end: 0.4).nudging(.end, by: 0.1, totalDuration: 0.4),
                   RecordingTrim(start: 0, end: 0.4), "不可裁剪短片微调退回全程")
    tb.expectEqual(RecordingTrim.nudgeStep, 0.1, "普通微调步长 0.1 秒")
    tb.expectEqual(RecordingTrim.coarseNudgeStep, 1.0, "Shift 粗调步长 1 秒")

    let barBounds = CGRect(x: 10, y: 20, width: 100, height: 36)
    let startRect = RecordingTrimLayout.handleRect(handle: .start, trim: trimBase,
                                                   duration: 10, in: barBounds)
    let endRect = RecordingTrimLayout.handleRect(handle: .end, trim: trimBase,
                                                 duration: 10, in: barBounds)
    tb.expectClose(startRect.midX, 10 + 5.5 + 89 * 0.2, "起点把手中心按 20% 定位")
    tb.expectClose(endRect.midX, 10 + 5.5 + 89 * 0.6, "终点把手中心按 60% 定位")
    tb.expectClose(startRect.width, 11, "把手宽 11pt")
    tb.expectClose(startRect.height, 18, "把手高 18pt（轨道区）")
    tb.expectClose(RecordingTrimLayout.handleCenterX(fraction: 0, width: 100), 5.5, "0% 在左内沿")
    tb.expectClose(RecordingTrimLayout.handleCenterX(fraction: 1, width: 100), 94.5, "100% 在右内沿")
    tb.expectClose(RecordingTrimLayout.handleCenterX(fraction: 2, width: 100), 94.5, "越界 fraction 夹到 1")
    tb.expectClose(RecordingTrimLayout.handleCenterX(fraction: -1, width: 100), 5.5, "负 fraction 夹到 0")

    let trimItems = AccessibilityItems.recordingTrimItems(trim: trimBase, duration: 10, bounds: barBounds)
    tb.expectEqual(trimItems.count, 2, "裁剪条暴露起点 / 终点两个滑块")
    tb.expectEqual(trimItems.map(\.id), ["recording.trim.start", "recording.trim.end"], "裁剪条元素 id")
    tb.expectEqual(trimItems.map(\.role), [.slider, .slider], "裁剪条元素 role = slider")
    tb.expectEqual(trimItems[0].value, "00:02.0", "起点滑块 value = 起点时间")
    tb.expectEqual(trimItems[1].value, "00:06.0", "终点滑块 value = 终点时间")
    tb.expectEqual(trimItems[0].action, .recordingTrim(.start), "起点滑块动作")
    tb.expectEqual(trimItems[1].action, .recordingTrim(.end), "终点滑块动作")
    tb.expectEqual(trimItems[0].frame, startRect, "起点滑块 frame 与把手矩形一致")
    tb.expectEqual(trimItems[1].frame, endRect, "终点滑块 frame 与把手矩形一致")
    tb.expect(trimItems.allSatisfy(\.isEnabled), "可裁剪时两个滑块可用")
    let disabledTrimItems = AccessibilityItems.recordingTrimItems(trim: trimBase, duration: 10,
                                                                 bounds: barBounds, isEnabled: false)
    tb.expect(disabledTrimItems.allSatisfy { !$0.isEnabled }, "导出中 / 不可裁剪时滑块禁用")

    // 多段裁剪：每段各有起点 / 终点滑块（id 带段下标，动作带 (段, 端)）
    let multiTrim = RecordingTrim(segments: [
        RecordingTrimSegment(start: 1, end: 3),
        RecordingTrimSegment(start: 6, end: 8)
    ])
    let multiItems = AccessibilityItems.recordingTrimItems(trim: multiTrim, duration: 10, bounds: barBounds)
    tb.expectEqual(multiItems.count, 4, "多段裁剪条暴露 4 个滑块（每段起止各一）")
    tb.expectEqual(multiItems.map(\.id),
                   ["recording.trim.0.start", "recording.trim.0.end",
                    "recording.trim.1.start", "recording.trim.1.end"],
                   "多段滑块元素 id 带段下标")
    tb.expectEqual(multiItems[2].action,
                   .recordingTrim(RecordingTrimHandle(segment: 1, edge: .start)),
                   "第二段起点滑块动作带段下标")
    tb.expectEqual(multiItems[3].action,
                   .recordingTrim(RecordingTrimHandle(segment: 1, edge: .end)),
                   "第二段终点滑块动作带段下标")
    tb.expectEqual(multiItems[0].value, "00:01.0", "多段：第一段起点时间")
    tb.expectEqual(multiItems[3].value, "00:08.0", "多段：第二段终点时间")
    tb.expectEqual(multiItems[2].frame,
                   RecordingTrimLayout.handleRect(handle: RecordingTrimHandle(segment: 1, edge: .start),
                                                  trim: multiTrim, duration: 10, in: barBounds),
                   "多段滑块 frame 与把手矩形一致")
    tb.expectEqual(RecordingTrimLayout.handleRect(handle: RecordingTrimHandle(segment: 1, edge: .end),
                                                  trim: multiTrim, duration: 10, in: barBounds).midX,
                   barBounds.minX + 5.5 + 89 * 0.8,
                   "第二段终点把手中心按 80% 定位")

    // ============================================================
    // MARK: - 5) VoiceOver 标签（录屏 / 历史 / OCR）中英
    // ============================================================

    L10n.language = .simplifiedChinese
    tb.expectEqual(AccessibilityLabels.ocrProgress(), "正在识别文字 / 二维码…", "中文：OCR 进度浮窗标签")
    tb.expectEqual(AccessibilityLabels.ocrResultTitle(isFast: false, isBarcode: false), "识别结果",
                   "中文：OCR 结果标题")
    tb.expectEqual(AccessibilityLabels.ocrResultTitle(isFast: true, isBarcode: false), "识别结果（快速档）",
                   "中文：OCR 快速档标题")
    tb.expectEqual(AccessibilityLabels.ocrResultTitle(isFast: false, isBarcode: true), "识别结果（二维码 / 条码）",
                   "中文：OCR 二维码标题")
    tb.expectEqual(AccessibilityLabels.ocrResultText(), "识别结果文本", "中文：OCR 文本区标签")
    tb.expectContains(AccessibilityLabels.ocrResultTextHelp(), "Esc 关闭", "中文：OCR 文本区帮助提示 Esc")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggle(), "翻译", "中文：翻译开关标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggleHelp(isOn: false), "在旁边的浮窗里显示译文",
                   "中文：翻译开关关闭时的说明")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggleHelp(isOn: true), "关闭译文浮窗",
                   "中文：翻译开关按下时的说明")
    tb.expectEqual(AccessibilityLabels.ocrTranslationTitle(), "译文", "中文：译文浮窗标题")
    tb.expectEqual(AccessibilityLabels.ocrTranslationText(), "译文文本", "中文：译文文本区标签")
    tb.expectContains(AccessibilityLabels.ocrTranslationTextHelp(), "Esc 关闭", "中文：译文文本区帮助提示 Esc")
    tb.expectEqual(AccessibilityLabels.ocrTranslationDirection(), "翻译方向", "中文：译文方向下拉标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationRetry(), "重试", "中文：重试按钮标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationCopy(), "复制译文", "中文：复制译文按钮标签")
    tb.expectContains(AccessibilityLabels.ocrTranslationCopyHint(), "回车", "中文：复制译文悬停说明提到回车")

    tb.expectEqual(AccessibilityLabels.historyGrid(), "历史截图网格", "中文：历史网格标签")
    tb.expectContains(AccessibilityLabels.historyGridHelp(), "Home / End", "中文：历史网格帮助提到 Home / End")
    tb.expectEqual(AccessibilityLabels.historyEntry(time: "12:34:56", pixelWidth: 1200, pixelHeight: 800),
                   "12:34:56，1200×800 像素", "中文：历史条目标签含时间与像素尺寸")
    tb.expectContains(AccessibilityLabels.historyEntryHelp(), "Delete 删除", "中文：历史条目帮助")

    tb.expectEqual(AccessibilityLabels.recordingGroupHelp(), "Tab 或方向键切换控件，空格或回车触发，Esc 取消",
                   "中文：录制控制条帮助")
    tb.expectEqual(AccessibilityLabels.recordingStatusLabel(paused: false), "停止录制",
                   "中文：录制状态项标签")
    tb.expectEqual(AccessibilityLabels.recordingStatusLabel(paused: true), "录制已暂停",
                   "中文：暂停状态项标签")
    tb.expectEqual(AccessibilityLabels.recordingStatusValue(elapsed: "00:12", paused: false), "已录制 00:12",
                   "中文：录制状态项计时值")
    tb.expectEqual(AccessibilityLabels.recordingStatusValue(elapsed: "00:12", paused: true), "已暂停，已录制 00:12",
                   "中文：暂停状态项计时值")
    tb.expectContains(AccessibilityLabels.recordingStatusHelp(), "右键", "中文：录制状态项帮助")
    tb.expectEqual(AccessibilityLabels.recordingTrimStart(), "裁剪起点", "中文：裁剪起点标签")
    tb.expectEqual(AccessibilityLabels.recordingTrimEnd(), "裁剪终点", "中文：裁剪终点标签")
    tb.expectEqual(AccessibilityLabels.recordingTrimSegmentStart(0), "第 1 段起点", "中文：多段起点标签")
    tb.expectEqual(AccessibilityLabels.recordingTrimSegmentEnd(1), "第 2 段终点", "中文：多段终点标签")
    tb.expectContains(AccessibilityLabels.recordingTrimHelp(), "Shift", "中文：裁剪条帮助提到 Shift")
    tb.expectEqual(AccessibilityLabels.recordingOutputToast(title: "录屏已保存", detail: "a.mp4"),
                   "录屏已保存，a.mp4", "中文：录屏输出提示标签")
    tb.expectContains(AccessibilityLabels.recordingOutputToastHelp(opensFile: true), "访达",
                      "中文：录屏输出提示帮助（有文件）")
    tb.expectContains(AccessibilityLabels.recordingOutputToastHelp(opensFile: false), "关闭",
                      "中文：录屏输出提示帮助（无文件）")

    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.ocrProgress(), "Recognizing text / QR codes…", "英文：OCR 进度浮窗标签")
    tb.expectEqual(AccessibilityLabels.ocrResultTitle(isFast: true, isBarcode: false), "Recognized Text (Fast)",
                   "英文：OCR 快速档标题")
    tb.expectEqual(AccessibilityLabels.ocrResultTitle(isFast: false, isBarcode: true), "Recognized Barcode",
                   "英文：OCR 二维码标题")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggle(), "Translate", "英文：翻译开关标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggleHelp(isOn: false),
                   "Show the translation in a floating panel", "英文：翻译开关关闭时的说明")
    tb.expectEqual(AccessibilityLabels.ocrTranslationToggleHelp(isOn: true),
                   "Close the translation panel", "英文：翻译开关按下时的说明")
    tb.expectEqual(AccessibilityLabels.ocrTranslationTitle(), "Translation", "英文：译文浮窗标题")
    tb.expectEqual(AccessibilityLabels.ocrTranslationText(), "Translated text", "英文：译文文本区标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationDirection(), "Translation direction", "英文：译文方向下拉标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationRetry(), "Retry", "英文：重试按钮标签")
    tb.expectEqual(AccessibilityLabels.ocrTranslationCopy(), "Copy translation", "英文：复制译文按钮标签")
    tb.expectEqual(AccessibilityLabels.historyGrid(), "Screenshot history grid", "英文：历史网格标签")
    tb.expectEqual(AccessibilityLabels.historyEntry(time: "12:34:56", pixelWidth: 1200, pixelHeight: 800),
                   "12:34:56, 1200×800 pixels", "英文：历史条目标签")
    tb.expectEqual(AccessibilityLabels.recordingStatusLabel(paused: true), "Recording paused",
                   "英文：暂停状态项标签")
    tb.expectEqual(AccessibilityLabels.recordingStatusValue(elapsed: "00:12", paused: false), "Elapsed 00:12",
                   "英文：录制状态项计时值")
    tb.expectEqual(AccessibilityLabels.recordingTrimGroup(), "Trim range", "英文：裁剪条组标签")
    tb.expectEqual(AccessibilityLabels.recordingTrimStart(), "Trim start", "英文：裁剪起点")
    tb.expectEqual(AccessibilityLabels.recordingTrimEnd(), "Trim end", "英文：裁剪终点")
    tb.expectEqual(AccessibilityLabels.recordingTrimSegmentStart(0), "Segment 1 start", "英文：多段起点标签")
    tb.expectEqual(AccessibilityLabels.recordingTrimSegmentEnd(1), "Segment 2 end", "英文：多段终点标签")
    tb.expectEqual(AccessibilityLabels.recordingOutputToast(title: "Recording saved", detail: "a.mp4"),
                   "Recording saved, a.mp4", "英文：录屏输出提示标签")
    let trimItemsEN = AccessibilityItems.recordingTrimItems(trim: trimBase, duration: 10, bounds: barBounds)
    tb.expectEqual(trimItemsEN[0].label, "Trim start", "英文：裁剪条起点滑块标签")
    tb.expectEqual(trimItemsEN[1].label, "Trim end", "英文：裁剪条终点滑块标签")
    let multiItemsEN = AccessibilityItems.recordingTrimItems(trim: multiTrim, duration: 10, bounds: barBounds)
    tb.expectEqual(multiItemsEN[2].label, "Segment 2 start", "英文：多段第二段起点滑块标签")

    // 英文标签无中文残留（浮窗 VoiceOver 文案同样兜底）
    let englishLabels = [
        AccessibilityLabels.ocrProgress(),
        AccessibilityLabels.ocrResultTitle(isFast: false, isBarcode: false),
        AccessibilityLabels.ocrResultText(),
        AccessibilityLabels.ocrResultTextHelp(),
        AccessibilityLabels.ocrTranslationToggle(),
        AccessibilityLabels.ocrTranslationToggleHelp(isOn: false),
        AccessibilityLabels.ocrTranslationToggleHelp(isOn: true),
        AccessibilityLabels.ocrTranslationTitle(),
        AccessibilityLabels.ocrTranslationText(),
        AccessibilityLabels.ocrTranslationTextHelp(),
        AccessibilityLabels.ocrTranslationDirection(),
        AccessibilityLabels.ocrTranslationRetry(),
        AccessibilityLabels.ocrTranslationCopy(),
        AccessibilityLabels.ocrTranslationCopyHint(),
        AccessibilityLabels.historyGrid(),
        AccessibilityLabels.historyGridHelp(),
        AccessibilityLabels.historyEntryHelp(),
        AccessibilityLabels.recordingGroupHelp(),
        AccessibilityLabels.recordingStatusLabel(paused: false),
        AccessibilityLabels.recordingStatusLabel(paused: true),
        AccessibilityLabels.recordingStatusValue(elapsed: "00:12", paused: false),
        AccessibilityLabels.recordingStatusHelp(),
        AccessibilityLabels.recordingTrimGroup(),
        AccessibilityLabels.recordingTrimStart(),
        AccessibilityLabels.recordingTrimEnd(),
        AccessibilityLabels.recordingTrimSegmentStart(0),
        AccessibilityLabels.recordingTrimSegmentEnd(0),
        AccessibilityLabels.recordingTrimHelp(),
        AccessibilityLabels.recordingPreviewBusy(),
        AccessibilityLabels.recordingOutputToastHelp(opensFile: true),
        AccessibilityLabels.recordingOutputToastHelp(opensFile: false),
        AccessibilityLabels.recordingPreviewImage(),
        AccessibilityLabels.recordingPreviewImageHelp(),
    ]
    for label in englishLabels {
        let leaked = label.unicodeScalars.contains {
            (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
        }
        tb.expect(!leaked, "英文：浮窗无障碍文案无中文残留（\(label)）")
    }

    if tb.failures == 0 {
        print("✅ AccessibilityAudit \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AccessibilityAudit \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
