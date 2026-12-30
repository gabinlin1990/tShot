import Foundation
import Carbon.HIToolbox

/// 一套完整的全局快捷键方案：十个槽位各一个 `HotKeyConfig`。
/// - 内置 2 套（`HotKeySchemePreset`）：轻快两键（⌃ + 字母，默认、对齐 iShot）/ 稳妥三键（原 ⌥⌘ 一套）；
/// - 用户方案：从当前整套绑定「存为我的方案…」得到，带 id / 名字，存 UserDefaults（JSON）。
struct HotKeyScheme: Equatable {
    let id: String
    var name: String
    let isBuiltIn: Bool
    var bindings: [HotKeySlot: HotKeyConfig]
}

extension HotKeyScheme: Codable {
    private enum CodingKeys: String, CodingKey { case id, name, bindings }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.isBuiltIn = false
        let raw = try container.decode([String: HotKeyConfig].self, forKey: .bindings)
        var map: [HotKeySlot: HotKeyConfig] = [:]
        for (key, value) in raw {
            if let slot = HotKeySlot(rawValue: key) { map[slot] = value }
        }
        self.bindings = map
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        var raw: [String: HotKeyConfig] = [:]
        for (slot, config) in bindings { raw[slot.rawValue] = config }
        try container.encode(raw, forKey: .bindings)
    }
}

/// 内置方案预设（不可删）：A 轻快两键 = ⌃ + 字母（默认，对齐 iShot）；B 稳妥三键 = 原 ⌥⌘ 一套（防冲突）。
enum HotKeySchemePreset: String, CaseIterable {
    case twoKey = "preset.twoKey"
    case threeKey = "preset.threeKey"

    /// 显示名（内置方案名随界面语言走，不落盘）
    var displayName: String {
        switch self {
        case .twoKey: return L10n.t("轻快两键", "Quick Two-Key")
        case .threeKey: return L10n.t("稳妥三键", "Classic Three-Key")
        }
    }

    var bindings: [HotKeySlot: HotKeyConfig] {
        var map: [HotKeySlot: HotKeyConfig] = [:]
        for slot in HotKeySlot.allCases {
            switch self {
            case .twoKey: map[slot] = slot.defaultConfig
            case .threeKey: map[slot] = slot.legacyDefaultConfig
            }
        }
        return map
    }

    var scheme: HotKeyScheme {
        HotKeyScheme(id: rawValue, name: "", isBuiltIn: true, bindings: bindings)
    }
}

/// 方案存取 / 迁移 / 用户方案管理（UserDefaults 持久化；`defaults` 可注入便于单测）。
enum HotKeySchemeStore {
    /// 当前方案 id（内置 preset id 或用户方案 id）
    static let activeKey = "tShot.hotKey.scheme.active"
    /// 用户方案列表（JSON 数组；内置方案不落盘，永远由代码生成）
    static let userSchemesKey = "tShot.hotKey.scheme.userList"
    /// 迁移版本（0 / 缺失 = 旧版「只有十个槽位键值」的状态）
    static let migrationKey = "tShot.hotKey.scheme.migrationVersion"
    static let currentMigrationVersion = 1
    /// 手动改键时自动生成/更新的方案 id（名字「我的快捷键」）
    static let myShortcutsID = "user.mine"

    // MARK: - 读写

    static func builtInSchemes() -> [HotKeyScheme] {
        HotKeySchemePreset.allCases.map(\.scheme)
    }

    static func isBuiltIn(id: String) -> Bool {
        HotKeySchemePreset(rawValue: id) != nil
    }

    static func userSchemes(defaults: UserDefaults = .standard) -> [HotKeyScheme] {
        guard let data = defaults.data(forKey: userSchemesKey),
              let list = try? JSONDecoder().decode([HotKeyScheme].self, from: data) else { return [] }
        return list
    }

    static func saveUserSchemes(_ list: [HotKeyScheme], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: userSchemesKey)
    }

    /// 全部方案：内置 2 套 + 用户方案（按保存顺序）
    static func allSchemes(defaults: UserDefaults = .standard) -> [HotKeyScheme] {
        builtInSchemes() + userSchemes(defaults: defaults)
    }

    static func scheme(id: String, defaults: UserDefaults = .standard) -> HotKeyScheme? {
        if let preset = HotKeySchemePreset(rawValue: id) { return preset.scheme }
        return userSchemes(defaults: defaults).first { $0.id == id }
    }

    /// 显示名：内置方案走 L10n，用户方案用存的 name
    static func displayName(of scheme: HotKeyScheme) -> String {
        if scheme.isBuiltIn, let preset = HotKeySchemePreset(rawValue: scheme.id) { return preset.displayName }
        return scheme.name
    }

    static func activeSchemeID(defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: activeKey), scheme(id: id, defaults: defaults) != nil { return id }
        return HotKeySchemePreset.twoKey.rawValue
    }

    static func activeScheme(defaults: UserDefaults = .standard) -> HotKeyScheme {
        scheme(id: activeSchemeID(defaults: defaults), defaults: defaults) ?? HotKeySchemePreset.twoKey.scheme
    }

    static func setActive(id: String, defaults: UserDefaults = .standard) {
        defaults.set(id, forKey: activeKey)
    }

    /// 单槽「恢复默认」的目标：当前是内置方案 → 该方案的原值；当前是用户方案 → 默认两键值
    static func defaultConfig(for slot: HotKeySlot, defaults: UserDefaults = .standard) -> HotKeyConfig {
        let active = activeScheme(defaults: defaults)
        if active.isBuiltIn, let value = active.bindings[slot] { return value }
        return slot.defaultConfig
    }

    // MARK: - 旧版迁移（旧默认 → 两键；旧自定义 → 保留为「我的快捷键」）

    /// 把旧版（只有十个槽位键值）平滑迁到方案模型：只跑一次（迁移版本号）。
    /// - 存的等于旧默认三键（或没存）→ 视为没自定义过：清掉旧默认值，当前方案 = 轻快两键；
    /// - 有任何一个槽位是自定义（存的合法且 ≠ 旧默认）→ 新建/更新「我的快捷键」= 两键默认打底 + 那些自定义值，
    ///   并把这套值写回槽位（旧自定义原样保留）。
    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        guard defaults.integer(forKey: migrationKey) < currentMigrationVersion else { return }
        var custom: [HotKeySlot: HotKeyConfig] = [:]
        for slot in HotKeySlot.allCases {
            if let stored = HotKeyConfig.stored(slot: slot, defaults: defaults), stored.isValid,
               stored != slot.legacyDefaultConfig {
                custom[slot] = stored
            }
        }
        if custom.isEmpty {
            for slot in HotKeySlot.allCases {
                if let stored = HotKeyConfig.stored(slot: slot, defaults: defaults),
                   stored == slot.legacyDefaultConfig {
                    HotKeyConfig.clear(slot: slot, defaults: defaults)
                }
            }
            defaults.set(HotKeySchemePreset.twoKey.rawValue, forKey: activeKey)
        } else {
            var bindings = HotKeySchemePreset.twoKey.bindings
            for (slot, config) in custom { bindings[slot] = config }
            for slot in HotKeySlot.allCases {
                bindings[slot]?.save(slot: slot, defaults: defaults)
            }
            var list = userSchemes(defaults: defaults)
            if let index = list.firstIndex(where: { $0.id == myShortcutsID }) {
                list[index].bindings = bindings
            } else {
                list.insert(HotKeyScheme(id: myShortcutsID,
                                         name: L10n.t("我的快捷键", "My Shortcuts"),
                                         isBuiltIn: false,
                                         bindings: bindings), at: 0)
            }
            saveUserSchemes(list, defaults: defaults)
            defaults.set(myShortcutsID, forKey: activeKey)
        }
        defaults.set(currentMigrationVersion, forKey: migrationKey)
    }

    // MARK: - 用户方案增删改

    private static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nameExists(_ name: String, excluding id: String? = nil, defaults: UserDefaults = .standard) -> Bool {
        let target = trimmed(name)
        return userSchemes(defaults: defaults).contains { $0.id != id && $0.name == target }
    }

    static func makeUserSchemeID(existing: [HotKeyScheme]) -> String {
        var index = 1
        while existing.contains(where: { $0.id == "user.\(index)" }) { index += 1 }
        return "user.\(index)"
    }

    /// 把当前整套绑定另存为命名方案（名字为空 / 重名 → nil）
    @discardableResult
    static func createUserScheme(name: String,
                                 bindings: [HotKeySlot: HotKeyConfig],
                                 defaults: UserDefaults = .standard) -> HotKeyScheme? {
        let clean = trimmed(name)
        guard !clean.isEmpty, !nameExists(clean, defaults: defaults) else { return nil }
        var list = userSchemes(defaults: defaults)
        let scheme = HotKeyScheme(id: makeUserSchemeID(existing: list), name: clean, isBuiltIn: false, bindings: bindings)
        list.append(scheme)
        saveUserSchemes(list, defaults: defaults)
        return scheme
    }

    /// 重命名用户方案（内置不可改；空名 / 与别的用户方案重名 → false）
    @discardableResult
    static func renameUserScheme(id: String, to newName: String, defaults: UserDefaults = .standard) -> Bool {
        let clean = trimmed(newName)
        guard !clean.isEmpty, !isBuiltIn(id: id) else { return false }
        var list = userSchemes(defaults: defaults)
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        if nameExists(clean, excluding: id, defaults: defaults) { return false }
        list[index].name = clean
        saveUserSchemes(list, defaults: defaults)
        return true
    }

    /// 删除用户方案（内置不可删；删的是当前方案 → 当前切回轻快两键）
    @discardableResult
    static func deleteUserScheme(id: String, defaults: UserDefaults = .standard) -> Bool {
        guard !isBuiltIn(id: id) else { return false }
        var list = userSchemes(defaults: defaults)
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        list.remove(at: index)
        saveUserSchemes(list, defaults: defaults)
        if defaults.string(forKey: activeKey) == id {
            defaults.set(HotKeySchemePreset.twoKey.rawValue, forKey: activeKey)
        }
        return true
    }

    /// 手动改了一个键（录制 / 单槽恢复默认，已注册成功并落盘）之后记入方案状态：
    /// - 当前是用户方案 → 原地更新该方案的这一槽；
    /// - 当前是内置方案 → 改回原值就什么都不动；否则把「内置方案 + 这次改动」收进「我的快捷键」并切过去
    ///   （「我的快捷键」已存在时整份替换为新的自定义状态）。
    @discardableResult
    static func recordManualEdit(slot: HotKeySlot,
                                 config: HotKeyConfig,
                                 defaults: UserDefaults = .standard) -> HotKeyScheme {
        var list = userSchemes(defaults: defaults)
        let activeID = activeSchemeID(defaults: defaults)
        if let index = list.firstIndex(where: { $0.id == activeID }) {
            list[index].bindings[slot] = config
            saveUserSchemes(list, defaults: defaults)
            return list[index]
        }
        let active = activeScheme(defaults: defaults)
        if active.bindings[slot] == config { return active }
        var bindings = active.bindings
        bindings[slot] = config
        let scheme: HotKeyScheme
        if let index = list.firstIndex(where: { $0.id == myShortcutsID }) {
            list[index].bindings = bindings
            scheme = list[index]
        } else {
            scheme = HotKeyScheme(id: myShortcutsID,
                                  name: L10n.t("我的快捷键", "My Shortcuts"),
                                  isBuiltIn: false,
                                  bindings: bindings)
            list.insert(scheme, at: 0)
        }
        saveUserSchemes(list, defaults: defaults)
        defaults.set(myShortcutsID, forKey: activeKey)
        return scheme
    }
}

/// 切换整套方案（逐槽注册；任一槽失败就回滚已应用的槽位）——纯逻辑，注册动作由调用方注入便于单测。
enum HotKeySchemeApply {
    struct Outcome: Equatable {
        let success: Bool
        /// 注册失败的槽位（成功为 nil）
        let failedSlot: HotKeySlot?
        /// 本次实际改过并注册成功的槽位（按槽位声明顺序）
        let appliedSlots: [HotKeySlot]
        /// 失败后回滚过的槽位（倒序）
        let rolledBackSlots: [HotKeySlot]
        /// 回滚注册旧键也失败的槽位（倒序子集；这些槽位当前没有任何热键生效，必须明示用户）
        let rollbackFailedSlots: [HotKeySlot]
        /// 注册失败时该槽位新键的显示串（失败文案拼装用）
        let failedConfig: HotKeyConfig?
    }

    /// 回滚失败提示（拼在方案切换失败弹窗后面）：列出原快捷键也未能恢复的槽位与它们的旧键；
    /// 没有回滚失败 → nil。
    static func rollbackFailureDetail(rollbackFailedSlots: [HotKeySlot],
                                      previous: [HotKeySlot: HotKeyConfig]) -> String? {
        guard !rollbackFailedSlots.isEmpty else { return nil }
        let items = rollbackFailedSlots.map { slot -> String in
            let config = previous[slot] ?? slot.defaultConfig
            return "\(HotKeyConflict.name(of: slot)) \(config.displayString)"
        }.joined(separator: L10n.t("、", ", "))
        return L10n.t("另：以下槽位的原快捷键未能恢复：%@。请重设这些快捷键或重启 tShot。",
                      "Also, the previous shortcuts for these slots couldn't be restored: %@. Set them again or restart tShot.",
                      items)
    }

    /// 切换方案后（「去改键」）该把焦点落到哪个槽位的录制框：
    /// 切换失败 → 失败的那个槽位（回滚后让用户直接改它）；切换成功 → 目标方案里按声明顺序第一个冲突槽位；
    /// 都没有 → nil。
    static func editFocusSlot(outcome: Outcome, targetIssues: [HotKeyIssue]) -> HotKeySlot? {
        if let failed = outcome.failedSlot { return failed }
        return targetIssues.first?.slot
    }

    static func apply(target: [HotKeySlot: HotKeyConfig],
                      current: [HotKeySlot: HotKeyConfig],
                      apply: (HotKeySlot, HotKeyConfig) -> String?) -> Outcome {
        var applied: [(slot: HotKeySlot, previous: HotKeyConfig)] = []
        for slot in HotKeySlot.allCases {
            guard let wanted = target[slot] else { continue }
            let now = current[slot] ?? slot.defaultConfig
            if HotKeyConflict.same(now, wanted) { continue }
            if apply(slot, wanted) != nil {
                var rolledBack: [HotKeySlot] = []
                var rollbackFailed: [HotKeySlot] = []
                for entry in applied.reversed() {
                    rolledBack.append(entry.slot)
                    // 回滚注册旧键的结果也要检查：失败说明该槽位暂时没有热键生效，不能静默丢弃
                    if apply(entry.slot, entry.previous) != nil {
                        rollbackFailed.append(entry.slot)
                    }
                }
                return Outcome(success: false,
                               failedSlot: slot,
                               appliedSlots: applied.map(\.slot),
                               rolledBackSlots: rolledBack,
                               rollbackFailedSlots: rollbackFailed,
                               failedConfig: wanted)
            }
            applied.append((slot, now))
        }
        return Outcome(success: true, failedSlot: nil, appliedSlots: applied.map(\.slot),
                       rolledBackSlots: [], rollbackFailedSlots: [], failedConfig: nil)
    }
}

/// 全局热键占用探测：临时用 Carbon 注册一次、马上注销（不保留任何热键）。
/// `RegisterEventHotKey` 返回非 noErr → 视为拒绝（可能被系统或其他 App 占用）。
/// 注意：Carbon 对「别的 App 已注册同一组合」不一定报错（系统可能允许重复注册），所以探测结果只作提示；
/// 真正注册失败仍由 `HotKeyApply` 回滚拦下。
enum HotKeyRegistrationProbe {
    static let probeHotKeyID: UInt32 = 0xFFFE

    static func probe(_ config: HotKeyConfig) -> OSStatus {
        guard config.isValid else { return OSStatus(paramErr) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            config.keyCode,
            config.modifiers,
            EventHotKeyID(signature: OSType(0x74536874), id: probeHotKeyID),   // 'tSht'，与主热键 id 区分
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if let ref { UnregisterEventHotKey(ref) }
        return status
    }

    /// `HotKeyConflict.issues(in:probe:)` 用的探测：nil = 没被拒；非 nil = 冲突原因（拒绝的 OSStatus）
    static func issueProbe(_ config: HotKeyConfig) -> Int32? {
        let status = probe(config)
        return status == noErr ? nil : status
    }
}
