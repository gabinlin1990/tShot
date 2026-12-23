import AppKit

/// 更新说明排版（纯逻辑，可单测）：
/// 把 CHANGELOG 风格的小段 markdown（`###` 小标题 / `-` 列表 / `**加粗**` / `` `代码` ``）
/// 排成原生 `NSAttributedString`，不引第三方 MD 渲染。字体/颜色跟随系统（深色浅色自动）。
enum UpdateNotesFormatter {
    /// 正文字号
    static let bodyFontSize: CGFloat = 13
    /// 版本小标题字号
    static let versionTitleFontSize: CGFloat = 14

    /// 把所有版本说明拼成一篇：每个版本前带「vX.Y.Z」小标题（新→旧）
    static func attributedNotes(entries: [UpdateFeed.HistoryEntry]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 5)
                ]))
            }
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.paragraphSpacing = 3
            titleParagraph.paragraphSpacingBefore = index > 0 ? 10 : 0
            result.append(NSAttributedString(string: "v\(entry.version)\n", attributes: [
                .font: NSFont.systemFont(ofSize: versionTitleFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: titleParagraph
            ]))
            result.append(attributedMarkdown(entry.notes))
        }
        return result
    }

    /// 一段 markdown-lite 正文 → 富文本
    static func attributedMarkdown(_ markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: "\n")
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if let heading = headingText(line) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = result.length > 0 ? 8 : 2
                paragraph.paragraphSpacing = 3
                paragraph.lineSpacing = 2
                let font = NSFont.systemFont(ofSize: bodyFontSize + 0.5, weight: .semibold)
                result.append(NSAttributedString(string: heading + "\n", attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]))
                continue
            }

            if let bullet = bulletText(line) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 2.5
                paragraph.paragraphSpacing = 3.5
                paragraph.firstLineHeadIndent = 2
                paragraph.headIndent = 16
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 16, options: [:])]
                result.append(NSAttributedString(string: "•\t", attributes: [
                    .font: NSFont.systemFont(ofSize: bodyFontSize),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: paragraph
                ]))
                appendInline(bullet, bodyFont: .systemFont(ofSize: bodyFontSize),
                             color: .labelColor, paragraph: paragraph, into: result)
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: bodyFontSize),
                    .paragraphStyle: paragraph
                ]))
                continue
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2.5
            paragraph.paragraphSpacing = 3.5
            appendInline(line, bodyFont: .systemFont(ofSize: bodyFontSize),
                         color: .labelColor, paragraph: paragraph, into: result)
            result.append(NSAttributedString(string: "\n", attributes: [
                .font: NSFont.systemFont(ofSize: bodyFontSize),
                .paragraphStyle: paragraph
            ]))
        }
        // 去掉末尾多余换行
        while result.length > 0, result.string.hasSuffix("\n") {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }
        return result
    }

    // MARK: - 解析

    private static func headingText(_ line: String) -> String? {
        var rest = line[...]
        var hashes = 0
        while rest.first == "#", hashes < 6 {
            rest = rest.dropFirst()
            hashes += 1
        }
        guard hashes > 0 else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private static func bulletText(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] where line.hasPrefix(prefix) {
            let body = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? nil : body
        }
        return nil
    }

    /// 行内样式：`**加粗**` / `` `代码` ``
    private static func appendInline(_ text: String, bodyFont: NSFont, color: NSColor,
                                     paragraph: NSParagraphStyle, into result: NSMutableAttributedString) {
        let chars = Array(text)
        var index = 0
        var buffer = ""
        var bold = false
        var code = false

        func flush() {
            guard !buffer.isEmpty else { return }
            let font: NSFont
            if code {
                font = NSFont.monospacedSystemFont(ofSize: bodyFont.pointSize - 0.5,
                                                   weight: bold ? .semibold : .regular)
            } else if bold {
                font = NSFont.systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
            } else {
                font = bodyFont
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
            if code {
                attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
            }
            result.append(NSAttributedString(string: buffer, attributes: attributes))
            buffer = ""
        }

        while index < chars.count {
            if chars[index] == "*", index + 1 < chars.count, chars[index + 1] == "*" {
                flush()
                bold.toggle()
                index += 2
                continue
            }
            if chars[index] == "`" {
                flush()
                code.toggle()
                index += 1
                continue
            }
            buffer.append(chars[index])
            index += 1
        }
        flush()
    }
}
