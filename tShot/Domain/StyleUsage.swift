import Cocoa

/// 量化后的 sRGB 颜色（各通道 0...1000，约 1/1000 精度）：作为使用习惯排行的稳定 key
/// （Codable / Hashable 都是整数，不受颜色空间转换与浮点表示差异影响）。
struct RGBAColor: Hashable, Codable, Equatable {
    var red: Int
    var green: Int
    var blue: Int
    var alpha: Int

    private enum CodingKeys: String, CodingKey {
        case red, green, blue, alpha
    }

    init(red: Int, green: Int, blue: Int, alpha: Int = 1000) {
        self.red = min(max(red, 0), 1000)
        self.green = min(max(green, 0), 1000)
        self.blue = min(max(blue, 0), 1000)
        self.alpha = min(max(alpha, 0), 1000)
    }

    /// 0...1 分量版本；非有限值 → nil
    init?(redComponent: Double, greenComponent: Double, blueComponent: Double, alphaComponent: Double = 1) {
        guard redComponent.isFinite, greenComponent.isFinite,
              blueComponent.isFinite, alphaComponent.isFinite else { return nil }
        func step(_ value: Double) -> Int {
            Int((min(max(value, 0), 1) * 1000).rounded())
        }
        self.init(red: step(redComponent), green: step(greenComponent),
                  blue: step(blueComponent), alpha: step(alphaComponent))
    }

    init(color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let components = (
            Double(min(max(srgb.redComponent, 0), 1)),
            Double(min(max(srgb.greenComponent, 0), 1)),
            Double(min(max(srgb.blueComponent, 0), 1)),
            Double(min(max(srgb.alphaComponent, 0), 1))
        )
        self.init(red: Int((components.0 * 1000).rounded()),
                  green: Int((components.1 * 1000).rounded()),
                  blue: Int((components.2 * 1000).rounded()),
                  alpha: Int((components.3 * 1000).rounded()))
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 1000, green: CGFloat(green) / 1000,
                blue: CGFloat(blue) / 1000, alpha: CGFloat(alpha) / 1000)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(red: try container.decode(Int.self, forKey: .red),
                  green: try container.decode(Int.self, forKey: .green),
                  blue: try container.decode(Int.self, forKey: .blue),
                  alpha: try container.decode(Int.self, forKey: .alpha))
    }
}

/// 一个标注工具的「样式组合」key：颜色 + 大小（大小按 0.5 取整成半步数）。
/// 方框线宽、文本字号、打码格子大小等都用同一个 size 字段（各工具桶独立，语义由工具决定）。
struct StyleComboKey: Hashable, Codable, Equatable {
    var color: RGBAColor
    /// 大小 = sizeHalfSteps / 2（如 4.0pt → 8；-1 只用于旧颜色迁移的占位桶）
    var sizeHalfSteps: Int

    init(color: RGBAColor, sizeHalfSteps: Int) {
        self.color = color
        self.sizeHalfSteps = min(max(sizeHalfSteps, -2), 400)
    }

    init(color: NSColor, lineWidth: CGFloat) {
        let steps = (lineWidth * 2).rounded()
        self.init(color: RGBAColor(color: color),
                  sizeHalfSteps: steps.isFinite ? Int(min(max(steps, 0), 400)) : 0)
    }

    var nsColor: NSColor { color.nsColor }
    var size: CGFloat { CGFloat(sizeHalfSteps) / 2 }
}

/// 使用习惯历史：按桶（维度）存多份泛型排行。
/// 目前接入的维度是每个标注工具一个「样式组合（颜色 + 大小）」桶；
/// 色盘的常用色行由所有桶按颜色聚合投影得出（单一数据源，不再单独记一份颜色）。
struct UsageHistory: Equatable {
    /// 桶名 → 排行。桶名：`style.<toolPersistenceKey>`；`legacy.colors` 是旧版纯颜色记录迁移的占位桶
    private(set) var rankings: [String: UsageRanking<StyleComboKey>]

    /// 色盘底部最多显示几个本工具常用样式组合
    static let maxDisplayedStyleCombos = 3
    /// 旧版纯颜色使用记录（没有工具 / 大小信息）迁移后的占位桶
    static let legacyColorBucket = "legacy.colors"

    init(rankings: [String: UsageRanking<StyleComboKey>] = [:]) {
        self.rankings = rankings.filter { !$0.value.entries.isEmpty }
    }

    static func styleBucketName(for tool: AnnotationTool) -> String {
        "style." + tool.persistenceKey
    }

    /// 记一次「新标注落成」的样式使用（颜色 + 大小）
    mutating func recordStyleUse(tool: AnnotationTool, color: NSColor, lineWidth: CGFloat, at now: Date = Date()) {
        let bucket = Self.styleBucketName(for: tool)
        var ranking = rankings[bucket] ?? UsageRanking<StyleComboKey>()
        ranking.record(StyleComboKey(color: color, lineWidth: lineWidth), at: now)
        rankings[bucket] = ranking
    }

    /// 某工具的常用样式组合（颜色 + 大小），按排行偏好取前 `limit` 个
    func rankedStyleCombos(for tool: AnnotationTool,
                           now: Date = Date(),
                           preferences: UsageRankingPreferences = .default,
                           limit: Int = UsageHistory.maxDisplayedStyleCombos) -> [StyleComboKey] {
        guard let ranking = rankings[Self.styleBucketName(for: tool)] else { return [] }
        return ranking.ranked(now: now, preferences: preferences, limit: limit)
    }

    /// 色盘常用色：所有桶的组合按颜色聚合投影后排行（同色次数相加、时间戳合并）
    func rankedColors(now: Date = Date(),
                      preferences: UsageRankingPreferences = .default,
                      limit: Int = UsageRankingLimits.maxVisible) -> [NSColor] {
        var combined = UsageRanking<RGBAColor>()
        for ranking in rankings.values {
            combined.merge(ranking.aggregated { $0.color })
        }
        return combined.ranked(now: now, preferences: preferences, limit: limit).map(\.nsColor)
    }

    /// 某工具的常用大小：把该工具桶的组合按大小聚合投影（给以后按大小出快速选项留的口子）
    func rankedSizes(for tool: AnnotationTool,
                     now: Date = Date(),
                     preferences: UsageRankingPreferences = .default,
                     limit: Int = UsageRankingLimits.maxVisible) -> [CGFloat] {
        guard let ranking = rankings[Self.styleBucketName(for: tool)] else { return [] }
        let bySize = ranking.aggregated { $0.sizeHalfSteps }
        return bySize.ranked(now: now, preferences: preferences, limit: limit).map { CGFloat($0) / 2 }
    }
}

/// 使用习惯历史持久化：独立版本化 JSON 快照（`tShot.usageHistory.v1`）。
/// 新键缺失时会从旧 `ToolStyleStore` 快照里的 `colorUsages` / `recentColors` 迁移到 `legacy.colors` 占位桶。
enum UsageHistoryStore {
    /// 默认 UserDefaults 键（带版本号）
    static let defaultPersistenceKey = "tShot.usageHistory.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct EntryRecord: Codable {
        var r: Int
        var g: Int
        var b: Int
        var a: Int
        var size: Int
        var count: Int
        var lastUsedAt: Double
        var uses: [Double]?
    }

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = UsageHistoryStore.currentSnapshotVersion
        var version: Int
        var buckets: [String: [EntryRecord]]?
    }

    // MARK: - 读 / 写

    /// 读使用习惯历史：新键存在 → 解码（损坏 / 未知版本 → 空）；
    /// 新键缺失 → 尝试从旧 ToolStyleStore 快照迁移颜色使用记录
    static func load(defaults: UserDefaults = .standard,
                     key: String = UsageHistoryStore.defaultPersistenceKey,
                     legacyToolStyleKey: String = ToolStyleStore.defaultPersistenceKey) -> UsageHistory {
        if let data = defaults.data(forKey: key) {
            return history(from: data)
        }
        return migratedHistory(fromLegacyToolStyleData: defaults.data(forKey: legacyToolStyleKey))
    }

    /// 便捷：读 → 记一次样式使用（新标注落成时调用）→ 写回
    static func recordStyleUse(tool: AnnotationTool, color: NSColor, lineWidth: CGFloat,
                               at now: Date = Date(), defaults: UserDefaults = .standard,
                               key: String = UsageHistoryStore.defaultPersistenceKey,
                               legacyToolStyleKey: String = ToolStyleStore.defaultPersistenceKey) {
        var history = load(defaults: defaults, key: key, legacyToolStyleKey: legacyToolStyleKey)
        history.recordStyleUse(tool: tool, color: color, lineWidth: lineWidth, at: now)
        save(history, defaults: defaults, key: key)
    }

    /// 写入使用习惯历史（版本化 JSON）；失败静默
    static func save(_ history: UsageHistory,
                     defaults: UserDefaults = .standard,
                     key: String = UsageHistoryStore.defaultPersistenceKey) {
        VersionedSnapshotStore.save(snapshot(history), to: defaults, key: key)
    }

    /// 清除使用习惯历史
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = UsageHistoryStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 纯编解码 / 迁移（可单测）

    static func snapshotData(_ history: UsageHistory) -> Data? {
        VersionedSnapshotStore.encode(snapshot(history))
    }

    /// 从新快照 Data 还原：非 JSON / 版本不对 → 空；单条坏记录跳过
    static func history(from data: Data?) -> UsageHistory {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return UsageHistory()
        }
        var rankings: [String: UsageRanking<StyleComboKey>] = [:]
        for (bucket, records) in snapshot.buckets ?? [:] {
            let entries: [UsageEntry<StyleComboKey>] = records.compactMap { record in
                guard record.count > 0, record.lastUsedAt.isFinite else { return nil }
                // 快照里颜色已经是 0...1000 量化整数（不是 0...1 分量），越界由 RGBAColor 夹取
                let color = RGBAColor(red: record.r, green: record.g, blue: record.b, alpha: record.a)
                let stamps = (record.uses ?? [])
                    .filter { $0.isFinite }
                    .map { Date(timeIntervalSince1970: $0) }
                let key = StyleComboKey(color: color, sizeHalfSteps: record.size)
                return UsageEntry(key: key, totalCount: record.count,
                                  lastUsedAt: Date(timeIntervalSince1970: record.lastUsedAt),
                                  useTimestamps: stamps)
            }
            let ranking = UsageRanking<StyleComboKey>(entries: entries)
            if !ranking.entries.isEmpty { rankings[bucket] = ranking }
        }
        return UsageHistory(rankings: rankings)
    }

    private struct LegacyColorOnly: Decodable {
        var r: Double
        var g: Double
        var b: Double
        var a: Double
    }

    private struct LegacyColorUsage: Decodable {
        var r: Double
        var g: Double
        var b: Double
        var a: Double
        var count: Int?
        var lastUsedAt: Double?
        var uses: [Double]?
    }

    private struct LegacyToolStyleSnapshot: Decodable {
        var colorUsages: [LegacyColorUsage]?
        var recentColors: [LegacyColorOnly]?
    }

    /// 旧 ToolStyleStore 快照 → 使用习惯历史（颜色记录进 `legacy.colors` 占位桶，size 固定 -1）：
    /// - 优先 `colorUsages`（保留 count / lastUsedAt / uses）
    /// - 否则 `recentColors`（最新在前 → count = 1，时间戳用固定递减基准保留原顺序）
    static func migratedHistory(fromLegacyToolStyleData data: Data?) -> UsageHistory {
        guard let data, let legacy = try? JSONDecoder().decode(LegacyToolStyleSnapshot.self, from: data) else {
            return UsageHistory()
        }
        var entries: [UsageEntry<StyleComboKey>] = []
        if let usages = legacy.colorUsages {
            for usage in usages {
                guard let count = usage.count, count > 0,
                      let last = usage.lastUsedAt, last.isFinite,
                      let color = RGBAColor(redComponent: usage.r, greenComponent: usage.g,
                                            blueComponent: usage.b, alphaComponent: usage.a) else {
                    continue
                }
                let stamps = (usage.uses ?? []).filter { $0.isFinite }.map { Date(timeIntervalSince1970: $0) }
                let key = StyleComboKey(color: color, sizeHalfSteps: -1)
                entries.append(UsageEntry(key: key, totalCount: count,
                                          lastUsedAt: Date(timeIntervalSince1970: last),
                                          useTimestamps: stamps))
            }
        } else if let recent = legacy.recentColors {
            for (index, record) in recent.enumerated() {
                guard let color = RGBAColor(redComponent: record.r, greenComponent: record.g,
                                            blueComponent: record.b, alphaComponent: record.a) else {
                    continue
                }
                let stamp = Date(timeIntervalSince1970: Double(recent.count - index))
                let key = StyleComboKey(color: color, sizeHalfSteps: -1)
                entries.append(UsageEntry(key: key, totalCount: 1, lastUsedAt: stamp, useTimestamps: []))
            }
        }
        let ranking = UsageRanking<StyleComboKey>(entries: entries)
        guard !ranking.entries.isEmpty else { return UsageHistory() }
        return UsageHistory(rankings: [UsageHistory.legacyColorBucket: ranking])
    }

    private static func snapshot(_ history: UsageHistory) -> Snapshot {
        var buckets: [String: [EntryRecord]] = [:]
        for (bucket, ranking) in history.rankings {
            let records: [EntryRecord] = ranking.entries.compactMap { entry in
                guard entry.totalCount > 0 else { return nil }
                let color = entry.key.color
                return EntryRecord(r: color.red, g: color.green, b: color.blue, a: color.alpha,
                                   size: entry.key.sizeHalfSteps,
                                   count: entry.totalCount,
                                   lastUsedAt: entry.lastUsedAt.timeIntervalSince1970,
                                   uses: entry.useTimestamps.map(\.timeIntervalSince1970))
            }
            if !records.isEmpty { buckets[bucket] = records }
        }
        return Snapshot(version: currentSnapshotVersion, buckets: buckets)
    }
}
