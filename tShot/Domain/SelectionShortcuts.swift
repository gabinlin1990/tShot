import Carbon.HIToolbox
import Cocoa

/// 截图遮罩「工具区」快捷键的唯一事实源。
///
/// 所有按键定义、事件匹配、用户自定义持久化与显示串都在这里：
/// - 键处理（`SelectionView+Keyboard`）只问 `command(for:)`，UI 层不写裸 keyCode；
/// - 工具栏悬停说明 / VoiceOver 标签 / 速查浮层 / 设置页快捷键表都从 `title` + `detail` + `displayString` 取；
/// - 用户可在设置 → 标注页录制新键位：持久化到 UserDefaults（版本化 JSON 快照），冲突/不支持的键拒绝；
/// - 单测直接验证这张表与持久化。
///
/// 默认键位对齐 iShot 的标注快捷键：方框 1、椭圆 2、直线 3、箭头 4、画笔 5、马赛克 6、文本 7、序号 8、高亮笔 9，
/// 贴图 T、OCR O、长截图 S、整图旋转 R、水平翻转 H、垂直翻转 V、保存 U、确认 ↩、
/// 复制 ⌘C、取色 C、撤销 ⌘Z、重做 ⇧⌘Z、快捷键速查 ?、取消 ESC。
enum SelectionShortcuts {
    // MARK: - 修饰键

    /// 与 `HotKeyConfig` 的 Carbon 修饰键分开：工具区快捷键允许「无修饰键」（1 / T / S…）。
    struct Modifiers: OptionSet, Hashable {
        let rawValue: UInt

        static let command = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let control = Modifiers(rawValue: 1 << 2)
        static let shift = Modifiers(rawValue: 1 << 3)
        /// 参与匹配的四个修饰键（capsLock / fn / numericPad 等一律忽略）
        static let relevant: Modifiers = [.command, .option, .control, .shift]

        init(rawValue: UInt) {
            self.rawValue = rawValue
        }

        init(eventFlags: NSEvent.ModifierFlags) {
            var mods: Modifiers = []
            if eventFlags.contains(.command) { mods.insert(.command) }
            if eventFlags.contains(.option) { mods.insert(.option) }
            if eventFlags.contains(.control) { mods.insert(.control) }
            if eventFlags.contains(.shift) { mods.insert(.shift) }
            self = mods
        }

        /// 显示顺序与 `HotKeyConfig` 一致：⌃⌥⇧⌘（每个符号一个独立键帽）
        var keycaps: [String] {
            var result: [String] = []
            if contains(.control) { result.append("⌃") }
            if contains(.option) { result.append("⌥") }
            if contains(.shift) { result.append("⇧") }
            if contains(.command) { result.append("⌘") }
            return result
        }

        /// 组合显示串（如 ⌃⌥⇧⌘）
        var symbols: String { keycaps.joined() }
    }

    // MARK: - 按键 / 命令

    struct Binding: Equatable, Hashable {
        let keyCode: UInt16
        let modifiers: Modifiers

        init(_ keyCode: Int, _ modifiers: Modifiers = []) {
            self.keyCode = Self.canonicalKeyCode(UInt16(keyCode))
            self.modifiers = modifiers.intersection(.relevant)
        }

        init(keyCode: UInt16, modifiers: Modifiers) {
            self.init(Int(keyCode), modifiers)
        }

        /// 小键盘回车与大键盘回车视为同一个键（录哪个都绑定到 ↩，显示也统一）
        static func canonicalKeyCode(_ keyCode: UInt16) -> UInt16 {
            keyCode == UInt16(kVK_ANSI_KeypadEnter) ? UInt16(kVK_Return) : keyCode
        }

        /// 有可读键名才算受支持的快捷键（方向键留给微调，不作为快捷键录制）
        var isSupported: Bool { Self.keyName(for: keyCode) != nil }

        /// ⇧/ 显示成 ?，不拆成 ⇧ + /（默认快捷键速查键位）
        var isQuestionMark: Bool {
            keyCode == UInt16(kVK_ANSI_Slash) && modifiers == .shift
        }

        var displayString: String {
            isQuestionMark ? "?" : modifiers.symbols + (Self.keyName(for: keyCode) ?? "?")
        }

        /// 设置页键帽：修饰键逐个拆开（⇧ / ⌘ / Z），? 保持单个键帽
        var keycapLabels: [String] {
            if isQuestionMark { return ["?"] }
            return modifiers.keycaps + [Self.keyName(for: keyCode) ?? "?"]
        }

        /// 从键盘事件提取候选绑定（仅接受受支持的键）
        static func from(event: NSEvent) -> Binding? {
            guard event.type == .keyDown else { return nil }
            let binding = Binding(Int(event.keyCode), Modifiers(eventFlags: event.modifierFlags))
            return binding.isSupported ? binding : nil
        }

        /// 键名表（与 `HotKeyConfig` 的键名风格保持一致）
        static func keyName(for keyCode: UInt16) -> String? {
            switch Int(keyCode) {
            case kVK_ANSI_A: return "A"
            case kVK_ANSI_B: return "B"
            case kVK_ANSI_C: return "C"
            case kVK_ANSI_D: return "D"
            case kVK_ANSI_E: return "E"
            case kVK_ANSI_F: return "F"
            case kVK_ANSI_G: return "G"
            case kVK_ANSI_H: return "H"
            case kVK_ANSI_I: return "I"
            case kVK_ANSI_J: return "J"
            case kVK_ANSI_K: return "K"
            case kVK_ANSI_L: return "L"
            case kVK_ANSI_M: return "M"
            case kVK_ANSI_N: return "N"
            case kVK_ANSI_O: return "O"
            case kVK_ANSI_P: return "P"
            case kVK_ANSI_Q: return "Q"
            case kVK_ANSI_R: return "R"
            case kVK_ANSI_S: return "S"
            case kVK_ANSI_T: return "T"
            case kVK_ANSI_U: return "U"
            case kVK_ANSI_V: return "V"
            case kVK_ANSI_W: return "W"
            case kVK_ANSI_X: return "X"
            case kVK_ANSI_Y: return "Y"
            case kVK_ANSI_Z: return "Z"
            case kVK_ANSI_0: return "0"
            case kVK_ANSI_1: return "1"
            case kVK_ANSI_2: return "2"
            case kVK_ANSI_3: return "3"
            case kVK_ANSI_4: return "4"
            case kVK_ANSI_5: return "5"
            case kVK_ANSI_6: return "6"
            case kVK_ANSI_7: return "7"
            case kVK_ANSI_8: return "8"
            case kVK_ANSI_9: return "9"
            case kVK_ANSI_Minus: return "-"
            case kVK_ANSI_Equal: return "="
            case kVK_ANSI_LeftBracket: return "["
            case kVK_ANSI_RightBracket: return "]"
            case kVK_ANSI_Backslash: return "\\"
            case kVK_ANSI_Semicolon: return ";"
            case kVK_ANSI_Quote: return "'"
            case kVK_ANSI_Grave: return "`"
            case kVK_ANSI_Comma: return ","
            case kVK_ANSI_Period: return "."
            case kVK_ANSI_Slash: return "/"
            case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
            case kVK_Tab: return "⇥"
            case kVK_Space: return "Space"
            case kVK_Delete: return "⌫"
            case kVK_ForwardDelete: return "⌦"
            case kVK_Escape: return "ESC"
            case kVK_Home: return "↖"
            case kVK_End: return "↘"
            case kVK_PageUp: return "⇞"
            case kVK_PageDown: return "⇟"
            case kVK_ANSI_Keypad0: return "0"
            case kVK_ANSI_Keypad1: return "1"
            case kVK_ANSI_Keypad2: return "2"
            case kVK_ANSI_Keypad3: return "3"
            case kVK_ANSI_Keypad4: return "4"
            case kVK_ANSI_Keypad5: return "5"
            case kVK_ANSI_Keypad6: return "6"
            case kVK_ANSI_Keypad7: return "7"
            case kVK_ANSI_Keypad8: return "8"
            case kVK_ANSI_Keypad9: return "9"
            case kVK_ANSI_KeypadDecimal: return "."
            case kVK_ANSI_KeypadPlus: return "+"
            case kVK_ANSI_KeypadMinus: return "-"
            case kVK_ANSI_KeypadMultiply: return "*"
            case kVK_ANSI_KeypadDivide: return "/"
            case kVK_ANSI_KeypadEquals: return "="
            case kVK_F1: return "F1"
            case kVK_F2: return "F2"
            case kVK_F3: return "F3"
            case kVK_F4: return "F4"
            case kVK_F5: return "F5"
            case kVK_F6: return "F6"
            case kVK_F7: return "F7"
            case kVK_F8: return "F8"
            case kVK_F9: return "F9"
            case kVK_F10: return "F10"
            case kVK_F11: return "F11"
            case kVK_F12: return "F12"
            case kVK_F13: return "F13"
            case kVK_F14: return "F14"
            case kVK_F15: return "F15"
            case kVK_F16: return "F16"
            case kVK_F17: return "F17"
            case kVK_F18: return "F18"
            case kVK_F19: return "F19"
            case kVK_F20: return "F20"
            default: return nil
            }
        }
    }

    /// 工具区里可触发的动作（工具切换 + 选区出口 / 编辑动作）。
    enum Command: Equatable, Hashable {
        case tool(AnnotationTool)
        case pin
        case undo
        case redo
        case ocr
        case liveText
        case longCapture
        case rotateClockwise
        case flipHorizontal
        case flipVertical
        case bringForward
        case sendBackward
        case save
        case confirm
        case copy
        case copyColor
        case copyResolution
        case help
        case cancel

        /// 持久化键（跨版本稳定，不用 hashValue）
        var persistenceKey: String {
            switch self {
            case .tool(let tool): return "tool.\(tool.persistenceKey)"
            case .pin: return "pin"
            case .undo: return "undo"
            case .redo: return "redo"
            case .ocr: return "ocr"
            case .liveText: return "liveText"
            case .longCapture: return "longCapture"
            case .rotateClockwise: return "rotateClockwise"
            case .flipHorizontal: return "flipHorizontal"
            case .flipVertical: return "flipVertical"
            case .bringForward: return "bringForward"
            case .sendBackward: return "sendBackward"
            case .save: return "save"
            case .confirm: return "confirm"
            case .copy: return "copy"
            case .copyColor: return "copyColor"
            case .copyResolution: return "copyResolution"
            case .help: return "help"
            case .cancel: return "cancel"
            }
        }

        init?(persistenceKey: String) {
            if persistenceKey.hasPrefix("tool.") {
                guard let tool = AnnotationTool(persistenceKey: String(persistenceKey.dropFirst(5))) else { return nil }
                self = .tool(tool)
                return
            }
            switch persistenceKey {
            case "pin": self = .pin
            case "undo": self = .undo
            case "redo": self = .redo
            case "ocr": self = .ocr
            case "liveText": self = .liveText
            case "longCapture": self = .longCapture
            case "rotateClockwise": self = .rotateClockwise
            case "flipHorizontal": self = .flipHorizontal
            case "flipVertical": self = .flipVertical
            case "bringForward": self = .bringForward
            case "sendBackward": self = .sendBackward
            case "save": self = .save
            case "confirm": self = .confirm
            case "copy": self = .copy
            case "copyColor": self = .copyColor
            case "copyResolution": self = .copyResolution
            case "help": self = .help
            case "cancel": self = .cancel
            default: return nil
            }
        }
    }

    /// 设置页 / 测试的稳定展示顺序（工具按工具栏从左到右）
    static let toolCommands: [Command] = [
        .tool(.rectangle), .tool(.ellipse), .tool(.arrow), .tool(.line),
        .tool(.brush), .tool(.highlighter), .tool(.eraser), .tool(.text), .tool(.step), .tool(.mosaic)
    ]

    static let actionCommands: [Command] = [
        .pin, .undo, .redo, .ocr, .liveText, .longCapture,
        .rotateClockwise, .flipHorizontal, .flipVertical,
        .bringForward, .sendBackward,
        .save, .confirm, .copy, .copyColor, .copyResolution, .help, .cancel
    ]

    static let allCommands: [Command] = toolCommands + actionCommands

    /// 默认键位（唯一出处，每条命令只保留一个键位；确认键的小键盘回车由 `canonicalKeyCode` 归并）
    static let defaultBindings: [Command: Binding] = [
        .tool(.rectangle): Binding(kVK_ANSI_1),
        .tool(.ellipse): Binding(kVK_ANSI_2),
        .tool(.arrow): Binding(kVK_ANSI_4),
        .tool(.line): Binding(kVK_ANSI_3),
        .tool(.brush): Binding(kVK_ANSI_5),
        .tool(.highlighter): Binding(kVK_ANSI_9),
        .tool(.eraser): Binding(kVK_ANSI_E),
        .tool(.text): Binding(kVK_ANSI_7),
        .tool(.step): Binding(kVK_ANSI_8),
        .tool(.mosaic): Binding(kVK_ANSI_6),
        .pin: Binding(kVK_ANSI_T),
        .undo: Binding(kVK_ANSI_Z, .command),
        .redo: Binding(kVK_ANSI_Z, [.command, .shift]),
        .ocr: Binding(kVK_ANSI_O),
        .liveText: Binding(kVK_ANSI_L),
        .longCapture: Binding(kVK_ANSI_S),
        .rotateClockwise: Binding(kVK_ANSI_R),
        .flipHorizontal: Binding(kVK_ANSI_H),
        .flipVertical: Binding(kVK_ANSI_V),
        .bringForward: Binding(kVK_ANSI_RightBracket, .command),
        .sendBackward: Binding(kVK_ANSI_LeftBracket, .command),
        .save: Binding(kVK_ANSI_U),
        .confirm: Binding(kVK_Return),
        .copy: Binding(kVK_ANSI_C, .command),
        .copyColor: Binding(kVK_ANSI_C),
        .copyResolution: Binding(kVK_ANSI_C, [.command, .shift]),
        .help: Binding(kVK_ANSI_Slash, .shift),
        .cancel: Binding(kVK_Escape)
    ]

    // MARK: - 配置（可持久化，所有查询按当前配置走）

    struct Configuration: Equatable {
        private let stored: [Command: Binding]

        /// 默认配置
        static let `default` = Configuration(validated: SelectionShortcuts.defaultBindings)

        /// 用给定键位补齐默认值（不支持/非法键位落回默认）
        init(bindings: [Command: Binding]) {
            var merged = SelectionShortcuts.defaultBindings
            for command in SelectionShortcuts.allCommands {
                if let binding = bindings[command], binding.isSupported {
                    merged[command] = binding
                }
            }
            self.stored = merged
        }

        init(validated: [Command: Binding]) {
            self.stored = validated
        }

        func binding(for command: Command) -> Binding {
            stored[command] ?? SelectionShortcuts.defaultBindings[command] ?? Binding(kVK_ANSI_1)
        }

        func displayString(for command: Command) -> String {
            binding(for: command).displayString
        }

        func keycaps(for command: Command) -> [String] {
            binding(for: command).keycapLabels
        }

        func command(forKeyCode keyCode: UInt16, modifiers: Modifiers) -> Command? {
            let canonical = Binding.canonicalKeyCode(keyCode)
            let normalized = modifiers.intersection(.relevant)
            for command in SelectionShortcuts.allCommands {
                let entry = binding(for: command)
                if entry.keyCode == canonical && entry.modifiers == normalized {
                    return command
                }
            }
            // 取消键（默认裸 Esc）带修饰键也认：按住 Shift 做多窗口点选 / 建正方形框时按 Esc 照样退出遮罩
            let cancel = binding(for: .cancel)
            if cancel.keyCode == canonical, cancel.modifiers.isEmpty {
                return .cancel
            }
            return nil
        }

        func command(for event: NSEvent) -> Command? {
            command(forKeyCode: event.keyCode, modifiers: Modifiers(eventFlags: event.modifierFlags))
        }

        func matches(_ command: Command, event: NSEvent) -> Bool {
            self.command(for: event) == command
        }

        /// 候选键位是否已被其它命令占用
        func conflict(for candidate: Binding, excluding command: Command) -> Command? {
            for other in SelectionShortcuts.allCommands where other != command {
                let entry = binding(for: other)
                if entry.keyCode == candidate.keyCode && entry.modifiers == candidate.modifiers {
                    return other
                }
            }
            return nil
        }

        func replacing(_ command: Command, with binding: Binding) -> Configuration {
            var next = stored
            next[command] = binding
            return Configuration(validated: next)
        }

        /// 单条恢复默认；若默认键位被别的自定义命令占用，那条也一并恢复默认（默认键位彼此不冲突）
        func resetting(_ command: Command) -> Configuration {
            var next = stored
            var queue = [command]
            var visited = Set<Command>()
            while let current = queue.popLast() {
                guard visited.insert(current).inserted,
                      let fallback = SelectionShortcuts.defaultBindings[current],
                      next[current] != fallback else { continue }
                next[current] = fallback
                for other in SelectionShortcuts.allCommands where other != current {
                    if let entry = next[other],
                       entry.keyCode == fallback.keyCode && entry.modifiers == fallback.modifiers {
                        queue.append(other)
                    }
                }
            }
            return Configuration(validated: next)
        }
    }

    // MARK: - 持久化（版本化 JSON 快照，缺失 / 损坏 / 冲突回退默认）

    /// 默认 UserDefaults 键（带版本号，后续格式变更可换新键）
    static let defaultPersistenceKey = "tShot.selectionShortcuts.v1"
    static let currentSnapshotVersion = 1

    private struct StoredBinding: Codable {
        var keyCode: UInt16
        var modifiers: UInt
    }

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = SelectionShortcuts.currentSnapshotVersion
        var version: Int
        var bindings: [String: StoredBinding]
    }

    private static func snapshot(_ configuration: Configuration) -> Snapshot {
        var stored: [String: StoredBinding] = [:]
        for command in allCommands {
            let entry = configuration.binding(for: command)
            stored[command.persistenceKey] = StoredBinding(keyCode: entry.keyCode, modifiers: entry.modifiers.rawValue)
        }
        return Snapshot(version: currentSnapshotVersion, bindings: stored)
    }

    static func snapshotData(_ configuration: Configuration) -> Data? {
        VersionedSnapshotStore.encode(snapshot(configuration))
    }

    /// 从快照还原：版本不对 / 键位非法 / 有重复键位 → 整体回退默认；未知键忽略、缺失命令补默认
    static func configuration(from data: Data?) -> Configuration {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return .default
        }
        var merged = defaultBindings
        for command in allCommands {
            guard let raw = snapshot.bindings[command.persistenceKey] else { continue }
            let binding = Binding(keyCode: raw.keyCode, modifiers: Modifiers(rawValue: raw.modifiers))
            guard binding.isSupported else { return .default }
            merged[command] = binding
        }
        var seen = Set<Binding>()
        for command in allCommands {
            guard let binding = merged[command] else { return .default }
            guard seen.insert(binding).inserted else { return .default }
        }
        return Configuration(validated: merged)
    }

    static func load(defaults: UserDefaults = .standard,
                     key: String = SelectionShortcuts.defaultPersistenceKey) -> Configuration {
        configuration(from: defaults.data(forKey: key))
    }

    static func save(_ configuration: Configuration,
                     defaults: UserDefaults = .standard,
                     key: String = SelectionShortcuts.defaultPersistenceKey) {
        if configuration == .default {
            VersionedSnapshotStore.clear(in: defaults, key: key)
            return
        }
        VersionedSnapshotStore.save(snapshot(configuration), to: defaults, key: key)
    }

    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = SelectionShortcuts.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 当前生效配置（App 运行期缓存）

    private static var cachedActive: Configuration?

    /// 当前生效配置（首次读取从 UserDefaults 载入）
    static var current: Configuration {
        if let cachedActive { return cachedActive }
        let loaded = load()
        cachedActive = loaded
        return loaded
    }

    /// 外部改了 UserDefaults 后强制重读（测试 / 诊断用）
    static func reloadFromDefaults() {
        cachedActive = nil
    }

    enum BindingUpdateResult: Equatable {
        case updated
        case unsupportedKey
        case conflict(Command)
    }

    /// 校验并保存单条新键位：不支持的键 / 与其它命令冲突都拒绝，原值不变
    static func update(_ binding: Binding, for command: Command) -> BindingUpdateResult {
        guard binding.isSupported else { return .unsupportedKey }
        let configuration = current
        if let conflicting = configuration.conflict(for: binding, excluding: command) {
            return .conflict(conflicting)
        }
        let next = configuration.replacing(command, with: binding)
        save(next)
        cachedActive = next
        return .updated
    }

    /// 单条恢复默认（若默认键位与另一条冲突，那条也恢复默认）
    static func resetBinding(for command: Command) {
        let next = current.resetting(command)
        save(next)
        cachedActive = next
    }

    /// 全部恢复默认并清除持久化
    static func resetAll() {
        clearPersistence()
        cachedActive = .default
    }

    static var hasCustomBindings: Bool {
        current != .default
    }

    // MARK: - 匹配（转发到当前配置）

    /// 按键事件 → 命令（精确匹配修饰键；忽略 capsLock / fn / 小键盘标志等无关位）
    static func command(forKeyCode keyCode: UInt16, modifiers: Modifiers) -> Command? {
        current.command(forKeyCode: keyCode, modifiers: modifiers)
    }

    static func command(for event: NSEvent) -> Command? {
        current.command(for: event)
    }

    static func matches(_ command: Command, event: NSEvent) -> Bool {
        current.matches(command, event: event)
    }

    /// 快捷键在当前上下文是否可用；返回 nil 表示可以执行
    enum BlockReason: Equatable {
        case recordingPickerOnly
        case noValidSelection
        case nothingToUndo
        case nothingToRedo
        case noColorUnderCursor
        case noSelectedAnnotation
    }

    static func blockReason(for command: Command,
                            isRecordingPicker: Bool,
                            hasValidSelection: Bool,
                            canUndo: Bool,
                            canRedo: Bool,
                            hasSelectedAnnotation: Bool = true) -> BlockReason? {
        if isRecordingPicker {
            switch command {
            case .cancel:
                return nil
            case .confirm:
                return hasValidSelection ? nil : .noValidSelection
            default:
                return .recordingPickerOnly
            }
        }
        switch command {
        case .cancel, .help:
            return nil
        case .copyColor:
            return nil   // 取色不要求选区；取不到颜色由取色动作给反馈
        case .copyResolution:
            return hasValidSelection ? nil : .noValidSelection
        case .undo:
            return canUndo ? nil : .nothingToUndo
        case .redo:
            return canRedo ? nil : .nothingToRedo
        case .bringForward, .sendBackward:
            guard hasValidSelection else { return .noValidSelection }
            return hasSelectedAnnotation ? nil : .noSelectedAnnotation
        case .tool, .pin, .ocr, .liveText, .longCapture, .save, .confirm, .copy,
             .rotateClockwise, .flipHorizontal, .flipVertical:
            return hasValidSelection ? nil : .noValidSelection
        }
    }

    // MARK: - 显示（悬停说明 / 无障碍 / 速查 / 设置页共用）

    static func binding(for command: Command) -> Binding {
        current.binding(for: command)
    }

    /// 一条命令的显示串（单键位，无修饰键时就是键名本身）
    static func displayString(for command: Command) -> String {
        current.displayString(for: command)
    }

    /// 键帽拆分（修饰键逐个拆开；设置页 / 速查浮层用）
    static func keycaps(for command: Command) -> [String] {
        current.keycaps(for: command)
    }

    static func title(for command: Command) -> String {
        switch command {
        case .tool(let tool):
            switch tool {
            case .rectangle: return L10n.t("方框", "Rectangle")
            case .ellipse: return L10n.t("椭圆", "Ellipse")
            case .arrow: return L10n.t("箭头", "Arrow")
            case .line: return L10n.t("直线", "Line")
            case .brush: return L10n.t("画笔", "Brush")
            case .highlighter: return L10n.t("高亮笔", "Highlighter")
            case .text: return L10n.t("文本", "Text")
            case .step: return L10n.t("序号", "Numbered Step")
            case .mosaic: return L10n.t("马赛克", "Mosaic")
            case .eraser: return L10n.t("橡皮擦", "Eraser")
            }
        case .pin: return L10n.t("贴图（钉在屏幕上）", "Pin to screen")
        case .undo: return L10n.t("撤销", "Undo")
        case .redo: return L10n.t("重做", "Redo")
        case .ocr: return L10n.t("识别文字 / 二维码", "Recognize text or QR code")
        case .liveText: return L10n.t("选字（系统 Live Text）", "Select text (Live Text)")
        case .longCapture: return L10n.t("长截图（滚动拼接）", "Scrolling capture (scroll & stitch)")
        case .rotateClockwise: return L10n.t("顺时针旋转 90°", "Rotate 90° clockwise")
        case .flipHorizontal: return L10n.t("水平翻转", "Flip horizontally")
        case .flipVertical: return L10n.t("垂直翻转", "Flip vertically")
        case .bringForward: return L10n.t("上移一层", "Bring Forward")
        case .sendBackward: return L10n.t("下移一层", "Send Backward")
        case .save: return L10n.t("保存为文件", "Save to File")
        case .confirm: return L10n.t("确认", "Confirm")
        case .copy: return L10n.t("复制到剪贴板", "Copy to clipboard")
        case .copyColor: return L10n.t("复制光标处颜色", "Copy color under cursor")
        case .copyResolution: return L10n.t("复制分辨率", "Copy resolution")
        case .help: return L10n.t("快捷键速查", "Keyboard Shortcuts")
        case .cancel: return L10n.t("取消", "Cancel")
        }
    }

    /// 确认命令的标题跟随「确认动作」设置（tooltip / 无障碍标签用）
    static func confirmTitle(for action: ConfirmAction) -> String {
        switch action {
        case .saveToDirectory: return L10n.t("确认并保存到默认目录", "Confirm & Save to Default Folder")
        case .copy: return L10n.t("确认并复制到剪贴板", "Confirm & Copy to Clipboard")
        case .save: return L10n.t("确认并保存到文件…", "Confirm & Save to File…")
        case .pin: return L10n.t("确认并贴到屏幕上", "Confirm & Pin to Screen")
        }
    }

    /// 悬停说明里的动作描述（中 / 英）
    static func detail(for command: Command) -> String {
        switch command {
        case .tool(.rectangle):
            return L10n.t("拖拽绘制矩形标注", "Drag to draw a rectangle")
        case .tool(.ellipse):
            return L10n.t("拖拽绘制椭圆标注", "Drag to draw an ellipse")
        case .tool(.arrow):
            return L10n.t("拖拽绘制箭头标注", "Drag to draw an arrow")
        case .tool(.line):
            return L10n.t("拖拽绘制直线标注", "Drag to draw a straight line")
        case .tool(.brush):
            return L10n.t("自由手绘标注", "Draw freehand")
        case .tool(.highlighter):
            return L10n.t("拖拽画半透明高亮", "Drag to highlight")
        case .tool(.step):
            return L10n.t("点击放递增序号", "Click to place a numbered step")
        case .tool(.text):
            return L10n.t("点击输入文字", "Click to type text")
        case .tool(.mosaic):
            return L10n.t("拖拽遮挡敏感内容", "Drag to blur sensitive content")
        case .tool(.eraser):
            return L10n.t("拖动擦除画笔 / 高亮笔笔迹", "Drag to erase brush / highlighter strokes")
        case .pin:
            return L10n.t("把选区钉在屏幕上", "Pin the selection on screen")
        case .undo:
            return L10n.t("撤销上一步标注", "Undo the last annotation")
        case .redo:
            return L10n.t("重做已撤销的标注", "Redo the undone annotation")
        case .ocr:
            return L10n.t("识别选区内的文字和二维码 / 条形码", "Recognize text and QR codes / barcodes in the selection")
        case .liveText:
            return L10n.t("在选区里直接拖选屏幕上的文字，⌘C 复制（用完即退，不占内存）",
                          "Drag to select text in the selection and press ⌘C to copy (the helper exits right after)")
        case .longCapture:
            return L10n.t("滚动页面并拼接成长图", "Scroll and stitch into a long screenshot")
        case .rotateClockwise:
            return L10n.t("把整张截图（含标注）顺时针转 90°，再按继续转（4 次回原样）",
                          "Rotate the whole screenshot (annotations included) 90° clockwise; press again to keep going (4 presses return to the original)")
        case .flipHorizontal:
            return L10n.t("把整张截图（含标注）左右镜像", "Mirror the whole screenshot (annotations included) left to right")
        case .flipVertical:
            return L10n.t("把整张截图（含标注）上下镜像", "Mirror the whole screenshot (annotations included) top to bottom")
        case .bringForward:
            return L10n.t("把选中的标注往上移一层（更靠上层，盖住前面的标注）",
                          "Move the selected annotation(s) one layer forward (higher on top)")
        case .sendBackward:
            return L10n.t("把选中的标注往下移一层（更靠底层，被前面的标注盖住）",
                          "Move the selected annotation(s) one layer backward (lower)")
        case .save:
            return L10n.t("把选区保存为 PNG 文件", "Save the selection as a PNG file")
        case .confirm:
            return L10n.t("按「截图 → 确认动作」设置执行当前动作", "Runs the action set in Capture → Confirm action")
        case .copy:
            return L10n.t("强制复制选区，不受确认动作设置影响", "Force copy the selection regardless of Confirm action")
        case .copyColor:
            return L10n.t("把光标下的像素颜色复制为 HEX", "Copy the pixel color under the cursor as HEX")
        case .copyResolution:
            return L10n.t("把选区的像素分辨率复制到剪贴板", "Copy the selection resolution in pixels to the clipboard")
        case .help:
            return L10n.t("打开快捷键速查", "Show the shortcut cheat sheet")
        case .cancel:
            return L10n.t("关闭遮罩并退出本次截图", "Close the overlay and cancel this capture")
        }
    }

    /// 遮罩上的常驻操作提示文案（悬停说明之外的另一层「一眼看懂」）。
    /// - 普通截图还没框选：讲清怎么框 / 点窗口 / Shift 多窗口 / 速查 / 退出；
    /// - 普通截图已经框好：讲清确认 / 速查 / 取消；
    /// - Shift 多窗口点选：讲清点击切换 / 松开 Shift 完成 / 取消；
    /// - 录制选区还没框：讲清拖拽框选 / 取消（框好后尺寸角标已带「↩ 开始录制 · ESC 取消」，不再重复）；
    /// - 全局 OCR：讲清松手自动识别 / 取消。
    /// 键位一律取当前生效配置（用户改键后提示跟着变），键位文字用 `displayString`。
    /// 常驻操作提示的一段：普通文字 / 键名键帽（绘制时键帽画成小圆角块）
    enum OperationHintSegment: Equatable {
        case text(String)
        case key(String)
    }

    /// 常驻操作提示的分段（普通文字 + 键名键帽）；`operationHint` 的纯文本 = 各段直接拼接。
    static func operationHintSegments(isRecordingPicker: Bool,
                                      autoOCR: Bool,
                                      isMultiWindowPicking: Bool,
                                      hasValidSelection: Bool) -> [OperationHintSegment] {
        let cancel = displayString(for: .cancel)
        if isRecordingPicker {
            return segmentedHint(L10n.t("拖拽框选录制区域 · %@ 取消", "Drag to select recording area · %@ to cancel"),
                                 keys: [cancel])
        }
        if isMultiWindowPicking {
            return segmentedHint(L10n.t("点击窗口 / 桌面切换选择 · 松开 Shift 完成 · %@ 取消",
                                        "Click windows / desktop to toggle · Release Shift to finish · %@ to cancel"),
                                 keys: [cancel])
        }
        if autoOCR {
            return segmentedHint(L10n.t("框选文字或二维码 · 松手自动识别 · %@ 取消",
                                        "Drag over text or a QR code · Release to run OCR · %@ to cancel"),
                                 keys: [cancel])
        }
        if hasValidSelection {
            let confirm = displayString(for: .confirm)
            let help = displayString(for: .help)
            return segmentedHint(L10n.t("%@ 确认 · %@ 快捷键 · %@ 取消",
                                        "%@ to confirm · %@ shortcuts · %@ to cancel"),
                                 keys: [confirm, help, cancel])
        }
        let help = displayString(for: .help)
        return segmentedHint(L10n.t("拖拽框选区域 · 单击选窗口 · 按住 Shift 选多窗口 · %@ 快捷键 · %@ 取消",
                                    "Drag to select · Click a window · Hold Shift for multi-window · %@ shortcuts · %@ to cancel"),
                             keys: [help, cancel])
    }

    /// 常驻操作提示纯文本（无障碍 / 测试用；绘制用 `operationHintSegments` 画键帽）
    static func operationHint(isRecordingPicker: Bool,
                              autoOCR: Bool,
                              isMultiWindowPicking: Bool,
                              hasValidSelection: Bool) -> String {
        operationHintSegments(isRecordingPicker: isRecordingPicker, autoOCR: autoOCR,
                              isMultiWindowPicking: isMultiWindowPicking, hasValidSelection: hasValidSelection)
            .map { segment in
                switch segment {
                case .text(let text), .key(let text): return text
                }
            }
            .joined()
    }

    /// 把带 `%@` 占位符的模板按占位符切成「文字 / 键帽」段（译文占位符与英文同序、都是顺序 `%@`）
    private static func segmentedHint(_ format: String, keys: [String]) -> [OperationHintSegment] {
        let parts = format.components(separatedBy: "%@")
        var segments: [OperationHintSegment] = []
        for (index, part) in parts.enumerated() {
            if !part.isEmpty { segments.append(.text(part)) }
            if index < keys.count { segments.append(.key(keys[index])) }
        }
        return segments
    }

    /// 简洁标签：「标题 (快捷键)」；确认按当前确认动作显示结果（无障碍标签 / 设置页用）
    static func label(for command: Command, confirmAction: ConfirmAction = .copy) -> String {
        let heading = command == .confirm ? confirmTitle(for: confirmAction) : title(for: command)
        return "\(heading) (\(displayString(for: command)))"
    }

    /// 完整悬停说明：「标题 (快捷键)」换行 + 动作描述
    static func tip(for command: Command, confirmAction: ConfirmAction = .copy) -> String {
        "\(label(for: command, confirmAction: confirmAction))\n\(detail(for: command))"
    }
}
