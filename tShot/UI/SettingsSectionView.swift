import Cocoa

/// 设置窗口里的分区卡片：圆角底 + 顶部小标题；子控件用卡片内坐标（左下原点）摆放。
final class SettingsSectionView: NSView {
    let title: String

    init(frame: NSRect, title: String) {
        self.title = title
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 卡片标题占的顶部高度（子控件从 `bounds.maxY - headerHeight` 往下摆）
    static let headerHeight: CGFloat = 34

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        NSColor.separatorColor.setStroke()
        box.lineWidth = 1
        box.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (title as NSString).draw(at: CGPoint(x: 14, y: bounds.maxY - 14 - 15), withAttributes: attributes)
    }
}
