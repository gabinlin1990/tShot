import Cocoa
import Carbon.HIToolbox

/// 全局热键配置：Carbon 键码 + 修饰键（cmdKey/optionKey/controlKey/shiftKey）。
/// 负责：默认值、UserDefaults 持久化、显示字符串（⌥⌘A）、菜单 keyEquivalent 换算、从 NSEvent 录制。
/// 快捷键槽位各自独立、各自持久化：
/// 截图（⌥⌘A）、全屏截图（⌥⌘F）、窗口截图（⌥⌘W）、录屏（⌥⌘R）、
/// 全屏录屏（⌥⇧⌘R）、窗口录屏（⌥⇧⌘W）、贴图（⌥⌘P）、历史截图（⌥⌘H）、文字识别 OCR（⌥⌘O）、取色（⌥⌘C）
enum HotKeySlot: String, CaseIterable {
    case capture
    case fullScreen
    case window
    case recording
    case fullScreenRecording
    case windowRecording
    case pin
    case history
    case ocr
    case colorPicker

    var defaultConfig: HotKeyConfig {
        switch self {
        case .capture: return .defaultValue
        case .fullScreen: return .fullScreenDefaultValue
        case .window: return .windowDefaultValue
        case .recording: return .recordingDefaultValue
        case .fullScreenRecording: return .fullScreenRecordingDefaultValue
        case .windowRecording: return .windowRecordingDefaultValue
        case .pin: return .pinDefaultValue
        case .history: return .historyDefaultValue
        case .ocr: return .ocrDefaultValue
        case .colorPicker: return .colorPickerDefaultValue
        }
    }
}

struct HotKeyConfig: Equatable, Codable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// 截图默认 ⌥⌘A
    static let defaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | cmdKey))
    /// 全屏截图默认 ⌥⌘F（截鼠标所在屏幕整屏）
    static let fullScreenDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(optionKey | cmdKey))
    /// 窗口截图默认 ⌥⌘W（截鼠标下最前面的普通窗口）
    static let windowDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(optionKey | cmdKey))
    /// 录屏默认 ⌥⌘R
    static let recordingDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey | cmdKey))
    /// 全屏录屏默认 ⌥⇧⌘R（直接录鼠标所在屏整屏，不进选区遮罩）
    static let fullScreenRecordingDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_R),
                                                             modifiers: UInt32(optionKey | shiftKey | cmdKey))
    /// 窗口录屏默认 ⌥⇧⌘W（直接录鼠标下最前面的可见普通窗口，不进选区遮罩）
    static let windowRecordingDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_W),
                                                          modifiers: UInt32(optionKey | shiftKey | cmdKey))
    /// 贴图默认 ⌥⌘P（把最近一张暂存截图贴到屏幕上）
    static let pinDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(optionKey | cmdKey))
    /// 历史截图默认 ⌥⌘H（打开历史截图选择窗口）
    static let historyDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey | cmdKey))
    /// 文字识别默认 ⌥⌘O（进入选区并自动识别）
    static let ocrDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(optionKey | cmdKey))
    /// 取色默认 ⌥⌘C（全局取色：冻结鼠标所在屏，单击复制颜色，Esc 取消）
    static let colorPickerDefaultValue = HotKeyConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey | cmdKey))

    private static func defaultsKeys(for slot: HotKeySlot) -> (keyCode: String, modifiers: String) {
        switch slot {
        case .capture:
            return ("tShot.hotKey.keyCode", "tShot.hotKey.modifiers")      // 沿用旧 key，老配置不丢
        case .fullScreen:
            return ("tShot.hotKey.fullScreen.keyCode", "tShot.hotKey.fullScreen.modifiers")
        case .window:
            return ("tShot.hotKey.window.keyCode", "tShot.hotKey.window.modifiers")
        case .recording:
            return ("tShot.hotKey.recording.keyCode", "tShot.hotKey.recording.modifiers")
        case .fullScreenRecording:
            return ("tShot.hotKey.fullScreenRecording.keyCode", "tShot.hotKey.fullScreenRecording.modifiers")
        case .windowRecording:
            return ("tShot.hotKey.windowRecording.keyCode", "tShot.hotKey.windowRecording.modifiers")
        case .pin:
            return ("tShot.hotKey.pin.keyCode", "tShot.hotKey.pin.modifiers")
        case .history:
            return ("tShot.hotKey.history.keyCode", "tShot.hotKey.history.modifiers")
        case .ocr:
            return ("tShot.hotKey.ocr.keyCode", "tShot.hotKey.ocr.modifiers")
        case .colorPicker:
            return ("tShot.hotKey.colorPicker.keyCode", "tShot.hotKey.colorPicker.modifiers")
        }
    }

    // MARK: - 持久化

    static func load(slot: HotKeySlot = .capture) -> HotKeyConfig {
        let defaults = UserDefaults.standard
        let keys = defaultsKeys(for: slot)
        guard defaults.object(forKey: keys.keyCode) != nil else { return slot.defaultConfig }
        let config = HotKeyConfig(
            keyCode: UInt32(defaults.integer(forKey: keys.keyCode)),
            modifiers: UInt32(defaults.integer(forKey: keys.modifiers))
        )
        return config.isValid ? config : slot.defaultConfig
    }

    func save(slot: HotKeySlot = .capture) {
        let defaults = UserDefaults.standard
        let keys = Self.defaultsKeys(for: slot)
        defaults.set(Int(keyCode), forKey: keys.keyCode)
        defaults.set(Int(modifiers), forKey: keys.modifiers)
    }

    // MARK: - 校验 / 显示

    /// 至少要含 ⌘ / ⌥ / ⌃ 之一（只按 Shift 或纯字母不算），且按键在支持的表里
    var isValid: Bool {
        let required = UInt32(cmdKey | optionKey | controlKey)
        return (modifiers & required) != 0 && Self.keyInfo(for: keyCode) != nil
    }

    var keySymbol: String { Self.keyInfo(for: keyCode)?.symbol ?? "?" }

    var modifierSymbols: String {
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols
    }

    /// 录制框里显示的字符串，如 "⌥⌘A"
    var displayString: String { modifierSymbols + keySymbol }

    /// 给 NSMenuItem.keyEquivalent 用（字母小写 / 符号本身 / F 键与方向键用 AppKit 的功能键字符）
    var menuKeyEquivalent: String { Self.keyInfo(for: keyCode)?.keyEquivalent ?? "" }

    /// 给 NSMenuItem.keyEquivalentModifierMask 用
    var menuModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    // MARK: - 从键盘事件录制

    /// 从一次按键事件构造配置；不合规（没修饰键 / 不支持的键）返回 nil
    static func from(event: NSEvent) -> HotKeyConfig? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        let candidate = HotKeyConfig(keyCode: UInt32(event.keyCode), modifiers: mods)
        return candidate.isValid ? candidate : nil
    }

    // MARK: - 键码表

    private struct KeyInfo {
        let symbol: String         // 显示用：A / 1 / F5 / ← / Space
        let keyEquivalent: String  // 菜单用
    }

    private static func functionKey(_ scalar: Int) -> String {
        guard let scalarValue = UnicodeScalar(scalar) else { return "" }
        return String(Character(scalarValue))
    }

    private static let keyTable: [UInt32: KeyInfo] = {
        func entry(_ code: Int, _ symbol: String, _ equivalent: String) -> (UInt32, KeyInfo) {
            (UInt32(code), KeyInfo(symbol: symbol, keyEquivalent: equivalent))
        }
        let pairs: [(UInt32, KeyInfo)] = [
            // 字母
            entry(kVK_ANSI_A, "A", "a"), entry(kVK_ANSI_B, "B", "b"), entry(kVK_ANSI_C, "C", "c"),
            entry(kVK_ANSI_D, "D", "d"), entry(kVK_ANSI_E, "E", "e"), entry(kVK_ANSI_F, "F", "f"),
            entry(kVK_ANSI_G, "G", "g"), entry(kVK_ANSI_H, "H", "h"), entry(kVK_ANSI_I, "I", "i"),
            entry(kVK_ANSI_J, "J", "j"), entry(kVK_ANSI_K, "K", "k"), entry(kVK_ANSI_L, "L", "l"),
            entry(kVK_ANSI_M, "M", "m"), entry(kVK_ANSI_N, "N", "n"), entry(kVK_ANSI_O, "O", "o"),
            entry(kVK_ANSI_P, "P", "p"), entry(kVK_ANSI_Q, "Q", "q"), entry(kVK_ANSI_R, "R", "r"),
            entry(kVK_ANSI_S, "S", "s"), entry(kVK_ANSI_T, "T", "t"), entry(kVK_ANSI_U, "U", "u"),
            entry(kVK_ANSI_V, "V", "v"), entry(kVK_ANSI_W, "W", "w"), entry(kVK_ANSI_X, "X", "x"),
            entry(kVK_ANSI_Y, "Y", "y"), entry(kVK_ANSI_Z, "Z", "z"),
            // 数字
            entry(kVK_ANSI_0, "0", "0"), entry(kVK_ANSI_1, "1", "1"), entry(kVK_ANSI_2, "2", "2"),
            entry(kVK_ANSI_3, "3", "3"), entry(kVK_ANSI_4, "4", "4"), entry(kVK_ANSI_5, "5", "5"),
            entry(kVK_ANSI_6, "6", "6"), entry(kVK_ANSI_7, "7", "7"), entry(kVK_ANSI_8, "8", "8"),
            entry(kVK_ANSI_9, "9", "9"),
            // 符号
            entry(kVK_ANSI_Minus, "-", "-"), entry(kVK_ANSI_Equal, "=", "="),
            entry(kVK_ANSI_LeftBracket, "[", "["), entry(kVK_ANSI_RightBracket, "]", "]"),
            entry(kVK_ANSI_Backslash, "\\", "\\"), entry(kVK_ANSI_Semicolon, ";", ";"),
            entry(kVK_ANSI_Quote, "'", "'"), entry(kVK_ANSI_Comma, ",", ","),
            entry(kVK_ANSI_Slash, "/", "/"), entry(kVK_ANSI_Period, ".", "."),
            entry(kVK_ANSI_Grave, "`", "`"),
            // 控制键
            entry(kVK_Space, "Space", " "), entry(kVK_Return, "↩", "\r"),
            entry(kVK_Tab, "⇥", "\t"), entry(kVK_Escape, "⎋", "\u{1B}"),
            entry(kVK_Delete, "⌫", "\u{8}"), entry(kVK_ForwardDelete, "⌦", "\u{F728}"),
            // 方向键
            entry(kVK_LeftArrow, "←", functionKey(NSLeftArrowFunctionKey)),
            entry(kVK_RightArrow, "→", functionKey(NSRightArrowFunctionKey)),
            entry(kVK_DownArrow, "↓", functionKey(NSDownArrowFunctionKey)),
            entry(kVK_UpArrow, "↑", functionKey(NSUpArrowFunctionKey)),
            // 功能键
            entry(kVK_F1, "F1", functionKey(NSF1FunctionKey)), entry(kVK_F2, "F2", functionKey(NSF2FunctionKey)),
            entry(kVK_F3, "F3", functionKey(NSF3FunctionKey)), entry(kVK_F4, "F4", functionKey(NSF4FunctionKey)),
            entry(kVK_F5, "F5", functionKey(NSF5FunctionKey)), entry(kVK_F6, "F6", functionKey(NSF6FunctionKey)),
            entry(kVK_F7, "F7", functionKey(NSF7FunctionKey)), entry(kVK_F8, "F8", functionKey(NSF8FunctionKey)),
            entry(kVK_F9, "F9", functionKey(NSF9FunctionKey)), entry(kVK_F10, "F10", functionKey(NSF10FunctionKey)),
            entry(kVK_F11, "F11", functionKey(NSF11FunctionKey)), entry(kVK_F12, "F12", functionKey(NSF12FunctionKey))
        ]
        var table: [UInt32: KeyInfo] = [:]
        for (code, info) in pairs { table[code] = info }
        return table
    }()

    private static func keyInfo(for keyCode: UInt32) -> KeyInfo? {
        keyTable[keyCode]
    }
}
