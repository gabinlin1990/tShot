import CoreGraphics
import Foundation

/// 标点转换模式（结果面板的快捷按钮；默认 = 不转换）
enum OCRPunctuationMode: String, Codable, Equatable, Sendable {
    /// 保持原样
    case none
    /// 英文标点：中文全角标点 → 英文半角（+ 必要空格）
    case english
    /// 中文标点：英文半角标点 → 中文全角
    case chinese
}

/// OCR 识别出的一行文字 + 归一化外框（0...1，左下原点，与 `OCRTextLine.boundingBox` 一致）。
/// 合段时用框宽判断「这一行是不是接近整体行宽」、用竖直间距判断段落空隙。
struct OCRTextBoxLine: Equatable, Sendable {
    var text: String
    var frame: CGRect

    init(text: String, frame: CGRect) {
        self.text = text
        self.frame = frame
    }
}

/// OCR 文本后处理（纯逻辑，可单测）：
/// 1. `mergeParagraphs(lines:)`：智能合段——把被排版换行折断的行拼成段落，同时保留段落之间的换行
///    （句末标点 / 列表或序号开头 / 缩进更深 / 上一行明显比整行短 / 行间竖直空隙超过行高比例 → 断段）；
/// 2. `normalizeEnglishPunctuation` / `normalizeChinesePunctuation`：标点快捷替换（都基于原始文本重算，
///    来回切换不会叠加破坏）；
/// 3. `applyPunctuation`：按当前模式选一种（`none` = 原样）。
///
/// 规则全部保守：拿不准就不断段 / 不改。
enum OCRTextFormatter {
    /// 上一行框宽至少达到整体最宽行的这个比例，才认为它是「被排版折断的行」
    static let mergeWidthRatio: CGFloat = 0.72
    /// 整体最宽行不足这么多（归一化宽度）时不按宽度合并
    static let minimumReferenceWidth: CGFloat = 0.05
    /// 行间竖直空隙 / 行高 超过这个比例视为明显行距 → 段落断开
    static let paragraphGapRatio: CGFloat = 0.6

    // MARK: - 1) 智能合段（带行几何）

    /// 带行几何的智能合段：输入阅读顺序的识别行（文字 + 归一化外框），输出合段后的文本。
    /// 段落之间保留换行（单个 `\n`）；同段内被折断的行直接拼接（中文直连、英文词间补一个空格）。
    static func mergeParagraphs(lines: [OCRTextBoxLine]) -> String {
        guard !lines.isEmpty else { return "" }
        let maxWidth = lines.map(\.frame.width).max() ?? 0
        var output: [String] = []
        var prevBlank = true
        var prevWidth: CGFloat = 0
        var prevHeight: CGFloat = 0
        var prevMinY: CGFloat = 0
        var prevIndent = 0
        var hasPrev = false

        for line in lines {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                output.append("")
                prevBlank = true
                hasPrev = false
                continue
            }
            let indent = leadingIndentWidth(line.text)
            var canMerge = false
            if hasPrev, !prevBlank, let last = output.last {
                let gap = prevMinY - line.frame.maxY
                let minHeight = min(prevHeight, line.frame.height)
                let hasBigGap = minHeight > 0 && gap > minHeight * paragraphGapRatio
                canMerge = !hasBigGap
                    && !endsSentence(last)
                    && !isNewParagraphStart(trimmed, indent: indent, previousIndent: prevIndent)
                    && maxWidth >= minimumReferenceWidth
                    && prevWidth >= maxWidth * mergeWidthRatio
            }
            if canMerge, let last = output.last {
                output[output.count - 1] = joinContinuation(previous: last, next: trimmed)
            } else {
                output.append(line.text)
            }
            prevBlank = false
            hasPrev = true
            prevWidth = line.frame.width
            prevHeight = line.frame.height
            prevMinY = line.frame.minY
            prevIndent = indent
        }
        return output.joined(separator: "\n")
    }

    /// 只有文字（没有行框几何）时的退化合段：按估计的字符宽度判断行宽 / 缩进。
    static func mergeParagraphs(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        guard lines.count > 1 else { return text }
        let widths = lines.map { estimatedWidth($0) }
        let referenceWidth = widths.max() ?? 0
        guard referenceWidth >= 8 else { return lines.joined(separator: "\n") }

        var output: [String] = []
        var prevWidth: Double = 0
        var prevIndent = 0
        var prevBlank = true

        for (index, rawLine) in lines.enumerated() {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty {
                output.append(rawLine)
                prevBlank = true
                prevWidth = 0
                prevIndent = 0
                continue
            }
            let indent = leadingIndentWidth(rawLine)
            let canMerge: Bool
            if index == 0 || prevBlank {
                canMerge = false
            } else if isNewParagraphStart(trimmedLine, indent: indent, previousIndent: prevIndent) {
                canMerge = false
            } else if endsSentence(output.last ?? "") {
                canMerge = false
            } else if prevWidth < referenceWidth * Double(mergeWidthRatio) {
                canMerge = false
            } else {
                canMerge = true
            }
            if canMerge, let last = output.last {
                output[output.count - 1] = joinContinuation(previous: last, next: trimmedLine)
                prevWidth = estimatedWidth(output[output.count - 1])
            } else {
                output.append(rawLine)
                prevWidth = widths[index]
            }
            prevIndent = indent
            prevBlank = false
        }
        return output.joined(separator: "\n")
    }

    /// 下一行是不是「新段开头」：列表符号 / 序号 / 圆点 / 缩进比上一行更深
    static func isNewParagraphStart(_ trimmedLine: String, indent: Int, previousIndent: Int) -> Bool {
        if indent > previousIndent { return true }
        return isListMarker(trimmedLine)
    }

    /// 行首是不是列表符号 / 序号 / 圆点（保守识别）
    static func isListMarker(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        let bullets: Set<Character> = ["•", "·", "●", "○", "▪", "▫", "‣", "◦", "■", "□", "◆", "◇", "▸", "▹", "➤", "✓", "✔", "√", "※"]
        if bullets.contains(first) { return true }
        if ["-", "*", "+", "–", "—"].contains(first) {
            let rest = line.dropFirst()
            if rest.first == " " || rest.first == "\t" || rest.first == "\u{3000}" { return true }
        }
        if let scalar = first.unicodeScalars.first, (0x2460...0x24FF).contains(scalar.value) { return true }
        let chars = Array(line)
        if chars.count >= 2 {
            if first == "(" || first == "（" || first == "[" || first == "【" {
                var cursor = 1
                while cursor < chars.count, chars[cursor].isNumber || isAsciiLetter(chars[cursor]) { cursor += 1 }
                if cursor > 1, cursor < chars.count, [")", "）", "]", "】"].contains(chars[cursor]) { return true }
            }
            var cursor = 0
            while cursor < chars.count, chars[cursor].isNumber || isAsciiLetter(chars[cursor]) { cursor += 1 }
            if cursor > 0, cursor < chars.count {
                let delimiter = chars[cursor]
                if delimiter == "." || delimiter == ")" || delimiter == "）" || delimiter == "、" || delimiter == ":" || delimiter == "：" {
                    let after = cursor + 1 < chars.count ? chars[cursor + 1] : " "
                    if after.isWhitespace || delimiter == "、" || delimiter == "）" || !after.isNumber { return true }
                }
            }
        }
        let chineseNumerals: Set<Character> = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        if chars.count >= 2, chineseNumerals.contains(first), chars[1] == "、" || chars[1] == "，" || chars[1] == "）" {
            return true
        }
        return false
    }

    /// 上一行行尾是不是句末标点（行尾空白忽略；句末标点 + 紧跟的引号 / 闭括号算句末）
    static func endsSentence(_ line: String) -> Bool {
        var chars = Array(line.trimmingCharacters(in: .whitespaces).reversed())
        let closers: Set<Character> = ["”", "’", "」", "』", "）", ")", "】", "》", "〉", "]", "\"", "'"]
        while let first = chars.first, closers.contains(first) {
            chars.removeFirst()
        }
        guard let last = chars.first else { return false }
        let terminal: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";", "：", ":", "…"]
        return terminal.contains(last)
    }

    /// 合并两行：中文直接接、英文词间补一个空格（两侧都是 ASCII 字母数字时补空格）
    static func joinContinuation(previous: String, next: String) -> String {
        let left = previous.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let right = next.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        guard let leftLast = left.last, let rightFirst = right.first else {
            return left + right
        }
        if isCJK(leftLast) || isCJK(rightFirst) {
            return left + right
        }
        if leftLast.isWhitespace { return left + right }
        return left + " " + right
    }

    /// 估计一行「半角单位」宽度：汉字 / 假名 / 全角标点算 2，其余算 1（忽略首尾空白）
    static func estimatedWidth(_ line: String) -> Double {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var total: Double = 0
        for char in trimmed {
            total += isFullWidth(char) ? 2 : 1
        }
        return total
    }

    /// 行首缩进（空格 1 / tab 4 / 全角空格 2）
    static func leadingIndentWidth(_ line: String) -> Int {
        var width = 0
        for char in line {
            if char == " " {
                width += 1
            } else if char == "\t" {
                width += 4
            } else if char == "\u{3000}" {
                width += 2
            } else {
                break
            }
        }
        return width
    }

    // MARK: - 2) 标点快捷替换

    /// 面板派生视图（纯函数，读起来就是「原始识别文本 → 当前显示文本」）：
    /// 合段开 → 用合段文本，关 → 用原始逐行文本；再按当前标点态从这份原始文本重新转换
    /// （原样 ↔ 英文 ↔ 中文 来回切换都从 base 重算，不叠加、不破坏）。
    static func deriveText(rawText: String, mergedText: String, mergeParagraphs: Bool,
                           punctuation: OCRPunctuationMode) -> String {
        let base = mergeParagraphs ? mergedText : rawText
        return applyPunctuation(base, mode: punctuation)
    }

    /// 按当前模式应用标点转换（都基于传入文本重新计算，来回切换不叠加破坏）
    static func applyPunctuation(_ text: String, mode: OCRPunctuationMode) -> String {
        switch mode {
        case .none: return text
        case .english: return normalizeEnglishPunctuation(text)
        case .chinese: return normalizeChinesePunctuation(text)
        }
    }

    /// 把英文语境中的全角标点规范成半角并补空格（整行含中文时整行不动，保守）
    static func normalizeEnglishPunctuation(_ text: String) -> String {
        splitLines(text).map(normalizeEnglishLine).joined(separator: "\n")
    }

    /// 单行英文标点规范化：行内没有中文、且至少有一个 ASCII 字母数字才处理；
    /// 全角标点两侧（最近的非空字符）都得是 ASCII 才改
    static func normalizeEnglishLine(_ line: String) -> String {
        guard !line.isEmpty else { return line }
        let chars = Array(line)
        if chars.contains(where: isCJK) { return line }
        guard chars.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return line }

        let map: [Character: Character] = [
            "，": ",", "。": ".", "！": "!", "？": "?", "；": ";", "：": ":",
            "（": "(", "）": ")", "【": "[", "】": "]",
            "“": "\"", "”": "\"", "‘": "'", "’": "'", "、": ",",
            "．": ".", "～": "~"
        ]
        let opening: Set<Character> = ["（", "【", "“", "‘"]
        let quoteLike: Set<Character> = ["“", "”", "‘", "’"]
        let noSpaceAfter: Set<Character> = ["(", "[", "\"", "'"]
        let attachToPrevious: Set<Character> = [",", ".", "!", "?", ";", ":", ")", "]", "\"", "'"]

        var output = String()
        var needsSpaceAfter = false
        for (index, char) in chars.enumerated() {
            guard let mapped = map[char] else {
                if needsSpaceAfter, !char.isWhitespace, !attachToPrevious.contains(char) {
                    output.append(" ")
                }
                needsSpaceAfter = false
                output.append(char)
                continue
            }
            let prevNonSpace = nearestNonSpace(in: chars, from: index - 1, step: -1)
            let nextNonSpace = nearestNonSpace(in: chars, from: index + 1, step: 1)
            let prevOK = prevNonSpace.map { $0.isASCII } ?? true
            let nextOK = nextNonSpace.map { $0.isASCII } ?? true
            guard prevOK && nextOK else {
                if needsSpaceAfter, !char.isWhitespace { output.append(" ") }
                needsSpaceAfter = false
                output.append(char)
                continue
            }

            if opening.contains(char) {
                if let last = output.last, last.isLetter || last.isNumber {
                    output.append(" ")
                }
                output.append(mapped)
                needsSpaceAfter = false
            } else if quoteLike.contains(char) {
                let nextChar = index + 1 < chars.count ? chars[index + 1] : nil
                let prevChar = index - 1 >= 0 ? chars[index - 1] : nil
                let last = output.last
                let attached = last.map { !$0.isWhitespace && ($0.isLetter || $0.isNumber) } ?? false
                if attached, let nextChar, nextChar.isLetter {
                    output.append(mapped)           // 撇号 it’s → it's
                    needsSpaceAfter = false
                } else if attached, prevChar != nil {
                    output.append(mapped)           // 闭引号
                    needsSpaceAfter = true
                } else {
                    output.append(mapped)           // 开引号
                    needsSpaceAfter = false
                }
            } else {
                while let last = output.last, last == " " { output.removeLast() }
                output.append(mapped)
                needsSpaceAfter = !noSpaceAfter.contains(mapped)
            }
        }
        return output
    }

    /// 把中文语境里的英文半角标点转回中文全角（行内有中文才处理；标点紧邻字符里要有中文才改，保守）
    static func normalizeChinesePunctuation(_ text: String) -> String {
        splitLines(text).map(normalizeChineseLine).joined(separator: "\n")
    }

    /// 单行中文标点规范化：`你好, 世界.` → `你好，世界。`；英文段里的标点不动
    static func normalizeChineseLine(_ line: String) -> String {
        guard !line.isEmpty else { return line }
        let chars = Array(line)
        guard chars.contains(where: isCJK) else { return line }
        let map: [Character: Character] = [
            ",": "，", ".": "。", "!": "！", "?": "？", ";": "；", ":": "：",
            "(": "（", ")": "）"
        ]
        let heavy: Set<Character> = ["，", "。", "！", "？", "；", "："]
        var output = String()
        var openFullwidthParens = 0
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if let mapped = map[char] {
                let prevNonSpace = nearestNonSpace(in: chars, from: index - 1, step: -1)
                let nextNonSpace = nearestNonSpace(in: chars, from: index + 1, step: 1)
                let prevCJK = prevNonSpace.map(isCJK) ?? false
                let nextCJK = nextNonSpace.map(isCJK) ?? false
                // 紧挨中文才转；括号成对处理（已转成全角左括号时对应的右括号也转）
                var eligible = prevCJK || nextCJK
                if char == ")" && openFullwidthParens > 0 { eligible = true }
                if eligible {
                    // 先去掉标点前的尾随空格（中文标点贴前一个字）
                    while let last = output.last, last == " " { output.removeLast() }
                    output.append(mapped)
                    if mapped == "（" { openFullwidthParens += 1 }
                    if mapped == "）", openFullwidthParens > 0 { openFullwidthParens -= 1 }
                    if heavy.contains(mapped), index + 1 < chars.count, chars[index + 1] == " " {
                        index += 2      // 全角标点后面不保留那个空格
                        continue
                    }
                    index += 1
                    continue
                }
            }
            output.append(char)
            index += 1
        }
        return output
    }

    private static func splitLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private static func nearestNonSpace(in chars: [Character], from start: Int, step: Int) -> Character? {
        var index = start
        while index >= 0 && index < chars.count {
            if !chars[index].isWhitespace { return chars[index] }
            index += step
        }
        return nil
    }

    // MARK: - 字符分类

    /// 汉字 / 平假名 / 片假名 / 韩文：CJK 语境
    static func isCJK(_ char: Character) -> Bool {
        for scalar in char.unicodeScalars {
            let value = scalar.value
            if (0x3040...0x30FF).contains(value) { return true }
            if (0x3400...0x4DBF).contains(value) { return true }
            if (0x4E00...0x9FFF).contains(value) { return true }
            if (0xAC00...0xD7AF).contains(value) { return true }
            if (0xF900...0xFAFF).contains(value) { return true }
            if (0x20000...0x2FA1F).contains(value) { return true }
        }
        return false
    }

    /// 全角符号 / CJK 标点（估宽用）
    static func isFullWidth(_ char: Character) -> Bool {
        if isCJK(char) { return true }
        for scalar in char.unicodeScalars {
            let value = scalar.value
            if (0x3000...0x303F).contains(value) { return true }
            if (0xFF00...0xFFEF).contains(value) { return true }
        }
        return false
    }

    private static func isAsciiLetter(_ char: Character) -> Bool {
        char.isASCII && char.isLetter
    }
}
