import Carbon.HIToolbox
import Foundation

/// 快捷键冲突检测（纯逻辑，可单测）：录制到的新组合是否与别的槽位撞车。
/// 设置窗口录制框用它做校验——冲突就拒绝保存、红边提示用户换一个。
enum HotKeyConflict {
    /// 参与比较的修饰键（cmd/option/control/shift）；其它位（fn/capsLock 之类）不参与
    static let relevantModifiers: UInt32 = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    /// 两个配置是不是同一个组合（键码相同 + 有效修饰键相同）
    static func same(_ lhs: HotKeyConfig, _ rhs: HotKeyConfig) -> Bool {
        lhs.keyCode == rhs.keyCode && (lhs.modifiers & relevantModifiers) == (rhs.modifiers & relevantModifiers)
    }

    /// 候选配置与其它槽位是否冲突：冲突返回**那个槽位**，不冲突返回 nil。
    /// 同一槽位不算冲突（那是在改自己）；候选自身不合规（没带 ⌘/⌥/⌃ 或不支持的键）也返回 nil
    /// ——合规性由 `HotKeyConfig.isValid` 管，这里只管撞车。
    static func check(candidate: HotKeyConfig,
                      slot: HotKeySlot,
                      all: [HotKeySlot: HotKeyConfig]) -> HotKeySlot? {
        guard candidate.isValid else { return nil }
        for other in HotKeySlot.allCases where other != slot {
            guard let config = all[other] else { continue }
            if same(candidate, config) { return other }
        }
        return nil
    }

    /// 全部槽位里两两重复的配对（诊断 / 自检用；顺序稳定：按槽位声明顺序）
    static func duplicates(in all: [HotKeySlot: HotKeyConfig]) -> [(HotKeySlot, HotKeySlot)] {
        let slots = HotKeySlot.allCases
        var result: [(HotKeySlot, HotKeySlot)] = []
        for (offset, first) in slots.enumerated() {
            guard let firstConfig = all[first], firstConfig.isValid else { continue }
            for second in slots.dropFirst(offset + 1) {
                guard let secondConfig = all[second] else { continue }
                if same(firstConfig, secondConfig) { result.append((first, second)) }
            }
        }
        return result
    }

    /// 槽位名字（截图 / 全屏截图 / 窗口截图 / 录屏 / 贴图 / 历史截图 / 文字识别 / 取色）
    static func name(of slot: HotKeySlot) -> String {
        switch slot {
        case .capture: return L10n.t("截图", "Capture")
        case .fullScreen: return L10n.t("全屏截图", "Full Screen")
        case .window: return L10n.t("窗口截图", "Window")
        case .recording: return L10n.t("录屏", "Recording")
        case .fullScreenRecording: return L10n.t("全屏录屏", "Full Screen Recording")
        case .windowRecording: return L10n.t("窗口录屏", "Window Recording")
        case .pin: return L10n.t("贴图", "Pin")
        case .history: return L10n.t("历史截图", "History")
        case .ocr: return L10n.t("文字 / 二维码识别", "Text / QR Recognition")
        case .colorPicker: return L10n.t("取色", "Color Picker")
        }
    }

    /// 录制框里的红边提示（要够短，能塞进 190pt 宽的录制框）
    static func message(conflictingSlot: HotKeySlot) -> String {
        L10n.t("与「%@」冲突", "Conflicts with %@", String(describing: (name(of: conflictingSlot))))
    }
}

/// 一条快捷键冲突 / 风险记录（设置页逐行标红 + 切换方案前的确认清单）
struct HotKeyIssue: Equatable {
    enum Kind: Equatable {
        /// 配置本身不合规（没带 ⌘/⌥/⌃ 或键不支持）
        case invalidConfig
        /// 方案内与另一个槽位绑了同一组合
        case duplicateInScheme(HotKeySlot)
        /// 命中 macOS 保留 / 强占组合（参数为黑名单规则 id，如 "spotlight"/"missionControl"）
        case systemReserved(String)
        /// Carbon 探测注册被拒（OSStatus）
        case registrationRejected(Int32)
    }

    let slot: HotKeySlot
    let config: HotKeyConfig
    let kind: Kind
}

extension HotKeyConflict {
    // MARK: - macOS 保留 / 强占组合黑名单（两套内置方案都必须避开；用户方案命中只提示不阻止）

    struct ReservedCombo {
        let keyCode: UInt32
        let modifiers: UInt32
        let id: String
    }

    static let systemReservedCombos: [ReservedCombo] = {
        var list: [ReservedCombo] = [
            ReservedCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey), id: "spotlight"),
            ReservedCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | controlKey), id: "emojiPicker"),
            ReservedCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey), id: "inputSourceSwitch"),
            ReservedCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(cmdKey), id: "appSwitcher"),
            ReservedCombo(keyCode: UInt32(kVK_Escape), modifiers: UInt32(optionKey | cmdKey), id: "forceQuit"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(cmdKey | controlKey), id: "lockScreen"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(cmdKey | shiftKey), id: "logOut"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey | controlKey), id: "toggleFullScreen"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey), id: "screenshot3"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey), id: "screenshot4"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey | shiftKey), id: "screenshot5"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_6), modifiers: UInt32(cmdKey | shiftKey), id: "screenshot6"),
            // ⌃1–9：切换到第 N 个桌面（Spaces）
            ReservedCombo(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(controlKey), id: "space1"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(controlKey), id: "space2"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(controlKey), id: "space3"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(controlKey), id: "space4"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(controlKey), id: "space5"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_6), modifiers: UInt32(controlKey), id: "space6"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_7), modifiers: UInt32(controlKey), id: "space7"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(controlKey), id: "space8"),
            ReservedCombo(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(controlKey), id: "space9"),
            // ⌃方向键：调度中心 / 切换桌面 / 窗口
            ReservedCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey), id: "spaceLeft"),
            ReservedCombo(keyCode: UInt32(kVK_RightArrow), modifiers: UInt32(controlKey), id: "spaceRight"),
            ReservedCombo(keyCode: UInt32(kVK_UpArrow), modifiers: UInt32(controlKey), id: "missionControl"),
            ReservedCombo(keyCode: UInt32(kVK_DownArrow), modifiers: UInt32(controlKey), id: "appWindows"),
        ]
        // ⌃F1–F8：系统功能键（调亮度 / 调度中心 / 聚焦 / 听写等）
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8]
        for (offset, key) in functionKeys.enumerated() {
            list.append(ReservedCombo(keyCode: UInt32(key), modifiers: UInt32(controlKey), id: "ctrlF\(offset + 1)"))
        }
        return list
    }()

    /// 命中系统保留黑名单 → 返回规则 id；否则 nil
    static func systemReservedID(for config: HotKeyConfig) -> String? {
        for combo in systemReservedCombos {
            if config.keyCode == combo.keyCode,
               (config.modifiers & relevantModifiers) == (combo.modifiers & relevantModifiers) {
                return combo.id
            }
        }
        return nil
    }

    // MARK: - 整套方案体检

    /// 对整套绑定做冲突 / 风险检测（顺序稳定：按槽位声明顺序、同一槽位内 不合规 → 重复 → 系统保留 → 注册探测）：
    /// 1. 配置不合规；2. 方案内两个槽位绑同一组合（两个槽位各报一条、互相指向对方）；
    /// 3. 命中 macOS 保留黑名单；4. `probe` 返回非 nil（Carbon 注册探测被拒 / 可能被别的 App 占用）。
    /// `probe` 传 nil 表示这次不做注册探测（例如只检查方案自身，或在主进程已占用的情况下避免误报）。
    static func issues(in bindings: [HotKeySlot: HotKeyConfig],
                       probe: ((HotKeyConfig) -> Int32?)? = nil) -> [HotKeyIssue] {
        var result: [HotKeyIssue] = []
        let pairs = duplicates(in: bindings)
        for slot in HotKeySlot.allCases {
            guard let config = bindings[slot] else { continue }
            if !config.isValid {
                result.append(HotKeyIssue(slot: slot, config: config, kind: .invalidConfig))
                continue
            }
            for (first, second) in pairs {
                if first == slot {
                    result.append(HotKeyIssue(slot: slot, config: config, kind: .duplicateInScheme(second)))
                } else if second == slot {
                    result.append(HotKeyIssue(slot: slot, config: config, kind: .duplicateInScheme(first)))
                }
            }
            if let id = systemReservedID(for: config) {
                result.append(HotKeyIssue(slot: slot, config: config, kind: .systemReserved(id)))
            }
            if let probe, let status = probe(config) {
                result.append(HotKeyIssue(slot: slot, config: config, kind: .registrationRejected(status)))
            }
        }
        return result
    }

    /// 行内红字（要够短，塞得进 190pt 录制框）
    static func shortReason(for issue: HotKeyIssue) -> String {
        switch issue.kind {
        case .invalidConfig:
            return L10n.t("键位不合规", "Invalid shortcut")
        case .duplicateInScheme(let other):
            return message(conflictingSlot: other)
        case .systemReserved:
            return L10n.t("macOS 系统保留", "Reserved by macOS")
        case .registrationRejected:
            return L10n.t("可能被其他 App 占用", "May be used by another app")
        }
    }

    // MARK: - 失败原因归类（不再一律写「可能被其他 App 占用」）

    /// 某槽位把 `config` 应用到这一套 `bindings` 时注册失败的真实原因（不依赖真实注册）：
    /// 1) 键位不合规；2) 与同方案另一个槽位撞键（指明撞了谁）；3) 命中 macOS 系统保留；
    /// 4) 以上都不是 → 只能归为 Carbon 注册被拒（可能被其他 App 占用）。
    static func failureIssue(slot: HotKeySlot,
                             config: HotKeyConfig,
                             in bindings: [HotKeySlot: HotKeyConfig],
                             registrationStatus: Int32 = 0) -> HotKeyIssue {
        if !config.isValid {
            return HotKeyIssue(slot: slot, config: config, kind: .invalidConfig)
        }
        if let other = check(candidate: config, slot: slot, all: bindings) {
            return HotKeyIssue(slot: slot, config: config, kind: .duplicateInScheme(other))
        }
        if let id = systemReservedID(for: config) {
            return HotKeyIssue(slot: slot, config: config, kind: .systemReserved(id))
        }
        return HotKeyIssue(slot: slot, config: config, kind: .registrationRejected(registrationStatus))
    }

    /// 失败提示括号里的原因短语（与 `shortReason` 同一套译文：
    /// 「与「%@」冲突」/「macOS 系统保留」/「键位不合规」/「可能被其他 App 占用」）
    static func failureReason(slot: HotKeySlot,
                              config: HotKeyConfig,
                              in bindings: [HotKeySlot: HotKeyConfig],
                              registrationStatus: Int32 = 0) -> String {
        shortReason(for: failureIssue(slot: slot, config: config, in: bindings,
                                      registrationStatus: registrationStatus))
    }

    /// 单槽改键失败提示（录制框红字 / 失败弹窗）：原因按真实情况写
    static func changeFailureMessage(slot: HotKeySlot,
                                     config: HotKeyConfig,
                                     in bindings: [HotKeySlot: HotKeyConfig]) -> String {
        L10n.t("快捷键 %@ 注册失败（%@），已恢复原快捷键，请换一个组合。",
               "Couldn't register %@ (%@). Previous shortcut restored; try another combination.",
               config.displayString, failureReason(slot: slot, config: config, in: bindings))
    }

    /// 整套方案切换失败提示（已回滚）：指明方案、未能注册的键与真实原因
    static func schemeSwitchFailureMessage(schemeName: String,
                                           slot: HotKeySlot,
                                           config: HotKeyConfig,
                                           in bindings: [HotKeySlot: HotKeyConfig]) -> String {
        schemeSwitchFailureMessage(schemeName: schemeName, config: config,
                                   reason: failureReason(slot: slot, config: config, in: bindings))
    }

    /// 同上，原因已知时直接拼（归不了类时按「可能被其他 App 占用」）
    static func schemeSwitchFailureMessage(schemeName: String,
                                           config: HotKeyConfig,
                                           reason: String) -> String {
        L10n.t("「%@」方案切换失败：%@ 无法注册（%@），已恢复原快捷键。",
               "Couldn't switch to “%@”: %@ can't be registered (%@). Previous shortcuts restored.",
               schemeName, config.displayString, reason)
    }

    // MARK: - 冲突确认框的统一口径（N 处 = 去重后的可见清单行数）

    /// 冲突确认框的「N 处冲突」与清单：N 恒等于 `lines.count`（方案内一对重复只算一处）
    static func confirmationSummary(for issues: [HotKeyIssue]) -> (count: Int, lines: [String]) {
        let lines = describe(issues)
        return (lines.count, lines)
    }

    /// 切换方案前冲突确认框的标题（`conflictCount` = 去重后的清单行数）
    static func switchConflictTitle(schemeName: String, conflictCount: Int) -> String {
        L10n.t("切换「%@」前发现 %@ 处冲突",
               "Switching to “%@” found %@ conflicts",
               schemeName, String(conflictCount))
    }

    /// 保存方案前冲突确认框的标题（`conflictCount` = 去重后的清单行数）
    static func saveConflictTitle(conflictCount: Int) -> String {
        L10n.t("当前快捷键有 %@ 处冲突，仍要保存为方案？",
               "Current shortcuts have %@ conflicts. Save anyway?",
               String(conflictCount))
    }

    /// 冲突清单的每一行（如「录屏 ⌃W — 与「全屏录屏」冲突」）；方案内重复只列一次
    static func describe(_ issues: [HotKeyIssue]) -> [String] {
        var lines: [String] = []
        var describedPairs: [Set<String>] = []
        for issue in issues {
            if case .duplicateInScheme(let other) = issue.kind {
                let pair = Set([issue.slot.rawValue, other.rawValue])
                if describedPairs.contains(pair) { continue }
                describedPairs.append(pair)
            }
            let title = "\(name(of: issue.slot)) \(issue.config.displayString.isEmpty ? "?" : issue.config.displayString)"
            lines.append("\(title) — \(shortReason(for: issue))")
        }
        return lines
    }
}
