import Cocoa

private let tb = TestBed("OutputPreferencesTests.swift")

// 出口行为单测：OutputPreferencesStore（确认动作 / 自动保存 / 目录，版本化快照 + 损坏回退）、
// ScreenshotOutput 不重名命名与自动保存、OutputNotice 文案拼装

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
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 确认动作选项
    // ============================================================

    tb.expectEqual(ConfirmAction.allCases, [.saveToDirectory, .copy, .save, .pin],
                  "确认动作四选：直接存目录 / 复制 / 保存 / 贴图")
    tb.expectEqual(ConfirmAction.saveToDirectory.rawValue, "saveToDirectory", "直接存目录稳定键")
    tb.expectEqual(ConfirmAction.copy.rawValue, "copy", "复制稳定键")
    tb.expectEqual(ConfirmAction.save.rawValue, "save", "保存稳定键")
    tb.expectEqual(ConfirmAction.pin.rawValue, "pin", "贴图稳定键")
    let titles = ConfirmAction.allCases.map(\.title)
    let shortTitles = ConfirmAction.allCases.map(\.shortTitle)
    tb.expect(titles.allSatisfy { !$0.isEmpty }, "下拉名字都非空")
    tb.expectEqual(Set(titles).count, 4, "四个下拉名字互不相同")
    tb.expectEqual(Set(shortTitles).count, 4, "四个短名互不相同")

    // ============================================================
    // MARK: - 2) OutputPreferencesStore：默认值 / 读写 / 损坏回退
    // ============================================================

    let suiteName = "tShot.tests.outputPreferences"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let defaultsValue = OutputPreferencesStore.load(defaults: defaults)
    tb.expectEqual(defaultsValue.confirmAction, .copy, "没配过 → 默认复制到剪贴板")
    tb.expectEqual(defaultsValue.autoSaveEnabled, false, "没配过 → 自动保存关")
    tb.expect(defaultsValue.autoSaveDirectoryPath == nil, "没配过 → 目录为 nil（用默认桌面）")
    tb.expect(OutputPreferencesStore.isUsingDefaultDirectory(defaultsValue), "没配过 → 用默认目录")

    // 存 / 读往返
    var preferences = OutputPreferences.default
    preferences.confirmAction = .pin
    preferences.autoSaveEnabled = true
    preferences.autoSaveDirectoryPath = "/tmp/tShotAutoSave"
    OutputPreferencesStore.save(preferences, defaults: defaults)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), preferences,
                  "存三档配置 → 原样读回")
    tb.expect(!OutputPreferencesStore.isUsingDefaultDirectory(preferences), "配过目录 → 不是默认目录")

    // 写入的是版本化快照（带 version 字段的 JSON）
    let raw = defaults.data(forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expect(raw != nil, "写入的是 JSON Data 快照")
    if let raw, let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        tb.expectEqual(json["version"] as? Int, OutputPreferencesStore.currentSnapshotVersion, "快照带 version = 1")
        tb.expectEqual(json["confirmAction"] as? String, "pin", "快照里存的是稳定字符串")
    } else {
        tb.expect(false, "快照应是 JSON 对象")
    }

    // 自定义 key（单测注入）
    let customKey = "tShot.tests.outputPreferences.custom"
    OutputPreferencesStore.save(preferences, defaults: defaults, key: customKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults, key: customKey), preferences,
                  "自定义 key 同样能往返")
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults, key: "tShot.tests.missing"),
                  OutputPreferences.default, "缺 key → 默认值")

    // 损坏快照 → 回退默认（不崩）
    defaults.set(Data("not json at all".utf8), forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 回退默认")

    // 字符串被写进 key（类型不对）→ 回退默认
    defaults.set("oops", forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "非 Data 类型 → 回退默认")

    // 未知版本 → 回退默认
    let futureJSON = Data(#"{"version":99,"confirmAction":"save","autoSaveEnabled":true}"#.utf8)
    defaults.set(futureJSON, forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "未来版本号 → 回退默认")

    // 未知确认动作 → 回退默认
    let unknownAction = Data(#"{"version":1,"confirmAction":"teleport","autoSaveEnabled":true}"#.utf8)
    defaults.set(unknownAction, forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "未知确认动作 → 回退默认")

    // 空 / 纯空白目录路径当没设过
    let blankPath = Data(#"{"version":1,"confirmAction":"save","autoSaveEnabled":false,"autoSaveDirectoryPath":"   "}"#.utf8)
    defaults.set(blankPath, forKey: OutputPreferencesStore.defaultPersistenceKey)
    let blankLoaded = OutputPreferencesStore.load(defaults: defaults)
    tb.expectEqual(blankLoaded.confirmAction, .save, "合法字段照常生效")
    tb.expect(blankLoaded.autoSaveDirectoryPath == nil, "空白路径 → 当没设过（回退默认桌面）")

    // 清除持久化 → 回到默认
    OutputPreferencesStore.clearPersistence(defaults: defaults)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "清除后 → 默认值")

    // 纯解析入口：nil → 默认
    tb.expectEqual(OutputPreferencesStore.preferences(from: nil), .default, "nil Data → 默认值")

    // ============================================================
    // MARK: - 3) 自动保存目录解析
    // ============================================================

    let desktop = OutputPreferencesStore.defaultAutoSaveDirectory()
    tb.expect(desktop.path.hasSuffix("/Desktop"), "默认自动保存目录 = 桌面（实际 \(desktop.path)）")
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(.default), desktop,
                  "没配目录 → 用默认桌面")

    var customDir = OutputPreferences.default
    customDir.autoSaveDirectoryPath = "/tmp/tShotAutoSave"
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(customDir).path, "/tmp/tShotAutoSave",
                  "配了目录 → 用配置的路径")
    tb.expectEqual(OutputPreferencesStore.displayPath(customDir), "/tmp/tShotAutoSave", "展示路径 = 解析后的路径")

    var tildeDir = OutputPreferences.default
    tildeDir.autoSaveDirectoryPath = "~/Pictures/tShot"
    let expanded = OutputPreferencesStore.resolvedAutoSaveDirectory(tildeDir).path
    tb.expect(expanded.hasSuffix("/Pictures/tShot"), "支持 ~ 简写（实际 \(expanded)）")
    tb.expect(!expanded.hasPrefix("~"), "~ 已展开")

    tb.expectEqual(OutputPreferencesStore.displayPath(.default), desktop.path, "默认目录展示真实路径")

    // ============================================================
    // MARK: - 4) 不重名文件名（重名自动 -2 / -3，永不覆盖）
    // ============================================================

    tb.expectEqual(ScreenshotOutput.uniqueFileName("tShot 2026-12-21 09.58.24.png") { _ in false } ?? "<nil>",
                  "tShot 2026-12-21 09.58.24.png", "不重名 → 名字不变")
    tb.expectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 == "a.png" } ?? "<nil>",
                  "a-2.png", "重名 → -2 后缀")
    tb.expectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 == "a.png" || $0 == "a-2.png" } ?? "<nil>",
                  "a-3.png", "连重名 → -3 后缀")
    tb.expectEqual(ScreenshotOutput.uniqueFileName("a.png") { $0 != "a-5.png" } ?? "<nil>",
                  "a-5.png", "跳过中间已占用的名字")
    tb.expectEqual(ScreenshotOutput.uniqueFileName("noext") { $0 == "noext" } ?? "<nil>",
                  "noext-2", "没有扩展名也能加后缀")
    tb.expectEqual(ScreenshotOutput.uniqueFileName("a.b.png") { $0 == "a.b.png" } ?? "<nil>",
                  "a.b-2.png", "多个点：只认最后一段扩展名")
    tb.expect(ScreenshotOutput.uniqueFileName("a.png") { _ in true } == nil,
              "9999 个候选都被占用 → nil（明确失败，不返回已存在名字覆盖）")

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
        tb.expect(fm.fileExists(atPath: first.path), "自动保存写入文件（目录自动创建）")
        tb.expect(first.lastPathComponent.hasPrefix("tShot "), "文件名用默认命名（tShot …）")
        tb.expect(first.lastPathComponent.hasSuffix(".png"), "PNG 扩展名")
        tb.expectEqual(try Data(contentsOf: first), ScreenshotOutput.pngData(image) ?? Data(),
                      "写出的 PNG = pngData")

        // 同一秒再存一次 → 自动 -2，不覆盖
        let second = try ScreenshotOutput.autoSave(image, in: notYetCreated, date: fixedDate, timeZone: TimeZone(identifier: "UTC")!)
        tb.expect(second.lastPathComponent != first.lastPathComponent, "重名自动换名，不覆盖")
        tb.expect(second.lastPathComponent.contains("-2.png"), "第二次加 -2 后缀（实际 \(second.lastPathComponent)）")
        tb.expect(fm.fileExists(atPath: first.path) && fm.fileExists(atPath: second.path), "两份文件都在")

        let third = try ScreenshotOutput.autoSave(image, in: notYetCreated, date: fixedDate, timeZone: TimeZone(identifier: "UTC")!)
        tb.expect(third.lastPathComponent.contains("-3.png"), "第三次加 -3 后缀（实际 \(third.lastPathComponent)）")
    } catch {
        tb.expect(false, "autoSave 不应抛错：\(error)")
    }

    // 写到非法目录 → 抛 OutputError.writeFailed（不崩）
    do {
        let bad = URL(fileURLWithPath: "/dev/null/nope")
        try ScreenshotOutput.autoSave(image, in: bad)
        tb.expect(false, "写入非法目录应抛错")
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error {
            tb.expect(true, "非法目录抛 OutputError.writeFailed")
        } else {
            tb.expect(false, "应抛 writeFailed，实际 \(error)")
        }
    } catch {
        tb.expect(false, "应抛 OutputError，实际 \(type(of: error))")
    }

    // ============================================================
    // MARK: - 6) 通知文案（OutputNotice）
    // ============================================================

    let copied = OutputNotice.make(action: .copy, pixelWidth: 1200, pixelHeight: 800)
    tb.expectEqual(copied.title, L10n.t("已复制", "Copied"), "复制 → 标题「已复制」")
    tb.expect(copied.detail.contains("1200 × 800"), "细节带像素尺寸（实际 \(copied.detail)）")
    tb.expect(!copied.detail.contains("已自动保存"), "没自动保存时不提自动保存")

    let saved = OutputNotice.make(action: .save, pixelWidth: 300, pixelHeight: 200,
                                  savedFileName: "tShot 2026-12-21 09.58.24.png")
    tb.expectEqual(saved.title, L10n.t("已保存", "Saved"), "保存 → 标题「已保存」")
    tb.expect(saved.detail.contains("tShot 2026-12-21 09.58.24.png"), "细节带保存的文件名")
    tb.expect(saved.detail.contains("300 × 200"), "细节带像素尺寸")

    let pinned = OutputNotice.make(action: .pin, pixelWidth: 64, pixelHeight: 64, autoSavedFileName: "tShot x.png")
    tb.expectEqual(pinned.title, L10n.t("已贴图", "Pinned"), "贴图 → 标题「已贴图」")
    tb.expect(pinned.detail.contains("tShot x.png"), "细节带自动保存的文件名")
    tb.expect(pinned.detail.contains(L10n.t("已自动保存", "Auto-saved")), "提示已自动保存")

    let both = OutputNotice.make(action: .copy, pixelWidth: 8, pixelHeight: 8,
                                 savedFileName: "manual.png", autoSavedFileName: "auto.png")
    tb.expect(both.detail.contains("manual.png") && both.detail.contains("auto.png"),
             "手动保存 + 自动保存都拼进细节")

    // 空文件名忽略（不出现空的一段）
    let emptyName = OutputNotice.make(action: .copy, pixelWidth: 8, pixelHeight: 8,
                                      savedFileName: "", autoSavedFileName: "")
    tb.expectEqual(emptyName.detail, "8 × 8", "空文件名不拼进细节")

    tb.expectEqual(OutputNotice(title: "a", detail: "b"), OutputNotice(title: "a", detail: "b"), "通知文案可比较")

    // ============================================================
    // MARK: - 7) App Sandbox 支持：沙盒检测 / 默认目录 / bookmark 编解码与回退
    // ============================================================

    // 沙盒检测（系统注入 APP_SANDBOX_CONTAINER_ID）
    tb.expect(OutputPreferencesStore.isSandboxed(environment: ["APP_SANDBOX_CONTAINER_ID": "abc"]), "有容器 ID → 判定为沙盒")
    tb.expect(!OutputPreferencesStore.isSandboxed(environment: [:]), "没有容器 ID → 非沙盒")
    tb.expect(!OutputPreferencesStore.isSandboxed(environment: ["HOME": "/Users/x"]), "别的环境变量不算沙盒")

    // 默认自动保存目录：沙盒外桌面（保持旧行为）、沙盒内真实 Downloads（downloads entitlement）
    let unsandboxedDefault = OutputPreferencesStore.defaultAutoSaveDirectory(environment: [:])
    tb.expectEqual(unsandboxedDefault.lastPathComponent, "Desktop", "非沙盒默认目录仍是桌面")
    let sandboxDefault = OutputPreferencesStore.defaultAutoSaveDirectory(environment: ["APP_SANDBOX_CONTAINER_ID": "x"])
    tb.expectEqual(sandboxDefault.lastPathComponent, "Downloads", "沙盒默认目录是 Downloads")
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(.default, environment: ["APP_SANDBOX_CONTAINER_ID": "x"]).path,
                  sandboxDefault.path, "没配目录时沙盒内解析到默认 Downloads")

    // bookmark 字段：快照往返保留 + 空数据当没有
    var withBookmark = OutputPreferences.default
    withBookmark.autoSaveDirectoryPath = "/tmp/chosen"
    withBookmark.autoSaveDirectoryBookmark = Data([1, 2, 3, 4])
    if let data = OutputPreferencesStore.snapshotData(withBookmark) {
        let restored = OutputPreferencesStore.preferences(from: data)
        tb.expectEqual(restored.autoSaveDirectoryBookmark, Data([1, 2, 3, 4]), "bookmark 随快照往返保留")
        tb.expectEqual(restored.autoSaveDirectoryPath, "/tmp/chosen", "路径同时保留")
    } else {
        tb.expect(false, "带 bookmark 的快照应能编码")
    }

    // 老快照（没有 bookmark 字段）照常解码，bookmark = nil
    let legacyJSON = Data(#"{"version":1,"confirmAction":"pin","autoSaveEnabled":true,"autoSaveDirectoryPath":"/tmp/old"}"#.utf8)
    let legacyLoaded = OutputPreferencesStore.preferences(from: legacyJSON)
    tb.expectEqual(legacyLoaded.confirmAction, .pin, "老快照动作照常读")
    tb.expect(legacyLoaded.autoSaveDirectoryBookmark == nil, "老快照没有 bookmark → nil")
    tb.expectEqual(legacyLoaded.autoSaveDirectoryPath, "/tmp/old", "老快照路径照常读")

    // 空 Data 当没设过
    let emptyBookmarkJSON = Data(#"{"version":1,"confirmAction":"copy","autoSaveEnabled":false,"autoSaveDirectoryBookmark":""}"#.utf8)
    tb.expect(OutputPreferencesStore.preferences(from: emptyBookmarkJSON).autoSaveDirectoryBookmark == nil, "空 bookmark 当没设过")

    // 只有 bookmark / 只有路径时的「默认目录」判断
    var bookmarkOnly = OutputPreferences.default
    bookmarkOnly.autoSaveDirectoryBookmark = Data([9])
    tb.expect(!OutputPreferencesStore.isUsingDefaultDirectory(bookmarkOnly), "只设 bookmark 也不算默认目录")
    tb.expect(OutputPreferencesStore.isUsingDefaultDirectory(withBookmark) == false, "bookmark + 路径 → 非默认目录")

    // bookmark 解析失败（垃圾数据）→ 回退路径；路径也没设 → 回退默认目录
    var badBookmark = OutputPreferences.default
    badBookmark.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    badBookmark.autoSaveDirectoryPath = "/tmp/fallbackPath"
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(badBookmark, environment: [:]).path, "/tmp/fallbackPath",
                  "坏 bookmark → 回退到路径")
    var badBookmarkOnly = OutputPreferences.default
    badBookmarkOnly.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(badBookmarkOnly, environment: [:]).path,
                  unsandboxedDefault.path, "坏 bookmark 且无路径 → 回退默认目录")

    // 坏 bookmark 不算 stale（解析不出 → nil，不做无意义的刷新）
    tb.expect(OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(badBookmark) == nil, "无法解析的 bookmark 不刷新")
    tb.expect(OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(.default) == nil, "没有 bookmark 不刷新")

    // 真造一份目录 bookmark（非沙盒 CLI 可能不支持 security-scoped bookmark：兼容两种情况）
    let bookmarkDir = FileManager.default.temporaryDirectory.appendingPathComponent("tShot-bookmark-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: bookmarkDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bookmarkDir) }
    if let data = OutputPreferencesStore.makeDirectoryBookmark(for: bookmarkDir) {
        let resolved = OutputPreferencesStore.resolveBookmark(data)
        tb.expectEqual(resolved?.url.standardizedFileURL.path, bookmarkDir.standardizedFileURL.path, "bookmark 能解析回原目录")
        var bkPrefs = OutputPreferences.default
        bkPrefs.autoSaveDirectoryBookmark = data
        tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(bkPrefs, environment: [:]).standardizedFileURL.path,
                      bookmarkDir.standardizedFileURL.path, "有 bookmark 时优先按 bookmark 解析目录")
    } else {
        tb.expect(true, "当前非沙盒 CLI 环境不保证生成 security-scoped bookmark，跳过解析断言")
    }

    // ============================================================
    // MARK: - 8) 双变体（direct 非沙盒 / store 沙盒）：书签按 isSandboxed 分叉 + security-scoped 访问守卫
    // ============================================================

    // 书签 options：沙盒带 .withSecurityScope；非沙盒用普通 bookmark（不赌非沙盒下 security-scoped 的行为）
    tb.expectEqual(OutputPreferencesStore.bookmarkCreationOptions(environment: ["APP_SANDBOX_CONTAINER_ID": "x"]),
                   [.withSecurityScope], "沙盒创建书签带 .withSecurityScope")
    tb.expectEqual(OutputPreferencesStore.bookmarkCreationOptions(environment: [:]), [],
                   "非沙盒创建书签不带 .withSecurityScope")
    tb.expect(OutputPreferencesStore.isSandboxed(environment: ["APP_SANDBOX_CONTAINER_ID": ""]),
              "容器 ID 环境变量存在（哪怕空串）就算沙盒")

    // 非沙盒：普通 bookmark 能建能解、解析回原目录，且解析时优先于路径
    let plainDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-plain-bookmark-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: plainDir) }
    if let plainData = OutputPreferencesStore.makeDirectoryBookmark(for: plainDir, environment: [:]) {
        let resolvedPlain = OutputPreferencesStore.resolveBookmark(plainData, environment: [:])
        tb.expectEqual(resolvedPlain?.url.standardizedFileURL.path, plainDir.standardizedFileURL.path,
                      "非沙盒普通 bookmark 能解析回原目录")
        tb.expectEqual(resolvedPlain?.isStale, false, "刚造的普通 bookmark 不是 stale")
        var plainPrefs = OutputPreferences.default
        plainPrefs.autoSaveDirectoryPath = "/tmp/somewhere-else"
        plainPrefs.autoSaveDirectoryBookmark = plainData
        tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(plainPrefs, environment: [:]).standardizedFileURL.path,
                      plainDir.standardizedFileURL.path, "非沙盒解析目录：bookmark 优先于路径")
    } else {
        tb.expect(false, "非沙盒普通 bookmark 应能创建（不依赖沙盒授权）")
    }

    // 非沙盒：解析不了的 bookmark（例如从旧沙盒容器迁过来但没法解析的 security-scoped 数据）→ 退回已保存的路径
    tb.expect(OutputPreferencesStore.resolveBookmark(Data([0xFF, 0x00, 0xAB]), environment: [:]) == nil,
              "非沙盒：垃圾 bookmark 解析返回 nil")
    var legacyFallback = OutputPreferences.default
    legacyFallback.autoSaveDirectoryPath = "/tmp/migrated-legacy-path"
    legacyFallback.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(legacyFallback, environment: [:]).path,
                  "/tmp/migrated-legacy-path", "非沙盒：迁过来的书签解析失败 → 退回迁移过来的路径（不落回默认目录）")
    tb.expect(OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(legacyFallback, environment: [:]) == nil,
              "非沙盒：解析不了的 bookmark 不触发刷新")
    // 非沙盒下坏书签 + 没路径 → 回退默认目录（桌面）
    var legacyNoPath = OutputPreferences.default
    legacyNoPath.autoSaveDirectoryBookmark = Data([0xFF, 0x00, 0xAB])
    tb.expectEqual(OutputPreferencesStore.resolvedAutoSaveDirectory(legacyNoPath, environment: [:]).lastPathComponent,
                  "Desktop", "非沙盒：坏书签且没路径 → 回退默认桌面")

    // security-scoped 访问守卫：startAccessing 返回 false（非沙盒下是常态；沙盒下没带授权也一样）不阻断后续读写
    tb.expect(ScopedResourceAccess.shouldProceed(didAccess: false, isSandboxed: false),
              "非沙盒 didAccess=false 不阻断")
    tb.expect(ScopedResourceAccess.shouldProceed(didAccess: false, isSandboxed: true),
              "沙盒 didAccess=false 也不阻断（只有路径时照样按路径读写）")
    tb.expect(ScopedResourceAccess.shouldProceed(didAccess: true, isSandboxed: true),
              "沙盒 didAccess=true 不阻断且结束时配对 stop")
    tb.expect(ScopedResourceAccess.shouldProceed(didAccess: true, isSandboxed: false),
              "非沙盒 didAccess=true 也不阻断")
    let scopedDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShot-scoped-access-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: scopedDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scopedDir) }
    let scopedFile = scopedDir.appendingPathComponent("probe.txt")
    try? Data("probe".utf8).write(to: scopedFile)
    let scopedAccess = ScopedResourceAccess(url: scopedDir)
    tb.expect(ScopedResourceAccess.shouldProceed(didAccess: scopedAccess.pairsStop,
                                                isSandboxed: OutputPreferencesStore.isSandboxed()),
              "真实目录：不论 didStart 真假都不阻断")
    tb.expect((try? Data(contentsOf: scopedFile)) == Data("probe".utf8),
              "start 返回 false 时（非沙盒 CLI 常态）照样能读目录里的文件")
    scopedAccess.end()   // didStart 为 false 时是 no-op，不崩
    tb.expect((try? Data(contentsOf: scopedFile)) != nil, "end() 之后文件照样可读")

    defaults.removePersistentDomain(forName: suiteName)

    if tb.failures == 0 {
        print("✅ 出口偏好与自动保存 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 出口偏好与自动保存 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
