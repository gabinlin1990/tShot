import Cocoa

private let tb = TestBed("UsageRankingTests.swift")

// 通用使用习惯排行引擎（泛型）+ 样式组合（工具 / 颜色 / 大小）+ 使用历史持久化与迁移 + 排序偏好

private func urColorsMatch(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
    guard let a = lhs.usingColorSpace(.sRGB), let b = rhs.usingColorSpace(.sRGB) else { return false }
    return abs(a.redComponent - b.redComponent) < 0.002
        && abs(a.greenComponent - b.greenComponent) < 0.002
        && abs(a.blueComponent - b.blueComponent) < 0.002
        && abs(a.alphaComponent - b.alphaComponent) < 0.002
}

private func urColorArraysMatch(_ lhs: [NSColor], _ rhs: [NSColor]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { urColorsMatch($0.0, $0.1) }
}

func runUsageRankingTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let green = NSColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1)
    let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    let orange = NSColor(srgbRed: 0.9, green: 0.3, blue: 0.1, alpha: 1)

    // MARK: 1) 泛型引擎：记录 / 三种排序模式 / 限制 / 打平

    tb.expectEqual(UsageRankingLimits.maxVisible, 6, "默认最多显示 6 条")
    tb.expectEqual(UsageRankingLimits.maxTracked, 16, "每个桶最多跟踪 16 条")
    tb.expectEqual(UsageRankingLimits.maxWindowDays, 90, "时间戳最多保留 90 天")
    tb.expectEqual(UsageRankingLimits.maxTimestampsPerKey, 400, "单 key 最多 400 个时间戳")

    var ranking = UsageRanking<String>()
    ranking.record("red", at: t0)
    ranking.record("blue", at: t0.addingTimeInterval(60))
    ranking.record("red", at: t0.addingTimeInterval(120))
    ranking.record("green", at: t0.addingTimeInterval(150))
    tb.expectEqual(ranking.entries.count, 3, "3 个不同 key 各一条记录")
    tb.expectEqual(ranking.entries.first(where: { $0.key == "red" })?.totalCount, 2, "同名 key 次数累加")
    tb.expectEqual(ranking.entries.first(where: { $0.key == "red" })?.lastUsedAt,
                   t0.addingTimeInterval(120), "同名 key 最近使用时间刷新")
    tb.expectEqual(ranking.entries.first(where: { $0.key == "red" })?.useTimestamps.count, 2, "同名 key 时间戳保留 2 个")
    let rankNow = t0.addingTimeInterval(180)
    tb.expectEqual(ranking.ranked(now: rankNow, preferences: .default), ["red", "green", "blue"],
                   "常用优先：总次数降序，次数相同按最近使用降序")
    tb.expectEqual(ranking.ranked(now: rankNow,
                                  preferences: UsageRankingPreferences(mode: .recent, trendWindowDays: 30)),
                   ["green", "red", "blue"], "最近使用：按最近使用降序")
    tb.expectEqual(ranking.ranked(now: rankNow,
                                  preferences: UsageRankingPreferences(mode: .trend, trendWindowDays: 30)),
                   ["red", "green", "blue"], "近期趋势：窗口内次数相同时回落到总次数 / 最近使用")
    tb.expectEqual(ranking.ranked(now: rankNow, preferences: .default, limit: 2), ["red", "green"],
                   "limit 截断只取前 N 个")
    tb.expect(ranking.ranked(now: rankNow, preferences: .default, limit: 0).isEmpty, "limit = 0 返回空")
    tb.expect(ranking.ranked(now: rankNow, preferences: .default, limit: -1).isEmpty, "负 limit 返回空")
    tb.expect(UsageRanking<String>().ranked(now: rankNow).isEmpty, "空排行返回空")

    // MARK: 2) 近期趋势：窗口内次数优先 / 窗口档位 / 边界（正好 30 天前算在窗口内）

    let base = Date(timeIntervalSince1970: 1_800_500_000)
    var trend = UsageRanking<String>()
    for offset in [-40.0, -39.0, -38.0] {
        trend.record("A", at: base.addingTimeInterval(offset * 86400))
    }
    for offset in [-10.0, -9.0] {
        trend.record("B", at: base.addingTimeInterval(offset * 86400))
    }
    trend.record("C", at: base.addingTimeInterval(-1 * 86400))
    let trend30 = UsageRankingPreferences(mode: .trend, trendWindowDays: 30)
    tb.expectEqual(trend.ranked(now: base, preferences: trend30), ["B", "C", "A"],
                   "近期趋势 30 天：窗口内次数排序，窗口外按总次数兜底")
    let trend7 = UsageRankingPreferences(mode: .trend, trendWindowDays: 7)
    tb.expectEqual(trend.ranked(now: base, preferences: trend7), ["C", "A", "B"],
                   "近期趋势 7 天：窗口内只剩 C，其余按总次数")
    var boundary = UsageRanking<String>()
    boundary.record("X", at: base.addingTimeInterval(-30 * 86400))
    boundary.record("Y", at: base.addingTimeInterval(-31 * 86400))
    boundary.record("Y", at: base.addingTimeInterval(-32 * 86400))
    tb.expectEqual(boundary.ranked(now: base, preferences: trend30), ["X", "Y"],
                   "窗口边界：正好 30 天前算在窗口内，31 天前不算")

    // MARK: 3) 规整 / 合并 / LRU 容量 / 时间戳裁剪 / 聚合投影

    let merged = UsageRanking<String>(entries: [
        UsageEntry(key: "a", totalCount: 1, lastUsedAt: t0, useTimestamps: [t0]),
        UsageEntry(key: "a", totalCount: 2, lastUsedAt: t0.addingTimeInterval(10),
                   useTimestamps: [t0.addingTimeInterval(10)]),
        UsageEntry(key: "b", totalCount: 0, lastUsedAt: t0, useTimestamps: [])
    ])
    tb.expectEqual(merged.entries.count, 1, "同 key 合并 + 非正次数丢弃")
    tb.expectEqual(merged.entries.first?.totalCount, 3, "合并后次数相加")
    tb.expectEqual(merged.entries.first?.useTimestamps.count, 2, "合并后时间戳合并")
    tb.expectEqual(merged.entries.first?.lastUsedAt, t0.addingTimeInterval(10), "合并后最近使用取较新")

    var a = UsageRanking<String>()
    a.record("k", at: t0)
    a.record("k", at: t0.addingTimeInterval(5))
    var b = UsageRanking<String>()
    b.record("k", at: t0.addingTimeInterval(10))
    b.record("m", at: t0.addingTimeInterval(15))
    a.merge(b)
    tb.expectEqual(a.entries.count, 2, "merge 后 2 个 key")
    tb.expectEqual(a.entries.first(where: { $0.key == "k" })?.totalCount, 3, "merge 同 key 次数相加")
    tb.expectEqual(a.entries.first(where: { $0.key == "k" })?.useTimestamps.count, 3, "merge 同 key 时间戳合并")

    var cap = UsageRanking<Int>()
    for index in 0..<17 {
        cap.record(index, at: t0.addingTimeInterval(Double(index + 1)))
    }
    tb.expectEqual(cap.entries.count, 16, "超出 16 条按 LRU 淘汰")
    tb.expect(!cap.entries.contains(where: { $0.key == 0 }), "LRU 淘汰最久没用的 key")
    tb.expect(cap.entries.contains(where: { $0.key == 16 }), "最新使用的 key 保留")

    var prune = UsageRanking<String>()
    prune.record("x", at: t0)
    prune.record("x", at: t0.addingTimeInterval(100 * 86400))
    tb.expectEqual(prune.entries.first?.totalCount, 2, "超出窗口的总次数保留")
    tb.expectEqual(prune.entries.first?.useTimestamps.count, 1, "超过 90 天的时间戳被裁掉")

    var aggSource = UsageRanking<String>()
    aggSource.record("red", at: t0)
    aggSource.record("rose", at: t0.addingTimeInterval(10))
    aggSource.record("red", at: t0.addingTimeInterval(20))
    let byPrefix = aggSource.aggregated { String($0.prefix(1)) }
    tb.expectEqual(byPrefix.entries.count, 1, "aggregated 按投影 key 合并")
    tb.expectEqual(byPrefix.entries.first?.totalCount, 3, "aggregated 合并次数")
    tb.expectEqual(byPrefix.entries.first?.key, "r", "aggregated 投影 key")

    // MARK: 4) 颜色 / 样式组合 key 的量化与规整

    let rgba = RGBAColor(color: red)
    tb.expectEqual(rgba, RGBAColor(red: 1000, green: 0, blue: 0, alpha: 1000), "颜色量化成 0...1000 整数")
    tb.expectEqual(RGBAColor(color: NSColor(srgbRed: 0.9004, green: 0.3, blue: 0.1, alpha: 1)),
                   RGBAColor(red: 900, green: 300, blue: 100, alpha: 1000), "颜色分量四舍五入到 1/1000")
    tb.expectEqual(RGBAColor(red: 2000, green: -5, blue: 500, alpha: 1001),
                   RGBAColor(red: 1000, green: 0, blue: 500, alpha: 1000), "颜色分量越界夹取")
    tb.expect(RGBAColor(redComponent: .nan, greenComponent: 0, blueComponent: 0) == nil,
              "非有限颜色分量 → nil")
    let decodedClamped = try? JSONDecoder().decode(RGBAColor.self,
                                                    from: Data("{\"red\":2000,\"green\":-3,\"blue\":500,\"alpha\":1000}".utf8))
    tb.expectEqual(decodedClamped, RGBAColor(red: 1000, green: 0, blue: 500, alpha: 1000),
                   "解码时颜色分量越界也夹取")
    tb.expect(urColorsMatch(rgba.nsColor, red), "RGBAColor 还原 NSColor 近似原色")

    let combo45 = StyleComboKey(color: red, lineWidth: 4.3)
    tb.expectEqual(combo45.sizeHalfSteps, 9, "大小按 0.5 取整成半步数")
    tb.expectClose(combo45.size, 4.5, "半步数还原大小")
    let comboInt = StyleComboKey(color: red, lineWidth: 4)
    tb.expectEqual(comboInt.sizeHalfSteps, 8, "整数大小正好 2 倍半步")
    tb.expect(StyleComboKey(color: rgba, sizeHalfSteps: -1).sizeHalfSteps == -1, "迁移占位大小 -1 保留")
    tb.expectEqual(StyleComboKey(color: rgba, sizeHalfSteps: 999).sizeHalfSteps, 400, "大小越界夹到 400")

    // MARK: 5) 使用历史：按工具分桶 / 组合排行 / 常用色聚合 / 常用大小

    var history = UsageHistory()
    history.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4, at: t0)
    history.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4, at: t0.addingTimeInterval(10))
    history.recordStyleUse(tool: .rectangle, color: blue, lineWidth: 8, at: t0.addingTimeInterval(20))
    history.recordStyleUse(tool: .arrow, color: green, lineWidth: 2, at: t0.addingTimeInterval(30))
    tb.expectEqual(history.rankings.count, 2, "两个工具各一个桶")
    tb.expectEqual(history.rankedStyleCombos(for: .rectangle, now: t0.addingTimeInterval(100)),
                   [StyleComboKey(color: red, lineWidth: 4), StyleComboKey(color: blue, lineWidth: 8)],
                   "方框常用样式：红 4 用两次排第一，蓝 8 第二")
    tb.expectEqual(history.rankedStyleCombos(for: .arrow, now: t0.addingTimeInterval(100)),
                   [StyleComboKey(color: green, lineWidth: 2)], "箭头桶独立（只有绿 2）")
    tb.expect(history.rankedStyleCombos(for: .text, now: t0.addingTimeInterval(100)).isEmpty,
              "没记过的工具 → 空")
    tb.expectEqual(history.rankedSizes(for: .rectangle, now: t0.addingTimeInterval(100)), [4, 8],
                   "方框常用大小：4 用两次排第一")

    var comboLimitHistory = UsageHistory()
    for index in 0..<5 {
        comboLimitHistory.recordStyleUse(tool: .ellipse,
                                         color: NSColor(srgbRed: CGFloat(index) / 10, green: 0.5, blue: 0.5, alpha: 1),
                                         lineWidth: CGFloat(index + 1) * 2, at: t0.addingTimeInterval(Double(index)))
    }
    tb.expectEqual(comboLimitHistory.rankedStyleCombos(for: .ellipse, now: t0.addingTimeInterval(100)).count,
                   UsageHistory.maxDisplayedStyleCombos, "常用样式最多显示 3 个")
    tb.expectEqual(UsageHistory.maxDisplayedStyleCombos, 3, "常用样式显示上限 = 3")
    tb.expectEqual(UsageHistory.styleBucketName(for: .rectangle), "style.rectangle", "桶名用稳定工具键")

    // 常用色：所有桶 + 所有大小按颜色聚合（次数相加）
    var colorHistory = UsageHistory()
    colorHistory.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4, at: t0)
    colorHistory.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4, at: t0.addingTimeInterval(10))
    colorHistory.recordStyleUse(tool: .rectangle, color: red, lineWidth: 8, at: t0.addingTimeInterval(20))
    colorHistory.recordStyleUse(tool: .arrow, color: red, lineWidth: 2, at: t0.addingTimeInterval(30))
    colorHistory.recordStyleUse(tool: .ellipse, color: blue, lineWidth: 4, at: t0.addingTimeInterval(40))
    tb.expect(urColorArraysMatch(colorHistory.rankedColors(now: t0.addingTimeInterval(100), preferences: .default),
                                 [red, blue]),
              "常用色由所有组合按颜色聚合：red 4 次排第一")
    tb.expect(urColorArraysMatch(colorHistory.rankedColors(
        now: t0.addingTimeInterval(100),
        preferences: UsageRankingPreferences(mode: .recent, trendWindowDays: 30)), [blue, red]),
              "常用色按最近使用模式：blue 最近使用排第一")
    colorHistory.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4, at: t0.addingTimeInterval(10))
    tb.expect(urColorArraysMatch(colorHistory.rankedColors(now: t0.addingTimeInterval(100), preferences: .default),
                                 [red, blue]),
              "red 次数更高仍排第一")
    var sevenColors = UsageHistory()
    for index in 0..<7 {
        sevenColors.recordStyleUse(tool: .text,
                                   color: NSColor(srgbRed: CGFloat(index) / 10, green: 0.2, blue: 0.3, alpha: 1),
                                   lineWidth: 12, at: t0.addingTimeInterval(Double(index)))
    }
    tb.expectEqual(sevenColors.rankedColors(now: t0.addingTimeInterval(100)).count, 6, "常用色最多显示 6 个")
    tb.expectEqual(UsageHistory(rankings: ["style.rectangle": UsageRanking<StyleComboKey>()])
        .rankedStyleCombos(for: .rectangle, now: t0).count, 0, "空桶不保留记录")

    // MARK: 6) 使用历史持久化：快照编解码 / JSON 字段 / 坏数据

    tb.expectEqual(UsageHistoryStore.defaultPersistenceKey, "tShot.usageHistory.v1", "使用历史持久化键带版本")
    let snapshotData = UsageHistoryStore.snapshotData(history)
    tb.expect(snapshotData != nil, "使用历史可编码成快照")
    let reloaded = UsageHistoryStore.history(from: snapshotData)
    tb.expectEqual(reloaded, history, "使用历史快照编解码往返一致")
    let json = snapshotData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    tb.expectEqual(json?["version"] as? Int, 1, "使用历史快照 version = 1")
    let bucketJSON = json?["buckets"] as? [String: Any]
    tb.expect(bucketJSON?["style.rectangle"] != nil, "快照按 style.<tool> 桶存")
    let firstRecord = (bucketJSON?["style.rectangle"] as? [[String: Any]])?.first
    tb.expect(firstRecord?["r"] != nil && firstRecord?["g"] != nil && firstRecord?["b"] != nil
              && firstRecord?["a"] != nil, "记录存量化颜色 r/g/b/a")
    tb.expect(firstRecord?["size"] != nil && firstRecord?["count"] != nil
              && firstRecord?["lastUsedAt"] != nil && firstRecord?["uses"] != nil,
              "记录存 size / count / lastUsedAt / uses")
    tb.expectEqual(UsageHistoryStore.history(from: UsageHistoryStore.snapshotData(UsageHistory())).rankings.count,
                   0, "空历史往返仍为空")
    tb.expect(UsageHistoryStore.history(from: Data("not json".utf8)).rankings.isEmpty, "坏 JSON → 空历史")
    tb.expect(UsageHistoryStore.history(from: Data("{\"version\":99,\"buckets\":{}}".utf8)).rankings.isEmpty,
              "未知版本 → 空历史")

    let badSnapshot = "{\"version\":1,\"buckets\":{\"style.rectangle\":[{\"r\":2000,\"g\":-10,\"b\":500,\"a\":1000,\"size\":8,\"count\":2,\"lastUsedAt\":1000,\"uses\":[1000]},{\"r\":1,\"g\":1,\"b\":1,\"a\":1,\"size\":8,\"count\":0,\"lastUsedAt\":1000}]}}"
    let badDecoded = UsageHistoryStore.history(from: Data(badSnapshot.utf8))
    tb.expectEqual(badDecoded.rankings["style.rectangle"]?.entries.count, 1, "坏条目（count 0）跳过，好的保留")
    tb.expectEqual(badDecoded.rankings["style.rectangle"]?.entries.first?.key.color,
                   RGBAColor(red: 1000, green: 0, blue: 500, alpha: 1000), "坏颜色分量解码时夹取")
    tb.expectEqual(badDecoded.rankings["style.rectangle"]?.entries.first?.totalCount, 2, "保留下来的记录次数正确")

    // MARK: 7) 旧 ToolStyleStore 快照迁移（colorUsages 优先 / recentColors 兜底）

    let legacyUsageJSON = "{\"version\":1,\"colorUsages\":[{\"r\":0.9,\"g\":0.3,\"b\":0.1,\"a\":1,\"count\":3,\"lastUsedAt\":1800000100,\"uses\":[1800000000,1800000100]},{\"r\":0.1,\"g\":0.4,\"b\":0.9,\"a\":1,\"count\":1,\"lastUsedAt\":1800000200,\"uses\":[1800000200]},{\"r\":0.5,\"g\":0.5,\"b\":0.5,\"a\":1,\"count\":0,\"lastUsedAt\":1800000300}]}"
    let migratedUsage = UsageHistoryStore.migratedHistory(fromLegacyToolStyleData: Data(legacyUsageJSON.utf8))
    tb.expectEqual(migratedUsage.rankings[UsageHistory.legacyColorBucket]?.entries.count, 2,
                   "旧 colorUsages 迁移进 legacy.colors 占位桶（count 0 跳过）")
    tb.expectEqual(migratedUsage.rankings[UsageHistory.legacyColorBucket]?.entries.first?.key.sizeHalfSteps, -1,
                   "迁移条目用 size = -1 占位")
    let migratedColors = migratedUsage.rankedColors(now: Date(timeIntervalSince1970: 1_800_000_400), preferences: .default)
    tb.expectEqual(migratedColors.count, 2, "迁移后的颜色 2 条")
    tb.expect(migratedColors.first.map { urColorsMatch($0, orange) } ?? false,
              "迁移后按总次数排序：橙色（3 次）第一")
    tb.expect(migratedUsage.rankedStyleCombos(for: .rectangle, now: Date(timeIntervalSince1970: 1_800_000_400)).isEmpty,
              "占位桶不出现在任何工具的组合行")

    let legacyRecentJSON = "{\"version\":1,\"recentColors\":[{\"r\":0,\"g\":0,\"b\":1,\"a\":1},{\"r\":0.9,\"g\":0.3,\"b\":0.1,\"a\":1}]}"
    let migratedRecent = UsageHistoryStore.migratedHistory(fromLegacyToolStyleData: Data(legacyRecentJSON.utf8))
    tb.expectEqual(migratedRecent.rankings[UsageHistory.legacyColorBucket]?.entries.map(\.totalCount), [1, 1],
                   "旧 recentColors 迁移 count = 1")
    let migratedRecentColors = migratedRecent.rankedColors(
        now: Date(timeIntervalSince1970: 3_000_000_000),
        preferences: UsageRankingPreferences(mode: .recent, trendWindowDays: 30))
    tb.expect(migratedRecentColors.first.map { urColorsMatch($0, blue) } ?? false,
              "迁移保留旧「最新在前」顺序")

    let bothLegacyJSON = "{\"version\":1,\"colorUsages\":[{\"r\":0.9,\"g\":0.3,\"b\":0.1,\"a\":1,\"count\":2,\"lastUsedAt\":1800000100}],\"recentColors\":[{\"r\":0.1,\"g\":0.4,\"b\":0.9,\"a\":1}]}"
    let migratedBoth = UsageHistoryStore.migratedHistory(fromLegacyToolStyleData: Data(bothLegacyJSON.utf8))
    tb.expectEqual(migratedBoth.rankings[UsageHistory.legacyColorBucket]?.entries.map(\.totalCount), [2],
                   "colorUsages 与 recentColors 同时存在时优先 colorUsages")
    tb.expect(UsageHistoryStore.migratedHistory(fromLegacyToolStyleData: nil).rankings.isEmpty,
              "无旧数据 → 空历史")
    tb.expect(UsageHistoryStore.migratedHistory(fromLegacyToolStyleData: Data("{}".utf8)).rankings.isEmpty,
              "旧快照没有颜色字段 → 空历史")

    let suiteName = "tShot.tests.usageRanking.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let historyKey = "tShot.tests.usageHistory"
        let legacyStyleKey = "tShot.tests.legacyStyle"
        UsageHistoryStore.clearPersistence(defaults: defaults, key: historyKey)
        defaults.set(Data(legacyUsageJSON.utf8), forKey: legacyStyleKey)
        let loadedFromLegacy = UsageHistoryStore.load(defaults: defaults, key: historyKey,
                                                      legacyToolStyleKey: legacyStyleKey)
        tb.expectEqual(loadedFromLegacy.rankings[UsageHistory.legacyColorBucket]?.entries.count, 2,
                       "新键缺失时 load 从旧 ToolStyleStore 快照迁移")
        tb.expect(UsageHistoryStore.load(defaults: defaults, key: historyKey,
                                         legacyToolStyleKey: legacyStyleKey).rankings.count == 1,
                  "load 迁移结果走同一套解析")
        UsageHistoryStore.recordStyleUse(tool: .rectangle, color: red, lineWidth: 4,
                                         at: t0, defaults: defaults, key: historyKey,
                                         legacyToolStyleKey: legacyStyleKey)
        let afterRecord = UsageHistoryStore.load(defaults: defaults, key: historyKey,
                                                 legacyToolStyleKey: legacyStyleKey)
        tb.expect(afterRecord.rankings["style.rectangle"] != nil, "recordStyleUse 写入新快照的样式桶")
        tb.expect(afterRecord.rankings[UsageHistory.legacyColorBucket] != nil, "迁移的旧颜色仍保留在新快照里")
        tb.expectEqual(afterRecord.rankedStyleCombos(for: .rectangle, now: t0.addingTimeInterval(10)),
                       [StyleComboKey(color: red, lineWidth: 4)], "写入后组合排行可读")
        // 新键存在但内容损坏 → 回退空，不再去迁移旧快照
        defaults.set(Data("broken".utf8), forKey: historyKey)
        tb.expect(UsageHistoryStore.load(defaults: defaults, key: historyKey,
                                         legacyToolStyleKey: legacyStyleKey).rankings.isEmpty,
                  "新键损坏 → 空历史（不回退旧快照）")
        UsageHistoryStore.clearPersistence(defaults: defaults, key: historyKey)
        tb.expect(defaults.data(forKey: historyKey) == nil, "clearPersistence 清掉新快照")
    } else {
        tb.expect(false, "无法创建测试用 UserDefaults suite")
    }

    // MARK: 8) 排序偏好（UsageRankingPreferencesStore）：默认 / 档位 / 往返 / 旧键兼容 / 回退

    tb.expectEqual(UsageRankingPreferencesStore.defaultPersistenceKey, "tShot.usageRankingPreferences.v1",
                   "排序偏好持久化键")
    tb.expectEqual(UsageRankingPreferencesStore.legacyPersistenceKey, "tShot.colorRankingPreferences.v1",
                   "旧颜色排序偏好键（只读兼容）")
    tb.expectEqual(UsageRankingPreferences.default,
                   UsageRankingPreferences(mode: .frequent, trendWindowDays: 30), "默认偏好：常用优先 + 30 天")
    tb.expectEqual(UsageRankingPreferences.trendWindowOptions, [7, 14, 30, 90],
                   "趋势窗口档位：7 / 14 / 30 / 90 天")
    tb.expectEqual(UsageRankingPreferences(mode: .trend, trendWindowDays: 45).trendWindowDays, 30,
                   "非预设窗口回退 30 天")
    tb.expectEqual(UsageRankingMode.allCases, [.frequent, .recent, .trend], "排序模式枚举顺序：常用 / 最近 / 趋势")

    let prefSuiteName = "tShot.tests.usageRankingPrefs.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: prefSuiteName) {
        defer { defaults.removePersistentDomain(forName: prefSuiteName) }
        let prefKey = "tShot.tests.usagePrefs"
        let legacyPrefKey = "tShot.tests.legacyPrefs"
        UsageRankingPreferencesStore.clearPersistence(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey)
        tb.expectEqual(UsageRankingPreferencesStore.load(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey),
                       .default, "偏好缺失 → 默认")
        let trendPrefs = UsageRankingPreferences(mode: .trend, trendWindowDays: 90)
        UsageRankingPreferencesStore.save(trendPrefs, defaults: defaults, key: prefKey)
        tb.expectEqual(UsageRankingPreferencesStore.load(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey),
                       trendPrefs, "偏好往返一致")
        let prefData = UsageRankingPreferencesStore.snapshotData(trendPrefs)
        tb.expect(prefData != nil, "偏好快照可编码")
        tb.expectEqual(prefData.flatMap { UsageRankingPreferencesStore.preferences(from: $0) }, trendPrefs,
                       "偏好快照编解码往返")
        tb.expectEqual(UsageRankingPreferencesStore.preferences(from: Data("not json".utf8)), .default,
                       "坏 JSON 回退默认")
        tb.expectEqual(UsageRankingPreferencesStore.preferences(
            from: Data("{\"version\":1,\"mode\":\"weird\",\"trendWindowDays\":14}".utf8)),
            UsageRankingPreferences(mode: .frequent, trendWindowDays: 14),
            "未知模式回退常用优先（窗口保留 14 天）")
        tb.expectEqual(UsageRankingPreferencesStore.preferences(
            from: Data("{\"version\":99,\"mode\":\"recent\",\"trendWindowDays\":7}".utf8)), .default,
            "未知版本回退默认")
        tb.expectEqual(UsageRankingPreferencesStore.preferences(from: Data("{\"version\":1}".utf8)), .default,
                       "缺字段回退默认")

        // 旧键兼容：新键缺失时读旧「色盘常用色排序」偏好；保存后写新键
        UsageRankingPreferencesStore.clearPersistence(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey)
        let legacyPrefs = UsageRankingPreferences(mode: .recent, trendWindowDays: 14)
        if let legacyData = UsageRankingPreferencesStore.snapshotData(legacyPrefs) {
            defaults.set(legacyData, forKey: legacyPrefKey)
        }
        tb.expectEqual(UsageRankingPreferencesStore.load(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey),
                       legacyPrefs, "新键缺失时兼容读旧键偏好")
        UsageRankingPreferencesStore.clearPersistence(defaults: defaults, key: prefKey, legacyKey: legacyPrefKey)
        tb.expect(defaults.data(forKey: prefKey) == nil && defaults.data(forKey: legacyPrefKey) == nil,
                  "清除偏好同时清掉新旧键")
    } else {
        tb.expect(false, "无法创建偏好测试用 UserDefaults suite")
    }

    if tb.failures == 0 {
        print("✅ 使用习惯排行  \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 使用习惯排行  \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
