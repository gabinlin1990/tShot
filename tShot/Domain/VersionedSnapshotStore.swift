import Foundation

/// 带 `version` 信封的持久化 JSON 快照（各 store 自己的私有 `Snapshot` 结构实现它）。
/// 磁盘格式仍是各 store 原本的扁平 JSON（`{ "version": 1, ... }`），不长嵌套层、老数据完全兼容。
protocol VersionedSnapshot: Codable {
    /// 当前快照格式版本
    static var currentVersion: Int { get }
    /// 这份快照的格式版本（解码后必须等于 `currentVersion` 才认）
    var version: Int { get }
}

/// 版本化 JSON 快照的**唯一传输层**：Data / UserDefaults ↔ 各 store 的私有快照结构。
///
/// 只负责四件机械事：JSON 编解码、`version` 信封校验、UserDefaults 读写、清除。
/// **不碰字段语义**：字段映射、默认回退、越界夹取、旧字段兼容、legacy key 迁移全部留在各 store
/// （那些是各自业务口径，不收进通用层，也不在这里做反射/自动映射）。
enum VersionedSnapshotStore {
    // MARK: - Data 层（纯编解码，单测直接可用）

    /// 快照 → JSON Data
    static func encode<Snapshot: VersionedSnapshot>(_ snapshot: Snapshot) -> Data? {
        try? JSONEncoder().encode(snapshot)
    }

    /// JSON Data → 快照：缺失 / 非 JSON / 字段缺失或类型不对 / 版本不认 → nil（调用方回退自己的默认）
    static func decode<Snapshot: VersionedSnapshot>(_ type: Snapshot.Type, from data: Data?) -> Snapshot? {
        guard let data,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == Snapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    // MARK: - UserDefaults 层

    /// 读快照：缺失 / 损坏 / 版本不认 → nil
    static func load<Snapshot: VersionedSnapshot>(_ type: Snapshot.Type,
                                                  from defaults: UserDefaults = .standard,
                                                  key: String) -> Snapshot? {
        decode(type, from: defaults.data(forKey: key))
    }

    /// 写快照；编码失败静默（持久化不该影响业务），返回是否写入成功
    @discardableResult
    static func save<Snapshot: VersionedSnapshot>(_ snapshot: Snapshot,
                                                  to defaults: UserDefaults = .standard,
                                                  key: String) -> Bool {
        guard let data = encode(snapshot) else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    /// 清掉快照（下次读到缺失 → 各 store 回退默认）
    static func clear(in defaults: UserDefaults = .standard, key: String) {
        defaults.removeObject(forKey: key)
    }
}
