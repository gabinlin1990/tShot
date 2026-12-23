import Foundation

/// 取色值格式（HEX / RGB / HSL）：选区遮罩按 `C` 复制、放大镜信息行、全局取色热键都按当前格式输出。
/// 纯逻辑（含黑白 / 纯色 / 灰阶 / 四舍五入 / 色相回绕等边界），可单测。
enum ColorValueFormat: String, CaseIterable, Codable {
    /// 大写十六进制，如 `#FF8800`
    case hex
    /// CSS 风格，如 `rgb(255, 136, 0)`
    case rgb
    /// CSS 风格，如 `hsl(32, 100%, 50%)`
    case hsl

    /// 设置窗口下拉 / 诊断信息里的短名
    var shortName: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        }
    }

    /// 设置窗口下拉里的名字（带一个样例，方便一眼看懂）
    var title: String {
        switch self {
        case .hex: return L10n.t("HEX（#FF8800）", "HEX (#FF8800)")
        case .rgb: return L10n.t("RGB（rgb(255, 136, 0)）", "RGB (rgb(255, 136, 0))")
        case .hsl: return L10n.t("HSL（hsl(32, 100%, 50%)）", "HSL (hsl(32, 100%, 50%))")
        }
    }

    // MARK: - 格式化

    /// 按当前格式把一次取样转成剪贴板 / 放大镜里显示的文本
    func string(for sample: ColorMagnifier.Sample) -> String {
        switch self {
        case .hex:
            return ColorMagnifier.hexString(sample)
        case .rgb:
            return ColorValueFormat.rgbString(sample)
        case .hsl:
            return ColorValueFormat.hslString(sample)
        }
    }

    /// `rgb(255, 136, 0)`
    static func rgbString(_ sample: ColorMagnifier.Sample) -> String {
        rgbString(red: sample.red, green: sample.green, blue: sample.blue)
    }

    static func rgbString(red: UInt8, green: UInt8, blue: UInt8) -> String {
        "rgb(\(red), \(green), \(blue))"
    }

    /// `hsl(32, 100%, 50%)`
    static func hslString(_ sample: ColorMagnifier.Sample) -> String {
        let components = hslComponents(sample)
        return "hsl(\(components.hue), \(components.saturation)%, \(components.lightness)%)"
    }

    /// RGB → HSL（h 0...360、s / l 0...100，都四舍五入取整）。
    /// 边界：黑 / 白 / 灰阶（delta = 0）→ 色相 0、饱和度 0；色相进位到 360 时回绕成 0。
    static func hslComponents(_ sample: ColorMagnifier.Sample) -> (hue: Int, saturation: Int, lightness: Int) {
        let red = Double(sample.red) / 255
        let green = Double(sample.green) / 255
        let blue = Double(sample.blue) / 255
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum

        let lightness = (maximum + minimum) / 2
        var hue = 0.0
        var saturation = 0.0
        if delta > 0 {
            saturation = lightness > 0.5 ? delta / (2 - maximum - minimum) : delta / (maximum + minimum)
            if maximum == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue *= 60
            if hue < 0 { hue += 360 }
        }

        let roundedHue = Int(hue.rounded()) % 360   // 359.6 → 360 → 回绕成 0；负数已被上面修正
        let roundedSaturation = min(max(Int((saturation * 100).rounded()), 0), 100)
        let roundedLightness = min(max(Int((lightness * 100).rounded()), 0), 100)
        return (hue: roundedHue, saturation: roundedSaturation, lightness: roundedLightness)
    }
}
