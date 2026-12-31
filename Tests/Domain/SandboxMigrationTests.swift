import Cocoa

private let tb = TestBed("SandboxMigrationTests.swift")

// 双变体（direct 非沙盒 / store 沙盒）首次启动的"旧 App Sandbox 容器 → 非沙盒"一次性迁移单测：
// 偏好（只补缺 / 保留目标已有 / 只取 tShot.* 键 / 完成标记）、数据（整棵复制 / 不覆盖已有 / 临时名 + move /
// 失败清理 / 完成标记文件 / 幂等 / 不删旧容器 / 符号链接不复制）、沙盒运行不迁移、无旧容器不迁移、
// 读取失败（权限拒绝 / TCC 场景）安静放弃且下次重试。

private let smFileManager = FileManager.default

private func smTempRoot(_ label: String) -> URL {
    let url = smFileManager.temporaryDirectory
        .appendingPathComponent("tShot-sandbox-migration-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? smFileManager.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func smWrite(_ url: URL, _ data: Data) {
    try? smFileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url)
}

private func smWrite(_ url: URL, _ text: String) {
    smWrite(url, Data(text.utf8))
}

private func smWriteLegacyPlist(_ url: URL, _ values: [String: Any]) {
    try? smFileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0) {
        try? data.write(to: url)
    }
}

private func smReadText(_ url: URL) -> String? {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
}

private func smExists(_ url: URL) -> Bool {
    smFileManager.fileExists(atPath: url.path)
}

/// 目录下所有条目的相对路径（含隐藏文件；排序）。用来断言「没有 `.migrating-` 临时文件残留」等
private func smRelativeEntries(_ directory: URL) -> [String] {
    guard let enumerator = smFileManager.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
    var paths: [String] = []
    while let url = enumerator.nextObject() as? URL {
        paths.append(String(url.path.dropFirst(directory.path.hasSuffix("/") ? directory.path.count : directory.path.count + 1)))
    }
    return paths.sorted()
}

private func smFreshDefaults(_ label: String) -> (defaults: UserDefaults, suiteName: String) {
    let name = "tShot.tests.sandboxMigration.\(label).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return (defaults, name)
}

private func smSetPermissions(_ url: URL, _ permissions: Int) {
    try? smFileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
}

private func smMakeSource(_ root: URL) -> (containerData: URL, containerSupport: URL, plistURL: URL, targetSupport: URL) {
    let containerData = root.appendingPathComponent("ContainerData", isDirectory: true)
    let plistURL = containerData.appendingPathComponent(
        SandboxMigration.containerPreferencesRelativePath, isDirectory: false)
    let containerSupport = containerData.appendingPathComponent(
        SandboxMigration.containerApplicationSupportRelativePath, isDirectory: true)
    let targetSupport = root.appendingPathComponent("TargetSupport/tShot", isDirectory: true)
    return (containerData, containerSupport, plistURL, targetSupport)
}

private func smShelfEntry(_ id: String, revision: Int = 1) -> ShelfEntry {
    ShelfEntry(id: id, fileName: "\(id).png", createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(revision)),
               pixelWidth: 100, pixelHeight: 80, pointWidth: 50, pointHeight: 40, revision: revision)
}

/// 指定 createdAt 的暂存条目（合并排序 / 淘汰用例：时间显式、互不相同或故意相同）
private func smShelfEntry(_ id: String, createdAt seconds: TimeInterval, revision: Int = 1) -> ShelfEntry {
    ShelfEntry(id: id, fileName: "\(id).png", createdAt: Date(timeIntervalSince1970: seconds),
               pixelWidth: 100, pixelHeight: 80, pointWidth: 50, pointHeight: 40, revision: revision)
}

private func smEncodeShelfIndex(_ entries: [ShelfEntry]) -> Data {
    try! JSONEncoder().encode(entries)
}

private func smDecodeShelfIndex(_ data: Data) -> [ShelfEntry] {
    (try? JSONDecoder().decode([ShelfEntry].self, from: data)) ?? []
}

private func smWatermarkEntry(_ name: String, id: UUID = UUID(), kind: WatermarkKind = .text,
                              assetID: String = "") -> WatermarkLibraryEntry {
    WatermarkLibraryEntry(id: id, name: name, watermark: Watermark(kind: kind, text: name, assetID: assetID))
}

private struct SMWatermarkEnvelope: Encodable {
    var version: Int
    var entries: [WatermarkLibraryEntry]
}

private func smEncodeWatermarkLibrary(_ entries: [WatermarkLibraryEntry], version: Int = 1) -> Data {
    try! JSONEncoder().encode(SMWatermarkEnvelope(version: version, entries: entries))
}

private func smDecodeWatermarkLibrary(_ data: Data) -> [WatermarkLibraryEntry] {
    guard let envelope = try? JSONDecoder().decode(SMWatermarkEnvelopeDecode.self, from: data) else { return [] }
    return envelope.entries
}

private struct SMWatermarkEnvelopeDecode: Decodable {
    var version: Int?
    var entries: [WatermarkLibraryEntry]
}

func runSandboxMigrationTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let markerName = SandboxMigration.dataMarkerFileName

    // ============================================================
    // MARK: - 1) 常量 / 路径（以代码为准：ShelfStore / WatermarkLibrary / FontCatalogCache 都在 Application Support/tShot 下）
    // ============================================================

    tb.expectEqual(SandboxMigration.bundleIdentifier, "io.github.gabinlin1990.tshot", "双变体共用 bundle id")
    tb.expectEqual(SandboxMigration.containerDataRelativePath,
                   "Library/Containers/io.github.gabinlin1990.tshot/Data", "旧容器 Data 相对路径")
    tb.expectEqual(SandboxMigration.containerPreferencesRelativePath,
                   "Library/Preferences/io.github.gabinlin1990.tshot.plist", "旧偏好 plist 相对路径")
    tb.expectEqual(SandboxMigration.containerApplicationSupportRelativePath,
                   "Library/Application Support/tShot", "旧数据目录相对路径")
    tb.expectEqual(SandboxMigration.preferencesMarkerKey, "tShot.sandboxMigration.v1", "偏好迁移完成标记键")
    tb.expect(SandboxMigration.preferencesMarkerKey.hasPrefix(SandboxMigration.preferenceKeyPrefix),
              "完成标记键本身也在 tShot.* 前缀里（合并时要跳过它）")
    tb.expectEqual(SandboxMigration.dataMarkerFileName, ".sandbox-migration-v1", "数据迁移完成标记文件名")
    tb.expectEqual(markerName, ".sandbox-migration-v1", "标记文件名与常量一致")

    // ShelfStore / WatermarkLibrary / FontCatalogCache 的默认目录都以 Application Support/tShot 为根
    tb.expect(ShelfStore.defaultDirectory.path.hasSuffix("/Application Support/tShot/shelf"),
              "ShelfStore 默认目录在 Application Support/tShot/shelf")
    tb.expect(WatermarkAssetStore.defaultDirectory.path.hasSuffix("/Application Support/tShot/watermarks"),
              "水印资产库默认目录在 Application Support/tShot/watermarks")
    tb.expect(FontCatalogCache.defaultFileURL.path.hasSuffix("/Application Support/tShot/font-cache.json"),
              "字体缓存默认文件在 Application Support/tShot/font-cache.json")

    // ============================================================
    // MARK: - 2) 沙盒运行（store 变体）永远不迁移
    // ============================================================

    do {
        let root = smTempRoot("sandboxed")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "{}")
        let (defaults, suiteName) = smFreshDefaults("sandboxed")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let report = SandboxMigration.migrateIfNeeded(.init(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: true
        ))
        tb.expectEqual(report.status, .skippedSandboxed, "沙盒运行 → 跳过")
        tb.expectEqual(report.preferences, .notAttempted, "沙盒运行不碰偏好")
        tb.expectEqual(report.data, .notAttempted, "沙盒运行不碰数据")
        tb.expect(defaults.object(forKey: "tShot.hotkey.scheme") == nil, "沙盒运行不合并旧偏好")
        tb.expect(!defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "沙盒运行不写偏好完成标记")
        tb.expect(!smExists(fixture.targetSupport), "沙盒运行不建目标数据目录")
        tb.expect(smReadText(fixture.containerSupport.appendingPathComponent("shelf/index.json")) == "{}",
                  "沙盒运行不动旧容器")
    }

    // ============================================================
    // MARK: - 3) 没有旧容器（direct 全新安装）不迁移、不建任何东西
    // ============================================================

    do {
        let root = smTempRoot("nocontainer")
        defer { try? smFileManager.removeItem(at: root) }
        let containerData = root.appendingPathComponent("NoSuchContainer/Data", isDirectory: true)
        let targetSupport = root.appendingPathComponent("TargetSupport/tShot", isDirectory: true)
        let (defaults, suiteName) = smFreshDefaults("nocontainer")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let report = SandboxMigration.migrateIfNeeded(.init(
            containerDataDirectory: containerData,
            targetSupportDirectory: targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        ))
        tb.expectEqual(report.status, .skippedNoContainer, "没有旧容器 → 跳过")
        tb.expectEqual(report.preferences, .notAttempted, "没有旧容器不碰偏好")
        tb.expectEqual(report.data, .notAttempted, "没有旧容器不碰数据")
        tb.expect(!smExists(targetSupport), "没有旧容器不建目标目录")
        tb.expect(!defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "没有旧容器不写完成标记")
    }

    // ============================================================
    // MARK: - 4) 完整迁移：偏好只取 tShot.* 补缺 + 数据整棵复制（含子目录）+ 两个完成标记 + 不删旧容器
    // ============================================================

    do {
        let root = smTempRoot("full")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, [
            "tShot.hotkey.scheme": "classic",
            "tShot.example.number": 7,
            "tShot.example.flag": true,
            "tShot.example.blob": Data([1, 2, 3, 4]),
            "tShot.example.list": ["a", "b"],
            "tShot.example.dict": ["inner": "v"],
            "tShot.sandboxMigration.v1": false,     // 旧 plist 里就算有标记键也要跳过（不把完成标记当配置搬）
            "SomeOtherAppKey": "x",                  // 非 tShot.* 不迁
            "TypeScript.WindowFrame": "0 0 100 100", // 非 tShot.* 不迁
        ])
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "{\"entries\":[]}")
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/shot-1.png"), Data([0x89, 0x50, 0x4E, 0x47]))
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/orphans/orphan-1.png"), "orphan")
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/library.json"), "{\"entries\":[]}")
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/abc123.png"), "watermark-asset")
        smWrite(fixture.containerSupport.appendingPathComponent("font-cache.json"), "{\"fonts\":[]}")

        let (defaults, suiteName) = smFreshDefaults("full")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = SandboxMigration.Configuration(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        )
        let report = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(report.status, .migrated, "完整迁移 → migrated")
        tb.expectEqual(report.preferences, .merged(copied: 6, keptExisting: 0), "偏好补上 6 个键（标记键与非 tShot.* 跳过）")
        tb.expectEqual(report.data, .copied(files: 6, keptExisting: 0), "数据复制 6 个文件（shelf 3 + watermarks 2 + font-cache）")

        // 偏好：值原样（含类型）
        tb.expectEqual(defaults.string(forKey: "tShot.hotkey.scheme"), "classic", "字符串偏好迁过来")
        tb.expectEqual(defaults.integer(forKey: "tShot.example.number"), 7, "整数偏好迁过来")
        tb.expectEqual(defaults.bool(forKey: "tShot.example.flag"), true, "布尔偏好迁过来")
        tb.expectEqual(defaults.data(forKey: "tShot.example.blob"), Data([1, 2, 3, 4]), "Data 偏好迁过来")
        tb.expectEqual(defaults.stringArray(forKey: "tShot.example.list"), ["a", "b"], "数组偏好迁过来")
        tb.expectEqual((defaults.dictionary(forKey: "tShot.example.dict") as? [String: String])?["inner"], "v", "字典偏好迁过来")
        tb.expect(defaults.object(forKey: "SomeOtherAppKey") == nil, "非 tShot.* 偏好不迁")
        tb.expect(defaults.object(forKey: "TypeScript.WindowFrame") == nil, "非 tShot.* 窗口 Frame 不迁")
        tb.expect(defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "偏好完成标记写成 true")

        // 数据：内容与目录结构一致
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/index.json")), "{\"entries\":[]}", "shelf 索引复制")
        tb.expectEqual(try? Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/shot-1.png")),
                       Data([0x89, 0x50, 0x4E, 0x47]), "shelf PNG 复制（二进制按字节）")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/orphans/orphan-1.png")), "orphan", "子目录 orphans 一起复制")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("watermarks/library.json")), "{\"entries\":[]}", "水印库复制")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("watermarks/abc123.png")), "watermark-asset", "水印资产复制")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("font-cache.json")), "{\"fonts\":[]}", "字体缓存复制")
        tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "数据完成标记文件存在")
        tb.expectEqual(smRelativeEntries(fixture.targetSupport).filter { $0.contains(".migrating-") }.count, 0,
                       "目标目录没有 .migrating- 临时文件残留")

        // 旧容器原封不动（只复制不删，可回退）
        tb.expect(smExists(fixture.plistURL), "旧偏好 plist 仍在")
        tb.expectEqual(smReadText(fixture.containerSupport.appendingPathComponent("shelf/index.json")), "{\"entries\":[]}", "旧 shelf 索引仍在")
        tb.expectEqual(smReadText(fixture.containerSupport.appendingPathComponent("watermarks/abc123.png")), "watermark-asset", "旧水印资产仍在")

        // ============================================================
        // MARK: - 5) 幂等：再跑一次什么都不做；之后旧容器再出现新数据 / 新键也不再迁
        // ============================================================

        smWriteLegacyPlist(fixture.plistURL, ["tShot.afterMarker.newKey": "should-not-copy",
                                               "tShot.hotkey.scheme": "changed-in-legacy"])
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/late.png"), "late")

        let second = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(second.status, .alreadyMigrated, "第二次运行 → alreadyMigrated")
        tb.expectEqual(second.preferences, .alreadyDone, "偏好阶段已迁过")
        tb.expectEqual(second.data, .alreadyDone, "数据阶段已迁过")
        tb.expect(defaults.object(forKey: "tShot.afterMarker.newKey") == nil, "已迁移后旧 plist 的新键不再合并")
        tb.expectEqual(defaults.string(forKey: "tShot.hotkey.scheme"), "classic", "已迁移后旧 plist 改动不覆盖目标")
        tb.expect(!smExists(fixture.targetSupport.appendingPathComponent("shelf/late.png")), "已迁移后旧容器新文件不再复制")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/index.json")), "{\"entries\":[]}", "目标数据原样")
    }

    // ============================================================
    // MARK: - 6) 目标已有数据 / 已有偏好：保留目标（不覆盖），旧值只补缺
    // ============================================================

    do {
        let root = smTempRoot("keep")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, [
            "tShot.hotkey.scheme": "legacy-old",
            "tShot.onlyInLegacy": "legacy-value",
        ])
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "legacy-index")
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/new-1.png"), "new-from-legacy")
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/abc.png"), "legacy-watermark")

        // 目标先有：同一键的新值 / 目标独有的键 / 同名文件新内容 / 目标独有文件
        smWrite(fixture.targetSupport.appendingPathComponent("shelf/index.json"), "target-newer-index")
        smWrite(fixture.targetSupport.appendingPathComponent("shelf/target-only.png"), "target-only")
        smWrite(fixture.targetSupport.appendingPathComponent("watermarks/abc.png"), "target-newer-watermark")

        let (defaults, suiteName) = smFreshDefaults("keep")
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("target-newer", forKey: "tShot.hotkey.scheme")
        defaults.set("kept", forKey: "tShot.onlyInTarget")

        let report = SandboxMigration.migrateIfNeeded(.init(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        ))
        tb.expectEqual(report.status, .migrated, "保留已有场景 → migrated")
        tb.expectEqual(report.preferences, .merged(copied: 1, keptExisting: 1),
                       "偏好：补 1 个缺键（onlyInLegacy），已有键（hotkey.scheme）保留")
        tb.expectEqual(report.data, .copied(files: 1, keptExisting: 2),
                       "数据：复制 1 个新文件（shelf/new-1.png），2 个同名已有文件跳过")
        tb.expectEqual(defaults.string(forKey: "tShot.hotkey.scheme"), "target-newer", "目标已有偏好值不被旧值覆盖")
        tb.expectEqual(defaults.string(forKey: "tShot.onlyInLegacy"), "legacy-value", "目标缺的键补上旧值")
        tb.expectEqual(defaults.string(forKey: "tShot.onlyInTarget"), "kept", "目标独有的键不动")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/index.json")), "target-newer-index", "目标已有文件不覆盖")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("watermarks/abc.png")), "target-newer-watermark", "目标已有水印资产不覆盖")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/target-only.png")), "target-only", "目标独有文件保留")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/new-1.png")), "new-from-legacy", "目标缺的文件补上")
        tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "标记文件照写")
    }

    // ============================================================
    // MARK: - 7) 读取失败（权限拒绝，模拟 TCC）：安静放弃、不写标记、不建目标；修好后下次启动重试成功
    // ============================================================

    if getuid() != 0 {
        // 7a) 偏好 plist 读失败（chmod 000）→ 偏好 deferred，数据阶段照常成功
        do {
            let root = smTempRoot("prefdeny")
            defer { try? smFileManager.removeItem(at: root) }
            let fixture = smMakeSource(root)
            smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "{}")
            smSetPermissions(fixture.plistURL, 0o000)
            let (defaults, suiteName) = smFreshDefaults("prefdeny")
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let config = SandboxMigration.Configuration(
                containerDataDirectory: fixture.containerData,
                targetSupportDirectory: fixture.targetSupport,
                defaults: defaults,
                fileManager: smFileManager,
                isSandboxed: false
            )
            let first = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(first.status, .deferred, "偏好读失败 → 整体 deferred")
            if case .deferred = first.preferences {
                tb.expect(true, "偏好阶段 deferred")
            } else {
                tb.expect(false, "偏好阶段应 deferred，实际 \(first.preferences)")
            }
            tb.expectEqual(first.data, .copied(files: 1, keptExisting: 0), "偏好读失败不影响数据阶段")
            tb.expect(!defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "读失败不写偏好完成标记")
            tb.expect(defaults.object(forKey: "tShot.hotkey.scheme") == nil, "读失败不迁任何偏好")
            tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "数据阶段完成标记照写")

            // 修好权限 → 下次启动只补偏好，数据不重复处理
            smSetPermissions(fixture.plistURL, 0o644)
            let second = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(second.status, .migrated, "权限恢复后重试 → migrated")
            tb.expectEqual(second.preferences, .merged(copied: 1, keptExisting: 0), "重试补上偏好")
            tb.expectEqual(second.data, .alreadyDone, "数据阶段已完成，不重复")
            tb.expectEqual(defaults.string(forKey: "tShot.hotkey.scheme"), "classic", "重试后偏好到位")
            tb.expect(defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "重试成功后写偏好完成标记")
        }

        // 7b) 旧数据目录读失败（chmod 000，模拟容器数据被 TCC 拒绝）→ 数据 deferred、不建目标目录、不写标记
        do {
            let root = smTempRoot("datadeny")
            defer {
                smSetPermissions(root, 0o755)   // 保险：清理前恢复
                try? smFileManager.removeItem(at: root)
            }
            let fixture = smMakeSource(root)
            smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "{}")
            smSetPermissions(fixture.containerSupport, 0o000)
            let (defaults, suiteName) = smFreshDefaults("datadeny")
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let config = SandboxMigration.Configuration(
                containerDataDirectory: fixture.containerData,
                targetSupportDirectory: fixture.targetSupport,
                defaults: defaults,
                fileManager: smFileManager,
                isSandboxed: false
            )
            let first = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(first.status, .deferred, "数据目录读失败 → 整体 deferred")
            tb.expectEqual(first.preferences, .merged(copied: 1, keptExisting: 0), "偏好阶段照常完成")
            if case .deferred(_, let copied, let kept, let failed) = first.data {
                tb.expectEqual(copied, 0, "读失败没复制任何文件")
                tb.expectEqual(kept, 0, "读失败没有跳过计数")
                tb.expectEqual(failed, 0, "读目录失败不算单文件失败")
            } else {
                tb.expect(false, "数据阶段应 deferred，实际 \(first.data)")
            }
            tb.expect(!smExists(fixture.targetSupport), "数据目录读不了时不建目标目录")
            tb.expect(defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "偏好阶段标记已写")

            smSetPermissions(fixture.containerSupport, 0o755)
            let second = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(second.status, .migrated, "权限恢复后重试 → migrated")
            tb.expectEqual(second.preferences, .alreadyDone, "偏好不重复")
            tb.expectEqual(second.data, .copied(files: 1, keptExisting: 0), "重试复制数据")
            tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/index.json")), "{}", "数据到位")
            tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "成功后写数据完成标记")
        }
    } else {
        tb.expect(true, "root 下 chmod 000 拦不住读取，跳过权限拒绝用例")
    }

    // ============================================================
    // MARK: - 8) 单个文件复制失败：清临时文件、不写标记、下次重试成功（已复制的跳过、不覆盖）
    // ============================================================

    do {
        let root = smTempRoot("filefail")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
        smWrite(fixture.containerSupport.appendingPathComponent("a.png"), "aaa")
        smWrite(fixture.containerSupport.appendingPathComponent("sub/b.png"), "bbb")
        // 目标里先放一个叫 sub 的普通文件：建目录 sub 会失败 → sub/b.png 复制失败
        smWrite(fixture.targetSupport.appendingPathComponent("sub"), "i am a file")
        let (defaults, suiteName) = smFreshDefaults("filefail")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = SandboxMigration.Configuration(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        )
        let first = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(first.status, .deferred, "单文件失败 → 整体 deferred")
        if case .deferred(let reason, let copied, let kept, let failed) = first.data {
            tb.expectEqual(copied, 1, "先复制成功的文件计数 1")
            tb.expectEqual(kept, 0, "没有跳过计数")
            tb.expectEqual(failed, 1, "失败文件计数 1")
            tb.expect(reason.contains("sub/b.png"), "失败原因带相对路径（实际 \(reason)）")
        } else {
            tb.expect(false, "数据阶段应 deferred，实际 \(first.data)")
        }
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("a.png")), "aaa", "成功的文件已到位")
        tb.expect(!smExists(fixture.targetSupport.appendingPathComponent(markerName)), "有失败不写数据完成标记")
        tb.expectEqual(smRelativeEntries(fixture.targetSupport).filter { $0.contains(".migrating-") }.count, 0,
                       "失败后没有 .migrating- 临时文件残留")

        // 清掉障碍 → 下次重试：sub 目录建好、b.png 复制、a.png 已有跳过、写标记
        try? smFileManager.removeItem(at: fixture.targetSupport.appendingPathComponent("sub"))
        let second = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(second.status, .migrated, "重试成功 → migrated")
        tb.expectEqual(second.preferences, .alreadyDone, "偏好不重复")
        tb.expectEqual(second.data, .copied(files: 1, keptExisting: 1), "重试：复制 b.png，a.png 已有跳过")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("sub/b.png")), "bbb", "b.png 到位")
        tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "成功后写标记")
    }

    // ============================================================
    // MARK: - 9) 旧容器存在但没有偏好 plist / 没有 Application Support/tShot：不迁、不写标记、不建目标
    // ============================================================

    do {
        let root = smTempRoot("empty")
        defer { try? smFileManager.removeItem(at: root) }
        let containerData = root.appendingPathComponent("ContainerData", isDirectory: true)
        try? smFileManager.createDirectory(at: containerData, withIntermediateDirectories: true)
        let targetSupport = root.appendingPathComponent("TargetSupport/tShot", isDirectory: true)
        let (defaults, suiteName) = smFreshDefaults("empty")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = SandboxMigration.Configuration(
            containerDataDirectory: containerData,
            targetSupportDirectory: targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        )
        let report = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(report.status, .migrated, "容器空 → 本次跑完无失败")
        tb.expectEqual(report.preferences, .noSource, "旧偏好 plist 不存在 → noSource")
        tb.expectEqual(report.data, .noSource, "旧数据目录不存在 → noSource")
        tb.expect(!defaults.bool(forKey: SandboxMigration.preferencesMarkerKey), "没东西可迁不写偏好标记")
        tb.expect(!smExists(targetSupport), "没数据可迁不建目标目录")
        let again = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(again.status, .migrated, "下次启动再探（不被误判为已迁移）")
        tb.expectEqual(again.preferences, .noSource, "再探仍是 noSource")
    }

    // ============================================================
    // MARK: - 10) 符号链接不复制（不跟链、不把链接带过去）
    // ============================================================

    do {
        let root = smTempRoot("symlink")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
        smWrite(fixture.containerSupport.appendingPathComponent("real.png"), "real")
        try? smFileManager.createSymbolicLink(
            atPath: fixture.containerSupport.appendingPathComponent("link.png").path,
            withDestinationPath: fixture.containerSupport.appendingPathComponent("real.png").path)
        let (defaults, suiteName) = smFreshDefaults("symlink")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let report = SandboxMigration.migrateIfNeeded(.init(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        ))
        tb.expectEqual(report.data, .copied(files: 1, keptExisting: 0), "只复制普通文件 real.png，符号链接跳过")
        tb.expect(smExists(fixture.targetSupport.appendingPathComponent("real.png")), "普通文件到位")
        let linkPath = fixture.targetSupport.appendingPathComponent("link.png").path
        let isLink = (try? smFileManager.attributesOfItem(atPath: linkPath)[.type] as? FileAttributeType) == .typeSymbolicLink
        tb.expect(!smExists(URL(fileURLWithPath: linkPath)) && !isLink, "符号链接没有被复制")
    }

    // ============================================================
    // MARK: - 11) 索引合并纯逻辑：shelf/index.json（按 createdAt 降序 / 最新在前；同时间戳稳定「目标在前」）
    // ============================================================

    do {
        let indexURL = SandboxMigration.shelfIndexRelativePath
        let wmURL = SandboxMigration.watermarkLibraryRelativePath
        tb.expectEqual(indexURL, "shelf/index.json", "shelf 索引相对路径与 ShelfStore 一致")
        tb.expectEqual(wmURL, "watermarks/library.json", "水印库索引相对路径与 WatermarkLibrary 一致")

        let old = smShelfEntry("OLD-1")
        let new1 = smShelfEntry("NEW-1", revision: 1)
        let new2 = smShelfEntry("NEW-2", revision: 2)
        let new3 = smShelfEntry("NEW-3", revision: 3)
        let allFiles: Set<String> = ["old-1.png", "new-1.png", "new-2.png", "new-3.png"]

        // 目标 1 条旧 + 容器 3 条新（revision 越大 createdAt 越新：+1 / +1 / +2 / +3）
        // → 按 createdAt 降序（最新在前）；OLD-1 与 NEW-1 同 createdAt → 稳定保持「目标在前」
        let plan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: smEncodeShelfIndex([new1, new2, new3]),
            targetFileNames: allFiles)
        if case .append(let data, let added, let skipped) = plan {
            tb.expectEqual(added, 3, "追加 3 条")
            tb.expectEqual(skipped, 0, "没跳过")
            let merged = smDecodeShelfIndex(data)
            tb.expectEqual(merged.map { $0.id }, ["NEW-3", "NEW-2", "OLD-1", "NEW-1"],
                           "按 createdAt 降序；同时间戳稳定目标在前")
            tb.expectEqual(merged.map { $0.fileName },
                           ["NEW-3.png", "NEW-2.png", "OLD-1.png", "NEW-1.png"], "fileName 原样跟随条目")
            tb.expectEqual(merged.map { $0.revision }, [3, 2, 1, 1], "revision 等字段原样保留")
        } else {
            tb.expect(false, "应 append，实际 \(plan)")
        }

        // 重复 id：目标已有的 id 不重复追加；同 createdAt 时目标仍在前
        let dupPlan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: smEncodeShelfIndex([old, new1]),
            targetFileNames: allFiles)
        if case .append(let data, let added, let skipped) = dupPlan {
            tb.expectEqual(added, 1, "重复 id 只不追加那一条")
            tb.expectEqual(skipped, 1, "重复 id 记跳过 1")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["OLD-1", "NEW-1"], "重复 id 以目标为准，不重复")
        } else {
            tb.expect(false, "重复 id 应 append，实际 \(dupPlan)")
        }

        // 容器里的条目与目标已有条目撞 fileName（id 不同，大小写不敏感）→ 以目标为准，不追加
        let caseDup = ShelfEntry(id: "OTHER-ID", fileName: "OLD-1.PNG", createdAt: Date(timeIntervalSince1970: 1),
                                 pixelWidth: 1, pixelHeight: 1, pointWidth: 1, pointHeight: 1)
        let fileDupPlan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: smEncodeShelfIndex([caseDup, new1]),
            targetFileNames: allFiles)
        if case .append(let data, let added, let skipped) = fileDupPlan {
            tb.expectEqual(added, 1, "撞 fileName（大小写不敏感）不追加")
            tb.expectEqual(skipped, 1, "撞 fileName 记跳过 1")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["OLD-1", "NEW-1"], "只追加没冲突的那条")
        } else {
            tb.expect(false, "撞 fileName 应 append，实际 \(fileDupPlan)")
        }

        // 引用文件不在目标目录 → 不追加（不造幽灵条目）
        let ghostPlan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: smEncodeShelfIndex([new1, new2, new3]),
            targetFileNames: ["old-1.png", "new-1.png", "new-3.png"])
        if case .append(let data, let added, let skipped) = ghostPlan {
            tb.expectEqual(added, 2, "只追加文件在目标目录的条目")
            tb.expectEqual(skipped, 1, "缺文件的条目记跳过 1")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["NEW-3", "OLD-1", "NEW-1"],
                           "缺文件的条目不进索引；结果仍按 createdAt 降序（同时间戳目标在前）")
        } else {
            tb.expect(false, "缺文件应 append，实际 \(ghostPlan)")
        }

        // 容器条目全是重复 → unchanged（目标不改写）
        let unchangedPlan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old, new1]),
            container: smEncodeShelfIndex([new1, old]),
            targetFileNames: allFiles)
        tb.expectEqual(unchangedPlan, .unchanged(skipped: 2), "容器条目都在目标里 → unchanged")

        // 目标里重复 id / 重复 fileName：只留先出现的（与 ShelfStore.loadIndex 同口径）
        let dupTarget = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old, old]),
            container: smEncodeShelfIndex([new1]),
            targetFileNames: allFiles)
        if case .append(let data, _, _) = dupTarget {
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["OLD-1", "NEW-1"], "目标重复 id 先去重再追加")
        } else {
            tb.expect(false, "目标重复 id 应 append，实际 \(dupTarget)")
        }

        // 容器索引里夹一条坏条目 → 只丢那一条，其它照追加
        let raw = smEncodeShelfIndex([new1])
        let broken = Data("[{\"id\":\"BAD\",\"fileName\":\"../evil.png\",\"createdAt\":0,\"pixelWidth\":1,\"pixelHeight\":1,\"pointWidth\":1,\"pointHeight\":1}]".utf8)
        let brokenBody = String(decoding: broken, as: UTF8.self).dropFirst().dropLast()
        let lossyContainer = Data((String(decoding: raw, as: UTF8.self).dropLast() + "," + brokenBody + "]").utf8)
        let lossyPlan = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]), container: lossyContainer, targetFileNames: allFiles)
        if case .append(let data, let added, let skipped) = lossyPlan {
            tb.expectEqual(added, 1, "坏条目被丢，好的照样追加")
            tb.expectEqual(skipped, 1, "坏条目记跳过 1")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["OLD-1", "NEW-1"], "坏条目（非法 fileName）不进索引")
        } else {
            tb.expect(false, "含坏条目的容器索引应 append，实际 \(lossyPlan)")
        }

        // 解析失败：保守不合并
        tb.expectEqual(SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: Data("not json at all".utf8), targetFileNames: allFiles),
                       .sourceUnreadable, "容器索引不是 JSON → sourceUnreadable")
        tb.expectEqual(SandboxMigration.planShelfIndexMerge(
            target: Data("legacy-index".utf8),
            container: smEncodeShelfIndex([new1]), targetFileNames: allFiles),
                       .targetUnreadable, "目标索引不是 JSON → targetUnreadable")
        tb.expectEqual(SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([old]),
            container: Data("{\"entries\":[]}".utf8), targetFileNames: allFiles),
                       .sourceUnreadable, "容器索引是对象不是数组 → sourceUnreadable")
    }

    // ============================================================
    // MARK: - 12) 索引合并纯逻辑：watermarks/library.json（{version:1, entries}）
    // ============================================================

    do {
        let w1 = smWatermarkEntry("旧水印")
        let w2 = smWatermarkEntry("容器一")
        let w3 = smWatermarkEntry("容器二")
        let imageOK = smWatermarkEntry("图片水印在", kind: .image, assetID: "aaaa")
        let imageMissing = smWatermarkEntry("图片水印缺", kind: .image, assetID: "bbbb")

        let plan = SandboxMigration.planWatermarkLibraryMerge(
            target: smEncodeWatermarkLibrary([w1]),
            container: smEncodeWatermarkLibrary([w1, w2, w3]),
            targetAssetIDs: [])
        if case .append(let data, let added, let skipped) = plan {
            tb.expectEqual(added, 2, "重复 UUID 不追加，只追加 2 条")
            tb.expectEqual(skipped, 1, "重复 UUID 记跳过 1")
            let merged = smDecodeWatermarkLibrary(data)
            tb.expectEqual(merged.map { $0.id }, [w1.id, w2.id, w3.id], "目标在前，容器缺的按顺序追加")
            tb.expectEqual(merged.map { $0.name }, ["旧水印", "容器一", "容器二"], "名称原样")
            tb.expectEqual(merged[0].watermark, w1.watermark, "水印配置原样（按值）")
        } else {
            tb.expect(false, "水印库应 append，实际 \(plan)")
        }

        // 图片水印引用的资产不在目标资产目录 → 不追加；有资产的才追加
        let assetPlan = SandboxMigration.planWatermarkLibraryMerge(
            target: smEncodeWatermarkLibrary([w1]),
            container: smEncodeWatermarkLibrary([imageOK, imageMissing]),
            targetAssetIDs: ["aaaa"])
        if case .append(let data, let added, let skipped) = assetPlan {
            tb.expectEqual(added, 1, "资产在目标的水印追加")
            tb.expectEqual(skipped, 1, "资产缺失的图片水印跳过")
            tb.expectEqual(smDecodeWatermarkLibrary(data).map { $0.id }, [w1.id, imageOK.id], "缺资产的图片水印不进库")
        } else {
            tb.expect(false, "图片水印应 append，实际 \(assetPlan)")
        }

        // 版本不认 / 坏信封 / 非 JSON → unreadable
        tb.expectEqual(SandboxMigration.planWatermarkLibraryMerge(
            target: smEncodeWatermarkLibrary([w1]),
            container: smEncodeWatermarkLibrary([w2], version: 2), targetAssetIDs: []),
                       .sourceUnreadable, "容器库版本不认 → sourceUnreadable")
        tb.expectEqual(SandboxMigration.planWatermarkLibraryMerge(
            target: Data("[]".utf8), container: smEncodeWatermarkLibrary([w2]), targetAssetIDs: []),
                       .targetUnreadable, "目标库不是信封 → targetUnreadable")
        tb.expectEqual(SandboxMigration.planWatermarkLibraryMerge(
            target: smEncodeWatermarkLibrary([w1, w2]),
            container: smEncodeWatermarkLibrary([w2, w1]), targetAssetIDs: []),
                       .unchanged(skipped: 2), "容器条目全在目标里 → unchanged")
    }

    // ============================================================
    // MARK: - 13) 迁移集成：目标已有旧 shelf/index.json（1 条）+ 容器 3 条 → 合并成 4 条；
    //               watermarks/library.json 同样合并；重复迁移幂等；解析 / 写入失败不破坏原 index
    // ============================================================

    do {
        // 13a) 真机报告的根因场景（#142）：目标已有旧非沙盒 index.json（1 条，12-21 的旧图），
        // 容器里有 3 条新暂存（12-31，索引本身最新在前 [c1, c2, c3]）
        let root = smTempRoot("merge")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
        let oldEntry = smShelfEntry("F69B", createdAt: 1_765_500_000)   // 2025-12-21 旧非沙盒条目
        let c1 = smShelfEntry("2A64", createdAt: 1_798_680_420)         // 容器最新
        let c2 = smShelfEntry("3765", createdAt: 1_798_680_120)
        let c3 = smShelfEntry("E8B8", createdAt: 1_798_679_700)         // 容器最旧
        let oldWM = smWatermarkEntry("旧水印")
        let wm1 = smWatermarkEntry("容器水印一")
        let wm2 = smWatermarkEntry("容器水印二")
        let wm3 = smWatermarkEntry("容器水印三")

        // 容器：3 条暂存（成品 png + doc.json + source.png）+ 水印库 3 条 + 3 个水印资产
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), smEncodeShelfIndex([c1, c2, c3]))
        for id in ["2A64", "3765", "E8B8"] {
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/\(id).png"), "png-\(id)")
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/\(id).doc.json"), "doc-\(id)")
        }
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/library.json"),
                smEncodeWatermarkLibrary([wm1, wm2, wm3]))
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/asset1.png"), "asset1")
        smWrite(fixture.containerSupport.appendingPathComponent("watermarks/asset2.png"), "asset2")

        // 目标：旧的 1 条暂存（index + png）+ 旧水印库 1 条
        smWrite(fixture.targetSupport.appendingPathComponent("shelf/index.json"), smEncodeShelfIndex([oldEntry]))
        smWrite(fixture.targetSupport.appendingPathComponent("shelf/F69B.png"), "old-target-png")
        smWrite(fixture.targetSupport.appendingPathComponent("watermarks/library.json"), smEncodeWatermarkLibrary([oldWM]))

        let (defaults, suiteName) = smFreshDefaults("merge")
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let config = SandboxMigration.Configuration(
            containerDataDirectory: fixture.containerData,
            targetSupportDirectory: fixture.targetSupport,
            defaults: defaults,
            fileManager: smFileManager,
            isSandboxed: false
        )
        let first = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(first.status, .migrated, "合并场景 → migrated")
        tb.expectEqual(first.indexMerge.shelfAdded, 3, "shelf 追加 3 条")
        tb.expectEqual(first.indexMerge.shelfSkipped, 0, "shelf 没跳过")
        tb.expect(first.indexMerge.shelfNote == nil, "shelf 没备注（正常合并）")
        tb.expectEqual(first.indexMerge.watermarkAdded, 3, "水印库追加 3 条")
        tb.expect(first.indexMerge.watermarkNote == nil, "水印库没备注")
        tb.expectEqual(first.indexMerge.addedTotal, 6, "合计追加 6 条")

        let shelfAfter = smDecodeShelfIndex(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json")))
        tb.expectEqual(shelfAfter.map { $0.id }, ["2A64", "3765", "E8B8", "F69B"],
                       "合并后 4 条按 createdAt 降序：容器 3 条新在前，旧条目排最后")
        tb.expectEqual(shelfAfter.first, c1, "first 是最新条目（容器 c1）")
        tb.expectEqual(shelfAfter[1], c2, "容器条目 2 原样")
        tb.expectEqual(shelfAfter[2], c3, "容器条目 3 原样")
        tb.expectEqual(shelfAfter.last, oldEntry, "旧条目原样保留（排最后，不再被当最新）")
        // ShelfStore 实际读出来的也是 4 条（历史窗 / 菜单看到的就是它），first = 最新
        let storeEntries = ShelfStore(directory: fixture.targetSupport.appendingPathComponent("shelf")).entries()
        tb.expectEqual(storeEntries.map { $0.id }, ["2A64", "3765", "E8B8", "F69B"], "ShelfStore.entries() 读回 4 条（最新在前）")
        tb.expectEqual(storeEntries.first?.id, "2A64", "entries().first 是最新条目（tshot://pin-latest / 默认选中口径）")
        // 条目引用的文件都在
        for name in ["F69B.png", "2A64.png", "3765.png", "E8B8.png", "2A64.doc.json"] {
            tb.expect(smExists(fixture.targetSupport.appendingPathComponent("shelf/\(name)")), "shelf/\(name) 存在")
        }
        // 目标已有文件不被覆盖
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/F69B.png")), "old-target-png",
                       "目标已有 png 不被覆盖")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/2A64.png")), "png-2A64",
                       "容器 png 复制到位")

        let wmAfter = smDecodeWatermarkLibrary(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("watermarks/library.json")))
        tb.expectEqual(wmAfter.map { $0.id }, [oldWM.id, wm1.id, wm2.id, wm3.id], "水印库合并后 4 条：旧在前")
        tb.expectEqual(WatermarkLibrary(directory: fixture.targetSupport.appendingPathComponent("watermarks")).entries().map { $0.id },
                       [oldWM.id, wm1.id, wm2.id, wm3.id], "WatermarkLibrary.entries() 读回 4 条")
        tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("watermarks/asset1.png")), "asset1",
                       "水印资产复制到位")

        // 标记文件记了合并条数；日志摘要带出合并计数
        let markerText = smReadText(fixture.targetSupport.appendingPathComponent(markerName)) ?? ""
        tb.expect(markerText.contains("indexEntriesMerged=6"), "标记文件记 indexEntriesMerged=6（实际 \(markerText)）")
        tb.expectEqual(first.logDescription.contains("索引合并"), true, "日志摘要带「索引合并」（实际 \(first.logDescription)）")
        tb.expectEqual(first.logDescription.contains("+3"), true, "日志摘要带追加计数")
        // 没有 .migrating- / 临时文件残留
        tb.expectEqual(smRelativeEntries(fixture.targetSupport).filter { $0.contains(".migrating-") }.count, 0,
                       "合并后没有 .migrating- 临时文件残留")
        // 容器原封不动
        tb.expectEqual(smDecodeShelfIndex(try! Data(contentsOf: fixture.containerSupport.appendingPathComponent("shelf/index.json"))).map { $0.id },
                       ["2A64", "3765", "E8B8"], "旧容器 shelf 索引不动")

        // 13b) 幂等：删掉数据标记再跑一次（模拟重试 / 重复迁移）→ 不重复添加、目标索引字节不变
        let shelfBytesBefore = try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json"))
        let wmBytesBefore = try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("watermarks/library.json"))
        try? smFileManager.removeItem(at: fixture.targetSupport.appendingPathComponent(markerName))
        let second = SandboxMigration.migrateIfNeeded(config)
        tb.expectEqual(second.status, .migrated, "重复迁移仍 migrated")
        tb.expectEqual(second.preferences, .alreadyDone, "偏好不重复")
        tb.expectEqual(second.indexMerge.shelfAdded, 0, "重复迁移 shelf 不新增")
        tb.expectEqual(second.indexMerge.shelfSkipped, 3, "容器 3 条都已在目标里 → 跳过 3")
        tb.expectEqual(second.indexMerge.watermarkAdded, 0, "重复迁移水印库不新增")
        tb.expectEqual(second.indexMerge.watermarkSkipped, 3, "水印库 3 条都已在目标里 → 跳过 3")
        tb.expectEqual(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json")), shelfBytesBefore,
                       "没有新增时不改写目标 shelf 索引（字节不变）")
        tb.expectEqual(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("watermarks/library.json")), wmBytesBefore,
                       "没有新增时不改写目标水印库索引（字节不变）")
        tb.expectEqual(smDecodeShelfIndex(shelfBytesBefore).map { $0.id }, ["2A64", "3765", "E8B8", "F69B"], "幂等后仍 4 条无重复、顺序不变")
    }

    do {
        // 13c) 目标没有 index → 照旧整份复制容器 index（不经过合并、不改字节）
        let root = smTempRoot("mergefresh")
        defer { try? smFileManager.removeItem(at: root) }
        let fixture = smMakeSource(root)
        smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
        let containerIndex = smEncodeShelfIndex([smShelfEntry("A1"), smShelfEntry("A2")])
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), containerIndex)
        smWrite(fixture.containerSupport.appendingPathComponent("shelf/A1.png"), "a1")
        let (defaults, suiteName) = smFreshDefaults("mergefresh")
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let report = SandboxMigration.migrateIfNeeded(.init(
            containerDataDirectory: fixture.containerData, targetSupportDirectory: fixture.targetSupport,
            defaults: defaults, fileManager: smFileManager, isSandboxed: false))
        tb.expect(report.indexMerge.isEmpty, "目标没有 index → 不合并（indexMerge 为空）")
        tb.expectEqual(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json")), containerIndex,
                       "照旧整份复制容器 index（字节一致）")
    }

    if getuid() != 0 {
        do {
            // 13d) 合并写入失败（目标 shelf 目录只读）→ 原目标 index 不动、不写标记、deferred；恢复权限后重试成功
            let root = smTempRoot("mergewritefail")
            defer {
                smSetPermissions(root.appendingPathComponent("TargetSupport/tShot/shelf"), 0o755)
                smSetPermissions(root, 0o755)
                try? smFileManager.removeItem(at: root)
            }
            let fixture = smMakeSource(root)
            smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
            let oldEntry = smShelfEntry("OLD1")
            let oldIndexData = smEncodeShelfIndex([oldEntry])
            // 容器要追加的 NEW1 的 png 在目标里已存在（这样不会因为目录只读挡住「复制」，
            // 唯一会写盘的动作就是索引合并本身）
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"),
                    smEncodeShelfIndex([smShelfEntry("NEW1")]))
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/NEW1.png"), "container-new1")
            smWrite(fixture.targetSupport.appendingPathComponent("shelf/index.json"), oldIndexData)
            smWrite(fixture.targetSupport.appendingPathComponent("shelf/NEW1.png"), "target-existing-new1")
            smSetPermissions(fixture.targetSupport.appendingPathComponent("shelf"), 0o555)
            let (defaults, suiteName) = smFreshDefaults("mergewritefail")
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let config = SandboxMigration.Configuration(
                containerDataDirectory: fixture.containerData,
                targetSupportDirectory: fixture.targetSupport,
                defaults: defaults,
                fileManager: smFileManager,
                isSandboxed: false
            )
            let first = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(first.status, .deferred, "索引合并写入失败 → deferred")
            if case .deferred(let reason, _, _, let failed) = first.data {
                tb.expect(reason.contains("shelf/index.json"), "失败原因带索引路径（实际 \(reason)）")
                tb.expectEqual(failed, 1, "失败计数 1")
            } else {
                tb.expect(false, "数据阶段应 deferred，实际 \(first.data)")
            }
            tb.expectEqual(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json")), oldIndexData,
                           "写失败时原目标 index 原样保留（字节不变）")
            tb.expect(!smExists(fixture.targetSupport.appendingPathComponent(markerName)), "写失败不写数据完成标记")
            tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/NEW1.png")), "target-existing-new1",
                           "目标已有文件仍不被覆盖")

            // 恢复权限 → 重试：合并成功、写标记
            smSetPermissions(fixture.targetSupport.appendingPathComponent("shelf"), 0o755)
            let second = SandboxMigration.migrateIfNeeded(config)
            tb.expectEqual(second.status, .migrated, "恢复权限后重试 → migrated")
            tb.expectEqual(second.indexMerge.shelfAdded, 1, "重试合并 1 条")
            tb.expectEqual(smDecodeShelfIndex(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json"))).map { $0.id },
                           ["OLD1", "NEW1"], "重试后 2 条")
            tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "重试成功写标记")
        }

        do {
            // 13e) 目标 index 解析不了（旧版本 / 手改坏）→ 保守保留原样（不改字节），其它文件照迁，不算失败
            let root = smTempRoot("mergebadtarget")
            defer { try? smFileManager.removeItem(at: root) }
            let fixture = smMakeSource(root)
            smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"),
                    smEncodeShelfIndex([smShelfEntry("NEW1")]))
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/NEW1.png"), "new1")
            smWrite(fixture.targetSupport.appendingPathComponent("shelf/index.json"), "not-json-target")
            let (defaults, suiteName) = smFreshDefaults("mergebadtarget")
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let report = SandboxMigration.migrateIfNeeded(.init(
                containerDataDirectory: fixture.containerData, targetSupportDirectory: fixture.targetSupport,
                defaults: defaults, fileManager: smFileManager, isSandboxed: false))
            tb.expectEqual(report.status, .migrated, "目标 index 坏不是迁移失败")
            tb.expectEqual(report.indexMerge.shelfAdded, 0, "目标 index 坏 → 不追加")
            tb.expect(report.indexMerge.shelfNote?.contains("目标") == true,
                      "备注说明目标索引解析不了（实际 \(String(describing: report.indexMerge.shelfNote))）")
            tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/index.json")), "not-json-target",
                           "目标坏 index 原样保留不破坏")
            tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/NEW1.png")), "new1",
                           "其它文件照常复制")
            tb.expect(smExists(fixture.targetSupport.appendingPathComponent(markerName)), "标记照写")
        }

        do {
            // 13f) 容器 index 解析不了 → 保留目标原样，其它文件照迁
            let root = smTempRoot("mergebadsource")
            defer { try? smFileManager.removeItem(at: root) }
            let fixture = smMakeSource(root)
            smWriteLegacyPlist(fixture.plistURL, ["tShot.hotkey.scheme": "classic"])
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/index.json"), "garbage-container")
            smWrite(fixture.containerSupport.appendingPathComponent("shelf/NEW1.png"), "new1")
            let oldIndexData = smEncodeShelfIndex([smShelfEntry("OLD1")])
            smWrite(fixture.targetSupport.appendingPathComponent("shelf/index.json"), oldIndexData)
            let (defaults, suiteName) = smFreshDefaults("mergebadsource")
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let report = SandboxMigration.migrateIfNeeded(.init(
                containerDataDirectory: fixture.containerData, targetSupportDirectory: fixture.targetSupport,
                defaults: defaults, fileManager: smFileManager, isSandboxed: false))
            tb.expectEqual(report.status, .migrated, "容器 index 坏不是迁移失败")
            tb.expectEqual(report.indexMerge.shelfAdded, 0, "容器 index 坏 → 不追加")
            tb.expect(report.indexMerge.shelfNote?.contains("容器") == true,
                      "备注说明容器索引解析不了（实际 \(String(describing: report.indexMerge.shelfNote))）")
            tb.expectEqual(try! Data(contentsOf: fixture.targetSupport.appendingPathComponent("shelf/index.json")), oldIndexData,
                           "目标 index 原样保留（字节不变）")
            tb.expectEqual(smReadText(fixture.targetSupport.appendingPathComponent("shelf/NEW1.png")), "new1",
                           "其它文件照常复制")
        }
    } else {
        tb.expect(true, "root 下 chmod 拦不住写入，跳过索引写入失败 / 坏索引用例")
    }

    // ============================================================
    // MARK: - 14) logDescription（日志摘要）带出关键信息
    // ============================================================

    do {
        let skipped = SandboxMigration.Report(status: .skippedSandboxed, preferences: .notAttempted, data: .notAttempted)
        tb.expect(skipped.logDescription.contains("沙盒"), "沙盒跳过摘要带「沙盒」")
        let migrated = SandboxMigration.Report(status: .migrated,
                                               preferences: .merged(copied: 2, keptExisting: 1),
                                               data: .copied(files: 5, keptExisting: 3))
        tb.expect(migrated.logDescription.contains("2") && migrated.logDescription.contains("5"),
                  "完成摘要带复制计数（实际 \(migrated.logDescription)）")
        let deferred = SandboxMigration.Report(status: .deferred,
                                               preferences: .deferred(reason: "EPERM"),
                                               data: .notAttempted)
        tb.expect(deferred.logDescription.contains("EPERM") && deferred.logDescription.contains("下次重试"),
                  "放弃摘要带原因与「下次重试」（实际 \(deferred.logDescription)）")
    }

    // ============================================================
    // MARK: - 15) 合并排序（#142 修复）：createdAt 降序（最新在前）+ 同时间戳稳定 + ShelfStore 最新 / 淘汰语义
    // ============================================================

    do {
        // 15a) 根因场景：目标旧（12-21）+ 容器新（12-31，容器索引本身乱序给出）→ 最新在前，旧排最后
        let oldE = smShelfEntry("OLD", createdAt: 1_765_500_000)
        let n1 = smShelfEntry("N1", createdAt: 1_798_680_420)
        let n2 = smShelfEntry("N2", createdAt: 1_798_679_700)
        let n3 = smShelfEntry("N3", createdAt: 1_798_680_120)
        let filesA: Set<String> = ["old.png", "n1.png", "n2.png", "n3.png"]
        let planA = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([oldE]),
            container: smEncodeShelfIndex([n2, n3, n1]),
            targetFileNames: filesA)
        if case .append(let data, let added, _) = planA {
            tb.expectEqual(added, 3, "目标旧 + 容器新：追加 3 条")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["N1", "N3", "N2", "OLD"],
                           "目标旧 + 容器新 → createdAt 降序（最新在前，旧条目排最后）")
        } else {
            tb.expect(false, "目标旧 + 容器新应 append，实际 \(planA)")
        }

        // 15b) 目标新 + 容器旧 → 最新仍是目标那条（排第 0），旧容器条目排后
        let planB = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([n1]),
            container: smEncodeShelfIndex([n2, n3, oldE]),
            targetFileNames: filesA)
        if case .append(let data, let added, _) = planB {
            tb.expectEqual(added, 3, "目标新 + 容器旧：追加 3 条")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["N1", "N3", "N2", "OLD"],
                           "目标新 + 容器旧 → 最新在前，目标保持第 0")
        } else {
            tb.expect(false, "目标新 + 容器旧应 append，实际 \(planB)")
        }

        // 15c) 交叉混排：目标 [T1 12-31 10:00, T2 12-20] + 容器 [C1 12-31 12:00, C2 12-25, C3 12-31 11:00]
        let t1 = smShelfEntry("T1", createdAt: 1_798_677_600)
        let t2 = smShelfEntry("T2", createdAt: 1_764_000_000)
        let x1 = smShelfEntry("C1", createdAt: 1_798_680_420)
        let x2 = smShelfEntry("C2", createdAt: 1_765_500_000)
        let x3 = smShelfEntry("C3", createdAt: 1_798_679_700)
        let filesC: Set<String> = ["t1.png", "t2.png", "c1.png", "c2.png", "c3.png"]
        let planC = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([t1, t2]),
            container: smEncodeShelfIndex([x1, x2, x3]),
            targetFileNames: filesC)
        if case .append(let data, let added, _) = planC {
            tb.expectEqual(added, 3, "交叉时间：追加 3 条")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["C1", "C3", "T1", "C2", "T2"],
                           "交叉时间按 createdAt 降序打散合并")
        } else {
            tb.expect(false, "交叉时间应 append，实际 \(planC)")
        }

        // 15d) 同一 createdAt 稳定：目标 [A, B] + 容器 [C, D] 全同一时间 → 目标在前、容器按原顺序 A B C D
        let same = 1_798_680_000.0
        let sA = smShelfEntry("A", createdAt: same)
        let sB = smShelfEntry("B", createdAt: same)
        let sC = smShelfEntry("C", createdAt: same)
        let sD = smShelfEntry("D", createdAt: same)
        let sameFiles: Set<String> = ["a.png", "b.png", "c.png", "d.png"]
        let planD = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([sA, sB]),
            container: smEncodeShelfIndex([sC, sD]),
            targetFileNames: sameFiles)
        if case .append(let data, let added, _) = planD {
            tb.expectEqual(added, 2, "同时间戳：追加 2 条")
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["A", "B", "C", "D"],
                           "同 createdAt 稳定：目标在前（原序）+ 容器按原顺序")
        } else {
            tb.expect(false, "同时间戳应 append，实际 \(planD)")
        }

        // 15e) 同时间戳混合：目标旧与容器新同一时刻 → 同刻目标在前；时间更晚的跳最前
        let mOld = smShelfEntry("M-OLD", createdAt: 1_700_000_001)
        let mNew = smShelfEntry("M-NEW", createdAt: 1_700_000_001)
        let mTop = smShelfEntry("M-TOP", createdAt: 1_700_000_002)
        let planE = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([mOld]),
            container: smEncodeShelfIndex([mNew, mTop]),
            targetFileNames: ["m-old.png", "m-new.png", "m-top.png"])
        if case .append(let data, _, _) = planE {
            tb.expectEqual(smDecodeShelfIndex(data).map { $0.id }, ["M-TOP", "M-OLD", "M-NEW"],
                           "同时刻目标在前、更晚的排最前")
        } else {
            tb.expect(false, "同时间戳混合应 append，实际 \(planE)")
        }
    }

    do {
        // 15f) 超过上限淘汰：合并结果（容器 10 条新 + 目标 1 条旧 = 11 条）写进 ShelfStore，
        // add 一张新图（maxCount 10）→ 插到最前、从末尾淘汰最旧的 2 条（旧目标条目 + 容器最旧 C1）；
        // 真正最新（C10）保留。若仍按旧顺序「旧在前」，被淘汰的会是最新那批容器条目。
        let root = smTempRoot("mergeevict")
        defer { try? smFileManager.removeItem(at: root) }
        let shelfDir = root.appendingPathComponent("shelf", isDirectory: true)
        let oldEv = smShelfEntry("OLD-EV", createdAt: 1_765_500_000)
        var containerNewestFirst: [ShelfEntry] = []
        for i in stride(from: 10, through: 1, by: -1) {
            containerNewestFirst.append(smShelfEntry("C\(i)", createdAt: 1_798_670_000 + Double(i) * 60))
        }
        var evictFiles: Set<String> = ["old-ev.png"]
        for entry in containerNewestFirst { evictFiles.insert(entry.fileName.lowercased()) }
        let planF = SandboxMigration.planShelfIndexMerge(
            target: smEncodeShelfIndex([oldEv]),
            container: smEncodeShelfIndex(containerNewestFirst),
            targetFileNames: evictFiles)
        if case .append(let mergedData, let addedF, _) = planF {
            tb.expectEqual(addedF, 10, "淘汰场景：容器 10 条全追加")
            let mergedF = smDecodeShelfIndex(mergedData)
            tb.expectEqual(mergedF.map { $0.id }, ["C10", "C9", "C8", "C7", "C6", "C5", "C4", "C3", "C2", "C1", "OLD-EV"],
                           "合并后 11 条：容器新→旧，旧目标条目最后")
            try? smFileManager.createDirectory(at: shelfDir, withIntermediateDirectories: true)
            smWrite(shelfDir.appendingPathComponent("index.json"), mergedData)
            for entry in mergedF {
                smWrite(shelfDir.appendingPathComponent(entry.fileName), "png-\(entry.id)")
            }
            let store = ShelfStore(directory: shelfDir)
            tb.expectEqual(store.entries().map { $0.id }, mergedF.map { $0.id }, "ShelfStore.entries() 读回 11 条（最新在前）")
            tb.expectEqual(store.entries().first?.id, "C10", "entries().first = 真正最新（C10），不是旧条目")
            let newlyAdded = store.add(pngData: Data([0x89, 0x50, 0x4E, 0x47]), pixelWidth: 10, pixelHeight: 10,
                                       pointSize: .zero, createdAt: Date(timeIntervalSince1970: 1_798_690_000),
                                       maxCount: 10)
            tb.expect(newlyAdded != nil, "新图入库成功")
            if let newlyAdded {
                let afterAdd = store.entries()
                tb.expectEqual(afterAdd.count, 10, "超过 maxCount 10 → 淘汰后剩 10 条")
                tb.expectEqual(afterAdd.map { $0.id },
                               [newlyAdded.id, "C10", "C9", "C8", "C7", "C6", "C5", "C4", "C3", "C2"],
                               "新图插最前；淘汰最旧的 OLD-EV 与 C1；真正最新 C10 保留")
                tb.expect(!afterAdd.contains { $0.id == "OLD-EV" }, "旧目标条目被淘汰")
                tb.expect(!afterAdd.contains { $0.id == "C1" }, "容器最旧 C1 被淘汰")
                tb.expectEqual(smReadText(shelfDir.appendingPathComponent("OLD-EV.png")), nil, "旧条目文件随之删除")
                tb.expectEqual(smReadText(shelfDir.appendingPathComponent("C1.png")), nil, "C1 文件随之删除")
                tb.expectEqual(smReadText(shelfDir.appendingPathComponent("C10.png")), "png-C10", "最新 C10 文件保留")
            }
        } else {
            tb.expect(false, "淘汰场景应 append，实际 \(planF)")
        }
    }

    if tb.failures == 0 {
        print("✅ 沙盒容器迁移 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 沙盒容器迁移 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
