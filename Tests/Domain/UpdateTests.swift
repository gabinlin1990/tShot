import Foundation
import AppKit

// 自建更新器纯逻辑单测：SemVer 解析/比较、UpdateFeed（appcast.json）解析校验、minOS 兼容判断
private var upFailures = 0
private var upChecks = 0

private func upExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    upChecks += 1
    if !condition {
        upFailures += 1
        print("  ✗ UpdateTests.swift:\(line)  \(message)")
    }
}

private func upExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    upExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private let upSha = String(repeating: "a1", count: 32)   // 64 位 hex

private func upFeedJSON(version: String = "1.0.1", zipURL: String = "https://example.com/tShot-1.0.1.zip",
                        sha: String = upSha, minOS: String? = "14.0", notes: String? = "修复问题",
                        history: String? = nil) -> Data {
    var fields: [String] = [
        "\"version\":\"\(version)\"",
        "\"zipURL\":\"\(zipURL)\"",
        "\"sha256\":\"\(sha)\""
    ]
    if let minOS { fields.append("\"minOS\":\"\(minOS)\"") }
    if let notes { fields.append("\"notes\":\"\(notes)\"") }
    if let history { fields.append("\"history\":\(history)") }
    return Data("{\n\(fields.joined(separator: ",\n"))\n}".utf8)
}

func runUpdateTests() -> Int {
    upFailures = 0
    upChecks = 0

    // ============================================================
    // MARK: - 0) 测试用假 App bundle 工具（UpdateInstall 用）
    // ============================================================

    func upMarker(in app: URL) -> String {
        (try? String(contentsOf: app.appendingPathComponent("Contents/MacOS/marker.txt"), encoding: .utf8)) ?? ""
    }
    func upMakeTestBundle(at app: URL, bundleID: String, marker: String) {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>\(bundleID)</string>
        <key>CFBundleName</key><string>tShot</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        try? plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        try? marker.write(to: macOS.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
    }

    // ============================================================
    // MARK: - 1) SemVer 解析
    // ============================================================

    let v = SemVer("1.2.3")
    upExpectEqual(v?.major, 1, "1.2.3 major")
    upExpectEqual(v?.minor, 2, "1.2.3 minor")
    upExpectEqual(v?.patch, 3, "1.2.3 patch")
    upExpectEqual(v?.string, "1.2.3", "规范串")

    upExpectEqual(SemVer("v1.2.3")?.string, "1.2.3", "前缀 v 忽略")
    upExpectEqual(SemVer("V2.0.1")?.string, "2.0.1", "前缀 V 忽略")
    upExpectEqual(SemVer("1.2")?.string, "1.2.0", "缺 patch → 补 0")
    upExpectEqual(SemVer("3")?.string, "3.0.0", "缺 minor/patch → 补 0")
    upExpectEqual(SemVer("  1.2.3  ")?.string, "1.2.3", "前后空白忽略")
    upExpectEqual(SemVer("1.2.3-beta.1")?.string, "1.2.3", "预发布后缀忽略")
    upExpectEqual(SemVer("1.2.3+build.7")?.string, "1.2.3", "构建后缀忽略")
    upExpectEqual(SemVer("0.0.0")?.string, "0.0.0", "0.0.0 合法")

    upExpect(SemVer("") == nil, "空串 → nil")
    upExpect(SemVer("1.2.3.4") == nil, "四段 → nil")
    upExpect(SemVer("1.a.3") == nil, "非数字 → nil")
    upExpect(SemVer("1..3") == nil, "空段 → nil")
    upExpect(SemVer("1.2.x") == nil, "字母段 → nil")
    upExpect(SemVer("1.2.3 ") != nil, "尾部空白可解析")
    upExpect(SemVer("-1.0.0") == nil, "负号 → nil")
    upExpect(SemVer("1.2.3-") != nil, "空的预发布段也能解析（只取主版本）")

    // ============================================================
    // MARK: - 2) SemVer 比较 / isNewer（按数字段比，别按字符串比）
    // ============================================================

    upExpect(SemVer("1.0.10")! > SemVer("1.0.9")!, "1.0.10 > 1.0.9（不是字符串比较）")
    upExpect(SemVer("1.10.0")! > SemVer("1.9.9")!, "1.10.0 > 1.9.9")
    upExpect(SemVer("2.0.0")! > SemVer("1.99.99")!, "2.0.0 > 1.99.99")
    upExpect(!(SemVer("1.2.3")! > SemVer("1.2.3")!), "相同版本不大于")
    upExpect(SemVer("1.2.3")! < SemVer("1.2.4")!, "patch 小则小于")
    upExpectEqual(SemVer("1.2")!, SemVer("1.2.0"), "1.2 == 1.2.0")

    upExpect(SemVer.isNewer(current: "1.0.0", latest: "1.0.1"), "1.0.1 比 1.0.0 新")
    upExpect(!SemVer.isNewer(current: "1.0.1", latest: "1.0.1"), "同版本不是新版")
    upExpect(!SemVer.isNewer(current: "1.1.0", latest: "1.0.9"), "本地更新 → 不提示")
    upExpect(!SemVer.isNewer(current: "bad", latest: "1.0.1"), "本地版本非法 → false（保守）")
    upExpect(!SemVer.isNewer(current: "1.0.0", latest: "bad"), "远端版本非法 → false")
    upExpect(SemVer.isNewer(current: "0.9.9", latest: "v1.0.0"), "远端带 v 也能比")

    // ============================================================
    // MARK: - 3) UpdateFeed 解析（appcast.json）
    // ============================================================

    guard let feed = UpdateFeed.parse(upFeedJSON()) else {
        upExpect(false, "合法 appcast.json 应能解析")
        print("❌ UpdateTests \(upFailures)/\(upChecks) 项断言失败")
        return upFailures
    }
    upExpectEqual(feed.version, "1.0.1", "解析 version")
    upExpectEqual(feed.minOS, "14.0", "解析 minOS")
    upExpectEqual(feed.zipURL.absoluteString, "https://example.com/tShot-1.0.1.zip", "解析 zipURL")
    upExpectEqual(feed.sha256, upSha, "解析 sha256")
    upExpectEqual(feed.notes, "修复问题", "解析 notes")

    // 可选字段：minOS / notes 缺失
    let minimal = UpdateFeed.parse(upFeedJSON(minOS: nil, notes: nil))
    upExpect(minimal != nil, "缺 minOS / notes 也能解析")
    upExpect(minimal?.minOS == nil, "缺 minOS → nil")
    upExpectEqual(minimal?.notes, "", "缺 notes → 空串")

    // notes 首尾空白被 trim
    upExpectEqual(UpdateFeed.parse(upFeedJSON(notes: "  hi  "))?.notes, "hi", "notes 首尾空白 trim")

    // SHA 大写 + 空白 → 统一小写
    let upperSha = String(repeating: "A1", count: 32)
    upExpectEqual(UpdateFeed.parse(upFeedJSON(sha: " \(upperSha) "))?.sha256, upSha, "SHA 大写/空白归一为小写")

    // 非法输入 → nil
    upExpect(UpdateFeed.parse(Data("not json".utf8)) == nil, "非 JSON → nil")
    upExpect(UpdateFeed.parse(Data()) == nil, "空数据 → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(version: "abc")) == nil, "版本号非法 → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(version: "")) == nil, "版本号空 → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(zipURL: "ftp://example.com/a.zip")) == nil, "非 http(s) → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(zipURL: "file:///tmp/a.zip")) == nil, "file:// → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(zipURL: "not a url")) == nil, "非法 URL → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(zipURL: "https:///a.zip")) == nil, "缺 host → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(sha: "abc")) == nil, "SHA 太短 → nil")
    upExpect(UpdateFeed.parse(upFeedJSON(sha: String(repeating: "z", count: 64))) == nil, "SHA 非 hex → nil")
    let missingSha = Data(#"{"version":"1.0.1","zipURL":"https://example.com/a.zip"}"#.utf8)
    upExpect(UpdateFeed.parse(missingSha) == nil, "缺 sha256 → nil")
    let missingURL = Data(#"{"version":"1.0.1","sha256":"\#(upSha)"}"#.utf8)
    upExpect(UpdateFeed.parse(missingURL) == nil, "缺 zipURL → nil")
    let httpFeed = UpdateFeed.parse(upFeedJSON(zipURL: "http://example.com/a.zip"))
    upExpect(httpFeed != nil, "http 也允许（本地调试）")

    // ============================================================
    // MARK: - 3.5) 跨版本更新说明（history / notesSince）+ 说明排版
    // ============================================================

    let historyJSON = "[{\"version\":\"1.0.21\",\"notes\":\"### 修复\\n- 新东西\"},"
        + "{\"version\":\"1.0.20\",\"notes\":\"- 内存优化\"},"
        + "{\"version\":\"1.0.19\",\"notes\":\"- 预览变清\"},"
        + "{\"version\":\"1.0.18\",\"notes\":\"- OCR 隔离\"},"
        + "{\"version\":\"1.0.17\",\"notes\":\"- 旧版本\"}]"
    let historyFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.21", notes: "简短说明", history: historyJSON))
    upExpect(historyFeed != nil, "带 history 的 appcast 可解析")
    upExpectEqual(historyFeed?.history.count, 5, "解析 history 5 条")

    // 1.0.18 → 1.0.21：只列 1.0.21 / 1.0.20 / 1.0.19（新→旧）
    let cross = historyFeed?.notesSince(currentVersion: "1.0.18") ?? []
    upExpectEqual(cross.map(\.version), ["1.0.21", "1.0.20", "1.0.19"], "跨 3 个版本：按新→旧列出全部")
    upExpectEqual(cross.first?.notes.contains("新东西"), true, "目标版本用 history 里的详细说明")

    let adjacent = historyFeed?.notesSince(currentVersion: "1.0.20") ?? []
    upExpectEqual(adjacent.map(\.version), ["1.0.21"], "相邻版本只列目标版")

    let oldClient = historyFeed?.notesSince(currentVersion: "0.9.0") ?? []
    upExpectEqual(oldClient.map(\.version), ["1.0.21", "1.0.20", "1.0.19", "1.0.18", "1.0.17"], "老版本升级 → 列出全部历史版本")
    let unparsable = historyFeed?.notesSince(currentVersion: "abc") ?? []
    upExpectEqual(unparsable.map(\.version), ["1.0.21"], "当前版本解析不了 → 只给目标版")

    // 老 appcast（无 history）：退回只有最新 notes
    let legacy = feed.notesSince(currentVersion: "1.0.0")
    upExpectEqual(legacy.map(\.version), ["1.0.1"], "老 appcast 只能给最新版说明")
    upExpectEqual(legacy.first?.notes, "修复问题", "老 appcast 用 notes 作为说明")

    // history 里没包含目标版本 → 用 notes 补在最前
    let partialHistory = "[{\"version\":\"1.0.20\",\"notes\":\"- 中间版本\"}]"
    let partial = UpdateFeed.parse(upFeedJSON(version: "1.0.21", notes: "摘要", history: partialHistory))
    let partialEntries = partial?.notesSince(currentVersion: "1.0.18") ?? []
    upExpectEqual(partialEntries.map(\.version), ["1.0.21", "1.0.20"], "缺目标版 → notes 补最前")
    upExpectEqual(partialEntries.first?.notes, "摘要", "补的目标版用 notes")

    // history 里的非法条目被忽略（不挡解析）
    let badHistory = "[{\"version\":\"abc\",\"notes\":\"坏版本\"},{\"version\":\"1.0.20\",\"notes\":\"\"},{\"version\":\"1.0.19\",\"notes\":\"- ok\"}]"
    let badFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.20", history: badHistory))
    upExpectEqual(badFeed?.history.map(\.version), ["1.0.19"], "history 非法/空正文条目被忽略")

    // 排版：小标题 / 列表 / 行内加粗 / 代码 能排出来，且不留 markdown 标记
    let notesAttr = UpdateNotesFormatter.attributedMarkdown("### 修复\n- 修了 **边框** 问题\n- 改了 `CanvasBuffer`\n普通段落")
    let notesText = notesAttr.string
    upExpect(notesText.contains("修复"), "排版含标题文字")
    upExpect(!notesText.contains("#"), "标题不留 # 标记")
    upExpect(notesText.contains("•"), "列表项加 • 前缀")
    upExpect(!notesText.contains("**"), "加粗标记被吃掉")
    upExpect(!notesText.contains("`"), "代码标记被吃掉")
    upExpect(notesText.contains("边框") && notesText.contains("CanvasBuffer"), "行内文字保留")

    // 多版本拼接：每个版本带 vX.Y.Z 小标题、新版在前
    let multi = UpdateNotesFormatter.attributedNotes(entries: [
        .init(version: "1.0.21", notes: "- 新"),
        .init(version: "1.0.20", notes: "- 旧")
    ]).string
    upExpect(multi.contains("v1.0.21") && multi.contains("v1.0.20"), "多版本各有版本小标题")
    if let newRange = multi.range(of: "v1.0.21"), let oldRange = multi.range(of: "v1.0.20") {
        upExpect(newRange.lowerBound < oldRange.lowerBound, "新版本在前")
    } else {
        upExpect(false, "找不到版本小标题")
    }

    // ============================================================
    // MARK: - 4) minOS 兼容判断
    // ============================================================

    upExpect(feed.isCompatible(withSystemVersion: "14.5.0"), "系统 14.5 ≥ 最低 14.0 → 兼容")
    upExpect(feed.isCompatible(withSystemVersion: "14.0.0"), "刚好等于最低版本 → 兼容")
    upExpect(!feed.isCompatible(withSystemVersion: "13.6.0"), "系统低于最低版本 → 不兼容")
    upExpect(feed.isCompatible(withSystemVersion: "15.0"), "系统更新 → 兼容")
    upExpect(feed.isCompatible(withSystemVersion: "bad"), "系统版本解析失败 → 不挡（true）")
    let noMin = UpdateFeed(version: "1.0.1", minOS: nil, zipURL: URL(string: "https://example.com/a.zip")!,
                           sha256: upSha, notes: "")
    upExpect(noMin.isCompatible(withSystemVersion: "12.0"), "没写 minOS → 不限制")
    let badMin = UpdateFeed(version: "1.0.1", minOS: "abc", zipURL: URL(string: "https://example.com/a.zip")!,
                            sha256: upSha, notes: "")
    upExpect(badMin.isCompatible(withSystemVersion: "12.0"), "minOS 非法 → 不限制")

    // 错误描述非空
    upExpect(UpdateError.checksumMismatch.errorDescription?.isEmpty == false, "校验失败有描述")
    upExpect(UpdateError.unzipFailed.errorDescription?.isEmpty == false, "解压失败有描述")
    upExpect(UpdateError.bundleMismatch.errorDescription?.isEmpty == false, "bundle 不匹配有描述")

    // ============================================================
    // MARK: - 6) 自动安装（UpdateInstall）：换掉旧 App、失败不动旧 App、清理旧备份
    // ============================================================

    let fm = FileManager.default
    let installRoot = fm.temporaryDirectory.appendingPathComponent("tShot-install-test-\(UUID().uuidString)",
                                                                   isDirectory: true)
    let appsDir = installRoot.appendingPathComponent("apps", isDirectory: true)
    let backupDir = installRoot.appendingPathComponent("backup", isDirectory: true)
    try? fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

    let oldApp = appsDir.appendingPathComponent("tShot.app", isDirectory: true)
    upMakeTestBundle(at: oldApp, bundleID: "io.test.tshot", marker: "old")
    let newApp = installRoot.appendingPathComponent("new/tShot.app", isDirectory: true)
    upMakeTestBundle(at: newApp, bundleID: "io.test.tshot", marker: "new")

    // 正常安装：旧 App 被换成新的，旧 App 进备份目录，暂存目录不残留
    do {
        let result = try UpdateInstall.install(newApp: newApp, replacing: oldApp, backupDirectory: backupDir)
        upExpectEqual(result.appURL.standardizedFileURL.path, oldApp.standardizedFileURL.path, "装回原位")
        upExpectEqual(upMarker(in: oldApp), "new", "原位已是新版本")
        upExpectEqual(upMarker(in: result.backupURL.appendingPathComponent("tShot.app")), "old", "旧版本进了备份")
        let leftovers = (try? fm.contentsOfDirectory(atPath: appsDir.path)) ?? []
        upExpect(leftovers == ["tShot.app"], "目标目录只剩 tShot.app（暂存目录已清）实际 \(leftovers)")
    } catch {
        upExpect(false, "正常安装不应抛错：\(error)")
    }

    // bundle id 不一致 → 不装，旧 App 原样保留
    let wrongApp = installRoot.appendingPathComponent("wrong/tShot.app", isDirectory: true)
    upMakeTestBundle(at: wrongApp, bundleID: "io.test.other", marker: "wrong")
    do {
        _ = try UpdateInstall.install(newApp: wrongApp, replacing: oldApp, backupDirectory: backupDir)
        upExpect(false, "bundle id 不一致应抛 bundleIDMismatch")
    } catch let error as UpdateInstallError {
        upExpectEqual(error, .bundleIDMismatch, "抛 bundleIDMismatch")
        upExpectEqual(upMarker(in: oldApp), "new", "旧 App 未被改动")
    } catch {
        upExpect(false, "抛了别的错：\(error)")
    }

    // 清理旧备份：够旧的删、刚建的留
    let staleBackup = backupDir.appendingPathComponent(UpdateInstall.backupPrefix + "stale", isDirectory: true)
    let freshBackup = backupDir.appendingPathComponent(UpdateInstall.backupPrefix + "fresh", isDirectory: true)
    try? fm.createDirectory(at: staleBackup, withIntermediateDirectories: true)
    try? fm.createDirectory(at: freshBackup, withIntermediateDirectories: true)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staleBackup.path)
    UpdateInstall.cleanupStaleBackups(in: backupDir, olderThan: 60)
    upExpect(!fm.fileExists(atPath: staleBackup.path), "超过 60 秒的旧备份被清掉")
    upExpect(fm.fileExists(atPath: freshBackup.path), "刚建的备份先留着")
    upExpect(UpdateInstallError.bundleIDMismatch.errorDescription?.isEmpty == false, "安装失败有描述")

    // quarantine 清理：解压出来的 App（含内部文件）上的 com.apple.quarantine 要清干净
    let qBundle = installRoot.appendingPathComponent("quarantine/tShot.app", isDirectory: true)
    upMakeTestBundle(at: qBundle, bundleID: "io.test.tshot", marker: "q")
    let qValue = "0086;00000000;tShot;"
    let qRoot = qBundle.path
    let qInner = qBundle.appendingPathComponent("Contents/MacOS/marker.txt").path
    _ = setxattr(qRoot, "com.apple.quarantine", qValue, qValue.utf8.count, 0, 0)
    _ = setxattr(qInner, "com.apple.quarantine", qValue, qValue.utf8.count, 0, 0)
    upExpect(getxattr(qRoot, "com.apple.quarantine", nil, 0, 0, 0) > 0, "前置：quarantine 已写上（bundle）")
    upExpect(getxattr(qInner, "com.apple.quarantine", nil, 0, 0, 0) > 0, "前置：quarantine 已写上（内部文件）")
    let qLeft = UpdateInstall.stripQuarantine(from: qBundle)
    upExpect(qLeft == 0, "stripQuarantine：清干净时返回 0（没有剩余）")
    upExpect(getxattr(qRoot, "com.apple.quarantine", nil, 0, 0, 0) == -1, "stripQuarantine：App 本体 quarantine 已清")
    upExpect(getxattr(qInner, "com.apple.quarantine", nil, 0, 0, 0) == -1, "stripQuarantine：内部文件 quarantine 已清")
    // 不存在的路径：不崩、返回 0（没有带 quarantine 的文件）
    upExpect(UpdateInstall.stripQuarantine(from: installRoot.appendingPathComponent("does-not-exist.app")) == 0,
             "stripQuarantine：不存在的路径返回 0")

    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 7) App Translocation（只读移植路径）下的安装目标选择
    // ============================================================

    // 普通位置（/Applications 或任意普通目录）→ 就是原位替换
    upExpect(UpdateInstall.installTarget(runningApp: URL(fileURLWithPath: "/Applications/tShot.app"))?.path
                == "/Applications/tShot.app",
             "普通位置 → 原位替换")

    // 移植路径：/…/AppTranslocation/<uuid>/d/tShot.app
    let translocated = URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/UUID/d/tShot.app", isDirectory: true)
    upExpect(UpdateInstall.isTranslocated(translocated), "路径带 /AppTranslocation/ → 识别为移植副本")
    upExpect(!UpdateInstall.isTranslocated(URL(fileURLWithPath: "/Applications/tShot.app")), "普通路径不算移植")
    upExpectEqual(UpdateInstall.relaunchPlan(runningApp: translocated), .delayedOpen,
                  "当前实例在 AppTranslocation → 延迟 open + 先退出（否则 EBUSY/-47）")
    upExpectEqual(UpdateInstall.relaunchPlan(runningApp: URL(fileURLWithPath: "/Applications/tShot.app")), .direct,
                  "当前实例在 /Applications → 直接打开新版本")

    // 移植副本在「应用程序」里有同名同 id 的 App → 自动改装到 /Applications/tShot.app
    let transRoot = fm.temporaryDirectory.appendingPathComponent("tShot-transloc-test-\(UUID().uuidString)", isDirectory: true)
    let fakeApps = transRoot.appendingPathComponent("Applications", isDirectory: true)
    let transRunning = transRoot.appendingPathComponent("AppTranslocation/UUID/d/tShot.app", isDirectory: true)
    upMakeTestBundle(at: transRunning, bundleID: "io.test.tshot", marker: "trans")
    upMakeTestBundle(at: fakeApps.appendingPathComponent("tShot.app", isDirectory: true),
                     bundleID: "io.test.tshot", marker: "apps")
    upExpectEqual(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: fakeApps)?.path,
                  fakeApps.appendingPathComponent("tShot.app").path,
                  "移植副本 + 应用程序有同名同 id App → 改装到 /Applications/tShot.app")

    // 应用程序里没有同名 App / id 不一致 → nil（调用方退回手动安装），不会瞎装到别的位置
    let emptyApps = transRoot.appendingPathComponent("EmptyApps", isDirectory: true)
    try? fm.createDirectory(at: emptyApps, withIntermediateDirectories: true)
    upExpect(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: emptyApps) == nil,
             "移植副本 + 应用程序里没有 tShot.app → nil（退回手动安装）")
    let wrongApps = transRoot.appendingPathComponent("WrongApps", isDirectory: true)
    upMakeTestBundle(at: wrongApps.appendingPathComponent("tShot.app", isDirectory: true),
                     bundleID: "io.test.other", marker: "other")
    upExpect(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: wrongApps) == nil,
             "移植副本 + 应用程序里 App 的 bundle id 不一致 → nil")

    // 清理过期文件：CFNetworkDownload_*.tmp（URLSession 下载残留）也要清
    let staleDownload = installRoot.appendingPathComponent("CFNetworkDownload_abc123.tmp")
    try? fm.createDirectory(at: installRoot, withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: staleDownload)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staleDownload.path)
    UpdateInstall.cleanupStaleBackups(in: installRoot, olderThan: 60)
    upExpect(!fm.fileExists(atPath: staleDownload.path), "超过 60 秒的 CFNetworkDownload_ 残留被清掉")

    try? fm.removeItem(at: transRoot)
    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 8) 重启后是否真的起来了（UpdateInstall.isRelaunched）
    // ============================================================

    let bundle = "io.github.gabinlin1990.tshot"
    upExpect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         running: [(pid: 100, bundleIdentifier: bundle)]),
             "只有自己这个进程 → 还没重启起来")
    upExpect(UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                        running: [(pid: 100, bundleIdentifier: bundle),
                                                  (pid: 200, bundleIdentifier: bundle)]),
             "有另一个同 bundle id 的进程 → 新版本起来了")
    upExpect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         running: [(pid: 200, bundleIdentifier: "com.apple.finder")]),
             "只有别的 App 在跑 → 没起来")
    upExpect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: nil,
                                         running: [(pid: 200, bundleIdentifier: bundle)]),
             "自己的 bundle id 为空 → 不算重启成功")

    // 单实例守卫：同 bundle id 的其它实例（不含自己）
    upExpect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 100, bundleIdentifier: bundle)])
                .isEmpty,
             "只有自己 → 没有要收掉的其它实例")
    upExpect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 100, bundleIdentifier: bundle),
                                                        (pid: 200, bundleIdentifier: bundle)])
                == [200],
             "同 bundle id 的旧实例 → 要收掉它")
    upExpect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 300, bundleIdentifier: "com.apple.finder")])
                .isEmpty,
             "别的 App 不算同实例")
    upExpect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: nil,
                                              running: [(pid: 200, bundleIdentifier: bundle)])
                .isEmpty,
             "自己的 bundle id 为空 → 不动别人")

    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if upFailures == 0 {
        print("✅ 更新器  \(upChecks) 项断言全部通过")
    } else {
        print("❌ 更新器 \(upFailures)/\(upChecks) 项断言失败")
    }
    return upFailures
}
