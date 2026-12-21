import Foundation

/// 工具栏悬停说明文案（中/英；纯映射，可单测）。
enum SelectionToolbarTooltip {
    private static let colorNames: [(zh: String, en: String)] = [
        ("红", "Red"), ("黄", "Yellow"), ("绿", "Green"), ("蓝", "Blue"), ("白", "White")
    ]

    /// 工具栏按钮的悬停说明
    static func tip(for item: SelectionToolbarItem) -> String {
        switch item {
        case .tool(.rectangle): return L10n.t("方框", "Rectangle")
        case .tool(.arrow): return L10n.t("箭头", "Arrow")
        case .tool(.brush): return L10n.t("画笔", "Brush")
        case .tool(.text): return L10n.t("文本", "Text")
        case .tool(.mosaic): return L10n.t("马赛克", "Mosaic")
        case .color(let index):
            let name = colorNames.indices.contains(index) ? colorNames[index] : colorNames[0]
            return L10n.t("颜色：\(name.zh)", "Color: \(name.en)")
        case .customColor: return L10n.t("自定义颜色（色盘）", "Custom color (color wheel)")
        case .font: return L10n.t("字体（点击选择系统字体）", "Font (choose system font)")
        case .mosaicType: return L10n.t("马赛克类型", "Mosaic type")
        case .undo: return L10n.t("撤销 (⌘Z)", "Undo (⌘Z)")
        case .redo: return L10n.t("重做 (⇧⌘Z)", "Redo (⇧⌘Z)")
        case .pin: return L10n.t("贴图（钉在屏幕上）", "Pin to screen")
        case .ocr: return L10n.t("识别选区内文字 (t)", "Recognize text in selection (t)")
        case .longCapture: return L10n.t("长截图（滚动拼接）", "Scrolling capture (scroll & stitch)")
        case .save: return L10n.t("保存为 PNG…", "Save as PNG…")
        case .confirm: return L10n.t("确认（回车）", "Confirm (Return)")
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
