import Foundation

// 配置健壮性单测：OCROptionsStore / RecordingOptionsStore / ShelfStore(maxCount)
// 都改成版本化 JSON 快照 —— 损坏 / 未知版本 / 缺失 / 越界值都要安全回退，老裸 key 能迁移
private var cfgFailures = 0
private var cfgChecks = 0

private func cfgExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    cfgChecks += 1
    if !condition {
        cfgFailures += 1
        print("  ✗ ConfigRobustnessTests.swift:\(line)  \(message)")
    }
}

private func cfgExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    cfgExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runConfigRobustnessTests() -> Int {
    cfgFailures = 0
    cfgChecks = 0

    let suiteName = "tShot.tests.configRobustness"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 1) OCROptionsStore：版本化快照 + 损坏回退 + 老 key 迁移
    // ============================================================

    cfgExpectEqual(OCROptionsStore.currentSnapshotVersion, 1, "OCR 快照版本 = 1")
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "全新 → 默认精确档")

    // 写的是版本化 JSON 快照
    OCROptionsStore.save(.fast, defaults: defaults)
    cfgExpect(defaults.data(forKey: OCROptionsStore.persistenceKey) != nil, "写的是 JSON Data 快照")
    if let data = defaults.data(forKey: OCROptionsStore.persistenceKey),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        cfgExpectEqual(json["version"] as? Int, 1, "OCR 快照带 version = 1")
        cfgExpectEqual(json["level"] as? String, "fast", "OCR 快照存稳定字符串")
    } else {
        cfgExpect(false, "OCR 快照应是 JSON 对象")
    }
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .fast, "存快速 → 读回快速")
    cfgExpect(defaults.object(forKey: OCROptionsStore.legacyLevelKey) == nil, "保存后清掉老裸 key")

    // 损坏快照 → 回退默认（不崩）
    defaults.set(Data("{not json".utf8), forKey: OCROptionsStore.persistenceKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "OCR 快照损坏 → 回退默认")
    cfgExpect(OCROptionsStore.level(fromSnapshot: Data("{not json".utf8)) == nil, "损坏快照解析 → nil")

    // 未知版本 → 回退默认
    defaults.set(Data(#"{"version":7,"level":"fast"}"#.utf8), forKey: OCROptionsStore.persistenceKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "OCR 未知版本 → 回退默认")
    cfgExpect(OCROptionsStore.level(fromSnapshot: Data(#"{"version":7,"level":"fast"}"#.utf8)) == nil,
              "未知版本解析 → nil")

    // 版本对但值是莫名其妙的字符串 → 回退默认
    defaults.set(Data(#"{"version":1,"level":"turbo"}"#.utf8), forKey: OCROptionsStore.persistenceKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "OCR 未知档位值 → 回退默认")

    // 少字段的快照 → 回退默认（不崩）
    defaults.set(Data(#"{"version":1}"#.utf8), forKey: OCROptionsStore.persistenceKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "OCR 缺字段 → 回退默认")

    // 老裸 key（迁移兜底）：没有快照时能用
    defaults.removeObject(forKey: OCROptionsStore.persistenceKey)
    defaults.set("fast", forKey: OCROptionsStore.legacyLevelKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .fast, "老裸 key fast → 迁移读成快速")
    defaults.set("turbo", forKey: OCROptionsStore.legacyLevelKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "老裸 key 脏值 → 回退默认")

    // 快照优先于老 key
    OCROptionsStore.save(.accurate, defaults: defaults)
    defaults.set("fast", forKey: OCROptionsStore.legacyLevelKey)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "快照优先于老裸 key")

    // 清除持久化（快照 + 老 key 一起清）
    OCROptionsStore.clearPersistence(defaults: defaults)
    cfgExpectEqual(OCROptionsStore.load(defaults: defaults), .accurate, "清除后 → 默认精确档")
    cfgExpect(defaults.object(forKey: OCROptionsStore.legacyLevelKey) == nil, "清除时也清老裸 key")

    // options() 跟随精度、其余字段不动
    OCROptionsStore.save(.fast, defaults: defaults)
    let ocrOptions = OCROptionsStore.options(defaults: defaults)
    cfgExpectEqual(ocrOptions.level, .fast, "options 精度跟保存的走")
    cfgExpectEqual(ocrOptions.languages, OCROptions.default.languages, "options 其它字段不变")
    OCROptionsStore.clearPersistence(defaults: defaults)

    // ============================================================
    // MARK: - 2) RecordingOptionsStore：版本化快照 + 回退 + 越界夹取 + 迁移
    // ============================================================

    cfgExpectEqual(RecordingOptionsStore.currentSnapshotVersion, 1, "录屏快照版本 = 1")
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), RecordingOptions.default, "全新 → 默认录屏选项")

    var options = RecordingOptions.default
    options.frameRate = 30
    options.showsCursor = false
    options.capturesSystemAudio = true
    options.quality = .hd
    options.countdownSeconds = 3
    RecordingOptionsStore.save(options, defaults: defaults)
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), options, "存全部字段 → 原样读回")

    if let data = defaults.data(forKey: RecordingOptionsStore.persistenceKey),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        cfgExpectEqual(json["version"] as? Int, 1, "录屏快照带 version = 1")
        cfgExpectEqual(json["quality"] as? String, "hd", "录屏快照存质量稳定键")
    } else {
        cfgExpect(false, "录屏快照应是 JSON 对象")
    }
    for key in RecordingOptionsStore.LegacyKey.all {
        cfgExpect(defaults.object(forKey: key) == nil, "保存后清掉老裸 key \(key)")
    }

    // 损坏快照 → 回退默认
    defaults.set(Data("<<<garbage>>>".utf8), forKey: RecordingOptionsStore.persistenceKey)
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), RecordingOptions.default, "录屏快照损坏 → 回退默认")
    cfgExpect(RecordingOptionsStore.options(fromSnapshot: Data("<<<garbage>>>".utf8)) == nil, "损坏快照解析 → nil")

    // 未知版本 → 回退默认
    let futureSnapshot = Data(#"{"version":42,"frameRate":60,"showsCursor":false,"quality":"sd","countdownSeconds":5,"capturesSystemAudio":true}"#.utf8)
    defaults.set(futureSnapshot, forKey: RecordingOptionsStore.persistenceKey)
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), RecordingOptions.default, "录屏未知版本 → 回退默认")
    cfgExpect(RecordingOptionsStore.options(fromSnapshot: futureSnapshot) == nil, "未知版本解析 → nil")

    // 单个字段不认（质量写成未知值）→ 只丢那个字段，其余保留
    let badQuality = Data(#"{"version":1,"frameRate":24,"showsCursor":false,"quality":"super8","countdownSeconds":5,"capturesSystemAudio":true}"#.utf8)
    defaults.set(badQuality, forKey: RecordingOptionsStore.persistenceKey)
    let restored = RecordingOptionsStore.load(defaults: defaults)
    cfgExpectEqual(restored.frameRate, 24, "质量未知时其余字段保留（帧率 24）")
    cfgExpectEqual(restored.quality, RecordingOptions.default.quality, "未知质量 → 回退默认质量")
    cfgExpectEqual(restored.countdownSeconds, 5, "倒计时保留")
    cfgExpectEqual(restored.showsCursor, false, "光标开关保留")
    cfgExpectEqual(restored.capturesSystemAudio, true, "系统声音开关保留")

    // 越界值 → 夹回合法范围（帧率 1...60、倒计时 0...60）
    let outOfRange = Data(#"{"version":1,"frameRate":999,"showsCursor":true,"quality":"ultra","countdownSeconds":-8,"capturesSystemAudio":false}"#.utf8)
    defaults.set(outOfRange, forKey: RecordingOptionsStore.persistenceKey)
    let clamped = RecordingOptionsStore.load(defaults: defaults)
    cfgExpectEqual(clamped.frameRate, RecordingGeometry.maxFrameRate, "帧率 999 → 夹到上限")
    cfgExpectEqual(clamped.countdownSeconds, 0, "倒计时 -8 → 夹到 0")

    let negativeRate = Data(#"{"version":1,"frameRate":-5,"showsCursor":true,"quality":"ultra","countdownSeconds":600,"capturesSystemAudio":false}"#.utf8)
    defaults.set(negativeRate, forKey: RecordingOptionsStore.persistenceKey)
    let clamped2 = RecordingOptionsStore.load(defaults: defaults)
    cfgExpectEqual(clamped2.frameRate, RecordingGeometry.minFrameRate, "帧率 -5 → 夹到下限")
    cfgExpectEqual(clamped2.countdownSeconds, RecordingOptionsStore.maxCountdownSeconds, "倒计时 600 → 夹到上限")

    // 少字段（缺很多）→ 回退默认（解码失败不崩）
    defaults.set(Data(#"{"version":1,"frameRate":30}"#.utf8), forKey: RecordingOptionsStore.persistenceKey)
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), RecordingOptions.default, "缺字段快照 → 回退默认")

    // normalized() 纯函数
    var messy = RecordingOptions.default
    messy.frameRate = 999
    messy.countdownSeconds = 999
    let normalized = RecordingOptionsStore.normalized(messy)
    cfgExpectEqual(normalized.frameRate, RecordingGeometry.maxFrameRate, "normalized 夹帧率")
    cfgExpectEqual(normalized.countdownSeconds, RecordingOptionsStore.maxCountdownSeconds, "normalized 夹倒计时")

    // 老裸 key 迁移（没有快照时）
    RecordingOptionsStore.clearPersistence(defaults: defaults)
    defaults.set(24, forKey: RecordingOptionsStore.LegacyKey.frameRate)
    defaults.set(false, forKey: RecordingOptionsStore.LegacyKey.showsCursor)
    defaults.set("sd", forKey: RecordingOptionsStore.LegacyKey.quality)
    defaults.set(5, forKey: RecordingOptionsStore.LegacyKey.countdownSeconds)
    defaults.set(true, forKey: RecordingOptionsStore.LegacyKey.capturesSystemAudio)
    let migrated = RecordingOptionsStore.load(defaults: defaults)
    cfgExpectEqual(migrated.frameRate, 24, "老 key 帧率迁移")
    cfgExpectEqual(migrated.showsCursor, false, "老 key 光标迁移")
    cfgExpectEqual(migrated.quality, .sd, "老 key 质量迁移")
    cfgExpectEqual(migrated.countdownSeconds, 5, "老 key 倒计时迁移")
    cfgExpectEqual(migrated.capturesSystemAudio, true, "老 key 系统声音迁移")

    // 老 key 脏值：帧率越界 / 质量未知 → 夹取 + 回退，不崩
    RecordingOptionsStore.clearPersistence(defaults: defaults)
    defaults.set(999, forKey: RecordingOptionsStore.LegacyKey.frameRate)
    defaults.set("super8", forKey: RecordingOptionsStore.LegacyKey.quality)
    let messyLegacy = RecordingOptionsStore.load(defaults: defaults)
    cfgExpectEqual(messyLegacy.frameRate, RecordingGeometry.maxFrameRate, "老 key 帧率越界 → 夹取")
    cfgExpectEqual(messyLegacy.quality, RecordingOptions.default.quality, "老 key 质量未知 → 回退默认")

    // 老 key 全无 → 默认
    RecordingOptionsStore.clearPersistence(defaults: defaults)
    cfgExpectEqual(RecordingOptionsStore.load(defaults: defaults), RecordingOptions.default, "清除后 → 默认录屏选项")

    // ============================================================
    // MARK: - 3) ShelfStore maxCount：版本化快照 + 回退 + 迁移
    // ============================================================

    cfgExpectEqual(ShelfStore.currentSnapshotVersion, 1, "暂存设置快照版本 = 1")
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.defaultMaxCount, "全新 → 默认 10 张")

    ShelfStore.saveMaxCount(25, defaults: defaults)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 25, "存 25 → 读回 25")
    if let data = defaults.data(forKey: ShelfStore.settingsKey),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        cfgExpectEqual(json["version"] as? Int, 1, "暂存设置快照带 version = 1")
        cfgExpectEqual(json["maxCount"] as? Int, 25, "暂存设置快照存 maxCount")
    } else {
        cfgExpect(false, "暂存设置快照应是 JSON 对象")
    }
    cfgExpect(defaults.object(forKey: ShelfStore.maxCountKey) == nil, "保存后清掉老裸 key")

    // 越界值 → 夹取（存储路径与不存储路径都要夹）
    ShelfStore.saveMaxCount(999, defaults: defaults)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.maxMaxCount, "存 999 → 读回夹到 30")
    ShelfStore.saveMaxCount(-7, defaults: defaults)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.minMaxCount, "存 -7 → 读回夹到 1")

    // 手写越界快照（绕过 save 的夹取）
    defaults.set(Data(#"{"version":1,"maxCount":500}"#.utf8), forKey: ShelfStore.settingsKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.maxMaxCount, "越界快照 → 读回夹到 30")
    defaults.set(Data(#"{"version":1,"maxCount":0}"#.utf8), forKey: ShelfStore.settingsKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.minMaxCount, "0 的快照 → 读回夹到 1")

    // 损坏快照 → 回退默认
    defaults.set(Data("not json".utf8), forKey: ShelfStore.settingsKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.defaultMaxCount, "暂存快照损坏 → 回退默认 10")
    cfgExpect(ShelfStore.maxCount(fromSnapshot: Data("not json".utf8)) == nil, "损坏快照解析 → nil")

    // 未知版本 → 回退默认
    defaults.set(Data(#"{"version":9,"maxCount":20}"#.utf8), forKey: ShelfStore.settingsKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.defaultMaxCount, "暂存未知版本 → 回退默认")
    cfgExpect(ShelfStore.maxCount(fromSnapshot: Data(#"{"version":9,"maxCount":20}"#.utf8)) == nil,
              "未知版本解析 → nil")

    // 非 Data 类型（被写成字符串/数字）→ 回退默认
    defaults.set("twenty", forKey: ShelfStore.settingsKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.defaultMaxCount, "快照类型不对 → 回退默认")

    // 老裸 Int key 迁移（没有快照时）
    defaults.removeObject(forKey: ShelfStore.settingsKey)
    defaults.set(7, forKey: ShelfStore.maxCountKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 7, "老裸 key 7 → 迁移读成 7 张")
    defaults.set(999, forKey: ShelfStore.maxCountKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.maxMaxCount, "老裸 key 越界 → 夹到 30")
    defaults.set("seven", forKey: ShelfStore.maxCountKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), ShelfStore.defaultMaxCount, "老裸 key 类型不对 → 回退默认")

    // 快照优先于老裸 key
    ShelfStore.saveMaxCount(12, defaults: defaults)
    defaults.set(3, forKey: ShelfStore.maxCountKey)
    cfgExpectEqual(ShelfStore.loadMaxCount(defaults: defaults), 12, "快照优先于老裸 key")

    // snapshotData / maxCount(fromSnapshot:) 纯函数往返
    guard let data = ShelfStore.snapshotData(maxCount: 18) else {
        cfgExpect(false, "snapshotData 应能编码")
        return cfgFailures
    }
    cfgExpectEqual(ShelfStore.maxCount(fromSnapshot: data), 18, "快照往返 18")
    if let clampedData = ShelfStore.snapshotData(maxCount: 999) {
        cfgExpectEqual(ShelfStore.maxCount(fromSnapshot: clampedData), ShelfStore.maxMaxCount, "快照编码时就夹取")
    }

    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 5) CaptureDelay（延时截图：版本化快照 + 损坏回退）
    // ============================================================

    let cdSuite = "tShot.tests.captureDelay"
    let cdDefaults = UserDefaults(suiteName: cdSuite)!
    cdDefaults.removePersistentDomain(forName: cdSuite)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .off, "延时截图默认关闭")
    CaptureDelay.save(.three, defaults: cdDefaults)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .three, "保存 3 秒 → 读回 3 秒")
    CaptureDelay.save(.ten, defaults: cdDefaults)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .ten, "保存 10 秒 → 读回 10 秒")
    cdDefaults.set(Data("broken".utf8), forKey: CaptureDelay.persistenceKey)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .off, "损坏快照 → 回退关闭")
    cdDefaults.set(Data("{\"version\":1,\"seconds\":7}".utf8), forKey: CaptureDelay.persistenceKey)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .off, "非法秒数 → 回退关闭")
    cdDefaults.set(Data("{\"version\":99,\"seconds\":5}".utf8), forKey: CaptureDelay.persistenceKey)
    cfgExpectEqual(CaptureDelay.load(defaults: cdDefaults), .off, "未知版本 → 回退关闭")
    cfgExpectEqual(CaptureDelay.allCases.map(\.seconds), [0, 3, 5, 10], "可选档位 0/3/5/10 秒")
    cdDefaults.removePersistentDomain(forName: cdSuite)

    // ============================================================
    // MARK: - 6) LastCaptureSelectionStore（重复上次选区）
    // ============================================================

    let lsSuite = "tShot.tests.lastSelection"
    let lsDefaults = UserDefaults(suiteName: lsSuite)!
    lsDefaults.removePersistentDomain(forName: lsSuite)
    cfgExpect(LastCaptureSelectionStore.load(defaults: lsDefaults) == nil, "没有记录 → nil")
    let savedRect = CGRect(x: 10, y: 20, width: 300, height: 200)
    LastCaptureSelectionStore.save(displayID: 3, rect: savedRect, defaults: lsDefaults)
    let loadedSelection = LastCaptureSelectionStore.load(defaults: lsDefaults)
    cfgExpectEqual(loadedSelection?.displayID, 3, "displayID 原样保存")
    cfgExpectEqual(loadedSelection?.rect, savedRect, "选区矩形原样保存")
    LastCaptureSelectionStore.save(displayID: 3, rect: CGRect(x: 0, y: 0, width: 1, height: 1), defaults: lsDefaults)
    cfgExpectEqual(LastCaptureSelectionStore.load(defaults: lsDefaults)?.rect, savedRect, "太小的选区不覆盖旧记录")
    lsDefaults.set(Data("not json".utf8), forKey: LastCaptureSelectionStore.persistenceKey)
    cfgExpect(LastCaptureSelectionStore.load(defaults: lsDefaults) == nil, "损坏记录 → nil")
    LastCaptureSelectionStore.clear(defaults: lsDefaults)
    cfgExpect(LastCaptureSelectionStore.load(defaults: lsDefaults) == nil, "清空后 nil")
    lsDefaults.removePersistentDomain(forName: lsSuite)

    if cfgFailures == 0 {
        print("✅ 配置健壮性 \(cfgChecks) 项断言全部通过")
    } else {
        print("❌ 配置健壮性 \(cfgFailures)/\(cfgChecks) 项断言失败")
    }
    return cfgFailures
}
