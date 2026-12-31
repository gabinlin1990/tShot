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
    // MARK: - 11) logDescription（日志摘要）带出关键信息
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

    if tb.failures == 0 {
        print("✅ 沙盒容器迁移 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 沙盒容器迁移 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
