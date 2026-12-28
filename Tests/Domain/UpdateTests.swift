import Foundation
import AppKit
import CryptoKit

private let tb = TestBed("UpdateTests.swift")

// 自建更新器纯逻辑单测：SemVer 解析/比较、UpdateFeed（appcast.json）解析校验、minOS 兼容判断、
// Gitee 多源解析 / 多源合并 / appcast 签名验签

private let upSha = String(repeating: "a1", count: 32)   // 64 位 hex

/// 测试用 FileManager：让指定目标路径的 moveItem 失败（模拟安装第 4 步 / 回滚失败）
private final class UpFailingMoveFileManager: FileManager {
    var failingDestinationPath: String?

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if let failingDestinationPath, dstURL.standardizedFileURL.path == failingDestinationPath {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: nil)
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}

/// 竞速测试结果收纳（跨线程读写，锁保护）
private final class UpRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _returned: UpdateSourceOutcome?
    private var _returnedAt: TimeInterval = .infinity
    private var _late: [UpdateSourceOutcome] = []

    func setReturned(_ outcome: UpdateSourceOutcome, at elapsed: TimeInterval) {
        lock.lock()
        _returned = outcome
        _returnedAt = elapsed
        lock.unlock()
    }

    var returned: UpdateSourceOutcome? {
        lock.lock()
        defer { lock.unlock() }
        return _returned
    }

    var returnedAt: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return _returnedAt
    }

    func addLate(_ outcome: UpdateSourceOutcome) {
        lock.lock()
        _late.append(outcome)
        lock.unlock()
    }

    var late: [UpdateSourceOutcome] {
        lock.lock()
        defer { lock.unlock() }
        return _late
    }
}

private func upFeedJSON(version: String = "1.0.1", zipURL: String = "https://example.com/tShot-1.0.1.zip",
                        sha: String = upSha, minOS: String? = "14.0", notes: String? = "修复问题",
                        history: String? = nil, zipMirrors: [String]? = nil,
                        signature: String? = nil) -> Data {
    var fields: [String] = [
        "\"version\":\"\(version)\"",
        "\"zipURL\":\"\(zipURL)\"",
        "\"sha256\":\"\(sha)\""
    ]
    if let minOS { fields.append("\"minOS\":\"\(minOS)\"") }
    if let notes { fields.append("\"notes\":\"\(notes)\"") }
    if let history { fields.append("\"history\":\(history)") }
    if let zipMirrors {
        fields.append("\"zipMirrors\":[\(zipMirrors.map { "\"\($0)\"" }.joined(separator: ","))]")
    }
    if let signature { fields.append("\"signature\":\"\(signature)\"") }
    return Data("{\n\(fields.joined(separator: ",\n"))\n}".utf8)
}

func runUpdateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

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
    tb.expectEqual(v?.major, 1, "1.2.3 major")
    tb.expectEqual(v?.minor, 2, "1.2.3 minor")
    tb.expectEqual(v?.patch, 3, "1.2.3 patch")
    tb.expectEqual(v?.string, "1.2.3", "规范串")

    tb.expectEqual(SemVer("v1.2.3")?.string, "1.2.3", "前缀 v 忽略")
    tb.expectEqual(SemVer("V2.0.1")?.string, "2.0.1", "前缀 V 忽略")
    tb.expectEqual(SemVer("1.2")?.string, "1.2.0", "缺 patch → 补 0")
    tb.expectEqual(SemVer("3")?.string, "3.0.0", "缺 minor/patch → 补 0")
    tb.expectEqual(SemVer("  1.2.3  ")?.string, "1.2.3", "前后空白忽略")
    tb.expectEqual(SemVer("1.2.3-beta.1")?.string, "1.2.3", "预发布后缀忽略")
    tb.expectEqual(SemVer("1.2.3+build.7")?.string, "1.2.3", "构建后缀忽略")
    tb.expectEqual(SemVer("0.0.0")?.string, "0.0.0", "0.0.0 合法")

    tb.expect(SemVer("") == nil, "空串 → nil")
    tb.expect(SemVer("1.2.3.4") == nil, "四段 → nil")
    tb.expect(SemVer("1.a.3") == nil, "非数字 → nil")
    tb.expect(SemVer("1..3") == nil, "空段 → nil")
    tb.expect(SemVer("1.2.x") == nil, "字母段 → nil")
    tb.expect(SemVer("1.2.3 ") != nil, "尾部空白可解析")
    tb.expect(SemVer("-1.0.0") == nil, "负号 → nil")
    tb.expect(SemVer("1.2.3-") != nil, "空的预发布段也能解析（只取主版本）")

    // ============================================================
    // MARK: - 2) SemVer 比较 / isNewer（按数字段比，别按字符串比）
    // ============================================================

    tb.expect(SemVer("1.0.10")! > SemVer("1.0.9")!, "1.0.10 > 1.0.9（不是字符串比较）")
    tb.expect(SemVer("1.10.0")! > SemVer("1.9.9")!, "1.10.0 > 1.9.9")
    tb.expect(SemVer("2.0.0")! > SemVer("1.99.99")!, "2.0.0 > 1.99.99")
    tb.expect(!(SemVer("1.2.3")! > SemVer("1.2.3")!), "相同版本不大于")
    tb.expect(SemVer("1.2.3")! < SemVer("1.2.4")!, "patch 小则小于")
    tb.expectEqual(SemVer("1.2")!, SemVer("1.2.0"), "1.2 == 1.2.0")

    tb.expect(SemVer.isNewer(current: "1.0.0", latest: "1.0.1"), "1.0.1 比 1.0.0 新")
    tb.expect(!SemVer.isNewer(current: "1.0.1", latest: "1.0.1"), "同版本不是新版")
    tb.expect(!SemVer.isNewer(current: "1.1.0", latest: "1.0.9"), "本地更新 → 不提示")
    tb.expect(!SemVer.isNewer(current: "bad", latest: "1.0.1"), "本地版本非法 → false（保守）")
    tb.expect(!SemVer.isNewer(current: "1.0.0", latest: "bad"), "远端版本非法 → false")
    tb.expect(SemVer.isNewer(current: "0.9.9", latest: "v1.0.0"), "远端带 v 也能比")

    // ============================================================
    // MARK: - 3) UpdateFeed 解析（appcast.json）
    // ============================================================

    guard let feed = UpdateFeed.parse(upFeedJSON()) else {
        tb.expect(false, "合法 appcast.json 应能解析")
        print("❌ UpdateTests \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    tb.expectEqual(feed.version, "1.0.1", "解析 version")
    tb.expectEqual(feed.minOS, "14.0", "解析 minOS")
    tb.expectEqual(feed.zipURL.absoluteString, "https://example.com/tShot-1.0.1.zip", "解析 zipURL")
    tb.expectEqual(feed.sha256, upSha, "解析 sha256")
    tb.expectEqual(feed.notes, "修复问题", "解析 notes")

    // 可选字段：minOS / notes 缺失
    let minimal = UpdateFeed.parse(upFeedJSON(minOS: nil, notes: nil))
    tb.expect(minimal != nil, "缺 minOS / notes 也能解析")
    tb.expect(minimal?.minOS == nil, "缺 minOS → nil")
    tb.expectEqual(minimal?.notes, "", "缺 notes → 空串")

    // notes 首尾空白被 trim
    tb.expectEqual(UpdateFeed.parse(upFeedJSON(notes: "  hi  "))?.notes, "hi", "notes 首尾空白 trim")

    // SHA 大写 + 空白 → 统一小写
    let upperSha = String(repeating: "A1", count: 32)
    tb.expectEqual(UpdateFeed.parse(upFeedJSON(sha: " \(upperSha) "))?.sha256, upSha, "SHA 大写/空白归一为小写")

    // 非法输入 → nil
    tb.expect(UpdateFeed.parse(Data("not json".utf8)) == nil, "非 JSON → nil")
    tb.expect(UpdateFeed.parse(Data()) == nil, "空数据 → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(version: "abc")) == nil, "版本号非法 → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(version: "")) == nil, "版本号空 → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(zipURL: "ftp://example.com/a.zip")) == nil, "非 http(s) → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(zipURL: "file:///tmp/a.zip")) == nil, "file:// → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(zipURL: "not a url")) == nil, "非法 URL → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(zipURL: "https:///a.zip")) == nil, "缺 host → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(sha: "abc")) == nil, "SHA 太短 → nil")
    tb.expect(UpdateFeed.parse(upFeedJSON(sha: String(repeating: "z", count: 64))) == nil, "SHA 非 hex → nil")
    let missingSha = Data(#"{"version":"1.0.1","zipURL":"https://example.com/a.zip"}"#.utf8)
    tb.expect(UpdateFeed.parse(missingSha) == nil, "缺 sha256 → nil")
    let missingURL = Data(#"{"version":"1.0.1","sha256":"\#(upSha)"}"#.utf8)
    tb.expect(UpdateFeed.parse(missingURL) == nil, "缺 zipURL → nil")
    let httpFeed = UpdateFeed.parse(upFeedJSON(zipURL: "http://example.com/a.zip"))
    tb.expect(httpFeed != nil, "http 也允许（本地调试）")

    // 下载策略：生产路径只允许 https（parse 保持宽松给测试 / Debug 覆盖）；体积硬上限
    tb.expect(UpdateDownloadPolicy.isAllowedDownloadURL(URL(string: "https://example.com/a.zip")!, allowInsecureHTTP: false),
              "生产下载路径允许 https")
    tb.expect(!UpdateDownloadPolicy.isAllowedDownloadURL(URL(string: "http://example.com/a.zip")!, allowInsecureHTTP: false),
              "生产下载路径拒绝 http")
    tb.expect(UpdateDownloadPolicy.isAllowedDownloadURL(URL(string: "http://127.0.0.1:8000/a.zip")!, allowInsecureHTTP: true),
              "Debug 覆盖允许 http")
    tb.expect(!UpdateDownloadPolicy.isAllowedDownloadURL(URL(string: "ftp://example.com/a.zip")!, allowInsecureHTTP: true),
              "任何模式都拒绝非 http(s)")
    let downloadCap = UpdateDownloadPolicy.maxDownloadBytes
    tb.expect(!UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: downloadCap, totalBytesWritten: downloadCap, maxBytes: downloadCap),
              "正好等于体积上限不中止")
    tb.expect(UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: downloadCap + 1, totalBytesWritten: 0, maxBytes: downloadCap),
              "Content-Length 超过上限 → 中止")
    tb.expect(UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: -1, totalBytesWritten: downloadCap + 1, maxBytes: downloadCap),
              "总长度未知但累计字节超过上限 → 中止")
    tb.expect(!UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: -1, totalBytesWritten: 100, maxBytes: downloadCap),
              "总长度未知且未超限 → 继续下载")
    tb.expect(!UpdateDownloadPolicy.shouldAbortDownload(totalBytesExpected: 0, totalBytesWritten: 0, maxBytes: 0),
              "上限 <= 0 视为不限制")
    tb.expect(UpdateError.insecureURL.errorDescription?.isEmpty == false, "非 HTTPS 错误有描述")
    tb.expect(UpdateError.downloadTooLarge.errorDescription?.isEmpty == false, "超过体积上限错误有描述")

    // ============================================================
    // MARK: - 3.1) 更新输入上限 / 验签策略（纯逻辑）
    // ============================================================

    // 元数据响应体上限：Content-Length 与累计字节判断
    let metaCap = UpdateDownloadPolicy.maxMetadataResponseBytes
    tb.expect(metaCap >= 1 * 1024 * 1024 && metaCap <= 5 * 1024 * 1024,
              "元数据响应上限在 1–5MB 合理区间（实际 \(metaCap) 字节）")
    tb.expect(UpdateDownloadPolicy.isMetadataResponseSizeAllowed(expectedContentLength: Int64(metaCap)),
              "Content-Length 正好等于上限 → 允许")
    tb.expect(!UpdateDownloadPolicy.isMetadataResponseSizeAllowed(expectedContentLength: Int64(metaCap) + 1),
              "Content-Length 超过上限 → 拒绝")
    tb.expect(UpdateDownloadPolicy.isMetadataResponseSizeAllowed(expectedContentLength: -1),
              "Content-Length 未知（-1）→ 先放行，靠累计限制兜底")
    tb.expect(UpdateDownloadPolicy.wouldExceedMetadataLimit(currentBytes: metaCap, addingBytes: 1),
              "累计字节超过上限 → 拒绝")
    tb.expect(!UpdateDownloadPolicy.wouldExceedMetadataLimit(currentBytes: metaCap - 1, addingBytes: 1),
              "累计字节正好等于上限 → 允许")
    tb.expect(UpdateDownloadPolicy.wouldExceedMetadataLimit(currentBytes: 0, addingBytes: metaCap + 1),
              "单次响应就超过上限 → 拒绝")
    tb.expect(UpdateDownloadPolicy.wouldExceedMetadataLimit(currentBytes: 0, addingBytes: -1),
              "负字节数按异常拒绝（保守）")
    tb.expect(UpdateError.responseTooLarge.errorDescription?.isEmpty == false,
              "元数据响应过大错误有描述")

    // 验签策略：当前 App 有 Team → requirement；无 Team → Release 拒绝 / DEBUG 才允许 ad-hoc
    tb.expectEqual(UpdateCodeSignaturePolicy.teamPolicy(currentTeamIdentifier: "47P7D42GZW",
                                                        allowAdHocCurrentApp: false),
                   .requireTeam("47P7D42GZW"), "有 Team → 要求同 Team requirement")
    tb.expectEqual(UpdateCodeSignaturePolicy.teamPolicy(currentTeamIdentifier: nil,
                                                        allowAdHocCurrentApp: false),
                   .rejectMissingTeam, "Release 下当前 App 无 Team → 拒绝（fail-closed）")
    tb.expectEqual(UpdateCodeSignaturePolicy.teamPolicy(currentTeamIdentifier: "  ",
                                                        allowAdHocCurrentApp: false),
                   .rejectMissingTeam, "空白 Team ID 视同无 Team → Release 拒绝")
    tb.expectEqual(UpdateCodeSignaturePolicy.teamPolicy(currentTeamIdentifier: nil,
                                                        allowAdHocCurrentApp: true),
                   .allowAdHoc, "DEBUG 下当前 App 无 Team → 允许 ad-hoc（仍需签名有效）")
    let expectedReq = "identifier \"io.github.gabinlin1990.tshot\" and anchor apple generic and certificate leaf[subject.OU] = \"47P7D42GZW\""
    tb.expectEqual(UpdateCodeSignaturePolicy.requirement(bundleIdentifier: "io.github.gabinlin1990.tshot",
                                                         teamIdentifier: "47P7D42GZW"),
                   expectedReq, "requirement 字符串包含 identifier + apple generic + OU=Team")
    tb.expect(UpdateCodeSignaturePolicy.requirement(bundleIdentifier: "", teamIdentifier: "47P7D42GZW") == nil,
              "空 bundle id → 不构造 requirement")
    tb.expect(UpdateCodeSignaturePolicy.requirement(bundleIdentifier: "io.test.tshot", teamIdentifier: "") == nil,
              "空 Team → 不构造 requirement")
    tb.expect(UpdateCodeSignaturePolicy.requirement(bundleIdentifier: "io.test.tshot\" or anchor apple generic",
                                                    teamIdentifier: "47P7D42GZW") == nil,
              "bundle id 含引号 / 空格（注入）→ 拒绝")
    tb.expect(UpdateCodeSignaturePolicy.requirement(bundleIdentifier: "io.test.tshot",
                                                    teamIdentifier: "47P7\"") == nil,
              "Team ID 含非法字符 → 拒绝")

    // 压缩包输入上限：清单字节 / 条目数 / 解压后总大小与文件数
    tb.expect(UpdateArchivePolicy.isListingSizeAllowed(UpdateArchivePolicy.maxListingBytes),
              "清单字节正好等于上限 → 允许")
    tb.expect(!UpdateArchivePolicy.isListingSizeAllowed(UpdateArchivePolicy.maxListingBytes + 1),
              "清单字节超过上限 → 拒绝")
    tb.expect(!UpdateArchivePolicy.isListingSizeAllowed(0), "空清单 → 拒绝")
    tb.expect(UpdateArchivePolicy.isEntryCountAllowed(UpdateArchivePolicy.maxEntryCount),
              "条目数正好等于上限 → 允许")
    tb.expect(!UpdateArchivePolicy.isEntryCountAllowed(UpdateArchivePolicy.maxEntryCount + 1),
              "条目数超过上限 → 拒绝")
    tb.expect(!UpdateArchivePolicy.isEntryCountAllowed(0), "0 条目 → 拒绝")
    tb.expect(UpdateArchivePolicy.isExtractedContentAllowed(totalBytes: UpdateArchivePolicy.maxExtractedBytes,
                                                            fileCount: UpdateArchivePolicy.maxExtractedFileCount),
              "解压后大小/文件数正好等于上限 → 允许")
    tb.expect(!UpdateArchivePolicy.isExtractedContentAllowed(totalBytes: UpdateArchivePolicy.maxExtractedBytes + 1,
                                                             fileCount: 1),
              "解压后总大小超过上限 → 拒绝")
    tb.expect(!UpdateArchivePolicy.isExtractedContentAllowed(totalBytes: 1,
                                                             fileCount: UpdateArchivePolicy.maxExtractedFileCount + 1),
              "解压后文件数超过上限 → 拒绝")
    tb.expect(!UpdateArchivePolicy.isExtractedContentAllowed(totalBytes: -1, fileCount: 0),
              "负数总大小按异常拒绝")
    tb.expect(UpdateArchivePolicy.maxExtractedBytes >= 15 * 1024 * 1024,
              "解压上限留足当前发布包（约 13 MB）空间")

    // 目录统计（解压后大小 / 文件数限制用）：真实临时目录统计
    let statsFM = FileManager.default
    let statsRoot = statsFM.temporaryDirectory.appendingPathComponent("tShot-stats-test-\(UUID().uuidString)", isDirectory: true)
    let statsNested = statsRoot.appendingPathComponent("nested", isDirectory: true)
    try? statsFM.createDirectory(at: statsNested, withIntermediateDirectories: true)
    try? Data(repeating: 1, count: 1000).write(to: statsRoot.appendingPathComponent("a.bin"))
    try? Data(repeating: 2, count: 2345).write(to: statsNested.appendingPathComponent("b.bin"))
    let stats = UpdateInstall.directoryContentStats(at: statsRoot, fileManager: statsFM)
    tb.expectEqual(stats?.totalBytes, 3345, "目录统计：累加嵌套文件大小")
    tb.expectEqual(stats?.fileCount, 2, "目录统计：统计嵌套文件数")
    tb.expect(UpdateInstall.directoryContentStats(at: statsRoot.appendingPathComponent("missing"), fileManager: statsFM) == nil,
              "目录不存在 / 无法枚举 → nil（fail-closed）")
    try? statsFM.removeItem(at: statsRoot)

    // ============================================================
    // MARK: - 3.5) 跨版本更新说明（history / notesSince）+ 说明排版
    // ============================================================

    let historyJSON = "[{\"version\":\"1.0.21\",\"notes\":\"### 修复\\n- 新东西\"},"
        + "{\"version\":\"1.0.20\",\"notes\":\"- 内存优化\"},"
        + "{\"version\":\"1.0.19\",\"notes\":\"- 预览变清\"},"
        + "{\"version\":\"1.0.18\",\"notes\":\"- OCR 隔离\"},"
        + "{\"version\":\"1.0.17\",\"notes\":\"- 旧版本\"}]"
    let historyFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.21", notes: "简短说明", history: historyJSON))
    tb.expect(historyFeed != nil, "带 history 的 appcast 可解析")
    tb.expectEqual(historyFeed?.history.count, 5, "解析 history 5 条")

    // 1.0.18 → 1.0.21：只列 1.0.21 / 1.0.20 / 1.0.19（新→旧）
    let cross = historyFeed?.notesSince(currentVersion: "1.0.18") ?? []
    tb.expectEqual(cross.map(\.version), ["1.0.21", "1.0.20", "1.0.19"], "跨 3 个版本：按新→旧列出全部")
    tb.expectEqual(cross.first?.notes.contains("新东西"), true, "目标版本用 history 里的详细说明")

    let adjacent = historyFeed?.notesSince(currentVersion: "1.0.20") ?? []
    tb.expectEqual(adjacent.map(\.version), ["1.0.21"], "相邻版本只列目标版")

    let oldClient = historyFeed?.notesSince(currentVersion: "0.9.0") ?? []
    tb.expectEqual(oldClient.map(\.version), ["1.0.21", "1.0.20", "1.0.19", "1.0.18", "1.0.17"], "老版本升级 → 列出全部历史版本")
    let unparsable = historyFeed?.notesSince(currentVersion: "abc") ?? []
    tb.expectEqual(unparsable.map(\.version), ["1.0.21"], "当前版本解析不了 → 只给目标版")

    // 老 appcast（无 history）：退回只有最新 notes
    let legacy = feed.notesSince(currentVersion: "1.0.0")
    tb.expectEqual(legacy.map(\.version), ["1.0.1"], "老 appcast 只能给最新版说明")
    tb.expectEqual(legacy.first?.notes, "修复问题", "老 appcast 用 notes 作为说明")

    // history 里没包含目标版本 → 用 notes 补在最前
    let partialHistory = "[{\"version\":\"1.0.20\",\"notes\":\"- 中间版本\"}]"
    let partial = UpdateFeed.parse(upFeedJSON(version: "1.0.21", notes: "摘要", history: partialHistory))
    let partialEntries = partial?.notesSince(currentVersion: "1.0.18") ?? []
    tb.expectEqual(partialEntries.map(\.version), ["1.0.21", "1.0.20"], "缺目标版 → notes 补最前")
    tb.expectEqual(partialEntries.first?.notes, "摘要", "补的目标版用 notes")

    // history 里的非法条目被忽略（不挡解析）
    let badHistory = "[{\"version\":\"abc\",\"notes\":\"坏版本\"},{\"version\":\"1.0.20\",\"notes\":\"\"},{\"version\":\"1.0.19\",\"notes\":\"- ok\"}]"
    let badFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.20", history: badHistory))
    tb.expectEqual(badFeed?.history.map(\.version), ["1.0.19"], "history 非法/空正文条目被忽略")

    // 排版：小标题 / 列表 / 行内加粗 / 代码 能排出来，且不留 markdown 标记
    let notesAttr = UpdateNotesFormatter.attributedMarkdown("### 修复\n- 修了 **边框** 问题\n- 改了 `CanvasBuffer`\n普通段落")
    let notesText = notesAttr.string
    tb.expect(notesText.contains("修复"), "排版含标题文字")
    tb.expect(!notesText.contains("#"), "标题不留 # 标记")
    tb.expect(notesText.contains("•"), "列表项加 • 前缀")
    tb.expect(!notesText.contains("**"), "加粗标记被吃掉")
    tb.expect(!notesText.contains("`"), "代码标记被吃掉")
    tb.expect(notesText.contains("边框") && notesText.contains("CanvasBuffer"), "行内文字保留")

    // 多版本拼接：每个版本带 vX.Y.Z 小标题、新版在前
    let multi = UpdateNotesFormatter.attributedNotes(entries: [
        .init(version: "1.0.21", notes: "- 新"),
        .init(version: "1.0.20", notes: "- 旧")
    ]).string
    tb.expect(multi.contains("v1.0.21") && multi.contains("v1.0.20"), "多版本各有版本小标题")
    if let newRange = multi.range(of: "v1.0.21"), let oldRange = multi.range(of: "v1.0.20") {
        tb.expect(newRange.lowerBound < oldRange.lowerBound, "新版本在前")
    } else {
        tb.expect(false, "找不到版本小标题")
    }

    // ============================================================
    // MARK: - 3.6) 多源（Gitee 最新 Release / 镜像下载 / 合并）+ appcast 签名
    // ============================================================

    // Gitee latest Release API：公开仓库免令牌访问，从 assets 里找 appcast.json 的公开下载地址
    let giteeJSON = Data("""
    {
      "id": 1,
      "tag_name": "v1.0.49",
      "assets": [
        {"name": "tShot-1.0.49.zip", "browser_download_url": "https://gitee.com/gabinlin/tShop/releases/download/v1.0.49/tShot-1.0.49.zip"},
        {"name": "appcast.json", "browser_download_url": "https://gitee.com/gabinlin/tShop/releases/download/v1.0.49/appcast.json"}
      ]
    }
    """.utf8)
    tb.expectEqual(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: giteeJSON)?.absoluteString,
                   "https://gitee.com/gabinlin/tShop/releases/download/v1.0.49/appcast.json",
                   "Gitee latest Release 里找到 appcast.json 资产")
    tb.expect(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: Data(#"{"assets":[]}"#.utf8)) == nil,
              "Gitee assets 没有 appcast.json → nil")
    tb.expect(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: Data(#"{"assets":[{"name":"appcast.json","browser_download_url":"ftp://x/appcast.json"}]}"#.utf8)) == nil,
              "Gitee appcast 非 http(s) → nil")
    tb.expect(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: Data("not json".utf8)) == nil,
              "Gitee 非 JSON → nil")
    // Gitee 资产地址白名单：只接受 https + gitee.com
    tb.expect(UpdateSourceCatalog.giteeLatestReleaseAPIURL.scheme == "https", "Gitee API 走 https")
    tb.expect(GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "https://gitee.com/x/appcast.json")!),
              "Gitee 资产地址 https + gitee.com → 允许")
    tb.expect(!GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "http://gitee.com/x/appcast.json")!),
              "Gitee 资产地址 http → 拒绝")
    tb.expect(!GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "https://evil.example/appcast.json")!),
              "Gitee 资产地址非白名单主机 → 拒绝")
    tb.expect(!GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "https://gitee.com.evil.example/appcast.json")!),
              "Gitee 资产地址伪造前缀后缀 → 拒绝")
    tb.expect(!GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "https://evilgitee.com/appcast.json")!),
              "Gitee 资产地址后缀伪装 → 拒绝")
    tb.expect(!GiteeReleaseLookup.isAllowedAppcastURL(URL(string: "https://user@gitee.com/x/appcast.json")!),
              "Gitee 资产地址带 userinfo → 拒绝")
    let giteeHTTPJSON = Data(#"{"assets":[{"name":"appcast.json","browser_download_url":"http://gitee.com/x/appcast.json"}]}"#.utf8)
    tb.expect(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: giteeHTTPJSON) == nil,
              "Gitee 最新 Release JSON 里的 http 资产地址 → 拒绝")
    let giteeEvilHostJSON = Data(#"{"assets":[{"name":"appcast.json","browser_download_url":"https://evil.example/appcast.json"}]}"#.utf8)
    tb.expect(GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: giteeEvilHostJSON) == nil,
              "Gitee 最新 Release JSON 里的非白名单主机 → 拒绝")

    // 更新源清单：生产环境 GitHub + Gitee 双源
    tb.expectEqual(UpdateSourceCatalog.productionSources.count, 2, "生产更新源 = GitHub + Gitee 双源")
    let mirrorFeed = UpdateFeed.parse(upFeedJSON(zipMirrors: [
        " https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot-1.0.1.zip ",
        "ftp://bad/x.zip",
        "file:///tmp/x.zip",
        "https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot-1.0.1.zip"
    ]))
    tb.expect(mirrorFeed != nil, "带 zipMirrors 的 appcast 可解析")
    tb.expectEqual(mirrorFeed?.zipMirrors.map(\.absoluteString),
                   ["https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot-1.0.1.zip"],
                   "zipMirrors 过滤非法地址并去重")
    tb.expectEqual(mirrorFeed?.downloadURLs.map(\.absoluteString), [
        "https://example.com/tShot-1.0.1.zip",
        "https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot-1.0.1.zip"
    ], "下载候选 = 主地址 + 镜像（去重保序）")

    // 多源合并：选最高版本；同版本安全字段一致则合并镜像；不一致返回 nil
    let newGitHub = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                zipURL: "https://github.com/x-1.0.50.zip",
                                                zipMirrors: ["https://gitee.com/x-1.0.50.zip"]))!
    let oldGitee = UpdateFeed.parse(upFeedJSON(version: "1.0.49",
                                               zipURL: "https://gitee.com/x-1.0.49.zip"))!
    tb.expectEqual(UpdateFeedSelection.select(from: [oldGitee, newGitHub])?.version, "1.0.50",
                   "双源返回不同版本 → 取最高版本")
    tb.expectEqual(UpdateFeedSelection.select(from: [oldGitee])?.version, "1.0.49",
                   "只有 Gitee 源成功 → 用 Gitee 的")
    tb.expect(UpdateFeedSelection.select(from: []) == nil, "没有可用源 → nil")

    let sameVersionGitee = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                       zipURL: "https://gitee.com/x-1.0.50.zip"))!
    let mergedSame = UpdateFeedSelection.select(from: [newGitHub, sameVersionGitee])
    tb.expect(mergedSame != nil, "同版本同 sha256 → 可合并")
    tb.expectEqual(mergedSame?.downloadURLs.map(\.absoluteString), [
        "https://github.com/x-1.0.50.zip",
        "https://gitee.com/x-1.0.50.zip"
    ], "同版本合并下载地址（去重保序）")

    let conflictFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                   zipURL: "https://gitee.com/x-1.0.50.zip",
                                                   sha: String(repeating: "b2", count: 32)))!
    tb.expect(UpdateFeedSelection.select(from: [newGitHub, conflictFeed]) == nil,
              "同版本但 sha256 不一致 → 整次拒绝（nil）")
    let conflictMinOS = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                    zipURL: "https://gitee.com/x-1.0.50.zip",
                                                    minOS: "15.0"))!
    tb.expect(UpdateFeedSelection.select(from: [newGitHub, conflictMinOS]) == nil,
              "同版本但 minOS 不一致 → 整次拒绝（nil）")

    // appcast 签名（Ed25519）：签名覆盖 version / minOS / zipURL / sha256 / notes / 镜像 / history
    tb.expectEqual(Data(base64Encoded: UpdateSignature.pinnedPublicKeyBase64)?.count, 32,
                   "内置公钥是合法 32 字节 Ed25519 公钥")
    tb.expect(!UpdateSignature.pinnedPublicKeyBase64.contains("REPLACE"),
              "内置公钥已替换为真实公钥")

    let signingKey = Curve25519.Signing.PrivateKey()
    let publicKeyBase64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
    let unsignedFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                   zipURL: "https://github.com/x-1.0.50.zip",
                                                   notes: "修复问题",
                                                   history: historyJSON,
                                                   zipMirrors: ["https://gitee.com/x-1.0.50.zip"]))!
    guard let validSignature = try? signingKey.signature(for: unsignedFeed.signingPayload()) else {
        tb.expect(false, "测试签名生成失败")
        return tb.failures
    }
    let signatureBase64 = validSignature.base64EncodedString()
    let signedFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                 zipURL: "https://github.com/x-1.0.50.zip",
                                                 notes: "修复问题",
                                                 history: historyJSON,
                                                 zipMirrors: ["https://gitee.com/x-1.0.50.zip"],
                                                 signature: signatureBase64))!
    tb.expect(UpdateSignature.verify(feed: signedFeed, publicKeyBase64: publicKeyBase64),
              "正确 Ed25519 签名验签通过")
    tb.expect(!UpdateSignature.verify(feed: signedFeed,
                                      publicKeyBase64: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()),
              "换一把公钥验签失败")
    tb.expect(!UpdateSignature.verify(feed: unsignedFeed, publicKeyBase64: publicKeyBase64),
              "缺 signature → 验签失败")
    let tamperedNotes = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                    zipURL: "https://github.com/x-1.0.50.zip",
                                                    notes: "被篡改的说明",
                                                    history: historyJSON,
                                                    zipMirrors: ["https://gitee.com/x-1.0.50.zip"],
                                                    signature: signatureBase64))!
    tb.expect(!UpdateSignature.verify(feed: tamperedNotes, publicKeyBase64: publicKeyBase64),
              "篡改 notes → 验签失败")
    let tamperedMirror = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                     zipURL: "https://github.com/x-1.0.50.zip",
                                                     notes: "修复问题",
                                                     history: historyJSON,
                                                     zipMirrors: ["https://evil.example/x-1.0.50.zip"],
                                                     signature: signatureBase64))!
    tb.expect(!UpdateSignature.verify(feed: tamperedMirror, publicKeyBase64: publicKeyBase64),
              "篡改 zipMirrors → 验签失败")
    let tamperedSha = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                  zipURL: "https://github.com/x-1.0.50.zip",
                                                  sha: String(repeating: "c3", count: 32),
                                                  notes: "修复问题",
                                                  history: historyJSON,
                                                  zipMirrors: ["https://gitee.com/x-1.0.50.zip"],
                                                  signature: signatureBase64))!
    tb.expect(!UpdateSignature.verify(feed: tamperedSha, publicKeyBase64: publicKeyBase64),
              "篡改 sha256 → 验签失败")
    let tamperedHistory = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                      zipURL: "https://github.com/x-1.0.50.zip",
                                                      notes: "修复问题",
                                                      history: "[{\"version\":\"1.0.50\",\"notes\":\"篡改历史\"}]",
                                                      zipMirrors: ["https://gitee.com/x-1.0.50.zip"],
                                                      signature: signatureBase64))!
    tb.expect(!UpdateSignature.verify(feed: tamperedHistory, publicKeyBase64: publicKeyBase64),
              "篡改 history → 验签失败")
    let badSignatureFeed = UpdateFeed.parse(upFeedJSON(version: "1.0.50",
                                                       zipURL: "https://github.com/x-1.0.50.zip",
                                                       notes: "修复问题",
                                                       history: historyJSON,
                                                       zipMirrors: ["https://gitee.com/x-1.0.50.zip"],
                                                       signature: "not-base64!!"))!
    tb.expect(!UpdateSignature.verify(feed: badSignatureFeed, publicKeyBase64: publicKeyBase64),
              "signature 不是合法 base64 → 验签失败")

    tb.expect(UpdateError.signatureInvalid.errorDescription?.isEmpty == false, "签名失败有描述")
    tb.expect(UpdateError.sourceConflict.errorDescription?.isEmpty == false, "多源冲突有描述")

    // ============================================================
    // MARK: - 3.7) 多源竞速（首源即出 / 迟到源决策）
    // ============================================================

    // 迟到源决策（纯逻辑）：更高 → 补提示；同版本一致 → 合并镜像；同版本冲突 → 记录；更低 / 解析失败 → 忽略
    let lateBase = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://github.com/x-1.0.50.zip"))!
    let lateHigher = UpdateFeed.parse(upFeedJSON(version: "1.0.51", zipURL: "https://gitee.com/x-1.0.51.zip"))!
    let lateLower = UpdateFeed.parse(upFeedJSON(version: "1.0.49", zipURL: "https://gitee.com/x-1.0.49.zip"))!
    tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateHigher), .upgrade(lateHigher),
                   "迟到源版本更高 → 补提示")
    tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateLower), .ignore,
                   "迟到源版本更低 → 忽略")
    let lateSameNoMirror = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://github.com/x-1.0.50.zip"))!
    tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateSameNoMirror), .ignore,
                   "同版本且没有新下载镜像 → 忽略")
    let lateSameWithMirror = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://gitee.com/x-1.0.50.zip"))!
    if case .merge(let merged) = UpdateFeedSelection.decideLate(adopted: lateBase, late: lateSameWithMirror) {
        tb.expectEqual(merged.downloadURLs.map(\.absoluteString),
                       ["https://github.com/x-1.0.50.zip", "https://gitee.com/x-1.0.50.zip"],
                       "同版本迟到源带新镜像 → 合并下载地址")
    } else {
        tb.expect(false, "同版本迟到源带新镜像 → 应合并")
    }
    let lateConflictSha = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://gitee.com/x-1.0.50.zip",
                                                      sha: String(repeating: "b2", count: 32)))!
    tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateConflictSha), .conflict,
                   "同版本 sha256 不一致 → 冲突")
    let lateConflictMinOS = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://gitee.com/x-1.0.50.zip",
                                                        minOS: "15.0"))!
    tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateConflictMinOS), .conflict,
                   "同版本 minOS 不一致 → 冲突")
    let lateBadVersion = UpdateFeed.parse(upFeedJSON(version: "vX", zipURL: "https://gitee.com/x.zip"))
    if let lateBadVersion {
        tb.expectEqual(UpdateFeedSelection.decideLate(adopted: lateBase, late: lateBadVersion), .ignore,
                       "迟到源版本号解析失败 → 忽略")
    } else {
        tb.expect(true, "vX 版本号解析失败（appcast 自身拒收）")
    }

    // 竞速：首个验签通过的 feed 立刻交付（慢源 0.3 秒后才成功也不挡）；慢源结果走 onLateOutcome 交回
    let raceSources = UpdateSourceCatalog.productionSources
    let raceFeedFast = UpdateFeed.parse(upFeedJSON(version: "1.0.50", zipURL: "https://gitee.com/fast.zip"))!
    let raceFeedSlow = UpdateFeed.parse(upFeedJSON(version: "1.0.51", zipURL: "https://github.com/slow.zip"))!
    let raceBox = UpRaceBox()
    let raceDone = DispatchSemaphore(value: 0)
    let raceLateSignal = DispatchSemaphore(value: 0)
    let raceStart = Date()
    Task {
        let result = await UpdateSourceRace.firstAvailable(sources: raceSources, load: { source in
            if source.kind == raceSources[0].kind {
                try? await Task.sleep(nanoseconds: 300_000_000)
                return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: raceFeedSlow, failureError: nil)
            }
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: raceFeedFast, failureError: nil)
        }, onLateOutcome: { outcome in
            raceBox.addLate(outcome)
            raceLateSignal.signal()
        })
        raceBox.setReturned(result, at: Date().timeIntervalSince(raceStart))
        raceDone.signal()
    }
    let raceFinished = raceDone.wait(timeout: .now() + 3) == .success
    tb.expect(raceFinished, "竞速：首个成功源 3 秒内返回")
    tb.expectEqual(raceBox.returned?.feed?.version, "1.0.50", "竞速：返回先到（快）源的结果")
    tb.expect(raceBox.returnedAt < 0.2, "竞速：不等慢源（\(String(format: "%.2f", raceBox.returnedAt))s 内返回）")
    tb.expect(raceLateSignal.wait(timeout: .now() + 2) == .success, "竞速：慢源迟到结果会回调")
    tb.expectEqual(raceBox.late.map { $0.feed?.version }, ["1.0.51"], "竞速：迟到结果原样交回（更高版本可补提示）")
    Thread.sleep(forTimeInterval: 0.05)
    tb.expectEqual(raceBox.late.count, 1, "竞速：迟到回调只来一次")

    // 竞速：全部失败才整体失败，错误优先 signatureInvalid；失败没有迟到回调
    let failBox = UpRaceBox()
    let failDone = DispatchSemaphore(value: 0)
    Task {
        let result = await UpdateSourceRace.firstAvailable(sources: raceSources, load: { source in
            if source.kind == raceSources[0].kind {
                try? await Task.sleep(nanoseconds: 50_000_000)
                return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: nil)
            }
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: .signatureInvalid)
        }, onLateOutcome: { outcome in
            failBox.addLate(outcome)
        })
        failBox.setReturned(result, at: 0)
        failDone.signal()
    }
    tb.expect(failDone.wait(timeout: .now() + 3) == .success, "竞速：全部失败时 3 秒内返回")
    tb.expect(failBox.returned?.feed == nil, "竞速：全部失败 → 无 feed")
    tb.expectEqual(failBox.returned?.failureError, .signatureInvalid, "竞速：全部失败错误优先签名失败")
    tb.expect(failBox.late.isEmpty, "竞速：整体失败时没有迟到回调")

    // 竞速：一个源先失败不提前判死，慢的成功源仍能胜出
    let mixBox = UpRaceBox()
    let mixDone = DispatchSemaphore(value: 0)
    let mixStart = Date()
    Task {
        let result = await UpdateSourceRace.firstAvailable(sources: raceSources, load: { source in
            if source.kind == raceSources[0].kind {
                return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: .signatureInvalid)
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: raceFeedFast, failureError: nil)
        }, onLateOutcome: { _ in })
        mixBox.setReturned(result, at: Date().timeIntervalSince(mixStart))
        mixDone.signal()
    }
    tb.expect(mixDone.wait(timeout: .now() + 3) == .success, "竞速：先失败一源 + 后成功一源 3 秒内返回")
    tb.expectEqual(mixBox.returned?.feed?.version, "1.0.50", "竞速：先失败不判死，慢的成功源仍胜出")
    tb.expect(mixBox.returnedAt >= 0.15, "竞速：确实等到慢的成功源（\(String(format: "%.2f", mixBox.returnedAt))s）")

    // 竞速：迟到的失败也经 onLateOutcome 交回（调用方忽略即可）；空源列表 → 立即失败
    let lateFailDone = DispatchSemaphore(value: 0)
    let lateFailLate = DispatchSemaphore(value: 0)
    let lateFailBox = UpRaceBox()
    let emptyDone = DispatchSemaphore(value: 0)
    let emptyBox = UpRaceBox()
    Task {
        let result = await UpdateSourceRace.firstAvailable(sources: raceSources, load: { source in
            if source.kind == raceSources[0].kind {
                return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: raceFeedFast, failureError: nil)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: nil)
        }, onLateOutcome: { outcome in
            lateFailBox.addLate(outcome)
            lateFailLate.signal()
        })
        lateFailBox.setReturned(result, at: 0)
        lateFailDone.signal()
        let empty = await UpdateSourceRace.firstAvailable(sources: [], load: { _ in
            UpdateSourceOutcome(releasesPageURL: raceSources[0].releasesPageURL, feed: nil, failureError: nil)
        }, onLateOutcome: { _ in })
        emptyBox.setReturned(empty, at: 0)
        emptyDone.signal()
    }
    tb.expect(lateFailDone.wait(timeout: .now() + 3) == .success, "竞速：首源成功 3 秒内返回")
    tb.expect(lateFailLate.wait(timeout: .now() + 2) == .success, "竞速：迟到源失败也回调")
    tb.expect(lateFailBox.late.first?.feed == nil && lateFailBox.late.first?.failureError == nil,
              "竞速：迟到失败结果原样交回（无 feed / 无错误类型）")
    tb.expect(emptyDone.wait(timeout: .now() + 3) == .success, "竞速：空源列表立即返回")
    tb.expect(emptyBox.returned?.feed == nil && emptyBox.returned?.failureError == nil,
              "竞速：空源列表 → 无 feed 无错误（调用方兜底 URLError）")

    // ============================================================
    // MARK: - 4) minOS 兼容判断
    // ============================================================

    tb.expect(feed.isCompatible(withSystemVersion: "14.5.0"), "系统 14.5 ≥ 最低 14.0 → 兼容")
    tb.expect(feed.isCompatible(withSystemVersion: "14.0.0"), "刚好等于最低版本 → 兼容")
    tb.expect(!feed.isCompatible(withSystemVersion: "13.6.0"), "系统低于最低版本 → 不兼容")
    tb.expect(feed.isCompatible(withSystemVersion: "15.0"), "系统更新 → 兼容")
    tb.expect(feed.isCompatible(withSystemVersion: "bad"), "系统版本解析失败 → 不挡（true）")
    let noMin = UpdateFeed(version: "1.0.1", minOS: nil, zipURL: URL(string: "https://example.com/a.zip")!,
                           sha256: upSha, notes: "")
    tb.expect(noMin.isCompatible(withSystemVersion: "12.0"), "没写 minOS → 不限制")
    let badMin = UpdateFeed(version: "1.0.1", minOS: "abc", zipURL: URL(string: "https://example.com/a.zip")!,
                            sha256: upSha, notes: "")
    tb.expect(badMin.isCompatible(withSystemVersion: "12.0"), "minOS 非法 → 不限制")

    // 错误描述非空
    tb.expect(UpdateError.checksumMismatch.errorDescription?.isEmpty == false, "校验失败有描述")
    tb.expect(UpdateError.unzipFailed.errorDescription?.isEmpty == false, "解压失败有描述")
    tb.expect(UpdateError.bundleMismatch.errorDescription?.isEmpty == false, "bundle 不匹配有描述")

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
    var installedBackupURL: URL?
    do {
        let result = try UpdateInstall.install(newApp: newApp, replacing: oldApp, backupDirectory: backupDir)
        installedBackupURL = result.backupURL
        tb.expectEqual(result.appURL.standardizedFileURL.path, oldApp.standardizedFileURL.path, "装回原位")
        tb.expectEqual(upMarker(in: oldApp), "new", "原位已是新版本")
        tb.expectEqual(upMarker(in: result.backupURL.appendingPathComponent("tShot.app")), "old", "旧版本进了备份")
        let leftovers = (try? fm.contentsOfDirectory(atPath: appsDir.path)) ?? []
        tb.expect(leftovers == ["tShot.app"], "目标目录只剩 tShot.app（暂存目录已清）实际 \(leftovers)")
    } catch {
        tb.expect(false, "正常安装不应抛错：\(error)")
    }

    // 备份待确认：新版确认启动前（哪怕超过 60 秒）不清理；确认后才按时间清掉
    if let backup = installedBackupURL {
        tb.expect(UpdateInstall.isBackupPendingConfirmation(backup), "自动安装后的备份标记为待确认")
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: backup.path)
        UpdateInstall.cleanupStaleBackups(in: backupDir, olderThan: 60)
        tb.expect(fm.fileExists(atPath: backup.path), "待确认备份即使超过 60 秒也不被清理")
        UpdateInstall.confirmBackup(backup)
        tb.expect(!UpdateInstall.isBackupPendingConfirmation(backup), "新版确认启动后去掉待确认标记")
        // 去掉标记会刷新目录修改时间；模拟确认后已过了 60 秒，再清理
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: backup.path)
        UpdateInstall.cleanupStaleBackups(in: backupDir, olderThan: 60)
        tb.expect(!fm.fileExists(atPath: backup.path), "确认后的旧备份超过 60 秒才被清掉")
    } else {
        tb.expect(false, "正常安装应返回备份路径")
    }

    // 延迟重启场景：新版本启动后按标记里的目标版本自动确认（旧版本启动不会误确认）
    let pendingRoot = fm.temporaryDirectory.appendingPathComponent("tShot-pending-test-\(UUID().uuidString)", isDirectory: true)
    let pendingBackup = pendingRoot.appendingPathComponent(UpdateInstall.backupPrefix + "delayed", isDirectory: true)
    try? fm.createDirectory(at: pendingBackup, withIntermediateDirectories: true)
    try? Data("2.0.0".utf8).write(to: pendingBackup.appendingPathComponent(UpdateInstall.backupPendingMarker))
    UpdateInstall.confirmPendingBackups(in: pendingRoot, runningVersion: "1.9.9")
    tb.expect(UpdateInstall.isBackupPendingConfirmation(pendingBackup), "旧版本启动不会确认待确认备份")
    UpdateInstall.confirmPendingBackups(in: pendingRoot, runningVersion: "2.0.0")
    tb.expect(!UpdateInstall.isBackupPendingConfirmation(pendingBackup), "新版本启动后自动确认对应待确认备份")
    try? fm.removeItem(at: pendingRoot)

    // 安装第 4 步失败且回滚也失败：旧 App 备份必须保留，错误描述 / 日志里给出备份路径
    let rollbackRoot = fm.temporaryDirectory.appendingPathComponent("tShot-rollback-test-\(UUID().uuidString)", isDirectory: true)
    let rbApps = rollbackRoot.appendingPathComponent("apps", isDirectory: true)
    let rbBackup = rollbackRoot.appendingPathComponent("backup", isDirectory: true)
    try? fm.createDirectory(at: rbApps, withIntermediateDirectories: true)
    try? fm.createDirectory(at: rbBackup, withIntermediateDirectories: true)
    let rbOld = rbApps.appendingPathComponent("tShot.app", isDirectory: true)
    upMakeTestBundle(at: rbOld, bundleID: "io.test.tshot", marker: "old-rb")
    let rbNew = rollbackRoot.appendingPathComponent("new/tShot.app", isDirectory: true)
    upMakeTestBundle(at: rbNew, bundleID: "io.test.tshot", marker: "new-rb")
    let failingFM = UpFailingMoveFileManager()
    failingFM.failingDestinationPath = rbOld.standardizedFileURL.path
    do {
        _ = try UpdateInstall.install(newApp: rbNew, replacing: rbOld, backupDirectory: rbBackup, fileManager: failingFM)
        tb.expect(false, "新 App 放不回原位且回滚失败应抛 rollbackFailed")
    } catch let UpdateInstallError.rollbackFailed(backupURL) {
        let backupApp = backupURL.appendingPathComponent("tShot.app")
        tb.expectEqual(upMarker(in: backupApp), "old-rb", "回滚失败时旧 App 备份仍保留")
        let error = UpdateInstallError.rollbackFailed(backupURL: backupURL)
        tb.expect(error.errorDescription?.contains(backupURL.path) == true, "回滚失败错误描述里含备份路径")
        tb.expect(UpdateInstall.isBackupPendingConfirmation(backupURL), "回滚失败的备份保持待确认（不被自动清理）")
    } catch {
        tb.expect(false, "抛了别的错：\(error)")
    }
    // 正常回滚：把备份旧 App 放回原位并清掉备份
    let rbBackup2 = rbBackup.appendingPathComponent(UpdateInstall.backupPrefix + "manual", isDirectory: true)
    try? fm.createDirectory(at: rbBackup2, withIntermediateDirectories: true)
    upMakeTestBundle(at: rbBackup2.appendingPathComponent("tShot.app", isDirectory: true), bundleID: "io.test.tshot", marker: "old-manual")
    tb.expect(UpdateInstall.rollback(backupURL: rbBackup2, to: rbOld), "备份存在且目标缺失时回滚成功")
    tb.expectEqual(upMarker(in: rbOld), "old-manual", "回滚后旧 App 回到原位")
    tb.expect(!fm.fileExists(atPath: rbBackup2.path), "回滚成功后清掉备份目录")
    tb.expect(!UpdateInstall.rollback(backupURL: rbBackup.appendingPathComponent("missing"), to: rbOld), "备份缺失 → 回滚返回 false")
    tb.expectEqual(upMarker(in: rbOld), "old-manual", "回滚失败不动现有 App")
    try? fm.removeItem(at: rollbackRoot)

    // 安装注入 verify：暂存后（旧 App 未动）验一次；旧 App 移走后、替换前再验一次
    let verifyRoot = fm.temporaryDirectory.appendingPathComponent("tShot-verify-order-\(UUID().uuidString)", isDirectory: true)
    let vApps = verifyRoot.appendingPathComponent("apps", isDirectory: true)
    let vBackup = verifyRoot.appendingPathComponent("backup", isDirectory: true)
    try? fm.createDirectory(at: vApps, withIntermediateDirectories: true)
    try? fm.createDirectory(at: vBackup, withIntermediateDirectories: true)
    let vOld = vApps.appendingPathComponent("tShot.app", isDirectory: true)
    upMakeTestBundle(at: vOld, bundleID: "io.test.tshot", marker: "old-v")
    let vNew = verifyRoot.appendingPathComponent("new/tShot.app", isDirectory: true)
    upMakeTestBundle(at: vNew, bundleID: "io.test.tshot", marker: "new-v")
    var verifyLog: [(path: String, oldExists: Bool, oldMarker: String)] = []
    do {
        let result = try UpdateInstall.install(newApp: vNew, replacing: vOld, backupDirectory: vBackup,
                                               verify: { url in
            let oldExists = fm.fileExists(atPath: vOld.path)
            verifyLog.append((url.standardizedFileURL.path, oldExists, oldExists ? upMarker(in: vOld) : ""))
        })
        tb.expectEqual(verifyLog.count, 2, "install 注入 verify：暂存后 / 旧 App 移走后各验一次（共 2 次）")
        tb.expect(verifyLog.count == 2 && verifyLog[0].path == verifyLog[1].path,
                  "两次验的是同一个目标同目录 staging 路径")
        tb.expect(verifyLog.first?.path.contains(UpdateInstall.stagingPrefix) == true,
                  "验的是 staging 副本，不是容器 tmp 里的原始解压路径")
        tb.expect(verifyLog.first?.path != vNew.standardizedFileURL.path, "verify 不直接验 tmp 里的原路径")
        tb.expect(verifyLog.first?.oldExists == true && verifyLog.first?.oldMarker == "old-v",
                  "第一次验签时旧 App 尚未被移走")
        tb.expect(verifyLog.count > 1 && verifyLog[1].oldExists == false,
                  "第二次验签时旧 App 已移走（替换前最后一道）")
        tb.expectEqual(upMarker(in: vOld), "new-v", "验证通过后新 App 就位")
        tb.expectEqual(upMarker(in: result.backupURL.appendingPathComponent("tShot.app")), "old-v", "旧 App 进备份")
    } catch {
        tb.expect(false, "注入 verify 正常安装不应抛错：\(error)")
    }
    try? fm.removeItem(at: verifyRoot)

    // 第一次验签失败：旧 App 不动、不产生备份、不残留 staging
    do {
        let f1Root = fm.temporaryDirectory.appendingPathComponent("tShot-verify-fail1-\(UUID().uuidString)", isDirectory: true)
        let f1Apps = f1Root.appendingPathComponent("apps", isDirectory: true)
        let f1Backup = f1Root.appendingPathComponent("backup", isDirectory: true)
        try? fm.createDirectory(at: f1Apps, withIntermediateDirectories: true)
        try? fm.createDirectory(at: f1Backup, withIntermediateDirectories: true)
        let f1Old = f1Apps.appendingPathComponent("tShot.app", isDirectory: true)
        upMakeTestBundle(at: f1Old, bundleID: "io.test.tshot", marker: "old-f1")
        let f1New = f1Root.appendingPathComponent("new/tShot.app", isDirectory: true)
        upMakeTestBundle(at: f1New, bundleID: "io.test.tshot", marker: "new-f1")
        struct UpVerifyFail: Error {}
        var f1Calls = 0
        do {
            _ = try UpdateInstall.install(newApp: f1New, replacing: f1Old, backupDirectory: f1Backup,
                                          verify: { _ in f1Calls += 1; throw UpVerifyFail() })
            tb.expect(false, "第一次验签失败应抛错")
        } catch {
            tb.expect(error is UpVerifyFail, "第一次验签失败原样抛错")
            tb.expectEqual(f1Calls, 1, "第一次验签失败立即中止（不继续动旧 App）")
            tb.expectEqual(upMarker(in: f1Old), "old-f1", "第一次验签失败旧 App 原样保留")
            tb.expectEqual((try? fm.contentsOfDirectory(atPath: f1Apps.path)) ?? [], ["tShot.app"],
                           "第一次验签失败清理 staging")
            tb.expectEqual((try? fm.contentsOfDirectory(atPath: f1Backup.path)) ?? [], [],
                           "第一次验签失败不创建备份")
        }
        try? fm.removeItem(at: f1Root)
    }

    // 第二次验签失败：回滚前验证备份，然后把旧 App 放回原位
    do {
        let f2Root = fm.temporaryDirectory.appendingPathComponent("tShot-verify-fail2-\(UUID().uuidString)", isDirectory: true)
        let f2Apps = f2Root.appendingPathComponent("apps", isDirectory: true)
        let f2Backup = f2Root.appendingPathComponent("backup", isDirectory: true)
        try? fm.createDirectory(at: f2Apps, withIntermediateDirectories: true)
        try? fm.createDirectory(at: f2Backup, withIntermediateDirectories: true)
        let f2Old = f2Apps.appendingPathComponent("tShot.app", isDirectory: true)
        upMakeTestBundle(at: f2Old, bundleID: "io.test.tshot", marker: "old-f2")
        let f2New = f2Root.appendingPathComponent("new/tShot.app", isDirectory: true)
        upMakeTestBundle(at: f2New, bundleID: "io.test.tshot", marker: "new-f2")
        struct UpVerifyFail2: Error {}
        var f2URLs: [URL] = []
        do {
            _ = try UpdateInstall.install(newApp: f2New, replacing: f2Old, backupDirectory: f2Backup,
                                          verify: { url in
                f2URLs.append(url)
                if f2URLs.count == 2 { throw UpVerifyFail2() }
            })
            tb.expect(false, "第二次验签失败应抛错")
        } catch {
            tb.expect(error is UpVerifyFail2, "第二次验签失败原样抛错（不是 rollbackFailed）")
            tb.expectEqual(f2URLs.count, 3, "第二次验签失败后回滚前会再验一次备份（共 3 次）")
            tb.expect(f2URLs.count == 3 && f2URLs[0].standardizedFileURL.path == f2URLs[1].standardizedFileURL.path,
                      "前两次验的是同一个 staging 副本")
            tb.expect(f2URLs.count == 3 && f2URLs[2].path.contains(UpdateInstall.backupPrefix),
                      "第三次验的是备份里的旧 App")
            tb.expectEqual(upMarker(in: f2Old), "old-f2", "回滚后旧 App 回到原位")
            tb.expectEqual((try? fm.contentsOfDirectory(atPath: f2Backup.path)) ?? [], [],
                           "回滚成功后清掉备份目录")
            tb.expectEqual((try? fm.contentsOfDirectory(atPath: f2Apps.path)) ?? [], ["tShot.app"],
                           "回滚成功后不残留 staging")
        }
        try? fm.removeItem(at: f2Root)
    }

    // 第二次验签失败且备份验签也失败：不能放回可疑备份，保留备份并报 rollbackFailed
    do {
        let f3Root = fm.temporaryDirectory.appendingPathComponent("tShot-verify-fail3-\(UUID().uuidString)", isDirectory: true)
        let f3Apps = f3Root.appendingPathComponent("apps", isDirectory: true)
        let f3Backup = f3Root.appendingPathComponent("backup", isDirectory: true)
        try? fm.createDirectory(at: f3Apps, withIntermediateDirectories: true)
        try? fm.createDirectory(at: f3Backup, withIntermediateDirectories: true)
        let f3Old = f3Apps.appendingPathComponent("tShot.app", isDirectory: true)
        upMakeTestBundle(at: f3Old, bundleID: "io.test.tshot", marker: "old-f3")
        let f3New = f3Root.appendingPathComponent("new/tShot.app", isDirectory: true)
        upMakeTestBundle(at: f3New, bundleID: "io.test.tshot", marker: "new-f3")
        struct UpVerifyFail3: Error {}
        var f3Calls = 0
        do {
            _ = try UpdateInstall.install(newApp: f3New, replacing: f3Old, backupDirectory: f3Backup,
                                          verify: { _ in
                f3Calls += 1
                if f3Calls >= 2 { throw UpVerifyFail3() }
            })
            tb.expect(false, "备份验签失败应抛 rollbackFailed")
        } catch let UpdateInstallError.rollbackFailed(backupURL) {
            tb.expectEqual(f3Calls, 3, "第二次验签 + 回滚前备份验签都跑过（共 3 次）")
            let backupApp = backupURL.appendingPathComponent("tShot.app")
            tb.expectEqual(upMarker(in: backupApp), "old-f3", "备份验签失败时备份原样保留")
            tb.expect(UpdateInstall.isBackupPendingConfirmation(backupURL), "回滚失败备份保持待确认")
            tb.expect(!fm.fileExists(atPath: f3Old.path), "备份验签失败不把可疑备份放回原位")
            tb.expectEqual((try? fm.contentsOfDirectory(atPath: f3Apps.path)) ?? [], [],
                           "回滚失败清理 staging")
        } catch {
            tb.expect(false, "抛了别的错：\(error)")
        }
        try? fm.removeItem(at: f3Root)
    }

    // rollback 注入 verify：先验备份；验签失败不动当前 App 且保留备份
    do {
        let rbvRoot = fm.temporaryDirectory.appendingPathComponent("tShot-rollback-verify-\(UUID().uuidString)", isDirectory: true)
        let rbvApps = rbvRoot.appendingPathComponent("apps", isDirectory: true)
        let rbvBackupDir = rbvRoot.appendingPathComponent("backup", isDirectory: true)
        try? fm.createDirectory(at: rbvApps, withIntermediateDirectories: true)
        try? fm.createDirectory(at: rbvBackupDir, withIntermediateDirectories: true)
        let rbvTarget = rbvApps.appendingPathComponent("tShot.app", isDirectory: true)
        upMakeTestBundle(at: rbvTarget, bundleID: "io.test.tshot", marker: "new-rbv")
        let rbvBackup = rbvBackupDir.appendingPathComponent(UpdateInstall.backupPrefix + "verify", isDirectory: true)
        upMakeTestBundle(at: rbvBackup.appendingPathComponent("tShot.app", isDirectory: true),
                         bundleID: "io.test.tshot", marker: "old-rbv")
        struct UpRollbackVerifyFail: Error {}
        var rbvURLs: [URL] = []
        var reject = true
        let failed = UpdateInstall.rollback(backupURL: rbvBackup, to: rbvTarget, verify: { url in
            rbvURLs.append(url)
            if reject { throw UpRollbackVerifyFail() }
        })
        tb.expect(!failed, "rollback 验签失败 → 返回 false")
        tb.expectEqual(rbvURLs.count, 1, "rollback 先验备份再动当前 App")
        tb.expect(rbvURLs.first?.path.contains(UpdateInstall.backupPrefix) == true, "rollback 验的是备份里的旧 App")
        tb.expectEqual(upMarker(in: rbvTarget), "new-rbv", "备份验签失败时当前 App 不被替换")
        tb.expect(fm.fileExists(atPath: rbvBackup.path), "备份验签失败时备份保留")
        reject = false
        let ok = UpdateInstall.rollback(backupURL: rbvBackup, to: rbvTarget, verify: { url in
            rbvURLs.append(url)
        })
        tb.expect(ok, "rollback 验签通过 → 回滚成功")
        tb.expectEqual(rbvURLs.count, 2, "第二次回滚再验一次备份")
        tb.expectEqual(upMarker(in: rbvTarget), "old-rbv", "回滚后旧 App 回到原位")
        tb.expect(!fm.fileExists(atPath: rbvBackup.path), "回滚成功后清掉备份")
        try? fm.removeItem(at: rbvRoot)
    }

    // bundle id 不一致 → 不装，旧 App 原样保留
    let wrongApp = installRoot.appendingPathComponent("wrong/tShot.app", isDirectory: true)
    upMakeTestBundle(at: wrongApp, bundleID: "io.test.other", marker: "wrong")
    do {
        _ = try UpdateInstall.install(newApp: wrongApp, replacing: oldApp, backupDirectory: backupDir)
        tb.expect(false, "bundle id 不一致应抛 bundleIDMismatch")
    } catch let error as UpdateInstallError {
        tb.expectEqual(error, .bundleIDMismatch, "抛 bundleIDMismatch")
        tb.expectEqual(upMarker(in: oldApp), "new", "旧 App 未被改动")
    } catch {
        tb.expect(false, "抛了别的错：\(error)")
    }

    // 清理旧备份：够旧的删、刚建的留
    let staleBackup = backupDir.appendingPathComponent(UpdateInstall.backupPrefix + "stale", isDirectory: true)
    let freshBackup = backupDir.appendingPathComponent(UpdateInstall.backupPrefix + "fresh", isDirectory: true)
    try? fm.createDirectory(at: staleBackup, withIntermediateDirectories: true)
    try? fm.createDirectory(at: freshBackup, withIntermediateDirectories: true)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staleBackup.path)
    UpdateInstall.cleanupStaleBackups(in: backupDir, olderThan: 60)
    tb.expect(!fm.fileExists(atPath: staleBackup.path), "超过 60 秒的旧备份被清掉")
    tb.expect(fm.fileExists(atPath: freshBackup.path), "刚建的备份先留着")

    // 目标父目录（如 /Applications）下崩溃残留的暂存目录也一起清：旧的删、新的留、不动目标 App
    let staleStaging = appsDir.appendingPathComponent(UpdateInstall.stagingPrefix + "stale", isDirectory: true)
    let freshStaging = appsDir.appendingPathComponent(UpdateInstall.stagingPrefix + "fresh", isDirectory: true)
    try? fm.createDirectory(at: staleStaging, withIntermediateDirectories: true)
    try? fm.createDirectory(at: freshStaging, withIntermediateDirectories: true)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staleStaging.path)
    UpdateInstall.cleanupStaleBackups(in: backupDir, olderThan: 60, stagingParent: appsDir)
    tb.expect(!fm.fileExists(atPath: staleStaging.path), "目标父目录下超过 60 秒的 .tShot-update-staging-* 残留被清掉")
    tb.expect(fm.fileExists(atPath: freshStaging.path), "刚建的暂存目录先留着")
    tb.expect(fm.fileExists(atPath: oldApp.path), "清理暂存目录不误删目标 App")
    try? fm.removeItem(at: freshStaging)

    // 授权目录比对：解析符号链接后同一目录算相同，不同目录不算
    let sameDirRoot = fm.temporaryDirectory.appendingPathComponent("tShot-same-dir-\(UUID().uuidString)", isDirectory: true)
    let realDir = sameDirRoot.appendingPathComponent("real", isDirectory: true)
    try? fm.createDirectory(at: realDir, withIntermediateDirectories: true)
    let linkDir = sameDirRoot.appendingPathComponent("link", isDirectory: true)
    try? fm.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
    tb.expect(UpdateInstall.isSameDirectory(realDir, linkDir), "isSameDirectory：符号链接指向同一目录算相同")
    tb.expect(!UpdateInstall.isSameDirectory(realDir, sameDirRoot), "isSameDirectory：不同目录不相等")
    try? fm.removeItem(at: sameDirRoot)

    tb.expect(UpdateInstallError.bundleIDMismatch.errorDescription?.isEmpty == false, "安装失败有描述")
    tb.expect(UpdateInstallError.rollbackFailed(backupURL: rbBackup).errorDescription?.isEmpty == false, "回滚失败错误有描述")

    // quarantine 清理：解压出来的 App（含内部文件）上的 com.apple.quarantine 要清干净
    let qBundle = installRoot.appendingPathComponent("quarantine/tShot.app", isDirectory: true)
    upMakeTestBundle(at: qBundle, bundleID: "io.test.tshot", marker: "q")
    let qValue = "0086;00000000;tShot;"
    let qRoot = qBundle.path
    let qInner = qBundle.appendingPathComponent("Contents/MacOS/marker.txt").path
    _ = setxattr(qRoot, "com.apple.quarantine", qValue, qValue.utf8.count, 0, 0)
    _ = setxattr(qInner, "com.apple.quarantine", qValue, qValue.utf8.count, 0, 0)
    tb.expect(getxattr(qRoot, "com.apple.quarantine", nil, 0, 0, 0) > 0, "前置：quarantine 已写上（bundle）")
    tb.expect(getxattr(qInner, "com.apple.quarantine", nil, 0, 0, 0) > 0, "前置：quarantine 已写上（内部文件）")
    let qLeft = UpdateInstall.stripQuarantine(from: qBundle)
    tb.expect(qLeft == 0, "stripQuarantine：清干净时返回 0（没有剩余）")
    tb.expect(getxattr(qRoot, "com.apple.quarantine", nil, 0, 0, 0) == -1, "stripQuarantine：App 本体 quarantine 已清")
    tb.expect(getxattr(qInner, "com.apple.quarantine", nil, 0, 0, 0) == -1, "stripQuarantine：内部文件 quarantine 已清")
    // 不存在的路径：不崩、返回 0（没有带 quarantine 的文件）
    tb.expect(UpdateInstall.stripQuarantine(from: installRoot.appendingPathComponent("does-not-exist.app")) == 0,
             "stripQuarantine：不存在的路径返回 0")

    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 7) App Translocation（只读移植路径）下的安装目标选择
    // ============================================================

    // 普通位置（/Applications 或任意普通目录）→ 就是原位替换
    tb.expect(UpdateInstall.installTarget(runningApp: URL(fileURLWithPath: "/Applications/tShot.app"))?.path
                == "/Applications/tShot.app",
             "普通位置 → 原位替换")

    // 移植路径：/…/AppTranslocation/<uuid>/d/tShot.app
    let translocated = URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/UUID/d/tShot.app", isDirectory: true)
    tb.expect(UpdateInstall.isTranslocated(translocated), "路径带 /AppTranslocation/ → 识别为移植副本")
    tb.expect(!UpdateInstall.isTranslocated(URL(fileURLWithPath: "/Applications/tShot.app")), "普通路径不算移植")
    tb.expectEqual(UpdateInstall.relaunchPlan(runningApp: translocated), .delayedOpen,
                  "当前实例在 AppTranslocation → 延迟 open + 先退出（否则 EBUSY/-47）")
    tb.expectEqual(UpdateInstall.relaunchPlan(runningApp: URL(fileURLWithPath: "/Applications/tShot.app")), .direct,
                  "当前实例在 /Applications → 直接打开新版本")

    // 移植副本在「应用程序」里有同名同 id 的 App → 自动改装到 /Applications/tShot.app
    let transRoot = fm.temporaryDirectory.appendingPathComponent("tShot-transloc-test-\(UUID().uuidString)", isDirectory: true)
    let fakeApps = transRoot.appendingPathComponent("Applications", isDirectory: true)
    let transRunning = transRoot.appendingPathComponent("AppTranslocation/UUID/d/tShot.app", isDirectory: true)
    upMakeTestBundle(at: transRunning, bundleID: "io.test.tshot", marker: "trans")
    upMakeTestBundle(at: fakeApps.appendingPathComponent("tShot.app", isDirectory: true),
                     bundleID: "io.test.tshot", marker: "apps")
    tb.expectEqual(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: fakeApps)?.path,
                  fakeApps.appendingPathComponent("tShot.app").path,
                  "移植副本 + 应用程序有同名同 id App → 改装到 /Applications/tShot.app")

    // 应用程序里没有同名 App / id 不一致 → nil（调用方退回手动安装），不会瞎装到别的位置
    let emptyApps = transRoot.appendingPathComponent("EmptyApps", isDirectory: true)
    try? fm.createDirectory(at: emptyApps, withIntermediateDirectories: true)
    tb.expect(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: emptyApps) == nil,
             "移植副本 + 应用程序里没有 tShot.app → nil（退回手动安装）")
    let wrongApps = transRoot.appendingPathComponent("WrongApps", isDirectory: true)
    upMakeTestBundle(at: wrongApps.appendingPathComponent("tShot.app", isDirectory: true),
                     bundleID: "io.test.other", marker: "other")
    tb.expect(UpdateInstall.installTarget(runningApp: transRunning, applicationsFolder: wrongApps) == nil,
             "移植副本 + 应用程序里 App 的 bundle id 不一致 → nil")

    // 清理过期文件：CFNetworkDownload_*.tmp（URLSession 下载残留）也要清
    let staleDownload = installRoot.appendingPathComponent("CFNetworkDownload_abc123.tmp")
    try? fm.createDirectory(at: installRoot, withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: staleDownload)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staleDownload.path)
    UpdateInstall.cleanupStaleBackups(in: installRoot, olderThan: 60)
    tb.expect(!fm.fileExists(atPath: staleDownload.path), "超过 60 秒的 CFNetworkDownload_ 残留被清掉")

    try? fm.removeItem(at: transRoot)
    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 8) 重启后是否真的起来了（UpdateInstall.isRelaunched）
    // ============================================================

    let bundle = "io.github.gabinlin1990.tshot"
    let expectedExe = URL(fileURLWithPath: "/Applications/tShot.app/Contents/MacOS/tShot")
    let otherExe = URL(fileURLWithPath: "/Applications/tShot-old.app/Contents/MacOS/tShot")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         expectedExecutableURL: expectedExe,
                                         running: [(pid: 100, bundleIdentifier: bundle, executableURL: expectedExe)]),
             "只有自己这个进程 → 还没重启起来")
    tb.expect(UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                        expectedExecutableURL: expectedExe,
                                        running: [(pid: 100, bundleIdentifier: bundle, executableURL: expectedExe),
                                                  (pid: 200, bundleIdentifier: bundle, executableURL: expectedExe)]),
             "有另一个同 bundle id 且可执行路径匹配的进程 → 新版本起来了")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         expectedExecutableURL: expectedExe,
                                         running: [(pid: 200, bundleIdentifier: bundle, executableURL: otherExe)]),
             "同 bundle id 但可执行路径不对（旧进程）→ 不算新版本起来了")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         expectedExecutableURL: expectedExe,
                                         running: [(pid: 200, bundleIdentifier: bundle, executableURL: nil)]),
             "拿不到可执行路径 → 不算重启成功")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         expectedExecutableURL: nil,
                                         running: [(pid: 200, bundleIdentifier: bundle, executableURL: expectedExe)]),
             "预期可执行路径为空 → 不算重启成功")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: bundle,
                                         expectedExecutableURL: expectedExe,
                                         running: [(pid: 200, bundleIdentifier: "com.apple.finder", executableURL: expectedExe)]),
             "只有别的 App 在跑 → 没起来")
    tb.expect(!UpdateInstall.isRelaunched(ourPID: 100, bundleIdentifier: nil,
                                         expectedExecutableURL: expectedExe,
                                         running: [(pid: 200, bundleIdentifier: bundle, executableURL: expectedExe)]),
             "自己的 bundle id 为空 → 不算重启成功")

    // 单实例守卫：同 bundle id 的其它实例（不含自己）
    tb.expect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 100, bundleIdentifier: bundle)])
                .isEmpty,
             "只有自己 → 没有要收掉的其它实例")
    tb.expect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 100, bundleIdentifier: bundle),
                                                        (pid: 200, bundleIdentifier: bundle)])
                == [200],
             "同 bundle id 的旧实例 → 要收掉它")
    tb.expect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: bundle,
                                              running: [(pid: 300, bundleIdentifier: "com.apple.finder")])
                .isEmpty,
             "别的 App 不算同实例")
    tb.expect(UpdateInstall.otherInstancePIDs(ourPID: 100, bundleIdentifier: nil,
                                              running: [(pid: 200, bundleIdentifier: bundle)])
                .isEmpty,
             "自己的 bundle id 为空 → 不动别人")

    try? fm.removeItem(at: installRoot)

    // ============================================================
    // MARK: - 9) 更新提醒偏好：跳过此版本 / 不再提醒（UpdatePreferencesStore + UpdateReminderPolicy）
    // ============================================================

    let prefsSuite = "tShot.updateTests.\(UUID().uuidString)"
    let prefsDefaults = UserDefaults(suiteName: prefsSuite)!

    let defaultPrefs = UpdatePreferencesStore.load(defaults: prefsDefaults)
    tb.expect(defaultPrefs.skippedVersion == nil, "没存过：没跳过任何版本")
    tb.expect(!defaultPrefs.autoRemindersDisabled, "没存过：自动提醒开启")
    tb.expect(UpdateReminderPolicy.shouldAutoPrompt(version: "1.2.0", preferences: defaultPrefs),
              "默认偏好：自动检查会弹更新面板")

    // 存 / 读往返
    var savedPrefs = UpdatePreferences()
    savedPrefs.skippedVersion = "1.2.0"
    UpdatePreferencesStore.save(savedPrefs, defaults: prefsDefaults)
    let loadedSkip = UpdatePreferencesStore.load(defaults: prefsDefaults)
    tb.expectEqual(loadedSkip.skippedVersion, "1.2.0", "存过的跳过版本能读回来")
    tb.expect(!loadedSkip.autoRemindersDisabled, "只跳过版本不影响自动提醒开关")
    tb.expect(!UpdateReminderPolicy.shouldAutoPrompt(version: "1.2.0", preferences: loadedSkip),
              "跳过 1.2.0：不再自动提示 1.2.0")
    tb.expect(UpdateReminderPolicy.shouldAutoPrompt(version: "1.2.1", preferences: loadedSkip),
              "跳过 1.2.0：更高的 1.2.1 仍会提醒")
    tb.expect(UpdateReminderPolicy.shouldAutoPrompt(version: "1.3.0", preferences: loadedSkip),
              "跳过 1.2.0：更高的 1.3.0 仍会提醒")
    tb.expect(!UpdateReminderPolicy.shouldAutoPrompt(version: "1.2", preferences: loadedSkip),
              "跳过 1.2.0：\"1.2\" 归一成 1.2.0 也算同一个版本")
    tb.expect(!UpdateReminderPolicy.shouldAutoPrompt(version: "v1.2.0", preferences: loadedSkip),
              "跳过 1.2.0：带 v 前缀的 1.2.0 也算同一个版本")

    // 不再提醒
    var mutedPrefs = UpdatePreferences()
    mutedPrefs.autoRemindersDisabled = true
    UpdatePreferencesStore.save(mutedPrefs, defaults: prefsDefaults)
    let loadedMuted = UpdatePreferencesStore.load(defaults: prefsDefaults)
    tb.expect(loadedMuted.autoRemindersDisabled, "「不再提醒」能持久化")
    tb.expect(loadedMuted.skippedVersion == nil, "不再提醒不顺手记跳过版本")
    tb.expect(!UpdateReminderPolicy.shouldAutoPrompt(version: "9.9.9", preferences: loadedMuted),
              "不再提醒：任何新版本都不自动弹")

    // 清除 → 回到默认
    UpdatePreferencesStore.clearPersistence(defaults: prefsDefaults)
    tb.expect(UpdatePreferencesStore.load(defaults: prefsDefaults) == UpdatePreferences(),
              "清除持久化后回到默认偏好")

    // 损坏数据 / 未知版本 → 默认，不崩
    prefsDefaults.set(Data("not json{{".utf8), forKey: UpdatePreferencesStore.persistenceKey)
    tb.expect(UpdatePreferencesStore.load(defaults: prefsDefaults) == UpdatePreferences(),
              "损坏快照回退默认偏好")
    let unknownVersionJSON = Data("{\"version\":99,\"skippedVersion\":\"1.2.0\",\"autoRemindersDisabled\":true}".utf8)
    tb.expectEqual(UpdatePreferencesStore.preferences(from: unknownVersionJSON), UpdatePreferences(),
                   "未知快照版本回退默认偏好")

    // 快照里存了非法版本号 → 当没跳过（不挡更新）；合法版本号归一成规范串
    let invalidSkipJSON = Data("{\"version\":1,\"skippedVersion\":\"不是版本号\",\"autoRemindersDisabled\":false}".utf8)
    let invalidSkipPrefs = UpdatePreferencesStore.preferences(from: invalidSkipJSON)
    tb.expect(invalidSkipPrefs.skippedVersion == nil, "快照里的非法跳过版本号当没跳过")
    tb.expect(UpdateReminderPolicy.shouldAutoPrompt(version: "1.2.0", preferences: invalidSkipPrefs),
              "非法跳过版本号不挡任何版本")
    let shorthandSkipJSON = Data("{\"version\":1,\"skippedVersion\":\"1.2\",\"autoRemindersDisabled\":false}".utf8)
    tb.expectEqual(UpdatePreferencesStore.preferences(from: shorthandSkipJSON).skippedVersion, "1.2.0",
                   "快照里的 1.2 归一成 1.2.0")
    // 跳过版本缺失（老快照 / 只写过开关）
    let noSkipJSON = Data("{\"version\":1,\"autoRemindersDisabled\":true}".utf8)
    let noSkipPrefs = UpdatePreferencesStore.preferences(from: noSkipJSON)
    tb.expect(noSkipPrefs.skippedVersion == nil && noSkipPrefs.autoRemindersDisabled,
              "缺 skippedVersion 字段的快照能解析（只认开关）")
    // 策略自己兜底：偏好里塞了非法版本号也不挡更新
    var rawBadPrefs = UpdatePreferences()
    rawBadPrefs.skippedVersion = "bad"
    tb.expect(UpdateReminderPolicy.shouldAutoPrompt(version: "1.2.0", preferences: rawBadPrefs),
              "偏好里的非法跳过版本号不挡任何版本")

    prefsDefaults.removePersistentDomain(forName: prefsSuite)

    // ============================================================
    // MARK: - 10) 下载进度：单源进度 / 多源聚合 / 文案 / 阶段
    // ============================================================

    let halfProgress = UpdateDownloadProgress(receivedBytes: 50, totalBytes: 100)
    tb.expectEqual(halfProgress.fraction ?? -1, 0.5, "50/100 → 0.5")
    tb.expectEqual(halfProgress.percent, 50, "50/100 → 50%")
    tb.expect(UpdateDownloadProgress(receivedBytes: 50, totalBytes: nil).fraction == nil, "总字节未知 → 不确定进度")
    tb.expect(UpdateDownloadProgress(receivedBytes: 50, totalBytes: 0).totalBytes == nil, "总字节 0 → 当未知")
    tb.expect(UpdateDownloadProgress(receivedBytes: 50, totalBytes: -1).fraction == nil, "总字节 -1 → 当未知")
    tb.expectEqual(UpdateDownloadProgress(receivedBytes: -10, totalBytes: 100).receivedBytes, 0, "负字节夹到 0")
    tb.expectEqual(UpdateDownloadProgress(receivedBytes: 150, totalBytes: 100).fraction ?? -1, 1, "超过总字节夹到 1")
    tb.expectEqual(UpdateDownloadProgress(receivedBytes: 150, totalBytes: 100).percent, 100, "超过总字节 → 100%")
    tb.expectEqual(UpdateDownloadProgress(receivedBytes: 1, totalBytes: 3).percent, 33, "1/3 → 33%")
    tb.expectEqual(UpdateDownloadProgress(receivedBytes: 2, totalBytes: 3).percent, 67, "2/3 → 67%")

    // 聚合：空
    var aggregator = UpdateDownloadProgressAggregator()
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(), "空聚合 → 0 / 不确定")
    tb.expect(aggregator.snapshot().fraction == nil, "空聚合没有百分比")

    let urlA = URL(string: "https://example.com/a.zip")!
    let urlB = URL(string: "https://example.com/b.zip")!
    let urlC = URL(string: "https://example.com/c.zip")!

    // 聚合：单源
    aggregator.update(url: urlA, receivedBytes: 25, totalBytes: 100)
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 25, totalBytes: 100),
                   "单源 25/100")
    // 同一候选的进度只增不减
    aggregator.update(url: urlA, receivedBytes: 10, totalBytes: 100)
    tb.expectEqual(aggregator.snapshot().receivedBytes, 25, "同一候选回退的进度被忽略")

    // 聚合：多源取最靠前的
    aggregator.update(url: urlB, receivedBytes: 60, totalBytes: 100)
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 60, totalBytes: 100),
                   "多源取完成比例最高的（B 60% > A 25%）")
    tb.expectEqual(aggregator.snapshot().percent, 60, "多源聚合百分比")
    // 总字节未知的候选不抢已知总字节候选的风头
    aggregator.update(url: urlC, receivedBytes: 999_999, totalBytes: nil)
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 60, totalBytes: 100),
                   "有已知总字节的候选时优先显示它（百分比才是准的）")

    // complete：记成满进度
    aggregator.complete(url: urlB)
    tb.expectEqual(aggregator.snapshot().fraction ?? -1, 1, "complete 后记为 100%")
    tb.expectEqual(aggregator.snapshot().receivedBytes, 100, "complete 把字节记满")

    // remove：剔除校验没过的候选，退回其它候选
    aggregator.remove(url: urlB)
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 25, totalBytes: 100),
                   "剔除 B 后退回 A 的 25/100")
    aggregator.remove(url: urlA)
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 999_999, totalBytes: nil),
                   "只剩总字节未知的候选 → 不确定进度，显示已下载字节")
    tb.expect(aggregator.snapshot().fraction == nil, "只剩未知总字节候选时没有百分比")
    aggregator.remove(url: URL(string: "https://example.com/never-seen.zip")!)
    tb.expectEqual(aggregator.snapshot().receivedBytes, 999_999, "剔除不存在的候选不影响快照")
    aggregator.reset()
    tb.expectEqual(aggregator.snapshot(), UpdateDownloadProgress(), "reset 后回到初始快照")

    // 总字节未知时取已下载字节最多的那个
    var unknownAggregator = UpdateDownloadProgressAggregator()
    unknownAggregator.update(url: urlA, receivedBytes: 500, totalBytes: nil)
    unknownAggregator.update(url: urlB, receivedBytes: 1200, totalBytes: nil)
    tb.expectEqual(unknownAggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 1200, totalBytes: nil),
                   "都未知总字节 → 取已下载字节最多的候选")
    unknownAggregator.update(url: urlB, receivedBytes: 1200, totalBytes: 5000)
    tb.expectEqual(unknownAggregator.snapshot(), UpdateDownloadProgress(receivedBytes: 1200, totalBytes: 5000),
                   "候选取到 Content-Length 后开始显示百分比")
    tb.expectEqual(unknownAggregator.snapshot().percent, 24, "1200/5000 → 24%")

    // 文案：字节
    tb.expectEqual(UpdateProgressText.bytes(0), "0 B", "0 字节")
    tb.expectEqual(UpdateProgressText.bytes(-5), "0 B", "负数字节夹到 0 B")
    tb.expectEqual(UpdateProgressText.bytes(999), "999 B", "999 B")
    tb.expectEqual(UpdateProgressText.bytes(1_000), "1 KB", "1000 → 1 KB")
    tb.expectEqual(UpdateProgressText.bytes(1_234), "1 KB", "1234 → 1 KB")
    tb.expectEqual(UpdateProgressText.bytes(1_500_000), "1.5 MB", "1500000 → 1.5 MB")
    tb.expectEqual(UpdateProgressText.bytes(45_600_000), "45.6 MB", "45600000 → 45.6 MB")
    tb.expectEqual(UpdateProgressText.bytes(1_250_000_000), "1.25 GB", "1250000000 → 1.25 GB")

    // 文案 / 阶段状态行（固定界面语言测，别依赖测试机系统语言）
    let previousLanguage = L10n.language
    L10n.language = .simplifiedChinese
    tb.expectEqual(UpdateProgressText.downloading(UpdateDownloadProgress(receivedBytes: 12_300_000, totalBytes: 45_600_000)),
                   "已下载 12.3 MB / 45.6 MB（27%）", "下载中文案（有总大小）")
    tb.expectEqual(UpdateProgressText.downloading(UpdateDownloadProgress(receivedBytes: 12_300_000, totalBytes: nil)),
                   "已下载 12.3 MB", "下载中文案（总大小未知）")
    tb.expectEqual(UpdateProgressText.downloading(UpdateDownloadProgress()),
                   "已下载 0 B", "下载中文案（还没开始）")

    let verifyingPhase = UpdateProgressPhase.verifying
    let unzippingPhase = UpdateProgressPhase.unzipping
    let installingPhase = UpdateProgressPhase.installing
    let downloadingPhase = UpdateProgressPhase.downloading(halfProgress)
    tb.expectEqual(downloadingPhase.fraction ?? -1, 0.5, "下载阶段比例 0.5")
    tb.expect(downloadingPhase.allowsCancel, "下载阶段可取消")
    tb.expect(downloadingPhase.isDownloading, "下载阶段 isDownloading")
    tb.expect(verifyingPhase.fraction == nil, "校验阶段进度条走不确定样式")
    tb.expect(verifyingPhase.allowsCancel, "校验阶段可取消")
    tb.expect(!verifyingPhase.isDownloading, "校验阶段不是下载中")
    tb.expectEqual(verifyingPhase.statusText, "正在校验更新包…", "校验阶段文案")
    tb.expect(unzippingPhase.allowsCancel, "解压阶段可取消")
    tb.expectEqual(unzippingPhase.statusText, "正在解压更新包…", "解压阶段文案")
    tb.expect(!installingPhase.allowsCancel, "安装阶段不可取消")
    tb.expect(!installingPhase.isDownloading, "安装阶段不是下载中")
    tb.expect(installingPhase.statusText.contains("正在安装"), "安装阶段文案")
    L10n.language = .english
    tb.expectEqual(verifyingPhase.statusText, "Verifying the update package…", "校验阶段英文文案")
    tb.expectEqual(unzippingPhase.statusText, "Unzipping the update package…", "解压阶段英文文案")
    tb.expectEqual(UpdateProgressText.downloading(UpdateDownloadProgress(receivedBytes: 1_500_000, totalBytes: 3_000_000)),
                   "Downloaded 1.5 MB of 3.0 MB (50%)", "下载中英文文案")
    L10n.language = previousLanguage

    // ============================================================
    // MARK: - 11) 进度上报口（UpdateProgressReporter）：节流 / 阶段推进 / 校验失败退回
    // ============================================================

    final class FakeClock: @unchecked Sendable {
        var now: TimeInterval = 1000
    }
    final class PhaseLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [UpdateProgressPhase] = []
        func append(_ phase: UpdateProgressPhase) {
            lock.lock(); items.append(phase); lock.unlock()
        }
        var phases: [UpdateProgressPhase] {
            lock.lock(); defer { lock.unlock() }
            return items
        }
        var last: UpdateProgressPhase? { phases.last }
    }

    let clock = FakeClock()
    let log = PhaseLog()
    let reporter = UpdateProgressReporter(clock: { clock.now }, onPhase: { log.append($0) })
    tb.expectEqual(reporter.currentPhase, .downloading(UpdateDownloadProgress()), "上报口初始：下载中 0")
    tb.expect(log.phases.isEmpty, "上报口初始不回调")

    // 第一次进度立即上报（起始时间足够久远）
    let rUrlA = URL(string: "https://example.com/reporter-a.zip")!
    let rUrlB = URL(string: "https://example.com/reporter-b.zip")!
    reporter.update(url: rUrlA, receivedBytes: 10, totalBytes: 100)
    tb.expectEqual(log.phases.count, 1, "第一次进度上报")
    tb.expectEqual(log.last, .downloading(UpdateDownloadProgress(receivedBytes: 10, totalBytes: 100)),
                   "第一次进度内容 10/100")
    tb.expectEqual(reporter.currentPhase, log.last, "currentPhase 跟着最新阶段")

    // 0.05 秒后的进度被节流（快照记下了，但先不回调）
    clock.now += 0.05
    reporter.update(url: rUrlA, receivedBytes: 20, totalBytes: 100)
    tb.expectEqual(log.phases.count, 1, "节流窗口内的进度不回调")
    tb.expectEqual(reporter.currentPhase, .downloading(UpdateDownloadProgress(receivedBytes: 10, totalBytes: 100)),
                   "节流期间 currentPhase 还是上次上报的值")
    // 过了 0.1 秒后一起补上（聚合里已经记到 20）
    clock.now += 0.06
    reporter.update(url: rUrlA, receivedBytes: 30, totalBytes: 100)
    tb.expectEqual(log.phases.count, 2, "节流窗口过后再回调")
    tb.expectEqual(log.last, .downloading(UpdateDownloadProgress(receivedBytes: 30, totalBytes: 100)),
                   "补上的是最新进度 30/100")

    // 到 100% 不节流，立即上报
    clock.now += 0.01
    reporter.update(url: rUrlA, receivedBytes: 100, totalBytes: 100)
    tb.expectEqual(log.phases.count, 3, "到 100% 立即上报（不等节流）")
    tb.expectEqual(log.last?.fraction ?? -1, 1, "100% 进度")

    // 进度没变不重复回调
    clock.now += 1
    reporter.update(url: rUrlA, receivedBytes: 100, totalBytes: 100)
    tb.expectEqual(log.phases.count, 3, "进度没变不重复回调")

    // complete：窗口内也强制上报满进度
    let clock2 = FakeClock()
    let log2 = PhaseLog()
    let reporter2 = UpdateProgressReporter(clock: { clock2.now }, onPhase: { log2.append($0) })
    reporter2.update(url: rUrlA, receivedBytes: 400, totalBytes: 1000)
    tb.expectEqual(log2.phases.count, 1, "reporter2 首次进度")
    clock2.now += 0.01
    reporter2.complete(url: rUrlA)
    tb.expectEqual(log2.last, .downloading(UpdateDownloadProgress(receivedBytes: 1000, totalBytes: 1000)),
                   "complete 立即上报满进度（不受节流限制）")
    // 未知的候选 complete 不影响进度
    reporter2.complete(url: rUrlB)
    tb.expectEqual(log2.last, .downloading(UpdateDownloadProgress(receivedBytes: 1000, totalBytes: 1000)),
                   "complete 未知候选不改变进度")

    // 进入校验：之后迟到的下载进度被忽略
    reporter.enterVerifying()
    tb.expectEqual(reporter.currentPhase, .verifying, "进入校验阶段")
    tb.expectEqual(log.last, .verifying, "校验阶段回调")
    let countAfterVerify = log.phases.count
    reporter.update(url: rUrlA, receivedBytes: 50, totalBytes: 999)
    tb.expectEqual(log.phases.count, countAfterVerify, "校验阶段忽略下载进度")
    reporter.complete(url: rUrlB)
    tb.expectEqual(log.phases.count, countAfterVerify, "校验阶段忽略 complete")
    tb.expectEqual(reporter.currentPhase, .verifying, "校验阶段不被打回下载中")
    reporter.enterVerifying()
    tb.expectEqual(log.phases.count, countAfterVerify, "重复进入同一阶段不重复回调")

    // 校验没过：剔除该候选，退回下载中，按剩余候选显示
    reporter.enterVerifying()   // 已在 verifying，无变化
    reporter.rejectCandidate(url: rUrlA)
    tb.expectEqual(reporter.currentPhase, .downloading(UpdateDownloadProgress()), "只剩被剔除的候选时退回初始下载态")
    tb.expectEqual(log.last, .downloading(UpdateDownloadProgress()), "剔除候选后回调下载态")
    // 非校验阶段 rejectCandidate 不生效
    let countAfterReject = log.phases.count
    reporter.rejectCandidate(url: rUrlA)
    tb.expectEqual(log.phases.count, countAfterReject, "下载阶段 rejectCandidate 不生效")

    // 两个候选：校验 A 失败后按 B 的进度显示
    let clock3 = FakeClock()
    let log3 = PhaseLog()
    let reporter3 = UpdateProgressReporter(clock: { clock3.now }, onPhase: { log3.append($0) })
    reporter3.update(url: rUrlA, receivedBytes: 100, totalBytes: 200)
    reporter3.update(url: rUrlB, receivedBytes: 50, totalBytes: 200)
    tb.expectEqual(reporter3.currentPhase, .downloading(UpdateDownloadProgress(receivedBytes: 100, totalBytes: 200)),
                   "两个候选取最靠前的 A（100/200）")
    reporter3.enterVerifying()
    clock3.now += 1
    reporter3.rejectCandidate(url: rUrlA)
    tb.expectEqual(reporter3.currentPhase, .downloading(UpdateDownloadProgress(receivedBytes: 50, totalBytes: 200)),
                   "A 校验失败后按剩下的 B（50/200）显示")
    tb.expectEqual(log3.last, .downloading(UpdateDownloadProgress(receivedBytes: 50, totalBytes: 200)),
                   "回退到下载中的回调内容")
    // 回到下载中后又能接受进度了
    clock3.now += 1
    reporter3.update(url: rUrlB, receivedBytes: 80, totalBytes: 200)
    tb.expectEqual(reporter3.currentPhase, .downloading(UpdateDownloadProgress(receivedBytes: 80, totalBytes: 200)),
                   "回到下载中后继续接受进度")

    // 解压 / 安装阶段
    reporter3.enterUnzipping()
    tb.expectEqual(reporter3.currentPhase, .unzipping, "进入解压阶段")
    tb.expectEqual(log3.last, .unzipping, "解压阶段回调")
    reporter3.enterInstalling()
    tb.expectEqual(reporter3.currentPhase, .installing, "进入安装阶段")
    tb.expectEqual(log3.last, .installing, "安装阶段回调")
    tb.expect(!(log3.last?.allowsCancel ?? true), "安装阶段不再可取消")
    let countInstalling = log3.phases.count
    reporter3.update(url: rUrlB, receivedBytes: 199, totalBytes: 200)
    reporter3.enterVerifying()
    reporter3.enterUnzipping()
    tb.expectEqual(log3.phases.count, countInstalling, "安装阶段之后不再响应进度 / 阶段回退")
    tb.expectEqual(reporter3.currentPhase, .installing, "安装阶段保持不变")

    // ============================================================
    // MARK: - 12) 当前下载源提示：显示名 / 聚合器当前源 / 上报口切源
    // ============================================================

    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "https://github.com/gabinlin1990/tShot/releases/download/v1.0.1/tShot.zip")!),
                   "GitHub", "github.com → GitHub")
    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "https://objects.githubusercontent.com/x.zip")!),
                   "GitHub", "*.github.com → GitHub")
    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot.zip")!),
                   "Gitee", "gitee.com → Gitee")
    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "https://mirror.gitee.com/a.zip")!),
                   "Gitee", "*.gitee.com → Gitee")
    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "http://127.0.0.1:8000/tShot.zip")!),
                   "127.0.0.1", "其它地址用主机名（调试覆盖也能认出是哪个源）")
    tb.expectEqual(UpdateProgressText.sourceName(for: URL(string: "https://notgithub.com/a.zip")!),
                   "notgithub.com", "只是后缀像的其它域名不算 GitHub")

    let srcGitHub = URL(string: "https://github.com/gabinlin1990/tShot/releases/download/v1.0.1/tShot.zip")!
    let srcGitee = URL(string: "https://gitee.com/gabinlin/tShop/releases/download/v1.0.1/tShot.zip")!
    var srcAggregator = UpdateDownloadProgressAggregator()
    tb.expect(srcAggregator.activeURL() == nil, "还没有候选时当前源为 nil")
    srcAggregator.update(url: srcGitHub, receivedBytes: 100, totalBytes: 1000)
    tb.expectEqual(srcAggregator.activeURL(), Optional(srcGitHub), "只有 GitHub 在报进度 → 当前源 GitHub")
    srcAggregator.update(url: srcGitee, receivedBytes: 400, totalBytes: 1000)
    tb.expectEqual(srcAggregator.activeURL(), Optional(srcGitee), "Gitee 完成比例更高 → 当前源切到 Gitee")
    srcAggregator.remove(url: srcGitee)
    tb.expectEqual(srcAggregator.activeURL(), Optional(srcGitHub), "Gitee 被剔除 → 当前源回到 GitHub")
    srcAggregator.reset()
    tb.expect(srcAggregator.activeURL() == nil, "reset 后当前源为 nil")

    final class SourceLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [URL?] = []
        func append(_ url: URL?) { lock.lock(); items.append(url); lock.unlock() }
        var urls: [URL?] { lock.lock(); defer { lock.unlock() }; return items }
    }

    let sClock = FakeClock()
    let sLog = PhaseLog()
    let sSources = SourceLog()
    let sReporter = UpdateProgressReporter(clock: { sClock.now },
                                          onPhase: { sLog.append($0) },
                                          onSourceChange: { sSources.append($0) })
    tb.expect(sReporter.currentSourceURL == nil, "上报口初始没有当前源")
    tb.expect(sSources.urls.isEmpty, "初始不发源回调")
    sReporter.update(url: srcGitHub, receivedBytes: 10, totalBytes: 1000)
    tb.expectEqual(sReporter.currentSourceURL, Optional(srcGitHub), "首次进度 → 当前源 GitHub")
    tb.expectEqual(sSources.urls, [Optional(srcGitHub)], "首次进度发一次源回调")
    sReporter.update(url: srcGitHub, receivedBytes: 20, totalBytes: 1000)
    tb.expectEqual(sSources.urls.count, 1, "同一源继续报进度不重复发源回调")
    sClock.now += 0.05   // 节流窗口内
    sReporter.update(url: srcGitee, receivedBytes: 200, totalBytes: 1000)
    tb.expectEqual(sReporter.currentSourceURL, Optional(srcGitee), "Gitee 领先 → 当前源切到 Gitee")
    tb.expectEqual(sSources.urls.count, 2, "切源在节流窗口内也立即发回调")

    // 下载失败自动切源：失败的候选剔除后，进度与当前源切到还在下的候选
    let sClock2 = FakeClock()
    let sLog2 = PhaseLog()
    let sSources2 = SourceLog()
    let sReporter2 = UpdateProgressReporter(clock: { sClock2.now },
                                            onPhase: { sLog2.append($0) },
                                            onSourceChange: { sSources2.append($0) })
    sReporter2.update(url: srcGitHub, receivedBytes: 300, totalBytes: 1000)
    sReporter2.update(url: srcGitee, receivedBytes: 100, totalBytes: 1000)
    tb.expectEqual(sReporter2.currentSourceURL, Optional(srcGitHub), "GitHub 领先 → 当前源 GitHub")
    sReporter2.candidateFailed(url: srcGitHub)
    tb.expectEqual(sReporter2.currentSourceURL, Optional(srcGitee), "GitHub 下载失败 → 当前源自动切到 Gitee")
    tb.expectEqual(sReporter2.currentPhase, .downloading(UpdateDownloadProgress(receivedBytes: 100, totalBytes: 1000)),
                   "失败候选被剔除，进度切到 Gitee 的 100/1000")
    tb.expectEqual(sSources2.urls, [Optional(srcGitHub), Optional(srcGitee)], "失败切源发源回调")
    tb.expectEqual(sLog2.last, .downloading(UpdateDownloadProgress(receivedBytes: 100, totalBytes: 1000)),
                   "切源后立即上报进度")
    sReporter2.candidateFailed(url: srcGitee)
    tb.expect(sReporter2.currentSourceURL == nil, "全部候选失败 → 当前源为 nil")
    tb.expectEqual(sReporter2.currentPhase, .downloading(UpdateDownloadProgress()), "全部失败后回到初始下载态")
    tb.expectEqual(sSources2.urls.count, 3, "全部失败再发一次 nil 源回调")
    tb.expect(sSources2.urls.last! == nil, "最后一个源回调是 nil")

    // 校验失败剔除候选同样切源；进入校验后迟到的下载进度不改源
    let sClock3 = FakeClock()
    let sSources3 = SourceLog()
    let sReporter3 = UpdateProgressReporter(clock: { sClock3.now },
                                            onPhase: { _ in },
                                            onSourceChange: { sSources3.append($0) })
    sReporter3.update(url: srcGitHub, receivedBytes: 800, totalBytes: 1000)
    sReporter3.update(url: srcGitee, receivedBytes: 200, totalBytes: 1000)
    sReporter3.enterVerifying()
    sReporter3.rejectCandidate(url: srcGitHub)
    tb.expectEqual(sReporter3.currentSourceURL, Optional(srcGitee), "GitHub 校验失败 → 当前源切回 Gitee")
    sReporter3.enterVerifying()
    let srcCountAfterVerify = sSources3.urls.count
    sReporter3.update(url: srcGitHub, receivedBytes: 900, totalBytes: 1000)
    tb.expectEqual(sSources3.urls.count, srcCountAfterVerify, "校验阶段忽略迟到的进度（不改源）")

    // 下载源提示文案（中 / 英）
    L10n.language = .simplifiedChinese
    tb.expectEqual(L10n.t("下载源：%@", "Download source: %@", "GitHub"), "下载源：GitHub", "中文下载源提示")
    tb.expectEqual(L10n.t("已尝试下载源：%@", "Tried download sources: %@", "GitHub / Gitee"),
                   "已尝试下载源：GitHub / Gitee", "中文已尝试源提示")
    L10n.language = .english
    tb.expectEqual(L10n.t("下载源：%@", "Download source: %@", "Gitee"), "Download source: Gitee", "英文下载源提示")
    L10n.language = previousLanguage

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 更新器  \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 更新器 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
