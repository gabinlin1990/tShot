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

    /// JSON Data → 快照：缺失 / 非 JSON / 字段缺失或类型不对 / 版本不认 / 尾部带非空白垃圾 → nil
    /// （调用方回退自己的默认）
    static func decode<Snapshot: VersionedSnapshot>(_ type: Snapshot.Type, from data: Data?) -> Snapshot? {
        guard let data,
              // 先自查「JSON 值之后只剩空白」：`JSONDecoder` 对尾随字节的容忍度随系统版本不同
              // （换 seed 的 fuzz 就撞到过被当成有效快照的脏 payload），别把口径交给 Foundation
              trailingIsWhitespaceOnly(data),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == Snapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    // MARK: - 尾部垃圾字节校验（纯逻辑，单测直接可用）

    /// 第一个 JSON 值结束之后必须只剩空白（0x20 / 0x09 / 0x0A / 0x0D）——
    /// 尾随空白是合法 JSON（手工编辑 / `echo` 写盘常带换行），尾随非空白垃圾一律当损坏。
    /// 没有任何值（空 Data / 全空白）→ false。
    static func trailingIsWhitespaceOnly(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard let end = endOfFirstValue(in: bytes) else { return false }
        return bytes[end...].allSatisfy(isJSONWhitespace)
    }

    private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// 扫出第一个 JSON 值在 bytes 里结束的位置（下一个字节的下标）；结构没闭合 → nil。
    /// 只做「到哪结束」这一件事：字符串 / 括号配对，数字与 `true` / `false` / `null` 扫到空白为止。
    /// 合法性由随后的 `JSONDecoder` 判定，这里不为非法 JSON 兜底。
    private static func endOfFirstValue(in bytes: [UInt8]) -> Int? {
        var index = 0
        while index < bytes.count, isJSONWhitespace(bytes[index]) { index += 1 }
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case 0x7B, 0x5B:            // { 或 [
            var depth = 0
            var inString = false
            var escaped = false
            while index < bytes.count {
                let byte = bytes[index]
                if inString {
                    if escaped { escaped = false }
                    else if byte == 0x5C { escaped = true }
                    else if byte == 0x22 { inString = false }
                } else if byte == 0x22 {
                    inString = true
                } else if byte == 0x7B || byte == 0x5B {
                    depth += 1
                } else if byte == 0x7D || byte == 0x5D {
                    depth -= 1
                    if depth == 0 { return index + 1 }
                }
                index += 1
            }
            return nil              // 括号没闭合（截断）
        case 0x22:                  // 顶层字符串
            var cursor = index + 1
            var escaped = false
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { return cursor + 1 }
                cursor += 1
            }
            return nil              // 字符串没闭合
        default:                    // 数字 / true / false / null
            var cursor = index
            while cursor < bytes.count, !isJSONWhitespace(bytes[cursor]) { cursor += 1 }
            return cursor
        }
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
