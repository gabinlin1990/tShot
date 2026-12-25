import Cocoa

/// 隐私打码样式（工具栏「打码类型」菜单）：同一个马赛克工具下拖出的区域可按样式渲染。
/// 数值语义：马赛克 lineWidth = 格子大小；高斯模糊 lineWidth = 模糊半径；纯色色块用 color 填充。
enum RedactionStyle: String, CaseIterable, Equatable {
    case mosaic
    case gaussianBlur
    case solidFill

    /// 菜单 / 类型按钮 / 无障碍用的本地化名称
    var displayName: String {
        switch self {
        case .mosaic: return L10n.t("马赛克", "Mosaic")
        case .gaussianBlur: return L10n.t("高斯模糊", "Gaussian Blur")
        case .solidFill: return L10n.t("纯色色块", "Solid Fill")
        }
    }
}

/// 文本装饰（只对文本标注生效）：背景色块 / 描边 / 投影，可独立打开。
struct TextDecoration: Equatable, Codable {
    var background: Bool = false
    var border: Bool = false
    var shadow: Bool = false

    static let none = TextDecoration()
    var isNone: Bool { !background && !border && !shadow }
}

/// 线条线型（箭头 / 直线）
enum LineDashStyle: String, CaseIterable, Codable, Equatable {
    case solid
    case dashed
    case dotted

    var displayName: String {
        switch self {
        case .solid: return L10n.t("实线", "Solid")
        case .dashed: return L10n.t("虚线", "Dashed")
        case .dotted: return L10n.t("点线", "Dotted")
        }
    }
}

/// 箭头两端（单向 = 只有尖端有头；双向 = 尾端也有头）
enum ArrowHeadStyle: String, CaseIterable, Codable, Equatable {
    case single
    case double

    var displayName: String {
        switch self {
        case .single: return L10n.t("单向", "Single")
        case .double: return L10n.t("双向", "Double")
        }
    }
}

/// 箭头 / 直线的样式（线型 + 箭头端数；其它标注忽略）
struct LineStyle: Equatable, Codable {
    var dash: LineDashStyle = .solid
    var arrowHead: ArrowHeadStyle = .single

    static let plain = LineStyle()
}

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
/// lineWidth 的含义随形态而定：方框/椭圆/箭头/直线/画笔 = 线宽；文本 = 字号；打码 = 格子大小 / 模糊半径；橡皮擦 = 直径。
/// opacity 是整体不透明度（0.2–1）；打码区域固定不透明（避免露出被遮挡内容）。
struct Annotation: Equatable {
    /// 稳定身份：选中/拖动/撤销恢复都按 id 找，不依赖数组下标。
    typealias ID = UUID

    enum Shape: Equatable {
        case rectangle(CGRect)                                    // 方框
        case ellipse(rect: CGRect)                                // 椭圆：外接矩形内描边
        case arrow(from: CGPoint, to: CGPoint)                   // 箭头：尾 → 尖
        case line(from: CGPoint, to: CGPoint)                    // 直线段：起 → 止（两端可拖）
        case brush(points: [CGPoint])                            // 画笔：一串折线点
        case highlighter(points: [CGPoint])                      // 高亮笔：半透明粗折线
        case text(rect: CGRect, text: String, fontFamily: String) // 文本框（字号用 lineWidth）
        case step(center: CGPoint, number: Int)                   // 序号：圆形数字标记（直径用 lineWidth）
        case redaction(rect: CGRect, style: RedactionStyle)       // 隐私打码区域（马赛克 / 高斯模糊 / 纯色色块）
    }

    /// 创建时生成；拷贝/改形状/进历史快照都保持同一个 id
    let id: ID = ID()
    var shape: Shape
    var color: NSColor
    var lineWidth: CGFloat
    /// 整体不透明度（0.2–1，默认 1 = 完全不透明）；绘制时统一乘到整条标注上
    var opacity: CGFloat = 1
    /// 文本装饰（背景 / 边框 / 阴影；非文本标注忽略）
    var textDecoration: TextDecoration = .none
    /// 箭头 / 直线样式（线型 + 箭头端数；其它形态忽略）
    var lineStyle: LineStyle = .plain

    /// 不透明度可调范围（下限保证淡淡一笔仍可见；打码区域不开放透明度）
    static let opacityRange: ClosedRange<CGFloat> = 0.2...1
    /// 属性区菜单可选的不透明度档位（从高到低）
    static let opacityPresets: [CGFloat] = [1, 0.75, 0.5, 0.25]

    /// 夹到合法范围（非有限值回退 1）
    static func clampedOpacity(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(max(value, opacityRange.lowerBound), opacityRange.upperBound)
    }

    /// 不透明度 → 显示用整数百分比（0.75 → 75）
    static func opacityPercent(_ value: CGFloat) -> Int {
        Int((clampedOpacity(value) * 100).rounded())
    }

    /// 值相等：比较内容（形状 / 颜色 / 线宽 / 不透明度 / 文本装饰），**不比较 id**。
    /// 这样历史栈的「前后相同则忽略」和单测里按内容比较都照常工作，身份另由 id 承担。
    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.shape == rhs.shape
            && lhs.lineWidth == rhs.lineWidth
            && lhs.color.isEqual(rhs.color)
            && lhs.opacity == rhs.opacity
            && lhs.textDecoration == rhs.textDecoration
            && lhs.lineStyle == rhs.lineStyle
    }
}
