import Cocoa

/// 设置页「?」说明按钮：悬停 tooltip、读屏器朗读、点击弹出气泡，三处显示同一段说明。
/// 系统 `.helpButton` 点击默认交给 Help Viewer 找帮助书（本 App 没有帮助书）→ 点了没反应；
/// 这里接管点击，用 NSPopover 显示说明文本。
final class HelpButton: NSButton {
    /// 气泡正文宽度（不含左右内边距）
    private static let textWidth: CGFloat = 260
    private static let horizontalInset: CGFloat = 14
    private static let verticalInset: CGFloat = 12

    private let popover = NSPopover()
    private let helpLabel = NSTextField(wrappingLabelWithString: "")
    private let popoverContent = HelpPopoverContentView()
    private var helpText: String?

    init(helpText: String?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        bezelStyle = .helpButton
        target = self
        action = #selector(toggleHelpPopover)

        helpLabel.font = NSFont.systemFont(ofSize: 12)
        helpLabel.textColor = .labelColor
        helpLabel.isEditable = false
        helpLabel.isSelectable = false
        popoverContent.label = helpLabel
        popoverContent.addSubview(helpLabel)
        popoverContent.insets = NSEdgeInsets(top: Self.verticalInset, left: Self.horizontalInset,
                                             bottom: Self.verticalInset, right: Self.horizontalInset)

        popover.behavior = .transient
        popover.animates = false
        let controller = NSViewController()
        controller.view = popoverContent
        popover.contentViewController = controller

        setHelp(helpText)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 说明文案（nil / 空 = 无说明：清掉 tooltip 与读屏文案，气泡不弹）
    func setHelp(_ helpText: String?) {
        let trimmed = helpText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.helpText = normalized
        toolTip = normalized
        setAccessibilityLabel(normalized ?? "")
        setAccessibilityHelp(normalized ?? "")
        helpLabel.stringValue = normalized ?? ""
        refreshPopoverSize()
    }

    @objc private func toggleHelpPopover() {
        guard helpText != nil else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }

    /// 按当前文案实测换行高，气泡宽固定、高随文案（中英文各自撑高）
    private func refreshPopoverSize() {
        let font = helpLabel.font ?? NSFont.systemFont(ofSize: 12)
        let bounds = NSRect(x: 0, y: 0, width: Self.textWidth, height: .greatestFiniteMagnitude)
        let textHeight = ceil((helpLabel.stringValue as NSString).boundingRect(
            with: bounds.size,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height)
        popover.contentSize = NSSize(
            width: Self.textWidth + Self.horizontalInset * 2,
            height: textHeight + Self.verticalInset * 2
        )
        popoverContent.needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 切页 / 换语言重建页面时按钮被移出窗口，气泡随宿主一起收起
        if window == nil, popover.isShown {
            popover.performClose(nil)
        }
    }
}

/// 气泡内容容器：标签按内边距铺满，正文从左上角起排
private final class HelpPopoverContentView: NSView {
    var label: NSTextField?
    var insets = NSEdgeInsets()

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        label?.frame = NSRect(
            x: insets.left,
            y: insets.top,
            width: max(bounds.width - insets.left - insets.right, 0),
            height: max(bounds.height - insets.top - insets.bottom, 0)
        )
    }
}
