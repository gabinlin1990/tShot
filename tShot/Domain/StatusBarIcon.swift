import Cocoa

/// 状态栏主图标：App logo 的单色（灰色 / template）版本 —— 四个圆角取景角 + 中央圆点，
/// 与 App 图标同一套造型，去掉了深色底和红点颜色。
/// 做成 template 图（isTemplate = true）：浅色菜单栏显示深灰、深色菜单栏显示浅白，自动适配系统外观。
enum StatusBarIcon {
    /// 18×18 pt（菜单栏标准高度）
    static let image: NSImage = makeImage(size: NSSize(width: 18, height: 18))

    static func makeImage(size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            // template 图只看 alpha 形状：用纯黑画，系统负责按菜单栏外观着色
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let side = min(rect.width, rect.height)
            let inset = side / 9.0            // 四周留白 ≈ 2pt @18
            let box = rect.insetBy(dx: inset, dy: inset)
            let strokeWidth = side * 0.10     // 线宽 ≈ 1.8pt @18
            let armLength = side * 0.28       // 取景角短边 ≈ 5pt @18

            let path = NSBezierPath()
            path.lineWidth = strokeWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round

            // 四个取景角（短折线，圆头圆角）
            // 左上
            path.move(to: CGPoint(x: box.minX, y: box.maxY - armLength))
            path.line(to: CGPoint(x: box.minX, y: box.maxY))
            path.line(to: CGPoint(x: box.minX + armLength, y: box.maxY))
            // 右上
            path.move(to: CGPoint(x: box.maxX - armLength, y: box.maxY))
            path.line(to: CGPoint(x: box.maxX, y: box.maxY))
            path.line(to: CGPoint(x: box.maxX, y: box.maxY - armLength))
            // 左下
            path.move(to: CGPoint(x: box.minX, y: box.minY + armLength))
            path.line(to: CGPoint(x: box.minX, y: box.minY))
            path.line(to: CGPoint(x: box.minX + armLength, y: box.minY))
            // 右下
            path.move(to: CGPoint(x: box.maxX - armLength, y: box.minY))
            path.line(to: CGPoint(x: box.maxX, y: box.minY))
            path.line(to: CGPoint(x: box.maxX, y: box.minY + armLength))
            path.stroke()

            // 中央圆点（logo 里的红点 → 单色版保留成圆点）
            let dotRadius = side * 0.155
            let dot = NSBezierPath(ovalIn: CGRect(x: rect.midX - dotRadius, y: rect.midY - dotRadius,
                                                  width: dotRadius * 2, height: dotRadius * 2))
            dot.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
