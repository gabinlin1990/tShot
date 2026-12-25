import Foundation

/// OCR 选项持久化：设置窗口 / OCR 按钮右键菜单读写，识别时读取精度档位与识别语言。
/// 存 UserDefaults 的**版本化 JSON 快照**（带 version 字段）：缺失 / 损坏 / 版本不识别 / 值越界
/// 一律回退默认（不崩）；老版本写的裸 key `tShot.ocr.level` 仍能读出来（迁移兜底）；
/// 老快照没有 `languages` 字段 → 默认全部主流语言（兼容旧数据）。
enum OCROptionsStore {
    /// 老版本用的裸字符串 key（只读，用于迁移）
    static let legacyLevelKey = "tShot.ocr.level"
    /// 版本化快照 key
    static let persistenceKey = "tShot.ocr.options.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    /// 设置窗口下拉 / OCR 按钮菜单里可选的精度档位（精确在前，默认档）
    static let selectableLevels: [OCRRecognitionLevel] = [.accurate, .fast]

    /// 快照内容（version = 1；languages 为后加可选字段，老快照解码为 nil）
    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = OCROptionsStore.currentSnapshotVersion
        var version: Int
        var level: String
        var languages: [String]?
    }

    /// 长名（设置窗口下拉用）
    static func title(for level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return L10n.t("精确（稍慢，推荐）", "Accurate (slower, recommended)")
        case .fast: return L10n.t("快速（低精度）", "Fast (less accurate)")
        }
    }

    /// 短名（OCR 按钮菜单用）
    static func shortTitle(for level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return L10n.t("精确", "Accurate")
        case .fast: return L10n.t("快速", "Fast")
        }
    }

    /// 稳定字符串键（存 UserDefaults / 菜单 representedObject 用）
    static func string(from level: OCRRecognitionLevel) -> String {
        switch level {
        case .accurate: return "accurate"
        case .fast: return "fast"
        }
    }

    static func level(from raw: String) -> OCRRecognitionLevel? {
        switch raw {
        case "accurate": return .accurate
        case "fast": return .fast
        default: return nil
        }
    }

    // MARK: - 读写

    /// 读出保存的精度档位；缺失 / 损坏 / 未知版本 / 未知值 → 回退默认（精确）
    static func load(defaults: UserDefaults = .standard) -> OCRRecognitionLevel {
        // 1) 版本化快照优先
        if let snapshot = loadSnapshot(defaults: defaults), let level = level(from: snapshot.level) {
            return level
        }
        // 2) 老版本的裸 key（迁移兜底）：值不认识就当没配过
        if let legacy = defaults.string(forKey: legacyLevelKey), let level = level(from: legacy) {
            return level
        }
        // 3) 默认档
        return OCROptions.default.level
    }

    /// 读出保存的识别语言：缺失 / 损坏 / 未知值 / 空列表 → 默认全部主流语言
    static func loadLanguages(defaults: UserDefaults = .standard) -> [String] {
        guard let snapshot = loadSnapshot(defaults: defaults), let raw = snapshot.languages else {
            return OCRLanguage.defaultIdentifiers
        }
        return OCRLanguage.normalized(raw)
    }

    /// 保存精度档位（保留已保存的识别语言）
    static func save(_ level: OCRRecognitionLevel, defaults: UserDefaults = .standard) {
        let languages = loadLanguages(defaults: defaults)
        VersionedSnapshotStore.save(Snapshot(version: currentSnapshotVersion,
                                             level: string(from: level),
                                             languages: languages),
                                    to: defaults, key: persistenceKey)
        // 老 key 已迁到快照里：清掉免得以后两份打架
        defaults.removeObject(forKey: legacyLevelKey)
    }

    /// 保存识别语言（去重 / 过滤未知 / 空回退默认，保留当前精度档位）
    static func saveLanguages(_ languages: [String], defaults: UserDefaults = .standard) {
        let level = load(defaults: defaults)
        VersionedSnapshotStore.save(Snapshot(version: currentSnapshotVersion,
                                             level: string(from: level),
                                             languages: OCRLanguage.normalized(languages)),
                                    to: defaults, key: persistenceKey)
        defaults.removeObject(forKey: legacyLevelKey)
    }

    /// 清掉持久化（回到默认精度与默认语言）
    static func clearPersistence(defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.clear(in: defaults, key: persistenceKey)
        defaults.removeObject(forKey: legacyLevelKey)
    }

    /// 当前生效的整套 OCR 选项：精度与识别语言换成保存的档位，其余沿用默认
    static func options(defaults: UserDefaults = .standard) -> OCROptions {
        var options = OCROptions.default
        options.level = load(defaults: defaults)
        options.languages = loadLanguages(defaults: defaults)
        return options
    }

    // MARK: - 快照解析（纯逻辑）

    private static func loadSnapshot(defaults: UserDefaults) -> Snapshot? {
        VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: persistenceKey)
    }

    /// 解析快照 Data：非 JSON / 版本不认 / 值不认 → nil（调用方回退）
    static func level(fromSnapshot data: Data) -> OCRRecognitionLevel? {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return nil
        }
        return level(from: snapshot.level)
    }

    static func snapshotData(_ level: OCRRecognitionLevel) -> Data? {
        VersionedSnapshotStore.encode(Snapshot(version: currentSnapshotVersion,
                                               level: string(from: level),
                                               languages: nil))
    }
}
