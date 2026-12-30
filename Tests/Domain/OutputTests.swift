import Cocoa
import Darwin

private let tb = TestBed("OutputTests.swift")

// 三期：ScreenshotOutput（PNG 编码 / 默认文件名 / 写文件 / 剪贴板）单测

/// 异步断言结果盒（跨线程读写加锁）
private final class OutputAsyncBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

/// 在同步测试里跑 async 操作：泵主 RunLoop（让 MainActor 上的剪贴板写入能执行），超时返回 nil
private func outputRunAsync<T>(timeout: TimeInterval = 5,
                               _ operation: @escaping () async throws -> T) -> Result<T, Error>? {
    let box = OutputAsyncBox<T>()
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

/// 注入给 `ScreenshotOutput.installDirect` 的 FileManager 桩：
/// 让「还原时把容器备份搬回目标」的 `moveItem` 失败，并记录 `removeItem` 调用
private final class OutputFailingFileManager: FileManager {
    var failRestoreMove = false
    var removes: [URL] = []

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if failRestoreMove && srcURL.lastPathComponent.hasPrefix("tshot-backup-") {
            throw NSError(domain: "tShotTest", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "injected restore move failure"])
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }

    override func removeItem(at URL: URL) throws {
        removes.append(URL)
        try super.removeItem(at: URL)
    }
}

private func makeTestImage() -> CGImage {
    let ctx = CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    return ctx.makeImage()!
}

func runScreenshotOutputTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let image = makeTestImage()

    // MARK: 1) 默认文件名：tShot yyyy-MM-dd HH.mm.ss.png（POSIX 区域，固定时区可测）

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
    tb.expectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc),
                 "tShot 2026-12-21 09.58.24.png", "默认文件名格式")

    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    tb.expectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: shanghai),
                 "tShot 2026-12-21 17.58.24.png", "按传入时区生成（UTC 9:58 → 上海 17:58）")

    // MARK: 2) PNG 编码

    guard let png = ScreenshotOutput.pngData(image) else {
        tb.expect(false, "pngData 应该能编码出数据")
        return tb.failures
    }
    tb.expect(png.count > 8, "PNG 数据非空")
    tb.expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "PNG 魔数正确（89 50 4E 47）")

    // MARK: 3) 写文件（原子写入）

    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-output-test-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        try ScreenshotOutput.writePNG(image, to: url)
        let written = try Data(contentsOf: url)
        tb.expectEqual(written, png, "写出的文件内容 = pngData")
    } catch {
        tb.expect(false, "writePNG 不应抛错：\(error)")
    }

    // 写到不存在的目录 → 抛 OutputError.writeFailed
    let badURL = URL(fileURLWithPath: "/nonexistent-dir-\(UUID().uuidString)/x.png")
    do {
        try ScreenshotOutput.writePNG(image, to: badURL)
        tb.expect(false, "写入不存在目录应抛错")
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error {
            tb.expect(true, "写入失败抛 OutputError.writeFailed")
        } else {
            tb.expect(false, "应抛 writeFailed，实际 \(error)")
        }
    } catch {
        tb.expect(false, "应抛 OutputError，实际 \(type(of: error))")
    }

    // 写入：不在目标同目录建兄弟临时文件（沙盒 user-selected 单文件授权只允许写目标文件本身）
    //      新建 0600 / 覆盖旧文件 / 失败回滚 / 容器临时目录不留暂存文件
    let tmpDirPath = FileManager.default.temporaryDirectory.path
    func stagingLeftovers() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: tmpDirPath)) ?? [])
            .filter { $0.hasPrefix("tshot-write-") || $0.hasPrefix("tshot-backup-") })
    }
    let stagingBefore = stagingLeftovers()

    let outRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-out-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outRoot) }
    let isolatedOut = outRoot.appendingPathComponent("fresh.png")
    do {
        try ScreenshotOutput.writePNG(image, to: isolatedOut)
        let attrs = try FileManager.default.attributesOfItem(atPath: isolatedOut.path)
        tb.expectEqual((attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1, 0o600,
                       "新建目标成品权限 0600（与旧实现 0600 临时文件成品一致）")
        tb.expectEqual(try Data(contentsOf: isolatedOut), png, "新建目标内容 = pngData")
        let siblings = ((try? FileManager.default.contentsOfDirectory(atPath: outRoot.path)) ?? [])
            .sorted().joined(separator: ",")
        tb.expectEqual(siblings, "fresh.png", "写入成功后目标目录只有成品本身，无兄弟临时文件")
    } catch {
        tb.expect(false, "隔离目录写 PNG 不应抛错：\(error)")
    }

    // 覆盖已存在的目标：内容替换成新的 pngData，目标目录仍只有成品一个文件
    let overwriteTarget = outRoot.appendingPathComponent("overwrite.png")
    try? Data([0x01, 0x02, 0x03]).write(to: overwriteTarget)
    do {
        try ScreenshotOutput.writePNG(image, to: overwriteTarget)
        tb.expectEqual(try Data(contentsOf: overwriteTarget), png, "覆盖写入后内容 = pngData")
        let siblings = ((try? FileManager.default.contentsOfDirectory(atPath: outRoot.path)) ?? [])
            .sorted().joined(separator: ",")
        tb.expectEqual(siblings, "fresh.png,overwrite.png", "覆盖写入后目标目录无兄弟临时文件")
    } catch {
        tb.expect(false, "覆盖写入不应抛错：\(error)")
    }

    // 模拟 App Sandbox 单文件授权：目标目录不允许新建任何文件（0555），只允许改已存在的目标文件本身
    let sandboxRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-sandbox-dir-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
    defer {
        _ = sandboxRoot.path.withCString { chmod($0, 0o755) }
        try? FileManager.default.removeItem(at: sandboxRoot)
    }
    let sandboxTarget = sandboxRoot.appendingPathComponent("authorized.png")
    try? Data([0x01]).write(to: sandboxTarget)
    _ = sandboxRoot.path.withCString { chmod($0, 0o555) }
    let deniedProbe = sandboxRoot.appendingPathComponent(".tshot-write-probe.tmp")
    tb.expect((try? Data([0x00]).write(to: deniedProbe)) == nil,
              "对照：目标目录不可新建文件时写兄弟临时文件被拒（复现沙盒单文件授权限制）")
    do {
        try ScreenshotOutput.writePNG(image, to: sandboxTarget)
        tb.expectEqual(try Data(contentsOf: sandboxTarget), png,
                       "只允许写目标文件本身（同目录禁建文件）时另存成功")
        let siblings = ((try? FileManager.default.contentsOfDirectory(atPath: sandboxRoot.path)) ?? [])
            .sorted().joined(separator: ",")
        tb.expectEqual(siblings, "authorized.png", "单文件授权场景目标目录无新增文件")
        // 同目录无法建文件 → 只能直接写目标；旧的「同目录 .tshot-write-*.tmp」写法在这会必失败
    } catch {
        tb.expect(false, "单文件授权场景写 PNG 不应抛错：\(error)")
    }

    // 失败：已存在目标不可写（0444）→ 抛 writeFailed，旧文件原样保留（不被截断/删除）
    let readOnlyTarget = outRoot.appendingPathComponent("readonly.png")
    try? Data([0x01]).write(to: readOnlyTarget)
    _ = readOnlyTarget.path.withCString { chmod($0, 0o444) }
    var readOnlyError: ScreenshotOutput.OutputError?
    do {
        try ScreenshotOutput.writePNG(image, to: readOnlyTarget)
    } catch let error as ScreenshotOutput.OutputError {
        readOnlyError = error
    } catch {
        readOnlyError = nil
    }
    if case .writeFailed? = readOnlyError {
        tb.expect(true, "目标不可写抛 OutputError.writeFailed")
    } else {
        tb.expect(false, "目标不可写应抛 OutputError.writeFailed，实际 \(String(describing: readOnlyError))")
    }
    _ = readOnlyTarget.path.withCString { chmod($0, 0o644) }
    tb.expectEqual(try? Data(contentsOf: readOnlyTarget), Optional(Data([0x01])),
                   "写入失败后旧目标原样保留（未被截断成半成品）")

    // 失败：目标是已存在的目录 → 抛错且不能把目录当半成品删掉
    let dirTarget = outRoot.appendingPathComponent("folder.png", isDirectory: true)
    try? FileManager.default.createDirectory(at: dirTarget, withIntermediateDirectories: true)
    var dirTargetThrew = false
    do {
        try ScreenshotOutput.writePNG(image, to: dirTarget)
    } catch {
        dirTargetThrew = true
    }
    var dirFlag: ObjCBool = false
    tb.expect(dirTargetThrew, "目标是目录时写入失败抛错")
    tb.expect(FileManager.default.fileExists(atPath: dirTarget.path, isDirectory: &dirFlag) && dirFlag.boolValue,
              "失败清理不会误删已存在的目录")

    // 容器临时目录不留暂存 / 备份文件（成功、覆盖、失败路径都要清干净）
    tb.expectEqual(stagingLeftovers().subtracting(stagingBefore).count, 0,
                   "不残留 tshot-write-* / tshot-backup-* 暂存文件")

    // B1：覆盖保存写失败 + 还原也失败 → 原文件备份必须保留（旧实现 defer 无条件删除 → 原文件永久丢失）
    let restoreRoot = outRoot.appendingPathComponent("restore", isDirectory: true)
    try? FileManager.default.createDirectory(at: restoreRoot, withIntermediateDirectories: true)
    let restoreStaging = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-output-staging-\(UUID().uuidString).tmp")
    try? Data([0x11, 0x22, 0x33, 0x44, 0x55]).write(to: restoreStaging)
    defer { try? FileManager.default.removeItem(at: restoreStaging) }
    func backupLeftovers() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: tmpDirPath)) ?? [])
            .filter { $0.hasPrefix("tshot-backup-") })
    }
    let injectedChunkWrite: (Data, Int32) throws -> Void = { data, fd in
        _ = data.prefix(2).withUnsafeBytes { Darwin.write(fd, $0.baseAddress, 2) }
        throw NSError(domain: "tShotTest", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "injected write failure"])
    }
    let oldBytes = Data([0xAA, 0xBB, 0xCC, 0xDD])
    let restoreFailTarget = restoreRoot.appendingPathComponent("restore-fail.png")
    try? oldBytes.write(to: restoreFailTarget)
    let backupsBeforeRestoreFail = backupLeftovers()
    let restoreStub = OutputFailingFileManager()
    restoreStub.failRestoreMove = true
    var restoreFailureMessage = ""
    do {
        try ScreenshotOutput.installDirect(stagingURL: restoreStaging, to: restoreFailTarget,
                                           fileManager: restoreStub, chunkWriter: injectedChunkWrite)
        tb.expect(false, "写失败 + 还原也失败时应抛错")
    } catch {
        restoreFailureMessage = error.localizedDescription
    }
    let keptBackups = backupLeftovers().subtracting(backupsBeforeRestoreFail)
    tb.expectEqual(keptBackups.count, 1, "还原失败时原文件备份保留在容器临时目录（实际 \(keptBackups.count) 个）")
    if let keptName = keptBackups.first {
        tb.expect(restoreFailureMessage.contains(keptName), "还原失败时错误文案给出备份真实路径")
        tb.expectEqual(try? Data(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent(keptName)),
                       Optional(oldBytes), "保留的备份里是用户旧文件内容")
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(keptName))
    }
    tb.expect(!FileManager.default.fileExists(atPath: restoreFailTarget.path),
              "还原失败时已删掉写了一半的目标（不留半成品）")
    tb.expect(restoreStub.removes.contains(restoreFailTarget), "还原前先删被截断的目标")

    // 还原成功：旧文件从容器备份还原，备份删除、无残留
    let restoreOkTarget = restoreRoot.appendingPathComponent("restore-ok.png")
    try? oldBytes.write(to: restoreOkTarget)
    let backupsBeforeRestoreOk = backupLeftovers()
    let restoreOkStub = OutputFailingFileManager()
    do {
        try ScreenshotOutput.installDirect(stagingURL: restoreStaging, to: restoreOkTarget,
                                           fileManager: restoreOkStub, chunkWriter: injectedChunkWrite)
        tb.expect(false, "写到一半失败应抛错")
    } catch {
        tb.expect(true, "")
    }
    tb.expectEqual(try? Data(contentsOf: restoreOkTarget), Optional(oldBytes),
                   "写到一半失败：旧文件从容器备份还原（不留半成品）")
    tb.expectEqual(backupLeftovers().subtracting(backupsBeforeRestoreOk).count, 0,
                   "还原成功后备份删除（容器临时目录无残留）")

    // O_NOFOLLOW：目标是符号链接 → 拒绝覆盖，不跟链读 / 写，链接指向的旧文件不变
    let linkRoot = outRoot.appendingPathComponent("symlink", isDirectory: true)
    try? FileManager.default.createDirectory(at: linkRoot, withIntermediateDirectories: true)
    let linkVictim = linkRoot.appendingPathComponent("victim.png")
    let victimBytes = Data([0x7E, 0x7E, 0x7E])
    try? victimBytes.write(to: linkVictim)
    let symlinkTarget = linkRoot.appendingPathComponent("link.png")
    try? FileManager.default.createSymbolicLink(at: symlinkTarget, withDestinationURL: linkVictim)
    var symlinkThrew = false
    do {
        try ScreenshotOutput.writePNG(image, to: symlinkTarget)
    } catch {
        symlinkThrew = true
    }
    tb.expect(symlinkThrew, "目标是符号链接时写入被拒绝")
    tb.expectEqual(try? Data(contentsOf: linkVictim), Optional(victimBytes),
                   "符号链接指向的旧文件未被改动")
    let linkType = (try? FileManager.default.attributesOfItem(atPath: symlinkTarget.path))?[.type] as? FileAttributeType
    tb.expectEqual(linkType, .typeSymbolicLink, "目标仍是原符号链接（未被替换）")
    tb.expectEqual(stagingLeftovers().subtracting(stagingBefore).count, 0,
                   "符号链接拒绝路径也不残留暂存 / 备份文件")

    // 后台异步写盘（编辑窗口 / 直存目录路径）：成功写出 PNG、失败抛 OutputError
    let asyncWriteURL = outRoot.appendingPathComponent("async-write.png")
    let asyncWriteResult = outputRunAsync {
        try await ScreenshotOutput.writeAsync(image, to: asyncWriteURL, format: .png)
    }
    if case .success? = asyncWriteResult {
        tb.expectEqual(try? Data(contentsOf: asyncWriteURL), Optional(png), "writeAsync 写出的文件内容 = pngData")
    } else {
        tb.expect(false, "writeAsync 应成功：\(String(describing: asyncWriteResult))")
    }
    let asyncWriteBad = outputRunAsync {
        try await ScreenshotOutput.writeAsync(image, to: badURL, format: .png)
    }
    if case .failure? = asyncWriteBad {
        tb.expect(true, "")
    } else {
        tb.expect(false, "writeAsync 写不存在目录应抛错")
    }
    let asyncAutoSaveDir = outRoot.appendingPathComponent("async-autosave", isDirectory: true)
    let asyncAutoSave = outputRunAsync {
        try await ScreenshotOutput.autoSaveAsync(image, in: asyncAutoSaveDir, format: .png,
                                                 date: date, timeZone: utc,
                                                 template: "auto-{seq}", context: FileNameContext(sequence: 4))
    }
    switch asyncAutoSave {
    case .success(let savedURL)?:
        tb.expect(savedURL.lastPathComponent == "auto-4.png" || savedURL.lastPathComponent.hasPrefix("auto-4"),
                  "autoSaveAsync 按模板 / 上下文命名（实际 \(savedURL.lastPathComponent)）")
        tb.expectEqual(try? Data(contentsOf: savedURL), Optional(png), "autoSaveAsync 写出内容 = pngData")
    case .failure(let error)?:
        tb.expect(false, "autoSaveAsync 应成功：\(error)")
    case nil:
        tb.expect(false, "autoSaveAsync 超时未完成")
    }

    // MARK: 4) 剪贴板：PNG + TIFF 两份

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    do {
        try ScreenshotOutput.copyToPasteboard(image, pasteboard: pasteboard)
        tb.expectEqual(pasteboard.data(forType: .png), png, "剪贴板 PNG 数据 = pngData")
        tb.expect(pasteboard.data(forType: .tiff) != nil, "剪贴板同时写入 TIFF（给只认 TIFF 的 App）")
    } catch {
        tb.expect(false, "copyToPasteboard 不应抛错：\(error)")
    }

    // MARK: 5) 异步剪贴板：后台编码，主线程写剪贴板，返回 PNG 供暂存复用

    // 剪贴板写入失败不静默：clear 返回 0 / setData 返回 false 都抛 writeFailed（注入版）
    let dummyPNG = NSData(data: Data([1, 2, 3]))
    let dummyTIFF = NSData(data: Data([4, 5]))
    var clearFailed = false
    do {
        try ScreenshotOutput.writeToPasteboard(pasteboard, png: dummyPNG, tiff: nil,
                                               clear: { 0 }, write: { _, _ in true })
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error { clearFailed = true }
    } catch {}
    tb.expect(clearFailed, "清空剪贴板失败（changeCount 0）抛 writeFailed")
    var pngWriteFailed = false
    do {
        try ScreenshotOutput.writeToPasteboard(pasteboard, png: dummyPNG, tiff: nil,
                                               clear: { 1 }, write: { _, type in type != .png })
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error { pngWriteFailed = true }
    } catch {}
    tb.expect(pngWriteFailed, "PNG setData 返回 false 抛 writeFailed")
    var tiffWriteFailed = false
    do {
        try ScreenshotOutput.writeToPasteboard(pasteboard, png: dummyPNG, tiff: dummyTIFF,
                                               clear: { 1 }, write: { _, type in type != .tiff })
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error { tiffWriteFailed = true }
    } catch {}
    tb.expect(tiffWriteFailed, "TIFF setData 返回 false 抛 writeFailed")
    var writeOk = false
    do {
        try ScreenshotOutput.writeToPasteboard(pasteboard, png: dummyPNG, tiff: dummyTIFF,
                                               clear: { 1 }, write: { _, _ in true })
        writeOk = true
    } catch {
        writeOk = false
    }
    tb.expect(writeOk, "clear / setData 都成功时不抛错")

    let asyncPasteboard = NSPasteboard.withUniqueName()
    defer { asyncPasteboard.releaseGlobally() }
    let asyncResult = outputRunAsync {
        try await ScreenshotOutput.copyToPasteboardAsync(image, pasteboard: asyncPasteboard)
    }
    switch asyncResult {
    case .success(let asyncPNG):
        tb.expectEqual(asyncPNG, png, "copyToPasteboardAsync 返回的 PNG = pngData")
        tb.expectEqual(asyncPasteboard.data(forType: .png), png, "异步写剪贴板 PNG = pngData")
        tb.expect(asyncPasteboard.data(forType: .tiff) != nil, "异步写剪贴板同时写 TIFF")
    case .failure(let error):
        tb.expect(false, "copyToPasteboardAsync 不应抛错：\(error)")
    case nil:
        tb.expect(false, "copyToPasteboardAsync 超时未完成")
    }

    if tb.failures == 0 {
        print("✅ ScreenshotOutput \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ScreenshotOutput \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
