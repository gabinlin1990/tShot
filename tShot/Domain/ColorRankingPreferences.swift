import Foundation

/// 色盘常用色排序模式（三选一）：
/// - frequent：按总使用次数降序，次数相同按最近使用时间降序（默认）
/// - recent：按最近使用时间降序
/// - trend：按统计窗口内的使用次数降序 → 总次数降序 → 最近使用时间降序
enum ColorRankingMode: String, CaseIterable, Codable, Equatable {
    case frequent
    case recent
    case trend

    var title: String {
        switch self {
        case .frequent: return L10n.t("常用优先", "Frequent first")
        case .recent: return L10n.t("最近使用", "Recently used")
        case .trend: return L10n.t("近期趋势", "Recent trend")
        }
    }
}

/// 色盘排序偏好（纯值）：模式 + 「近期趋势」的统计窗口天数。
struct ColorRankingPreferences: Equatable {
    var mode: ColorRankingMode
    var trendWindowDays: Int

    /// 「近期趋势」窗口只开放这几档（也决定使用记录最多保留多久）
    static let trendWindowOptions: [Int] = [7, 14, 30, 90]
    static let defaultTrendWindowDays = 30

    static let `default` = ColorRankingPreferences(mode: .frequent,
                                                   trendWindowDays: defaultTrendWindowDays)

    /// 规整：窗口只认预设档位，其余回退 30 天
    init(mode: ColorRankingMode, trendWindowDays: Int) {
        self.mode = mode
        self.trendWindowDays = Self.trendWindowOptions.contains(trendWindowDays)
            ? trendWindowDays
            : Self.defaultTrendWindowDays
    }

    /// 窗口档位显示名（如「30 天」/「30 days」）
    static func windowTitle(days: Int) -> String {
        L10n.t("%@ 天", "%@ days", String(days))
    }
}

/// 排序偏好持久化：版本化 JSON 快照；缺失 / 损坏 / 未知版本 / 未知模式 / 非预设窗口一律回退默认
/// （常用优先 + 30 天）。独立于工具样式快照，避免样式写盘把排序偏好覆盖回旧值。
enum ColorRankingPreferencesStore {
    /// 默认 UserDefaults 键（带版本号）
    static let defaultPersistenceKey = "tShot.colorRankingPreferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = ColorRankingPreferencesStore.currentSnapshotVersion
        var version: Int
        var mode: String?
        var trendWindowDays: Int?
    }

    // MARK: - 读 / 写

    /// 读出色盘排序偏好；缺失 / 损坏 / 未知版本 → 默认
    static func load(defaults: UserDefaults = .standard,
                     key: String = ColorRankingPreferencesStore.defaultPersistenceKey) -> ColorRankingPreferences {
        preferences(from: defaults.data(forKey: key))
    }

    /// 写入色盘排序偏好（版本化 JSON）；失败静默
    static func save(_ preferences: ColorRankingPreferences,
                     defaults: UserDefaults = .standard,
                     key: String = ColorRankingPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.save(snapshot(preferences), to: defaults, key: key)
    }

    /// 清除持久化（回到默认：常用优先 + 30 天）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = ColorRankingPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 纯编解码（可单测）

    static func snapshotData(_ preferences: ColorRankingPreferences) -> Data? {
        VersionedSnapshotStore.encode(snapshot(preferences))
    }

    /// 从快照 Data 还原：非 JSON / 版本不对 → 默认；未知模式 → 常用优先；窗口非预设档位 → 30 天
    static func preferences(from data: Data?) -> ColorRankingPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return .default
        }
        let mode = snapshot.mode.flatMap(ColorRankingMode.init(rawValue:)) ?? .frequent
        return ColorRankingPreferences(
            mode: mode,
            trendWindowDays: snapshot.trendWindowDays ?? ColorRankingPreferences.defaultTrendWindowDays
        )
    }

    private static func snapshot(_ preferences: ColorRankingPreferences) -> Snapshot {
        Snapshot(version: currentSnapshotVersion,
                 mode: preferences.mode.rawValue,
                 trendWindowDays: preferences.trendWindowDays)
    }
}
