import Foundation

/// 取色格式偏好持久化：**版本化 JSON 快照**（带 version 字段），默认 HEX（保持旧 `C` 键复制 hex 的行为）。
/// 缺失 / 损坏 / 未知版本 / 未知格式一律回退默认值（不崩、不污染其它配置）。纯 Foundation，可单测。
enum ColorCopyFormatStore {
    /// 默认 UserDefaults 键（带版本号，后续格式变更可换新键）
    static let defaultPersistenceKey = "tShot.colorCopyFormat.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable {
        var version: Int
        var format: String
    }

    // MARK: - 读 / 写

    /// 读出当前取色格式；缺失 / 损坏 / 未知版本 / 未知格式 → HEX
    static func load(defaults: UserDefaults = .standard,
                     key: String = ColorCopyFormatStore.defaultPersistenceKey) -> ColorValueFormat {
        format(from: defaults.data(forKey: key))
    }

    /// 写入取色格式（版本化 JSON）；失败静默（持久化不该影响取色）
    static func save(_ format: ColorValueFormat,
                     defaults: UserDefaults = .standard,
                     key: String = ColorCopyFormatStore.defaultPersistenceKey) {
        guard let data = snapshotData(format) else { return }
        defaults.set(data, forKey: key)
    }

    /// 清除持久化（回到默认 HEX）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = ColorCopyFormatStore.defaultPersistenceKey) {
        defaults.removeObject(forKey: key)
    }

    // MARK: - 纯编解码（可单测）

    static func snapshotData(_ format: ColorValueFormat) -> Data? {
        try? JSONEncoder().encode(Snapshot(version: currentSnapshotVersion, format: format.rawValue))
    }

    /// 从快照 Data 还原格式：任何一步不认（非 JSON / 版本不对 / 格式未知）都回退 HEX
    static func format(from data: Data?) -> ColorValueFormat {
        guard let data,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == currentSnapshotVersion,
              let format = ColorValueFormat(rawValue: snapshot.format) else {
            return .hex
        }
        return format
    }
}
