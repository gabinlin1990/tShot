import Cocoa
import Carbon.HIToolbox

// HotKeyConfig 单测（显示串 / 菜单键换算 / 校验 / 从按键事件录制）
private var hotKeyFailures = 0
private var hotKeyChecks = 0

private func hkExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    hotKeyChecks += 1
    if !condition {
        hotKeyFailures += 1
        print("  ✗ HotKeyConfigTests.swift:\(line)  \(message)")
    }
}

private func hkExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    hkExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runHotKeyConfigTests() -> Int {
    hotKeyFailures = 0
    hotKeyChecks = 0

    // 默认 ⌥⌘A
    let def = HotKeyConfig.defaultValue
    hkExpectEqual(def.displayString, "⌥⌘A", "默认显示 ⌥⌘A")
    hkExpect(def.isValid, "默认配置有效")
    hkExpectEqual(def.menuKeyEquivalent, "a", "默认菜单 keyEquivalent = a")
    hkExpectEqual(def.menuModifierFlags, [.option, .command], "默认菜单修饰键 = ⌥⌘")

    // 其它组合（修饰键显示顺序 ⌃⌥⇧⌘）
    let f5 = HotKeyConfig(keyCode: UInt32(kVK_F5), modifiers: UInt32(controlKey | shiftKey))
    hkExpectEqual(f5.displayString, "⌃⇧F5", "⌃⇧F5 显示")
    hkExpect(f5.isValid, "⌃⇧F5 有效")
    hkExpectEqual(f5.menuKeyEquivalent, String(Character(UnicodeScalar(NSF5FunctionKey)!)), "F5 菜单等价键")
    hkExpectEqual(f5.menuModifierFlags, [.control, .shift], "F5 菜单修饰键 = ⌃⇧")

    // 录屏热键默认 ⌥⌘R，与截图默认 ⌥⌘A 独立
    let recordingDefault = HotKeyConfig.recordingDefaultValue
    hkExpectEqual(recordingDefault.displayString, "⌥⌘R", "录屏默认显示 ⌥⌘R")
    hkExpect(recordingDefault.isValid, "录屏默认配置有效")
    hkExpectEqual(recordingDefault.menuKeyEquivalent, "r", "录屏默认菜单 keyEquivalent = r")
    hkExpect(recordingDefault != HotKeyConfig.defaultValue, "录屏默认与截图默认不同")
    hkExpectEqual(HotKeySlot.recording.defaultConfig, HotKeyConfig.recordingDefaultValue, "slot.recording 默认值")
    hkExpectEqual(HotKeySlot.capture.defaultConfig, HotKeyConfig.defaultValue, "slot.capture 默认值")

    // 贴图热键默认 ⌥⌘P，与截图 / 录屏独立
    let pinDefault = HotKeyConfig.pinDefaultValue
    hkExpectEqual(pinDefault.displayString, "⌥⌘P", "贴图默认显示 ⌥⌘P")
    hkExpect(pinDefault.isValid, "贴图默认配置有效")
    hkExpectEqual(pinDefault.menuKeyEquivalent, "p", "贴图默认菜单 keyEquivalent = p")
    hkExpect(pinDefault != HotKeyConfig.defaultValue && pinDefault != HotKeyConfig.recordingDefaultValue, "贴图默认与截图/录屏默认不同")
    hkExpectEqual(HotKeySlot.pin.defaultConfig, HotKeyConfig.pinDefaultValue, "slot.pin 默认值")

    // 历史截图热键默认 ⌥⌘H、OCR 热键默认 ⌥⌘O，与其它槽位独立
    let historyDefault = HotKeyConfig.historyDefaultValue
    hkExpectEqual(historyDefault.displayString, "⌥⌘H", "历史截图默认显示 ⌥⌘H")
    hkExpect(historyDefault.isValid, "历史截图默认配置有效")
    hkExpectEqual(historyDefault.menuKeyEquivalent, "h", "历史截图默认菜单 keyEquivalent = h")
    hkExpectEqual(HotKeySlot.history.defaultConfig, HotKeyConfig.historyDefaultValue, "slot.history 默认值")
    let ocrDefault = HotKeyConfig.ocrDefaultValue
    hkExpectEqual(ocrDefault.displayString, "⌥⌘O", "OCR 默认显示 ⌥⌘O")
    hkExpect(ocrDefault.isValid, "OCR 默认配置有效")
    hkExpectEqual(ocrDefault.menuKeyEquivalent, "o", "OCR 默认菜单 keyEquivalent = o")
    hkExpectEqual(HotKeySlot.ocr.defaultConfig, HotKeyConfig.ocrDefaultValue, "slot.ocr 默认值")


    // 全屏截图 ⌥⌘F / 窗口截图 ⌥⌘W：与现有默认不冲突
    let fullScreenDefault = HotKeyConfig.fullScreenDefaultValue
    hkExpectEqual(fullScreenDefault.displayString, "⌥⌘F", "全屏截图默认显示 ⌥⌘F")
    hkExpect(fullScreenDefault.isValid, "全屏截图默认配置有效")
    hkExpectEqual(fullScreenDefault.menuKeyEquivalent, "f", "全屏截图默认菜单 keyEquivalent = f")
    hkExpectEqual(HotKeySlot.fullScreen.defaultConfig, HotKeyConfig.fullScreenDefaultValue, "slot.fullScreen 默认值")
    let windowDefault = HotKeyConfig.windowDefaultValue
    hkExpectEqual(windowDefault.displayString, "⌥⌘W", "窗口截图默认显示 ⌥⌘W")
    hkExpect(windowDefault.isValid, "窗口截图默认配置有效")
    hkExpectEqual(windowDefault.menuKeyEquivalent, "w", "窗口截图默认菜单 keyEquivalent = w")
    hkExpectEqual(HotKeySlot.window.defaultConfig, HotKeyConfig.windowDefaultValue, "slot.window 默认值")

    // 取色热键默认 ⌥⌘C（全局取色：冻结鼠标所在屏、单击复制颜色），与其它槽位不冲突
    let colorPickerDefault = HotKeyConfig.colorPickerDefaultValue
    hkExpectEqual(colorPickerDefault.displayString, "⌥⌘C", "取色默认显示 ⌥⌘C")
    hkExpect(colorPickerDefault.isValid, "取色默认配置有效")
    hkExpectEqual(colorPickerDefault.menuKeyEquivalent, "c", "取色默认菜单 keyEquivalent = c")
    hkExpectEqual(colorPickerDefault.menuModifierFlags, [.option, .command], "取色默认菜单修饰键 = ⌥⌘")
    hkExpectEqual(HotKeySlot.colorPicker.defaultConfig, HotKeyConfig.colorPickerDefaultValue, "slot.colorPicker 默认值")
    hkExpect(colorPickerDefault != def && colorPickerDefault != fullScreenDefault
                && colorPickerDefault != windowDefault && colorPickerDefault != recordingDefault
                && colorPickerDefault != pinDefault && colorPickerDefault != historyDefault
                && colorPickerDefault != ocrDefault, "取色默认与其它槽位默认都不同")
    hkExpectEqual(Set(HotKeySlot.allCases.map { $0.defaultConfig.displayString }).count, 8,
                  "八个槽位的默认组合互不相同")
    hkExpect(fullScreenDefault != windowDefault && windowDefault != recordingDefault
                && fullScreenDefault != def, "全屏 / 窗口默认与截图、录屏默认不同")
    hkExpectEqual(HotKeySlot.allCases.count, 8, "共 8 个快捷键槽位")
    hkExpect(historyDefault != ocrDefault, "历史截图与 OCR 默认不同")

    let cmdShiftS = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | shiftKey))
    hkExpectEqual(cmdShiftS.displayString, "⇧⌘S", "⇧⌘S 显示")

    let ctrlOptX = HotKeyConfig(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(controlKey | optionKey))
    hkExpectEqual(ctrlOptX.displayString, "⌃⌥X", "⌃⌥X 显示")

    let optLeft = HotKeyConfig(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(optionKey))
    hkExpectEqual(optLeft.displayString, "⌥←", "方向键显示 ⌥←")
    hkExpectEqual(optLeft.menuKeyEquivalent, String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), "方向键菜单等价键")

    // 校验：必须带 ⌘/⌥/⌃ 之一，且键码受支持
    hkExpect(!HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).isValid, "无修饰 → 无效")
    hkExpect(!HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isValid, "仅 Shift → 无效")
    hkExpect(!HotKeyConfig(keyCode: 200, modifiers: UInt32(cmdKey)).isValid, "未知键码 → 无效")
    hkExpect(HotKeyConfig(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey)).isValid, "⌃Space 有效")
    hkExpect(HotKeyConfig(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey | cmdKey)).isValid, "⌥⌘1 有效")

    // 从按键事件录制
    func makeKeyEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                         isARepeat: false, keyCode: keyCode)!
    }

    if let recorded = HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [.command, .option, .shift])) {
        hkExpectEqual(recorded, HotKeyConfig(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | optionKey | shiftKey)),
                      "录到 ⌥⇧⌘X")
        hkExpectEqual(recorded.displayString, "⌥⇧⌘X", "录到后的显示串")
    } else {
        hkExpect(false, "⌥⇧⌘X 应能录制")
    }
    hkExpect(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [])) == nil, "无修饰录制被拒")
    hkExpect(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [.shift])) == nil, "仅 Shift 录制被拒")
    hkExpect(HotKeyConfig.from(event: makeKeyEvent(keyCode: 200, flags: [.command])) == nil, "未知键录制被拒")
    hkExpectEqual(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_F1), flags: [.command])),
                  HotKeyConfig(keyCode: UInt32(kVK_F1), modifiers: UInt32(cmdKey)), "⌘F1 录制")

    if hotKeyFailures == 0 {
        print("✅ HotKeyConfig \(hotKeyChecks) 项断言全部通过")
    } else {
        print("❌ HotKeyConfig \(hotKeyFailures)/\(hotKeyChecks) 项断言失败")
    }
    return hotKeyFailures
}
