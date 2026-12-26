import Cocoa

// 文件名模板单测：占位符解析 / 渲染 / 非法字符与长度 / 回退默认 / 偏好持久化（含老快照兼容）
private let tb = TestBed("FileNameTemplateTests.swift")

func runFileNameTemplateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    var components = DateComponents()
    components.year = 2026
    components.month = 12
    components.day = 21
    components.hour = 9
    components.minute = 58
    components.second = 24
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let date = calendar.date(from: components)!
    let utc = TimeZone(identifier: "UTC")!

    // MARK: 1) 默认模板与旧版逐字节一致

    tb.expectEqual(FileNameTemplate.defaultTemplate, "tShot {datetime}", "默认模板固定")
    tb.expectEqual(FileNameTemplate.fileName(nil, format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "没配模板 → 与旧版命名一致")
    tb.expectEqual(FileNameTemplate.fileName("", format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "空模板 → 回退默认")
    tb.expectEqual(FileNameTemplate.fileName("   ", format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "纯空白模板 → 回退默认")
    tb.expectEqual(FileNameTemplate.fileName("tShot {datetime}", format: .jpeg, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.jpg", "扩展名跟着格式走")

    // MARK: 2) 各个占位符

    let context = FileNameContext(appName: "Xcode", windowTitle: "ContentView.swift", sequence: 7)
    tb.expectEqual(FileNameTemplate.render("{date}", date: date, timeZone: utc), "2026-12-21", "{date} → yyyy-MM-dd")
    tb.expectEqual(FileNameTemplate.render("{time}", date: date, timeZone: utc), "09.58.24", "{time} → HH.mm.ss")
    tb.expectEqual(FileNameTemplate.render("{datetime}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "{datetime} → 日期 + 时间")
    tb.expectEqual(FileNameTemplate.render("S {date} at {time}", date: date, timeZone: utc),
                  "S 2026-12-21 at 09.58.24", "多个占位符混排")
    tb.expectEqual(FileNameTemplate.render("{app}-{title}", date: date, timeZone: utc, context: context),
                  "Xcode-ContentView.swift", "{app} 与 {title}")
    tb.expectEqual(FileNameTemplate.render("shot {seq}", date: date, timeZone: utc, context: context),
                  "shot 7", "{seq} → 序号")
    tb.expectEqual(FileNameTemplate.render("shot {seq}", date: date, timeZone: utc,
                                          context: FileNameContext(sequence: 0)),
                  "shot 1", "{seq} 最小为 1")
    tb.expectEqual(FileNameTemplate.render("{DATETIME}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "占位符大小写不敏感")
    tb.expectEqual(FileNameTemplate.render("{ date }", date: date, timeZone: utc), "2026-12-21",
                  "占位符里的空白忽略")
    tb.expectEqual(FileNameTemplate.render("A {unknown} B", date: date, timeZone: utc), "A {unknown} B",
                  "未知占位符原样保留")
    tb.expectEqual(FileNameTemplate.render("A {date", date: date, timeZone: utc), "A {date",
                  "未闭合的 { 按字面保留")
    tb.expectEqual(FileNameTemplate.render("固定名字", date: date, timeZone: utc), "固定名字",
                  "不含占位符的模板按字面用")
    tb.expectEqual(FileNameTemplate.render("{date}", date: date, timeZone: TimeZone(identifier: "Asia/Shanghai")!),
                  "2026-12-21", "指定时区（日期不变）")
    tb.expectEqual(FileNameTemplate.render("{time}", date: date, timeZone: TimeZone(identifier: "Asia/Shanghai")!),
                  "17.58.24", "指定时区（时间跟着换算）")

    // MARK: 3) 取不到 / 空上下文

    tb.expectEqual(FileNameTemplate.render("{app} {title} {datetime}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "空上下文的 {app} / {title} 渲染成空并清掉多余空白")
    tb.expectEqual(FileNameTemplate.render("{title}", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "渲染结果为空 → 回退默认模板")
    tb.expectEqual(FileNameTemplate.render("   {title}   ", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "只有空白 + 空占位符 → 回退默认模板")
    tb.expectEqual(FileNameTemplate.render("///", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "全是非法字符 → 回退默认模板")

    // MARK: 4) 清洗：路径分隔符 / 控制字符 / 空白折叠

    tb.expectEqual(FileNameTemplate.sanitize("a/b:c"), "a-b-c", "斜杠与冒号换成 -")
    tb.expectEqual(FileNameTemplate.sanitize("a\nb\tc"), "a b c", "换行 / 制表符折成空格")
    tb.expectEqual(FileNameTemplate.sanitize("  a   b  "), "a b", "连续空白并成一个 + 去首尾")
    tb.expectEqual(FileNameTemplate.sanitize("A\u{0B}B"), "A B", "控制字符折成空格")
    tb.expectEqual(FileNameTemplate.render("{title}", date: date, timeZone: utc,
                                          context: FileNameContext(windowTitle: "队列 / 消息：1")),
                  "队列 - 消息-1", "窗口标题里的 / 与 : 被清洗")
    tb.expectEqual(FileNameTemplate.render("shot {app}", date: date, timeZone: utc,
                                          context: FileNameContext(appName: "MyApp")),
                  "shot MyApp", "普通 App 名原样保留")

    // MARK: 5) 长度上限（按 UTF-8 字节截断，不切坏多字节字符）

    tb.expectEqual(FileNameTemplate.limited("abc", maxBytes: 10), "abc", "没超限不截断")
    let longAscii = String(repeating: "a", count: 300)
    tb.expectEqual(FileNameTemplate.limited(longAscii, maxBytes: 200).utf8.count, 200, "ASCII 截到 200 字节")
    let longCJK = String(repeating: "图", count: 120)
    let cut = FileNameTemplate.limited(longCJK)
    tb.expect(cut.utf8.count <= FileNameTemplate.maxStemBytes, "中文按字节上限截断（\(cut.utf8.count) ≤ 200）")
    tb.expect(cut.count * 3 == cut.utf8.count, "截断后仍是完整的中文字符（不出现半个字）")
    tb.expectEqual(FileNameTemplate.limited("abc ", maxBytes: 4), "abc", "截断后去掉尾部空白")
    let longName = FileNameTemplate.render("t" + String(repeating: "x", count: 400) + "{date}",
                                           date: date, timeZone: utc)
    tb.expect(longName.utf8.count <= FileNameTemplate.maxStemBytes, "渲染结果受长度上限保护")

    // MARK: 6) 规范化（设置页输入）

    tb.expect(FileNameTemplate.normalized(nil) == nil, "nil → 用默认")
    tb.expect(FileNameTemplate.normalized("") == nil, "空串 → 用默认")
    tb.expect(FileNameTemplate.normalized("  \n ") == nil, "纯空白 → 用默认")
    tb.expectEqual(FileNameTemplate.normalized("  shot {date}  "), "shot {date}", "去首尾空白后保留模板")
    tb.expectEqual(FileNameTemplate.placeholders, ["datetime", "date", "time", "app", "title", "seq"],
                  "占位符清单稳定")

    // MARK: 7) 偏好持久化：新字段往返 / 老快照兼容 / 边界回退

    let suiteName = "tShot.tests.fileNameTemplate.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var preferences = OutputPreferences.default
    tb.expectEqual(preferences.showsCursorInCapture, false, "默认不拍鼠标指针")
    tb.expect(preferences.fileNameTemplate == nil, "默认没有自定义文件名模板")

    preferences.showsCursorInCapture = true
    preferences.fileNameTemplate = "shot {app}-{date} {seq}"
    OutputPreferencesStore.save(preferences, defaults: defaults)
    let reloaded = OutputPreferencesStore.load(defaults: defaults)
    tb.expectEqual(reloaded.showsCursorInCapture, true, "鼠标指针开关往返保留")
    tb.expectEqual(reloaded.fileNameTemplate, "shot {app}-{date} {seq}", "文件名模板往返保留")
    tb.expectEqual(reloaded, preferences, "整份偏好往返一致")

    // 空白模板存进快照 → 读回当没设过（回退默认模板）
    var blank = OutputPreferences.default
    blank.fileNameTemplate = "   "
    if let data = OutputPreferencesStore.snapshotData(blank) {
        tb.expect(OutputPreferencesStore.preferences(from: data).fileNameTemplate == nil,
                 "空白模板 → 当没设过（回退默认模板）")
    } else {
        tb.expect(false, "空白模板快照应能编码")
    }

    // 老快照（没有这两个字段）→ 不拍鼠标 + 默认模板，其余字段照常
    let legacyJSON = Data(#"{"version":1,"confirmAction":"pin","autoSaveEnabled":true,"imageFormat":"jpeg"}"#.utf8)
    let legacy = OutputPreferencesStore.preferences(from: legacyJSON)
    tb.expectEqual(legacy.confirmAction, .pin, "老快照动作照常读")
    tb.expectEqual(legacy.imageFormat, .jpeg, "老快照图片格式照常读")
    tb.expectEqual(legacy.showsCursorInCapture, false, "老快照没有开关 → 默认关（保持旧行为）")
    tb.expect(legacy.fileNameTemplate == nil, "老快照没有模板 → 默认模板")

    // 损坏 / 未知版本 → 整体回退默认
    defaults.set(Data("nope".utf8), forKey: OutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 回退默认")

    // MARK: 8) 默认命名链路：模板为空时与旧行为逐字节相同

    tb.expectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc, template: nil),
                  "tShot 2026-12-21 09.58.24.png", "ScreenshotOutput 默认名不受模板功能影响")
    tb.expectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc,
                                                   template: "shot {date}",
                                                   context: FileNameContext(sequence: 2)),
                  "shot 2026-12-21.png", "ScreenshotOutput 按模板命名")

    var configured = OutputPreferences.default
    configured.fileNameTemplate = "grab {date} {seq}"
    tb.expectEqual(ScreenshotOutput.saveName(preferences: configured, date: date, timeZone: utc,
                                            context: FileNameContext(sequence: 4)),
                  "grab 2026-12-21 4.png", "按偏好渲染默认名（含 {seq}）")

    // MARK: 8.5) 命名上下文持久化：往返 / 缺字段与坏值回退默认

    if let encoded = try? JSONEncoder().encode(context),
       let roundTripped = try? JSONDecoder().decode(FileNameContext.self, from: encoded) {
        tb.expectEqual(roundTripped, context, "FileNameContext JSON 往返一致")
    } else {
        tb.expect(false, "FileNameContext 编解码应成功")
    }
    if let partial = try? JSONDecoder().decode(FileNameContext.self, from: Data(#"{"sequence":0}"#.utf8)) {
        tb.expectEqual(partial.appName, "", "缺 appName → 空串")
        tb.expectEqual(partial.windowTitle, "", "缺 windowTitle → 空串")
        tb.expectEqual(partial.sequence, 1, "sequence=0 → 钳到 1")
    } else {
        tb.expect(false, "FileNameContext 缺字段应能宽松解码")
    }
    if let malformed = try? JSONDecoder().decode(FileNameContext.self, from: Data(#"{"appName":42,"windowTitle":true}"#.utf8)) {
        tb.expectEqual(malformed, .empty, "坏类型字段 → 全部回退默认")
    } else {
        tb.expect(false, "FileNameContext 坏字段应回退默认而不是抛错")
    }

    // MARK: 9) 命名上下文：从窗口列表里挑前台 App 最前面那个普通窗口的标题

    let windowList: [[String: Any]] = [
        ["kCGWindowOwnerPID": 999, "kCGWindowLayer": 0, "kCGWindowName": "别人的窗口", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true],
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 25, "kCGWindowName": "浮动面板", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true],
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "第一个普通窗口", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true],
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "后面的窗口", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true]
    ]
    tb.expectEqual(CaptureNamingContext.windowTitle(in: windowList, targetPID: 4242), "第一个普通窗口",
                  "取该进程最前面的普通窗口标题")
    tb.expectEqual(CaptureNamingContext.windowTitle(in: windowList, targetPID: 1), "", "找不到该进程 → 空串")
    let untitled: [[String: Any]] = [
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowAlpha": 1.0, "kCGWindowIsOnscreen": true],
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "有标题的", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true]
    ]
    tb.expectEqual(CaptureNamingContext.windowTitle(in: untitled, targetPID: 4242), "有标题的",
                  "没有标题的窗口跳过，继续往后找")
    let transparent: [[String: Any]] = [
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "透明的", "kCGWindowAlpha": 0.0,
         "kCGWindowIsOnscreen": true]
    ]
    tb.expectEqual(CaptureNamingContext.windowTitle(in: transparent, targetPID: 4242), "",
                  "全透明的窗口不算")
    tb.expectEqual(CaptureNamingContext.windowTitle(in: [], targetPID: 4242), "", "空列表 → 空串")

    // 序号递增
    CaptureNamingContext.resetSequence()
    tb.expectEqual(CaptureNamingContext.nextSequence(), 1, "序号从 1 开始")
    tb.expectEqual(CaptureNamingContext.nextSequence(), 2, "序号递增")
    CaptureNamingContext.resetSequence()
    tb.expectEqual(CaptureNamingContext.nextSequence(), 1, "reset 后重新从 1 开始")

    // 上下文里的标题会先清洗（斜杠 / 冒号）
    let dirtyList: [[String: Any]] = [
        ["kCGWindowOwnerPID": 7, "kCGWindowLayer": 0, "kCGWindowName": "a/b:c", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true]
    ]
    tb.expectEqual(CaptureNamingContext.windowTitle(in: dirtyList, targetPID: 7), "a-b-c",
                  "上下文标题已清洗成合法文件名片段")

    if tb.failures == 0 {
        print("✅ 文件名模板 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 文件名模板 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
