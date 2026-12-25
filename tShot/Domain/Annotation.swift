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

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
/// lineWidth 的含义随形态而定：方框/椭圆/箭头/直线/画笔 = 线宽；文本 = 字号；打码 = 格子大小 / 模糊半径。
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

    /// 值相等：比较内容（形状 / 颜色 / 线宽），**不比较 id**。
    /// 这样历史栈的「前后相同则忽略」和单测里按内容比较都照常工作，身份另由 id 承担。
    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.shape == rhs.shape
            && lhs.lineWidth == rhs.lineWidth
            && lhs.color.isEqual(rhs.color)
    }
}
