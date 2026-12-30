import CoreGraphics
import Foundation

private let tb = TestBed("OCRTextFormattingTests.swift")

private func boxLine(_ text: String, x: CGFloat = 0.05, y: CGFloat, width: CGFloat,
                     height: CGFloat = 0.04) -> OCRTextBoxLine {
    OCRTextBoxLine(text: text, frame: CGRect(x: x, y: y, width: width, height: height))
}

// OCR 文本后处理单测：
// 1) 智能合段（带行几何：行宽 / 竖直空隙 / 句末 / 列表 / 缩进；段落之间保留换行）
// 2) 标点快捷替换：英文标点（全角 → 半角 + 空格）/ 中文标点（反向）/ 不转换
// 3) 两步串联：先合段，再按当前标点模式转换（基于原始文本重算，可来回切换不叠加破坏）

func runOCRTextFormattingTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // 0) 标点模式默认值
    // ============================================================

    tb.expectEqual(OCRPunctuationMode.none.rawValue, "none", "标点模式 none")
    tb.expectEqual(OCRPunctuationMode.english.rawValue, "english", "标点模式 english")
    tb.expectEqual(OCRPunctuationMode.chinese.rawValue, "chinese", "标点模式 chinese")
    tb.expectEqual(OCRTextFormatter.applyPunctuation("你好，世界。", mode: .none), "你好，世界。",
                   "none：原样返回")
    tb.expectEqual(OCRTextFormatter.applyPunctuation("", mode: .english), "", "空文本原样返回")
    tb.expectEqual(OCRTextFormatter.applyPunctuation("Hello，world。", mode: .english), "Hello, world.",
                   "english 模式走英文标点转换")

    // ============================================================
    // 1) 智能合段（带行几何）
    // ============================================================

    // 1.1 英文段落：上一行接近整体行宽、行尾不是句末、行间无大空隙 → 词间补一个空格
    let enLines = [
        boxLine("The quick brown fox jumps over the lazy", y: 0.90, width: 0.80),
        boxLine("dog and keeps running down the road.", y: 0.85, width: 0.76)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: enLines),
                   "The quick brown fox jumps over the lazy dog and keeps running down the road.",
                   "英文折断行：合并并补一个空格")

    // 1.2 中文段落：直接接，不补空格
    let zhLines = [
        boxLine("这是一段会被排版工具自动折断的中文长文本内容", y: 0.90, width: 0.85),
        boxLine("下一行继续把这句话写完。", y: 0.85, width: 0.55)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: zhLines),
                   "这是一段会被排版工具自动折断的中文长文本内容下一行继续把这句话写完。",
                   "中文折断行：直接接、不补空格")

    // 1.3 明显行距（段落空隙）：竖直空隙 > 行高 × 0.6 → 断段（保留换行）
    let gapLines = [
        boxLine("First paragraph line that is almost full width here", y: 0.90, width: 0.82, height: 0.04),
        boxLine("Second paragraph starts after a big vertical gap here", y: 0.80, width: 0.82, height: 0.04)
    ]
    // gap = 0.90 - (0.80 + 0.04) = 0.06；行高 0.04 → 比值 1.5 > 0.6
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: gapLines),
                   "First paragraph line that is almost full width here\nSecond paragraph starts after a big vertical gap here",
                   "明显行距 → 段落断开、保留换行")
    let tightLines = [
        boxLine("First paragraph line that is almost full width here", y: 0.90, width: 0.82, height: 0.04),
        boxLine("Second line continues the same paragraph tightly", y: 0.855, width: 0.82, height: 0.04)
    ]
    // gap = 0.90 - (0.855 + 0.04) = 0.005 → 比值 0.125 < 0.6 → 同段
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: tightLines),
                   "First paragraph line that is almost full width here Second line continues the same paragraph tightly",
                   "行距紧凑 → 同段合并")
    tb.expectClose(OCRTextFormatter.paragraphGapRatio, 0.6, "段落空隙阈值 0.6 倍行高")
    tb.expectClose(OCRTextFormatter.mergeWidthRatio, 0.72, "行宽阈值 0.72")

    // 1.4 句末标点：断段
    let sentenceLines = [
        boxLine("This is the end of the sentence.", y: 0.90, width: 0.80),
        boxLine("This is another sentence that is quite long.", y: 0.85, width: 0.80)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: sentenceLines),
                   "This is the end of the sentence.\nThis is another sentence that is quite long.",
                   "英文句末标点 → 断段")
    let zhSentenceLines = [
        boxLine("这是第一段结尾。", y: 0.90, width: 0.80),
        boxLine("这是第二段的开头，内容很长很长很长。", y: 0.85, width: 0.80)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: zhSentenceLines),
                   "这是第一段结尾。\n这是第二段的开头，内容很长很长很长。",
                   "中文句末标点 → 断段")

    // 1.5 列表 / 序号 / 缩进更深：断段
    for sample in ["• 圆点项目", "1. 数字序号", "(1) 括号序号", "① 圈号", "一、中文序号"] {
        let lines = [
            boxLine("This is a long previous line that fills most of the width", y: 0.90, width: 0.82),
            boxLine(sample, y: 0.85, width: 0.82)
        ]
        tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: lines),
                       "This is a long previous line that fills most of the width\n\(sample)",
                       "列表 / 序号开头 → 断段：\(sample)")
        tb.expectEqual(OCRTextFormatter.isListMarker(sample), true, "识别列表标记：\(sample)")
    }
    tb.expectEqual(OCRTextFormatter.isListMarker("3.14 是圆周率"), false, "3.14 不是序号")
    tb.expectEqual(OCRTextFormatter.isListMarker("普通的一行文字"), false, "普通文字不是列表")
    tb.expectEqual(OCRTextFormatter.isListMarker("2026 年"), false, "年份不是列表")
    tb.expectEqual(OCRTextFormatter.isNewParagraphStart("more", indent: 4, previousIndent: 0), true,
                   "缩进 4 > 0 → 新段")
    tb.expectEqual(OCRTextFormatter.isNewParagraphStart("more", indent: 0, previousIndent: 0), false,
                   "缩进相同 → 不是新段")
    let indentLines = [
        boxLine("This is the first line of the block and fills width", y: 0.90, width: 0.82),
        boxLine("    indented second line that is also very wide and long", y: 0.85, width: 0.82)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: indentLines),
                   "This is the first line of the block and fills width\n    indented second line that is also very wide and long",
                   "下一行缩进更深 → 断段")

    // 1.6 行宽条件：上一行明显短（标题）→ 断段
    let headingLines = [
        boxLine("Title", y: 0.90, width: 0.20),
        boxLine("This body line is much longer than the title and wraps fully", y: 0.85, width: 0.85)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: headingLines),
                   "Title\nThis body line is much longer than the title and wraps fully",
                   "短标题 / 短上一行不并进正文")
    let tinyLines = [
        boxLine("Hello", y: 0.90, width: 0.02),
        boxLine("World", y: 0.85, width: 0.02)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: tinyLines), "Hello\nWorld",
                   "整体过短不按行宽合并")

    // 1.7 多行段落 + 两段共存
    let threeLines = [
        boxLine("The first line of this paragraph is quite long and reaches the width", y: 0.94, width: 0.86),
        boxLine("the second line continues the same sentence with more words to fill", y: 0.90, width: 0.86),
        boxLine("and the third line finishes it off.", y: 0.86, width: 0.45)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: threeLines),
                   "The first line of this paragraph is quite long and reaches the width the second line continues the same sentence with more words to fill and the third line finishes it off.",
                   "三行段落合成一段")
    let twoParagraphs = [
        boxLine("First paragraph line one that is nearly full width here", y: 0.94, width: 0.86),
        boxLine("first paragraph line two ends with a period.", y: 0.90, width: 0.83),
        boxLine("Second paragraph line one that is nearly full width here", y: 0.86, width: 0.86),
        boxLine("second paragraph line two also ends.", y: 0.82, width: 0.68)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: twoParagraphs),
                   "First paragraph line one that is nearly full width here first paragraph line two ends with a period.\nSecond paragraph line one that is nearly full width here second paragraph line two also ends.",
                   "两段各自合并，段落边界保留换行")

    // 1.8 中英混排 / 空行 / 单行 / 空输入
    tb.expectEqual(OCRTextFormatter.joinContinuation(previous: "你好", next: "world"),
                   "你好world", "直连：中文 + 英文不补空格")
    tb.expectEqual(OCRTextFormatter.joinContinuation(previous: "hello", next: "世界"),
                   "hello世界", "直连：英文 + 中文不补空格")
    tb.expectEqual(OCRTextFormatter.joinContinuation(previous: "hello ", next: "  world"),
                   "hello world", "英文：去掉两侧多余空白后补一个空格")
    tb.expectEqual(OCRTextFormatter.joinContinuation(previous: "hello", next: "world"),
                   "hello world", "英文：补一个空格")
    let blankLines = [
        boxLine("First line of text that is almost full width", y: 0.94, width: 0.85),
        boxLine("", y: 0.90, width: 0),
        boxLine("Second line after a blank line keeps breaking", y: 0.86, width: 0.85)
    ]
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: blankLines),
                   "First line of text that is almost full width\n\nSecond line after a blank line keeps breaking",
                   "空行原样保留")
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: []), "", "空行列表 → 空串")
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(lines: [boxLine("单独一行", y: 0.9, width: 0.3)]),
                   "单独一行", "单行合段不变")
    tb.expectEqual(OCRTextFormatter.endsSentence("结束。"), true, "endsSentence：句号")
    tb.expectEqual(OCRTextFormatter.endsSentence("结束。”"), true, "endsSentence：句号 + 闭引号")
    tb.expectEqual(OCRTextFormatter.endsSentence("结束，"), false, "endsSentence：逗号不算")
    tb.expectEqual(OCRTextFormatter.endsSentence("no period"), false, "endsSentence：普通单词结尾")
    tb.expectEqual(OCRTextFormatter.endsSentence("He said \"done.\""), true, "endsSentence：英文句号 + 闭引号")

    // 1.9 纯文本退化合段（无行框几何时仍可用）
    let enWrapped = "The quick brown fox jumps over the lazy\ndog and keeps running down the road."
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(enWrapped),
                   "The quick brown fox jumps over the lazy dog and keeps running down the road.",
                   "纯文本退化合段：英文折断行")
    let zhWrapped = "这是一段会被排版工具自动折断的中文长文本内容\n下一行继续把这句话写完。"
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(zhWrapped),
                   "这是一段会被排版工具自动折断的中文长文本内容下一行继续把这句话写完。",
                   "纯文本退化合段：中文折断行")
    let sentenceBreak = "This is the end of the sentence.\nThis is another sentence that is quite long."
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(sentenceBreak), sentenceBreak, "纯文本退化合段：句末断段")
    let blankSeparated = "第一段第一行内容很长很长很长很长很长\n\n第二段第一行内容也很长很长很长很长"
    tb.expectEqual(OCRTextFormatter.mergeParagraphs(blankSeparated), blankSeparated, "纯文本退化合段：空行分段")
    tb.expectEqual(OCRTextFormatter.mergeParagraphs("First line ends with a comma,\nsecond line continues here."),
                   "First line ends with a comma, second line continues here.",
                   "纯文本退化合段：行尾逗号仍合并")
    tb.expectClose(OCRTextFormatter.estimatedWidth("ab中"), 4, "宽度估计：2 个 ASCII = 2、1 个汉字 = 2")
    tb.expectClose(OCRTextFormatter.estimatedWidth("中文，。"), 8, "宽度估计：全角标点算 2")

    // ============================================================
    // 2) 英文标点（全角 → 半角 + 必要空格）
    // ============================================================

    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello，world。"), "Hello, world.",
                   "英文：全角逗号 / 句号 → 半角并补空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello！How are you？"), "Hello! How are you?",
                   "英文：感叹号 / 问号补空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hi， there"), "Hi, there",
                   "英文：逗号后已有空格不重复补")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello ， world"), "Hello, world",
                   "英文：标点前的空格移到后面")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("A（B）C"), "A (B) C",
                   "英文：全角括号 → 半角并补空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("“Hi” said the cat."), "\"Hi\" said the cat.",
                   "英文：全角双引号 → 半角")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("It’s fine, don’t worry."), "It's fine, don't worry.",
                   "英文：撇号 → 半角单引号且不插空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Name：Tom；Age：30"), "Name: Tom; Age: 30",
                   "英文：冒号 / 分号 → 半角并补空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Items：a、b、c"), "Items: a, b, c",
                   "英文：顿号 → 逗号")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Done。"), "Done.", "英文：句末句号无尾随空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello，world。\nAnother，line。"),
                   "Hello, world.\nAnother, line.", "逐行处理，各自补空格")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello, world."), "Hello, world.",
                   "已是半角：保持不变")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("123，456。"), "123, 456.",
                   "纯 ASCII 数字行：按英文语境规范")

    // 中文语境不动
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("你好，世界。"), "你好，世界。",
                   "中文：全角标点保持不动")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("你好，world。"), "你好，world。",
                   "中英混排（同一行含中文）：整行不动")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("Hello，世界。"), "Hello，世界。",
                   "英文开头 + 中文：整行不动")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("こんにちは，世界。"), "こんにちは，世界。",
                   "日文（假名）：不动")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("안녕하세요，세계。"), "안녕하세요，세계。",
                   "韩文：不动")
    tb.expectEqual(OCRTextFormatter.normalizeEnglishPunctuation("中文行，ok。\nHello，world。"),
                   "中文行，ok。\nHello, world.", "混合多行：只改无中文的那一行")

    // ============================================================
    // 3) 中文标点（反向：英文半角 → 中文全角，基于原始文本）
    // ============================================================

    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("你好, 世界."), "你好，世界。",
                   "中文：半角逗号 / 句号 → 全角（去掉多余空格）")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("你好，世界。"), "你好，世界。",
                   "中文：已是全角保持不变")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("你好,世界."), "你好，世界。",
                   "中文：半角逗号 + 句号 → 全角")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("你好! 真的吗?"), "你好！真的吗？",
                   "中文：感叹号 / 问号 → 全角")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("步骤(1): 完成; 再检查"), "步骤（1）：完成；再检查",
                   "中文：括号 / 冒号 / 分号 → 全角")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("Hello, world."), "Hello, world.",
                   "英文行：半角标点不动")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("Hello, world.\n你好, 世界."),
                   "Hello, world.\n你好，世界。", "多行：只改含中文的行")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("使用 macOS 14, 很好."),
                   "使用 macOS 14，很好。", "中英混排：紧挨中文的标点才转")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("中文, English, 中文."),
                   "中文，English，中文。", "中文语境：逗号紧挨中文的转全角")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("Hello, world. 中文"),
                   "Hello, world。中文", "标点后紧接中文 → 转全角")
    tb.expectEqual(OCRTextFormatter.normalizeChinesePunctuation("Hello, world. 123"),
                   "Hello, world. 123", "中英混排里两侧都不是中文的标点不转")

    // ============================================================
    // 4) 可来回切换：都基于原始文本重算，不叠加破坏
    // ============================================================

    let original = "Hello，world。\n你好，世界。"
    let toEnglish = OCRTextFormatter.applyPunctuation(original, mode: .english)
    tb.expectEqual(toEnglish, "Hello, world.\n你好，世界。", "英文标点：只改英文行")
    let backToNone = OCRTextFormatter.applyPunctuation(original, mode: .none)
    tb.expectEqual(backToNone, original, "切回不转换：回到原始文本（不叠加）")
    let fromEnglishToChinese = OCRTextFormatter.applyPunctuation(toEnglish, mode: .chinese)
    tb.expectEqual(fromEnglishToChinese, "Hello, world.\n你好，世界。", "切到中文标点：英文行不动、中文行保持全角")
    let chineseSource = "你好, world."
    let toChinese = OCRTextFormatter.applyPunctuation(chineseSource, mode: .chinese)
    tb.expectEqual(toChinese, "你好，world.", "中文标点转换：紧挨中文的逗号转全角")
    tb.expectEqual(OCRTextFormatter.applyPunctuation(chineseSource, mode: .none), chineseSource,
                   "再切回不转换：仍是原文")
    // 同一份原始文本反复派生，结果稳定（状态切换而不是就地叠加）
    tb.expectEqual(OCRTextFormatter.deriveText(rawText: original, mergedText: original,
                                               mergeParagraphs: false, punctuation: .none),
                   original, "english → none 重新从原始文本派生 = 原文")

    // ============================================================
    // 5) 合段 + 标点串联：先合段，再按当前标点模式转换
    // ============================================================

    let combinedLines = [
        boxLine("Hello，this is a long English sentence that will wrap", y: 0.90, width: 0.85),
        boxLine("and ends here。", y: 0.85, width: 0.55)
    ]
    let merged = OCRTextFormatter.mergeParagraphs(lines: combinedLines)
    tb.expectEqual(merged, "Hello，this is a long English sentence that will wrap and ends here。",
                   "先把折断行合段")
    tb.expectEqual(OCRTextFormatter.applyPunctuation(merged, mode: .english),
                   "Hello, this is a long English sentence that will wrap and ends here.",
                   "合段后套英文标点")
    tb.expectEqual(OCRTextFormatter.applyPunctuation(merged, mode: .none), merged,
                   "合段 + 不转换标点 = 合段文本")

    // ============================================================
    // 6) 派生视图（纯函数）：原样 ↔ 英文 ↔ 中文来回无损、合段开关往返
    // ============================================================

    let derivedRaw = "你好, 世界.\nHello，world。"
    let derivedMerged = "你好, 世界. Hello，world。"
    let dNone = OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                            mergeParagraphs: false, punctuation: .none)
    tb.expectEqual(dNone, derivedRaw, "派生：不合段 + 原样 = 原始逐行文本")
    let dEnglish = OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                               mergeParagraphs: false, punctuation: .english)
    tb.expectEqual(dEnglish, "你好, 世界.\nHello, world.", "派生：不合段 + 英文标点只改英文行")
    let dChinese = OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                               mergeParagraphs: false, punctuation: .chinese)
    tb.expectEqual(dChinese, "你好，世界。\nHello，world。", "派生：不合段 + 中文标点从原始文本重算")
    // 切回原样 = 原始文本（不叠加破坏）
    tb.expectEqual(OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                               mergeParagraphs: false, punctuation: .none),
                   derivedRaw, "派生：切回原样仍与原始文本一致")
    // 连续切换 原样 → 英文 → 中文 → 英文 → 原样，每次都与直接取该态一致
    tb.expectEqual(OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                               mergeParagraphs: false, punctuation: .english),
                   dEnglish, "派生：反复切换结果稳定（不累积）")
    // 合段开关往返：合段态 / 原始逐行态来回切
    let dMergedNone = OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                                  mergeParagraphs: true, punctuation: .none)
    tb.expectEqual(dMergedNone, derivedMerged, "派生：合段开 + 原样 = 合段文本")
    let dMergedEnglish = OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                                     mergeParagraphs: true, punctuation: .english)
    tb.expectEqual(dMergedEnglish, "你好, 世界. Hello，world。", "派生：合段开 + 英文标点：含中文的整行保持原样")
    let pureEnglishRaw = "Hello，world。"
    tb.expectEqual(OCRTextFormatter.deriveText(rawText: pureEnglishRaw, mergedText: "Hello，world。",
                                               mergeParagraphs: true, punctuation: .english),
                   "Hello, world.", "派生：合段开 + 英文标点（无中文）从合段源文重算")
    tb.expectEqual(OCRTextFormatter.deriveText(rawText: derivedRaw, mergedText: derivedMerged,
                                               mergeParagraphs: false, punctuation: .none),
                   derivedRaw, "派生：合段关回去 = 原始逐行（无损往返）")

    if tb.failures == 0 {
        print("✅ OCRTextFormatting \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCRTextFormatting \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
