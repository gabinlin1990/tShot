import Foundation

/// 使用习惯排行模式（三选一，适用于所有接入习惯统计的维度）：
/// - frequent：按总使用次数降序，次数相同按最近使用时间降序（默认）
/// - recent：按最近使用时间降序
/// - trend：按统计窗口内的使用次数降序 → 总次数降序 → 最近使用时间降序
enum UsageRankingMode: String, CaseIterable, Codable, Equatable {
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

/// 排行偏好（纯值）：模式 + 「近期趋势」的统计窗口天数。
struct UsageRankingPreferences: Equatable {
    var mode: UsageRankingMode
    var trendWindowDays: Int

    /// 「近期趋势」窗口只开放这几档（也决定使用记录最多保留多久）
    static let trendWindowOptions: [Int] = [7, 14, 30, 90]
    static let defaultTrendWindowDays = 30

    static let `default` = UsageRankingPreferences(mode: .frequent,
                                                   trendWindowDays: defaultTrendWindowDays)

    /// 规整：窗口只认预设档位，其余回退 30 天
    init(mode: UsageRankingMode, trendWindowDays: Int) {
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

/// 排行偏好持久化：版本化 JSON 快照；缺失 / 损坏 / 未知版本 / 未知模式 / 非预设窗口一律回退默认
/// （常用优先 + 30 天）。独立于工具样式快照，避免样式写盘把排序偏好覆盖回旧值。
enum UsageRankingPreferencesStore {
    /// 默认 UserDefaults 键（带版本号）
    static let defaultPersistenceKey = "tShot.usageRankingPreferences.v1"
    /// 旧版「色盘常用色排序」偏好键（只读兼容：新键缺失时从它读一次，下次保存写新键）
    static let legacyPersistenceKey = "tShot.colorRankingPreferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = UsageRankingPreferencesStore.currentSnapshotVersion
        var version: Int
        var mode: String?
        var trendWindowDays: Int?
    }

    // MARK: - 读 / 写

    /// 读出排序偏好；新键缺失时兼容旧键；都没有 / 损坏 / 未知版本 → 默认
    static func load(defaults: UserDefaults = .standard,
                     key: String = UsageRankingPreferencesStore.defaultPersistenceKey,
                     legacyKey: String = UsageRankingPreferencesStore.legacyPersistenceKey) -> UsageRankingPreferences {
        if let data = defaults.data(forKey: key) {
            return preferences(from: data)
        }
        if legacyKey != key, let legacyData = defaults.data(forKey: legacyKey) {
            return preferences(from: legacyData)
        }
        return .default
    }

    /// 写入排序偏好（版本化 JSON）；失败静默
    static func save(_ preferences: UsageRankingPreferences,
                     defaults: UserDefaults = .standard,
                     key: String = UsageRankingPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.save(snapshot(preferences), to: defaults, key: key)
    }

    /// 清除持久化（回到默认：常用优先 + 30 天；新旧键一起清）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = UsageRankingPreferencesStore.defaultPersistenceKey,
                                 legacyKey: String = UsageRankingPreferencesStore.legacyPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
        if legacyKey != key {
            VersionedSnapshotStore.clear(in: defaults, key: legacyKey)
        }
    }

    // MARK: - 纯编解码（可单测）

    static func snapshotData(_ preferences: UsageRankingPreferences) -> Data? {
        VersionedSnapshotStore.encode(snapshot(preferences))
    }

    /// 从快照 Data 还原：非 JSON / 版本不对 → 默认；未知模式 → 常用优先；窗口非预设档位 → 30 天
    static func preferences(from data: Data?) -> UsageRankingPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return .default
        }
        let mode = snapshot.mode.flatMap(UsageRankingMode.init(rawValue:)) ?? .frequent
        return UsageRankingPreferences(
            mode: mode,
            trendWindowDays: snapshot.trendWindowDays ?? UsageRankingPreferences.defaultTrendWindowDays
        )
    }

    private static func snapshot(_ preferences: UsageRankingPreferences) -> Snapshot {
        Snapshot(version: currentSnapshotVersion,
                 mode: preferences.mode.rawValue,
                 trendWindowDays: preferences.trendWindowDays)
    }
}

/// 习惯排行引擎的容量 / 窗口口径（泛型类型里不能放 static 存储属性，统一收在这里）
enum UsageRankingLimits {
    /// 每个维度最多显示几条
    static let maxVisible = 6
    /// 每个桶内部最多跟踪几条 key（超出按 LRU 淘汰最久没用的）
    static let maxTracked = 16
    /// 使用时间戳最多保留多少天（= 最大统计窗口 90 天）
    static let maxWindowDays = 90
    /// 单个 key 最多留多少个时间戳（防止异常高频把快照撑大）
    static let maxTimestampsPerKey = 400
}

/// 一条 key 的使用记录（泛型引擎的数据单元）
struct UsageEntry<Key: Hashable>: Equatable {
    var key: Key
    /// 总使用次数（「常用优先」主排序键；超出时间窗口后仍保留）
    var totalCount: Int
    /// 最近一次使用时间
    var lastUsedAt: Date
    /// 近 `UsageRankingLimits.maxWindowDays` 天内的使用时间点（「近期趋势」窗口次数由它现算）
    var useTimestamps: [Date]
}

/// 通用使用习惯排行引擎（纯值，泛型，不依赖任何具体维度）：
/// 记录（总次数 + 最近使用时间 + 时间戳）、去重合并、LRU 容量、时间戳裁剪、三种排序模式。
struct UsageRanking<Key: Hashable>: Equatable {
    private(set) var entries: [UsageEntry<Key>]

    init(entries: [UsageEntry<Key>] = []) {
        self.entries = Self.normalized(entries)
    }

    /// 规整：丢弃非正次数、同 key 合并（次数相加、最近使用取较新、时间戳合并排序并截断）、
    /// 按最近使用时间保留最多 `maxTracked` 条；输入顺序作为打平时的稳定兜底。
    static func normalized(_ entries: [UsageEntry<Key>]) -> [UsageEntry<Key>] {
        var result: [UsageEntry<Key>] = []
        var indexByKey: [Key: Int] = [:]
        let maxStamps = UsageRankingLimits.maxTimestampsPerKey
        for entry in entries where entry.totalCount > 0 {
            var copy = entry
            copy.useTimestamps = entry.useTimestamps
                .filter { $0.timeIntervalSince1970.isFinite }
                .sorted()
            if copy.useTimestamps.count > maxStamps {
                copy.useTimestamps.removeFirst(copy.useTimestamps.count - maxStamps)
            }
            if let index = indexByKey[copy.key] {
                result[index].totalCount += copy.totalCount
                result[index].lastUsedAt = max(result[index].lastUsedAt, copy.lastUsedAt)
                let merged = (result[index].useTimestamps + copy.useTimestamps).sorted()
                result[index].useTimestamps = merged.count > maxStamps
                    ? Array(merged.suffix(maxStamps))
                    : merged
            } else {
                indexByKey[copy.key] = result.count
                result.append(copy)
            }
        }
        if result.count > UsageRankingLimits.maxTracked {
            let keep = result.enumerated().sorted { lhs, rhs in
                if lhs.element.lastUsedAt != rhs.element.lastUsedAt {
                    return lhs.element.lastUsedAt > rhs.element.lastUsedAt
                }
                return lhs.offset < rhs.offset
            }.prefix(UsageRankingLimits.maxTracked)
            let keepOffsets = Set(keep.map(\.offset))
            result = result.enumerated().compactMap { keepOffsets.contains($0.offset) ? $0.element : nil }
        }
        return result
    }

    /// 记一次使用：对应 key 总次数 +1、写时间戳、按 LRU 控制跟踪条数
    mutating func record(_ key: Key, at now: Date = Date()) {
        let horizon = now.addingTimeInterval(-Double(UsageRankingLimits.maxWindowDays) * 86400)
        var list = entries.map { entry -> UsageEntry<Key> in
            var copy = entry
            copy.useTimestamps = copy.useTimestamps.filter { $0 >= horizon }
            return copy
        }
        if let index = list.firstIndex(where: { $0.key == key }) {
            list[index].totalCount += 1
            list[index].lastUsedAt = max(list[index].lastUsedAt, now)
            list[index].useTimestamps.append(now)
            if list[index].useTimestamps.count > UsageRankingLimits.maxTimestampsPerKey {
                list[index].useTimestamps.removeFirst(
                    list[index].useTimestamps.count - UsageRankingLimits.maxTimestampsPerKey
                )
            }
        } else {
            list.append(UsageEntry(key: key, totalCount: 1, lastUsedAt: now, useTimestamps: [now]))
        }
        if list.count > UsageRankingLimits.maxTracked {
            let overflow = list.count - UsageRankingLimits.maxTracked
            let evictOrder = list.indices.sorted { lhs, rhs in
                if list[lhs].lastUsedAt != list[rhs].lastUsedAt {
                    return list[lhs].lastUsedAt < list[rhs].lastUsedAt
                }
                return lhs < rhs
            }
            let evicted = Set(evictOrder.prefix(overflow))
            list = list.enumerated().compactMap { evicted.contains($0.offset) ? nil : $0.element }
        }
        entries = list
    }

    /// 合并另一份同类型排行（同 key 按规整规则合并）
    mutating func merge(_ other: UsageRanking<Key>) {
        entries = Self.normalized(entries + other.entries)
    }

    /// 按排序偏好排出前 `limit` 个 key：
    /// - frequent：总次数降序 → 最近使用降序
    /// - recent：最近使用降序 → 总次数降序
    /// - trend：窗口内次数降序 → 总次数降序 → 最近使用降序
    /// 打平再按记录插入顺序（稳定，不抖）。`now` 可注入，便于单测窗口边界。
    func ranked(now: Date = Date(),
                preferences: UsageRankingPreferences = .default,
                limit: Int = UsageRankingLimits.maxVisible) -> [Key] {
        guard limit > 0 else { return [] }
        let windowStart = now.addingTimeInterval(-Double(preferences.trendWindowDays) * 86400)
        let projected: [(entry: UsageEntry<Key>, index: Int, windowCount: Int)] = entries.enumerated().map { index, entry in
            let windowCount = entry.useTimestamps.reduce(0) { count, stamp in
                count + ((stamp >= windowStart && stamp <= now) ? 1 : 0)
            }
            return (entry, index, windowCount)
        }
        let sorted: [(entry: UsageEntry<Key>, index: Int, windowCount: Int)]
        switch preferences.mode {
        case .frequent:
            sorted = projected.sorted { lhs, rhs in
                if lhs.entry.totalCount != rhs.entry.totalCount { return lhs.entry.totalCount > rhs.entry.totalCount }
                if lhs.entry.lastUsedAt != rhs.entry.lastUsedAt { return lhs.entry.lastUsedAt > rhs.entry.lastUsedAt }
                return lhs.index < rhs.index
            }
        case .recent:
            sorted = projected.sorted { lhs, rhs in
                if lhs.entry.lastUsedAt != rhs.entry.lastUsedAt { return lhs.entry.lastUsedAt > rhs.entry.lastUsedAt }
                if lhs.entry.totalCount != rhs.entry.totalCount { return lhs.entry.totalCount > rhs.entry.totalCount }
                return lhs.index < rhs.index
            }
        case .trend:
            sorted = projected.sorted { lhs, rhs in
                if lhs.windowCount != rhs.windowCount { return lhs.windowCount > rhs.windowCount }
                if lhs.entry.totalCount != rhs.entry.totalCount { return lhs.entry.totalCount > rhs.entry.totalCount }
                if lhs.entry.lastUsedAt != rhs.entry.lastUsedAt { return lhs.entry.lastUsedAt > rhs.entry.lastUsedAt }
                return lhs.index < rhs.index
            }
        }
        return sorted.prefix(limit).map(\.entry.key)
    }

    /// 把 key 投影到另一种维度（如「样式组合 → 颜色」）后合并成新排行（同新 key 自动合并次数 / 时间戳）
    func aggregated<NewKey: Hashable>(by transform: (Key) -> NewKey) -> UsageRanking<NewKey> {
        UsageRanking<NewKey>(entries: entries.map {
            UsageEntry(key: transform($0.key), totalCount: $0.totalCount,
                       lastUsedAt: $0.lastUsedAt, useTimestamps: $0.useTimestamps)
        })
    }
}
