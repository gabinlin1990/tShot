import Cocoa

// 文件名模板单测：占位符解析 / 渲染 / 非法字符与长度 / 回退默认 / 偏好持久化（含老快照兼容）
private var fnFailures = 0
private var fnChecks = 0

private func fnExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    fnChecks += 1
    if !condition {
        fnFailures += 1
        print("  ✗ FileNameTemplateTests.swift:\(line)  \(message)")
    }
}

private func fnExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    fnExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runFileNameTemplateTests() -> Int {
    fnFailures = 0
    fnChecks = 0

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

    fnExpectEqual(FileNameTemplate.defaultTemplate, "tShot {datetime}", "默认模板固定")
    fnExpectEqual(FileNameTemplate.fileName(nil, format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "没配模板 → 与旧版命名一致")
    fnExpectEqual(FileNameTemplate.fileName("", format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "空模板 → 回退默认")
    fnExpectEqual(FileNameTemplate.fileName("   ", format: .png, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.png", "纯空白模板 → 回退默认")
    fnExpectEqual(FileNameTemplate.fileName("tShot {datetime}", format: .jpeg, date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24.jpeg", "扩展名跟着格式走")

    // MARK: 2) 各个占位符

    let context = FileNameContext(appName: "Xcode", windowTitle: "ContentView.swift", sequence: 7)
    fnExpectEqual(FileNameTemplate.render("{date}", date: date, timeZone: utc), "2026-12-21", "{date} → yyyy-MM-dd")
    fnExpectEqual(FileNameTemplate.render("{time}", date: date, timeZone: utc), "09.58.24", "{time} → HH.mm.ss")
    fnExpectEqual(FileNameTemplate.render("{datetime}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "{datetime} → 日期 + 时间")
    fnExpectEqual(FileNameTemplate.render("S {date} at {time}", date: date, timeZone: utc),
                  "S 2026-12-21 at 09.58.24", "多个占位符混排")
    fnExpectEqual(FileNameTemplate.render("{app}-{title}", date: date, timeZone: utc, context: context),
                  "Xcode-ContentView.swift", "{app} 与 {title}")
    fnExpectEqual(FileNameTemplate.render("shot {seq}", date: date, timeZone: utc, context: context),
                  "shot 7", "{seq} → 序号")
    fnExpectEqual(FileNameTemplate.render("shot {seq}", date: date, timeZone: utc,
                                          context: FileNameContext(sequence: 0)),
                  "shot 1", "{seq} 最小为 1")
    fnExpectEqual(FileNameTemplate.render("{DATETIME}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "占位符大小写不敏感")
    fnExpectEqual(FileNameTemplate.render("{ date }", date: date, timeZone: utc), "2026-12-21",
                  "占位符里的空白忽略")
    fnExpectEqual(FileNameTemplate.render("A {unknown} B", date: date, timeZone: utc), "A {unknown} B",
                  "未知占位符原样保留")
    fnExpectEqual(FileNameTemplate.render("A {date", date: date, timeZone: utc), "A {date",
                  "未闭合的 { 按字面保留")
    fnExpectEqual(FileNameTemplate.render("固定名字", date: date, timeZone: utc), "固定名字",
                  "不含占位符的模板按字面用")
    fnExpectEqual(FileNameTemplate.render("{date}", date: date, timeZone: TimeZone(identifier: "Asia/Shanghai")!),
                  "2026-12-21", "指定时区（日期不变）")
    fnExpectEqual(FileNameTemplate.render("{time}", date: date, timeZone: TimeZone(identifier: "Asia/Shanghai")!),
                  "17.58.24", "指定时区（时间跟着换算）")

    // MARK: 3) 取不到 / 空上下文

    fnExpectEqual(FileNameTemplate.render("{app} {title} {datetime}", date: date, timeZone: utc),
                  "2026-12-21 09.58.24", "空上下文的 {app} / {title} 渲染成空并清掉多余空白")
    fnExpectEqual(FileNameTemplate.render("{title}", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "渲染结果为空 → 回退默认模板")
    fnExpectEqual(FileNameTemplate.render("   {title}   ", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "只有空白 + 空占位符 → 回退默认模板")
    fnExpectEqual(FileNameTemplate.render("///", date: date, timeZone: utc),
                  "tShot 2026-12-21 09.58.24", "全是非法字符 → 回退默认模板")

    // MARK: 4) 清洗：路径分隔符 / 控制字符 / 空白折叠

    fnExpectEqual(FileNameTemplate.sanitize("a/b:c"), "a-b-c", "斜杠与冒号换成 -")
    fnExpectEqual(FileNameTemplate.sanitize("a\nb\tc"), "a b c", "换行 / 制表符折成空格")
    fnExpectEqual(FileNameTemplate.sanitize("  a   b  "), "a b", "连续空白并成一个 + 去首尾")
    fnExpectEqual(FileNameTemplate.sanitize("A\u{0B}B"), "A B", "控制字符折成空格")
    fnExpectEqual(FileNameTemplate.render("{title}", date: date, timeZone: utc,
                                          context: FileNameContext(windowTitle: "队列 / 消息：1")),
                  "队列 - 消息-1", "窗口标题里的 / 与 : 被清洗")
    fnExpectEqual(FileNameTemplate.render("shot {app}", date: date, timeZone: utc,
                                          context: FileNameContext(appName: "MyApp")),
                  "shot MyApp", "普通 App 名原样保留")

    // MARK: 5) 长度上限（按 UTF-8 字节截断，不切坏多字节字符）

    fnExpectEqual(FileNameTemplate.limited("abc", maxBytes: 10), "abc", "没超限不截断")
    let longAscii = String(repeating: "a", count: 300)
    fnExpectEqual(FileNameTemplate.limited(longAscii, maxBytes: 200).utf8.count, 200, "ASCII 截到 200 字节")
    let longCJK = String(repeating: "图", count: 120)
    let cut = FileNameTemplate.limited(longCJK)
    fnExpect(cut.utf8.count <= FileNameTemplate.maxStemBytes, "中文按字节上限截断（\(cut.utf8.count) ≤ 200）")
    fnExpect(cut.count * 3 == cut.utf8.count, "截断后仍是完整的中文字符（不出现半个字）")
    fnExpectEqual(FileNameTemplate.limited("abc ", maxBytes: 4), "abc", "截断后去掉尾部空白")
    let longName = FileNameTemplate.render("t" + String(repeating: "x", count: 400) + "{date}",
                                           date: date, timeZone: utc)
    fnExpect(longName.utf8.count <= FileNameTemplate.maxStemBytes, "渲染结果受长度上限保护")

    // MARK: 6) 规范化（设置页输入）

    fnExpect(FileNameTemplate.normalized(nil) == nil, "nil → 用默认")
    fnExpect(FileNameTemplate.normalized("") == nil, "空串 → 用默认")
    fnExpect(FileNameTemplate.normalized("  \n ") == nil, "纯空白 → 用默认")
    fnExpectEqual(FileNameTemplate.normalized("  shot {date}  "), "shot {date}", "去首尾空白后保留模板")
    fnExpectEqual(FileNameTemplate.placeholders, ["datetime", "date", "time", "app", "title", "seq"],
                  "占位符清单稳定")

    // MARK: 7) 偏好持久化：新字段往返 / 老快照兼容 / 边界回退

    let suiteName = "tShot.tests.fileNameTemplate.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var preferences = OutputPreferences.default
    fnExpectEqual(preferences.showsCursorInCapture, false, "默认不拍鼠标指针")
    fnExpect(preferences.fileNameTemplate == nil, "默认没有自定义文件名模板")

    preferences.showsCursorInCapture = true
    preferences.fileNameTemplate = "shot {app}-{date} {seq}"
    OutputPreferencesStore.save(preferences, defaults: defaults)
    let reloaded = OutputPreferencesStore.load(defaults: defaults)
    fnExpectEqual(reloaded.showsCursorInCapture, true, "鼠标指针开关往返保留")
    fnExpectEqual(reloaded.fileNameTemplate, "shot {app}-{date} {seq}", "文件名模板往返保留")
    fnExpectEqual(reloaded, preferences, "整份偏好往返一致")

    // 空白模板存进快照 → 读回当没设过（回退默认模板）
    var blank = OutputPreferences.default
    blank.fileNameTemplate = "   "
    if let data = OutputPreferencesStore.snapshotData(blank) {
        fnExpect(OutputPreferencesStore.preferences(from: data).fileNameTemplate == nil,
                 "空白模板 → 当没设过（回退默认模板）")
    } else {
        fnExpect(false, "空白模板快照应能编码")
    }

    // 老快照（没有这两个字段）→ 不拍鼠标 + 默认模板，其余字段照常
    let legacyJSON = Data(#"{"version":1,"confirmAction":"pin","autoSaveEnabled":true,"imageFormat":"jpeg"}"#.utf8)
    let legacy = OutputPreferencesStore.preferences(from: legacyJSON)
    fnExpectEqual(legacy.confirmAction, .pin, "老快照动作照常读")
    fnExpectEqual(legacy.imageFormat, .jpeg, "老快照图片格式照常读")
    fnExpectEqual(legacy.showsCursorInCapture, false, "老快照没有开关 → 默认关（保持旧行为）")
    fnExpect(legacy.fileNameTemplate == nil, "老快照没有模板 → 默认模板")

    // 损坏 / 未知版本 → 整体回退默认
    defaults.set(Data("nope".utf8), forKey: OutputPreferencesStore.defaultPersistenceKey)
    fnExpectEqual(OutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 回退默认")

    // MARK: 8) 默认命名链路：模板为空时与旧行为逐字节相同

    fnExpectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc, template: nil),
                  "tShot 2026-12-21 09.58.24.png", "ScreenshotOutput 默认名不受模板功能影响")
    fnExpectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc,
                                                   template: "shot {date}",
                                                   context: FileNameContext(sequence: 2)),
                  "shot 2026-12-21.png", "ScreenshotOutput 按模板命名")

    var configured = OutputPreferences.default
    configured.fileNameTemplate = "grab {date} {seq}"
    fnExpectEqual(ScreenshotOutput.saveName(preferences: configured, date: date, timeZone: utc,
                                            context: FileNameContext(sequence: 4)),
                  "grab 2026-12-21 4.png", "按偏好渲染默认名（含 {seq}）")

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
    fnExpectEqual(CaptureNamingContext.windowTitle(in: windowList, targetPID: 4242), "第一个普通窗口",
                  "取该进程最前面的普通窗口标题")
    fnExpectEqual(CaptureNamingContext.windowTitle(in: windowList, targetPID: 1), "", "找不到该进程 → 空串")
    let untitled: [[String: Any]] = [
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowAlpha": 1.0, "kCGWindowIsOnscreen": true],
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "有标题的", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true]
    ]
    fnExpectEqual(CaptureNamingContext.windowTitle(in: untitled, targetPID: 4242), "有标题的",
                  "没有标题的窗口跳过，继续往后找")
    let transparent: [[String: Any]] = [
        ["kCGWindowOwnerPID": 4242, "kCGWindowLayer": 0, "kCGWindowName": "透明的", "kCGWindowAlpha": 0.0,
         "kCGWindowIsOnscreen": true]
    ]
    fnExpectEqual(CaptureNamingContext.windowTitle(in: transparent, targetPID: 4242), "",
                  "全透明的窗口不算")
    fnExpectEqual(CaptureNamingContext.windowTitle(in: [], targetPID: 4242), "", "空列表 → 空串")

    // 序号递增
    CaptureNamingContext.resetSequence()
    fnExpectEqual(CaptureNamingContext.nextSequence(), 1, "序号从 1 开始")
    fnExpectEqual(CaptureNamingContext.nextSequence(), 2, "序号递增")
    CaptureNamingContext.resetSequence()
    fnExpectEqual(CaptureNamingContext.nextSequence(), 1, "reset 后重新从 1 开始")

    // 上下文里的标题会先清洗（斜杠 / 冒号）
    let dirtyList: [[String: Any]] = [
        ["kCGWindowOwnerPID": 7, "kCGWindowLayer": 0, "kCGWindowName": "a/b:c", "kCGWindowAlpha": 1.0,
         "kCGWindowIsOnscreen": true]
    ]
    fnExpectEqual(CaptureNamingContext.windowTitle(in: dirtyList, targetPID: 7), "a-b-c",
                  "上下文标题已清洗成合法文件名片段")

    if fnFailures == 0 {
        print("✅ 文件名模板 \(fnChecks) 项断言全部通过")
    } else {
        print("❌ 文件名模板 \(fnFailures)/\(fnChecks) 项断言失败")
    }
    return fnFailures
}
