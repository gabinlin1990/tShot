import Cocoa

// 出口行为单测：OutputPreferencesStore（确认动作 / 自动保存 / 目录，版本化快照 + 损坏回退）、
// ScreenshotOutput 不重名命名与自动保存、OutputNotice 文案拼装
private var opFailures = 0
private var opChecks = 0

private func opExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    opChecks += 1
    if !condition {
        opFailures += 1
        print("  ✗ OutputPreferencesTests.swift:\(line)  \(message)")
    }
}

private func opExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    opExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func opExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String, line: Int = #line) {
    opExpect(abs(actual - expected) < 0.0001, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func opMakeImage(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

func runOutputPreferencesTests() -> Int {
    opFailures = 0
    opChecks = 0

    // ============================================================
    // MARK: - 1) 确认动作选项
    // ============================================================

    opExpectEqual(ConfirmAction.allCases, [.saveToDirectory, .copy, .save, .pin],
                  "确认动作四选：直接存目录 / 复制 / 保存 / 贴图")
    opExpectEqual(ConfirmAction.saveToDirectory.rawValue, "saveToDirectory", "直接存目录稳定键")
    opExpectEqual(ConfirmAction.copy.rawValue, "copy", "复制稳定键")
    opExpectEqual(ConfirmAction.save.rawValue, "save", "保存稳定键")
    opExpectEqual(ConfirmAction.pin.rawValue, "pin", "贴图稳定键")
    let titles = ConfirmAction.allCases.map(\.title)
    let shortTitles = ConfirmAction.allCases.map(\.shortTitle)
    opExpect(titles.allSatisfy { !$0.isEmpty }, "下拉名字都非空")
    opExpectEqual(Set(titles).count, 4, "四个下拉名字互不相同")
    opExpectEqual(Set(shortTitles).count, 4, "四个短名互不相同")

    // ============================================================
    // MARK: - 2) OutputPreferencesStore：默认值 / 读写 / 损坏回退
    // ============================================================

    let suiteName = "tShot.tests.outputPreferences"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let defaultsValue = OutputPreferencesStore.load(defaults: defaults)
    opExpectEqual(defaultsValue.confirmAction, .copy, "没配过 → 默认复制到剪贴板")
    opExpectEqual(defaultsValue.autoSaveEnabled, false, "没配过 → 自动保存关")
    opExpect(defaultsValue.autoSaveDirectoryPath == nil, "没配过 → 目录为 nil（用默认桌面）")
    opExpect(OutputPreferencesStore.isUsingDefaultDirectory(defaultsValue), "没配过 → 用默认目录")

    // 存 / 读往返
    var preferences = OutputPreferences.default
    preferences.confirmAction = .pin
    preferences.autoSaveEnabled = true
    preferences.autoSaveDirectoryPath = "/tmp/tShotAutoSave"
    OutputPreferencesStore.save(preferences, defaults: defaults)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), preferences,
                  "存三档配置 → 原样读回")
    opExpect(!OutputPreferencesStore.isUsingDefaultDirectory(preferences), "配过目录 → 不是默认目录")

    // 写入的是版本化快照（带 version 字段的 JSON）
    let raw = defaults.data(forKey: OutputPreferencesStore.defaultPersistenceKey)
    opExpect(raw != nil, "写入的是 JSON Data 快照")
    if let raw, let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        opExpectEqual(json["version"] as? Int, OutputPreferencesStore.currentSnapshotVersion, "快照带 version = 1")
        opExpectEqual(json["confirmAction"] as? String, "pin", "快照里存的是稳定字符串")
    } else {
        opExpect(false, "快照应是 JSON 对象")
    }

    // 自定义 key（单测注入）
    let customKey = "tShot.tests.outputPreferences.custom"
    OutputPreferencesStore.save(preferences, defaults: defaults, key: customKey)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults, key: customKey), preferences,
                  "自定义 key 同样能往返")
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults, key: "tShot.tests.missing"),
                  OutputPreferences.default, "缺 key → 默认值")

    // 损坏快照 → 回退默认（不崩）
    defaults.set(Data("not json at all".utf8), forKey: OutputPreferencesStore.defaultPersistenceKey)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 回退默认")

    // 字符串被写进 key（类型不对）→ 回退默认
    defaults.set("oops", forKey: OutputPreferencesStore.defaultPersistenceKey)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "非 Data 类型 → 回退默认")

    // 未知版本 → 回退默认
    let futureJSON = Data(#"{"version":99,"confirmAction":"save","autoSaveEnabled":true}"#.utf8)
    defaults.set(futureJSON, forKey: OutputPreferencesStore.defaultPersistenceKey)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "未来版本号 → 回退默认")

    // 未知确认动作 → 回退默认
    let unknownAction = Data(#"{"version":1,"confirmAction":"teleport","autoSaveEnabled":true}"#.utf8)
    defaults.set(unknownAction, forKey: OutputPreferencesStore.defaultPersistenceKey)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "未知确认动作 → 回退默认")

    // 空 / 纯空白目录路径当没设过
    let blankPath = Data(#"{"version":1,"confirmAction":"save","autoSaveEnabled":false,"autoSaveDirectoryPath":"   "}"#.utf8)
    defaults.set(blankPath, forKey: OutputPreferencesStore.defaultPersistenceKey)
    let blankLoaded = OutputPreferencesStore.load(defaults: defaults)
    opExpectEqual(blankLoaded.confirmAction, .save, "合法字段照常生效")
    opExpect(blankLoaded.autoSaveDirectoryPath == nil, "空白路径 → 当没设过（回退默认桌面）")

    // 清除持久化 → 回到默认
    OutputPreferencesStore.clearPersistence(defaults: defaults)
    opExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "清除后 → 默认值")

    // 纯解析入口：nil → 默认
    opExpectEqual(OutputPreferencesStore.preferences(from: nil), .default, "nil Data → 默认值")

    // ============================================================
    // MARK: - 3) 自动保存目录解析
    // ============================================================

    let desktop = OutputPreferencesStore.defaultAutoSaveDirectory()
    opExpect(desktop.path.hasSuffix("/Desktop"), "默认自动保存目录 = 桌面（实际 \(desktop.path)）")
    opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(.default), desktop,
                  "没配目录 → 用默认桌面")

    var customDir = OutputPreferences.default
    customDir.autoSaveDirectoryPath = "/tmp/tShotAutoSave"
    opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(customDir).path, "/tmp/tShotAutoSave",
                  "配了目录 → 用配置的路径")
    opExpectEqual(OutputPreferencesStore.displayPath(customDir), "/tmp/tShotAutoSave", "展示路径 = 解析后的路径")

    var tildeDir = OutputPreferences.default
    tildeDir.autoSaveDirectoryPath = "~/Pictures/tShot"
    let expanded = OutputPreferencesStore.resolvedAutoSaveDirectory(tildeDir).path
    opExpect(expanded.hasSuffix("/Pictures/tShot"), "支持 ~ 简写（实际 \(expanded)）")
    opExpect(!expanded.hasPrefix("~"), "~ 已展开")

    opExpectEqual(OutputPreferencesStore.displayPath(.default), desktop.path, "默认目录展示真实路径")

    // ============================================================
    // MARK: - 4) 不重名文件名（重名自动 -2 / -3，永不覆盖）
    // ============================================================

    opExpectEqual(ScreenshotOutput.uniqueFileName("tShot 2026-12-21 09.58.24.png") { _ in false },
                  "tShot 2026-12-21 09.58.24.png", "不重名 → 名字不变")
    opExpectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 == "a.png" }, "a-2.png", "重名 → -2 后缀")
    opExpectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 == "a.png" || $0 == "a-2.png" },
                  "a-3.png", "连重名 → -3 后缀")
    opExpectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 != "a-5.png" }, "a-5.png",
                  "跳过中间已占用的名字")
    opExpectEqual(ScreenshotOutput.uniqueFileName("noext") { $0 == "noext" }, "noext-2",
                  "没有扩展名也能加后缀")
    opExpectEqual(ScreenshotOutput.uniqueFileName("a.b.png") { $0 == "a.b.png" }, "a.b-2.png",
                  "多个点：只认最后一段扩展名")

    // ============================================================
    // MARK: - 5) 自动保存落盘（真写文件）
    // ============================================================

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tShot-autosave-\(UUID().uuidString)", isDirectory: true)
    let notYetCreated = root.appendingPathComponent("nested/screenshots", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    let image = opMakeImage(width: 12, height: 10)
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    do {
        // 目录不存在 → 自动创建
        let first = try ScreenshotOutput.autoSave(image, in: notYetCreated, date: fixedDate, timeZone: TimeZone(identifier: "UTC")!)
        opExpect(fm.fileExists(atPath: first.path), "自动保存写入文件（目录自动创建）")
        opExpect(first.lastPathComponent.hasPrefix("tShot "), "文件名用默认命名（tShot …）")
        opExpect(first.lastPathComponent.hasSuffix(".png"), "PNG 扩展名")
        opExpectEqual(try Data(contentsOf: first), ScreenshotOutput.pngData(image) ?? Data(),
                      "写出的 PNG = pngData")

        // 同一秒再存一次 → 自动 -2，不覆盖
        let second = try ScreenshotOutput.autoSave(image, in: notYetCreated, date: fixedDate, timeZone: TimeZone(identifier: "UTC")!)
        opExpect(second.lastPathComponent != first.lastPathComponent, "重名自动换名，不覆盖")
        opExpect(second.lastPathComponent.contains("-2.png"), "第二次加 -2 后缀（实际 \(second.lastPathComponent)）")
        opExpect(fm.fileExists(atPath: first.path) && fm.fileExists(atPath: second.path), "两份文件都在")

        let third = try ScreenshotOutput.autoSave(image, in: notYetCreated, date: fixedDate, timeZone: TimeZone(identifier: "UTC")!)
        opExpect(third.lastPathComponent.contains("-3.png"), "第三次加 -3 后缀（实际 \(third.lastPathComponent)）")
    } catch {
        opExpect(false, "autoSave 不应抛错：\(error)")
    }

    // 写到非法目录 → 抛 OutputError.writeFailed（不崩）
    do {
        let bad = URL(fileURLWithPath: "/dev/null/nope")
        try ScreenshotOutput.autoSave(image, in: bad)
        opExpect(false, "写入非法目录应抛错")
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error {
            opExpect(true, "非法目录抛 OutputError.writeFailed")
        } else {
            opExpect(false, "应抛 writeFailed，实际 \(error)")
        }
    } catch {
        opExpect(false, "应抛 OutputError，实际 \(type(of: error))")
    }

    // ============================================================
    // MARK: - 6) 通知文案（OutputNotice）
    // ============================================================

    let copied = OutputNotice.make(action: .copy, pixelWidth: 1200, pixelHeight: 800)
    opExpectEqual(copied.title, L10n.t("已复制", "Copied"), "复制 → 标题「已复制」")
    opExpect(copied.detail.contains("1200 × 800"), "细节带像素尺寸（实际 \(copied.detail)）")
    opExpect(!copied.detail.contains("已自动保存"), "没自动保存时不提自动保存")

    let saved = OutputNotice.make(action: .save, pixelWidth: 300, pixelHeight: 200,
                                  savedFileName: "tShot 2026-12-21 09.58.24.png")
    opExpectEqual(saved.title, L10n.t("已保存", "Saved"), "保存 → 标题「已保存」")
    opExpect(saved.detail.contains("tShot 2026-12-21 09.58.24.png"), "细节带保存的文件名")
    opExpect(saved.detail.contains("300 × 200"), "细节带像素尺寸")

    let pinned = OutputNotice.make(action: .pin, pixelWidth: 64, pixelHeight: 64, autoSavedFileName: "tShot x.png")
    opExpectEqual(pinned.title, L10n.t("已贴图", "Pinned"), "贴图 → 标题「已贴图」")
    opExpect(pinned.detail.contains("tShot x.png"), "细节带自动保存的文件名")
    opExpect(pinned.detail.contains(L10n.t("已自动保存", "Auto-saved")), "提示已自动保存")

    let both = OutputNotice.make(action: .copy, pixelWidth: 8, pixelHeight: 8,
                                 savedFileName: "manual.png", autoSavedFileName: "auto.png")
    opExpect(both.detail.contains("manual.png") && both.detail.contains("auto.png"),
             "手动保存 + 自动保存都拼进细节")

    // 空文件名忽略（不出现空的一段）
    let emptyName = OutputNotice.make(action: .copy, pixelWidth: 8, pixelHeight: 8,
                                      savedFileName: "", autoSavedFileName: "")
    opExpectEqual(emptyName.detail, "8 × 8", "空文件名不拼进细节")

    opExpectEqual(OutputNotice(title: "a", detail: "b"), OutputNotice(title: "a", detail: "b"), "通知文案可比较")

    // ============================================================
    // MARK: - 7) App Sandbox 支持：沙盒检测 / 默认目录 / bookmark 编解码与回退
    // ============================================================

    // 沙盒检测（系统注入 APP_SANDBOX_CONTAINER_ID）
    opExpect(OutputPreferencesStore.isSandboxed(environment: ["APP_SANDBOX_CONTAINER_ID": "abc"]), "有容器 ID → 判定为沙盒")
    opExpect(!OutputPreferencesStore.isSandboxed(environment: [:]), "没有容器 ID → 非沙盒")
    opExpect(!OutputPreferencesStore.isSandboxed(environment: ["HOME": "/Users/x"]), "别的环境变量不算沙盒")

    // 默认自动保存目录：沙盒外桌面（保持旧行为）、沙盒内 Documents（容器里）
    let unsandboxedDefault = OutputPreferencesStore.defaultAutoSaveDirectory(environment: [:])
    opExpectEqual(unsandboxedDefault.lastPathComponent, "Desktop", "非沙盒默认目录仍是桌面")
    let sandboxDefault = OutputPreferencesStore.defaultAutoSaveDirectory(environment: ["APP_SANDBOX_CONTAINER_ID": "x"])
    opExpectEqual(sandboxDefault.lastPathComponent, "Documents", "沙盒默认目录是 Documents")
    opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(.default, environment: ["APP_SANDBOX_CONTAINER_ID": "x"]).path,
                  sandboxDefault.path, "没配目录时沙盒内解析到默认 Documents")

    // bookmark 字段：快照往返保留 + 空数据当没有
    var withBookmark = OutputPreferences.default
    withBookmark.autoSaveDirectoryPath = "/tmp/chosen"
    withBookmark.autoSaveDirectoryBookmark = Data([1, 2, 3, 4])
    if let data = OutputPreferencesStore.snapshotData(withBookmark) {
        let restored = OutputPreferencesStore.preferences(from: data)
        opExpectEqual(restored.autoSaveDirectoryBookmark, Data([1, 2, 3, 4]), "bookmark 随快照往返保留")
        opExpectEqual(restored.autoSaveDirectoryPath, "/tmp/chosen", "路径同时保留")
    } else {
        opExpect(false, "带 bookmark 的快照应能编码")
    }

    // 老快照（没有 bookmark 字段）照常解码，bookmark = nil
    let legacyJSON = Data(#"{"version":1,"confirmAction":"pin","autoSaveEnabled":true,"autoSaveDirectoryPath":"/tmp/old"}"#.utf8)
    let legacyLoaded = OutputPreferencesStore.preferences(from: legacyJSON)
    opExpectEqual(legacyLoaded.confirmAction, .pin, "老快照动作照常读")
    opExpect(legacyLoaded.autoSaveDirectoryBookmark == nil, "老快照没有 bookmark → nil")
    opExpectEqual(legacyLoaded.autoSaveDirectoryPath, "/tmp/old", "老快照路径照常读")

    // 空 Data 当没设过
    let emptyBookmarkJSON = Data(#"{"version":1,"confirmAction":"copy","autoSaveEnabled":false,"autoSaveDirectoryBookmark":""}"#.utf8)
    opExpect(OutputPreferencesStore.preferences(from: emptyBookmarkJSON).autoSaveDirectoryBookmark == nil, "空 bookmark 当没设过")

    // 只有 bookmark / 只有路径时的「默认目录」判断
    var bookmarkOnly = OutputPreferences.default
    bookmarkOnly.autoSaveDirectoryBookmark = Data([9])
    opExpect(!OutputPreferencesStore.isUsingDefaultDirectory(bookmarkOnly), "只设 bookmark 也不算默认目录")
    opExpect(OutputPreferencesStore.isUsingDefaultDirectory(withBookmark) == false, "bookmark + 路径 → 非默认目录")

    // bookmark 解析失败（垃圾数据）→ 回退路径；路径也没设 → 回退默认目录
    var badBookmark = OutputPreferences.default
    badBookmark.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    badBookmark.autoSaveDirectoryPath = "/tmp/fallbackPath"
    opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(badBookmark, environment: [:]).path, "/tmp/fallbackPath",
                  "坏 bookmark → 回退到路径")
    var badBookmarkOnly = OutputPreferences.default
    badBookmarkOnly.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(badBookmarkOnly, environment: [:]).path,
                  unsandboxedDefault.path, "坏 bookmark 且无路径 → 回退默认目录")

    // 坏 bookmark 不算 stale（解析不出 → nil，不做无意义的刷新）
    opExpect(OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(badBookmark) == nil, "无法解析的 bookmark 不刷新")
    opExpect(OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(.default) == nil, "没有 bookmark 不刷新")

    // 真造一份目录 bookmark（非沙盒 CLI 可能不支持 security-scoped bookmark：兼容两种情况）
    let bookmarkDir = FileManager.default.temporaryDirectory.appendingPathComponent("tShot-bookmark-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: bookmarkDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bookmarkDir) }
    if let data = OutputPreferencesStore.makeDirectoryBookmark(for: bookmarkDir) {
        let resolved = OutputPreferencesStore.resolveBookmark(data)
        opExpectEqual(resolved?.url.standardizedFileURL.path, bookmarkDir.standardizedFileURL.path, "bookmark 能解析回原目录")
        var bkPrefs = OutputPreferences.default
        bkPrefs.autoSaveDirectoryBookmark = data
        opExpectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(bkPrefs, environment: [:]).standardizedFileURL.path,
                      bookmarkDir.standardizedFileURL.path, "有 bookmark 时优先按 bookmark 解析目录")
    } else {
        opExpect(true, "当前非沙盒 CLI 环境不保证生成 security-scoped bookmark，跳过解析断言")
    }

    defaults.removePersistentDomain(forName: suiteName)

    if opFailures == 0 {
        print("✅ 出口偏好与自动保存 \(opChecks) 项断言全部通过")
    } else {
        print("❌ 出口偏好与自动保存 \(opFailures)/\(opChecks) 项断言失败")
    }
    return opFailures
}
