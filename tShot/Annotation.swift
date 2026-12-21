import Cocoa

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
struct Annotation: Equatable {
    enum Shape: Equatable {
        case rectangle(CGRect)              // 方框
        case arrow(from: CGPoint, to: CGPoint)  // 箭头：尾 → 尖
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
