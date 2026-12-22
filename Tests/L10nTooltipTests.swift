import Foundation
import CoreGraphics

// 本地化（L10n）+ 工具栏悬停说明（SelectionToolbarTooltip）单测
private var l10nFailures = 0
private var l10nChecks = 0

private func lExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    l10nChecks += 1
    if !condition {
        l10nFailures += 1
        print("  ✗ L10nTooltipTests.swift:\(line)  \(message)")
    }
}

private func lExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    lExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func lExpectContains(_ haystack: String, _ needle: String, _ message: String, line: Int = #line) {
    lExpect(haystack.contains(needle), "\(message) 「\(haystack)」应包含「\(needle)」", line: line)
}

func runL10nTooltipTests() -> Int {
    l10nFailures = 0
    l10nChecks = 0

    // MARK: 1) 语言解析：system 跟首选语言；显式中文/英文覆盖系统

    lExpectEqual(L10n.resolve(language: .system, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans", "跟随系统：简体中文 → zh-Hans")
    lExpectEqual(L10n.resolve(language: .system, preferredLanguages: ["zh-Hant-TW"]), "zh-Hans", "跟随系统：繁体中文也算中文 → zh-Hans")
    lExpectEqual(L10n.resolve(language: .system, preferredLanguages: ["en-US"]), "en", "跟随系统：英文 → en")
    lExpectEqual(L10n.resolve(language: .system, preferredLanguages: []), "en", "没有首选语言 → 回退 en")
    lExpectEqual(L10n.resolve(language: .simplifiedChinese, preferredLanguages: ["en-US"]), "zh-Hans", "显式简体中文（系统英文也中文）")
    lExpectEqual(L10n.resolve(language: .english, preferredLanguages: ["zh-Hans-CN"]), "en", "显式 English（系统中文也英文）")

    // MARK: 2) 取文案

    lExpectEqual(L10n.t(language: .english, preferredLanguages: [], "中文", "English"), "English", "英文取英文文案")
    lExpectEqual(L10n.t(language: .simplifiedChinese, preferredLanguages: [], "中文", "English"), "中文", "中文取中文文案")
    lExpectEqual(L10n.t(language: .system, preferredLanguages: ["zh-Hans-CN"], "中文", "English"), "中文", "跟随中文系统 → 中文")
    lExpectEqual(L10n.t(language: .system, preferredLanguages: ["en-US"], "中文", "English"), "English", "跟随英文系统 → 英文")

    // MARK: 3) 工具栏悬停说明（临时切换语言，结束恢复）

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    L10n.language = .english
    lExpectEqual(L10n.effectiveLanguage, "en", "切到 English 后生效语言 = en")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .tool(.rectangle)),
                 "Rectangle (1)\nDrag to draw a rectangle", "英文：方框 → 标题 + 键位 + 工具说明")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .tool(.text)),
                 "Text (7)\nClick to type text", "英文：文本 → Text (7) + 说明")
    lExpectEqual(SelectionToolbarTooltip.label(for: .tool(.rectangle)), "Rectangle (1)",
                 "英文：无障碍简洁标签不带说明")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .color(0)), "Color: Red", "英文：红色 → Color: Red")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .color(99)), "Color: Red", "英文：色点下标越界回退红")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .confirm),
                 "Confirm & Copy to Clipboard (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（复制）")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .save),
                 "Confirm & Save to File… (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（保存）")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .pin),
                 "Confirm & Pin to Screen (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（贴图）")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .save),
                 "Save to File (U)\nSave the selection as a PNG file", "英文：保存单键 U + 说明")
    lExpectContains(SelectionToolbarTooltip.tip(for: .ocr), "Recognize", "英文：OCR 按钮说明")
    lExpectContains(SelectionToolbarTooltip.tip(for: .ocr), "(O)", "英文：OCR 按钮说明带键位 O")
    lExpectContains(SelectionToolbarTooltip.tip(for: .longCapture), "Scrolling capture", "英文：长截图说明")
    lExpectEqual(SelectionToolbarTooltip.sliderTip(kind: .text, value: 24), "Font size: 24 (drag)", "英文：文本滑块说明带字号")
    lExpectEqual(SelectionToolbarTooltip.sliderTip(kind: .mosaic, value: 12), "Mosaic block size: 12 (drag)", "英文：马赛克滑块说明带格子大小")
    lExpectEqual(SelectionToolbarTooltip.sliderTip(kind: .rectangle, value: 4), "Line width: 4 (drag)", "英文：线宽滑块说明")

    L10n.language = .simplifiedChinese
    lExpectEqual(L10n.effectiveLanguage, "zh-Hans", "切到简体中文后生效语言 = zh-Hans")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .tool(.rectangle)),
                 "方框 (1)\n拖拽绘制矩形标注", "中文：方框标题 + 键位 + 说明")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .color(2)), "颜色：绿", "中文：绿色 → 颜色：绿")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .save),
                 "保存为文件 (U)\n把选区保存为 PNG 文件", "中文：保存单键 U + 说明")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .confirm),
                 "确认并复制到剪贴板 (↩)\n按「截图 → 确认动作」设置执行当前动作",
                 "中文：确认说明跟随确认动作（复制）")
    lExpectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .save),
                 "确认并保存到文件… (↩)\n按「截图 → 确认动作」设置执行当前动作",
                 "中文：确认说明跟随确认动作（保存）")
    lExpectEqual(SelectionToolbarTooltip.sliderTip(kind: .rectangle, value: 4), "线宽：4（拖动调整）", "中文：线宽滑块说明")
    lExpectEqual(SelectionToolbarTooltip.sliderTip(kind: .text, value: 24), "字号：24（拖动调整）", "中文：字号滑块说明")

    // MARK: 3.5) 错误文案 / 长截图状态也随语言

    L10n.language = .english
    lExpectEqual(OCRError.invalidImage.errorDescription, "No image to recognize.", "英文：OCR 无图错误")
    lExpectEqual(RecordingError.emptyRecording.errorDescription, "No frames were recorded", "英文：录屏空结果错误")
    lExpectEqual(ScreenshotOutput.OutputError.encodeFailed.errorDescription, "Could not encode the screenshot to PNG.", "英文：PNG 编码失败")
    L10n.language = .simplifiedChinese
    lExpectEqual(OCRError.invalidImage.errorDescription, "没有可识别的图像。", "中文：OCR 无图错误")
    lExpectEqual(RecordingError.emptyRecording.errorDescription, "没有录到任何画面", "中文：录屏空结果错误")
    lExpectEqual(ScreenshotOutput.OutputError.encodeFailed.errorDescription, "无法把截图编码成 PNG。", "中文：PNG 编码失败")

    // MARK: 3.6) 停止录屏确认框（默认安全项「继续录制」在前，停止按钮下标 1）

    L10n.language = .english
    lExpectEqual(RecordingStopConfirmation.title, "Stop recording?", "英文：确认框标题")
    lExpectContains(RecordingStopConfirmation.message, "MP4", "英文：确认框说明提到 mp4")
    lExpectEqual(RecordingStopConfirmation.keepTitle, "Keep Recording", "英文：继续录制")
    lExpectEqual(RecordingStopConfirmation.stopTitle, "Stop & Save", "英文：停止并保存")
    lExpectEqual(RecordingStopConfirmation.stopButtonIndex, 1, "停止按钮是第二个（下标 1，默认 0 是继续）")
    L10n.language = .simplifiedChinese
    lExpectEqual(RecordingStopConfirmation.title, "结束录制？", "中文：确认框标题")
    lExpectContains(RecordingStopConfirmation.message, "保存面板", "中文：确认框说明提到保存面板")
    lExpectEqual(RecordingStopConfirmation.keepTitle, "继续录制", "中文：继续录制")
    lExpectEqual(RecordingStopConfirmation.stopTitle, "停止并保存", "中文：停止并保存")

    // MARK: 4) 语言选项名（用各自语言自述）

    lExpectEqual(AppLanguage.simplifiedChinese.displayName, "简体中文", "中文选项名固定")
    lExpectEqual(AppLanguage.english.displayName, "English", "英文选项名固定")
    lExpectEqual(AppLanguage.system.displayName, "跟随系统", "中文界面下：跟随系统")
    L10n.language = .english
    lExpectEqual(AppLanguage.system.displayName, "Follow System", "英文界面下：Follow System")

    if l10nFailures == 0 {
        print("✅ L10n & Tooltip \(l10nChecks) 项断言全部通过")
    } else {
        print("❌ L10n & Tooltip \(l10nFailures)/\(l10nChecks) 项断言失败")
    }
    return l10nFailures
}
