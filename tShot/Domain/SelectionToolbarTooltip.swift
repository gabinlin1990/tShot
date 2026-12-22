import Foundation

/// 工具栏悬停说明文案（中/英；纯映射，可单测）。
enum SelectionToolbarTooltip {
    private static let colorNames: [(zh: String, en: String)] = [
        ("红", "Red"), ("黄", "Yellow"), ("绿", "Green"), ("蓝", "Blue"), ("白", "White")
    ]

    /// 工具栏按钮的悬停说明（带快捷键的按钮统一从 `SelectionShortcuts` 取，避免键位文案两处漂移）
    static func tip(for item: SelectionToolbarItem) -> String {
        switch item {
        case .tool(let tool): return SelectionShortcuts.tip(for: .tool(tool))
        case .color(let index):
            let name = colorNames.indices.contains(index) ? colorNames[index] : colorNames[0]
            return L10n.t("颜色：\(name.zh)", "Color: \(name.en)")
        case .customColor: return L10n.t("自定义颜色（色盘）", "Custom color (color wheel)")
        case .font: return L10n.t("字体（点击选择系统字体）", "Font (choose system font)")
        case .mosaicType: return L10n.t("马赛克类型", "Mosaic type")
        case .undo: return SelectionShortcuts.tip(for: .undo)
        case .redo: return SelectionShortcuts.tip(for: .redo)
        case .pin: return SelectionShortcuts.tip(for: .pin)
        case .ocr: return SelectionShortcuts.tip(for: .ocr)
        case .longCapture: return SelectionShortcuts.tip(for: .longCapture)
        case .save: return SelectionShortcuts.tip(for: .save)
        case .confirm: return SelectionShortcuts.tip(for: .confirm)
        }
    }

    /// 属性区大小滑块的悬停说明（按工具区分线宽 / 字号 / 格子大小，带当前值）
    static func sliderTip(kind: AnnotationTool, value: CGFloat) -> String {
        let text = SelectionToolbarPainter.formatLineWidth(value)
        switch kind {
        case .text: return L10n.t("字号：\(text)（拖动调整）", "Font size: \(text) (drag)")
        case .mosaic: return L10n.t("马赛克格子大小：\(text)（拖动调整）", "Mosaic block size: \(text) (drag)")
        default: return L10n.t("线宽：\(text)（拖动调整）", "Line width: \(text) (drag)")
        }
    }
}
