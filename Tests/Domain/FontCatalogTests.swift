import Cocoa

private let tb = TestBed("FontCatalogTests.swift")

// 字体选择按需 / 精简：常用字体表、当前字体补齐、完整列表不进菜单（只有子菜单展开时才枚举）

/// 临时目录（测试结束清理）
private func fontCacheTestDir(_ tag: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-font-cache-\(tag)-\(UUID().uuidString)", isDirectory: true)
}

func runFontCatalogTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 测试不碰真实 Application Support 缓存：展开菜单时产生的缓存文件写到临时目录
    let savedCacheURL = FontCatalog.cacheFileURL
    let testCacheDir = fontCacheTestDir("catalog")
    FontCatalog.cacheFileURL = testCacheDir.appendingPathComponent("font-cache.json")
    defer {
        FontCatalog.cacheFileURL = savedCacheURL
        try? FileManager.default.removeItem(at: testCacheDir)
    }

    // MARK: 1) 常用字体表

    tb.expect(FontCatalog.commonFamilies.count >= 10 && FontCatalog.commonFamilies.count <= 30,
              "常用字体数量在 10–30 之间")
    tb.expectEqual(Set(FontCatalog.commonFamilies).count, FontCatalog.commonFamilies.count,
                   "常用字体不重复")
    tb.expect(FontCatalog.commonFamilies.contains("PingFang SC"), "常用字体含苹方-简")
    tb.expect(FontCatalog.commonFamilies.contains("PingFang TC"), "常用字体含苹方-繁")
    tb.expect(FontCatalog.commonFamilies.contains("Helvetica Neue"), "常用字体含 Helvetica Neue")

    // MARK: 2) 当前字体补齐规则（纯逻辑，注入 availability）

    let always: (String) -> Bool = { _ in true }
    let withCustom = FontCatalog.orderedCommonFamilies(including: "Zapfino", available: always)
    tb.expectEqual(withCustom.first, "Zapfino", "当前字体不在常用表 → 补在最前")
    tb.expectEqual(withCustom.count, FontCatalog.commonFamilies.count + 1, "补一条后数量 +1")
    tb.expectEqual(Array(withCustom.dropFirst()), FontCatalog.commonFamilies, "补完后其余顺序不变")
    let withExisting = FontCatalog.orderedCommonFamilies(including: "PingFang SC", available: always)
    tb.expectEqual(withExisting, FontCatalog.commonFamilies, "当前字体已在常用表 → 不重复不挪位")
    let withUnavailable = FontCatalog.orderedCommonFamilies(including: "Zapfino", available: { $0 != "Zapfino" })
    tb.expect(!withUnavailable.contains("Zapfino"), "当前字体系统没有 → 不补")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: nil, available: always),
                   FontCatalog.commonFamilies, "没有当前字体 → 原样常用表")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: "", available: always),
                   FontCatalog.commonFamilies, "空当前字体 → 原样常用表")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: "Zapfino",
                                                     available: { $0 == "Zapfino" || $0 == "Menlo" }),
                   ["Zapfino", "Menlo"], "系统没有的常用家族被过滤掉")

    // MARK: 3) 菜单只铺常用字体 +「更多字体…」子菜单；子菜单展开前不枚举全量

    let menu = NSMenu()
    FontCatalog.populateMenu(menu, currentFamily: "PingFang SC",
                             target: nil, action: #selector(NSApplication.terminate(_:)))
    let commonEntries = FontCatalog.commonEntries(including: "PingFang SC")
    tb.expectEqual(menu.items.count, commonEntries.count + 2, "常用项 + 分隔线 + 更多字体… = 常用数 + 2")
    tb.expectEqual(menu.items.last?.title, L10n.t("更多字体…", "More Fonts…"), "最后一项是「更多字体…」")
    tb.expect(menu.items.last?.submenu != nil, "「更多字体…」带子菜单")
    tb.expect(menu.items.last?.representedObject is FontCatalogSubmenuDelegate,
              "子菜单填充器由菜单项持有（NSMenu.delegate 是弱引用）")
    tb.expectEqual(menu.items.last?.submenu?.items.count ?? -1, 0,
                   "「更多字体…」子菜单展开前是空的（没提前枚举全量字体）")
    let checkedFamilies = menu.items.compactMap { item -> String? in
        item.state == .on ? item.representedObject as? String : nil
    }
    tb.expect(checkedFamilies == ["PingFang SC"], "当前字体打勾且只勾一个")
    tb.expect(menu.items.contains { $0.isSeparatorItem }, "常用字体与「更多字体…」之间有分隔线")

    // 展开「更多字体…」子菜单才枚举全量字体：排除顶部已列出的常用项、不重复、只填一次
    if let submenu = menu.items.last?.submenu,
       let delegate = menu.items.last?.representedObject as? FontCatalogSubmenuDelegate {
        delegate.menuNeedsUpdate(submenu)
        let fullFamilies = submenu.items.compactMap { $0.representedObject as? String }
        let shownFamilies = Set(FontCatalog.commonEntries(including: "PingFang SC").map(\.family))
        tb.expect(!fullFamilies.isEmpty, "展开「更多字体…」后填入完整字体列表")
        tb.expect(fullFamilies.allSatisfy { !shownFamilies.contains($0) },
                  "完整列表已排除顶部常用字体")
        tb.expectEqual(Set(fullFamilies).count, fullFamilies.count, "完整列表不重复")
        let countAfterFirstUpdate = submenu.items.count
        delegate.menuNeedsUpdate(submenu)
        tb.expectEqual(submenu.items.count, countAfterFirstUpdate, "重复 menuNeedsUpdate 不重复追加")
    } else {
        tb.expect(false, "「更多字体…」子菜单或其填充器缺失")
    }

    // MARK: 4) 完整列表缓存接线：展开一次后内存/磁盘缓存可用且与列表一致

    if let cachedAll = FontCatalog.cachedAllEntries() {
        tb.expect(!cachedAll.isEmpty, "展开「更多字体…」后完整列表缓存非空")
        tb.expectEqual(cachedAll, FontCatalog.fullEntries(), "cachedAllEntries 与 fullEntries 一致")
        let sorted = cachedAll.map(\.display)
        tb.expect(sorted.allSatisfy { !$0.isEmpty }, "显示名非空")
        tb.expectEqual(zip(sorted, sorted.dropFirst()).allSatisfy { $0.localizedCaseInsensitiveCompare($1) != .orderedDescending },
                       true, "完整列表按显示名升序")
        tb.expect(cachedAll.contains { $0.family == "PingFang SC" }, "缓存含 PingFang SC 且 family 保持内部名")
        if let pingfang = cachedAll.first(where: { $0.family == "PingFang SC" }) {
            tb.expectEqual(pingfang.display, TextBoxRenderer.localizedFamilyName("PingFang SC"),
                           "缓存显示名与 TextBoxRenderer.localizedFamilyName 一致")
        }
    } else {
        tb.expect(false, "展开「更多字体…」后应有缓存")
    }
    tb.expect(FileManager.default.fileExists(atPath: FontCatalog.cacheFileURL.path),
              "展开后缓存文件已落盘（临时目录）")
    tb.expectEqual(
        FontCatalogCache.load(from: FontCatalog.cacheFileURL,
                              fingerprint: FontCatalogCache.currentFingerprint()),
        FontCatalog.fullEntries(), "磁盘缓存内容与当前完整列表一致")

    // MARK: 5) FontCatalogCache 纯逻辑：名称回退 / 指纹失效 / 编解码清洗 / 文件读写

    tb.expectEqual(FontCatalogCache.displayName(localized: "苹方-简", family: "PingFang SC"),
                   "苹方-简", "有本地化名 → 用本地化名（中文环境显示不变）")
    tb.expectEqual(FontCatalogCache.displayName(localized: "", family: "Helvetica"),
                   "Helvetica", "本地化名为空 → 回退家族原名")
    tb.expect(FontCatalogCache.defaultFileURL.path.hasSuffix("/tShot/font-cache.json"),
              "默认缓存在 Application Support/tShot/font-cache.json")
    tb.expect(FontCatalogCache.fontDirectoryPaths.contains("/System/Library/Fonts"),
              "指纹包含系统字体目录")
    tb.expect(FontCatalogCache.fontDirectoryPaths.contains { $0.hasPrefix(NSHomeDirectory()) && $0.hasSuffix("/Library/Fonts") },
              "指纹包含用户字体目录")

    tb.expectEqual(FontCatalogCache.directoryStamp(path: "/__tshot_no_such_font_dir__"), "-",
                   "不存在的目录 → 占位 -")
    let stampDir = fontCacheTestDir("stamp")
    try? FileManager.default.createDirectory(at: stampDir, withIntermediateDirectories: true)
    let stampA = FontCatalogCache.directoryStamp(path: stampDir.path)
    tb.expect(stampA != "-" && !stampA.isEmpty, "存在的目录 → 有 mtime 戳")
    tb.expectEqual(FontCatalogCache.directoryStamp(path: stampDir.path), stampA, "同状态两次取戳一致")
    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                           ofItemAtPath: stampDir.path)
    let stampB = FontCatalogCache.directoryStamp(path: stampDir.path)
    tb.expect(stampB != stampA, "目录 mtime 变化 → 戳变化")
    FileManager.default.createFile(atPath: stampDir.appendingPathComponent("demo.ttf").path,
                                   contents: Data([0, 1, 2]))
    let stampC = FontCatalogCache.directoryStamp(path: stampDir.path)
    tb.expect(stampC != stampB, "目录里新增字体文件 → 戳变化")
    try? FileManager.default.removeItem(at: stampDir)

    let dirs: [(path: String, stamp: String)] = [
        ("/System/Library/Fonts", "1700000000.1"),
        ("/Library/Fonts", "1700000000.2")
    ]
    let fp = FontCatalogCache.fingerprint(osVersion: "14.5", language: "zh-Hans", directoryStamps: dirs)
    tb.expectEqual(fp, FontCatalogCache.fingerprint(osVersion: "14.5", language: "zh-Hans", directoryStamps: dirs),
                   "同输入 → 同指纹")
    tb.expect(fp != FontCatalogCache.fingerprint(osVersion: "15.0", language: "zh-Hans", directoryStamps: dirs),
              "系统版本变 → 指纹变（缓存失效）")
    tb.expect(fp != FontCatalogCache.fingerprint(osVersion: "14.5", language: "en", directoryStamps: dirs),
              "系统语言变 → 指纹变（显示名作废重算）")
    let dirsChanged = [dirs[0], (path: "/Library/Fonts", stamp: "1700000001.0")]
    tb.expect(fp != FontCatalogCache.fingerprint(osVersion: "14.5", language: "zh-Hans", directoryStamps: dirsChanged),
              "字体目录状态变 → 指纹变（装/卸字体后重新枚举）")
    tb.expect(fp.contains("os=14.5") && fp.contains("lang=zh-Hans"), "指纹含系统版本与语言（可读）")
    let liveFP = FontCatalogCache.currentFingerprint()
    tb.expect(liveFP.contains("os=") && liveFP.contains("lang=") && !liveFP.isEmpty, "当前环境指纹非空")
    tb.expectEqual(liveFP, FontCatalogCache.currentFingerprint(), "当前环境指纹稳定")

    let sample: [FontCatalogEntry] = [
        FontCatalogEntry(family: "PingFang SC", display: "苹方-简"),
        FontCatalogEntry(family: "Helvetica", display: "Helvetica"),
        FontCatalogEntry(family: "STHeiti", display: "华文黑体")
    ]
    if let encoded = FontCatalogCache.encode(entries: sample, fingerprint: fp) {
        tb.expectEqual(FontCatalogCache.entries(from: encoded, fingerprint: fp), sample,
                       "编码 → 解码逐条一致（中文显示名保留、顺序不变）")
        tb.expect(FontCatalogCache.entries(from: encoded, fingerprint: "os=9") == nil,
                  "指纹不匹配 → nil（缓存作废）")
        if let obj = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
            tb.expectEqual(obj["version"] as? Int, 1, "平铺 JSON version=1")
            tb.expectEqual(obj["fingerprint"] as? String, fp, "平铺 JSON 带 fingerprint")
            tb.expectEqual((obj["entries"] as? [[String: String]])?.count, 3, "entries 数组 3 条")
        } else {
            tb.expect(false, "缓存应是平铺 JSON 对象")
        }
    } else {
        tb.expect(false, "缓存编码应成功")
    }

    tb.expect(FontCatalogCache.entries(from: nil, fingerprint: fp) == nil, "nil Data → nil")
    tb.expect(FontCatalogCache.entries(from: Data("{not json".utf8), fingerprint: fp) == nil, "非 JSON → nil")
    tb.expect(FontCatalogCache.entries(from: Data(#"{"version":1}"#.utf8), fingerprint: fp) == nil, "缺字段 → nil")
    let wrongVersion = #"{"version":99,"fingerprint":"F","entries":[{"family":"A","display":"A"}]}"#
    tb.expect(FontCatalogCache.entries(from: Data(wrongVersion.utf8), fingerprint: "F") == nil, "未知版本 → nil")
    let emptyEntries = #"{"version":1,"fingerprint":"F","entries":[]}"#
    tb.expect(FontCatalogCache.entries(from: Data(emptyEntries.utf8), fingerprint: "F") == nil, "空列表缓存 → nil")
    let messy = #"{"version":1,"fingerprint":"F","entries":[{"family":"A","display":""},{"family":"","display":"X"},{"family":"A","display":"甲"},{"family":"B","display":"乙"},{"family":"C","display":"丙"}]}"#
    let cleaned = FontCatalogCache.entries(from: Data(messy.utf8), fingerprint: "F")
    tb.expectEqual(cleaned?.count, 3, "清洗：空 family 丢弃、重复 family 只留第一条")
    tb.expectEqual(cleaned?.first?.family, "A", "保留第一条 A")
    tb.expectEqual(cleaned?.first?.display, "A", "空 display 回退为 family 原名")
    tb.expectEqual(cleaned?.map(\.display), ["A", "乙", "丙"], "其余顺序 / 显示名不变")
    let allInvalid = #"{"version":1,"fingerprint":"F","entries":[{"family":"","display":""}]}"#
    tb.expect(FontCatalogCache.entries(from: Data(allInvalid.utf8), fingerprint: "F") == nil,
              "清洗后为空 → nil")

    let cacheFile = fontCacheTestDir("file").appendingPathComponent("nested/font-cache.json")
    tb.expect(FontCatalogCache.load(from: cacheFile, fingerprint: fp) == nil, "文件不存在 → nil")
    tb.expect(FontCatalogCache.save(entries: sample, fingerprint: fp, to: cacheFile), "保存成功（自动建目录）")
    tb.expectEqual(FontCatalogCache.load(from: cacheFile, fingerprint: fp), sample, "保存 → 读取一致")
    tb.expect(FontCatalogCache.load(from: cacheFile, fingerprint: "os=15") == nil, "指纹变 → 读取作废")
    try? Data("garbage".utf8).write(to: cacheFile)
    tb.expect(FontCatalogCache.load(from: cacheFile, fingerprint: fp) == nil, "文件损坏 → nil")
    let replaced = [FontCatalogEntry(family: "Menlo", display: "Menlo")]
    tb.expect(FontCatalogCache.save(entries: replaced, fingerprint: "os=15", to: cacheFile), "覆盖写成功")
    tb.expectEqual(FontCatalogCache.load(from: cacheFile, fingerprint: "os=15"), replaced, "新指纹命中新列表")
    tb.expect(FontCatalogCache.load(from: cacheFile, fingerprint: fp) == nil, "旧指纹读新缓存 → nil")
    try? FileManager.default.removeItem(at: cacheFile.deletingLastPathComponent().deletingLastPathComponent())

    if tb.failures == 0 {
        print("✅ 字体目录 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 字体目录 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
