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

    /// 字体家族的本地化显示名（跟随系统语言：中文系统下「PingFang SC」显示为「苹方-简」）。
    /// 首次查询要 ~0.5–2ms（NSFontManager 逐族取本地化名），结果进程内记忆（工具栏绘制会反复取）。
    static func localizedFamilyName(_ family: String) -> String {
        localizedNameLock.lock()
        if let cached = localizedNameMemo[family] {
            localizedNameLock.unlock()
            return cached
        }
        localizedNameLock.unlock()
        let localized = NSFontManager.shared.localizedName(forFamily: family, face: nil)
        let result = FontCatalogCache.displayName(localized: localized, family: family)
        localizedNameLock.lock()
        localizedNameMemo[family] = result
        localizedNameLock.unlock()
        return result
    }

    private static let localizedNameLock = NSLock()
    private static var localizedNameMemo: [String: String] = [:]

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

    /// 与背景色搭配的文字 / 边框对比色：亮底用黑、暗底用白（阈值与序号圆底一致）
    static func contrastColor(for color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return luminance > 0.62 ? .black : .white
    }

    /// 背景 / 边框用的圆角矩形路径
    static func decorationPath(for rect: CGRect, size: CGFloat) -> CGPath {
        let radius = min(max(size * 0.16, 3), min(rect.width, rect.height) / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// 在 y 向上的 CGContext 里把文字画进 rect（rect 用该坐标系）：不自动换行，只按 \n 分行，
    /// 从框顶（rect.maxY）向下排、左对齐。
    /// - 背景开：以颜色铺圆角底 + 自动反差字色；
    /// - 边框开：同色圆角描边（有背景时用反差色细描边界）；
    /// - 阴影开：背景块或文字带柔和黑投影（有背景时投影落在底块上，字不再重复投影）。
    static func draw(text: String, family: String, size: CGFloat, color: NSColor,
                     decoration: TextDecoration = .none, in rect: CGRect, context: CGContext) {
        guard !text.isEmpty, !rect.isNull, rect.width >= 1, rect.height >= 1 else { return }
        let rows = lines(of: text)
        guard !rows.isEmpty else { return }
        let font = font(family: family, size: size)
        let lh = ceil(font.ascender - font.descender + font.leading)
        let drawColor = decoration.background ? contrastColor(for: color) : color

        func drawText() {
            context.textMatrix = .identity
            var top = rect.maxY - padding
            for row in rows {
                if !row.isEmpty {
                    let attr = attributed(text: row, family: family, size: size, color: drawColor)
                    let line = CTLineCreateWithAttributedString(attr as CFAttributedString)
                    context.textPosition = CGPoint(x: rect.minX + padding, y: top - font.ascender)
                    CTLineDraw(line, context)
                }
                top -= lh + lineSpacing
            }
        }

        context.saveGState()
        defer { context.restoreGState() }

        let path = decorationPath(for: rect, size: size)

        // 背景 + 投影：投影只落在底块上（字在底块内不再重复投影）
        if decoration.background {
            context.saveGState()
            defer { context.restoreGState() }
            if decoration.shadow {
                context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3,
                                  color: NSColor(calibratedWhite: 0, alpha: 0.55).cgColor)
            }
            context.addPath(path)
            context.setFillColor(color.cgColor)
            context.fillPath()
        }

        // 边框
        if decoration.border {
            let strokeColor: NSColor
            if decoration.background {
                strokeColor = contrastColor(for: color).withAlphaComponent(0.45)
            } else {
                strokeColor = color
            }
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(path)
            context.setStrokeColor(strokeColor.cgColor)
            context.setLineWidth(decoration.background ? 1.2 : 1.5)
            context.strokePath()
        }

        // 文字：无背景 + 阴影时投影直接落在字上（提升复杂背景可读性）
        if decoration.shadow && !decoration.background {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3,
                              color: NSColor(calibratedWhite: 0, alpha: 0.7).cgColor)
            drawText()
            context.restoreGState()
        } else {
            drawText()
        }
    }
}
