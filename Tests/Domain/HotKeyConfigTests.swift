import Cocoa
import Carbon.HIToolbox

private let tb = TestBed("HotKeyConfigTests.swift")

// HotKeyConfig 单测（显示串 / 菜单键换算 / 校验 / 从按键事件录制）

func runHotKeyConfigTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 默认 ⌃A（两键：⌃ + 字母，对齐 iShot 区域截图 ⌃A）
    let def = HotKeyConfig.defaultValue
    tb.expectEqual(def.displayString, "⌃A", "默认显示 ⌃A")
    tb.expect(def.isValid, "默认配置有效")
    tb.expectEqual(def.menuKeyEquivalent, "a", "默认菜单 keyEquivalent = a")
    tb.expectEqual(def.menuModifierFlags, [.control], "默认菜单修饰键 = ⌃")
    tb.expectEqual(def, HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey)), "默认 = ⌃A")
    // 旧默认 ⌥⌘A 保留为「稳妥三键」方案值
    tb.expectEqual(HotKeyConfig.legacyDefaultValue.displayString, "⌥⌘A", "旧默认显示 ⌥⌘A")
    tb.expectEqual(HotKeySlot.capture.legacyDefaultConfig, HotKeyConfig.legacyDefaultValue, "slot.capture 旧默认值")

    // 其它组合（修饰键显示顺序 ⌃⌥⇧⌘）
    let f5 = HotKeyConfig(keyCode: UInt32(kVK_F5), modifiers: UInt32(controlKey | shiftKey))
    tb.expectEqual(f5.displayString, "⌃⇧F5", "⌃⇧F5 显示")
    tb.expect(f5.isValid, "⌃⇧F5 有效")
    tb.expectEqual(f5.menuKeyEquivalent, String(Character(UnicodeScalar(NSF5FunctionKey)!)), "F5 菜单等价键")
    tb.expectEqual(f5.menuModifierFlags, [.control, .shift], "F5 菜单修饰键 = ⌃⇧")

    // 录屏热键默认 ⌃W（对齐 iShot 录屏），与截图默认 ⌃A 独立
    let recordingDefault = HotKeyConfig.recordingDefaultValue
    tb.expectEqual(recordingDefault.displayString, "⌃W", "录屏默认显示 ⌃W")
    tb.expect(recordingDefault.isValid, "录屏默认配置有效")
    tb.expectEqual(recordingDefault.menuKeyEquivalent, "w", "录屏默认菜单 keyEquivalent = w")
    tb.expectEqual(recordingDefault.menuModifierFlags, [.control], "录屏默认菜单修饰键 = ⌃")
    tb.expectEqual(HotKeyConfig.legacyRecordingDefaultValue.displayString, "⌥⌘R", "录屏旧默认显示 ⌥⌘R")
    tb.expect(recordingDefault != HotKeyConfig.defaultValue, "录屏默认与截图默认不同")
    tb.expectEqual(HotKeySlot.recording.defaultConfig, HotKeyConfig.recordingDefaultValue, "slot.recording 默认值")
    tb.expectEqual(HotKeySlot.capture.defaultConfig, HotKeyConfig.defaultValue, "slot.capture 默认值")

    // 全屏录屏 ⌃V / 窗口录屏 ⌃Y（两键：⌃ + 字母）
    let fullScreenRecordingDefault = HotKeyConfig.fullScreenRecordingDefaultValue
    tb.expectEqual(fullScreenRecordingDefault.displayString, "⌃V", "全屏录屏默认显示 ⌃V")
    tb.expect(fullScreenRecordingDefault.isValid, "全屏录屏默认配置有效")
    tb.expectEqual(fullScreenRecordingDefault.menuKeyEquivalent, "v", "全屏录屏默认菜单 keyEquivalent = v")
    tb.expectEqual(fullScreenRecordingDefault.menuModifierFlags, [.control], "全屏录屏默认菜单修饰键 = ⌃")
    tb.expectEqual(HotKeySlot.fullScreenRecording.defaultConfig, HotKeyConfig.fullScreenRecordingDefaultValue, "slot.fullScreenRecording 默认值")
    let windowRecordingDefault = HotKeyConfig.windowRecordingDefaultValue
    tb.expectEqual(windowRecordingDefault.displayString, "⌃Y", "窗口录屏默认显示 ⌃Y")
    tb.expect(windowRecordingDefault.isValid, "窗口录屏默认配置有效")
    tb.expectEqual(windowRecordingDefault.menuKeyEquivalent, "y", "窗口录屏默认菜单 keyEquivalent = y")
    tb.expectEqual(windowRecordingDefault.menuModifierFlags, [.control], "窗口录屏默认菜单修饰键 = ⌃")
    tb.expectEqual(HotKeySlot.windowRecording.defaultConfig, HotKeyConfig.windowRecordingDefaultValue, "slot.windowRecording 默认值")
    // 旧三键一套（稳妥三键方案）
    tb.expectEqual(HotKeyConfig.legacyFullScreenRecordingDefaultValue.displayString, "⌥⇧⌘R", "全屏录屏旧默认 ⌥⇧⌘R")
    tb.expectEqual(HotKeyConfig.legacyFullScreenRecordingDefaultValue.menuModifierFlags, [.option, .shift, .command], "旧全屏录屏修饰键 = ⌥⇧⌘")
    tb.expectEqual(HotKeyConfig.legacyWindowRecordingDefaultValue.displayString, "⌥⇧⌘W", "窗口录屏旧默认 ⌥⇧⌘W")
    tb.expect(fullScreenRecordingDefault != recordingDefault && fullScreenRecordingDefault != def
                && windowRecordingDefault != recordingDefault && windowRecordingDefault != def
                && fullScreenRecordingDefault != windowRecordingDefault,
              "全屏 / 窗口录屏默认与录屏、截图及彼此不同")

    // 贴图热键默认 ⌃P，与截图 / 录屏独立
    let pinDefault = HotKeyConfig.pinDefaultValue
    tb.expectEqual(pinDefault.displayString, "⌃P", "贴图默认显示 ⌃P")
    tb.expect(pinDefault.isValid, "贴图默认配置有效")
    tb.expectEqual(pinDefault.menuKeyEquivalent, "p", "贴图默认菜单 keyEquivalent = p")
    tb.expectEqual(HotKeyConfig.legacyPinDefaultValue.displayString, "⌥⌘P", "贴图旧默认 ⌥⌘P")
    tb.expect(pinDefault != HotKeyConfig.defaultValue && pinDefault != HotKeyConfig.recordingDefaultValue, "贴图默认与截图/录屏默认不同")
    tb.expectEqual(HotKeySlot.pin.defaultConfig, HotKeyConfig.pinDefaultValue, "slot.pin 默认值")

    // 历史截图热键默认 ⌃H、OCR 热键默认 ⌃O（对齐 iShot OCR ⌃O），与其它槽位独立
    let historyDefault = HotKeyConfig.historyDefaultValue
    tb.expectEqual(historyDefault.displayString, "⌃H", "历史截图默认显示 ⌃H")
    tb.expect(historyDefault.isValid, "历史截图默认配置有效")
    tb.expectEqual(historyDefault.menuKeyEquivalent, "h", "历史截图默认菜单 keyEquivalent = h")
    tb.expectEqual(HotKeySlot.history.defaultConfig, HotKeyConfig.historyDefaultValue, "slot.history 默认值")
    let ocrDefault = HotKeyConfig.ocrDefaultValue
    tb.expectEqual(ocrDefault.displayString, "⌃O", "OCR 默认显示 ⌃O")
    tb.expect(ocrDefault.isValid, "OCR 默认配置有效")
    tb.expectEqual(ocrDefault.menuKeyEquivalent, "o", "OCR 默认菜单 keyEquivalent = o")
    tb.expectEqual(HotKeySlot.ocr.defaultConfig, HotKeyConfig.ocrDefaultValue, "slot.ocr 默认值")
    tb.expectEqual(HotKeyConfig.legacyHistoryDefaultValue.displayString, "⌥⌘H", "历史截图旧默认 ⌥⌘H")
    tb.expectEqual(HotKeyConfig.legacyOCRDefaultValue.displayString, "⌥⌘O", "OCR 旧默认 ⌥⌘O")


    // 全屏截图 ⌃F / 窗口截图 ⌃N：与现有默认不冲突
    let fullScreenDefault = HotKeyConfig.fullScreenDefaultValue
    tb.expectEqual(fullScreenDefault.displayString, "⌃F", "全屏截图默认显示 ⌃F")
    tb.expect(fullScreenDefault.isValid, "全屏截图默认配置有效")
    tb.expectEqual(fullScreenDefault.menuKeyEquivalent, "f", "全屏截图默认菜单 keyEquivalent = f")
    tb.expectEqual(HotKeySlot.fullScreen.defaultConfig, HotKeyConfig.fullScreenDefaultValue, "slot.fullScreen 默认值")
    let windowDefault = HotKeyConfig.windowDefaultValue
    tb.expectEqual(windowDefault.displayString, "⌃N", "窗口截图默认显示 ⌃N")
    tb.expect(windowDefault.isValid, "窗口截图默认配置有效")
    tb.expectEqual(windowDefault.menuKeyEquivalent, "n", "窗口截图默认菜单 keyEquivalent = n")
    tb.expectEqual(HotKeySlot.window.defaultConfig, HotKeyConfig.windowDefaultValue, "slot.window 默认值")
    tb.expectEqual(HotKeyConfig.legacyFullScreenDefaultValue.displayString, "⌥⌘F", "全屏截图旧默认 ⌥⌘F")
    tb.expectEqual(HotKeyConfig.legacyWindowDefaultValue.displayString, "⌥⌘W", "窗口截图旧默认 ⌥⌘W")

    // 取色热键默认 ⌃L（全局取色：冻结鼠标所在屏、单击复制颜色；⌃C 留给终端中断），与其它槽位不冲突
    let colorPickerDefault = HotKeyConfig.colorPickerDefaultValue
    tb.expectEqual(colorPickerDefault.displayString, "⌃L", "取色默认显示 ⌃L")
    tb.expect(colorPickerDefault.isValid, "取色默认配置有效")
    tb.expectEqual(colorPickerDefault.menuKeyEquivalent, "l", "取色默认菜单 keyEquivalent = l")
    tb.expectEqual(colorPickerDefault.menuModifierFlags, [.control], "取色默认菜单修饰键 = ⌃")
    tb.expectEqual(HotKeyConfig.legacyColorPickerDefaultValue.displayString, "⌥⌘C", "取色旧默认 ⌥⌘C")
    tb.expectEqual(HotKeySlot.colorPicker.defaultConfig, HotKeyConfig.colorPickerDefaultValue, "slot.colorPicker 默认值")
    tb.expect(colorPickerDefault != def && colorPickerDefault != fullScreenDefault
                && colorPickerDefault != windowDefault && colorPickerDefault != recordingDefault
                && colorPickerDefault != pinDefault && colorPickerDefault != historyDefault
                && colorPickerDefault != ocrDefault, "取色默认与其它槽位默认都不同")
    tb.expectEqual(Set(HotKeySlot.allCases.map { $0.defaultConfig.displayString }).count, 10,
                  "十个槽位的默认组合互不相同")
    tb.expectEqual(Set(HotKeySlot.allCases.map { $0.legacyDefaultConfig.displayString }).count, 10,
                  "十个槽位的旧默认组合互不相同")
    for slot in HotKeySlot.allCases {
        tb.expect(slot.defaultConfig != slot.legacyDefaultConfig, "\(slot.rawValue) 两键默认与旧三键默认不同")
        tb.expectEqual(slot.defaultConfig.modifiers, UInt32(controlKey), "\(slot.rawValue) 两键默认只带 ⌃")
    }
    tb.expect(fullScreenDefault != windowDefault && windowDefault != recordingDefault
                && fullScreenDefault != def, "全屏 / 窗口默认与截图、录屏默认不同")
    tb.expectEqual(HotKeySlot.allCases.count, 10, "共 10 个快捷键槽位")
    tb.expect(historyDefault != ocrDefault, "历史截图与 OCR 默认不同")

    let cmdShiftS = HotKeyConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey | shiftKey))
    tb.expectEqual(cmdShiftS.displayString, "⇧⌘S", "⇧⌘S 显示")

    let ctrlOptX = HotKeyConfig(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(controlKey | optionKey))
    tb.expectEqual(ctrlOptX.displayString, "⌃⌥X", "⌃⌥X 显示")

    let optLeft = HotKeyConfig(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(optionKey))
    tb.expectEqual(optLeft.displayString, "⌥←", "方向键显示 ⌥←")
    tb.expectEqual(optLeft.menuKeyEquivalent, String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), "方向键菜单等价键")

    // 校验：必须带 ⌘/⌥/⌃ 之一，且键码受支持
    tb.expect(!HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).isValid, "无修饰 → 无效")
    tb.expect(!HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isValid, "仅 Shift → 无效")
    tb.expect(!HotKeyConfig(keyCode: 200, modifiers: UInt32(cmdKey)).isValid, "未知键码 → 无效")
    tb.expect(HotKeyConfig(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey)).isValid, "⌃Space 有效")
    tb.expect(HotKeyConfig(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey | cmdKey)).isValid, "⌥⌘1 有效")

    // 从按键事件录制
    func makeKeyEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                         isARepeat: false, keyCode: keyCode)!
    }

    if let recorded = HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [.command, .option, .shift])) {
        tb.expectEqual(recorded, HotKeyConfig(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | optionKey | shiftKey)),
                      "录到 ⌥⇧⌘X")
        tb.expectEqual(recorded.displayString, "⌥⇧⌘X", "录到后的显示串")
    } else {
        tb.expect(false, "⌥⇧⌘X 应能录制")
    }
    tb.expect(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [])) == nil, "无修饰录制被拒")
    tb.expect(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_ANSI_X), flags: [.shift])) == nil, "仅 Shift 录制被拒")
    tb.expect(HotKeyConfig.from(event: makeKeyEvent(keyCode: 200, flags: [.command])) == nil, "未知键录制被拒")
    tb.expectEqual(HotKeyConfig.from(event: makeKeyEvent(keyCode: UInt16(kVK_F1), flags: [.command])),
                  HotKeyConfig(keyCode: UInt32(kVK_F1), modifiers: UInt32(cmdKey)), "⌘F1 录制")

    if tb.failures == 0 {
        print("✅ HotKeyConfig \(tb.checks) 项断言全部通过")
    } else {
        print("❌ HotKeyConfig \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
