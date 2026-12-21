import Cocoa
import CoreText

/// 文本框渲染：按框宽自动换行（CoreText 断行，中英文都有效），从框顶部向下排。
/// 屏幕预览和最终合成图共用这一份，保证所见即所得。
enum TextBoxRenderer {
    /// 按字体家族名取字体；取不到回退系统字体
    static func font(family: String, size: CGFloat) -> NSFont {
        if !family.isEmpty,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return NSFont.systemFont(ofSize: size)
    }

    static func attributed(text: String, family: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        return NSAttributedString(string: text, attributes: [
            .font: font(family: family, size: size),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
    }

    /// 在 y 向上的 CGContext 里把文字画进 rect（rect 用该坐标系）。
    /// CoreText 在 y-up 坐标系里天然从框顶（maxY）往下排、超宽自动换行、字形正立，不要再做翻转。
    static func draw(text: String, family: String, size: CGFloat, color: NSColor, in rect: CGRect, context: CGContext) {
        guard !text.isEmpty, !rect.isNull, rect.width >= 1, rect.height >= 1 else { return }
        let string = attributed(text: text, family: family, size: size, color: color)
        let framesetter = CTFramesetterCreateWithAttributedString(string as CFAttributedString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        context.saveGState()
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    /// 给定宽度下文字自动换行后的高度（点）
    static func suggestedHeight(text: String, family: String, size: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0, !text.isEmpty else { return 0 }
        let string = attributed(text: text, family: family, size: size, color: .labelColor)
        let framesetter = CTFramesetterCreateWithAttributedString(string as CFAttributedString)
        let constraints = CGSize(width: width, height: .greatestFiniteMagnitude)
        let fitted = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil, constraints, nil
        )
        return ceil(fitted.height)
    }
}
