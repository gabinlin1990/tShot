import Cocoa

// 三期：ScreenshotOutput（PNG 编码 / 默认文件名 / 写文件 / 剪贴板）单测
private var outFailures = 0
private var outChecks = 0

private func oExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    outChecks += 1
    if !condition {
        outFailures += 1
        print("  ✗ OutputTests.swift:\(line)  \(message)")
    }
}

private func oExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    oExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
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
    outFailures = 0
    outChecks = 0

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
    oExpectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: utc),
                 "tShot 2026-12-21 09.58.24.png", "默认文件名格式")

    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    oExpectEqual(ScreenshotOutput.defaultSaveName(date: date, timeZone: shanghai),
                 "tShot 2026-12-21 17.58.24.png", "按传入时区生成（UTC 9:58 → 上海 17:58）")

    // MARK: 2) PNG 编码

    guard let png = ScreenshotOutput.pngData(image) else {
        oExpect(false, "pngData 应该能编码出数据")
        return outFailures
    }
    oExpect(png.count > 8, "PNG 数据非空")
    oExpect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "PNG 魔数正确（89 50 4E 47）")

    // MARK: 3) 写文件（原子写入）

    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-output-test-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        try ScreenshotOutput.writePNG(image, to: url)
        let written = try Data(contentsOf: url)
        oExpectEqual(written, png, "写出的文件内容 = pngData")
    } catch {
        oExpect(false, "writePNG 不应抛错：\(error)")
    }

    // 写到不存在的目录 → 抛 OutputError.writeFailed
    let badURL = URL(fileURLWithPath: "/nonexistent-dir-\(UUID().uuidString)/x.png")
    do {
        try ScreenshotOutput.writePNG(image, to: badURL)
        oExpect(false, "写入不存在目录应抛错")
    } catch let error as ScreenshotOutput.OutputError {
        if case .writeFailed = error {
            oExpect(true, "写入失败抛 OutputError.writeFailed")
        } else {
            oExpect(false, "应抛 writeFailed，实际 \(error)")
        }
    } catch {
        oExpect(false, "应抛 OutputError，实际 \(type(of: error))")
    }

    // MARK: 4) 剪贴板：PNG + TIFF 两份

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    do {
        try ScreenshotOutput.copyToPasteboard(image, pasteboard: pasteboard)
        oExpectEqual(pasteboard.data(forType: .png), png, "剪贴板 PNG 数据 = pngData")
        oExpect(pasteboard.data(forType: .tiff) != nil, "剪贴板同时写入 TIFF（给只认 TIFF 的 App）")
    } catch {
        oExpect(false, "copyToPasteboard 不应抛错：\(error)")
    }

    if outFailures == 0 {
        print("✅ ScreenshotOutput \(outChecks) 项断言全部通过")
    } else {
        print("❌ ScreenshotOutput \(outFailures)/\(outChecks) 项断言失败")
    }
    return outFailures
}
