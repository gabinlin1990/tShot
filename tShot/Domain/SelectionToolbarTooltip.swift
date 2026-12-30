import Foundation

/// 工具栏悬停说明文案（各界面语言；纯映射，可单测）。
enum SelectionToolbarTooltip {
    private static let colorCount = 5

    /// 工具栏按钮的完整悬停说明（带快捷键的按钮统一从 `SelectionShortcuts` 取：
    /// 标题 + 当前快捷键 + 国际化动作描述；确认按钮跟随当前「确认动作」设置）
    static func tip(for item: SelectionToolbarItem, confirmAction: ConfirmAction = .copy) -> String {
        switch item {
        case .tool(let tool): return SelectionShortcuts.tip(for: .tool(tool))
        case .color(let index):
            return L10n.t("颜色：%@", "Color: %@", colorName(index))
        case .customColor: return L10n.t("自定义颜色（色盘）", "Custom color (color wheel)")
        case .font: return L10n.t("字体（点击选择系统字体）", "Font (choose system font)")
        case .mosaicType: return L10n.t("打码类型", "Redaction type")
        case .opacity: return L10n.t("不透明度（点击选择 100% / 75% / 50% / 25%）",
                                     "Opacity (choose 100% / 75% / 50% / 25%)")
        case .textBackground: return L10n.t("文本背景（点击开关）", "Text background (click to toggle)")
        case .textBorder: return L10n.t("文本边框（点击开关）", "Text border (click to toggle)")
        case .textShadow: return L10n.t("文本阴影（点击开关）", "Text shadow (click to toggle)")
        case .lineDash: return L10n.t("线型（点击选择实线 / 虚线 / 点线）",
                                      "Line style (choose solid / dashed / dotted)")
        case .arrowHead: return L10n.t("箭头方向（点击切换单向 / 双向）",
                                       "Arrow ends (click to toggle single / double)")
        case .measureToggle: return L10n.t("标尺（点击开关：开启后拉出的线两端带刻度，并实时显示像素长度）",
                                           "Ruler (click to toggle: lines get end ticks and a live pixel length label)")
        case .undo: return SelectionShortcuts.tip(for: .undo)
        case .redo: return SelectionShortcuts.tip(for: .redo)
        case .pin: return SelectionShortcuts.tip(for: .pin)
        case .ocr: return SelectionShortcuts.tip(for: .ocr)
        case .liveText: return SelectionShortcuts.tip(for: .liveText)
        case .longCapture: return SelectionShortcuts.tip(for: .longCapture)
        case .watermark: return L10n.t("水印（点击设置文字 / 图片水印）",
                                       "Watermark (set a text / image watermark)")
        case .save: return SelectionShortcuts.tip(for: .save)
        case .confirm: return SelectionShortcuts.tip(for: .confirm, confirmAction: confirmAction)
        }
    }

    /// 无障碍标签用的简洁版：「标题 (快捷键)」，不带动作描述
    static func label(for item: SelectionToolbarItem, confirmAction: ConfirmAction = .copy) -> String {
        switch item {
        case .tool(let tool): return SelectionShortcuts.label(for: .tool(tool))
        case .color(let index):
            return L10n.t("颜色：%@", "Color: %@", colorName(index))
        case .customColor: return L10n.t("自定义颜色（色盘）", "Custom color (color wheel)")
        case .font: return L10n.t("字体（点击选择系统字体）", "Font (choose system font)")
        case .mosaicType: return L10n.t("打码类型", "Redaction type")
        case .opacity: return L10n.t("不透明度", "Opacity")
        case .textBackground: return L10n.t("文本背景", "Text background")
        case .textBorder: return L10n.t("文本边框", "Text border")
        case .textShadow: return L10n.t("文本阴影", "Text shadow")
        case .lineDash: return L10n.t("线型", "Line style")
        case .arrowHead: return L10n.t("箭头方向", "Arrow ends")
        case .measureToggle: return MeasureAnnotation.switchTitle
        case .undo: return SelectionShortcuts.label(for: .undo)
        case .redo: return SelectionShortcuts.label(for: .redo)
        case .pin: return SelectionShortcuts.label(for: .pin)
        case .ocr: return SelectionShortcuts.label(for: .ocr)
        case .liveText: return SelectionShortcuts.label(for: .liveText)
        case .longCapture: return SelectionShortcuts.label(for: .longCapture)
        case .watermark: return L10n.t("水印", "Watermark")
        case .save: return SelectionShortcuts.label(for: .save)
        case .confirm: return SelectionShortcuts.label(for: .confirm, confirmAction: confirmAction)
        }
    }

    private static func colorName(_ index: Int) -> String {
        let safeIndex = (0..<colorCount).contains(index) ? index : 0
        switch safeIndex {
        case 0: return L10n.t("红", "Red")
        case 1: return L10n.t("黄", "Yellow")
        case 2: return L10n.t("绿", "Green")
        case 3: return L10n.t("蓝", "Blue")
        default: return L10n.t("白", "White")
        }
    }

    /// 属性区大小滑块的悬停说明（按工具 / 打码样式区分线宽 / 字号 / 格子大小 / 模糊半径，带当前值）
    static func sliderTip(kind: AnnotationTool, redactionStyle: RedactionStyle = .mosaic,
                          value: CGFloat) -> String {
        let text = SelectionToolbarPainter.formatLineWidth(value)
        switch kind {
        case .text: return L10n.t("字号：%@（拖动调整）", "Font size: %@ (drag)", text)
        case .mosaic:
            switch redactionStyle {
            case .gaussianBlur:
                return L10n.t("模糊半径：%@（拖动调整）", "Blur radius: %@ (drag)", text)
            case .solidFill:
                return L10n.t("大小：%@（拖动调整）", "Size: %@ (drag)", text)
            case .mosaic:
                return L10n.t("马赛克格子大小：%@（拖动调整）", "Mosaic block size: %@ (drag)", text)
            }
        case .highlighter: return L10n.t("高亮粗细：%@（拖动调整）", "Highlighter width: %@ (drag)", text)
        case .eraser: return L10n.t("橡皮大小：%@（拖动调整）", "Eraser size: %@ (drag)", text)
        case .step: return L10n.t("序号大小：%@（拖动调整）", "Step size: %@ (drag)", text)
        default: return L10n.t("线宽：%@（拖动调整）", "Line width: %@ (drag)", text)
        }
    }
}
