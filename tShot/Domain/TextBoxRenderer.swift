import Cocoa
import CoreText

/// 文本框渲染（iShot 式）：**不自动换行** —— 只按显式换行（回车 / \n）分行，
/// 每行从框顶向下排、左对齐；框的尺寸由文字量出来（随字数向右/向下扩）。
/// 屏幕预览和最终合成图共用这一份，保证所见即所得。
enum TextBoxRenderer {
    /// 行间距（点）
    static let lineSpacing: CGFloat = 2
    /// 框内边距（点）：文字离框边缘留一点空
    static let padding: CGFloat = 2

    /// 按字体家族名取字体；取不到回退系统字体
    static func font(family: String, size: CGFloat) -> NSFont {
        if !family.isEmpty,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size)
    }

    /// 字体家族的本地化显示名（跟随系统语言：中文系统下「PingFang SC」显示为「苹方-简」）
    static func localizedFamilyName(_ family: String) -> String {
        let localized = NSFontManager.shared.localizedName(forFamily: family, face: nil)
        return localized.isEmpty ? family : localized
    }

    /// 单行 attributed（不设自动换行；显式换行由调用方拆行）
    static func attributed(text: String, family: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        paragraph.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: font(family: family, size: size),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
    }

    /// 按显式换行（\n）拆行；空文本 → 空数组；末尾换行会产生一个空行
    static func lines(of text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n")
    }

    /// 该字号下的单行行高（点）
    static func lineHeight(family: String, size: CGFloat) -> CGFloat {
        let font = font(family: family, size: size)
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// 不换行时文字占的尺寸（点）：宽 = 最长一行的排版宽；高 = 行数 × 行高 + (行数-1) × 行距。
    /// 空文本 → .zero（调用方用 `boundingRect` 拿占位框）。
    static func size(of text: String, family: String, size: CGFloat) -> CGSize {
        let rows = lines(of: text)
        guard !rows.isEmpty else { return .zero }
        let lh = lineHeight(family: family, size: size)
        var width: CGFloat = 0
        for row in rows where !row.isEmpty {
            let attr = attributed(text: row, family: family, size: size, color: .labelColor)
            let line = CTLineCreateWithAttributedString(attr as CFAttributedString)
            width = max(width, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        let height = CGFloat(rows.count) * lh + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        return CGSize(width: ceil(width), height: ceil(height))
    }

    /// 给定左上角锚点（视图坐标）与文本 → 包住文字的框（含 padding）。
    /// 空文本/空行也留最小宽度，保证光标可见；锚点固定在左上，文字变长向右扩、换行向下扩。
    static func boundingRect(originTopLeft: CGPoint, text: String, family: String, size: CGFloat) -> CGRect {
        let measured = TextBoxRenderer.size(of: text, family: family, size: size)   // 参数 size 遮蔽了同名静态方法，显式限定
        let lh = lineHeight(family: family, size: size)
        let minimumLineWidth: CGFloat = 4
        let width = max(measured.width, minimumLineWidth) + padding * 2
        let height = max(measured.height, lh) + padding * 2
        return CGRect(x: originTopLeft.x, y: originTopLeft.y - height, width: width, height: height)
    }

    /// 在 y 向上的 CGContext 里把文字画进 rect（rect 用该坐标系）：不自动换行，只按 \n 分行，
    /// 从框顶（rect.maxY）向下排、左对齐。
    static func draw(text: String, family: String, size: CGFloat, color: NSColor, in rect: CGRect, context: CGContext) {
        guard !text.isEmpty, !rect.isNull, rect.width >= 1, rect.height >= 1 else { return }
        let rows = lines(of: text)
        guard !rows.isEmpty else { return }
        let font = font(family: family, size: size)
        let lh = ceil(font.ascender - font.descender + font.leading)

        context.saveGState()
        context.textMatrix = .identity
        var top = rect.maxY - padding
        for row in rows {
            if !row.isEmpty {
                let attr = attributed(text: row, family: family, size: size, color: color)
                let line = CTLineCreateWithAttributedString(attr as CFAttributedString)
                context.textPosition = CGPoint(x: rect.minX + padding, y: top - font.ascender)
                CTLineDraw(line, context)
            }
            top -= lh + lineSpacing
        }
        context.restoreGState()
    }
}
