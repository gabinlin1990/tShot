import Cocoa
import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("ShelfStoreTests.swift")

// 截图暂存（ShelfStore）单测：张数配置夹取 / 存取顺序 / 超上限淘汰 / 删文件 /
// 索引损坏回退 + 坏索引先备份 / 逐条容错 / 路径安全 / 重复 id 去重

/// 通知回调计数盒（类引用避免闭包捕获可变局部变量）
private final class ShelfChangeCounter {
    var count = 0
}

/// 在同步测试里跑 async 操作：泵主 RunLoop，超时返回 nil
private final class SSAsyncBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    func set(_ value: Result<T, Error>) { lock.withLock { result = value } }
    func get() -> Result<T, Error>? { lock.withLock { result } }
}

private func ssRunAsync<T>(timeout: TimeInterval = 5,
                           _ operation: @escaping () async throws -> T) -> Result<T, Error>? {
    let box = SSAsyncBox<T>()
    Task {
        do {
            box.set(.success(try await operation()))
        } catch {
            box.set(.failure(error))
        }
    }
    let deadline = Date().addingTimeInterval(timeout)
    while box.get() == nil, Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }
    return box.get()
}

/// 列出目录里的坏索引备份文件（`index.corrupt-*.json`）
private func shelfCorruptBackups(in dir: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        .filter { $0.hasPrefix("index.corrupt-") && $0.hasSuffix(".json") }
        .sorted()
}

/// 列出两阶段更新 / 回滚测试关注的隐藏临时 / 备份文件（`.tshot-shelf-*`）
private func shelfStageLeftovers(in dir: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        .filter { $0.hasPrefix(".tshot-shelf-") }
        .sorted()
}

/// 手写一条索引记录 JSON（createdAt 按 JSONEncoder 默认的「2001 起秒数」写数值），
/// 用来构造索引损坏 / 路径穿越 / 数值非法的各种现场
private func shelfEntryJSON(id: String, fileName: String, createdAt: Double = 700_000_000,
                            pixelWidth: Int = 40, pixelHeight: Int = 24,
                            pointWidth: Double = 20, pointHeight: Double = 12,
                            revision: Int? = nil) -> String {
    var json = """
    {"id":"\(id)","fileName":"\(fileName)","createdAt":\(createdAt),\
    "pixelWidth":\(pixelWidth),"pixelHeight":\(pixelHeight),\
    "pointWidth":\(pointWidth),"pointHeight":\(pointHeight)
    """
    if let revision { json += ",\"revision\":\(revision)" }
    return json + "}"
}

/// 生成一张确定性的纯色/条纹 CGImage（宽高像素）
private func shMakeImage(width: Int, height: Int, seed: Int = 0) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8((x * 7 + seed * 31) % 251)
            bytes[i + 1] = UInt8((y * 5 + seed * 17) % 251)
            bytes[i + 2] = UInt8((x + y + seed * 13) % 251)
            bytes[i + 3] = 255
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

func runShelfStoreTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tShot-shelf-tests-\(UUID().uuidString)", isDirectory: true)
    let dir = root.appendingPathComponent("shelf", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    // ============================================================
    // MARK: - 最多保存张数配置（1–30，默认 10）
    // ============================================================

    tb.expectEqual(ShelfStore.clampedMaxCount(0), 1, "0 → 夹到 1")
    tb.expectEqual(ShelfStore.clampedMaxCount(-5), 1, "负数 → 夹到 1")
    tb.expectEqual(ShelfStore.clampedMaxCount(1), 1, "1 → 1")
    tb.expectEqual(ShelfStore.clampedMaxCount(15), 15, "15 → 15")
    tb.expectEqual(ShelfStore.clampedMaxCount(30), 30, "30 → 30")
    tb.expectEqual(ShelfStore.clampedMaxCount(31), 30, "31 → 夹到 30")

    let suiteName = "tShot.tests.shelfStore"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    tb.expectEqual(ShelfStore.loadMaxCount(defaults: defaults), 10, "没配过 → 默认 10 张")
    ShelfStore.saveMaxCount(25, defaults: defaults)
    tb.expectEqual(ShelfStore.loadMaxCount(defaults: defaults), 25, "存 25 → 读回 25")
    ShelfStore.saveMaxCount(99, defaults: defaults)
    tb.expectEqual(ShelfStore.loadMaxCount(defaults: defaults), 30, "存 99 → 读回夹到 30")
    ShelfStore.saveMaxCount(0, defaults: defaults)
    tb.expectEqual(ShelfStore.loadMaxCount(defaults: defaults), 1, "存 0 → 读回夹到 1")
    defaults.removePersistentDomain(forName: suiteName)

    // ============================================================
    // MARK: - 空目录 / 索引缺失 / 索引损坏
    // ============================================================

    let store = ShelfStore(directory: dir)
    tb.expectEqual(store.entries().count, 0, "目录不存在 → 空列表")
    tb.expect(store.image(id: "nope") == nil, "查不存在的 id → nil")
    tb.expectEqual(store.remove(id: "nope"), false, "删不存在的 id → false")

    // ============================================================
    // MARK: - 存入 / 元数据 / 读回图片
    // ============================================================

    let imgA = shMakeImage(width: 40, height: 24, seed: 1)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let entryA = store.add(image: imgA, pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 10)
    tb.expect(entryA != nil, "存入成功返回条目")
    guard let a = entryA else {
        print("❌ 截图暂存 \(tb.failures)/\(tb.checks) 项断言失败")
        return tb.failures
    }
    tb.expectEqual(a.pixelWidth, 40, "像素宽 40")
    tb.expectEqual(a.pixelHeight, 24, "像素高 24")
    tb.expectEqual(a.pointWidth, 20, "点宽 20")
    tb.expectEqual(a.pointHeight, 12, "点高 12")
    tb.expectEqual(a.pointSize, CGSize(width: 20, height: 12), "pointSize 换算")
    tb.expectEqual(a.createdAt, t0, "创建时间原样保存")
    tb.expect(fm.fileExists(atPath: dir.appendingPathComponent(a.fileName).path), "PNG 文件已写盘")
    tb.expectEqual(store.entries().count, 1, "索引里 1 条")

    let loaded = store.image(for: a)
    tb.expect(loaded != nil, "按条目读回图片")
    tb.expectEqual(loaded?.width ?? -1, 40, "读回像素宽 40")
    tb.expectEqual(loaded?.height ?? -1, 24, "读回像素高 24")
    tb.expect(store.image(id: a.id) != nil, "按 id 读回图片")

    // pointSize 传 .zero → 按 1/2 像素尺寸兜底
    let imgB = shMakeImage(width: 60, height: 30, seed: 2)
    let entryB = store.add(image: imgB, pointSize: .zero, createdAt: t0.addingTimeInterval(60), maxCount: 10)
    tb.expectEqual(entryB?.pointSize, CGSize(width: 30, height: 15), "pointSize 为 0 → 像素 / 2 兜底")
    tb.expectEqual(store.entries().map(\.id), [entryB?.id ?? "", a.id], "最新在前")

    // ============================================================
    // MARK: - 超上限淘汰（最新在前，丢最旧 + 删文件）
    // ============================================================

    let cap = ShelfStore(directory: root.appendingPathComponent("cap", isDirectory: true))
    let capT = Date(timeIntervalSince1970: 1_700_100_000)
    let e1 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 1), pointSize: CGSize(width: 5, height: 5), createdAt: capT, maxCount: 2)!
    let e2 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 2), pointSize: CGSize(width: 5, height: 5), createdAt: capT.addingTimeInterval(1), maxCount: 2)!
    let e3 = cap.add(image: shMakeImage(width: 10, height: 10, seed: 3), pointSize: CGSize(width: 5, height: 5), createdAt: capT.addingTimeInterval(2), maxCount: 2)!
    tb.expectEqual(cap.entries().map(\.id), [e3.id, e2.id], "上限 2：保留最新两张，顺序最新在前")
    tb.expect(!fm.fileExists(atPath: cap.directory.appendingPathComponent(e1.fileName).path), "被淘汰的最旧文件已删")
    tb.expect(fm.fileExists(atPath: cap.directory.appendingPathComponent(e3.fileName).path), "最新文件还在")

    // 上限 1：只留最新一张
    let one = cap.add(image: shMakeImage(width: 10, height: 10, seed: 4), pointSize: CGSize(width: 5, height: 5),
                      createdAt: capT.addingTimeInterval(3), maxCount: 1)!
    tb.expectEqual(cap.entries().map(\.id), [one.id], "上限 1：只留最新一张")

    // ============================================================
    // MARK: - 删除单条 / 清空
    // ============================================================

    tb.expectEqual(store.remove(id: a.id), true, "删掉第一条 → true")
    tb.expect(!fm.fileExists(atPath: dir.appendingPathComponent(a.fileName).path), "删条同时删文件")
    tb.expectEqual(store.entries().map(\.id), [entryB?.id ?? ""], "索引只剩第二条")
    tb.expectEqual(store.remove(id: a.id), false, "重复删 → false")

    store.clear()
    tb.expectEqual(store.entries().count, 0, "清空后 0 条")
    tb.expect(!fm.fileExists(atPath: dir.appendingPathComponent(entryB?.fileName ?? "").path), "清空同时删文件")

    // ============================================================
    // MARK: - 索引损坏回退（不崩）+ 覆盖前先备份坏索引
    // ============================================================

    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let garbageIndex = Data("not json".utf8)
    try? garbageIndex.write(to: dir.appendingPathComponent("index.json"))
    tb.expectEqual(store.entries().count, 0, "索引损坏 → 当空列表（整份不是 JSON 数组）")
    let afterCorrupt = store.add(image: imgA, pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 5)
    tb.expect(afterCorrupt != nil, "损坏后仍能继续存入")
    tb.expectEqual(store.entries().count, 1, "损坏后新索引 1 条")
    // 覆盖坏索引前必须先另存原始证据：不然旧条目的图片 / 文档会永久成孤儿且无从追查
    tb.expectEqual(shelfCorruptBackups(in: dir).count, 1, "坏索引被另存为 index.corrupt-<ts>.json")
    let corruptBackupData = shelfCorruptBackups(in: dir).first
        .flatMap { try? Data(contentsOf: dir.appendingPathComponent($0)) }
    tb.expect(corruptBackupData == garbageIndex, "备份内容与原始坏索引逐字节一致（证据没丢）")

    // 默认目录路径以 tShot/shelf 结尾
    let defPath = ShelfStore.defaultDirectory.path
    tb.expect(defPath.hasSuffix("/tShot/shelf"), "默认目录在 Application Support/tShot/shelf")

    // ============================================================
    // MARK: - 索引抗损坏：逐条容错 / 路径安全 / 重复 id 去重 / 写失败回滚
    // ============================================================

    // 纯文件名判定（索引里的 id / fileName 会被直接拼成暂存目录内的路径）
    tb.expect(ShelfStore.isSafeFileName("abc.png"), "纯文件名合法")
    tb.expect(!ShelfStore.isSafeFileName("../x.png"), "含 ../ 不合法")
    tb.expect(!ShelfStore.isSafeFileName("a/b.png"), "含 / 不合法")
    tb.expect(!ShelfStore.isSafeFileName(""), "空串不合法")
    tb.expect(!ShelfStore.isSafeFileName("."), ". 不合法")
    tb.expect(!ShelfStore.isSafeFileName(".."), ".. 不合法")
    tb.expect(!ShelfStore.isSafeFileName("index.json"), "index.json 不是合法成品名")
    tb.expect(!ShelfStore.isSafeFileName("x.doc.json"), "文档名不是合法成品名")
    tb.expect(!ShelfStore.isSafeFileName("x.source.png"), "独立源图名不是合法成品名")
    tb.expect(!ShelfStore.isSafeFileName("x.jpg"), "非 PNG 成品名不合法")
    tb.expect(!ShelfStore.isSafeFileName("x.png.tmp"), "临时扩展名不合法")
    tb.expect(!ShelfStore.isSafeFileName(".hidden.png"), "隐藏临时 PNG 不合法")
    tb.expect(ShelfStore.isSafeIdentifier("keep-a"), "id 只需纯文件名（无扩展名也可）")
    tb.expect(!ShelfStore.isSafeIdentifier("../escape"), "id 含路径不合法")
    tb.expect(!ShelfStore.isSafeIdentifier("a/b"), "id 含斜杠不合法")

    let hardDir = root.appendingPathComponent("hardening", isDirectory: true)
    try? fm.createDirectory(at: hardDir, withIntermediateDirectories: true)
    let hardStore = ShelfStore(directory: hardDir)
    let hardIndex = hardDir.appendingPathComponent("index.json")
    func writeHardIndex(_ json: String) { try? Data(json.utf8).write(to: hardIndex) }

    // 一点坏数据（缺字段 / 类型不对 / 根本不是对象）只丢它自己，其余条目照旧可用 ——
    // 以前一条坏记录就让整表解码失败返回 []，下次存入把索引覆盖成只剩新条目，旧文件全成孤儿
    writeHardIndex("""
    [
      {"id":"missing-fields","fileName":"missing-fields.png"},
      {"id":"wrong-type","fileName":"wrong-type.png","createdAt":10,"pixelWidth":"40","pixelHeight":24,"pointWidth":20,"pointHeight":12},
      "not-an-object",
      \(shelfEntryJSON(id: "keep-a", fileName: "keep-a.png")),
      \(shelfEntryJSON(id: "keep-b", fileName: "keep-b.png"))
    ]
    """)
    tb.expectEqual(hardStore.entries().map(\.id), ["keep-a", "keep-b"],
                   "单条坏数据只丢自己（缺字段 / 类型不对 / 非对象），好条目照旧保留")

    // 路径穿越的 id / fileName 整条丢弃（否则能读写 / 删到暂存目录之外）
    writeHardIndex("""
    [
      \(shelfEntryJSON(id: "../escape", fileName: "escape.png")),
      \(shelfEntryJSON(id: "subdir", fileName: "sub/escape.png")),
      \(shelfEntryJSON(id: "dotdot", fileName: "..")),
      \(shelfEntryJSON(id: "dot", fileName: ".")),
      \(shelfEntryJSON(id: "abs", fileName: "/etc/passwd")),
      \(shelfEntryJSON(id: "empty", fileName: "")),
      \(shelfEntryJSON(id: "safe", fileName: "safe.png"))
    ]
    """)
    tb.expectEqual(hardStore.entries().map(\.id), ["safe"],
                   "非纯文件名的 id / fileName 整条丢弃，只留合法条目")
    // 越界 id 拼出来的文档 / 源图路径也不能跑出暂存目录
    tb.expect(!hardStore.documentURL(id: "../escape").path.contains(".."),
              "越界 id 的文档路径不越出暂存目录")
    tb.expect(!hardStore.sourceImageURL(id: "../escape").path.contains(".."),
              "越界 id 的源图路径不越出暂存目录")

    // 跨用途 / 保留名 fileName（指向索引 / 别条文档 / 别条源图 / 隐藏临时文件）整条丢弃
    writeHardIndex("""
    [
      \(shelfEntryJSON(id: "index-hijack", fileName: "index.json")),
      \(shelfEntryJSON(id: "doc-collision", fileName: "other.doc.json")),
      \(shelfEntryJSON(id: "source-collision", fileName: "other.source.png")),
      \(shelfEntryJSON(id: "hidden-name", fileName: ".tmp.png")),
      \(shelfEntryJSON(id: "valid-png", fileName: "valid-png.png"))
    ]
    """)
    tb.expectEqual(hardStore.entries().map(\.id), ["valid-png"],
                   "跨用途 / 保留名 fileName 整条丢弃，只留合法 PNG 成品名")

    // 重复 fileName（大小写不敏感）只保留先出现的，避免两条互相删掉对方的成品文件
    writeHardIndex("""
    [
      \(shelfEntryJSON(id: "first-owner", fileName: "same.png")),
      \(shelfEntryJSON(id: "second-owner", fileName: "SAME.png"))
    ]
    """)
    tb.expectEqual(hardStore.entries().map(\.id), ["first-owner"],
                   "重复 fileName 去重，只留先出现的条目")

    // revision 上界：Int.max 解码钳到 maxRevision，nextRevision 饱和不溢出
    writeHardIndex("[\(shelfEntryJSON(id: "revmax", fileName: "revmax.png", revision: Int.max))]")
    tb.expectEqual(hardStore.entries().first?.revision ?? -1, ShelfStore.maxRevision,
                   "revision Int.max → 钳到 maxRevision")
    tb.expectEqual(ShelfStore.nextRevision(ShelfStore.maxRevision), ShelfStore.maxRevision,
                   "nextRevision 在上界饱和不再增长")
    tb.expectEqual(ShelfStore.nextRevision(Int.max), ShelfStore.maxRevision,
                   "nextRevision 对超大 revision 也安全")

    // 数值非法：负尺寸 / 非有限值按 0 处理（条目不丢），别让负尺寸流进布局与渲染
    writeHardIndex("""
    [
      {"id":"negative","fileName":"negative.png","createdAt":10,"pixelWidth":-40,"pixelHeight":-24,"pointWidth":-1.5,"pointHeight":-0.5,"revision":-3}
    ]
    """)
    let clampedEntry = hardStore.entries().first
    tb.expectEqual(clampedEntry?.id ?? "", "negative", "负尺寸条目不丢弃（钳制后仍可用）")
    tb.expectEqual(clampedEntry?.pixelWidth ?? -1, 0, "负像素宽钳到 0")
    tb.expectEqual(clampedEntry?.pixelHeight ?? -1, 0, "负像素高钳到 0")
    tb.expectEqual(clampedEntry?.pointWidth ?? -1, 0, "负点宽钳到 0")
    tb.expectEqual(clampedEntry?.pointHeight ?? -1, 0, "负点高钳到 0")
    tb.expectEqual(clampedEntry?.revision ?? -1, 1, "revision 写坏成负数 → 归 1")
    tb.expectEqual(ShelfStore.sanitizedPoint(.nan), 0, "NaN 点尺寸钳到 0")
    tb.expectEqual(ShelfStore.sanitizedPoint(.infinity), 0, "+inf 点尺寸钳到 0")
    tb.expectEqual(ShelfStore.sanitizedPoint(-.infinity), 0, "-inf 点尺寸钳到 0")

    // 重复 id 去重（保留先出现的 = 最新在前）→ 下游按 id 建字典不会 trap
    writeHardIndex("""
    [
      \(shelfEntryJSON(id: "dup", fileName: "dup-new.png", revision: 5)),
      \(shelfEntryJSON(id: "dup", fileName: "dup-old.png", revision: 1)),
      \(shelfEntryJSON(id: "other", fileName: "other.png"))
    ]
    """)
    let deduped = hardStore.entries()
    tb.expectEqual(deduped.map(\.id), ["dup", "other"], "重复 id 去重，只留一条")
    tb.expectEqual(deduped.first?.fileName ?? "", "dup-new.png", "重复 id 保留先出现的那条（索引最新在前）")
    tb.expectEqual(deduped.first?.revision ?? -1, 5, "重复 id 保留先出现那条的 revision")
    let dedupedByID = Dictionary(deduped.map { ($0.id, $0.revision) }, uniquingKeysWith: { first, _ in first })
    tb.expectEqual(dedupedByID.count, 2, "按 id 建字典：重复 id 不 trap（历史窗口同款写法）")

    // 部分损坏（有一条被丢弃）时：覆写前同样先备份，且好条目不能丢
    let partialDir = root.appendingPathComponent("partial", isDirectory: true)
    try? fm.createDirectory(at: partialDir, withIntermediateDirectories: true)
    try? Data("""
    [\(shelfEntryJSON(id: "keep-me", fileName: "keep-me.png")),{"id":"broken"}]
    """.utf8).write(to: partialDir.appendingPathComponent("index.json"))
    let partialStore = ShelfStore(directory: partialDir)
    tb.expectEqual(partialStore.entries().map(\.id), ["keep-me"], "部分损坏：好条目仍在")
    let partialAdded = partialStore.add(image: imgA, pointSize: CGSize(width: 20, height: 12),
                                       createdAt: t0, maxCount: 5)
    tb.expect(partialAdded != nil, "部分损坏索引后仍能存入")
    tb.expectEqual(partialStore.entries().count, 2, "存入后旧好条目 + 新条目都在（不再整表覆盖）")
    tb.expect(partialStore.entries().contains(where: { $0.id == "keep-me" }), "旧好条目没被覆盖丢")
    tb.expectEqual(shelfCorruptBackups(in: partialDir).count, 1, "有条目被丢弃时覆写前也备份原索引")

    // 索引写盘失败：add 返回 nil 并回滚刚写的 PNG，不留孤儿文件
    let failDir = root.appendingPathComponent("writefail", isDirectory: true)
    try? fm.createDirectory(at: failDir, withIntermediateDirectories: true)
    // 用同名目录占住 index.json → 索引写盘必失败，PNG 仍能正常落盘
    try? fm.createDirectory(at: failDir.appendingPathComponent("index.json"), withIntermediateDirectories: true)
    let failStore = ShelfStore(directory: failDir)
    let failedAdd = failStore.add(image: imgA, pointSize: CGSize(width: 20, height: 12),
                                  createdAt: t0, maxCount: 5)
    tb.expect(failedAdd == nil, "索引写盘失败 → add 返回 nil（不静默假装成功）")
    let orphanPNGs = ((try? fm.contentsOfDirectory(atPath: failDir.path)) ?? [])
        .filter { $0.hasSuffix(".png") }
    tb.expectEqual(orphanPNGs.count, 0, "索引写盘失败 → 回滚刚写的 PNG，不留孤儿文件")

    // 兜底：就算手工造出越界 fileName 的条目，读图也不再落到暂存目录之外
    let escapeEntry = ShelfEntry(id: "../escape", fileName: "../escape.png", createdAt: t0,
                                 pixelWidth: 40, pixelHeight: 24, pointWidth: 20, pointHeight: 12)
    tb.expect(hardStore.image(for: escapeEntry) == nil, "越界 fileName → image(for:) 返回 nil（不读目录外的文件）")
    tb.expect(!fm.fileExists(atPath: root.appendingPathComponent("escape.png").path),
              "没有文件被写到暂存目录之外")

    // ============================================================
    // MARK: - 变更通知（历史截图窗口等视图据此实时刷新）
    // ============================================================

    let notifyDir = root.appendingPathComponent("notify", isDirectory: true)
    let notifyStore = ShelfStore(directory: notifyDir)
    let changeCounter = ShelfChangeCounter()
    let observer = NotificationCenter.default.addObserver(
        forName: ShelfStore.didChangeNotification, object: nil, queue: nil
    ) { _ in
        changeCounter.count += 1
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    let added = notifyStore.add(image: imgA, pointSize: CGSize(width: 20, height: 12),
                                createdAt: t0, maxCount: 5)
    tb.expect(added != nil, "通知测试：存入成功")
    tb.expectEqual(changeCounter.count, 1, "存入新截图发一次变更通知")
    tb.expectEqual(notifyStore.remove(id: "missing"), false, "通知测试：删不存在的 id 返回 false")
    tb.expectEqual(changeCounter.count, 1, "删除不存在的条目不发通知")
    if let added {
        tb.expectEqual(notifyStore.remove(id: added.id), true, "通知测试：删除成功")
        tb.expectEqual(changeCounter.count, 2, "删除成功发一次变更通知")
    }
    notifyStore.clear()
    tb.expectEqual(changeCounter.count, 3, "清空发一次变更通知")

    // ============================================================
    // MARK: - 复用已编码 PNG 入库（复制到剪贴板顺手复用，不再整幅重编码）
    // ============================================================

    let reuseStore = ShelfStore(directory: root.appendingPathComponent("reuse", isDirectory: true))
    let reuseImage = shMakeImage(width: 30, height: 16, seed: 5)
    if let png = ScreenshotOutput.pngData(reuseImage) {
        let reused = reuseStore.add(pngData: png, pixelWidth: 30, pixelHeight: 16,
                                    pointSize: CGSize(width: 15, height: 8),
                                    createdAt: t0, maxCount: 5)
        tb.expect(reused != nil, "复用 PNG 数据入库成功")
        tb.expectEqual(reused?.pointSize, CGSize(width: 15, height: 8), "复用 PNG 的点尺寸原样保存")
        let back = reuseStore.image(for: reused!)
        tb.expect(back?.width == 30 && back?.height == 16, "复用 PNG 入库后读回尺寸正确")
        tb.expect(reuseStore.add(pngData: png, pixelWidth: 0, pixelHeight: 16, pointSize: .zero) == nil,
                 "像素尺寸为 0 → 拒绝入库")
    } else {
        tb.expect(false, "pngData 编码失败")
    }

    // ============================================================
    // MARK: - 缩略图（ImageIO 直接缩小，不解码整张原图）
    // ============================================================

    let thumbStore = ShelfStore(directory: root.appendingPathComponent("thumb", isDirectory: true))
    let thumbEntry = thumbStore.add(image: shMakeImage(width: 40, height: 24, seed: 7),
                                    pointSize: .zero, createdAt: t0, maxCount: 5)
    if let thumbEntry, let thumb = thumbStore.thumbnail(for: thumbEntry, maxPixel: 10) {
        tb.expect(thumb.width > 0 && thumb.height > 0, "缩略图尺寸有效")
        tb.expect(max(thumb.width, thumb.height) <= 10, "缩略图最长边 ≤ maxPixel")
    } else {
        tb.expect(false, "ShelfStore.thumbnail 生成失败")
    }
    tb.expect(thumbStore.thumbnail(id: thumbEntry?.id ?? "", maxPixel: 0) == nil, "maxPixel 0 → nil")

    // ============================================================
    // MARK: - 菜单小缩略图缓存（启动不解码；展开时解一次后复用；容量上限）
    // ============================================================

    ShelfThumbnailCache.shared.removeAll()
    if let thumbEntry {
        let hit1 = thumbStore.cachedThumbnail(for: thumbEntry, maxPixel: 10)
        let hit2 = thumbStore.cachedThumbnail(for: thumbEntry, maxPixel: 10)
        tb.expect(hit1 != nil && hit2 != nil, "cachedThumbnail 生成成功")
        tb.expect(hit1 === hit2, "同一条目同 revision 第二次命中缓存（同一 CGImage 对象，不重复解码）")
        tb.expect(hit1.map { max($0.width, $0.height) <= 10 && $0.width > 0 && $0.height > 0 } == true,
                  "cachedThumbnail 最长边 ≤ maxPixel")
        tb.expectEqual(ShelfThumbnailCache.shared.count, 1, "共享缓存记 1 条")
        let bumped = ShelfEntry(id: thumbEntry.id, fileName: thumbEntry.fileName, createdAt: thumbEntry.createdAt,
                                pixelWidth: thumbEntry.pixelWidth, pixelHeight: thumbEntry.pixelHeight,
                                pointWidth: thumbEntry.pointWidth, pointHeight: thumbEntry.pointHeight,
                                revision: thumbEntry.revision + 1)
        let hit3 = thumbStore.cachedThumbnail(for: bumped, maxPixel: 10)
        tb.expect(hit3 != nil && hit3 !== hit1, "revision 变 → 换键重新解码（不复用旧缩略图）")
        tb.expectEqual(ShelfThumbnailCache.shared.count, 2, "新旧 revision 各记一条")
        tb.expect(thumbStore.cachedThumbnail(for: thumbEntry, maxPixel: 0) == nil, "maxPixel 0 → nil 不入缓存")
        tb.expectEqual(ShelfThumbnailCache.shared.count, 2, "maxPixel 0 不污染缓存")
        tb.expect(thumbStore.cachedThumbnail(for: thumbEntry, maxPixel: 16) != nil, "不同 maxPixel 单独成键")
        tb.expectEqual(ShelfThumbnailCache.shared.count, 3, "不同 maxPixel 各记一条")
    } else {
        tb.expect(false, "cachedThumbnail 测试需要 thumbEntry")
    }
    ShelfThumbnailCache.shared.removeAll()
    tb.expectEqual(ShelfThumbnailCache.shared.count, 0, "removeAll 清空共享缓存")

    // 缓存类本身：FIFO 淘汰 / 重复写同键不重复占位 / limit 0 不存 / 键格式
    let shelfThumbCache = ShelfThumbnailCache(limit: 2)
    let shelfThumbCacheImage = shMakeImage(width: 8, height: 8, seed: 3)
    tb.expectEqual(ShelfThumbnailCache.key(id: "id-1", revision: 3, maxPixel: 72), "id-1#3#72",
                   "缓存键 = id#revision#maxPixel")
    shelfThumbCache.store(shelfThumbCacheImage, forKey: "a")
    shelfThumbCache.store(shelfThumbCacheImage, forKey: "b")
    shelfThumbCache.store(shelfThumbCacheImage, forKey: "a")
    tb.expectEqual(shelfThumbCache.count, 2, "重复写同键不重复占位")
    shelfThumbCache.store(shelfThumbCacheImage, forKey: "c")
    tb.expectEqual(shelfThumbCache.count, 2, "超过容量上限 → 只留 limit 条")
    tb.expect(shelfThumbCache.image(forKey: "a") == nil, "最旧的键被淘汰")
    tb.expect(shelfThumbCache.image(forKey: "b") === shelfThumbCacheImage
              && shelfThumbCache.image(forKey: "c") === shelfThumbCacheImage, "后写入的留下")
    shelfThumbCache.removeAll()
    tb.expectEqual(shelfThumbCache.count, 0, "removeAll 清空")
    tb.expect(shelfThumbCache.image(forKey: "b") == nil, "清空后查不到")
    let shelfZeroCache = ShelfThumbnailCache(limit: 0)
    shelfZeroCache.store(shelfThumbCacheImage, forKey: "x")
    tb.expectEqual(shelfZeroCache.count, 0, "limit 0 不存任何条目")
    tb.expect(ShelfThumbnailCache(limit: -5).limit == 0, "负 limit 夹到 0")

    // ============================================================
    // MARK: - 可编辑文档（CaptureDocument）持久化 / 历史更新 / 清理
    // ============================================================

    let docStore = ShelfStore(directory: root.appendingPathComponent("docs", isDirectory: true))
    let docImage = shMakeImage(width: 80, height: 40, seed: 11)
    let docEntry = docStore.add(image: docImage, pointSize: CGSize(width: 40, height: 20),
                                createdAt: t0, maxCount: 5)!
    let sourceImage = shMakeImage(width: 120, height: 70, seed: 12)
    let sourceData = ScreenshotOutput.pngData(sourceImage)!
    let rectAnnotation = Annotation(shape: .rectangle(CGRect(x: 6, y: 8, width: 12, height: 10)),
                                    color: NSColor(srgbRed: 1, green: 0.2, blue: 0.1, alpha: 1), lineWidth: 3)
    let draftA = CaptureDocumentDraft(canvasSize: CGSize(width: 60, height: 35),
                                      selection: CGRect(x: 4, y: 5, width: 50, height: 28),
                                      annotations: [rectAnnotation],
                                      transform: .identity)
    tb.expect(docStore.attachDocument(draftA, sourceImageData: sourceData,
                                      sourcePixelSize: CGSize(width: 120, height: 70), to: docEntry.id),
              "挂可编辑文档（独立源图）")
    tb.expect(docStore.hasDocument(id: docEntry.id), "hasDocument = true")
    tb.expect(fm.fileExists(atPath: docStore.documentURL(id: docEntry.id).path), "doc.json 已写盘")
    tb.expect(fm.fileExists(atPath: docStore.sourceImageURL(id: docEntry.id).path), "source.png 已写盘")
    if let doc = docStore.document(for: docEntry), let loadedSource = docStore.sourceImage(for: doc) {
        tb.expectEqual(doc.canvasSize, CGSize(width: 60, height: 35), "文档画布尺寸往返")
        tb.expectEqual(doc.selection, draftA.selection, "文档选区往返")
        tb.expectEqual(doc.annotations, draftA.annotations, "文档标注往返")
        tb.expectEqual(loadedSource.width, 120, "源图宽读回 120")
        tb.expectEqual(loadedSource.height, 70, "源图高读回 70")
    } else {
        tb.expect(false, "读回文档与源图")
    }

    // 原地更新：成品 / 文档替换、revision +1、源图保留
    let newFinal = shMakeImage(width: 50, height: 28, seed: 13)
    let draftB = CaptureDocumentDraft(canvasSize: draftA.canvasSize,
                                      selection: CGRect(x: 8, y: 6, width: 40, height: 22),
                                      annotations: [],
                                      transform: OutputTransform(quarterTurns: 1, flippedHorizontally: false))
    let updatedEntry = docStore.updateDocument(draftB, image: newFinal,
                                               pointSize: CGSize(width: 22, height: 40), for: docEntry.id)
    tb.expect(updatedEntry != nil, "历史更新返回更新后的条目")
    tb.expectEqual(updatedEntry?.revision ?? 0, 2, "更新后 revision +1")
    tb.expectEqual(updatedEntry?.pixelWidth ?? 0, 50, "更新后像素宽 50")
    tb.expectEqual(updatedEntry?.pixelHeight ?? 0, 28, "更新后像素高 28")
    tb.expectEqual(updatedEntry?.pointSize, CGSize(width: 22, height: 40), "更新后点尺寸 22×40")
    if let docB = updatedEntry.flatMap({ docStore.document(for: $0) }),
       let srcB = docStore.sourceImage(for: docB) {
        tb.expectEqual(docB.selection, draftB.selection, "更新后选区往返")
        tb.expectEqual(docB.transform, draftB.transform, "更新后变换往返")
        tb.expectEqual(srcB.width, 120, "更新后源图仍为原图 120")
        tb.expectEqual(srcB.height, 70, "更新后源图仍为原图 70")
    } else {
        tb.expect(false, "更新后读回文档与源图")
    }
    if let finalBack = docStore.image(id: docEntry.id) {
        tb.expect(finalBack.width == 50 && finalBack.height == 28, "更新后成品已替换为 50×28")
    } else {
        tb.expect(false, "更新后读回成品")
    }

    // 后台异步版 updateDocumentAsync：编码 + 写盘跑后台，结果 / 语义与同步版一致
    let asyncDraft = CaptureDocumentDraft(canvasSize: draftA.canvasSize,
                                          selection: CGRect(x: 10, y: 8, width: 30, height: 18),
                                          annotations: [], transform: .identity)
    let asyncImage = shMakeImage(width: 44, height: 24, seed: 14)
    let asyncUpdateResult = ssRunAsync {
        await docStore.updateDocumentAsync(asyncDraft, image: asyncImage,
                                           pointSize: CGSize(width: 22, height: 12), for: docEntry.id)
    }
    switch asyncUpdateResult {
    case .success(let entry)?:
        tb.expectEqual(entry?.revision ?? 0, 3, "updateDocumentAsync 更新后 revision 再 +1")
        tb.expectEqual(entry?.pixelWidth ?? 0, 44, "updateDocumentAsync 更新后像素宽 44")
        tb.expectEqual(entry?.pointSize ?? .zero, CGSize(width: 22, height: 12), "updateDocumentAsync 更新后点尺寸 22×12")
        if let back = docStore.image(id: docEntry.id) {
            tb.expectEqual(back.width, 44, "updateDocumentAsync 成品已替换（宽 44）")
        } else {
            tb.expect(false, "updateDocumentAsync 后读回成品")
        }
    case .failure(let error)?:
        tb.expect(false, "updateDocumentAsync 不应抛错：\(error)")
    case nil:
        tb.expect(false, "updateDocumentAsync 超时未完成")
    }
    let asyncMissingResult = ssRunAsync {
        await docStore.updateDocumentAsync(asyncDraft, image: asyncImage,
                                           pointSize: .zero, for: "no-such-entry-id")
    }
    switch asyncMissingResult {
    case .success(let entry)?:
        tb.expect(entry == nil, "updateDocumentAsync 条目不存在 → nil")
    case .failure(let error)?:
        tb.expect(false, "updateDocumentAsync 缺条目不应抛错：\(error)")
    case nil:
        tb.expect(false, "updateDocumentAsync 缺条目超时未完成")
    }

    // 命名上下文 {app}/{title}/{seq} 持久化：add 存下 / 读回 / 历史更新保留 / 老索引缺失回退
    let namingStore = ShelfStore(directory: root.appendingPathComponent("naming", isDirectory: true))
    let naming = FileNameContext(appName: "Xcode", windowTitle: "ContentView.swift", sequence: 7)
    let namedImage = shMakeImage(width: 20, height: 12, seed: 50)
    let namedEntry = namingStore.add(image: namedImage, pointSize: CGSize(width: 10, height: 6),
                                     createdAt: t0, maxCount: 5, naming: naming)!
    tb.expectEqual(namedEntry.naming, naming, "add(image:) 返回条目带命名上下文")
    tb.expectEqual(namingStore.entries().first?.namingContext, naming, "索引读回命名上下文")
    let namedPng = ScreenshotOutput.pngData(namedImage)!
    let pngNaming = FileNameContext(appName: "Safari", windowTitle: "Apple", sequence: 3)
    let namedPngEntry = namingStore.add(pngData: namedPng, pixelWidth: 20, pixelHeight: 12,
                                        pointSize: CGSize(width: 10, height: 6),
                                        createdAt: t0, maxCount: 5, naming: pngNaming)!
    tb.expectEqual(namedPngEntry.naming, pngNaming, "add(pngData:) 也保存命名上下文")
    let namedDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 20, height: 12),
                                          selection: CGRect(x: 0, y: 0, width: 20, height: 12),
                                          annotations: [], transform: .identity)
    tb.expect(namingStore.attachDocument(namedDraft, sourceImageData: nil, to: namedEntry.id),
              "命名测试：挂可编辑文档")
    let namedUpdated = namingStore.updateDocument(
        namedDraft,
        image: shMakeImage(width: 20, height: 12, seed: 51),
        pointSize: CGSize(width: 10, height: 6),
        for: namedEntry.id
    )
    tb.expectEqual(namedUpdated?.namingContext, naming, "updateDocument 保留原命名上下文")
    let legacyNamingData = Data("[\(shelfEntryJSON(id: "legacyNaming", fileName: "legacyNaming.png"))]".utf8)
    if let legacyNamingEntries = try? JSONDecoder().decode([ShelfEntry].self, from: legacyNamingData),
       let legacyNaming = legacyNamingEntries.first {
        tb.expect(legacyNaming.naming == nil, "老索引缺 naming → nil")
        tb.expectEqual(legacyNaming.namingContext, FileNameContext.empty, "老索引缺 naming → 回退 .empty")
    } else {
        tb.expect(false, "老索引缺 naming 应能解码")
    }
    let badNamingJSON = "[\(shelfEntryJSON(id: "badNaming", fileName: "badNaming.png"))]"
        .replacingOccurrences(of: "\"pointHeight\":12.0", with: "\"pointHeight\":12.0,\"naming\":\"broken\"")
    if let badNamingEntries = try? JSONDecoder().decode([ShelfEntry].self, from: Data(badNamingJSON.utf8)),
       let badNaming = badNamingEntries.first {
        tb.expectEqual(badNaming.namingContext, FileNameContext.empty, "naming 字段类型坏 → 回退 .empty")
    } else {
        tb.expect(false, "naming 字段类型坏不应连累整条解码")
    }

    // 全画布无标注无变换：源图引用成品，不重复写 source.png
    let pristineStore = ShelfStore(directory: root.appendingPathComponent("pristine", isDirectory: true))
    let pristineImg = shMakeImage(width: 30, height: 18, seed: 14)
    let pristineEntry = pristineStore.add(image: pristineImg, pointSize: CGSize(width: 30, height: 18),
                                          createdAt: t0, maxCount: 5)!
    let pristineDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 30, height: 18),
                                             selection: CGRect(x: 0, y: 0, width: 30, height: 18),
                                             annotations: [], transform: .identity)
    tb.expect(pristineStore.attachDocument(pristineDraft, sourceImageData: nil, to: pristineEntry.id),
              "干净全画布截图的文档挂载")
    tb.expect(!fm.fileExists(atPath: pristineStore.sourceImageURL(id: pristineEntry.id).path),
              "干净全画布不写独立源图")
    if let pDoc = pristineStore.document(for: pristineEntry) {
        tb.expectEqual(pDoc.sourceFileName, pristineEntry.fileName, "源图引用成品文件")
        tb.expect(pristineStore.sourceImage(for: pDoc) != nil, "按文档读回成品作为源图")
    } else {
        tb.expect(false, "干净全画布文档读回")
    }
    let nonPristine = CaptureDocumentDraft(canvasSize: CGSize(width: 30, height: 18),
                                           selection: CGRect(x: 1, y: 1, width: 20, height: 10),
                                           annotations: [], transform: .identity)
    let anotherEntry = pristineStore.add(image: shMakeImage(width: 30, height: 18, seed: 15),
                                         pointSize: CGSize(width: 30, height: 18), createdAt: t0, maxCount: 5)!
    tb.expect(!pristineStore.attachDocument(nonPristine, sourceImageData: nil, to: anotherEntry.id),
              "有裁剪的草稿不能引用成品当源图")
    tb.expect(!pristineStore.hasDocument(id: anotherEntry.id), "挂载失败 → 仍不可编辑")

    // 源图原指回成品的干净条目重编辑：先转存旧成品为 source.png 再覆盖成品
    let editedDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 30, height: 18),
                                           selection: CGRect(x: 0, y: 0, width: 30, height: 18),
                                           annotations: [rectAnnotation], transform: .identity)
    let editedEntry = pristineStore.updateDocument(editedDraft,
                                                   image: shMakeImage(width: 30, height: 18, seed: 16),
                                                   pointSize: CGSize(width: 30, height: 18),
                                                   for: pristineEntry.id)
    tb.expect(editedEntry != nil, "干净全画布条目更新成功")
    if let eDoc = editedEntry.flatMap({ pristineStore.document(for: $0) }) {
        tb.expectEqual(eDoc.sourceFileName,
                       pristineStore.sourceImageURL(id: pristineEntry.id).lastPathComponent,
                       "更新后源图转存为独立 source.png")
        tb.expect(pristineStore.sourceImage(for: eDoc) != nil
                    && pristineStore.hasDocument(id: pristineEntry.id),
                  "转存后源图可读")
    } else {
        tb.expect(false, "更新后读回转存文档")
    }

    tb.expectEqual(shelfStageLeftovers(in: docStore.directory).count, 0,
                   "updateDocument 成功后不留 .tshot-shelf-* 临时 / 备份文件")

    // 两阶段更新失败回滚：索引提交失败时成品 / 文档 / 索引全部恢复为更新前内容（源图转存也回滚）
    let rollbackDir = root.appendingPathComponent("rollback", isDirectory: true)
    let rollbackStore = ShelfStore(directory: rollbackDir)
    let rbImage = shMakeImage(width: 30, height: 18, seed: 90)
    let rbEntry = rollbackStore.add(image: rbImage, pointSize: CGSize(width: 30, height: 18),
                                    createdAt: t0, maxCount: 5)!
    let rbPristineDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 30, height: 18),
                                               selection: CGRect(x: 0, y: 0, width: 30, height: 18),
                                               annotations: [], transform: .identity)
    tb.expect(rollbackStore.attachDocument(rbPristineDraft, sourceImageData: nil, to: rbEntry.id),
              "回滚测试：挂载引用成品的文档")
    let rbFinalURL = rollbackDir.appendingPathComponent(rbEntry.fileName)
    let rbDocURL = rollbackStore.documentURL(id: rbEntry.id)
    let rbIndexURL = rollbackDir.appendingPathComponent("index.json")
    let rbFinalBefore = try? Data(contentsOf: rbFinalURL)
    let rbDocBefore = try? Data(contentsOf: rbDocURL)
    let rbIndexBefore = try? Data(contentsOf: rbIndexURL)
    let rbEditedDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 30, height: 18),
                                             selection: CGRect(x: 0, y: 0, width: 30, height: 18),
                                             annotations: [rectAnnotation], transform: .identity)
    let lockResult = rbIndexURL.path.withCString { chflags($0, UInt32(UF_IMMUTABLE)) }
    tb.expectEqual(lockResult, 0, "回滚测试：锁住 index.json 让索引提交失败")
    let rbUpdated = rollbackStore.updateDocument(rbEditedDraft,
                                                 image: shMakeImage(width: 30, height: 18, seed: 91),
                                                 pointSize: CGSize(width: 30, height: 18),
                                                 for: rbEntry.id)
    _ = rbIndexURL.path.withCString { chflags($0, 0) }
    tb.expect(rbUpdated == nil, "索引提交失败 → updateDocument 返回 nil")
    tb.expectEqual(try? Data(contentsOf: rbFinalURL), rbFinalBefore, "回滚后成品 PNG 与更新前逐字节一致")
    tb.expectEqual(try? Data(contentsOf: rbDocURL), rbDocBefore, "回滚后文档与更新前逐字节一致")
    tb.expectEqual(try? Data(contentsOf: rbIndexURL), rbIndexBefore, "回滚后索引与更新前逐字节一致")
    tb.expect(!fm.fileExists(atPath: rollbackStore.sourceImageURL(id: rbEntry.id).path),
              "回滚后不残留新转存的 source.png")
    tb.expectEqual(shelfStageLeftovers(in: rollbackDir).count, 0,
                   "回滚后不留 .tshot-shelf-* 临时 / 备份文件")

    // revision 上界：超大 revision 读入钳制后 updateDocument 不再 trap（+1 饱和）
    let revDir = root.appendingPathComponent("revmax", isDirectory: true)
    try? fm.createDirectory(at: revDir, withIntermediateDirectories: true)
    try? Data("[\(shelfEntryJSON(id: "rev-entry", fileName: "rev-entry.png", revision: Int.max))]".utf8)
        .write(to: revDir.appendingPathComponent("index.json"))
    try? ScreenshotOutput.pngData(shMakeImage(width: 20, height: 12, seed: 71))?
        .write(to: revDir.appendingPathComponent("rev-entry.png"))
    let revStore = ShelfStore(directory: revDir)
    let revLoaded = revStore.entries().first
    tb.expectEqual(revLoaded?.revision ?? -1, ShelfStore.maxRevision, "超大 revision 读入钳到 maxRevision")
    if let revLoaded {
        _ = revStore.attachDocument(draftA, sourceImageData: sourceData,
                                    sourcePixelSize: CGSize(width: 120, height: 70), to: revLoaded.id)
        let revUpdated = revStore.updateDocument(draftB,
                                                 image: shMakeImage(width: 20, height: 12, seed: 72),
                                                 pointSize: CGSize(width: 10, height: 6),
                                                 for: revLoaded.id)
        tb.expect(revUpdated != nil, "maxRevision 条目仍可正常更新（不溢出 trap）")
        tb.expectEqual(revUpdated?.revision ?? -1, ShelfStore.maxRevision, "更新后 revision 饱和在 maxRevision")
    } else {
        tb.expect(false, "应能读入超大 revision 条目")
    }

    // 删除 / 超上限淘汰：doc + source 一起清理
    docStore.remove(id: docEntry.id)
    tb.expect(!fm.fileExists(atPath: docStore.documentURL(id: docEntry.id).path), "删除条目同时删 doc.json")
    tb.expect(!fm.fileExists(atPath: docStore.sourceImageURL(id: docEntry.id).path), "删除条目同时删 source.png")
    pristineStore.remove(id: pristineEntry.id)
    tb.expect(!fm.fileExists(atPath: pristineStore.sourceImageURL(id: pristineEntry.id).path),
              "删除转存条目同时删源图")

    let capDoc = ShelfStore(directory: root.appendingPathComponent("capdoc", isDirectory: true))
    let oldEntry = capDoc.add(image: shMakeImage(width: 40, height: 24, seed: 20),
                              pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 1)!
    tb.expect(capDoc.attachDocument(draftA, sourceImageData: sourceData,
                                    sourcePixelSize: CGSize(width: 120, height: 70), to: oldEntry.id),
              "淘汰测试：挂文档")
    let newEntry = capDoc.add(image: shMakeImage(width: 40, height: 24, seed: 21),
                              pointSize: CGSize(width: 20, height: 12),
                              createdAt: t0.addingTimeInterval(1), maxCount: 1)!
    tb.expect(capDoc.entries().map(\.id) == [newEntry.id], "淘汰测试：只剩新条目")
    tb.expect(!fm.fileExists(atPath: capDoc.documentURL(id: oldEntry.id).path), "淘汰旧条目同时删 doc.json")
    tb.expect(!fm.fileExists(atPath: capDoc.sourceImageURL(id: oldEntry.id).path), "淘汰旧条目同时删 source.png")

    // 损坏文档 / 缺失源图 → hasDocument false（降级只读）
    let brokenEntry = docStore.add(image: shMakeImage(width: 20, height: 12, seed: 30),
                                   pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 5)!
    tb.expect(docStore.attachDocument(draftA, sourceImageData: sourceData,
                                      sourcePixelSize: CGSize(width: 120, height: 70), to: brokenEntry.id),
              "损坏测试：挂文档")
    try? Data("not json".utf8).write(to: docStore.documentURL(id: brokenEntry.id))
    if let refreshed = docStore.entries().first(where: { $0.id == brokenEntry.id }) {
        tb.expect(docStore.document(for: refreshed) == nil, "doc 损坏 → nil")
    }
    tb.expect(!docStore.hasDocument(id: brokenEntry.id), "doc 损坏 → 不可编辑")

    let noSrcEntry = docStore.add(image: shMakeImage(width: 20, height: 12, seed: 31),
                                  pointSize: CGSize(width: 20, height: 12), createdAt: t0, maxCount: 5)!
    _ = docStore.attachDocument(draftA, sourceImageData: sourceData,
                                sourcePixelSize: CGSize(width: 120, height: 70), to: noSrcEntry.id)
    try? fm.removeItem(at: docStore.sourceImageURL(id: noSrcEntry.id))
    tb.expect(!docStore.hasDocument(id: noSrcEntry.id), "缺源图 → 不可编辑")

    // 文档渲染器：选区裁切 / 点尺寸 / 整图变换输出尺寸 / 源图尺寸不符拒绝
    let renderSource = shMakeImage(width: 120, height: 70, seed: 40)
    let renderDoc = CaptureDocument(sourceFileName: "render.source.png",
                                    sourcePixelWidth: 120, sourcePixelHeight: 70,
                                    canvasSize: CGSize(width: 60, height: 35),
                                    selection: CGRect(x: 10, y: 5, width: 30, height: 20),
                                    annotations: [rectAnnotation],
                                    transform: .identity)
    if let plain = CaptureDocumentRenderer.render(document: renderDoc, source: renderSource,
                                                  selection: renderDoc.selection,
                                                  annotations: renderDoc.annotations,
                                                  transform: .identity) {
        tb.expectEqual(plain.image.width, 60, "文档渲染输出宽 60（30pt × 2x）")
        tb.expectEqual(plain.image.height, 40, "文档渲染输出高 40（20pt × 2x）")
        tb.expectEqual(plain.pointSize, CGSize(width: 30, height: 20), "文档渲染点尺寸 30×20")
    } else {
        tb.expect(false, "文档渲染基础用例失败")
    }
    let rotatedTransform = OutputTransform(quarterTurns: 1, flippedHorizontally: false)
    if let rotated = CaptureDocumentRenderer.render(document: renderDoc, source: renderSource,
                                                     selection: renderDoc.selection,
                                                     annotations: renderDoc.annotations,
                                                     transform: rotatedTransform) {
        tb.expectEqual(rotated.image.width, 40, "旋转 90° 输出宽 40")
        tb.expectEqual(rotated.image.height, 60, "旋转 90° 输出高 60")
        tb.expectEqual(rotated.pointSize, CGSize(width: 20, height: 30), "旋转 90° 点尺寸 20×30")
    } else {
        tb.expect(false, "文档渲染旋转变换失败")
    }
    tb.expect(CaptureDocumentRenderer.render(document: renderDoc, source: renderSource,
                                             selection: CGRect(x: -100, y: -100, width: 10, height: 10),
                                             annotations: [], transform: .identity) == nil,
              "选区完全在画布外 → 渲染 nil")
    let wrongSizeSource = shMakeImage(width: 60, height: 40, seed: 41)
    tb.expect(CaptureDocumentRenderer.render(document: renderDoc, source: wrongSizeSource,
                                             selection: renderDoc.selection,
                                             annotations: renderDoc.annotations,
                                             transform: .identity) == nil,
              "源图像素尺寸与文档不符 → 渲染 nil")

    // 旧索引没有 revision → 解码默认 1
    let legacyEntry = ShelfEntry(id: "legacy", fileName: "legacy.png", createdAt: t0,
                                 pixelWidth: 10, pixelHeight: 8, pointWidth: 5, pointHeight: 4, revision: 3)
    if let encoded = try? JSONEncoder().encode([legacyEntry]),
       var array = try? JSONSerialization.jsonObject(with: encoded) as? [[String: Any]],
       var first = array.first {
        first.removeValue(forKey: "revision")
        array[0] = first
        if let stripped = try? JSONSerialization.data(withJSONObject: array),
           let decoded = try? JSONDecoder().decode([ShelfEntry].self, from: stripped) {
            tb.expectEqual(decoded.first?.revision ?? -1, 1, "旧索引缺 revision → 默认 1")
        } else {
            tb.expect(false, "旧索引缺 revision 解码")
        }
    } else {
        tb.expect(false, "构造旧索引 JSON")
    }

    // ============================================================
    // MARK: - 源图容量预算 / 大图限制 / 编辑器可编辑判定
    // ============================================================

    // 编辑器大图阈值（纯函数）
    tb.expect(CaptureEditorPolicy.canEdit(width: 3840, height: 2160), "4K 截图可编辑")
    tb.expect(CaptureEditorPolicy.canEdit(width: 8000, height: 8000), "6400 万像素边界可编辑")
    tb.expect(!CaptureEditorPolicy.canEdit(width: 8001, height: 8000), "超过 6400 万像素 → 不可编辑")
    tb.expect(CaptureEditorPolicy.canEdit(width: 32768, height: 100), "单边 32768 像素边界可编辑")
    tb.expect(!CaptureEditorPolicy.canEdit(width: 32769, height: 100), "单边超过 32768 像素 → 不可编辑")
    tb.expect(!CaptureEditorPolicy.canEdit(width: 0, height: 100), "零宽 → 不可编辑")
    tb.expect(!CaptureEditorPolicy.canEdit(width: 100, height: -1), "负高 → 不可编辑")
    tb.expect(CaptureEditorPolicy.canEdit(pixelSize: CGSize(width: 1000, height: 1000)), "pixelSize 便捷入口")

    // 配置：源图容量上限（版本化快照，与最多保存张数互不覆盖；缺失 → 默认；越界夹取）
    let budgetSuite = "tShot.tests.shelfSourceBudget"
    let budgetDefaults = UserDefaults(suiteName: budgetSuite)!
    budgetDefaults.removePersistentDomain(forName: budgetSuite)
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults),
                   ShelfStore.defaultSourceBudgetBytes, "没配过预算 → 默认 512 MB")
    tb.expectEqual(ShelfStore.sourceBudgetLabel(256 * 1024 * 1024), "256 MB", "预算标签 256 MB")
    tb.expectEqual(ShelfStore.sourceBudgetLabel(512 * 1024 * 1024), "512 MB", "预算标签 512 MB")
    tb.expectEqual(ShelfStore.sourceBudgetLabel(1024 * 1024 * 1024), "1 GB", "预算标签 1 GB")
    tb.expectEqual(ShelfStore.sourceBudgetLabel(4096 * 1024 * 1024), "4 GB", "预算标签 4 GB")
    ShelfStore.saveSourceBudgetBytes(1024 * 1024 * 1024, defaults: budgetDefaults)
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults), 1024 * 1024 * 1024,
                   "存 1 GB → 读回 1 GB")
    tb.expectEqual(ShelfStore.loadMaxCount(defaults: budgetDefaults), ShelfStore.defaultMaxCount,
                   "存预算不影响最多张数（默认 10）")
    ShelfStore.saveMaxCount(25, defaults: budgetDefaults)
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults), 1024 * 1024 * 1024,
                   "存张数保留已配预算")
    ShelfStore.saveSourceBudgetBytes(1, defaults: budgetDefaults)
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults),
                   ShelfStore.minSourceBudgetBytes, "预算过小 → 夹到 256 MB")
    ShelfStore.saveSourceBudgetBytes(Int.max, defaults: budgetDefaults)
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults),
                   ShelfStore.maxSourceBudgetBytes, "预算过大 → 夹到 4 GB")
    ShelfStore.saveMaxCount(12, defaults: budgetDefaults)
    tb.expectEqual(ShelfStore.loadMaxCount(defaults: budgetDefaults), 12, "存张数读回 12")
    tb.expectEqual(ShelfStore.loadSourceBudgetBytes(defaults: budgetDefaults),
                   ShelfStore.maxSourceBudgetBytes, "存张数保留预算 4 GB")
    if let data = ShelfStore.snapshotData(maxCount: 18) {
        tb.expectEqual(ShelfStore.sourceBudget(fromSnapshot: data), ShelfStore.defaultSourceBudgetBytes,
                       "旧快照缺预算字段 → 默认 512 MB")
    } else {
        tb.expect(false, "snapshotData 应能编码")
    }
    tb.expect(ShelfStore.sourceBudget(fromSnapshot: Data("bad".utf8)) == nil, "损坏快照 → nil")
    budgetDefaults.removePersistentDomain(forName: budgetSuite)

    // 超预算清理：从最旧源图开始删（doc + source 一起删、成品保留 → 只读）；最新 / 受保护条目保留
    let budgetDir = root.appendingPathComponent("budget", isDirectory: true)
    let budgetStore = ShelfStore(directory: budgetDir)
    func addDocEntry(seed: Int, createdAt: Date) -> ShelfEntry {
        let entry = budgetStore.add(image: shMakeImage(width: 20, height: 12, seed: seed),
                                    pointSize: CGSize(width: 10, height: 6),
                                    createdAt: createdAt, maxCount: 10)!
        let source = shMakeImage(width: 60, height: 40, seed: seed + 100)
        let data = ScreenshotOutput.pngData(source)!
        _ = budgetStore.attachDocument(draftA, sourceImageData: data,
                                       sourcePixelSize: CGSize(width: 60, height: 40), to: entry.id)
        return entry
    }
    let budgetT = Date(timeIntervalSince1970: 1_700_200_000)
    let budgetOldEntry = addDocEntry(seed: 51, createdAt: budgetT)
    let budgetMiddleEntry = addDocEntry(seed: 52, createdAt: budgetT.addingTimeInterval(1))
    let budgetNewestEntry = addDocEntry(seed: 53, createdAt: budgetT.addingTimeInterval(2))
    func sourceFileSize(_ id: String) -> Int64 {
        let attrs = try? fm.attributesOfItem(atPath: budgetStore.sourceImageURL(id: id).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
    let sizeOld = sourceFileSize(budgetOldEntry.id)
    let sizeMid = sourceFileSize(budgetMiddleEntry.id)
    let sizeNew = sourceFileSize(budgetNewestEntry.id)
    let totalSize = sizeOld + sizeMid + sizeNew
    tb.expect(sizeOld > 0 && sizeMid > 0 && sizeNew > 0, "源图文件有实际大小")
    tb.expectEqual(budgetStore.sourceStorageBytes(), totalSize,
                   "源图占用 = 三张源图文件大小之和（不含成品 PNG）")
    let budgetOneOver = Int(totalSize - 1)
    let evictedProtected = budgetStore.pruneSourcesIfNeeded(protecting: budgetMiddleEntry.id,
                                                            maxBytes: budgetOneOver)
    tb.expectEqual(evictedProtected, 1, "超预算只清最旧一条（中间条目受保护）")
    tb.expect(!budgetStore.hasDocument(id: budgetOldEntry.id), "最旧源图被清理 → 不可编辑")
    tb.expect(!fm.fileExists(atPath: budgetStore.sourceImageURL(id: budgetOldEntry.id).path),
              "最旧 source.png 已删")
    tb.expect(!fm.fileExists(atPath: budgetStore.documentURL(id: budgetOldEntry.id).path),
              "最旧 doc.json 已删")
    tb.expect(fm.fileExists(atPath: budgetDir.appendingPathComponent(budgetOldEntry.fileName).path),
              "最旧条目的成品 PNG 保留")
    tb.expect(budgetStore.hasDocument(id: budgetMiddleEntry.id), "受保护的中间条目仍可编辑")
    tb.expect(budgetStore.hasDocument(id: budgetNewestEntry.id), "最新源图保留可编辑")
    let budgetRemaining = Int(sizeMid + sizeNew - 1)
    tb.expectEqual(budgetStore.pruneSourcesIfNeeded(maxBytes: budgetRemaining), 1,
                   "再次清理：仅剩最新源图（中间条目被清）")
    tb.expect(!budgetStore.hasDocument(id: budgetMiddleEntry.id), "中间条目降级只读")
    tb.expect(budgetStore.hasDocument(id: budgetNewestEntry.id), "最新条目仍可编辑")
    tb.expectEqual(budgetStore.sourceStorageBytes(), sizeNew, "清理后只剩最新源图占用")
    tb.expectEqual(budgetStore.pruneSourcesIfNeeded(maxBytes: budgetRemaining), 0,
                   "已在上限内 → 不清理")
    tb.expectEqual(budgetStore.pruneSourcesIfNeeded(maxBytes: 1), 0,
                   "最新源图即使单张超预算也保留")
    tb.expect(budgetStore.hasDocument(id: budgetNewestEntry.id), "最新条目未被清成只读")

    // 成品 PNG 字节预算：超预算从最旧条目淘汰（保留最新，连文档 / 源图一起删）；源图预算不动成品
    let finalBudgetDir = root.appendingPathComponent("finalbudget", isDirectory: true)
    let finalBudgetStore = ShelfStore(directory: finalBudgetDir)
    let fbT = Date(timeIntervalSince1970: 1_700_300_000)
    let fb1 = finalBudgetStore.add(image: shMakeImage(width: 30, height: 20, seed: 80),
                                   pointSize: CGSize(width: 15, height: 10), createdAt: fbT, maxCount: 10)!
    _ = finalBudgetStore.attachDocument(draftA, sourceImageData: sourceData,
                                        sourcePixelSize: CGSize(width: 120, height: 70), to: fb1.id)
    let fb2 = finalBudgetStore.add(image: shMakeImage(width: 30, height: 20, seed: 81),
                                   pointSize: CGSize(width: 15, height: 10),
                                   createdAt: fbT.addingTimeInterval(1), maxCount: 10)!
    let fb3 = finalBudgetStore.add(image: shMakeImage(width: 30, height: 20, seed: 82),
                                   pointSize: CGSize(width: 15, height: 10),
                                   createdAt: fbT.addingTimeInterval(2), maxCount: 10)!
    let fbTotal = finalBudgetStore.finalStorageBytes()
    let fbEach = finalBudgetStore.entries().reduce(Int64(0)) { sum, item in
        let attrs = try? fm.attributesOfItem(atPath: finalBudgetDir.appendingPathComponent(item.fileName).path)
        return sum + ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
    }
    tb.expect(fbTotal > 0, "成品占用 > 0")
    tb.expectEqual(fbTotal, fbEach, "finalStorageBytes = 各成品 PNG 文件大小之和")
    tb.expectEqual(finalBudgetStore.pruneFinalsIfNeeded(maxBytes: 1), 2,
                   "成品预算极小时从最旧开始淘汰到只剩最新一条")
    tb.expectEqual(finalBudgetStore.entries().map(\.id), [fb3.id], "最新条目保留，不删最新")
    tb.expect(fm.fileExists(atPath: finalBudgetDir.appendingPathComponent(fb3.fileName).path),
              "最新成品 PNG 仍在")
    tb.expect(!fm.fileExists(atPath: finalBudgetDir.appendingPathComponent(fb1.fileName).path),
              "最旧成品 PNG 被淘汰")
    tb.expect(!fm.fileExists(atPath: finalBudgetStore.documentURL(id: fb1.id).path),
              "被淘汰条目的 doc.json 一并删除")
    tb.expect(!fm.fileExists(atPath: finalBudgetStore.sourceImageURL(id: fb1.id).path),
              "被淘汰条目的 source.png 一并删除")
    _ = fb2

    // add 时自动执行成品预算：新条目保留，旧条目按预算淘汰
    let autoBudgetDir = root.appendingPathComponent("autobudget", isDirectory: true)
    let autoBudgetStore = ShelfStore(directory: autoBudgetDir)
    let ab1 = autoBudgetStore.add(image: shMakeImage(width: 30, height: 20, seed: 83),
                                  pointSize: CGSize(width: 15, height: 10), createdAt: fbT, maxCount: 10)!
    _ = autoBudgetStore.attachDocument(draftA, sourceImageData: sourceData,
                                       sourcePixelSize: CGSize(width: 120, height: 70), to: ab1.id)
    let ab1Bytes = autoBudgetStore.finalStorageBytes()
    let ab2 = autoBudgetStore.add(image: shMakeImage(width: 30, height: 20, seed: 84),
                                  pointSize: CGSize(width: 15, height: 10),
                                  createdAt: fbT.addingTimeInterval(1), maxCount: 10,
                                  finalBudgetBytes: ab1Bytes)!
    tb.expectEqual(autoBudgetStore.entries().map(\.id), [ab2.id],
                   "add 超成品预算自动淘汰旧条目，保留最新")
    tb.expect(!fm.fileExists(atPath: autoBudgetDir.appendingPathComponent(ab1.fileName).path),
              "自动淘汰删除旧成品文件")
    tb.expect(!fm.fileExists(atPath: autoBudgetStore.documentURL(id: ab1.id).path),
              "自动淘汰同步删除旧文档")
    tb.expect(!fm.fileExists(atPath: autoBudgetStore.sourceImageURL(id: ab1.id).path),
              "自动淘汰同步删除旧源图")
    tb.expect(autoBudgetStore.finalStorageBytes() > 0, "自动淘汰后最新成品仍在")

    // pruneFinals 保护指定条目 / 最新条目：预算再小也不删保护项
    let protectBudgetDir = root.appendingPathComponent("protectbudget", isDirectory: true)
    let protectBudgetStore = ShelfStore(directory: protectBudgetDir)
    let pb1 = protectBudgetStore.add(image: shMakeImage(width: 20, height: 12, seed: 85),
                                     pointSize: CGSize(width: 10, height: 6), createdAt: fbT, maxCount: 10)!
    let pb2 = protectBudgetStore.add(image: shMakeImage(width: 20, height: 12, seed: 86),
                                     pointSize: CGSize(width: 10, height: 6),
                                     createdAt: fbT.addingTimeInterval(1), maxCount: 10)!
    let protectedEvicted = protectBudgetStore.pruneFinalsIfNeeded(protecting: pb1.id, maxBytes: 0)
    tb.expectEqual(protectedEvicted, 0, "预算 0 时受保护的最旧条目与最新条目都保留")
    tb.expectEqual(protectBudgetStore.entries().map(\.id), [pb2.id, pb1.id],
                   "保护项不因成品预算被删")

    // 大图条目：hasDocument 仍真，但 canEditDocument 为假（历史窗口编辑置灰；编辑器入口另外弹提示）
    let hugeEntry = ShelfStore(directory: root.appendingPathComponent("huge", isDirectory: true))
        .add(image: shMakeImage(width: 20, height: 12, seed: 60), pointSize: CGSize(width: 10, height: 6),
             createdAt: t0, maxCount: 5)!
    let hugeStore = ShelfStore(directory: root.appendingPathComponent("huge", isDirectory: true))
    _ = hugeStore.attachDocument(pristineDraft, sourceImageData: nil, to: hugeEntry.id)
    tb.expect(hugeStore.canEditDocument(id: hugeEntry.id), "普通尺寸条目 canEditDocument = true")
    tb.expect(!hugeStore.canEditDocument(id: "not-exists"), "不存在条目 canEditDocument = false")
    // 手动写一份超大 sourcePixel 尺寸的文档（源图文件仍存在）
    let hugeDoc = CaptureDocument(sourceFileName: hugeEntry.fileName,
                                  sourcePixelWidth: 100_000, sourcePixelHeight: 1000,
                                  canvasSize: CGSize(width: 10, height: 6),
                                  selection: CGRect(x: 0, y: 0, width: 10, height: 6),
                                  annotations: [], transform: .identity)
    if let hugeData = CaptureDocument.encode(hugeDoc) {
        try? hugeData.write(to: hugeStore.documentURL(id: hugeEntry.id), options: .atomic)
    }
    tb.expect(hugeStore.hasDocument(id: hugeEntry.id), "超大文档仍存在（hasDocument 只看文档与源图）")
    tb.expect(!hugeStore.canEditDocument(id: hugeEntry.id), "超大文档 canEditDocument = false（只读）")

    // clear() 前坏索引也要先备份，并清掉残留的安全暂存文件
    let clearDir = root.appendingPathComponent("clear-cleanup", isDirectory: true)
    try? fm.createDirectory(at: clearDir, withIntermediateDirectories: true)
    let clearGarbage = Data("broken-index".utf8)
    try? clearGarbage.write(to: clearDir.appendingPathComponent("index.json"))
    try? Data([1, 2, 3]).write(to: clearDir.appendingPathComponent("orphan.png"))
    let clearStore = ShelfStore(directory: clearDir)
    clearStore.clear()
    tb.expectEqual(shelfCorruptBackups(in: clearDir).count, 1, "clear 前坏索引被备份")
    let clearBackup = shelfCorruptBackups(in: clearDir).first
        .flatMap { try? Data(contentsOf: clearDir.appendingPathComponent($0)) }
    tb.expect(clearBackup == clearGarbage, "clear 备份内容与坏索引一致")
    tb.expect(!fm.fileExists(atPath: clearDir.appendingPathComponent("index.json").path),
              "clear 后索引已删")
    tb.expect(!fm.fileExists(atPath: clearDir.appendingPathComponent("orphan.png").path),
              "clear 同时清掉暂存目录里残留的安全 PNG")

    // 孤儿文件回收：索引干净时把无引用的旧 PNG / doc / source 移到 orphans/，最近 / 隐藏 / 有引用的不动
    let orphanDirRoot = root.appendingPathComponent("orphans", isDirectory: true)
    let orphanStore = ShelfStore(directory: orphanDirRoot)
    let orphanEntry = orphanStore.add(image: shMakeImage(width: 20, height: 12, seed: 60),
                                      pointSize: CGSize(width: 10, height: 6),
                                      createdAt: t0, maxCount: 5)!
    _ = orphanStore.attachDocument(draftA, sourceImageData: sourceData,
                                   sourcePixelSize: CGSize(width: 120, height: 70), to: orphanEntry.id)
    let orphanT = Date(timeIntervalSince1970: 1_700_400_000)
    let oldDate = orphanT.addingTimeInterval(-7200)
    let recentDate = orphanT.addingTimeInterval(-60)
    for name in ["orphan.png", "orphan.doc.json", "orphan.source.png"] {
        let url = orphanDirRoot.appendingPathComponent(name)
        try? Data([9, 8, 7]).write(to: url)
        try? fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
    }
    let hiddenOrphan = orphanDirRoot.appendingPathComponent(".tshot-shelf-hidden.png")
    try? Data([1]).write(to: hiddenOrphan)
    try? fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: hiddenOrphan.path)
    let recentOrphan = orphanDirRoot.appendingPathComponent("recent.png")
    try? Data([2]).write(to: recentOrphan)
    try? fm.setAttributes([.modificationDate: recentDate], ofItemAtPath: recentOrphan.path)
    tb.expectEqual(orphanStore.reclaimOrphans(olderThan: 3600, now: orphanT), 3,
                   "孤儿回收移走 3 个旧孤儿文件")
    let movedOrphanNames = ((try? fm.contentsOfDirectory(
        atPath: orphanDirRoot.appendingPathComponent("orphans").path)) ?? []).sorted()
    tb.expectEqual(movedOrphanNames, ["orphan.doc.json", "orphan.png", "orphan.source.png"],
                   "孤儿文件移入 orphans/ 子目录保留")
    tb.expect(fm.fileExists(atPath: hiddenOrphan.path), "隐藏临时文件不被当孤儿移走")
    tb.expect(fm.fileExists(atPath: recentOrphan.path), "最近写入的文件未被移走")
    tb.expect(fm.fileExists(atPath: orphanDirRoot.appendingPathComponent(orphanEntry.fileName).path),
              "有索引引用的成品保留")
    tb.expect(fm.fileExists(atPath: orphanStore.documentURL(id: orphanEntry.id).path),
              "有索引引用的文档保留")
    tb.expect(fm.fileExists(atPath: orphanStore.sourceImageURL(id: orphanEntry.id).path),
              "有索引引用的源图保留")
    // 索引损坏时跳过回收（不能把暂时读不到引用的旧图全搬走）
    let corruptOrphanDir = root.appendingPathComponent("orphans-corrupt", isDirectory: true)
    try? fm.createDirectory(at: corruptOrphanDir, withIntermediateDirectories: true)
    try? Data("not json".utf8).write(to: corruptOrphanDir.appendingPathComponent("index.json"))
    let corruptOrphanFile = corruptOrphanDir.appendingPathComponent("old.png")
    try? Data([1]).write(to: corruptOrphanFile)
    try? fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: corruptOrphanFile.path)
    let corruptOrphanStore = ShelfStore(directory: corruptOrphanDir)
    tb.expectEqual(corruptOrphanStore.reclaimOrphans(olderThan: 0, now: orphanT), 0,
                   "索引损坏时跳过孤儿回收")
    tb.expect(fm.fileExists(atPath: corruptOrphanFile.path), "坏索引时旧文件原地保留")

    // ============================================================
    // MARK: - 静默失败不再吞：回滚失败保留备份 / 删不掉文件返回 false
    // ============================================================

    // 1) rollbackReplacedFiles 成功：删新文件、把备份搬回原位、不报未还原路径
    let rbOkDir = root.appendingPathComponent("rollback-helper-ok", isDirectory: true)
    try? fm.createDirectory(at: rbOkDir, withIntermediateDirectories: true)
    let okTarget = rbOkDir.appendingPathComponent("target.png")
    let okBackup = rbOkDir.appendingPathComponent(".tshot-shelf-bak-x.tmp")
    try? Data("old".utf8).write(to: okBackup)
    try? Data("new".utf8).write(to: okTarget)
    var okLogs: [String] = []
    let okUnresolved = ShelfStore.rollbackReplacedFiles(
        [ShelfStore.ReplacedFile(target: okTarget, backup: okBackup, hadOriginal: true)],
        log: { okLogs.append($0) })
    let okTargetData: Data? = try? Data(contentsOf: okTarget)
    tb.expect(okUnresolved.isEmpty, "回滚成功：没有未还原路径")
    tb.expect(okLogs.isEmpty, "回滚成功：不写失败日志")
    tb.expectEqual(okTargetData, Data("old".utf8) as Data?, "回滚成功：目标恢复为旧文件内容")
    tb.expect(!fm.fileExists(atPath: okBackup.path), "回滚成功：备份搬回后不留 `.tshot-shelf-bak-*`")

    // 2) 回滚失败（新文件删不掉）：记录错误、返回保留的备份路径，且备份原样留盘（不再 try? 吞掉）
    let rbFailTarget = rbOkDir.appendingPathComponent("locked-target.png")
    let rbFailBackup = rbOkDir.appendingPathComponent(".tshot-shelf-bak-locked.tmp")
    try? Data("new-locked".utf8).write(to: rbFailTarget)
    try? Data("old-locked".utf8).write(to: rbFailBackup)
    let lockTargetOK = rbFailTarget.path.withCString { chflags($0, UInt32(UF_IMMUTABLE)) } == 0
    tb.expect(lockTargetOK, "回滚失败测试：锁住新文件")
    var failLogs: [String] = []
    let failUnresolved = ShelfStore.rollbackReplacedFiles(
        [ShelfStore.ReplacedFile(target: rbFailTarget, backup: rbFailBackup, hadOriginal: true)],
        log: { failLogs.append($0) })
    _ = rbFailTarget.path.withCString { chflags($0, 0) }
    let failBackupData: Data? = try? Data(contentsOf: rbFailBackup)
    let failTargetData: Data? = try? Data(contentsOf: rbFailTarget)
    tb.expectEqual(failUnresolved, [rbFailBackup.path], "回滚失败：返回保留的备份路径 `.tshot-shelf-bak-*`")
    tb.expectEqual(failLogs.count, 1, "回滚失败：记录 1 条错误日志")
    tb.expect(failLogs.first?.contains(rbFailBackup.path) == true, "回滚失败：日志带保留的备份路径")
    tb.expectEqual(failBackupData, Data("old-locked".utf8) as Data?, "回滚失败：备份原样保留在盘上")
    tb.expectEqual(failTargetData, Data("new-locked".utf8) as Data?, "回滚失败：删不掉的新文件未被误删")
    try? fm.removeItem(at: rbFailTarget)
    try? fm.removeItem(at: rbFailBackup)

    // 3) 无旧文件时回滚：只需删掉新文件
    let rbNewOnly = rbOkDir.appendingPathComponent("new-only.png")
    try? Data("new".utf8).write(to: rbNewOnly)
    let newOnlyUnresolved = ShelfStore.rollbackReplacedFiles(
        [ShelfStore.ReplacedFile(target: rbNewOnly,
                                 backup: rbOkDir.appendingPathComponent(".tshot-shelf-bak-none.tmp"),
                                 hadOriginal: false)],
        log: { _ in })
    tb.expect(newOnlyUnresolved.isEmpty, "回滚（无旧文件）：删新文件成功")
    tb.expect(!fm.fileExists(atPath: rbNewOnly.path), "回滚（无旧文件）：新文件已删除")

    // 4) remove 删不掉成品文件 → 返回 false（不再丢弃失败）；索引条目照常移除
    let stuckDir = root.appendingPathComponent("remove-stuck", isDirectory: true)
    let stuckStore = ShelfStore(directory: stuckDir)
    let stuckEntry = stuckStore.add(image: shMakeImage(width: 20, height: 12, seed: 55),
                                    pointSize: CGSize(width: 10, height: 6), createdAt: t0, maxCount: 5)!
    let stuckFile = stuckDir.appendingPathComponent(stuckEntry.fileName)
    let lockStuck = stuckFile.path.withCString { chflags($0, UInt32(UF_IMMUTABLE)) } == 0
    tb.expect(lockStuck, "remove 失败测试：锁住成品 PNG")
    let stuckRemoved = stuckStore.remove(id: stuckEntry.id)
    _ = stuckFile.path.withCString { chflags($0, 0) }
    tb.expectEqual(stuckRemoved, false, "成品文件删不掉 → remove 返回 false")
    tb.expectEqual(stuckStore.entries().count, 0, "remove 失败时索引条目照样移除（不留幽灵条目）")
    try? fm.removeItem(at: stuckFile)

    // 5) clear 删不掉文件 → 返回 false；正常清空 → true
    let clearStuckDir = root.appendingPathComponent("clear-stuck", isDirectory: true)
    let clearStuckStore = ShelfStore(directory: clearStuckDir)
    let clearStuckEntry = clearStuckStore.add(image: shMakeImage(width: 20, height: 12, seed: 56),
                                              pointSize: CGSize(width: 10, height: 6), createdAt: t0, maxCount: 5)!
    let clearStuckFile = clearStuckDir.appendingPathComponent(clearStuckEntry.fileName)
    let lockClearStuck = clearStuckFile.path.withCString { chflags($0, UInt32(UF_IMMUTABLE)) } == 0
    tb.expect(lockClearStuck, "clear 失败测试：锁住成品 PNG")
    let clearStuckResult = clearStuckStore.clear()
    _ = clearStuckFile.path.withCString { chflags($0, 0) }
    tb.expectEqual(clearStuckResult, false, "暂存文件删不掉 → clear 返回 false")
    try? fm.removeItem(at: clearStuckFile)

    let clearOkDir = root.appendingPathComponent("clear-ok", isDirectory: true)
    let clearOkStore = ShelfStore(directory: clearOkDir)
    _ = clearOkStore.add(image: shMakeImage(width: 20, height: 12, seed: 57),
                         pointSize: CGSize(width: 10, height: 6), createdAt: t0, maxCount: 5)
    tb.expectEqual(clearOkStore.clear(), true, "正常清空 → clear 返回 true")

    // ============================================================
    // MARK: - 并发互斥（后台截图队列 vs 主线程直调：索引不能被旧列表覆盖）
    // ============================================================

    // 1) 多线程同时 add：一条都不能丢。
    // 以前「整份读索引 → 改 → 整份写回」没有互斥，后写的会用自己读到的旧列表覆盖掉别人刚写的条目。
    let concAddDir = root.appendingPathComponent("concurrent-add", isDirectory: true)
    let concAddStore = ShelfStore(directory: concAddDir)
    let concAddImage = shMakeImage(width: 16, height: 12, seed: 101)
    let concAddLock = NSLock()
    var concAddIDs: [String] = []
    let concAddWorkers = 6
    DispatchQueue.concurrentPerform(iterations: concAddWorkers) { worker in
        for index in 0..<3 {
            if let entry = concAddStore.add(image: concAddImage,
                                            pointSize: CGSize(width: 8, height: 6),
                                            createdAt: t0.addingTimeInterval(Double(worker * 3 + index)),
                                            maxCount: 30) {
                concAddLock.lock()
                concAddIDs.append(entry.id)
                concAddLock.unlock()
            }
        }
    }
    let concAddEntries = concAddStore.entries()
    tb.expectEqual(concAddIDs.count, concAddWorkers * 3, "并发 add：每个 add 都返回条目")
    tb.expectEqual(concAddEntries.count, concAddWorkers * 3, "并发 add：索引里一条不丢")
    tb.expectEqual(Set(concAddEntries.map(\.id)), Set(concAddIDs), "并发 add：索引条目与返回的 id 完全一致")
    tb.expect(concAddEntries.allSatisfy {
                  fm.fileExists(atPath: concAddDir.appendingPathComponent($0.fileName).path)
              }, "并发 add：索引里每条条目的 PNG 都在盘上")

    // 2) add / remove / updateDocument 混跑：新条目不掉、revision 一次不多一次不少。
    // 每个线程：add 两条（保留一条、删掉一条）→ 对同一条主条目做一次历史更新。
    // 串行正确的话最终必然 = 主条目（revision 1 + 线程数）+ 每个线程保留的那一条。
    let concMixDir = root.appendingPathComponent("concurrent-mix", isDirectory: true)
    let concMixStore = ShelfStore(directory: concMixDir)
    let mixImage = shMakeImage(width: 24, height: 16, seed: 102)
    let mixBase = concMixStore.add(image: mixImage, pointSize: CGSize(width: 12, height: 8),
                                   createdAt: t0, maxCount: 30)!
    let mixDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 24, height: 16),
                                        selection: CGRect(x: 0, y: 0, width: 24, height: 16),
                                        annotations: [], transform: .identity)
    tb.expect(concMixStore.attachDocument(mixDraft, sourceImageData: nil, to: mixBase.id),
              "并发混跑：主条目挂上可编辑文档")
    let mixImages = (0..<concAddWorkers).map { shMakeImage(width: 24, height: 16, seed: 200 + $0) }
    let mixLock = NSLock()
    var mixKeptIDs: [String] = []
    var mixUpdatedCount = 0
    DispatchQueue.concurrentPerform(iterations: concAddWorkers) { worker in
        let kept = concMixStore.add(image: mixImage, pointSize: CGSize(width: 12, height: 8),
                                    createdAt: t0.addingTimeInterval(Double(100 + worker)), maxCount: 30)
        let dropped = concMixStore.add(image: mixImage, pointSize: CGSize(width: 12, height: 8),
                                       createdAt: t0.addingTimeInterval(Double(200 + worker)), maxCount: 30)
        if let dropped { _ = concMixStore.remove(id: dropped.id) }
        let updated = concMixStore.updateDocument(mixDraft, image: mixImages[worker],
                                                  pointSize: CGSize(width: 12, height: 8),
                                                  for: mixBase.id)
        mixLock.lock()
        if let kept { mixKeptIDs.append(kept.id) }
        if updated != nil { mixUpdatedCount += 1 }
        mixLock.unlock()
    }
    let mixEntries = concMixStore.entries()
    tb.expectEqual(mixUpdatedCount, concAddWorkers, "并发混跑：每次 updateDocument 都成功")
    tb.expectEqual(mixEntries.first(where: { $0.id == mixBase.id })?.revision ?? -1, 1 + concAddWorkers,
                   "并发混跑：revision 恰好 = 1 + 线程数（不丢 +1 也不重复加）")
    tb.expectEqual(mixEntries.count, 1 + mixKeptIDs.count,
                   "并发混跑：最终索引 = 主条目 + 每个线程保留的那条")
    tb.expect(Set(mixEntries.map(\.id)) == Set(mixKeptIDs + [mixBase.id]),
              "并发混跑：最终索引的 id 集合正确（被删的没回来、保留的没丢）")
    tb.expect(mixEntries.allSatisfy {
                  fm.fileExists(atPath: concMixDir.appendingPathComponent($0.fileName).path)
              }, "并发混跑：最终索引里每条条目的 PNG 都在盘上")
    tb.expect(!fm.fileExists(atPath: concMixDir.appendingPathComponent("\(mixBase.id).doc.json").path)
              || concMixStore.hasDocument(id: mixBase.id),
              "并发混跑：主条目的文档与源图配套（没有半截更新）")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ 截图暂存 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 截图暂存 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
