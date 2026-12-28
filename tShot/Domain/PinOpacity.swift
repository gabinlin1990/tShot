import Foundation
import CoreGraphics

/// 贴图不透明度的纯逻辑：右键菜单预设档位、`[` / `]` 逐级步进、上次值的持久化。
/// 不碰窗口，方便在命令行单测（`scripts/test.sh`）。
///
/// 存的只是「最后一张贴图的不透明度」（`UserDefaults`），新贴出来的贴图沿用它；
/// 贴图本体不跨重启保存（见 README）。
enum PinOpacity {
    /// UserDefaults 里存不透明度的键（0.2 ~ 1.0 的 Double）
    static let defaultsKey = "tShot.pin.opacity"
    /// 菜单预设档位（从高到低显示）
    static let presets: [CGFloat] = [1.0, 0.75, 0.5, 0.25]
    /// 允许的最小不透明度（再淡就看不清贴图了）
    static let minimum: CGFloat = 0.2
    /// 最大不透明度
    static let maximum: CGFloat = 1.0
    /// `[` / `]` 一次调多少
    static let step: CGFloat = 0.1

    /// 夹到 [minimum, maximum]，并抹掉浮点误差（只保留两位小数，正好是百分比整数）
    /// 非有限值（NaN / ±inf）回退成上限 `maximum`（同 `Annotation.clampedOpacity`）
    static func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return maximum }
        let bounded = min(max(value, minimum), maximum)
        return (bounded * 100).rounded() / 100
    }

    /// 按级数加减（正值变不透明，负值变透明），结果夹在 [minimum, maximum]
    static func stepped(from current: CGFloat, levels: Int) -> CGFloat {
        clamped(clamped(current) + CGFloat(levels) * step)
    }

    /// 菜单 / 提示里的百分比文案，例如 "75%"
    static func title(for value: CGFloat) -> String {
        "\(Int((clamped(value) * 100).rounded()))%"
    }

    /// 当前值是否等于某个预设档（抹掉浮点误差后比较）
    static func matches(_ value: CGFloat, preset: CGFloat) -> Bool {
        abs(clamped(value) - clamped(preset)) < 0.005
    }

    /// 读上次用的不透明度；没存过或存坏了 → 1.0（不透明），越界值夹回合法范围
    static func load(from defaults: UserDefaults = .standard) -> CGFloat {
        guard defaults.object(forKey: defaultsKey) != nil else { return maximum }
        let stored = CGFloat(defaults.double(forKey: defaultsKey))
        guard stored > 0 else { return maximum }
        return clamped(stored)
    }

    /// 记住这次的不透明度（写进 UserDefaults）
    static func save(_ value: CGFloat, to defaults: UserDefaults = .standard) {
        defaults.set(Double(clamped(value)), forKey: defaultsKey)
    }

    /// 清掉记忆（设置里恢复默认 / 单测清理用）
    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}
