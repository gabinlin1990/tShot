import AppKit
import Foundation

private let tb = TestBed("TranslationTests.swift")

/// 跑翻译能力层纯逻辑单测（语种归一 / 默认方向 / 可用方向筛选 / 按行批量回填 / 语种识别 / 失败文案），返回失败断言数
func runTranslationTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 语种标识归一（BCP-47 / NLLanguage → 支持列表）
    // ============================================================

    tb.expectEqual(TranslationLanguage(identifier: "zh-Hans"), .simplifiedChinese, "zh-Hans → 简体中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh-Hans-CN"), .simplifiedChinese, "zh-Hans-CN → 简体中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh"), .simplifiedChinese, "裸 zh → 简体中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh-Hant"), .traditionalChinese, "zh-Hant → 繁體中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh-Hant-TW"), .traditionalChinese, "zh-Hant-TW → 繁體中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh-TW"), .traditionalChinese, "zh-TW → 繁體中文")
    tb.expectEqual(TranslationLanguage(identifier: "zh-HK"), .traditionalChinese, "zh-HK → 繁體中文")
    tb.expectEqual(TranslationLanguage(identifier: "en"), .english, "en → English")
    tb.expectEqual(TranslationLanguage(identifier: "en-US"), .english, "en-US → English")
    tb.expectEqual(TranslationLanguage(identifier: "EN-us"), .english, "大小写不敏感")
    tb.expectEqual(TranslationLanguage(identifier: "ja-JP"), .japanese, "ja-JP → 日本語")
    tb.expectEqual(TranslationLanguage(identifier: "ko"), .korean, "ko → 한국어")
    tb.expectEqual(TranslationLanguage(identifier: "fr-FR"), nil, "不支持的语种 → nil")
    tb.expectEqual(TranslationLanguage(identifier: ""), nil, "空串 → nil")

    tb.expectEqual(TranslationLanguage.simplifiedChinese.displayName, "简体中文", "简体中文自称")
    tb.expectEqual(TranslationLanguage.traditionalChinese.displayName, "繁體中文", "繁體中文自称")
    tb.expectEqual(TranslationLanguage.english.displayName, "English", "English 自称")
    tb.expectEqual(TranslationLanguage.japanese.displayName, "日本語", "日本語自称")
    tb.expectEqual(TranslationLanguage.korean.displayName, "한국어", "한국어自称")

    // ============================================================
    // MARK: - 方向与预设
    // ============================================================

    let presets = TranslationDirectionPolicy.presetDirections
    tb.expectEqual(presets.count, 10, "预设 10 个方向")
    tb.expectEqual(Set(presets).count, presets.count, "预设方向无重复")
    tb.expect(presets.allSatisfy { $0.source != $0.target }, "预设方向没有同语种互译")
    tb.expect(presets.contains(TranslationDirection(source: nil, target: .simplifiedChinese)), "含「自动 → 简体中文」")
    tb.expect(presets.contains(TranslationDirection(source: nil, target: .english)), "含「自动 → English」")
    tb.expect(presets.contains(TranslationDirection(source: .simplifiedChinese, target: .english)), "含中译英")
    tb.expect(presets.contains(TranslationDirection(source: .english, target: .simplifiedChinese)), "含英译中")

    tb.expectEqual(TranslationDirection(source: .simplifiedChinese, target: .english).displayLabel,
                   "简体中文 → English", "显式方向显示文案")
    tb.expectEqual(TranslationDirection(source: .japanese, target: .simplifiedChinese).displayLabel,
                   "日本語 → 简体中文", "日译中显示文案")
    let autoLabel = TranslationDirection(source: nil, target: .english).displayLabel
    tb.expect(autoLabel.hasSuffix("→ English"), "自动方向显示文案以目标语种结尾")
    tb.expectEqual(autoLabel.components(separatedBy: " → ").count, 2, "自动方向文案有且仅有一个箭头")

    // ============================================================
    // MARK: - 默认方向（按识别语种 + 界面语言）
    // ============================================================

    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .simplifiedChinese, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: .simplifiedChinese, target: .english), "中文文本 → 译成英文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .traditionalChinese, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: .traditionalChinese, target: .english), "繁体中文文本 → 译成英文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .english, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: .english, target: .simplifiedChinese), "英文文本 → 译成简体中文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .english, uiLanguage: .english),
                   TranslationDirection(source: .english, target: .simplifiedChinese), "英文文本（英文界面）→ 译成简体中文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .japanese, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: .japanese, target: .simplifiedChinese), "日文文本 → 译成简体中文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: .korean, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: .korean, target: .simplifiedChinese), "韩文文本 → 译成简体中文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: nil, uiLanguage: .simplifiedChinese),
                   TranslationDirection(source: nil, target: .simplifiedChinese), "语种不明 + 中文界面 → 自动译成简体中文")
    tb.expectEqual(TranslationDirectionPolicy.defaultDirection(detectedSource: nil, uiLanguage: .english),
                   TranslationDirection(source: nil, target: .english), "语种不明 + 英文界面 → 自动译成 English")

    // ============================================================
    // MARK: - 可用状态与方向筛选
    // ============================================================

    tb.expect(TranslationAvailability.installed.isAvailable && !TranslationAvailability.installed.needsDownload,
              "installed：可用且无需下载")
    tb.expect(TranslationAvailability.supported.isAvailable && TranslationAvailability.supported.needsDownload,
              "supported：可用但需下载语言包")
    tb.expect(!TranslationAvailability.unsupported.isAvailable && !TranslationAvailability.unsupported.needsDownload,
              "unsupported：不可用")

    let allInstalled = Dictionary(uniqueKeysWithValues: presets.map { ($0, TranslationAvailability.installed) })
    let full = TranslationDirectionPolicy.selection(statuses: allInstalled,
                                                    detectedSource: .simplifiedChinese,
                                                    uiLanguage: .simplifiedChinese)
    tb.expectEqual(full?.directions, presets, "全部可用 → 保留全部方向与原顺序")
    tb.expectEqual(full?.selected, TranslationDirection(source: .simplifiedChinese, target: .english),
                   "全部可用 → 默认选中文文本对应的中译英")

    let autoToChinese = TranslationDirection(source: nil, target: .simplifiedChinese)
    let chineseToKorean = TranslationDirection(source: .simplifiedChinese, target: .korean)
    let englishToChinese = TranslationDirection(source: .english, target: .simplifiedChinese)
    var partial: [TranslationDirection: TranslationAvailability] = [
        autoToChinese: .supported,
        chineseToKorean: .installed,
        englishToChinese: .supported,
    ]
    let englishSelection = TranslationDirectionPolicy.selection(statuses: partial,
                                                                detectedSource: .english,
                                                                uiLanguage: .simplifiedChinese)
    tb.expectEqual(englishSelection?.directions, [autoToChinese, englishToChinese, chineseToKorean],
                   "只保留可用方向，按预设顺序（unsupported / 缺失的都滤掉）")
    tb.expectEqual(englishSelection?.selected, englishToChinese, "默认方向可用 → 选中默认方向")

    partial.removeValue(forKey: englishToChinese)
    let fallbackSelection = TranslationDirectionPolicy.selection(statuses: partial,
                                                                detectedSource: .english,
                                                                uiLanguage: .simplifiedChinese)
    tb.expectEqual(fallbackSelection?.directions, [autoToChinese, chineseToKorean], "过滤后只剩两个方向")
    tb.expectEqual(fallbackSelection?.selected, autoToChinese, "默认方向不可用 → 选第一个可用方向")

    let allUnsupported = Dictionary(uniqueKeysWithValues: presets.map { ($0, TranslationAvailability.unsupported) })
    tb.expect(TranslationDirectionPolicy.selection(statuses: allUnsupported,
                                                   detectedSource: .simplifiedChinese,
                                                   uiLanguage: .simplifiedChinese) == nil,
              "全部不支持 → nil（浮窗不显示翻译按钮）")
    tb.expect(TranslationDirectionPolicy.selection(statuses: [:],
                                                   detectedSource: nil,
                                                   uiLanguage: .english) == nil,
              "没有任何状态 → nil")

    // ============================================================
    // MARK: - 按行批量翻译的拆分与回填
    // ============================================================

    let plan = TranslationBatchPlanner.plan(for: "Hello\n\n  \nWorld\n你好")
    tb.expectEqual(plan.originalLines, ["Hello", "", "  ", "World", "你好"], "原文按行拆开并保留空行 / 空白行")
    tb.expectEqual(plan.lineRequestIDs, ["line-0", nil, nil, "line-3", "line-4"], "空行 / 纯空白行不送翻译")
    tb.expectEqual(plan.requests, [
        TranslationBatchPlanner.RequestLine(id: "line-0", text: "Hello"),
        TranslationBatchPlanner.RequestLine(id: "line-3", text: "World"),
        TranslationBatchPlanner.RequestLine(id: "line-4", text: "你好"),
    ], "非空行依次生成请求（id 带原行号）")

    let assembled = TranslationBatchPlanner.assemble(
        plan: plan,
        translations: ["line-0": "你好", "line-3": "世界", "line-4": "Hello"]
    )
    tb.expectEqual(assembled, "你好\n\n  \n世界\nHello", "按原行序回填译文并保留空行")

    let partialFallback = TranslationBatchPlanner.assemble(
        plan: plan,
        translations: ["line-0": "你好", "line-3": "", "line-4": "Hello"]
    )
    tb.expectEqual(partialFallback, "你好\n\n  \nWorld\nHello", "空译文行回退原文")
    let missingFallback = TranslationBatchPlanner.assemble(
        plan: plan,
        translations: ["line-0": "你好"]
    )
    tb.expectEqual(missingFallback, "你好\n\n  \nWorld\n你好", "缺失译文的行回退原文")

    let singlePlan = TranslationBatchPlanner.plan(for: "hello")
    tb.expectEqual(singlePlan.requests, [TranslationBatchPlanner.RequestLine(id: "line-0", text: "hello")],
                   "单行也生成一个请求")
    tb.expectEqual(TranslationBatchPlanner.assemble(plan: singlePlan, translations: [:]), "hello",
                   "单行无译文 → 原文")
    tb.expectEqual(TranslationBatchPlanner.assemble(plan: singlePlan, translations: ["line-0": "你好"]), "你好",
                   "单行有译文 → 译文")

    let emptyPlan = TranslationBatchPlanner.plan(for: "")
    tb.expect(emptyPlan.requests.isEmpty, "空文本不生成请求")
    tb.expectEqual(emptyPlan.originalLines, [""], "空文本仍是一行")
    tb.expectEqual(TranslationBatchPlanner.assemble(plan: emptyPlan, translations: ["line-0": "x"]), "",
                   "空文本回填后仍为空")

    // ============================================================
    // MARK: - 语种识别（NaturalLanguage 本机）
    // ============================================================

    tb.expectEqual(TranslationLanguageDetector.detect(""), nil, "空文本不识别语种")
    tb.expectEqual(TranslationLanguageDetector.detect("   \n  "), nil, "纯空白不识别语种")
    tb.expectEqual(TranslationLanguageDetector.detect("Hello everyone, this is a simple English sentence for language detection."),
                   .english, "英文句子 → English")
    tb.expectEqual(TranslationLanguageDetector.detect("今天天气很好，我们一起去公园散步吧。"),
                   .simplifiedChinese, "中文句子 → 简体中文")
    tb.expectEqual(TranslationLanguageDetector.detect("これは日本語の文章です。ひらがなとカタカナがあります。"),
                   .japanese, "日文句子 → 日本語")
    tb.expectEqual(TranslationLanguageDetector.detect("안녕하세요, 오늘 날씨가 정말 좋네요."),
                   .korean, "韩文句子 → 한국어")

    // ============================================================
    // MARK: - 失败文案
    // ============================================================

    tb.expectEqual(TranslationFailure.unsupportedSystem.errorDescription,
                   TranslationFailure.unsupportedSystem.message, "错误描述即提示文案")
    tb.expect(TranslationFailure.failed("boom").message.contains("boom"), "失败文案带底层原因")
    tb.expect(!TranslationFailure.unsupportedDirection.message.isEmpty, "方向不支持文案非空")
    tb.expect(!TranslationFailure.languagePackNotInstalled.message.isEmpty, "语言包未安装文案非空")
    tb.expect(!TranslationFailure.cancelled.message.isEmpty, "取消文案非空")

    // ============================================================
    // MARK: - 翻译宿主视图（每个浮窗一份，不能共用同一个实例）
    // ============================================================

    // SystemTextTranslator.makeHostView() 就走这个工厂：AppKit 的 addSubview 会把视图从旧父视图摘走，
    // 主面板与译文浮窗共用一个宿主时，浮窗一开主面板那份就没了 —— 这里锁住「每次都是新实例」。
    let hostA = TranslationHostViews.make()
    let hostB = TranslationHostViews.make()
    tb.expect(hostA !== hostB, "两次 makeHostView 必须返回不同实例（不许共享同一个宿主视图）")
    tb.expect(hostA is TranslationHostContainerView && hostB is TranslationHostContainerView,
              "宿主是 TranslationHostContainerView")
    tb.expect(hostA.hitTest(NSPoint(x: 1, y: 1)) == nil, "宿主不拦截鼠标事件（hitTest 返回 nil）")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 翻译方向 / 按行批量回填 / 语种识别 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 翻译方向 / 按行批量回填 / 语种识别 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
