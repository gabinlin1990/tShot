import Foundation

/// 最近取色历史：去重（同色只留最新那次）、最新在前、最多 N 条（默认 10）；
/// 版本化 JSON 快照存 UserDefaults，缺失 / 损坏 / 未知版本一律回退空历史。纯逻辑，可单测。
enum RecentColorStore {
    /// 默认 UserDefaults 键（带版本号）
    static let defaultPersistenceKey = "tShot.recentColors.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1
    /// 默认最多记几条
    static let defaultMaxCount = 10

    private struct Entry: Codable {
        var red: Int
        var green: Int
        var blue: Int
    }

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = RecentColorStore.currentSnapshotVersion
        var version: Int
        var colors: [Entry]
    }

    // MARK: - 纯逻辑

    /// 规整历史：按原顺序（最新在前）去重 + 截断到 maxCount；maxCount < 1 → 空
    static func normalize(_ samples: [ColorMagnifier.Sample],
                          maxCount: Int = RecentColorStore.defaultMaxCount) -> [ColorMagnifier.Sample] {
        let limit = max(maxCount, 0)
        guard limit > 0 else { return [] }
        var seen = Set<Int>()
        var result: [ColorMagnifier.Sample] = []
        result.reserveCapacity(min(samples.count, limit))
        for sample in samples where result.count < limit {
            let key = Int(sample.red) << 16 | Int(sample.green) << 8 | Int(sample.blue)
            guard seen.insert(key).inserted else { continue }
            result.append(sample)
        }
        return result
    }

    /// 把一次新取到的颜色记进历史：置顶 + 去重 + 截断（纯函数，方便单测）
    static func appending(_ sample: ColorMagnifier.Sample,
                          to history: [ColorMagnifier.Sample],
                          maxCount: Int = RecentColorStore.defaultMaxCount) -> [ColorMagnifier.Sample] {
        normalize([sample] + history, maxCount: maxCount)
    }

    // MARK: - 读 / 写

    /// 读最近取色历史（最新在前）；缺失 / 损坏 / 未知版本 → 空数组
    static func load(defaults: UserDefaults = .standard,
                     key: String = RecentColorStore.defaultPersistenceKey) -> [ColorMagnifier.Sample] {
        colors(from: defaults.data(forKey: key))
    }

    /// 记一条新颜色（置顶去重 + 截断），返回记录后的历史
    @discardableResult
    static func record(_ sample: ColorMagnifier.Sample,
                       defaults: UserDefaults = .standard,
                       key: String = RecentColorStore.defaultPersistenceKey,
                       maxCount: Int = RecentColorStore.defaultMaxCount) -> [ColorMagnifier.Sample] {
        let updated = appending(sample, to: load(defaults: defaults, key: key), maxCount: maxCount)
        save(updated, defaults: defaults, key: key)
        return updated
    }

    /// 覆盖写入历史（写入前先规整）
    static func save(_ samples: [ColorMagnifier.Sample],
                     defaults: UserDefaults = .standard,
                     key: String = RecentColorStore.defaultPersistenceKey) {
        VersionedSnapshotStore.save(snapshot(samples), to: defaults, key: key)
    }

    /// 清掉历史（回到空）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = RecentColorStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 纯编解码（可单测）

    private static func snapshot(_ samples: [ColorMagnifier.Sample]) -> Snapshot {
        let entries = normalize(samples).map {
            Entry(red: Int($0.red), green: Int($0.green), blue: Int($0.blue))
        }
        return Snapshot(version: currentSnapshotVersion, colors: entries)
    }

    static func snapshotData(_ samples: [ColorMagnifier.Sample]) -> Data? {
        VersionedSnapshotStore.encode(snapshot(samples))
    }

    /// 从快照 Data 还原历史：非 JSON / 版本不对 → 空；单个元素越界（不在 0...255）就跳过它；
    /// 读出后再去重 + 截断（防止手改 / 旧数据带重复条目）
    static func colors(from data: Data?) -> [ColorMagnifier.Sample] {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return []
        }
        var samples: [ColorMagnifier.Sample] = []
        for entry in snapshot.colors {
            guard (0...255).contains(entry.red),
                  (0...255).contains(entry.green),
                  (0...255).contains(entry.blue) else { continue }
            samples.append(ColorMagnifier.Sample(red: UInt8(entry.red),
                                                 green: UInt8(entry.green),
                                                 blue: UInt8(entry.blue)))
        }
        return normalize(samples)
    }
}
