import Cocoa

/// 设置页里的一个分区：极简平铺风——顶部小标题 + 细分隔线，不画卡片底。
/// 子控件用分区内坐标（左下原点）摆放；内容放在分隔线下方。
final class SettingsSectionView: NSView {
    let title: String

    init(frame: NSRect, title: String) {
        self.title = title
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 分区标题区域高度（顶部 30pt 留给标题 + 分隔线）；事实源在 `SettingsFormLayout`
    static let headerHeight: CGFloat = SettingsFormLayout.sectionHeaderHeight

    override func draw(_ dirtyRect: NSRect) {
        // 标题：小号半粗、略加字距，像配置文件里的分区注释
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.5
        ]
        (title as NSString).draw(at: CGPoint(x: 0, y: bounds.maxY - 20), withAttributes: attributes)

        // 细分级分隔线（比卡片边框更克制）+ 左端短 accent 强调线
        let lineY = bounds.maxY - Self.headerHeight
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: lineY, width: bounds.width, height: 1).fill()
        let accent = NSBezierPath(roundedRect: NSRect(x: 0, y: lineY - 1, width: 18, height: 2),
                                  xRadius: 1, yRadius: 1)
        NSColor.controlAccentColor.withAlphaComponent(0.75).setFill()
        accent.fill()
    }
}
