import Cocoa
import Carbon.HIToolbox

private let tb = TestBed("SelectionShortcutsTests.swift")

// 工具区快捷键单测：默认键位表、显示串 / 键帽、事件匹配、可配置持久化与录制校验、
// 命令可用性（录制选区 / 无有效选区 / 无撤销）、中英文标题 / 工具说明 / 悬停提示。

private typealias SC = SelectionShortcuts

/// 英文文案里不应残留中文（用来兜底漏翻译）
private func scContainsCJK(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value)
    }
}

private func scKeyEvent(keyCode: Int, flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                     windowNumber: 0, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                     isARepeat: false, keyCode: UInt16(keyCode))!
}

func runSelectionShortcutsTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 测试期间不依赖 / 不污染真实偏好：先备份再清空，结束恢复
    let persistenceKey = SC.defaultPersistenceKey
    let oldSnapshot = UserDefaults.standard.data(forKey: persistenceKey)
    let oldLangRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldSnapshot {
            UserDefaults.standard.set(oldSnapshot, forKey: persistenceKey)
        } else {
            UserDefaults.standard.removeObject(forKey: persistenceKey)
        }
        SC.reloadFromDefaults()
        if let oldLangRaw {
            UserDefaults.standard.set(oldLangRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }
    SC.resetAll()

    func makeKeyEvent(keyCode: Int, flags: NSEvent.ModifierFlags) -> NSEvent {
        scKeyEvent(keyCode: keyCode, flags: flags)
    }

    // MARK: 1) 表完整性：每个命令都有唯一个默认绑定，没有重复键位

    let commands = SC.allCommands
    tb.expectEqual(commands.count, 28, "工具 10 + 操作 18（含速查/旋转/翻转/层级/复制分辨率/选字）= 28 条命令")
    tb.expectEqual(SC.toolCommands, [.tool(.rectangle), .tool(.ellipse), .tool(.arrow), .tool(.line),
                                    .tool(.brush), .tool(.highlighter), .tool(.eraser), .tool(.text),
                                    .tool(.step), .tool(.mosaic)],
                  "工具顺序 = 工具栏从左到右：方框/椭圆/箭头/直线/画笔/高亮/橡皮擦/文本/序号/马赛克")
    tb.expectEqual(SC.displayString(for: .tool(.eraser)), "E", "橡皮擦默认快捷键 E")
    tb.expectEqual(SC.displayString(for: .bringForward), "⌘]", "上移一层默认 ⌘]")
    tb.expectEqual(SC.displayString(for: .sendBackward), "⌘[", "下移一层默认 ⌘[")
    tb.expectEqual(SC.defaultBindings.count, commands.count, "每个命令都有默认绑定")
    var seenDefaults: Set<SC.Binding> = []
    for command in commands {
        guard let binding = SC.defaultBindings[command] else {
            tb.expect(false, "命令 \(command) 有默认快捷键")
            continue
        }
        tb.expect(binding.isSupported, "命令 \(command) 默认键位受支持")
        tb.expect(seenDefaults.insert(binding).inserted, "键位 \(binding.displayString) 只属于一个命令")
        tb.expectEqual(SC.binding(for: command), binding, "未自定义时 current 用默认键位（\(command)）")
    }

    // MARK: 2) 默认键位对齐 iShot：工具 1 / 4 / 5 / 6 / 7，操作 T / O / S / U / ↩ / ⌘C / C / ⌘Z / ⇧⌘Z / ? / ESC

    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_1), modifiers: []), .tool(.rectangle), "1 = 方框")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_4), modifiers: []), .tool(.arrow), "4 = 箭头")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_5), modifiers: []), .tool(.brush), "5 = 画笔")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_6), modifiers: []), .tool(.mosaic), "6 = 马赛克")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_7), modifiers: []), .tool(.text), "7 = 文本")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_8), modifiers: []), .tool(.step), "8 = 序号")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_9), modifiers: []), .tool(.highlighter), "9 = 高亮笔")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_E), modifiers: []), .tool(.eraser), "E = 橡皮擦")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_RightBracket), modifiers: .command), .bringForward, "⌘] = 上移一层")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: .command), .sendBackward, "⌘[ = 下移一层")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: []), .pin, "T = 贴图")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_O), modifiers: []), .ocr, "O = OCR")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: []), .longCapture, "S = 长截图")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_U), modifiers: []), .save, "U = 保存（单一键位）")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: .command), nil,
                  "⌘S 不再默认绑定保存（可录制后自定义）")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_Return), modifiers: []), .confirm, "回车 = 确认")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: []), .confirm, "小键盘回车 = 确认")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: .command), .copy, "⌘C = 复制到剪贴板")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: []), .copyColor, "C = 复制光标处颜色")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: [.command, .shift]), .copyResolution, "⇧⌘C = 复制分辨率")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: .command), .undo, "⌘Z = 撤销")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift]), .redo, "⇧⌘Z = 重做")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Slash), modifiers: .shift), .help, "⇧/ = 快捷键速查")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_Escape), modifiers: []), .cancel, "ESC = 取消")

    // 新启用：iShot 的椭圆 2、直线 3（8=序号、9=高亮笔之前已启用）
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_2), modifiers: []), .tool(.ellipse), "2 = 椭圆")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_3), modifiers: []), .tool(.line), "3 = 直线")

    // MARK: 3) 修饰键精确匹配（不误伤 ⌘C / ⌘O / 输入法等系统组合）

    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: .command), nil, "⌘T 不是贴图")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .option]), nil, "⌥⌘T 不是贴图")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_O), modifiers: .command), nil, "⌘O 不是 OCR")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: [.command, .option]), nil, "⌥⌘S 不是长截图")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_1), modifiers: .shift), nil, "⇧1（!）不切方框")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: []), nil, "裸 Z 不撤销")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .option]), nil, "⌥⌘Z 不撤销")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_C), modifiers: .shift), nil, "⇧C 不是取色")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_U), modifiers: .command), nil, "⌘U 不是保存")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_R), modifiers: []), .rotateClockwise, "R = 顺时针旋转 90°")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_H), modifiers: []), .flipHorizontal, "H = 水平翻转")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_V), modifiers: []), .flipVertical, "V = 垂直翻转")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_K), modifiers: []), nil, "未绑定字母不触发")

    // 无关修饰位（capsLock / fn / numericPad）忽略：小键盘回车带 numericPad 仍算确认
    let enterWithFlags = SC.Modifiers(eventFlags: [.capsLock, .function])
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_Return), modifiers: enterWithFlags), .confirm,
                  "capsLock/function 不影响回车确认")
    let keypadEnter = SC.Modifiers(eventFlags: [.numericPad])
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: keypadEnter), .confirm,
                  "小键盘回车（numericPad）仍算确认")
    let undoWithCapsLock = SC.Modifiers(eventFlags: [.command, .capsLock])
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Z), modifiers: undoWithCapsLock), .undo,
                  "capsLock 不影响 ⌘Z")

    // NSEvent 直接匹配（与真实 keyDown 同路径）
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_7, flags: [])), .tool(.text), "NSEvent 7 → 文本")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_Z, flags: [.command, .shift])), .redo,
                  "NSEvent ⇧⌘Z → 重做")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_Z, flags: [.command])), .undo,
                  "NSEvent ⌘Z → 撤销")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_Slash, flags: [.shift])), .help,
                  "NSEvent ⇧/ → 速查")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.function])), .cancel,
                  "NSEvent fn+Esc → 取消")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.shift])), .cancel,
                  "Esc 带 Shift（多窗口点选 / 正方形框）→ 取消")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.option])), .cancel,
                  "Esc 带 Option → 取消")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.command])), .cancel,
                  "Esc 带 Command → 取消")
    tb.expectEqual(SC.command(for: makeKeyEvent(keyCode: kVK_Escape, flags: [.control])), .cancel,
                  "Esc 带 Control → 取消")
    tb.expect(SC.matches(.cancel, event: makeKeyEvent(keyCode: kVK_Escape, flags: [])), "matches(.cancel, Esc) = true")
    tb.expect(!SC.matches(.cancel, event: makeKeyEvent(keyCode: kVK_ANSI_1, flags: [])), "matches(.cancel, 1) = false")
    tb.expect(SC.command(for: makeKeyEvent(keyCode: kVK_ANSI_O, flags: [.command])) == nil,
             "NSEvent ⌘O 不触发 OCR")

    // MARK: 4) 显示串 / 键帽拆分

    tb.expectEqual(SC.displayString(for: .tool(.rectangle)), "1", "方框显示 1")
    tb.expectEqual(SC.displayString(for: .tool(.ellipse)), "2", "椭圆显示 2")
    tb.expectEqual(SC.displayString(for: .tool(.arrow)), "4", "箭头显示 4")
    tb.expectEqual(SC.displayString(for: .tool(.line)), "3", "直线显示 3")
    tb.expectEqual(SC.displayString(for: .tool(.brush)), "5", "画笔显示 5")
    tb.expectEqual(SC.displayString(for: .tool(.text)), "7", "文本显示 7")
    tb.expectEqual(SC.displayString(for: .tool(.mosaic)), "6", "马赛克显示 6")
    tb.expectEqual(SC.displayString(for: .tool(.eraser)), "E", "橡皮擦显示 E")
    tb.expectEqual(SC.displayString(for: .pin), "T", "贴图显示 T")
    tb.expectEqual(SC.displayString(for: .ocr), "O", "OCR 显示 O")
    tb.expectEqual(SC.displayString(for: .longCapture), "S", "长截图显示 S")
    tb.expectEqual(SC.displayString(for: .rotateClockwise), "R", "旋转显示 R")
    tb.expectEqual(SC.displayString(for: .flipHorizontal), "H", "水平翻转显示 H")
    tb.expectEqual(SC.displayString(for: .flipVertical), "V", "垂直翻转显示 V")
    tb.expectEqual(SC.displayString(for: .save), "U", "保存只显示单键 U")
    tb.expectEqual(SC.displayString(for: .confirm), "↩", "确认显示 ↩（两个回车键去重）")
    tb.expectEqual(SC.displayString(for: .copy), "⌘C", "复制显示 ⌘C")
    tb.expectEqual(SC.displayString(for: .copyColor), "C", "取色显示 C")
    tb.expectEqual(SC.displayString(for: .undo), "⌘Z", "撤销显示 ⌘Z")
    tb.expectEqual(SC.displayString(for: .redo), "⇧⌘Z", "重做显示 ⇧⌘Z")
    tb.expectEqual(SC.displayString(for: .help), "?", "速查显示 ?")
    tb.expectEqual(SC.displayString(for: .cancel), "ESC", "取消显示 ESC")

    tb.expectEqual(SC.keycaps(for: .redo), ["⇧", "⌘", "Z"], "重做键帽逐个拆开 ⇧ ⌘ Z")
    tb.expectEqual(SC.keycaps(for: .undo), ["⌘", "Z"], "撤销键帽 ⌘ Z")
    tb.expectEqual(SC.keycaps(for: .tool(.rectangle)), ["1"], "无修饰键：单键帽 1")
    tb.expectEqual(SC.keycaps(for: .help), ["?"], "速查键保持单个键帽 ?")
    tb.expectEqual(SC.keycaps(for: .confirm), ["↩"], "确认键帽 ↩")

    // 修饰键显示顺序 ⌃⌥⇧⌘
    tb.expectEqual(SC.Modifiers([.command, .shift, .option, .control]).symbols, "⌃⌥⇧⌘",
                  "修饰键显示顺序 ⌃⌥⇧⌘")
    tb.expectEqual(SC.Modifiers([.command, .shift, .option, .control]).keycaps, ["⌃", "⌥", "⇧", "⌘"],
                  "修饰键逐个键帽")

    // 候选键位解析：无修饰键允许；方向键不支持（留给微调）；小键盘回车归并
    tb.expectEqual(SC.Binding.from(event: makeKeyEvent(keyCode: kVK_ANSI_1, flags: [])), SC.Binding(kVK_ANSI_1),
                  "录制候选：无修饰键 1 合法")
    tb.expectEqual(SC.Binding.from(event: makeKeyEvent(keyCode: kVK_ANSI_S, flags: .command)),
                  SC.Binding(kVK_ANSI_S, .command), "录制候选：⌘S 合法")
    tb.expectEqual(SC.Binding.from(event: makeKeyEvent(keyCode: kVK_LeftArrow, flags: [])), nil,
                  "方向键不作为快捷键候选")
    tb.expectEqual(SC.Binding.from(event: makeKeyEvent(keyCode: kVK_ANSI_KeypadEnter, flags: [])),
                  SC.Binding(kVK_Return), "小键盘回车候选归并为 ↩")
    tb.expect(SC.Binding(kVK_ANSI_Slash, .shift).isQuestionMark, "⇧/ 识别为 ?")
    tb.expect(!SC.Binding(kVK_ANSI_Slash, []).isQuestionMark, "裸 / 不是 ?")

    // MARK: 5) 配置：替换 / 冲突 / 恢复默认级联

    // 自定义键位用空闲键 Q（E 已被橡皮擦占用）
    let movedRectangle = SC.Configuration.default.replacing(.tool(.rectangle), with: SC.Binding(kVK_ANSI_Q))
    tb.expectEqual(movedRectangle.displayString(for: .tool(.rectangle)), "Q", "替换后方框显示 Q")
    tb.expectEqual(movedRectangle.command(forKeyCode: UInt16(kVK_ANSI_1), modifiers: []), nil,
                  "替换后方框原键 1 不再触发")
    tb.expectEqual(movedRectangle.command(forKeyCode: UInt16(kVK_ANSI_Q), modifiers: []), .tool(.rectangle),
                  "替换后 Q 触发方框")
    tb.expectEqual(movedRectangle.conflict(for: SC.Binding(kVK_ANSI_O), excluding: .tool(.rectangle)), .ocr,
                  "候选 O 与 OCR 冲突")
    tb.expectEqual(movedRectangle.conflict(for: SC.Binding(kVK_ANSI_2), excluding: .tool(.rectangle)),
                  .tool(.ellipse), "候选 2 与椭圆冲突")
    tb.expect(movedRectangle.conflict(for: SC.Binding(kVK_ANSI_Q), excluding: .tool(.rectangle)) == nil,
             "自己的键位不算冲突")

    var custom = SC.Configuration.default.replacing(.tool(.rectangle), with: SC.Binding(kVK_ANSI_Q))
    custom = custom.replacing(.tool(.arrow), with: SC.Binding(kVK_ANSI_1))
    tb.expectEqual(custom.displayString(for: .tool(.arrow)), "1", "箭头可占用已空出的 1")
    let cascaded = custom.resetting(.tool(.rectangle))
    tb.expectEqual(cascaded.displayString(for: .tool(.rectangle)), "1", "方框恢复默认 1")
    tb.expectEqual(cascaded.displayString(for: .tool(.arrow)), "4", "被默认键位占用的箭头级联回默认 4")
    tb.expectEqual(cascaded, .default, "级联恢复后整个配置回到默认")

    var unchanged = SC.Configuration.default.resetting(.ocr)
    tb.expectEqual(unchanged.displayString(for: .ocr), "O", "未自定义的命令恢复默认不改变键位")
    unchanged = SC.Configuration(bindings: [.save: SC.Binding(9999)]).replacing(.ocr, with: SC.Binding(kVK_ANSI_O))
    tb.expectEqual(unchanged.displayString(for: .save), "U", "非法键位构造时落回默认")

    // MARK: 6) 持久化：JSON 快照保存 / 加载 / 损坏与冲突回退

    let suite = "tShot.tests.selectionShortcuts.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let testKey = "snapshot"

    let customConfig = SC.Configuration.default
        .replacing(.save, with: SC.Binding(kVK_ANSI_S, .command))
        .replacing(.tool(.rectangle), with: SC.Binding(kVK_ANSI_Q))
    SC.save(customConfig, defaults: defaults, key: testKey)
    let loaded = SC.load(defaults: defaults, key: testKey)
    tb.expectEqual(loaded, customConfig, "保存自定义配置后能原样读回")
    tb.expectEqual(loaded.displayString(for: .save), "⌘S", "自定义保存键 ⌘S 生效")
    tb.expectEqual(loaded.displayString(for: .tool(.rectangle)), "Q", "自定义方框键 Q 生效")
    tb.expectEqual(loaded.command(forKeyCode: UInt16(kVK_ANSI_S), modifiers: .command), .save,
                  "自定义后 ⌘S 触发保存")
    tb.expectEqual(loaded.command(forKeyCode: UInt16(kVK_ANSI_U), modifiers: []), nil,
                  "自定义后 U 不再触发保存")

    // 默认配置不写持久化
    SC.save(.default, defaults: defaults, key: "defaultSnapshot")
    tb.expect(defaults.data(forKey: "defaultSnapshot") == nil, "保存默认配置不落盘")

    // 没有数据 / 损坏数据 / 版本不对 → 默认
    tb.expectEqual(SC.configuration(from: nil), .default, "无快照 → 默认")
    tb.expectEqual(SC.configuration(from: Data("not json".utf8)), .default, "损坏 JSON → 默认")
    tb.expectEqual(SC.configuration(from: Data(#"{"version":999,"bindings":{}}"#.utf8)), .default,
                  "版本不匹配 → 默认")

    // 冲突快照 → 整体回退默认
    if let data = SC.snapshotData(customConfig),
       var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       var bindings = object["bindings"] as? [String: [String: Any]] {
        bindings["tool.arrow"] = bindings["tool.rectangle"]
        object["bindings"] = bindings
        let conflicting = try? JSONSerialization.data(withJSONObject: object)
        tb.expectEqual(SC.configuration(from: conflicting), .default, "快照内键位冲突 → 整体回退默认")
    } else {
        tb.expect(false, "能解析 snapshotData 以构造冲突快照")
    }

    // 不支持的键位 → 整体回退默认；未知命令键忽略、缺失命令补默认
    if let data = SC.snapshotData(customConfig),
       var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       var bindings = object["bindings"] as? [String: [String: Any]] {
        bindings["tool.brush"] = ["keyCode": 9999, "modifiers": 0]
        object["bindings"] = bindings
        let unsupported = try? JSONSerialization.data(withJSONObject: object)
        tb.expectEqual(SC.configuration(from: unsupported), .default, "快照含不支持键位 → 整体回退默认")
    } else {
        tb.expect(false, "能解析 snapshotData 以构造非法键位快照")
    }

    var partial: [String: Any] = [
        "version": SC.currentSnapshotVersion,
        "bindings": [
            "save": ["keyCode": Int(kVK_ANSI_S), "modifiers": SC.Modifiers.command.rawValue],
            "unknown.command": ["keyCode": Int(kVK_ANSI_K), "modifiers": 0]
        ]
    ]
    if let partialData = try? JSONSerialization.data(withJSONObject: partial) {
        let restored = SC.configuration(from: partialData)
        tb.expectEqual(restored.displayString(for: .save), "⌘S", "快照里出现的命令覆盖默认")
        tb.expectEqual(restored.displayString(for: .tool(.rectangle)), "1", "快照里缺失的命令补默认")
    } else {
        tb.expect(false, "能构造部分快照")
    }
    partial = [:]

    // MARK: 7) 运行期 update / reset（写到 standard + current 缓存，结束已恢复）

    SC.resetAll()
    tb.expectEqual(SC.update(SC.Binding(kVK_ANSI_O), for: .tool(.rectangle)), .conflict(.ocr),
                  "update 冲突被拒绝")
    tb.expectEqual(SC.update(SC.Binding(kVK_ANSI_2), for: .tool(.rectangle)), .conflict(.tool(.ellipse)),
                  "update 抢椭圆默认键 2 被拒绝")
    tb.expectEqual(SC.displayString(for: .tool(.rectangle)), "1", "冲突被拒后原键不变")
    tb.expectEqual(SC.update(SC.Binding(kVK_ANSI_Q), for: .tool(.rectangle)), .updated,
                  "update 合法键位成功")
    tb.expectEqual(SC.displayString(for: .tool(.rectangle)), "Q", "update 后立即生效")
    tb.expect(SC.hasCustomBindings, "有自定义键位 → hasCustomBindings = true")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_Q), modifiers: []), .tool(.rectangle),
                  "update 后新键位参与匹配")
    tb.expectEqual(SC.load().displayString(for: .tool(.rectangle)), "Q", "update 已落盘")
    SC.resetBinding(for: .tool(.rectangle))
    tb.expectEqual(SC.displayString(for: .tool(.rectangle)), "1", "单条重置恢复默认")
    tb.expect(!SC.hasCustomBindings, "重置后无自定义键位")

    tb.expectEqual(SC.update(SC.Binding(kVK_ANSI_S, .command), for: .save), .updated,
                  "保存可录制为 ⌘S")
    tb.expectEqual(SC.displayString(for: .save), "⌘S", "保存改 ⌘S 生效")
    tb.expect(SC.hasCustomBindings, "保存改键后 hasCustomBindings = true")
    SC.resetAll()
    tb.expectEqual(SC.displayString(for: .save), "U", "resetAll 后保存回默认 U")
    tb.expectEqual(SC.update(SC.Binding(kVK_LeftArrow), for: .ocr), .unsupportedKey,
                  "不支持的键位被拒绝")
    tb.expectEqual(SC.displayString(for: .ocr), "O", "拒绝不支持键位后原键不变")
    // 取消改绑到 K 后：Esc 不再当取消（带不带修饰都不认），K（带修饰也认）才是取消
    tb.expectEqual(SC.update(SC.Binding(kVK_ANSI_K), for: .cancel), .updated, "取消可改绑 K")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_Escape), modifiers: []), nil,
                  "取消改键后裸 Esc 不再取消")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_Escape), modifiers: .shift), nil,
                  "取消改键后 Shift+Esc 不再取消")
    tb.expectEqual(SC.command(forKeyCode: UInt16(kVK_ANSI_K), modifiers: .shift), .cancel,
                  "取消改键后 K 带 Shift 也取消")
    SC.resetAll()

    // MARK: 8) 命令可用性（录制选区 / 无选区 / 无撤销）

    tb.expectEqual(SC.blockReason(for: .tool(.rectangle), isRecordingPicker: true,
                                 hasValidSelection: true, canUndo: true, canRedo: true),
                  .recordingPickerOnly, "录制选区：屏蔽标注工具快捷键")
    tb.expectEqual(SC.blockReason(for: .ocr, isRecordingPicker: true,
                                 hasValidSelection: true, canUndo: true, canRedo: true),
                  .recordingPickerOnly, "录制选区：屏蔽 OCR")
    tb.expectEqual(SC.blockReason(for: .save, isRecordingPicker: true,
                                 hasValidSelection: true, canUndo: true, canRedo: true),
                  .recordingPickerOnly, "录制选区：屏蔽保存")
    tb.expectEqual(SC.blockReason(for: .cancel, isRecordingPicker: true,
                                 hasValidSelection: false, canUndo: false, canRedo: false), nil,
                  "录制选区：允许取消")
    tb.expectEqual(SC.blockReason(for: .confirm, isRecordingPicker: true,
                                 hasValidSelection: true, canUndo: false, canRedo: false), nil,
                  "录制选区：有选区时允许确认")
    tb.expectEqual(SC.blockReason(for: .confirm, isRecordingPicker: true,
                                 hasValidSelection: false, canUndo: false, canRedo: false), .noValidSelection,
                  "录制选区：无有效选区时确认被拦")

    for command in [SC.Command.tool(.rectangle), .pin, .ocr, .longCapture, .save, .confirm, .copy,
                    .rotateClockwise, .flipHorizontal, .flipVertical] {
        tb.expectEqual(SC.blockReason(for: command, isRecordingPicker: false,
                                     hasValidSelection: false, canUndo: true, canRedo: true),
                      .noValidSelection, "无有效选区：\(command) 给轻提示而不是静默")
    }
    tb.expectEqual(SC.blockReason(for: .copyColor, isRecordingPicker: false,
                                 hasValidSelection: false, canUndo: false, canRedo: false), nil,
                  "取色不要求选区")
    tb.expectEqual(SC.blockReason(for: .help, isRecordingPicker: false,
                                 hasValidSelection: false, canUndo: false, canRedo: false), nil,
                  "速查不需要选区")
    tb.expectEqual(SC.blockReason(for: .cancel, isRecordingPicker: false,
                                 hasValidSelection: false, canUndo: false, canRedo: false), nil,
                  "取消不需要选区")
    tb.expectEqual(SC.blockReason(for: .undo, isRecordingPicker: false,
                                 hasValidSelection: true, canUndo: false, canRedo: true), .nothingToUndo,
                  "无可撤销 → nothingToUndo")
    tb.expectEqual(SC.blockReason(for: .redo, isRecordingPicker: false,
                                 hasValidSelection: true, canUndo: true, canRedo: false), .nothingToRedo,
                  "无可重做 → nothingToRedo")
    tb.expectEqual(SC.blockReason(for: .undo, isRecordingPicker: false,
                                 hasValidSelection: true, canUndo: true, canRedo: false), nil,
                  "可撤销时放行")
    tb.expectEqual(SC.blockReason(for: .bringForward, isRecordingPicker: false,
                                 hasValidSelection: true, canUndo: true, canRedo: false,
                                 hasSelectedAnnotation: false), .noSelectedAnnotation,
                  "没选中标注时上移被拦（轻提示）")
    tb.expectEqual(SC.blockReason(for: .sendBackward, isRecordingPicker: false,
                                 hasValidSelection: true, canUndo: true, canRedo: false,
                                 hasSelectedAnnotation: true), nil,
                  "选中标注时可下移")

    // MARK: 9) 标题 / 工具说明 / 悬停提示（中英，临时切语言，结束恢复）

    L10n.language = .simplifiedChinese
    var chineseTitles: [SC.Command: String] = [:]
    var chineseDetails: [SC.Command: String] = [:]
    for command in SC.allCommands {
        let title = SC.title(for: command)
        let detail = SC.detail(for: command)
        chineseTitles[command] = title
        chineseDetails[command] = detail
        tb.expect(!title.isEmpty, "中文：命令 \(command) 有标题")
        tb.expect(!detail.isEmpty, "中文：命令 \(command) 有工具说明")
    }
    tb.expectEqual(SC.title(for: .tool(.rectangle)), "方框", "中文：方框标题")
    tb.expectEqual(SC.title(for: .tool(.ellipse)), "椭圆", "中文：椭圆标题")
    tb.expectEqual(SC.title(for: .tool(.line)), "直线", "中文：直线标题")
    tb.expectEqual(SC.title(for: .tool(.eraser)), "橡皮擦", "中文：橡皮擦标题")
    tb.expectEqual(SC.title(for: .bringForward), "上移一层", "中文：上移一层标题")
    tb.expectEqual(SC.title(for: .sendBackward), "下移一层", "中文：下移一层标题")
    tb.expectEqual(SC.detail(for: .tool(.ellipse)), "拖拽绘制椭圆标注", "中文：椭圆说明")
    tb.expectEqual(SC.detail(for: .tool(.line)), "拖拽绘制直线标注", "中文：直线说明")
    tb.expectEqual(SC.displayString(for: .tool(.ellipse)), "2", "中文：椭圆键位 2")
    tb.expectEqual(SC.displayString(for: .tool(.line)), "3", "中文：直线键位 3")
    tb.expectEqual(SC.title(for: .save), "保存为文件", "中文：保存标题 = 保存为文件")
    tb.expectEqual(SC.title(for: .copy), "复制到剪贴板", "中文：复制标题")
    tb.expectEqual(SC.title(for: .copyColor), "复制光标处颜色", "中文：取色标题")
    tb.expectEqual(SC.title(for: .help), "快捷键速查", "中文：速查标题")

    tb.expectEqual(SC.tip(for: .tool(.rectangle)), "方框 (1)\n拖拽绘制矩形标注", "中文：方框悬停说明 = 说明 + 键位")
    tb.expectEqual(SC.tip(for: .save), "保存为文件 (U)\n把选区保存为 PNG 文件", "中文：保存悬停说明带单键 U")
    tb.expectEqual(SC.tip(for: .confirm),
                  "确认并复制到剪贴板 (↩)\n按「截图 → 确认动作」设置执行当前动作",
                  "中文：确认悬停说明跟随确认动作（复制）")
    tb.expectEqual(SC.tip(for: .confirm, confirmAction: .save),
                  "确认并保存到文件… (↩)\n按「截图 → 确认动作」设置执行当前动作",
                  "中文：确认悬停说明跟随确认动作（保存）")
    tb.expectEqual(SC.tip(for: .confirm, confirmAction: .pin),
                  "确认并贴到屏幕上 (↩)\n按「截图 → 确认动作」设置执行当前动作",
                  "中文：确认悬停说明跟随确认动作（贴图）")
    tb.expectEqual(SC.label(for: .tool(.rectangle)), "方框 (1)", "中文：无障碍简洁标签不带说明")
    tb.expectEqual(SC.tip(for: .copy), "复制到剪贴板 (⌘C)\n强制复制选区，不受确认动作设置影响", "中文：复制悬停说明")
    tb.expectEqual(SC.tip(for: .copyColor), "复制光标处颜色 (C)\n把光标下的像素颜色复制为 HEX", "中文：取色悬停说明")
    tb.expectEqual(SC.displayString(for: .copyResolution), "⇧⌘C", "复制分辨率默认 ⇧⌘C")
    tb.expectEqual(SC.tip(for: .copyResolution), "复制分辨率 (⇧⌘C)\n把选区的像素分辨率复制到剪贴板", "中文：复制分辨率悬停说明")
    tb.expectEqual(SC.blockReason(for: .copyResolution, isRecordingPicker: false, hasValidSelection: false, canUndo: false, canRedo: false), .noValidSelection, "复制分辨率要求有效选区")
    tb.expectEqual(SC.tip(for: .undo), "撤销 (⌘Z)\n撤销上一步标注", "中文：撤销悬停说明")
    tb.expectEqual(SC.tip(for: .redo), "重做 (⇧⌘Z)\n重做已撤销的标注", "中文：重做悬停说明")
    tb.expectEqual(SC.tip(for: .help), "快捷键速查 (?)\n打开快捷键速查", "中文：速查悬停说明")
    tb.expectEqual(SC.tip(for: .cancel), "取消 (ESC)\n关闭遮罩并退出本次截图", "中文：取消悬停说明")

    // 遮罩常驻操作提示：随状态切换，键位取当前绑定
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                    isMultiWindowPicking: false, hasValidSelection: false),
                   "拖拽框选区域 · 单击选窗口 · 按住 Shift 选多窗口 · ? 快捷键 · ESC 取消",
                   "中文：遮罩操作提示（未框选）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                    isMultiWindowPicking: false, hasValidSelection: true),
                   "↩ 确认 · ? 快捷键 · ESC 取消", "中文：遮罩操作提示（已框选）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                    isMultiWindowPicking: true, hasValidSelection: false),
                   "点击窗口 / 桌面切换选择 · 松开 Shift 完成 · ESC 取消",
                   "中文：遮罩操作提示（Shift 多窗口点选）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: true, autoOCR: false,
                                    isMultiWindowPicking: false, hasValidSelection: false),
                   "拖拽框选录制区域 · ESC 取消", "中文：遮罩操作提示（录制选区）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: true,
                                    isMultiWindowPicking: false, hasValidSelection: false),
                   "框选文字或二维码 · 松手自动识别 · ESC 取消", "中文：遮罩操作提示（全局 OCR）")

    // 操作提示分段（键帽）：键名单独成段、拼起来与纯文本完全一致
    tb.expectEqual(SC.operationHintSegments(isRecordingPicker: false, autoOCR: false,
                                            isMultiWindowPicking: false, hasValidSelection: true),
                   [.key("↩"), .text(" 确认 · "), .key("?"), .text(" 快捷键 · "), .key("ESC"), .text(" 取消")],
                   "操作提示分段：已框选 = 键帽 / 文字交替")
    tb.expectEqual(SC.operationHintSegments(isRecordingPicker: false, autoOCR: false,
                                            isMultiWindowPicking: false, hasValidSelection: false),
                   [.text("拖拽框选区域 · 单击选窗口 · 按住 Shift 选多窗口 · "),
                    .key("?"), .text(" 快捷键 · "), .key("ESC"), .text(" 取消")],
                   "操作提示分段：未框选（Shift 只是说明文字，不画键帽）")
    tb.expectEqual(SC.operationHintSegments(isRecordingPicker: true, autoOCR: false,
                                            isMultiWindowPicking: false, hasValidSelection: false),
                   [.text("拖拽框选录制区域 · "), .key("ESC"), .text(" 取消")],
                   "操作提示分段：录制选区")
    tb.expectEqual(SC.operationHintSegments(isRecordingPicker: false, autoOCR: false,
                                            isMultiWindowPicking: true, hasValidSelection: false),
                   [.text("点击窗口 / 桌面切换选择 · 松开 Shift 完成 · "), .key("ESC"), .text(" 取消")],
                   "操作提示分段：Shift 多窗口点选")
    tb.expectEqual(SC.operationHintSegments(isRecordingPicker: false, autoOCR: true,
                                            isMultiWindowPicking: false, hasValidSelection: false),
                   [.text("框选文字或二维码 · 松手自动识别 · "), .key("ESC"), .text(" 取消")],
                   "操作提示分段：全局 OCR")

    L10n.language = .english
    for command in SC.allCommands {
        let title = SC.title(for: command)
        let detail = SC.detail(for: command)
        tb.expect(!title.isEmpty, "英文：命令 \(command) 有标题")
        tb.expect(!detail.isEmpty, "英文：命令 \(command) 有工具说明")
        tb.expect(title != chineseTitles[command], "英文：命令 \(command) 标题已本地化")
        tb.expect(detail != chineseDetails[command], "英文：命令 \(command) 说明已本地化")
        tb.expect(!scContainsCJK(title), "英文：命令 \(command) 标题无中文残留（\(title)）")
        tb.expect(!scContainsCJK(detail), "英文：命令 \(command) 说明无中文残留（\(detail)）")
    }
    tb.expectEqual(SC.title(for: .tool(.rectangle)), "Rectangle", "英文：Rectangle 标题")
    tb.expectEqual(SC.title(for: .tool(.ellipse)), "Ellipse", "英文：Ellipse 标题")
    tb.expectEqual(SC.title(for: .tool(.line)), "Line", "英文：Line 标题")
    tb.expectEqual(SC.tip(for: .tool(.ellipse)), "Ellipse (2)\nDrag to draw an ellipse", "英文：椭圆悬停说明")
    tb.expectEqual(SC.tip(for: .tool(.line)), "Line (3)\nDrag to draw a straight line", "英文：直线悬停说明")
    tb.expectEqual(SC.title(for: .save), "Save to File", "英文：Save 标题 = Save to File")
    tb.expectEqual(SC.title(for: .pin), "Pin to screen", "英文：Pin 标题")
    tb.expectEqual(SC.title(for: .help), "Keyboard Shortcuts", "英文：速查标题")
    tb.expectEqual(SC.tip(for: .tool(.rectangle)), "Rectangle (1)\nDrag to draw a rectangle",
                  "英文：方框悬停说明 = 说明 + 键位")
    tb.expectEqual(SC.tip(for: .save), "Save to File (U)\nSave the selection as a PNG file",
                  "英文：保存悬停说明带单键 U")
    tb.expectEqual(SC.tip(for: .confirm),
                  "Confirm & Copy to Clipboard (↩)\nRuns the action set in Capture → Confirm action",
                  "英文：确认悬停说明跟随确认动作（复制）")
    tb.expectEqual(SC.tip(for: .confirm, confirmAction: .save),
                  "Confirm & Save to File… (↩)\nRuns the action set in Capture → Confirm action",
                  "英文：确认悬停说明跟随确认动作（保存）")
    tb.expectEqual(SC.tip(for: .ocr), "Recognize text or QR code (O)\nRecognize text and QR codes / barcodes in the selection",
                  "英文：OCR 悬停说明带 O")
    tb.expectEqual(SC.tip(for: .longCapture),
                  "Scrolling capture (scroll & stitch) (S)\nScroll and stitch into a long screenshot",
                  "英文：长截图悬停说明带 S")
    tb.expectEqual(SC.tip(for: .pin), "Pin to screen (T)\nPin the selection on screen", "英文：贴图悬停说明带 T")

    // 英文遮罩操作提示（无中文残留）
    let hintIdleEN = SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                      isMultiWindowPicking: false, hasValidSelection: false)
    tb.expectEqual(hintIdleEN,
                   "Drag to select · Click a window · Hold Shift for multi-window · ? shortcuts · ESC to cancel",
                   "英文：遮罩操作提示（未框选）")
    tb.expect(!scContainsCJK(hintIdleEN), "英文：遮罩操作提示无中文残留")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                    isMultiWindowPicking: false, hasValidSelection: true),
                   "↩ to confirm · ? shortcuts · ESC to cancel", "英文：遮罩操作提示（已框选）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: false,
                                    isMultiWindowPicking: true, hasValidSelection: false),
                   "Click windows / desktop to toggle · Release Shift to finish · ESC to cancel",
                   "英文：遮罩操作提示（Shift 多窗口点选）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: true, autoOCR: false,
                                    isMultiWindowPicking: false, hasValidSelection: false),
                   "Drag to select recording area · ESC to cancel", "英文：遮罩操作提示（录制选区）")
    tb.expectEqual(SC.operationHint(isRecordingPicker: false, autoOCR: true,
                                    isMultiWindowPicking: false, hasValidSelection: false),
                   "Drag over text or a QR code · Release to run OCR · ESC to cancel",
                   "英文：遮罩操作提示（全局 OCR）")

    for action in ConfirmAction.allCases {
        let title = SC.confirmTitle(for: action)
        tb.expect(!title.isEmpty && !scContainsCJK(title), "英文：确认动作 \(action) 标题已本地化")
    }
    L10n.language = .simplifiedChinese
    tb.expectEqual(SC.confirmTitle(for: .saveToDirectory), "确认并保存到默认目录", "中文：确认动作（存目录）")
    tb.expectEqual(SC.confirmTitle(for: .copy), "确认并复制到剪贴板", "中文：确认动作（复制）")
    tb.expectEqual(SC.confirmTitle(for: .save), "确认并保存到文件…", "中文：确认动作（保存）")
    tb.expectEqual(SC.confirmTitle(for: .pin), "确认并贴到屏幕上", "中文：确认动作（贴图）")

    if tb.failures == 0 {
        print("✅ SelectionShortcuts \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionShortcuts \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
