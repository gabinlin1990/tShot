import Cocoa

/// 一种标注工具自己的属性（各工具独立，不共用）。
/// lineWidth 的含义随工具：方框/箭头/画笔 = 线宽；文本 = 字号；马赛克 = 格子大小。
struct ToolStyle: Equatable {
    var color: NSColor
    var lineWidth: CGFloat
}

/// 每种工具各自的属性 + 文本字体家族 + 「上次用的工具」。
/// 纯状态：不碰标注数组、不碰视图；SelectionView 只做「改选中标注 + 调这里」的编排。
struct ToolStyleStore: Equatable {
    static let defaultColor = NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    static let minLineWidth: CGFloat = 1
    static let maxLineWidth: CGFloat = 20
    static let defaultFontFamily: String = NSFont.systemFont(ofSize: 24).familyName ?? "Helvetica Neue"

    static let defaultStyles: [AnnotationTool: ToolStyle] = [
        .rectangle: ToolStyle(color: defaultColor, lineWidth: 4),
        .arrow: ToolStyle(color: defaultColor, lineWidth: 4),
        .brush: ToolStyle(color: defaultColor, lineWidth: 6),
        .text: ToolStyle(color: defaultColor, lineWidth: 24),
        .mosaic: ToolStyle(color: .white, lineWidth: 12)
    ]

    private(set) var styles: [AnnotationTool: ToolStyle]
    private(set) var textFontFamily: String
    /// 上次使用的工具（属性区粘性展开但无工具无选中时，显示/编辑它那套属性）
    private(set) var lastTool: AnnotationTool

    init(styles: [AnnotationTool: ToolStyle] = ToolStyleStore.defaultStyles,
         textFontFamily: String = ToolStyleStore.defaultFontFamily,
         lastTool: AnnotationTool = .rectangle) {
        self.styles = styles
        self.textFontFamily = textFontFamily
        self.lastTool = lastTool
    }

    // MARK: - 纯规则

    /// 该工具滑块的取值范围：方框/箭头/画笔 1–20（线宽），文本 8–72（字号），马赛克 4–40（格子大小）
    static func sliderRange(for tool: AnnotationTool) -> ClosedRange<CGFloat> {
        switch tool {
        case .text: return 8...72
        case .mosaic: return 4...40
        default: return minLineWidth...maxLineWidth
        }
    }

    /// 标注形态 → 所属工具
    static func kind(of shape: Annotation.Shape) -> AnnotationTool {
        switch shape {
        case .rectangle: return .rectangle
        case .arrow: return .arrow
        case .brush: return .brush
        case .text: return .text
        case .mosaic: return .mosaic
        }
    }

    // MARK: - 读

    /// 某工具当前的属性（没有记录则回退默认）
    func style(for tool: AnnotationTool) -> ToolStyle {
        styles[tool] ?? ToolStyle(color: Self.defaultColor, lineWidth: 4)
    }

    /// 属性区展示/编辑哪套属性：选中标注的类型优先，其次激活的工具，都没有就回退到「上次用的工具」
    func styleKind(selectedKind: AnnotationTool?, activeTool: AnnotationTool?) -> AnnotationTool {
        if let selectedKind { return selectedKind }
        if let activeTool { return activeTool }
        return lastTool
    }

    // MARK: - 写

    /// 记一次「使用了某工具」（点工具按钮 / 开始画）
    mutating func noteUsed(_ tool: AnnotationTool) {
        lastTool = tool
    }

    /// 换文本字体家族
    mutating func setTextFontFamily(_ family: String) {
        textFontFamily = family
    }

    /// 把选中/刚画的标注的属性记为该类型的当前属性（并记下「上次用的工具」）
    mutating func adopt(_ annotation: Annotation) {
        let kind = Self.kind(of: annotation.shape)
        lastTool = kind
        styles[kind] = ToolStyle(color: annotation.color, lineWidth: annotation.lineWidth)
        if case .text(_, _, let family) = annotation.shape {
            textFontFamily = family
        }
    }

    /// 改某工具的颜色
    mutating func setColor(_ color: NSColor, for tool: AnnotationTool) {
        var style = style(for: tool)
        style.color = color
        styles[tool] = style
    }

    /// 改某工具的线宽/字号/格子大小：夹在该工具自己的滑块范围内，返回夹完的值
    @discardableResult
    mutating func setLineWidth(_ width: CGFloat, for tool: AnnotationTool) -> CGFloat {
        let range = Self.sliderRange(for: tool)
        let clamped = min(max(width, range.lowerBound), range.upperBound)
        var style = style(for: tool)
        style.lineWidth = clamped
        styles[tool] = style
        return clamped
    }
}
