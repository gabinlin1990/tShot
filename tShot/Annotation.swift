import Cocoa

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
struct Annotation {
    enum Shape {
        case rectangle(CGRect)              // 方框
        case arrow(from: CGPoint, to: CGPoint)  // 箭头：尾 → 尖
    }

    var shape: Shape
    var color: NSColor
    var lineWidth: CGFloat
}
