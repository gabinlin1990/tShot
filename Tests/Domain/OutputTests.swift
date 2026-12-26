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

    // 临时文件 0600 + 写后 / 失败后都不留 .tshot-write-* 残留
    let outRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-write-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outRoot) }
    let isolatedOut = outRoot.appendingPathComponent("fresh.png")
    do {
        try ScreenshotOutput.writePNG(image, to: isolatedOut)
        let attrs = try FileManager.default.attributesOfItem(atPath: isolatedOut.path)
        tb.expectEqual((attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1, 0o600,
                       "原子写入成品权限 0600（临时文件 0600 生效）")
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: outRoot.path)) ?? [])
            .filter { $0.hasPrefix(".tshot-write-") }
        tb.expectEqual(leftovers.count, 0, "写入成功后不留 .tshot-write-* 临时文件")
    } catch {
        tb.expect(false, "隔离目录写 PNG 不应抛错：\(error)")
    }
    let blockedTarget = outRoot.appendingPathComponent("blocked.png")
    try? Data([0x01]).write(to: blockedTarget)
    _ = blockedTarget.path.withCString { chflags($0, UInt32(UF_IMMUTABLE)) }
    var blockedThrew = false
    do {
        try ScreenshotOutput.writePNG(image, to: blockedTarget)
    } catch {
        blockedThrew = true
    }
    _ = blockedTarget.path.withCString { chflags($0, 0) }
    tb.expect(blockedThrew, "目标不可替换时写入失败抛错")
    let blockedLeftovers = ((try? FileManager.default.contentsOfDirectory(atPath: outRoot.path)) ?? [])
        .filter { $0.hasPrefix(".tshot-write-") }
    tb.expectEqual(blockedLeftovers.count, 0, "写入失败后清理 .tshot-write-* 临时文件")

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
