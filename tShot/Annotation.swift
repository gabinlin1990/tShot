import Cocoa

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
/// lineWidth 的含义随形态而定：方框/箭头/画笔 = 线宽；文本 = 字号；马赛克 = 格子大小。
struct Annotation: Equatable {
    enum Shape: Equatable {
        case rectangle(CGRect)                                    // 方框
        case arrow(from: CGPoint, to: CGPoint)                   // 箭头：尾 → 尖
        case brush(points: [CGPoint])                            // 画笔：一串折线点
        case text(rect: CGRect, text: String, fontFamily: String) // 文本框（字号用 lineWidth）
        case mosaic(rect: CGRect)                                // 马赛克（格子大小用 lineWidth）
    }

    var shape: Shape
    var color: NSColor
    var lineWidth: CGFloat

    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.shape == rhs.shape
            && lhs.lineWidth == rhs.lineWidth
            && lhs.color.isEqual(rhs.color)
    }
}
