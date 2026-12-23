import Cocoa

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
/// lineWidth 的含义随形态而定：方框/椭圆/箭头/直线/画笔 = 线宽；文本 = 字号；马赛克 = 格子大小。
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
        case mosaic(rect: CGRect)                                // 马赛克（格子大小用 lineWidth）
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
