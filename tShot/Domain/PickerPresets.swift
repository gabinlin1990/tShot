import Cocoa

/// 色盘里一排多彩预设色块（纯常量表，12 个）：点一下套用该色并收起色盘（进撤销栈、按现有
/// 「上一色 / 常用色」规则计入 —— 走与常用色色块同一条 `applyColor` + `didPickPreset` 路径）。
/// 颜色是固定 sRGB 常量，不跟系统主题变：浅 / 深色面板上都用同一套色（描边自适应见 `contrastTint`）。
enum PickerPresetPalette {
    struct Entry: Equatable {
        let nameZhHans: String
        let nameEn: String
        let color: NSColor

        /// 当前界面语言下的名字（无障碍朗读 / 悬停说明用）
        var name: String { L10n.t(nameZhHans, nameEn) }
    }

    /// 12 个预设色：按色相从暖到冷排，末尾棕 / 灰两个中性色
    static let entries: [Entry] = [
        Entry(nameZhHans: "红", nameEn: "Red",
              color: NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)),
        Entry(nameZhHans: "橙", nameEn: "Orange",
              color: NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1)),
        Entry(nameZhHans: "黄", nameEn: "Yellow",
              color: NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1)),
        Entry(nameZhHans: "绿", nameEn: "Green",
              color: NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)),
        Entry(nameZhHans: "青", nameEn: "Teal",
              color: NSColor(srgbRed: 0.12, green: 0.70, blue: 0.68, alpha: 1)),
        Entry(nameZhHans: "天蓝", nameEn: "Sky",
              color: NSColor(srgbRed: 0.20, green: 0.68, blue: 0.95, alpha: 1)),
        Entry(nameZhHans: "蓝", nameEn: "Blue",
              color: NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)),
        Entry(nameZhHans: "靛蓝", nameEn: "Indigo",
              color: NSColor(srgbRed: 0.35, green: 0.34, blue: 0.84, alpha: 1)),
        Entry(nameZhHans: "紫", nameEn: "Purple",
              color: NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1)),
        Entry(nameZhHans: "粉", nameEn: "Pink",
              color: NSColor(srgbRed: 1.00, green: 0.18, blue: 0.33, alpha: 1)),
        Entry(nameZhHans: "棕", nameEn: "Brown",
              color: NSColor(srgbRed: 0.64, green: 0.52, blue: 0.37, alpha: 1)),
        Entry(nameZhHans: "灰", nameEn: "Gray",
              color: NSColor(srgbRed: 0.56, green: 0.56, blue: 0.58, alpha: 1))
    ]

    static var colors: [NSColor] { entries.map(\.color) }
    static var count: Int { entries.count }

    /// 越界返回 nil（命中 / 无障碍 / 套色都先过这一关）
    static func color(at index: Int) -> NSColor? {
        entries.indices.contains(index) ? entries[index].color : nil
    }

    static func name(at index: Int) -> String? {
        entries.indices.contains(index) ? entries[index].name : nil
    }
}

/// 选区浮层（工具栏 / 色盘）的强调色与自适应描边常量。
/// 选中圈 / 焦点环统一用面板主题强调色（墨青，与 `PanelStyle` 同一支色）：绘制侧按深 / 浅取
/// `palette.accentInkColor`（浅色深墨青 #0B6E65、深色薄荷青 #5FDCCC），旁边再用半透明中性描边托底，
/// 保证白 / 浅色块在浅色底上也有边界。
enum SelectionAccentColor {
    /// 主题强调色实底（= 浅色面板的墨青强调色 `PanelStyle.themeAccentColor`，不随深浅色切换）
    static let accent = PanelStyle.themeAccentColor
    /// 选中圈线宽（Increase Contrast 时用 `contrastRingWidth`）
    static let ringWidth: CGFloat = 2
    static let contrastRingWidth: CGFloat = 2.5
    /// 色块通用半透明中性描边（白 / 浅色块在浅色面板上也看得出边界）
    static let neutralOutline = NSColor(calibratedWhite: 0.5, alpha: 0.55)
    static let neutralOutlineWidth: CGFloat = 0.75

    /// 工具栏颜色按钮彩虹环的分段数（色相 0...1 等分）
    static let rainbowSegmentCount = 48

    /// 彩虹环第 `index` 段的颜色：色相等分，饱和 / 明度固定（复用 `AnnotationGeometry.rgbFromHSV`，不引新框架）
    static func rainbowColor(at index: Int) -> NSColor {
        let count = max(rainbowSegmentCount, 1)
        let hue = CGFloat(((index % count) + count) % count) / CGFloat(count)
        let rgb = AnnotationGeometry.rgbFromHSV(h: hue, s: 0.82, v: 1)
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
    }

    /// 色块上的前景（「＋」/ 勾）自适应颜色：亮色块用深墨、暗色块用白（按相对亮度判断）
    static func contrastTint(for color: NSColor) -> NSColor {
        let converted = color.usingColorSpace(.sRGB) ?? color
        let luminance = 0.2126 * converted.redComponent + 0.7152 * converted.greenComponent
            + 0.0722 * converted.blueComponent
        return luminance > 0.58 ? NSColor(calibratedWhite: 0, alpha: 0.82) : NSColor(calibratedWhite: 1, alpha: 0.92)
    }
}
