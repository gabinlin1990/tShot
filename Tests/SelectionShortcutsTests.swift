import Cocoa
import Carbon.HIToolbox

// 工具区快捷键单测：键位表、显示串、事件匹配（无修饰 / 修饰组合 / 小键盘 / 无关修饰位）、
// 冲突自检（没有两个命令绑到同一组合）、中英文标题与悬停说明。
private var shortcutFailures = 0
private var shortcutChecks = 0

private func scExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    shortcutChecks += 1
    if !condition {
        shortcutFailures += 1
        print("  ✗ SelectionShortcutsTests.swift:\(line)  \(message)")
    }
}

private func scExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    scExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private typealias SC = SelectionShortcuts

/// 英文文案里不应残留中文（用来兜底漏翻译）
private func scContainsCJK(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value)
    }
}

func runSelectionShortcutsTests() -> Int {
    shortcutFailures = 0
    shortcutChecks = 0

    // MARK: 1) 表完整性：每个命令都有绑定、没有多余命令、没有重复键位

    let commands = SC.allCommands
    scExpectEqual(commands.count, 15, "工具 5 + 操作 10 = 15 条命令")
    scExpectEqual(SC.bindings.keys.count, commands.count, "每个命令都有绑定")
    for command in commands {
        scExpect((SC.bindings[command]?.isEmpty ?? true) == false, "命令 \(command) 有快捷键")
    }
    var seenKeys: Set<SC.Binding> = []
    for command in commands {
        for binding in SC.bindings[command] ?? [] {
            scExpect(seenKeys.insert(binding).inserted, "键位 \(binding.displayString) 只属于一个命令")
        }
    }

    // MARK: 2) 默认键位对齐 iShot：工具 1 / 4 / 5 / 6 / 7，操作 T / O / S / U / ⌘S / ↩ / ⌘C / C / ⌘Z / ⇧⌘Z / ESC

    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_1), modifiers: []), .tool(.rectangle), "1 = 方框")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_4), modifiers: []), .tool(.arrow), "4 = 箭头")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_5), modifiers: []), .tool(.brush), "5 = 画笔")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_6), modifiers: []), .tool(.mosaic), "6 = 马赛克")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_7), modifiers: []), .tool(.text), "7 = 文本")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: []), .pin, "T = 贴图")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_O), modifiers: []), .ocr, "O = OCR")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: []), .longCapture, "S = 长截图")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_U), modifiers: []), .save, "U = 保存")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: .command), .save, "⌘S = 保存（另存为）")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_Return), modifiers: []), .confirm, "回车 = 确认")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: []), .confirm, "小键盘回车 = 确认")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: .command), .copy, "⌘C = 复制到剪贴板")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: []), .copyColor, "C = 复制光标处颜色")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: .command), .undo, "⌘Z = 撤销")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift]), .redo, "⇧⌘Z = 重做")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_Escape), modifiers: []), .cancel, "ESC = 取消")

    // 预留位：iShot 的椭圆 2、直线 3、步骤 8、高亮 9 在 tShot 还没有对应工具 → 不触发
    for code in [kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_8, kVK_ANSI_9] {
        scExpectEqual(SC.command(forKeyCode: UInt16(code), modifiers: []), nil, "未占用数字键 \(code) 不触发命令")
    }

    // MARK: 3) 修饰键精确匹配（不误伤 ⌘C / ⌘O / 输入法等系统组合）

    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: .command), nil, "⌘T 不是贴图")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .option]), nil, "⌥⌘T 不是贴图")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_O), modifiers: .command), nil, "⌘O 不是 OCR")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: [.command, .option]), nil, "⌥⌘S 不是长截图")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_1), modifiers: .shift), nil, "⇧1（!）不切方框")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: []), nil, "裸 Z 不撤销")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .option]), nil, "⌥⌘Z 不撤销")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: .shift), nil, "⇧C 不是取色")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_U), modifiers: .command), nil, "⌘U 不是保存")
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_R), modifiers: []), nil, "未绑定字母不触发")

    // 无关修饰位（capsLock / fn / numericPad）忽略：小键盘回车带 numericPad 仍算确认
    let enterWithFlags = SC.Modifiers(eventFlags: [.capsLock, .function])
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_Return), modifiers: enterWithFlags), .confirm,
                  "capsLock/function 不影响回车确认")
    let keypadEnter = SC.Modifiers(eventFlags: [.numericPad])
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: keypadEnter), .confirm,
                  "小键盘回车（numericPad）仍算确认")
    let undoWithCapsLock = SC.Modifiers(eventFlags: [.command, .capsLock])
    scExpectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: undoWithCapsLock), .undo,
                  "capsLock 不影响 ⌘Z")

    // NSEvent 直接匹配（与真实 keyDown 同路径）
    func makeKeyEvent(keyCode: Int, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                         isARepeat: false, keyCode: UInt16(keyCode))!
    }
    scExpectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_7, flags: [])), .tool(.text), "NSEvent 7 → 文本")
    scExpectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_Z, flags: [.command, .shift])), .redo,
                  "NSEvent ⇧⌘Z → 重做")
    scExpectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_Z, flags: [.command])), .undo,
                  "NSEvent ⌘Z → 撤销")
    scExpectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.function])), .cancel,
                  "NSEvent fn+Esc → 取消")
    scExpect(SC.matches(.cancel, event: makeKeyEvent(keyCode: kVK_Escape, flags: [])), "matches(.cancel, Esc) = true")
    scExpect(!SC.matches(.cancel, event: makeKeyEvent(keyCode: kVK_ANSI_1, flags: [])), "matches(.cancel, 1) = false")
    scExpect(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_O, flags: [.command])) == nil,
             "NSEvent ⌘O 不触发 OCR")

    // MARK: 4) 显示串

    scExpectEqual(SC.displayString(for: .tool(.rectangle)), "1", "方框显示 1")
    scExpectEqual(SC.displayString(for: .tool(.arrow)), "4", "箭头显示 4")
    scExpectEqual(SC.displayString(for: .tool(.brush)), "5", "画笔显示 5")
    scExpectEqual(SC.displayString(for: .tool(.text)), "7", "文本显示 7")
    scExpectEqual(SC.displayString(for: .tool(.mosaic)), "6", "马赛克显示 6")
    scExpectEqual(SC.displayString(for: .pin), "T", "贴图显示 T")
    scExpectEqual(SC.displayString(for: .ocr), "O", "OCR 显示 O")
    scExpectEqual(SC.displayString(for: .longCapture), "S", "长截图显示 S")
    scExpectEqual(SC.displayString(for: .save), "U / ⌘S", "保存显示 U / ⌘S")
    scExpectEqual(SC.displayString(for: .confirm), "↩", "确认显示 ↩（两个回车键去重）")
    scExpectEqual(SC.displayString(for: .copy), "⌘C", "复制显示 ⌘C")
    scExpectEqual(SC.displayString(for: .copyColor), "C", "取色显示 C")
    scExpectEqual(SC.displayString(for: .undo), "⌘Z", "撤销显示 ⌘Z")
    scExpectEqual(SC.displayString(for: .redo), "⇧⌘Z", "重做显示 ⇧⌘Z")
    scExpectEqual(SC.displayString(for: .cancel), "ESC", "取消显示 ESC")

    // 修饰键显示顺序 ⌃⌥⇧⌘
    scExpectEqual(SC.Modifiers([.command, .shift, .option, .control]).symbols, "⌃⌥⇧⌘",
                  "修饰键显示顺序 ⌃⌥⇧⌘")

    // MARK: 5) 标题 / 悬停说明（中英，临时切语言，结束恢复）

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    L10n.language = .simplifiedChinese
    var chineseTitles: [SC.Command: String] = [:]
    for command in SC.allCommands {
        let title = SC.title(for: command)
        chineseTitles[command] = title
        scExpect(!title.isEmpty, "中文：命令 \(command) 有标题")
    }
    scExpectEqual(SC.title(for: .tool(.rectangle)), "方框", "中文：方框标题")
    scExpectEqual(SC.title(for: .save), "保存为文件", "中文：保存标题 = 保存为文件")
    scExpectEqual(SC.title(for: .copy), "复制到剪贴板", "中文：复制标题")
    scExpectEqual(SC.title(for: .copyColor), "复制光标处颜色", "中文：取色标题")
    scExpectEqual(SC.tip(for: .tool(.rectangle)), "方框 (1)", "中文：方框悬停说明带键位")
    scExpectEqual(SC.tip(for: .save), "保存为文件 (U / ⌘S)", "中文：保存悬停说明带双键位")
    scExpectEqual(SC.tip(for: .confirm), "确认 (↩)", "中文：确认悬停说明")
    scExpectEqual(SC.tip(for: .copy), "复制到剪贴板 (⌘C)", "中文：复制悬停说明")
    scExpectEqual(SC.tip(for: .copyColor), "复制光标处颜色 (C)", "中文：取色悬停说明")
    scExpectEqual(SC.tip(for: .undo), "撤销 (⌘Z)", "中文：撤销悬停说明")
    scExpectEqual(SC.tip(for: .redo), "重做 (⇧⌘Z)", "中文：重做悬停说明")
    scExpectEqual(SC.tip(for: .cancel), "取消 (ESC)", "中文：取消悬停说明")

    L10n.language = .english
    for command in SC.allCommands {
        let title = SC.title(for: command)
        scExpect(!title.isEmpty, "英文：命令 \(command) 有标题")
        scExpect(title != chineseTitles[command], "英文：命令 \(command) 标题已本地化")
        scExpect(!scContainsCJK(title), "英文：命令 \(command) 标题无中文残留（\(title)）")
    }
    scExpectEqual(SC.title(for: .tool(.rectangle)), "Rectangle", "英文：Rectangle 标题")
    scExpectEqual(SC.title(for: .save), "Save to File", "英文：Save 标题 = Save to File")
    scExpectEqual(SC.title(for: .pin), "Pin to screen", "英文：Pin 标题")
    scExpectEqual(SC.tip(for: .tool(.rectangle)), "Rectangle (1)", "英文：方框悬停说明带键位")
    scExpectEqual(SC.tip(for: .save), "Save to File (U / ⌘S)", "英文：保存悬停说明带双键位")
    scExpectEqual(SC.tip(for: .confirm), "Confirm (↩)", "英文：确认悬停说明")
    scExpectEqual(SC.tip(for: .ocr), "Recognize text in selection (O)", "英文：OCR 悬停说明带 O")
    scExpectEqual(SC.tip(for: .longCapture), "Scrolling capture (scroll & stitch) (S)", "英文：长截图悬停说明带 S")
    scExpectEqual(SC.tip(for: .pin), "Pin to screen (T)", "英文：贴图悬停说明带 T")

    if shortcutFailures == 0 {
        print("✅ SelectionShortcuts \(shortcutChecks) 项断言全部通过")
    } else {
        print("❌ SelectionShortcuts \(shortcutFailures)/\(shortcutChecks) 项断言失败")
    }
    return shortcutFailures
}
