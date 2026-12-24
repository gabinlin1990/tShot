import CoreGraphics

/// 内置色盘（HSV）当前取值（纯值类型，CoreGraphics 就够，有单测）。
///
/// 收拢原本散在 `SelectionView` 上的三个存储属性（`pickerHue` / `pickerSaturation` / `pickerValue`）：
/// 拖色轮改色相+饱和度、拖明度条改明度、VoiceOver 按通道步进、取色时换算成 sRGB。
/// 注意 `NSColor` 的反推（当前颜色 → HSV）仍留在视图里（`openPicker`），这里只存算好的数值。
/// 色盘的**开合状态**不在这里（在 `AnnotationSession.isPickerOpen`）。
struct ColorPickerState: Equatable {
    /// 色相 0..1（0 = 红，逆时针增大）
    var hue: CGFloat = ColorPickerState.defaultHue
    /// 饱和度 0..1
    var saturation: CGFloat = ColorPickerState.defaultSaturation
    /// 明度 0..1
    var value: CGFloat = ColorPickerState.defaultValue

    /// 默认色相 / 饱和度 / 明度（与重构前 `SelectionView` 三个字段的初值一致）
    static let defaultHue: CGFloat = 0
    static let defaultSaturation: CGFloat = 0.85
    static let defaultValue: CGFloat = 1

    init(hue: CGFloat = ColorPickerState.defaultHue,
         saturation: CGFloat = ColorPickerState.defaultSaturation,
         value: CGFloat = ColorPickerState.defaultValue) {
        self.hue = hue
        self.saturation = saturation
        self.value = value
    }

    /// 从已经算好的 h / s / v 填入（`openPicker` 从当前颜色反推色盘的起点）
    mutating func set(hue: CGFloat, saturation: CGFloat, value: CGFloat) {
        self.hue = hue
        self.saturation = saturation
        self.value = value
    }

    /// 拖色相-饱和度圆盘：盘上的点 →（色相, 饱和度），点在圆外按圆周算（饱和度夹在 1）
    mutating func dragWheel(to point: CGPoint, center: CGPoint, radius: CGFloat) {
        let hs = AnnotationGeometry.hueSaturation(inWheelAt: point, center: center, radius: radius)
        hue = hs.hue
        saturation = hs.saturation
    }

    /// 拖明度条：条上的点 → 明度（底部 0，顶部 1，超出夹紧）
    mutating func dragValueBar(to point: CGPoint, in rect: CGRect) {
        value = AnnotationGeometry.brightness(inValueBarAt: point, rect: rect)
    }

    /// 当前 HSV → sRGB 分量（各 0..1）
    var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
        AnnotationGeometry.rgbFromHSV(h: hue, s: saturation, v: value)
    }

    /// VoiceOver 增减一档（增 = +1，减 = -1）：只有 `channel` 对应的那个字段动，
    /// 步进与夹取沿用 `AccessibilityItems.steppedChannelValue`（一档 5%，夹在 0...1，按 0.01 取整）。
    mutating func step(_ channel: PickerChannel, bySteps steps: Int) {
        switch channel {
        case .hue:
            hue = AccessibilityItems.steppedChannelValue(current: hue, steps: steps)
        case .saturation:
            saturation = AccessibilityItems.steppedChannelValue(current: saturation, steps: steps)
        case .brightness:
            value = AccessibilityItems.steppedChannelValue(current: value, steps: steps)
        }
    }
}
