import Cocoa
import QuartzCore

/// 选区数值精确输入的内联面板：一行四个「标签 + 输入框」（宽 / 高 / X / Y，像素）。
/// 几何与取值全部来自 Domain（`SelectionNumericEditLayout` / `SelectionNumericEdit`），
/// 这里只负责画面板底 + 标签，并托管四个 `NSTextField` 的焦点与键盘分发：
/// - Tab / Shift+Tab：下一个 / 上一个字段（循环）；
/// - 回车：应用（交给 owner 解析，非法输入由 owner 还原）；
/// - Esc：取消。
final class SelectionNumericEditorView: NSView, NSTextFieldDelegate {
    /// 回车应用：参数 = 四个字段的当前文本（按 宽 / 高 / X / Y 顺序）
    var onApply: (([String]) -> Void)?
    /// Esc 取消
    var onCancel: (() -> Void)?

    let layout: SelectionNumericEditLayout
    private var fields: [SelectionNumericEdit.Field: NSTextField] = [:]
    /// 当前提亮的字段（换深浅外观时重刷底色 / 文字色用）
    private var activeField: SelectionNumericEdit.Field?

    init(layout: SelectionNumericEditLayout, values: SelectionNumericEdit.Values) {
        self.layout = layout
        super.init(frame: layout.panel)
        wantsLayer = true

        for item in layout.items {
            let field = NSTextField(frame: localRect(item.fieldRect).integral)
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = false
            field.textColor = PanelStyle.currentPalette.textPrimary
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            field.alignment = .right
            field.focusRingType = .none
            field.isEditable = true
            field.isSelectable = true
            field.cell?.isScrollable = true
            field.cell?.wraps = false
            field.wantsLayer = true
            field.layer?.backgroundColor = PanelStyle.currentPalette.buttonFillColor.cgColor
            field.layer?.cornerRadius = 3
            field.stringValue = String(values[item.field])
            field.delegate = self
            field.setAccessibilityLabel(item.field.label)
            addSubview(field)
            fields[item.field] = field
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 视图坐标（= 面板坐标）→ 面板内部坐标
    private func localRect(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -layout.panel.minX, dy: -layout.panel.minY)
    }

    // MARK: - 取值 / 焦点

    /// 四个字段当前文本（宽 / 高 / X / Y）：正在编辑的字段从 field editor 取（`stringValue` 未必已同步）
    func texts() -> [String] {
        SelectionNumericEdit.Field.allCases.map { field in
            guard let control = fields[field] else { return "" }
            if let editor = control.currentEditor() { return editor.string }
            return control.stringValue
        }
    }

    /// 把焦点放到某个字段并全选（打开时默认落在「宽」上，Tab 循环也走这里）
    func focus(_ field: SelectionNumericEdit.Field) {
        guard let control = fields[field] else { return }
        window?.makeFirstResponder(control)
        highlightActiveField(field)
        control.currentEditor()?.selectAll(nil)
    }

    /// 把某个字段还原成给定值并把焦点放回去（非法输入时用）
    func restore(_ value: Int, at field: SelectionNumericEdit.Field) {
        guard let control = fields[field] else { return }
        window?.makeFirstResponder(control)
        let text = String(value)
        control.stringValue = text
        control.currentEditor()?.string = text
        control.currentEditor()?.selectAll(nil)
    }

    /// 点在面板空白 / 标签上：吞掉（不穿透到遮罩重新拉选区，也不打断正在编辑的输入框）
    override func mouseDown(with event: NSEvent) {
    }

    /// 当前正在编辑的字段提亮底色（焦点看得见），其余恢复常态
    private func highlightActiveField(_ field: SelectionNumericEdit.Field) {
        activeField = field
        applyFieldColors()
    }

    /// 按当前调色板刷输入框底色 / 文字色（深浅外观切换时也走这里）
    private func applyFieldColors() {
        let palette = PanelStyle.currentPalette
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, control) in fields {
            let active = key == activeField
            control.textColor = palette.textPrimary
            control.layer?.backgroundColor = (active ? palette.buttonHoverFillColor : palette.buttonFillColor).cgColor
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFieldColors()
        needsDisplay = true
    }

    /// 直接点某个输入框（没走 Tab）时也同步焦点高亮
    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let control = obj.object as? NSControl, let field = field(for: control) else { return }
        highlightActiveField(field)
    }

    private func field(for control: NSControl) -> SelectionNumericEdit.Field? {
        fields.first { $0.value === control }?.key
    }

    private func focusNeighbor(of field: SelectionNumericEdit.Field, step: Int) {
        let all = SelectionNumericEdit.Field.allCases
        let count = all.count
        guard count > 0 else { return }
        let index = ((field.rawValue + step) % count + count) % count
        focus(all[index])
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        // 焦点落在面板本身（没在输入框里）时的兜底：Esc 取消 / 回车应用
        switch SelectionNumericEdit.editKey(charactersIgnoringModifiers: event.charactersIgnoringModifiers) {
        case .cancel:
            onCancel?()
            return
        case .apply:
            onApply?(texts())
            return
        case nil:
            super.keyDown(with: event)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let current = field(for: control) else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            focusNeighbor(of: current, step: 1)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            focusNeighbor(of: current, step: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onApply?(texts())
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    // MARK: - 绘制（面板底 + 标签；输入框是子视图自己画）

    override func draw(_ dirtyRect: NSRect) {
        PanelStyle.fillPanel(in: bounds, cornerRadius: 7)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: PanelStyle.currentPalette.textSecondary
        ]
        for item in layout.items {
            let rect = localRect(item.labelRect)
            let label = item.field.label as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: CGPoint(x: rect.minX, y: rect.midY - size.height / 2),
                       withAttributes: attributes)
        }
    }
}
