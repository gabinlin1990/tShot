import Cocoa

/// 破坏性操作（删除 / 清空 / 丢弃 / 重置等）的统一视觉入口：
/// - 标准按钮（NSButton）用危险色文字（attributedTitle），绝不当主按钮 / 强调按钮（不设 keyEquivalent、不实底强调）；
/// - 菜单项（NSMenuItem）用危险色 attributedTitle，调用处把它放在分隔线后 / 组末尾；
/// - 确认框走 `AlertPresentation.runDestructiveConfirmation`（取消在前默认、危险项红色 destructive 角色）。
enum DestructiveUI {
    /// 危险色（随外观 / 增强对比度动态解析）
    static var inkColor: NSColor { PanelStyle.destructiveInkColor }

    /// 危险色 attributedString（文字按钮 / 菜单项共用）
    static func attributedTitle(_ title: String, font: NSFont,
                                color: NSColor = DestructiveUI.inkColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: font,
            .foregroundColor: color
        ])
    }

    /// 把标准圆角按钮标成 / 取消危险样式（红色文字，不抢默认 / 强调按钮）。
    /// - Parameters:
    ///   - title: 需要同时改文案时传入（如「恢复默认工具样式」↔「已恢复默认」）；
    ///            不传则沿用按钮当前 `title`。
    static func styleButton(_ button: NSButton, destructive: Bool = true,
                            title: String? = nil, font: NSFont? = nil) {
        let resolvedTitle = title ?? button.title
        let resolvedFont = font ?? button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        if destructive {
            button.attributedTitle = attributedTitle(resolvedTitle, font: resolvedFont)
            button.contentTintColor = inkColor
            button.setAccessibilityLabel(resolvedTitle)
        } else {
            button.attributedTitle = NSAttributedString(string: resolvedTitle)
            button.title = resolvedTitle
            button.contentTintColor = nil
        }
    }

    /// 菜单项标红（NSMenuItem 用 attributedTitle 着色；不做红底实心块，交给系统菜单高亮）。
    static func styleMenuItem(_ item: NSMenuItem, destructive: Bool = true) {
        guard destructive else {
            item.attributedTitle = nil
            return
        }
        let font = (item.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            ?? NSFont.menuFont(ofSize: 0)
        item.attributedTitle = attributedTitle(item.title, font: font)
    }
}
