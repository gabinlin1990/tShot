import CoreGraphics
import CoreText
import Foundation

/// 一次按键显示条目的纯数据（不含 AppKit 类型，可单测）。
struct KeystrokeEntry: Codable, Equatable, Sendable {
    /// 已经拼好的显示文字，例如 "⌘ C"、"Space"、"⇧ A"
    var label: String
    /// 按下时刻（用于淡出 / 过期）
    var timestamp: Date
}

/// 录制中「键盘按键显示」的纯逻辑：虚拟键码 → 键名、修饰键前缀、显示时长与淡出。
enum KeystrokeFormatter {
    /// 按键在画面里停留的总时长（秒），最后 `fadeDuration` 秒线性淡出
    static let displayDuration: TimeInterval = 2.4
    /// 淡出时长（秒）
    static let fadeDuration: TimeInterval = 0.45
    /// 同一时刻最多同时显示的按键数（更早的被挤掉）
    static let maxVisible = 4

    /// 修饰键位（与 NSEvent.ModifierFlags 的 rawValue 对齐，纯逻辑不 import AppKit 也能单测）
    struct Modifiers: OptionSet, Equatable {
        let rawValue: UInt
        static let shift = Modifiers(rawValue: 1 << 17)
        static let control = Modifiers(rawValue: 1 << 18)
        static let option = Modifiers(rawValue: 1 << 19)
        static let command = Modifiers(rawValue: 1 << 20)

        /// 展示顺序固定：⌃ ⇧ ⌥ ⌘
        var symbols: String {
            var text = ""
            if contains(.control) { text += "⌃" }
            if contains(.shift) { text += "⇧" }
            if contains(.option) { text += "⌥" }
            if contains(.command) { text += "⌘" }
            return text
        }
    }

    /// 特殊键码 → 键名（美式布局通用；其它键走字符）
    private static let specialKeys: [UInt16: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]

    /// 把一次 keyDown 转成要显示的文字；不显示的键（纯修饰键等）返回 nil。
    /// - Parameters:
    ///   - keyCode: 虚拟键码（NSEvent.keyCode）
    ///   - characters: 不带修饰键的字符（NSEvent.charactersIgnoringModifiers）
    ///   - modifierRaw: NSEvent.ModifierFlags.rawValue
    static func label(keyCode: UInt16, characters: String?, modifierRaw: UInt) -> String? {
        // 纯修饰键本身不显示（60...63 右侧修饰键也没字符）
        if [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode) { return nil }
        let modifiers = Modifiers(rawValue: modifierRaw)
        let key: String
        if let special = specialKeys[keyCode] {
            key = special
        } else if let characters, !characters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            key = characters.count == 1 ? characters.uppercased() : characters
        } else {
            key = "#\(keyCode)"
        }
        let prefix = modifiers.symbols
        return prefix.isEmpty ? key : "\(prefix) \(key)"
    }

    /// 条目当前不透明度：停留期内 1，最后 fadeDuration 秒线性降到 0，过期 0
    static func opacity(age: TimeInterval) -> CGFloat {
        guard age >= 0, age < displayDuration else { return 0 }
        let fadeStart = displayDuration - fadeDuration
        if age <= fadeStart { return 1 }
        return max(0, CGFloat((displayDuration - age) / fadeDuration))
    }

    /// 从已按时间升序排好的条目里挑出当前可见的（未过期、最多 maxVisible 条），老的在前
    static func visibleEntries(_ entries: [KeystrokeEntry], now: Date) -> [KeystrokeEntry] {
        let alive = entries.filter { entry in
            let age = now.timeIntervalSince(entry.timestamp)
            return age >= 0 && age < displayDuration
        }
        return Array(alive.suffix(maxVisible))
    }
}
