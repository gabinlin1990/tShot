import Foundation

private let tb = TestBed("VersionedSnapshotStoreTests.swift")

// 版本化快照传输层单测：JSON 往返（平铺信封不走嵌套）、缺失 / 损坏 / 未知版本 / 字段类型不对一律 nil、
// UserDefaults 读写 / 清除与 key 隔离。

private struct SampleSnapshot: Codable, VersionedSnapshot, Equatable {
    static let currentVersion = 2
    var version: Int
    var name: String
    var count: Int
}

func runVersionedSnapshotStoreTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let sample = SampleSnapshot(version: SampleSnapshot.currentVersion, name: "截图", count: 7)

    // ============================================================
    // MARK: - 1) 纯编解码
    // ============================================================

    guard let data = VersionedSnapshotStore.encode(sample) else {
        tb.expect(false, "编码应成功")
        return tb.failures
    }
    tb.expectEqual(VersionedSnapshotStore.decode(SampleSnapshot.self, from: data), sample, "编码 → 解码往返一致")

    // 磁盘格式与老快照一致：扁平 JSON 带 version，不套嵌套层
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        tb.expectEqual(json["version"] as? Int, 2, "平铺 JSON 带 version")
        tb.expectEqual(json["name"] as? String, "截图", "平铺 JSON 带业务字段")
        tb.expect(json["payload"] == nil, "不引入嵌套信封")
    } else {
        tb.expect(false, "编码结果应是平铺 JSON 对象")
    }

    // ============================================================
    // MARK: - 2) 解析失败一律 nil
    // ============================================================

    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self, from: nil) == nil, "nil Data → nil")
    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self, from: Data("{not json".utf8)) == nil,
              "非 JSON → nil")
    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self, from: Data(#"{"version":2}"#.utf8)) == nil,
              "缺字段 → nil")
    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self,
                                            from: Data(#"{"version":2,"name":"x","count":"7"}"#.utf8)) == nil,
              "字段类型不对 → nil")
    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self,
                                            from: Data(#"{"version":1,"name":"x","count":1}"#.utf8)) == nil,
              "旧版本号 → nil")
    tb.expect(VersionedSnapshotStore.decode(SampleSnapshot.self,
                                            from: Data(#"{"version":3,"name":"x","count":1}"#.utf8)) == nil,
              "未知版本号 → nil")
    tb.expectEqual(VersionedSnapshotStore.decode(
                       SampleSnapshot.self, from: Data(#"{"version":2,"name":"ok","count":3}"#.utf8)),
                   SampleSnapshot(version: 2, name: "ok", count: 3),
                   "当前版本号 → 正常解出")

    // ============================================================
    // MARK: - 3) UserDefaults 读写 / 清除 / key 隔离
    // ============================================================

    let suiteName = "tShot.tests.versionedSnapshotStore"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        tb.expect(false, "应能创建测试 UserDefaults suite")
        return tb.failures
    }
    defaults.removePersistentDomain(forName: suiteName)

    tb.expect(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "a") == nil, "没写过 → nil")

    VersionedSnapshotStore.save(sample, to: defaults, key: "a")
    tb.expectEqual(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "a"), sample,
                   "写入 → 读回")
    tb.expect(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "b") == nil,
              "别的 key 互不影响")

    defaults.set(Data("garbage".utf8), forKey: "a")
    tb.expect(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "a") == nil,
              "盘上损坏 → nil")

    VersionedSnapshotStore.save(sample, to: defaults, key: "a")
    VersionedSnapshotStore.save(sample, to: defaults, key: "b")
    VersionedSnapshotStore.clear(in: defaults, key: "a")
    tb.expect(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "a") == nil,
              "clear 后 → nil")
    tb.expectEqual(VersionedSnapshotStore.load(SampleSnapshot.self, from: defaults, key: "b"), sample,
                   "clear 不误伤别的 key")

    defaults.removePersistentDomain(forName: suiteName)

    if tb.failures == 0 {
        print("✅ 版本化快照传输层 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 版本化快照传输层 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
