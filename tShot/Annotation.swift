import Cocoa

/// 一个方框标注（rect 使用与选区相同的视图坐标系，左下原点，单位点）
struct Annotation {
    var rect: CGRect
    var color: NSColor
    var lineWidth: CGFloat
}
