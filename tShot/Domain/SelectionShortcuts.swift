import Carbon.HIToolbox
import Cocoa

/// 截图遮罩「工具区」快捷键的唯一事实源。
///
/// 所有按键定义、事件匹配与显示串都在这里：
/// - 键处理（`SelectionView+Keyboard`）只问 `command(for:)`，UI 层不写裸 keyCode；
/// - 工具栏悬停说明 / VoiceOver 标签 / 设置页快捷键表都从 `title(for:)` + `displayString(for:)` 取；
/// - 单测直接验证这张表。
///
/// 键位对齐 iShot 的标注快捷键：方框 1、箭头 4、画笔 5、马赛克 6、文本 7，
/// 贴图 T、OCR O、长截图 S、保存 U / ⌘S、确认 ↩、复制 ⌘C、取色 C、撤销 ⌘Z、重做 ⇧⌘Z、取消 ESC。
/// 2 / 3 / 8 / 9 留给以后新增的标注工具（椭圆 / 直线 / 步骤 / 高亮），避免将来重排键位。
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

        /// 显示顺序与 `HotKeyConfig` 一致：⌃⌥⇧⌘
        var symbols: String {
            var result = ""
            if contains(.control) { result += "⌃" }
            if contains(.option) { result += "⌥" }
            if contains(.shift) { result += "⇧" }
            if contains(.command) { result += "⌘" }
            return result
        }
    }

    // MARK: - 按键 / 命令

    struct Binding: Equatable, Hashable {
        let keyCode: UInt16
        let modifiers: Modifiers

        init(_ keyCode: Int, _ modifiers: Modifiers = []) {
            self.keyCode = UInt16(keyCode)
            self.modifiers = modifiers
        }

        var displayString: String {
            modifiers.symbols + Self.keyLabel(for: keyCode)
        }

        private static func keyLabel(for keyCode: UInt16) -> String {
            switch Int(keyCode) {
            case kVK_ANSI_1: return "1"
            case kVK_ANSI_2: return "2"
            case kVK_ANSI_3: return "3"
            case kVK_ANSI_4: return "4"
            case kVK_ANSI_5: return "5"
            case kVK_ANSI_6: return "6"
            case kVK_ANSI_7: return "7"
            case kVK_ANSI_8: return "8"
            case kVK_ANSI_9: return "9"
            case kVK_ANSI_O: return "O"
            case kVK_ANSI_T: return "T"
            case kVK_ANSI_S: return "S"
            case kVK_ANSI_U: return "U"
            case kVK_ANSI_C: return "C"
            case kVK_ANSI_Z: return "Z"
            case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
            case kVK_Escape: return "ESC"
            default: return "?"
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
        case longCapture
        case save
        case confirm
        case copy
        case copyColor
        case cancel
    }

    /// 设置页 / 测试的稳定展示顺序（工具按工具栏从左到右）
    static let toolCommands: [Command] = [
        .tool(.rectangle), .tool(.arrow), .tool(.brush), .tool(.text), .tool(.mosaic)
    ]

    static let actionCommands: [Command] = [
        .pin, .undo, .redo, .ocr, .longCapture, .save, .confirm, .copy, .copyColor, .cancel
    ]

    static let allCommands: [Command] = toolCommands + actionCommands

    /// 全部键位（唯一出处）。一条命令可有多个绑定：
    /// - 保存：`U`（对齐 iShot 的「保存为文件」）+ `⌘S`（macOS 习惯，对应「另存为」）
    /// - 确认：主键盘回车 + 小键盘回车
    static let bindings: [Command: [Binding]] = [
        .tool(.rectangle): [Binding(kVK_ANSI_1)],
        .tool(.arrow): [Binding(kVK_ANSI_4)],
        .tool(.brush): [Binding(kVK_ANSI_5)],
        .tool(.text): [Binding(kVK_ANSI_7)],
        .tool(.mosaic): [Binding(kVK_ANSI_6)],
        .pin: [Binding(kVK_ANSI_T)],
        .undo: [Binding(kVK_ANSI_Z, .command)],
        .redo: [Binding(kVK_ANSI_Z, [.command, .shift])],
        .ocr: [Binding(kVK_ANSI_O)],
        .longCapture: [Binding(kVK_ANSI_S)],
        .save: [Binding(kVK_ANSI_U), Binding(kVK_ANSI_S, .command)],
        .confirm: [Binding(kVK_Return), Binding(kVK_ANSI_KeypadEnter)],
        .copy: [Binding(kVK_ANSI_C, .command)],
        .copyColor: [Binding(kVK_ANSI_C)],
        .cancel: [Binding(kVK_Escape)]
    ]

    // MARK: - 匹配

    /// 按键事件 → 命令（精确匹配修饰键；忽略 capsLock / fn / 小键盘标志等无关位）
    static func command(forKeyCode keyCode: UInt16, modifiers: Modifiers) -> Command? {
        let normalized = modifiers.intersection(.relevant)
        for command in allCommands {
            guard let entries = bindings[command] else { continue }
            if entries.contains(where: { $0.keyCode == keyCode && $0.modifiers == normalized }) {
                return command
            }
        }
        return nil
    }

    static func command(for event: NSEvent) -> Command? {
        command(forKeyCode: event.keyCode, modifiers: Modifiers(eventFlags: event.modifierFlags))
    }

    static func matches(_ command: Command, event: NSEvent) -> Bool {
        self.command(for: event) == command
    }

    // MARK: - 显示（悬停说明 / 无障碍 / 设置页共用）

    /// 一条命令的显示串；多条绑定用 " / " 连接，显示相同的别名去重（如两个回车键都显示 ↩）
    static func displayString(for command: Command) -> String {
        guard let entries = bindings[command] else { return "" }
        var seen = Set<String>()
        var labels: [String] = []
        for entry in entries {
            let label = entry.displayString
            if seen.insert(label).inserted { labels.append(label) }
        }
        return labels.joined(separator: " / ")
    }

    static func title(for command: Command) -> String {
        switch command {
        case .tool(let tool):
            switch tool {
            case .rectangle: return L10n.t("方框", "Rectangle")
            case .arrow: return L10n.t("箭头", "Arrow")
            case .brush: return L10n.t("画笔", "Brush")
            case .text: return L10n.t("文本", "Text")
            case .mosaic: return L10n.t("马赛克", "Mosaic")
            }
        case .pin: return L10n.t("贴图（钉在屏幕上）", "Pin to screen")
        case .undo: return L10n.t("撤销", "Undo")
        case .redo: return L10n.t("重做", "Redo")
        case .ocr: return L10n.t("识别选区内文字", "Recognize text in selection")
        case .longCapture: return L10n.t("长截图（滚动拼接）", "Scrolling capture (scroll & stitch)")
        case .save: return L10n.t("保存为 PNG…", "Save as PNG…")
        case .confirm: return L10n.t("确认", "Confirm")
        case .copy: return L10n.t("复制到剪贴板", "Copy to clipboard")
        case .copyColor: return L10n.t("复制光标处颜色", "Copy color under cursor")
        case .cancel: return L10n.t("取消", "Cancel")
        }
    }

    /// 按钮悬停说明 / VoiceOver 标签：「名称 (快捷键)」
    static func tip(for command: Command) -> String {
        "\(title(for: command)) (\(displayString(for: command)))"
    }
}
