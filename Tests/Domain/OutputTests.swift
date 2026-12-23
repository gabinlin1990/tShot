import Cocoa

private let tb = TestBed("OutputTests.swift")

// 三期：ScreenshotOutput（PNG 编码 / 默认文件名 / 写文件 / 剪贴板）单测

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

    if tb.failures == 0 {
        print("✅ ScreenshotOutput \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ScreenshotOutput \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
