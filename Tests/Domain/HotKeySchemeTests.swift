import Carbon.HIToolbox
import Cocoa

private let tb = TestBed("HotKeySchemeTests.swift")

// 快捷键方案单测：
// - 两套内置方案（轻快两键 ⌃ + 字母 / 稳妥三键 原 ⌥⌘ 一套）的预设、iShot 对齐、避开系统保留；
// - 用户方案：另存 / 重命名 / 删除 / 切换 / 手动改键自动进「我的快捷键」；
// - 旧版单个自定义键位迁移（旧默认 → 两键；旧自定义 → 保留为「我的快捷键」）；
// - 整套切换（逐槽应用 + 失败回滚）；
// - 冲突体检（方案内重复 / macOS 保留黑名单 / 注册探测被拒 / 无冲突通过）。

private func schemeTestDefaults() -> (defaults: UserDefaults, suite: String) {
    let name = "tShot.hotkeySchemeTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return (defaults, name)
}

private func cleanUp(_ suite: String) {
    UserDefaults().removePersistentDomain(forName: suite)
}

private func cfg(_ code: Int, _ modifiers: Int) -> HotKeyConfig {
    HotKeyConfig(keyCode: UInt32(code), modifiers: UInt32(modifiers))
}

func runHotKeySchemeTests() -> Int {
    tb.failures = 0
    tb.checks = 0
    L10n.language = .simplifiedChinese

    // ============================================================
    // MARK: - 1) 内置方案预设（两套）
    // ============================================================

    do {
        tb.expectEqual(HotKeySchemePreset.allCases.map(\.rawValue), ["preset.twoKey", "preset.threeKey"],
                       "两个内置方案 id")
        let twoKey = HotKeySchemePreset.twoKey.scheme
        let threeKey = HotKeySchemePreset.threeKey.scheme
        tb.expect(twoKey.isBuiltIn && threeKey.isBuiltIn, "两套预设都标为内置")

        // 轻快两键 = 各槽位 defaultConfig（⌃ + 字母）
        var twoKeyOK = true
        var threeKeyOK = true
        for slot in HotKeySlot.allCases {
            if twoKey.bindings[slot] != slot.defaultConfig { twoKeyOK = false }
            if threeKey.bindings[slot] != slot.legacyDefaultConfig { threeKeyOK = false }
        }
        tb.expect(twoKeyOK, "轻快两键 = 十个槽位的新默认（⌃ + 字母）")
        tb.expect(threeKeyOK, "稳妥三键 = 十个槽位的旧默认（⌥⌘ 一套）")
        tb.expectEqual(twoKey.bindings.count, 10, "轻快两键 10 个槽位齐全")
        tb.expectEqual(threeKey.bindings.count, 10, "稳妥三键 10 个槽位齐全")

        // 两键方案：全带 ⌃、两键（修饰键只有 control，无 ⌘/⌥/⇧）、键位为字母
        var allTwoKey = true
        var allThreeKey = true
        for (slot, config) in twoKey.bindings {
            if config.modifiers != UInt32(controlKey) || !config.isValid { allTwoKey = false }
            tb.expect(config.displayString == "⌃" + config.keySymbol && config.displayString.count == 2,
                      "两键显示串为两个字 \(slot.rawValue): \(config.displayString)")
        }
        for (slot, config) in threeKey.bindings {
            if (config.modifiers & UInt32(controlKey)) != 0 { allThreeKey = false }
            if config.modifiers & UInt32(optionKey | cmdKey) != UInt32(optionKey | cmdKey) { allThreeKey = false }
            tb.expect(config.isValid, "三键 \(slot.rawValue) 有效")
        }
        tb.expect(allTwoKey, "两键方案每项只带 ⌃ 且有效")
        tb.expect(allThreeKey, "三键方案每项带 ⌥⌘（且不带 ⌃）")

        // 对齐 iShot 3.0.0（macOS 15+ 默认 ⌃ + 字母）：区域截图 ⌃A / 录屏 ⌃W / OCR ⌃O
        tb.expectEqual(twoKey.bindings[.capture], cfg(kVK_ANSI_A, controlKey), "截图对齐 iShot：⌃A")
        tb.expectEqual(twoKey.bindings[.recording], cfg(kVK_ANSI_W, controlKey), "录屏对齐 iShot：⌃W")
        tb.expectEqual(twoKey.bindings[.ocr], cfg(kVK_ANSI_O, controlKey), "OCR 对齐 iShot：⌃O")

        // 方案内无重复
        tb.expect(HotKeyConflict.duplicates(in: twoKey.bindings).isEmpty, "两键方案内部无重复")
        tb.expect(HotKeyConflict.duplicates(in: threeKey.bindings).isEmpty, "三键方案内部无重复")
        // 两套方案互相也不撞（切方案不会自己打架）
        var mixed = twoKey.bindings
        for slot in HotKeySlot.allCases {
            if let other = threeKey.bindings[slot], HotKeyConflict.same(other, mixed[slot] ?? other) { mixed[slot] = nil }
        }
        tb.expect(HotKeyConflict.duplicates(in: mixed).isEmpty, "两键与三键同槽位互不撞键")

        // 两套方案都不碰 macOS 保留组合
        for (label, scheme) in [("两键", twoKey), ("三键", threeKey)] {
            for slot in HotKeySlot.allCases {
                let config = scheme.bindings[slot]!
                tb.expect(HotKeyConflict.systemReservedID(for: config) == nil,
                          "\(label)方案 \(slot.rawValue) \(config.displayString) 不在系统保留黑名单")
            }
            tb.expect(HotKeyConflict.issues(in: scheme.bindings, probe: nil).isEmpty,
                      "\(label)方案无冲突（无探测）")
        }

        // 内置方案名随语言
        tb.expectEqual(HotKeySchemePreset.twoKey.displayName, "轻快两键", "中文名：轻快两键")
        tb.expectEqual(HotKeySchemePreset.threeKey.displayName, "稳妥三键", "中文名：稳妥三键")
        L10n.language = .english
        tb.expectEqual(HotKeySchemePreset.twoKey.displayName, "Quick Two-Key", "英文名：Quick Two-Key")
        tb.expectEqual(HotKeySchemePreset.threeKey.displayName, "Classic Three-Key", "英文名：Classic Three-Key")
        tb.expectEqual(HotKeySchemeStore.displayName(of: twoKey), "Quick Two-Key", "内置方案显示名走 L10n")
        L10n.language = .simplifiedChinese
    }

    // ============================================================
    // MARK: - 2) 系统保留黑名单
    // ============================================================

    do {
        let reservedCases: [(String, HotKeyConfig)] = [
            ("spotlight", cfg(kVK_Space, cmdKey)),
            ("emojiPicker", cfg(kVK_Space, cmdKey | controlKey)),
            ("inputSourceSwitch", cfg(kVK_Space, controlKey)),
            ("appSwitcher", cfg(kVK_Tab, cmdKey)),
            ("forceQuit", cfg(kVK_Escape, optionKey | cmdKey)),
            ("lockScreen", cfg(kVK_ANSI_Q, cmdKey | controlKey)),
            ("toggleFullScreen", cfg(kVK_ANSI_F, cmdKey | controlKey)),
            ("screenshot3", cfg(kVK_ANSI_3, cmdKey | shiftKey)),
            ("screenshot4", cfg(kVK_ANSI_4, cmdKey | shiftKey)),
            ("screenshot5", cfg(kVK_ANSI_5, cmdKey | shiftKey)),
            ("space1", cfg(kVK_ANSI_1, controlKey)),
            ("space1", cfg(kVK_ANSI_1, controlKey)),
            ("space9", cfg(kVK_ANSI_9, controlKey)),
            ("spaceLeft", cfg(kVK_LeftArrow, controlKey)),
            ("spaceRight", cfg(kVK_RightArrow, controlKey)),
            ("missionControl", cfg(kVK_UpArrow, controlKey)),
            ("appWindows", cfg(kVK_DownArrow, controlKey)),
            ("ctrlF1", cfg(kVK_F1, controlKey)),
            ("ctrlF8", cfg(kVK_F8, controlKey)),
        ]
        for (expected, config) in reservedCases {
            tb.expectEqual(HotKeyConflict.systemReservedID(for: config), expected,
                           "\(config.displayString) 命中系统保留规则 \(expected)")
        }
        // 无关修饰位（如额外高位）不影响判定
        let withNoise = HotKeyConfig(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey) | UInt32(1 << 22))
        tb.expectEqual(HotKeyConflict.systemReservedID(for: withNoise), "spotlight", "无关修饰位不误判")
        // 不在黑名单里的常见组合
        tb.expect(HotKeyConflict.systemReservedID(for: cfg(kVK_ANSI_A, controlKey)) == nil, "⌃A 不在黑名单")
        tb.expect(HotKeyConflict.systemReservedID(for: cfg(kVK_ANSI_W, optionKey | cmdKey)) == nil, "⌥⌘W 不在黑名单")
        tb.expect(HotKeyConflict.systemReservedID(for: cfg(kVK_ANSI_A, cmdKey | shiftKey)) == nil, "⇧⌘A 不在黑名单")
        tb.expect(HotKeyConflict.systemReservedID(for: cfg(kVK_F5, cmdKey)) == nil, "⌘F5 不在黑名单")
    }

    // ============================================================
    // MARK: - 3) 冲突体检 issues：内部重复 / 系统保留 / 探测被拒 / 无冲突
    // ============================================================

    do {
        let base = HotKeySchemePreset.twoKey.bindings

        // 无冲突：探测都返回 nil
        var probed: [HotKeyConfig] = []
        let clean = HotKeyConflict.issues(in: base) { config in
            probed.append(config)
            return nil
        }
        tb.expect(clean.isEmpty, "两键方案探测通过 → 无冲突")
        tb.expectEqual(probed.count, 10, "探测覆盖十个槽位")

        // 内部重复：录屏与全屏录屏都绑 ⌃W → 两个槽位各报一条、互相指向
        var dup = base
        dup[.fullScreenRecording] = cfg(kVK_ANSI_W, controlKey)
        let dupIssues = HotKeyConflict.issues(in: dup, probe: nil)
        let recDup = dupIssues.first { $0.slot == .recording }
        let recDup2 = dupIssues.first { $0.slot == .fullScreenRecording }
        tb.expectEqual(recDup?.kind, .duplicateInScheme(.fullScreenRecording), "录屏报「与全屏录屏重复」")
        tb.expectEqual(recDup2?.kind, .duplicateInScheme(.recording), "全屏录屏报「与录屏重复」")
        tb.expectEqual(dupIssues.count, 2, "重复只在两个槽位上各报一条")
        tb.expectEqual(HotKeyConflict.describe(dupIssues).count, 1, "冲突清单里同一对重复只列一行")
        let line = HotKeyConflict.describe(dupIssues).first ?? ""
        tb.expectContains(line, "录屏 ⌃W", "清单行含槽位名与显示串")
        tb.expectContains(line, "冲突", "清单行含冲突说明")

        // 系统保留：把截图改成 ⌘Space / ⌃1 / ⌃⌘Q
        var reserved = base
        reserved[.capture] = cfg(kVK_Space, cmdKey)
        reserved[.fullScreen] = cfg(kVK_ANSI_1, controlKey)
        reserved[.ocr] = cfg(kVK_ANSI_Q, cmdKey | controlKey)
        let reservedIssues = HotKeyConflict.issues(in: reserved, probe: nil)
        tb.expectEqual(reservedIssues.count, 3, "三条系统保留各报一条")
        tb.expectEqual(reservedIssues.first { $0.slot == .capture }?.kind, .systemReserved("spotlight"),
                       "⌘Space → spotlight")
        tb.expectEqual(reservedIssues.first { $0.slot == .fullScreen }?.kind, .systemReserved("space1"),
                       "⌃1 → space1")
        tb.expectEqual(reservedIssues.first { $0.slot == .ocr }?.kind, .systemReserved("lockScreen"),
                       "⌃⌘Q → lockScreen")
        tb.expectEqual(HotKeyConflict.describe(reservedIssues).count, 3, "三条系统保留都进清单")
        tb.expectEqual(reservedIssues.first?.slot, .capture, "issues 按槽位声明顺序")

        // 探测被拒：只影响探测返回非 nil 的那个槽位
        let rejection: Int32 = -9878
        let rejectedConfig = cfg(kVK_ANSI_W, controlKey)
        let rejected = HotKeyConflict.issues(in: base) { config in
            HotKeyConflict.same(config, rejectedConfig) ? rejection : nil
        }
        tb.expectEqual(rejected.count, 1, "探测被拒只报一条")
        tb.expectEqual(rejected.first?.slot, .recording, "被拒的是录屏槽位")
        tb.expectEqual(rejected.first?.kind, .registrationRejected(rejection), "原因带 OSStatus")
        tb.expectContains(HotKeyConflict.describe(rejected).first ?? "", "占用", "探测被拒清单文案含「占用」")

        // 不合规配置（无修饰键）
        var invalid = base
        invalid[.pin] = HotKeyConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: 0)
        let invalidIssues = HotKeyConflict.issues(in: invalid, probe: nil)
        tb.expectEqual(invalidIssues.count, 1, "不合规只报一条")
        tb.expectEqual(invalidIssues.first?.kind, .invalidConfig, "原因 = invalidConfig")
        tb.expectEqual(invalidIssues.first?.slot, .pin, "不合规槽位 = 贴图")

        // 红字短文案
        tb.expectEqual(HotKeyConflict.shortReason(for: recDup!), "与「全屏录屏」冲突", "重复红字")
        tb.expectEqual(HotKeyConflict.shortReason(for: reservedIssues.first { $0.slot == .capture }!),
                       "macOS 系统保留", "系统保留红字")
        tb.expectEqual(HotKeyConflict.shortReason(for: rejected.first!), "可能被其他 App 占用", "占用红字")
        tb.expectEqual(HotKeyConflict.shortReason(for: invalidIssues.first!), "键位不合规", "不合规红字")
        L10n.language = .english
        tb.expectEqual(HotKeyConflict.shortReason(for: reservedIssues.first { $0.slot == .capture }!),
                       "Reserved by macOS", "系统保留红字（英）")
        tb.expectEqual(HotKeyConflict.shortReason(for: rejected.first!), "May be used by another app", "占用红字（英）")
        L10n.language = .simplifiedChinese

        // 真实探测：不合规配置直接 paramErr，不会去注册
        let probeStatus = HotKeyRegistrationProbe.probe(HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: 0))
        tb.expect(probeStatus != noErr, "不合规配置探测被拒（paramErr）")
    }

    // ============================================================
    // MARK: - 4) 方案存取 / 用户方案增删改（隔离 UserDefaults）
    // ============================================================

    do {
        let (defaults, suite) = schemeTestDefaults()
        defer { cleanUp(suite) }
        let base = HotKeySchemePreset.twoKey.bindings

        // 全新环境：默认方案 = 轻快两键，只有 2 套内置
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "preset.twoKey", "全新：默认轻快两键")
        tb.expectEqual(HotKeySchemeStore.allSchemes(defaults: defaults).map(\.id),
                       ["preset.twoKey", "preset.threeKey"], "全新：只有 2 套内置方案")
        tb.expect(HotKeySchemeStore.userSchemes(defaults: defaults).isEmpty, "全新：没有用户方案")
        tb.expect(HotKeySchemeStore.isBuiltIn(id: "preset.twoKey"), "两键是内置")
        tb.expect(HotKeySchemeStore.isBuiltIn(id: "preset.threeKey"), "三键是内置")
        tb.expect(!HotKeySchemeStore.isBuiltIn(id: "user.1"), "用户方案不是内置")

        // 另存为命名方案
        let saved = HotKeySchemeStore.createUserScheme(name: "  工作  ", bindings: base, defaults: defaults)
        tb.expect(saved != nil, "另存方案成功")
        tb.expectEqual(saved?.name, "工作", "名字自动去首尾空白")
        tb.expectEqual(saved?.id, "user.1", "第一个用户方案 id = user.1")
        tb.expectEqual(saved?.isBuiltIn, false, "用户方案不是内置")
        tb.expectEqual(saved?.bindings, base, "保存的绑定与当前一致")
        tb.expect(HotKeySchemeStore.createUserScheme(name: "", bindings: base, defaults: defaults) == nil,
                  "空名字被拒")
        tb.expect(HotKeySchemeStore.createUserScheme(name: "   ", bindings: base, defaults: defaults) == nil,
                  "纯空白名字被拒")
        tb.expect(HotKeySchemeStore.createUserScheme(name: "工作", bindings: base, defaults: defaults) == nil,
                  "重名被拒")
        var custom = base
        custom[.capture] = cfg(kVK_ANSI_K, controlKey)
        let second = HotKeySchemeStore.createUserScheme(name: "备用", bindings: custom, defaults: defaults)
        tb.expectEqual(second?.id, "user.2", "第二个用户方案 id = user.2")
        tb.expectEqual(HotKeySchemeStore.allSchemes(defaults: defaults).map(\.id),
                       ["preset.twoKey", "preset.threeKey", "user.1", "user.2"],
                       "方案列表 = 2 内置 + 用户方案（按保存顺序）")

        // JSON 往返（重建解码）
        let reloaded = HotKeySchemeStore.userSchemes(defaults: defaults)
        tb.expectEqual(reloaded.count, 2, "写盘后可读回 2 套用户方案")
        tb.expectEqual(reloaded.last?.bindings, custom, "绑定 JSON 往返保持")
        tb.expectEqual(reloaded.last?.bindings[.capture], cfg(kVK_ANSI_K, controlKey), "自定义槽位往返保持")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "user.2", defaults: defaults)?.name, "备用", "按 id 取用户方案")

        // 切换当前方案
        HotKeySchemeStore.setActive(id: "user.2", defaults: defaults)
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "user.2", "切到用户方案")
        tb.expectEqual(HotKeySchemeStore.activeScheme(defaults: defaults).id, "user.2", "activeScheme 跟随")
        HotKeySchemeStore.setActive(id: "preset.threeKey", defaults: defaults)
        tb.expectEqual(HotKeySchemeStore.activeScheme(defaults: defaults).bindings[.capture],
                       cfg(kVK_ANSI_A, optionKey | cmdKey), "切到三键方案 → 取到旧默认 ⌥⌘A")
        // active id 指向不存在的方案 → 回退轻快两键
        HotKeySchemeStore.setActive(id: "user.gone", defaults: defaults)
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "preset.twoKey",
                       "active 指向不存在的方案 → 回退轻快两键")

        // 默认键位（单槽恢复默认）：内置方案取该方案原值；用户方案取两键默认
        HotKeySchemeStore.setActive(id: "preset.threeKey", defaults: defaults)
        tb.expectEqual(HotKeySchemeStore.defaultConfig(for: .capture, defaults: defaults),
                       cfg(kVK_ANSI_A, optionKey | cmdKey), "内置三键方案下 恢复默认 = ⌥⌘A")
        HotKeySchemeStore.setActive(id: "user.1", defaults: defaults)
        tb.expectEqual(HotKeySchemeStore.defaultConfig(for: .capture, defaults: defaults),
                       cfg(kVK_ANSI_A, controlKey), "用户方案下 恢复默认 = ⌃A")
        tb.expectEqual(HotKeySchemeStore.defaultConfig(for: .pin, defaults: defaults),
                       cfg(kVK_ANSI_P, controlKey), "用户方案下 贴图恢复默认 = ⌃P")

        // 重命名
        tb.expect(HotKeySchemeStore.renameUserScheme(id: "user.1", to: "办公", defaults: defaults), "重命名成功")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "user.1", defaults: defaults)?.name, "办公", "名字已改")
        tb.expect(!HotKeySchemeStore.renameUserScheme(id: "user.1", to: "  ", defaults: defaults), "空名字不可改")
        tb.expect(!HotKeySchemeStore.renameUserScheme(id: "user.1", to: "备用", defaults: defaults), "与别的方案重名不可改")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "user.1", defaults: defaults)?.name, "办公", "重名失败不改原名")
        tb.expect(HotKeySchemeStore.renameUserScheme(id: "user.1", to: "办公", defaults: defaults), "改成自己原名可以")
        tb.expect(!HotKeySchemeStore.renameUserScheme(id: "preset.twoKey", to: "x", defaults: defaults), "内置方案不可改名")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "preset.twoKey", defaults: defaults)?.isBuiltIn, true, "内置仍是内置")

        // 删除
        tb.expect(!HotKeySchemeStore.deleteUserScheme(id: "preset.twoKey", defaults: defaults), "内置方案不可删")
        tb.expect(!HotKeySchemeStore.deleteUserScheme(id: "preset.threeKey", defaults: defaults), "内置三键不可删")
        tb.expect(!HotKeySchemeStore.deleteUserScheme(id: "user.99", defaults: defaults), "不存在的方案删不掉")
        // 删非当前方案：当前不变
        HotKeySchemeStore.setActive(id: "user.2", defaults: defaults)
        tb.expect(HotKeySchemeStore.deleteUserScheme(id: "user.1", defaults: defaults), "删非当前用户方案")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "user.2", "删非当前不影响 active")
        // 删当前方案 → 回退轻快两键
        tb.expect(HotKeySchemeStore.deleteUserScheme(id: "user.2", defaults: defaults), "删当前用户方案")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "preset.twoKey", "删当前 → 回退两键")
        tb.expect(HotKeySchemeStore.userSchemes(defaults: defaults).isEmpty, "用户方案删空")
        // 删除后再存：id 从 user.1 重新排
        let again = HotKeySchemeStore.createUserScheme(name: "再来", bindings: base, defaults: defaults)
        tb.expectEqual(again?.id, "user.1", "删空后新方案 id 复用 user.1")
    }

    // ============================================================
    // MARK: - 5) 手动改键 → 自动进入/更新「我的快捷键」
    // ============================================================

    do {
        let (defaults, suite) = schemeTestDefaults()
        defer { cleanUp(suite) }
        let base = HotKeySchemePreset.twoKey.bindings

        // 在默认（轻快两键）上改回原值：什么都不动，仍是内置
        let same = HotKeySchemeStore.recordManualEdit(slot: .capture, config: base[.capture]!, defaults: defaults)
        tb.expectEqual(same.id, "preset.twoKey", "改回原值不切方案")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "preset.twoKey", "仍内置两键")
        tb.expect(HotKeySchemeStore.userSchemes(defaults: defaults).isEmpty, "没有生成用户方案")

        // 改一键 → 自动建「我的快捷键」并切过去
        let customCapture = cfg(kVK_ANSI_K, controlKey)
        let mine = HotKeySchemeStore.recordManualEdit(slot: .capture, config: customCapture, defaults: defaults)
        tb.expectEqual(mine.id, "user.mine", "自动方案 id = user.mine")
        tb.expectEqual(mine.name, "我的快捷键", "自动方案名 = 我的快捷键")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "user.mine", "自动切到我的快捷键")
        tb.expectEqual(mine.bindings[.capture], customCapture, "改过的截图槽位进方案")
        tb.expectEqual(mine.bindings[.ocr], base[.ocr], "其它槽位 = 原内置方案值")
        tb.expectEqual(mine.bindings.count, 10, "方案十个槽位齐全")

        // 再改一键 → 原地更新同一方案，不新增
        let customOCR = cfg(kVK_ANSI_M, controlKey)
        let mine2 = HotKeySchemeStore.recordManualEdit(slot: .ocr, config: customOCR, defaults: defaults)
        tb.expectEqual(mine2.id, "user.mine", "第二次改键仍是 user.mine")
        tb.expectEqual(mine2.bindings[.ocr], customOCR, "OCR 改动写入同一方案")
        tb.expectEqual(mine2.bindings[.capture], customCapture, "之前的截图改动保留")
        tb.expectEqual(HotKeySchemeStore.userSchemes(defaults: defaults).count, 1, "用户方案仍只有 1 个")

        // 切回内置三键，再改一键 → 基于三键方案生成（替换 user.mine）并切过去
        HotKeySchemeStore.setActive(id: "preset.threeKey", defaults: defaults)
        let customPin = cfg(kVK_ANSI_J, controlKey | shiftKey)
        let mine3 = HotKeySchemeStore.recordManualEdit(slot: .pin, config: customPin, defaults: defaults)
        tb.expectEqual(mine3.id, "user.mine", "仍复用 user.mine")
        tb.expectEqual(mine3.bindings[.pin], customPin, "贴图 = 新改的值")
        tb.expectEqual(mine3.bindings[.capture], HotKeySchemePreset.threeKey.bindings[.capture],
                       "其余槽位基于当时的内置三键方案")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: defaults), "user.mine", "切到我的快捷键")
        tb.expectEqual(HotKeySchemeStore.userSchemes(defaults: defaults).count, 1, "替换不新增")

        // 命名用户方案上改键 → 原地更新那个方案
        let named = HotKeySchemeStore.createUserScheme(name: "工作", bindings: base, defaults: defaults)!
        HotKeySchemeStore.setActive(id: named.id, defaults: defaults)
        let edited = HotKeySchemeStore.recordManualEdit(slot: .history, config: cfg(kVK_ANSI_U, controlKey), defaults: defaults)
        tb.expectEqual(edited.id, named.id, "命名方案上改键仍留在该方案")
        tb.expectEqual(edited.bindings[.history], cfg(kVK_ANSI_U, controlKey), "命名方案槽位已更新")
        tb.expectEqual(HotKeySchemeStore.scheme(id: named.id, defaults: defaults)?.bindings[.history],
                       cfg(kVK_ANSI_U, controlKey), "命名方案改动已落盘")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "user.mine", defaults: defaults)?.bindings[.pin], customPin,
                       "改命名方案不动我的快捷键")
        L10n.language = .english
        let (defaultsEN, suiteEN) = schemeTestDefaults()
        defer { cleanUp(suiteEN) }
        let mineEN = HotKeySchemeStore.recordManualEdit(slot: .capture, config: customCapture, defaults: defaultsEN)
        tb.expectEqual(mineEN.name, "My Shortcuts", "英文环境：My Shortcuts")
        L10n.language = .simplifiedChinese
    }

    // ============================================================
    // MARK: - 6) 旧版迁移（旧默认 → 两键；旧自定义 → 保留为「我的快捷键」）
    // ============================================================

    do {
        // 6.1 全新（什么都没存）：迁移后仍是轻快两键，load 给两键默认
        let (fresh, freshSuite) = schemeTestDefaults()
        defer { cleanUp(freshSuite) }
        let loaded = HotKeyConfig.load(slot: .capture, defaults: fresh)
        tb.expectEqual(loaded, cfg(kVK_ANSI_A, controlKey), "全新：load 截图 = ⌃A")
        tb.expectEqual(fresh.integer(forKey: HotKeySchemeStore.migrationKey), 1, "全新：迁移版本写到 1")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: fresh), "preset.twoKey", "全新：active = 两键")
        tb.expect(HotKeySchemeStore.userSchemes(defaults: fresh).isEmpty, "全新：没有用户方案")

        // 6.2 旧版没自定义过：十个槽位存的都是旧默认三键 → 迁移到两键并清掉旧值
        let (legacyUser, legacySuite) = schemeTestDefaults()
        defer { cleanUp(legacySuite) }
        for slot in HotKeySlot.allCases { slot.legacyDefaultConfig.save(slot: slot, defaults: legacyUser) }
        let migratedCapture = HotKeyConfig.load(slot: .capture, defaults: legacyUser)
        tb.expectEqual(migratedCapture, cfg(kVK_ANSI_A, controlKey), "旧默认：截图迁成 ⌃A")
        tb.expectEqual(HotKeyConfig.load(slot: .ocr, defaults: legacyUser), cfg(kVK_ANSI_O, controlKey),
                       "旧默认：OCR 迁成 ⌃O")
        tb.expectEqual(HotKeyConfig.load(slot: .fullScreenRecording, defaults: legacyUser),
                       cfg(kVK_ANSI_V, controlKey), "旧默认：全屏录屏迁成 ⌃V")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: legacyUser), "preset.twoKey",
                       "旧默认：active = 两键")
        tb.expect(HotKeySchemeStore.userSchemes(defaults: legacyUser).isEmpty, "旧默认：不生成用户方案")
        tb.expect(HotKeyConfig.stored(slot: .capture, defaults: legacyUser) == nil, "旧默认值已清掉（不残留）")
        tb.expect(HotKeyConfig.stored(slot: .pin, defaults: legacyUser) == nil, "旧默认贴图值已清掉")
        // 全部十个槽位读出来都是新两键默认
        var allNew = true
        for slot in HotKeySlot.allCases {
            if HotKeyConfig.load(slot: slot, defaults: legacyUser) != slot.defaultConfig { allNew = false }
        }
        tb.expect(allNew, "旧默认：十个槽位都升级到两键默认")

        // 6.3 旧版自定义过两个键（截图 ⌃⌥K、贴图 ⌥⌘⇧P），其余是旧默认 → 自定义保留，其余升两键
        let (customUser, customSuite) = schemeTestDefaults()
        defer { cleanUp(customSuite) }
        for slot in HotKeySlot.allCases { slot.legacyDefaultConfig.save(slot: slot, defaults: customUser) }
        let legacyCustomCapture = cfg(kVK_ANSI_K, controlKey | optionKey)
        let legacyCustomPin = cfg(kVK_ANSI_P, optionKey | cmdKey | shiftKey)
        legacyCustomCapture.save(slot: .capture, defaults: customUser)
        legacyCustomPin.save(slot: .pin, defaults: customUser)
        let restoredCapture = HotKeyConfig.load(slot: .capture, defaults: customUser)
        tb.expectEqual(restoredCapture, legacyCustomCapture, "旧自定义截图原样保留")
        tb.expectEqual(HotKeyConfig.load(slot: .pin, defaults: customUser), legacyCustomPin, "旧自定义贴图原样保留")
        tb.expectEqual(HotKeyConfig.load(slot: .ocr, defaults: customUser), cfg(kVK_ANSI_O, controlKey),
                       "其余槽位（旧默认）升到 ⌃O")
        tb.expectEqual(HotKeyConfig.load(slot: .history, defaults: customUser), cfg(kVK_ANSI_H, controlKey),
                       "其余槽位（旧默认）升到 ⌃H")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: customUser), "user.mine",
                       "有旧自定义：active = 我的快捷键")
        let schemes = HotKeySchemeStore.userSchemes(defaults: customUser)
        tb.expectEqual(schemes.count, 1, "有旧自定义：生成 1 个用户方案")
        let mine = schemes.first
        tb.expectEqual(mine?.name, "我的快捷键", "迁移方案名 = 我的快捷键")
        tb.expectEqual(mine?.bindings[.capture], legacyCustomCapture, "迁移方案保留旧自定义截图")
        tb.expectEqual(mine?.bindings[.pin], legacyCustomPin, "迁移方案保留旧自定义贴图")
        tb.expectEqual(mine?.bindings[.ocr], cfg(kVK_ANSI_O, controlKey), "迁移方案其余槽位 = 两键默认")
        tb.expectEqual(mine?.bindings.count, 10, "迁移方案十个槽位齐全")
        // 迁移后槽位存量值 = 迁移方案的值（load 读到的就是这套）
        tb.expectEqual(HotKeyConfig.stored(slot: .ocr, defaults: customUser), cfg(kVK_ANSI_O, controlKey),
                       "迁移后槽位值写回两键默认")

        // 6.4 幂等：再调一次不会改状态；之后手改仍走正常 recordManualEdit
        HotKeySchemeStore.migrateIfNeeded(defaults: customUser)
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: customUser), "user.mine", "重复迁移不改 active")
        tb.expectEqual(HotKeySchemeStore.userSchemes(defaults: customUser).count, 1, "重复迁移不新增方案")
        let afterEdit = HotKeySchemeStore.recordManualEdit(slot: .history, config: cfg(kVK_ANSI_U, controlKey),
                                                           defaults: customUser)
        tb.expectEqual(afterEdit.id, "user.mine", "迁移后手改仍更新我的快捷键")
        tb.expectEqual(HotKeySchemeStore.userSchemes(defaults: customUser).count, 1, "迁移后手改不新增方案")

        // 6.5 存量里有不合规值（无修饰键）：当作没自定义，不崩
        let (broken, brokenSuite) = schemeTestDefaults()
        defer { cleanUp(brokenSuite) }
        HotKeyConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).save(slot: .capture, defaults: broken)
        HotKeyConfig.legacyPinDefaultValue.save(slot: .pin, defaults: broken)
        tb.expectEqual(HotKeyConfig.load(slot: .capture, defaults: broken), cfg(kVK_ANSI_A, controlKey),
                       "不合规旧值 → 回落两键默认")
        tb.expectEqual(HotKeySchemeStore.activeSchemeID(defaults: broken), "preset.twoKey",
                       "只有不合规/旧默认 → 不生成用户方案")
        tb.expectEqual(HotKeyConfig.stored(slot: .pin, defaults: broken) == nil, true, "旧默认贴图值已清")

        // 6.6 已有 user.mine（如迁移过又被手写一份）→ 合并更新而非新增
        let (pre, preSuite) = schemeTestDefaults()
        defer { cleanUp(preSuite) }
        let existingMine = HotKeyScheme(id: "user.mine", name: "我的快捷键", isBuiltIn: false,
                                        bindings: HotKeySchemePreset.twoKey.bindings)
        HotKeySchemeStore.saveUserSchemes([existingMine], defaults: pre)
        legacyCustomCapture.save(slot: .capture, defaults: pre)
        HotKeySchemeStore.migrateIfNeeded(defaults: pre)
        tb.expectEqual(HotKeySchemeStore.userSchemes(defaults: pre).count, 1, "已有 user.mine 时迁移不重复建")
        tb.expectEqual(HotKeySchemeStore.scheme(id: "user.mine", defaults: pre)?.bindings[.capture],
                       legacyCustomCapture, "已有 user.mine 被更新为迁移后的值")
    }

    // ============================================================
    // MARK: - 7) 整套切换（HotKeySchemeApply）：逐槽应用 + 失败回滚
    // ============================================================

    do {
        let twoKey = HotKeySchemePreset.twoKey.bindings
        let threeKey = HotKeySchemePreset.threeKey.bindings

        // 成功：两键 → 三键，十个槽位全部要改
        var log: [(HotKeySlot, HotKeyConfig)] = []
        let ok = HotKeySchemeApply.apply(target: threeKey, current: twoKey) { slot, config in
            log.append((slot, config))
            return nil
        }
        tb.expect(ok.success, "切到三键：成功")
        tb.expect(ok.failedSlot == nil, "切到三键：没有失败槽位")
        tb.expectEqual(ok.appliedSlots, HotKeySlot.allCases, "切到三键：十个槽位都应用")
        tb.expect(ok.rolledBackSlots.isEmpty, "切到三键：没有回滚")
        tb.expectEqual(log.count, 10, "切到三键：注册调了 10 次")
        tb.expectEqual(log.map(\.0), HotKeySlot.allCases, "应用顺序 = 槽位声明顺序")
        tb.expectEqual(log.first?.1, cfg(kVK_ANSI_A, optionKey | cmdKey), "第一槽位注册的是三键 ⌥⌘A")

        // 只有一槽不同：只应用那一个
        var almost = twoKey
        almost[.pin] = cfg(kVK_ANSI_P, controlKey | shiftKey)
        var oneLog: [HotKeySlot] = []
        let partial = HotKeySchemeApply.apply(target: almost, current: twoKey) { slot, _ in
            oneLog.append(slot)
            return nil
        }
        tb.expect(partial.success, "只改一槽也能成功")
        tb.expectEqual(partial.appliedSlots, [.pin], "只应用不同的那一个槽位")
        tb.expectEqual(oneLog, [.pin], "只注册了一次")

        // 完全相同：一次都不注册
        var noLog: [HotKeySlot] = []
        let noop = HotKeySchemeApply.apply(target: twoKey, current: twoKey) { slot, _ in
            noLog.append(slot)
            return nil
        }
        tb.expect(noop.success && noop.appliedSlots.isEmpty && noLog.isEmpty, "完全相同：零注册")

        // 失败：在录屏槽位注册失败 → 回滚前面已应用的槽位，返回失败槽位/显示串
        var failLog: [(HotKeySlot, HotKeyConfig)] = []
        let threeRecording = threeKey[.recording]!
        let failed = HotKeySchemeApply.apply(target: threeKey, current: twoKey) { slot, config in
            failLog.append((slot, config))
            if slot == .recording { return "占用" }
            return nil
        }
        tb.expect(!failed.success, "录屏槽位失败 → 整体失败")
        tb.expectEqual(failed.failedSlot, .recording, "失败槽位 = 录屏")
        tb.expectEqual(failed.failedConfig, threeRecording, "失败配置 = 三键录屏值")
        tb.expectEqual(failed.appliedSlots, [.capture, .fullScreen, .window], "失败前只应用了前三个槽位")
        tb.expectEqual(failed.rolledBackSlots, [.window, .fullScreen, .capture], "已应用的三个槽位倒序回滚")
        // 回滚注册的是原值（两键方案的值）
        let rollbackCalls = Array(failLog.suffix(3))
        tb.expectEqual(rollbackCalls.map(\.0), [.window, .fullScreen, .capture], "回滚顺序倒序")
        tb.expectEqual(rollbackCalls[0].1, twoKey[.window]!, "回滚窗口槽位为原值")
        tb.expectEqual(rollbackCalls[1].1, twoKey[.fullScreen]!, "回滚全屏槽位为原值")
        tb.expectEqual(rollbackCalls[2].1, twoKey[.capture]!, "回滚截图槽位为原值")
        tb.expectEqual(failLog.count, 7, "3 次成功应用 + 1 次失败 + 3 次回滚 = 7 次注册调用")
    }

    // 失败在第一个要改的槽位：没有可回滚的
    do {
        let twoKey = HotKeySchemePreset.twoKey.bindings
        let threeKey = HotKeySchemePreset.threeKey.bindings
        var calls: [HotKeySlot] = []
        let failed = HotKeySchemeApply.apply(target: threeKey, current: twoKey) { slot, _ in
            calls.append(slot)
            return "占用"
        }
        tb.expect(!failed.success, "首槽失败：整体失败")
        tb.expectEqual(failed.failedSlot, .capture, "首槽失败：失败槽位 = 截图")
        tb.expect(failed.appliedSlots.isEmpty, "首槽失败：没有已应用槽位")
        tb.expect(failed.rolledBackSlots.isEmpty, "首槽失败：无需回滚")
        tb.expectEqual(calls, [.capture], "首槽失败：只试了第一个槽位")
    }

    // 回滚注册旧键也失败（R2）：不再用 `_ =` 丢弃，Outcome 记录 rollbackFailedSlots，并给出可展示的回滚失败说明
    do {
        let previousLanguage = L10n.language
        L10n.language = .simplifiedChinese
        defer { L10n.language = previousLanguage }
        let twoKey = HotKeySchemePreset.twoKey.bindings
        let threeKey = HotKeySchemePreset.threeKey.bindings
        var calls: [(HotKeySlot, HotKeyConfig)] = []
        let failed = HotKeySchemeApply.apply(target: threeKey, current: twoKey) { slot, config in
            calls.append((slot, config))
            if slot == .recording { return "占用" }
            // 回滚 .fullScreen 的旧键也注册不上（其余回滚成功）
            if slot == .fullScreen && config == twoKey[.fullScreen] { return "又占用" }
            return nil
        }
        tb.expect(!failed.success, "回滚失败场景：整体仍失败")
        tb.expectEqual(failed.rolledBackSlots, [.window, .fullScreen, .capture], "仍按倒序尝试回滚三个槽位")
        tb.expectEqual(failed.rollbackFailedSlots, [.fullScreen], "rollbackFailedSlots 只记回滚注册失败的槽位")
        tb.expect(!failed.rollbackFailedSlots.contains(.capture), "回滚成功的槽位不记入")

        // 回滚全部成功时 rollbackFailedSlots 为空
        let okRollback = HotKeySchemeApply.apply(target: threeKey, current: twoKey) { slot, config in
            if slot == .recording && config == threeKey[.recording] { return "占用" }
            return nil
        }
        tb.expect(okRollback.rolledBackSlots.count == 3 && okRollback.rollbackFailedSlots.isEmpty,
                  "回滚全部成功：rollbackFailedSlots 为空")

        // 失败说明：列出未恢复槽位与旧键；无回滚失败 → nil
        let detail = HotKeySchemeApply.rollbackFailureDetail(rollbackFailedSlots: failed.rollbackFailedSlots,
                                                             previous: twoKey)
        let detailText = detail ?? ""
        tb.expect(detailText.contains("原快捷键未能恢复"), "回滚失败说明明示原快捷键未恢复")
        tb.expect(detailText.contains("全屏截图"), "回滚失败说明点名槽位")
        tb.expect(detailText.contains(twoKey[.fullScreen]!.displayString), "回滚失败说明带旧快捷键")
        tb.expect(!detailText.contains("%@"), "回滚失败说明占位符已替换")
        tb.expectEqual(HotKeySchemeApply.rollbackFailureDetail(rollbackFailedSlots: [], previous: twoKey), nil,
                       "没有回滚失败 → 不追加说明")
        tb.expectEqual(HotKeySchemeApply.rollbackFailureDetail(rollbackFailedSlots: [.pin, .ocr], previous: twoKey)?
                        .contains("贴图"), true, "多个回滚失败槽位都列出")
    }

    // ============================================================
    // MARK: - 8) 去改键 / 失败原因归类 / 冲突确认框计数口径
    // ============================================================

    do {
        let base = HotKeySchemePreset.twoKey.bindings
        // 真机验收（#104）场景：方案内 capture 与 fullScreen 都绑 ⌃F，colorPicker = ⌃1（系统保留）
        var dupScheme = base
        dupScheme[.capture] = cfg(kVK_ANSI_F, controlKey)
        dupScheme[.fullScreen] = cfg(kVK_ANSI_F, controlKey)
        dupScheme[.colorPicker] = cfg(kVK_ANSI_1, controlKey)
        let found = HotKeyConflict.issues(in: dupScheme, probe: nil)
        tb.expectEqual(found.count, 3, "体检：一对重复报两条 + 一条系统保留 = 3 条 issue")
        let summary = HotKeyConflict.confirmationSummary(for: found)
        tb.expectEqual(summary.count, 2, "确认框 N = 去重后清单行数（一对重复只算一处）")
        tb.expectEqual(summary.count, summary.lines.count, "N 与清单行数永远一致")
        tb.expectContains(summary.lines.first ?? "", "截图 ⌃F", "清单第一行是截图槽位")
        tb.expectContains(summary.lines.first ?? "", "与「全屏截图」冲突", "清单第一行指明撞了哪个槽位")
        tb.expectEqual(summary.lines.count, 2, "清单两行：重复一行 + 系统保留一行")
        let secondLine = summary.lines.count > 1 ? summary.lines[1] : ""
        tb.expectContains(secondLine, "取色 ⌃1", "清单第二行是取色槽位")
        tb.expectContains(secondLine, "macOS 系统保留", "清单第二行是系统保留")

        // 两个标题的处数 = 去重后的清单行数（不再是 issues.count）
        let switchTitle = HotKeyConflict.switchConflictTitle(schemeName: "冲突测试", conflictCount: summary.count)
        tb.expectEqual(switchTitle, "切换「冲突测试」前发现 2 处冲突", "切换冲突框标题带去重处数")
        tb.expect(!switchTitle.contains("3"), "切换冲突框标题不写 3 处")
        tb.expectEqual(HotKeyConflict.saveConflictTitle(conflictCount: summary.count),
                       "当前快捷键有 2 处冲突，仍要保存为方案？", "保存冲突框标题带去重处数")

        // 失败原因归类：同方案撞键 → 指明撞了谁（不再一律说「可能被其他 App 占用」）
        let dupConfig = cfg(kVK_ANSI_F, controlKey)
        tb.expectEqual(HotKeyConflict.failureReason(slot: .fullScreen, config: dupConfig, in: dupScheme),
                       "与「截图」冲突", "同方案撞键：原因指明撞的槽位")
        tb.expectEqual(HotKeyConflict.failureReason(slot: .colorPicker, config: cfg(kVK_ANSI_1, controlKey), in: dupScheme),
                       "macOS 系统保留", "系统保留键：原因是 macOS 保留")
        tb.expectEqual(HotKeyConflict.failureReason(slot: .pin, config: cfg(kVK_ANSI_P, controlKey), in: dupScheme),
                       "可能被其他 App 占用", "无静态冲突时才是可能被其他 App 占用")
        tb.expectEqual(HotKeyConflict.failureReason(
            slot: .pin, config: HotKeyConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: 0), in: dupScheme),
            "键位不合规", "不合规键：原因是键位不合规")

        // 单槽改键失败文案（录制框 / 失败弹窗）：按真实原因
        let dupMsg = HotKeyConflict.changeFailureMessage(slot: .fullScreen, config: dupConfig, in: dupScheme)
        tb.expectContains(dupMsg, "⌃F 注册失败", "单槽失败文案带快捷键")
        tb.expectContains(dupMsg, "与「截图」冲突", "单槽失败文案写出撞键对象")
        tb.expect(!dupMsg.contains("被其他 App 占用"), "撞键时不再写「可能被其他 App 占用」")
        tb.expect(!dupMsg.contains("%@"), "单槽失败文案占位符已替换")
        let reservedMsg = HotKeyConflict.changeFailureMessage(slot: .colorPicker, config: cfg(kVK_ANSI_1, controlKey),
                                                              in: dupScheme)
        tb.expect(!reservedMsg.contains("被其他 App 占用"), "系统保留失败时不写「被其他 App 占用」")
        tb.expectContains(reservedMsg, "macOS 系统保留", "系统保留失败文案写 macOS 保留")
        let plainMsg = HotKeyConflict.changeFailureMessage(slot: .pin, config: cfg(kVK_ANSI_P, controlKey), in: dupScheme)
        tb.expectContains(plainMsg, "可能被其他 App 占用", "其它注册失败才写可能被其他 App 占用")

        // 方案切换失败文案：指明方案 + 键 + 原因（#104 的 -9878 自身重复场景）
        let switchMsg = HotKeyConflict.schemeSwitchFailureMessage(
            schemeName: "冲突测试", slot: .fullScreen, config: dupConfig, in: dupScheme)
        tb.expectEqual(switchMsg,
                       "「冲突测试」方案切换失败：⌃F 无法注册（与「截图」冲突），已恢复原快捷键。",
                       "方案切换失败文案：写明同方案撞键")
        tb.expectContains(HotKeyConflict.schemeSwitchFailureMessage(
            schemeName: "冲突测试", slot: .colorPicker, config: cfg(kVK_ANSI_1, controlKey), in: dupScheme),
            "（macOS 系统保留）", "方案切换失败文案：系统保留")
        tb.expectContains(HotKeyConflict.schemeSwitchFailureMessage(
            schemeName: "冲突测试", slot: .pin, config: cfg(kVK_ANSI_P, controlKey), in: dupScheme),
            "（可能被其他 App 占用）", "方案切换失败文案：其它注册失败")
        tb.expectContains(HotKeyConflict.schemeSwitchFailureMessage(
            schemeName: "冲突测试", config: cfg(kVK_ANSI_P, controlKey),
            reason: L10n.t("可能被其他 App 占用", "May be used by another app")),
            "可能被其他 App 占用", "原因已知时的方案切换失败文案")

        // 英文文案（占位符替换正常）
        L10n.language = .english
        tb.expectEqual(HotKeyConflict.schemeSwitchFailureMessage(
            schemeName: "Clash", slot: .fullScreen, config: dupConfig, in: dupScheme),
            "Couldn't switch to “Clash”: ⌃F can't be registered (Conflicts with Capture). Previous shortcuts restored.",
            "方案切换失败文案（英）")
        tb.expect(!HotKeyConflict.changeFailureMessage(slot: .fullScreen, config: dupConfig, in: dupScheme).contains("%@"),
                  "单槽失败文案（英）占位符已替换")
        tb.expectEqual(HotKeyConflict.switchConflictTitle(schemeName: "Clash", conflictCount: summary.count),
                       "Switching to “Clash” found 2 conflicts", "切换冲突框标题（英）")
        L10n.language = .simplifiedChinese

        // 「去改键」焦点：失败 → 失败槽位；成功 → 目标方案第一个冲突槽位；无冲突 → nil
        let failedOutcome = HotKeySchemeApply.Outcome(success: false, failedSlot: .fullScreen, appliedSlots: [],
                                                      rolledBackSlots: [], rollbackFailedSlots: [],
                                                      failedConfig: dupConfig)
        tb.expectEqual(HotKeySchemeApply.editFocusSlot(outcome: failedOutcome, targetIssues: found), .fullScreen,
                       "切换失败：焦点落到失败槽位的录制框")
        let okOutcome = HotKeySchemeApply.Outcome(success: true, failedSlot: nil, appliedSlots: [],
                                                  rolledBackSlots: [], rollbackFailedSlots: [],
                                                  failedConfig: nil)
        tb.expectEqual(HotKeySchemeApply.editFocusSlot(outcome: okOutcome, targetIssues: found), .capture,
                       "切换成功但有冲突：焦点落到第一个冲突槽位")
        tb.expectEqual(HotKeySchemeApply.editFocusSlot(outcome: okOutcome, targetIssues: []), nil,
                       "无冲突：不调整焦点")
    }

    L10n.language = .simplifiedChinese
    if tb.failures == 0 {
        print("✅ HotKeyScheme \(tb.checks) 项断言全部通过")
    } else {
        print("❌ HotKeyScheme \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
