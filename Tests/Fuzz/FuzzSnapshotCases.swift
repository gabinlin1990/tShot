import Foundation
import CoreGraphics

// 版本化快照（`VersionedSnapshotStore` + 各 store）的随机 fuzz。
// 契约（AGENTS.md / VersionedSnapshotStore）：缺失、损坏、随机字节、截断的 JSON、未知版本号、
// 越界数值一律回退默认，**绝不崩**，也绝不把脏数据读成「看着合理」的值。

/// fuzz 用的样板快照：字段类型混合（字符串 / 整数 / 布尔 / 浮点 / 可选），覆盖常见形状
private struct FuzzSampleSnapshot: Codable, VersionedSnapshot, Equatable {
    static let currentVersion = 2
    var version: Int
    var name: String
    var count: Int
    var flag: Bool
    var ratio: Double
    var extra: String?
}

enum FuzzSnapshotCases {
    static let all: [FuzzCase] = [
        randomBytes, truncated, versionEnvelope, storeGarbage, storeMutated
    ]

    // MARK: - 1) 随机字节

    /// 契约：随便什么字节进去都只能是「解出来」或「nil」，不能崩。
    /// 这里随机字节几乎不可能正好是合法 JSON，所以直接断言 nil。
    private static let randomBytes = FuzzCase(
        name: "snapshot.randomBytes",
        summary: "VersionedSnapshotStore.decode：随机字节 / 空 Data / 半截 UTF-8 一律 nil"
    ) { rng, report in
        let data = rng.bytes(rng.int(0...96))
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: data) == nil,
                      "随机字节不该解出快照：\(data.map { String(format: "%02x", $0) }.joined())")
        // 随机可打印字符（更接近「手工改坏的 JSON」）
        let text = String((0..<rng.int(0...64)).map { _ in Character(UnicodeScalar(UInt8(rng.int(32...126)))) })
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data(text.utf8)) == nil,
                      "随机可打印文本不该解出快照：「\(text)」")
        // 空 / nil
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data()) == nil, "空 Data 应 nil")
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: nil) == nil, "nil Data 应 nil")
    }

    // MARK: - 2) 合法 JSON 的每一种截断

    /// 契约：截断（丢尾巴）后的快照必须是 nil —— 半份配置不能当成完整配置读进来。
    private static let truncated = FuzzCase(
        name: "snapshot.truncated",
        summary: "VersionedSnapshotStore.decode：合法快照的每个前缀截断都必须是 nil"
    ) { rng, report in
        let snapshot = FuzzSampleSnapshot(
            version: FuzzSampleSnapshot.currentVersion,
            name: String((0..<rng.int(0...24)).map { _ in Character(UnicodeScalar(UInt8(rng.int(97...122)))) }),
            count: rng.int(-100_000...100_000),
            flag: rng.bool(),
            ratio: rng.double(-1e6...1e6),
            extra: rng.bool() ? "备注" : nil)
        guard let data = VersionedSnapshotStore.encode(snapshot) else {
            report.expect(false, "合法快照应能编码：\(snapshot)")
            return
        }
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: data) == snapshot,
                      "编码 → 解码往返应一致")
        // 逐个前缀截断（踩一遍所有可能的「断在奇怪的地方」）
        for length in 0..<data.count {
            let prefix = data.prefix(length)
            report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data(prefix)) == nil,
                          "截断到 \(length)/\(data.count) 字节仍被当成有效快照")
        }
        // 也有尾部多一截「垃圾」的情况：**非空白**垃圾必须拒（口径见 VersionedSnapshotStore.decode）；
        // 尾随空白（空格 / 制表 / 换行）是合法 JSON，必须仍解出同一份快照
        // —— 换 seed `12345` 时第 176 次迭代撞到的正是这里（垃圾恰好是一个 0x09 制表符），不是解码器的漏洞。
        var extended = data
        let garbage = rng.bytes(rng.int(1...8))
        extended.append(garbage)
        let garbageIsWhitespace = garbage.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        if garbageIsWhitespace {
            report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: extended) == snapshot,
                          "尾部只有空白仍是合法 JSON，应解出同一份快照")
        } else {
            report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: extended) == nil,
                          "尾部带非空白垃圾字节不该被当成有效快照：\(garbage.map { String(format: "%02x", $0) }.joined())")
        }
    }

    // MARK: - 3) version 信封

    /// 契约：只有 version == currentVersion 才认；其它值（0 / 负数 / 超大 / 字符串 / 布尔 / null）一律 nil。
    private static let versionEnvelope = FuzzCase(
        name: "snapshot.versionEnvelope",
        summary: "VersionedSnapshotStore.decode：version 不等于当前版本一律 nil（含溢出值、字符串、布尔、null）"
    ) { rng, report in
        let hostileVersions = ["0", "1", "3", "-1", "-2", "2147483648", "9223372036854775807",
                               "-9223372036854775808", "1e300", "1e-300", "0.5", "\"2\"", "\"\"",
                               "true", "false", "null", "[]", "{}"]
        let json = """
        {"version": \(rng.pick(hostileVersions)), "name": "x", "count": 1, "flag": true, "ratio": 0.5}
        """
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data(json.utf8)) == nil,
                      "未知版本号不该解出快照：\(json)")
        // 当前版本号必须能解出来（正对照，防止上面变成「什么都 nil」还自认为通过）
        let good = """
        {"version": \(FuzzSampleSnapshot.currentVersion), "name": "x", "count": 1, "flag": true, "ratio": 0.5}
        """
        let decoded = VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data(good.utf8))
        report.expect(decoded?.version == FuzzSampleSnapshot.currentVersion,
                      "当前版本号应正常解出：\(String(describing: decoded))")
        // 少了 version 字段 → nil
        let noVersion = #"{"name":"x","count":1,"flag":true,"ratio":0.5}"#
        report.expect(VersionedSnapshotStore.decode(FuzzSampleSnapshot.self, from: Data(noVersion.utf8)) == nil,
                      "缺 version 字段应 nil")
    }

    // MARK: - 4) 各 store 读脏数据 → 回退默认

    /// 一个 store 探针：往它的 key 写脏数据后，读回来的结果是否跟「干净 suite」一模一样
    private struct StoreProbe {
        let name: String
        let key: String
        /// 读出来的完整状态（用 `String(describing:)` 做无损比较，字段全在里面）
        let read: (UserDefaults) -> String
    }

    private static let storeProbes: [StoreProbe] = [
        StoreProbe(name: "OutputPreferencesStore", key: OutputPreferencesStore.defaultPersistenceKey) {
            String(describing: OutputPreferencesStore.load(defaults: $0))
        },
        StoreProbe(name: "RecordingOutputPreferencesStore", key: RecordingOutputPreferencesStore.defaultPersistenceKey) {
            String(describing: RecordingOutputPreferencesStore.load(defaults: $0))
        },
        StoreProbe(name: "ToolStyleStore", key: ToolStyleStore.defaultPersistenceKey) {
            String(describing: ToolStyleStore(persistingTo: $0))
        },
        StoreProbe(name: "SelectionShortcuts", key: SelectionShortcuts.defaultPersistenceKey) {
            let configuration = SelectionShortcuts.load(defaults: $0)
            return SelectionShortcuts.allCommands.map { "\($0)=\(configuration.displayString(for: $0))" }
                .joined(separator: ",")
        },
        StoreProbe(name: "OCROptionsStore", key: OCROptionsStore.persistenceKey) {
            "\(OCROptionsStore.load(defaults: $0))|\(OCROptionsStore.loadLanguages(defaults: $0))"
        },
        StoreProbe(name: "RecordingOptionsStore", key: RecordingOptionsStore.persistenceKey) {
            String(describing: RecordingOptionsStore.load(defaults: $0))
        },
        StoreProbe(name: "ShelfStore", key: ShelfStore.settingsKey) {
            "\(ShelfStore.loadMaxCount(defaults: $0))|\(ShelfStore.loadSourceBudgetBytes(defaults: $0))"
        },
        StoreProbe(name: "RecentColorStore", key: RecentColorStore.defaultPersistenceKey) {
            String(describing: RecentColorStore.load(defaults: $0))
        },
        StoreProbe(name: "CaptureDelay", key: CaptureDelay.persistenceKey) {
            String(describing: CaptureDelay.load(defaults: $0))
        },
        StoreProbe(name: "PinOpacity", key: PinOpacity.defaultsKey) {
            String(describing: PinOpacity.load(from: $0))
        },
        StoreProbe(name: "ColorCopyFormatStore", key: ColorCopyFormatStore.defaultPersistenceKey) {
            String(describing: ColorCopyFormatStore.load(defaults: $0))
        },
        StoreProbe(name: "UpdatePreferencesStore", key: UpdatePreferencesStore.persistenceKey) {
            String(describing: UpdatePreferencesStore.load(defaults: $0))
        },
        StoreProbe(name: "RecordingPreviewPreferencesStore", key: RecordingPreviewPreferencesStore.persistenceKey) {
            String(describing: RecordingPreviewPreferencesStore.load(defaults: $0))
        },
        StoreProbe(name: "PermissionResumePreferencesStore", key: PermissionResumePreferencesStore.persistenceKey) {
            String(describing: PermissionResumePreferencesStore.load(defaults: $0))
        },
        StoreProbe(name: "LastCaptureSelectionStore", key: LastCaptureSelectionStore.persistenceKey) {
            String(describing: LastCaptureSelectionStore.load(defaults: $0))
        }
    ]

    /// 契约：任何 store 在「随机字节 / 随机 JSON / 类型不对的值 / 旧版本号」下都必须回退到默认值。
    private static let storeGarbage = FuzzCase(
        name: "snapshot.storeGarbage",
        summary: "15 个 store 的 load：随机字节 / 随机 JSON / 错类型值 / 未知版本一律回退默认"
    ) { rng, report in
        for probe in storeProbes {
            let suiteName = "tShot.fuzz.storeGarbage.\(probe.name)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                report.expect(false, "创建 suite 失败：\(suiteName)")
                continue
            }
            defaults.removePersistentDomain(forName: suiteName)
            let clean = probe.read(defaults)

            // ① 随机字节
            defaults.set(rng.bytes(rng.int(0...64)), forKey: probe.key)
            report.expect(probe.read(defaults) == clean,
                          "\(probe.name) 读到随机字节后没回退默认：\(probe.read(defaults)) vs \(clean)")

            // ② 随机 JSON（键名乱写 + 版本号乱写）
            var object: [String: Any] = [:]
            for _ in 0..<rng.int(0...4) {
                let key = rng.pick(["version", "v", "bindings", "styles", "colors", "frameRate", "maxCount",
                                    "confirmAction", "level", "languages", "unknown", ""])
                object[key] = rng.mutationValue()
            }
            if rng.chance(0.5) { object["version"] = rng.pick([0, 1, 2, 99, -1, Int.max]) }
            if let data = try? JSONSerialization.data(withJSONObject: object) {
                defaults.set(data, forKey: probe.key)
                let loaded = probe.read(defaults)
                // 版本号不是 1 的随机 JSON 一定不能被当成有效配置（否则会把半份脏配置读进来）
                if let version = object["version"] as? Int, version != 1 {
                    report.expect(loaded == clean,
                                  "\(probe.name) 在 version=\(version) 的脏 JSON 下没回退默认：\(loaded) vs \(clean)")
                }
            }

            // ③ 类型完全不对的值（字符串 / 整数 / 数组）
            let wrongType: Any = rng.pick([rng.string(), rng.int(-5...5), [1, 2, 3] as [Any], true] as [Any])
            defaults.set(wrongType, forKey: probe.key)
            report.expect(probe.read(defaults) == clean,
                          "\(probe.name) 在错类型值 \(wrongType) 下没回退默认：\(probe.read(defaults)) vs \(clean)")

            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    // MARK: - 5) 合法快照被逐字段改坏 → 越界值必须夹回合法范围

    /// 契约：单字段被改成极端值 / 错类型时，整份快照要么被拒（回退默认），要么
    /// **读出来的值必须落在文档规定范围内**（越界值不能原样进内存）。
    private static let storeMutated = FuzzCase(
        name: "snapshot.storeMutated",
        summary: "合法快照逐字段改坏：ToolStyle / Shelf / OCR / 录屏 / 快捷键读回都在合法范围内"
    ) { rng, report in
        // ---- ToolStyleStore：不透明度 0.2–1、线宽落在该工具滑块范围内 ----
        do {
            let suiteName = "tShot.fuzz.storeMutated.toolStyle"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            let valid = ToolStyleStore().snapshotData() ?? Data()
            if let mutated = mutateJSON(valid, with: &rng) {
                defaults.set(mutated, forKey: ToolStyleStore.defaultPersistenceKey)
                let store = ToolStyleStore(persistingTo: defaults)
                for (tool, style) in store.styles {
                    report.expect(style.opacity.isFinite
                                      && Annotation.opacityRange.contains(style.opacity),
                                  "ToolStyleStore.\(tool) 不透明度越界：\(style.opacity)（快照=\(jsonText(mutated))）")
                    let range = ToolStyleStore.sliderRange(for: tool)
                    report.expect(style.lineWidth.isFinite && range.contains(style.lineWidth),
                                  "ToolStyleStore.\(tool) 线宽越界：\(style.lineWidth) 不在 \(range)（快照=\(jsonText(mutated))）")
                }
                report.expect(!store.textFontFamily.isEmpty, "字体家族被读成空串")
            }
            defaults.removePersistentDomain(forName: suiteName)
        }

        // ---- ShelfStore：最多保存张数 1–30、源图容量 256 MB – 4 GB ----
        do {
            let suiteName = "tShot.fuzz.storeMutated.shelf"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            ShelfStore.saveMaxCount(7, defaults: defaults)
            if let valid = defaults.data(forKey: ShelfStore.settingsKey),
               let mutated = mutateJSON(valid, with: &rng) {
                defaults.set(mutated, forKey: ShelfStore.settingsKey)
                let maxCount = ShelfStore.loadMaxCount(defaults: defaults)
                report.expect((ShelfStore.minMaxCount...ShelfStore.maxMaxCount).contains(maxCount),
                              "ShelfStore.maxCount 越界：\(maxCount)（快照=\(jsonText(mutated))）")
                let budget = ShelfStore.loadSourceBudgetBytes(defaults: defaults)
                report.expect((ShelfStore.minSourceBudgetBytes...ShelfStore.maxSourceBudgetBytes).contains(budget),
                              "ShelfStore.sourceBudgetBytes 越界：\(budget)（快照=\(jsonText(mutated))）")
            }
            defaults.removePersistentDomain(forName: suiteName)
        }

        // ---- OCROptionsStore：识别语言必须非空、去过重、都在已知语言里 ----
        do {
            let suiteName = "tShot.fuzz.storeMutated.ocr"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            if let valid = OCROptionsStore.snapshotData(.accurate),
               let mutated = mutateJSON(valid, with: &rng) {
                defaults.set(mutated, forKey: OCROptionsStore.persistenceKey)
                let languages = OCROptionsStore.loadLanguages(defaults: defaults)
                let known = Set(OCRLanguage.allCases.map(\.rawValue))
                report.expect(!languages.isEmpty, "OCR 识别语言被读成空列表（快照=\(jsonText(mutated))）")
                report.expect(Set(languages).isSubset(of: known),
                              "OCR 识别语言出现未知值：\(languages)（快照=\(jsonText(mutated))）")
                report.expect(Set(languages).count == languages.count,
                              "OCR 识别语言出现重复：\(languages)（快照=\(jsonText(mutated))）")
            }
            defaults.removePersistentDomain(forName: suiteName)
        }

        // ---- RecordingOptionsStore：帧率 1–60、倒计时 0–60 ----
        do {
            let suiteName = "tShot.fuzz.storeMutated.recording"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            if let valid = RecordingOptionsStore.snapshotData(.default),
               let mutated = mutateJSON(valid, with: &rng) {
                defaults.set(mutated, forKey: RecordingOptionsStore.persistenceKey)
                let options = RecordingOptionsStore.load(defaults: defaults)
                report.expect((RecordingGeometry.minFrameRate...RecordingGeometry.maxFrameRate).contains(options.frameRate),
                              "录屏帧率越界：\(options.frameRate)（快照=\(jsonText(mutated))）")
                report.expect((0...RecordingOptionsStore.maxCountdownSeconds).contains(options.countdownSeconds),
                              "录屏倒计时越界：\(options.countdownSeconds)（快照=\(jsonText(mutated))）")
            }
            defaults.removePersistentDomain(forName: suiteName)
        }

        // ---- SelectionShortcuts：所有命令都有合法键位且互不重复 ----
        do {
            let suiteName = "tShot.fuzz.storeMutated.shortcuts"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            // 默认为空时 save 会直接清 key，所以用快照编码函数造一份「所有命令都写进快照」的合法数据
            if let valid = SelectionShortcuts.snapshotData(.default),
               let mutated = mutateJSON(valid, with: &rng) {
                defaults.set(mutated, forKey: SelectionShortcuts.defaultPersistenceKey)
                let configuration = SelectionShortcuts.load(defaults: defaults)
                var seen: [SelectionShortcuts.Binding: SelectionShortcuts.Command] = [:]
                for command in SelectionShortcuts.allCommands {
                    let binding = configuration.binding(for: command)
                    report.expect(binding.isSupported,
                                  "快捷键 \(command) 读到不支持的键位：\(binding)（快照=\(jsonText(mutated))）")
                    if let other = seen[binding] {
                        report.expect(false,
                                      "快捷键冲突：\(command) 与 \(other) 都读到 \(binding)（快照=\(jsonText(mutated))）")
                    }
                    seen[binding] = command
                }
            }
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    // MARK: - 辅助

    /// 把一份合法快照 JSON 的某个顶层字段替换成随机脏值（字符串 / 极端数字 / 布尔 / null / 嵌套）
    private static func mutateJSON(_ data: Data, with rng: inout FuzzRandom) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], !object.isEmpty else {
            return nil
        }
        var mutated = object
        let keys = Array(object.keys)
        let key = rng.pick(keys)
        mutated[key] = rng.mutationValue()
        // 也可以顺手把 version 改成别的（那一份就该整体回退默认）
        if rng.chance(0.15) { mutated["version"] = rng.pick([0, 2, 99, -1]) }
        return try? JSONSerialization.data(withJSONObject: mutated)
    }

    private static func jsonText(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? "<非 UTF-8>"
    }
}

extension FuzzRandom {
    /// 一个「脏」JSON 值：极端数字 / 空串 / 未知字符串 / 布尔 / null / 嵌套数组与对象
    mutating func mutationValue() -> Any {
        switch int(0...13) {
        case 0...2: return pick([0, -1, 1, 99, Int.max, Int.min, 30, 31, 60, 61])
        case 3: return pick([1e300, -1e300, 0.0, -0.5, 1e-300, 12345.678])
        case 4: return pick(["", "abc", "0", "1", "NaN", "Infinity", "../x", "\u{1F600}", "unknown", "true"])
        case 5: return bool()
        case 6: return NSNull()
        case 7: return [1, 2, 3]
        case 8: return ["a": 1]
        case 9: return [[]]
        case 10: return [String](repeating: "x", count: int(0...5))
        case 11: return pick(["copy", "save", "pin", "saveToDirectory", "png", "jpeg", "gif", "heic", "mosaic"])
        case 12: return pick(["zh-Hans", "en-US", "ja", "", "xx"])
        default: return pick(["solid", "dashed", "dotted", "single", "double"])
        }
    }
}
