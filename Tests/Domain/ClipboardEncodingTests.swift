import Cocoa
import Darwin
import ImageIO
import UniformTypeIdentifiers

private let tb = TestBed("ClipboardEncodingTests.swift")

// 剪贴板编码（ScreenshotOutput 的「临时文件 + mmap」编码路径）单测：
// - PNG / TIFF 编码结果走临时文件 + mmap：编码完临时文件立刻删掉、不留残留，Data 仍可解码 / 读回；
// - 剪贴板仍同时写 PNG + TIFF（只认 TIFF 的 App 照常能粘），返回的 PNG = pngData；
// - 同步 / 异步两条路径一致；剪贴板清空后返回的 PNG 仍有效（映射不随剪贴板释放失效）。

/// 异步断言结果盒（跨线程读写加锁）
private final class ClipboardAsyncBox<T>: @unchecked Sendable {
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
private func clipRunAsync<T>(timeout: TimeInterval = 5,
                             _ operation: @escaping () async throws -> T) -> Result<T, Error>? {
    let box = ClipboardAsyncBox<T>()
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

/// 确定性噪声测试图（有纹理，PNG 不会被压成很小一份）
private func clipMakeNoisyImage(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt32 = 0x1234_5678
    for i in 0..<(width * height) {
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[i * 4] = UInt8(truncatingIfNeeded: state >> 24)
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[i * 4 + 1] = UInt8(truncatingIfNeeded: state >> 24)
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[i * 4 + 2] = UInt8(truncatingIfNeeded: state >> 24)
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func clipDecode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
}

/// 临时目录里 `tshot-encode-*.tmp` 残留（编码完应立刻删掉）
private func clipEncodeTempFiles() -> Set<String> {
    let dir = FileManager.default.temporaryDirectory.path
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return Set(names.filter { $0.hasPrefix("tshot-encode-") && $0.hasSuffix(".tmp") })
}

func runClipboardEncodingTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let image = clipMakeNoisyImage(width: 120, height: 80)
    let tempsBefore = clipEncodeTempFiles()

    // MARK: 1) PNG：走文件映射路径，内容与 decode / encode 一致，临时文件不残留

    guard let png = ScreenshotOutput.pngData(image) else {
        tb.expect(false, "pngData 应编码成功")
        return tb.failures
    }
    tb.expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "PNG 魔数正确")
    tb.expectEqual(ScreenshotOutput.encode(image, format: .png), png, "pngData 与 encode(.png) 字节一致")
    if let decoded = clipDecode(png) {
        tb.expectEqual(decoded.width, 120, "PNG 解码宽度")
        tb.expectEqual(decoded.height, 80, "PNG 解码高度")
    } else {
        tb.expect(false, "PNG 应能被 ImageIO 解码")
    }
    tb.expect(clipEncodeTempFiles().subtracting(tempsBefore).isEmpty,
              "编码完不残留 tshot-encode-*.tmp 临时文件（已立刻 unlink）")
    // 映射仍有效：写盘读回逐字节一致（临时文件已删，靠 inode 映射）
    let roundTripURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("clipboard-encoding-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: roundTripURL) }
    let wrote = (try? png.write(to: roundTripURL, options: .atomic)) != nil
    tb.expect(wrote, "映射 Data 能正常写盘")
    tb.expectEqual((try? Data(contentsOf: roundTripURL))?.count, png.count, "写盘读回大小一致（映射有效）")

    // MARK: 2) TIFF：LZW 压缩，能被解码

    guard let tiff = ScreenshotOutput.tiffData(image) else {
        tb.expect(false, "tiffData 应编码成功")
        return tb.failures
    }
    let tiffMagic = Array(tiff.prefix(2))
    tb.expect(tiffMagic == [0x49, 0x49] || tiffMagic == [0x4D, 0x4D], "TIFF 魔数正确")
    if let decoded = clipDecode(tiff) {
        tb.expectEqual(decoded.width, 120, "TIFF 解码宽度")
        tb.expectEqual(decoded.height, 80, "TIFF 解码高度")
    } else {
        tb.expect(false, "TIFF 应能被 ImageIO 解码")
    }
    if let source = CGImageSourceCreateWithData(tiff as CFData, nil),
       let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let tiffProps = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
        tb.expectEqual((tiffProps[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue, 5,
                       "TIFF 采用 LZW 压缩（compression = 5）")
    } else {
        tb.expect(false, "TIFF 应带 TIFF 元数据字典")
    }
    tb.expect(clipEncodeTempFiles().subtracting(tempsBefore).isEmpty,
              "TIFF 编码完不残留 tshot-encode-*.tmp 临时文件")

    // MARK: 3) 同步剪贴板：PNG + TIFF 都写、返回值 = pngData

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    do {
        let returned = try ScreenshotOutput.copyToPasteboard(image, pasteboard: pasteboard)
        tb.expectEqual(returned, png, "copyToPasteboard 返回 PNG = pngData")
        tb.expectEqual(pasteboard.data(forType: .png), png, "剪贴板 PNG = pngData")
        if let clipTIFF = pasteboard.data(forType: .tiff), let decoded = clipDecode(clipTIFF) {
            tb.expectEqual(decoded.width, 120, "剪贴板 TIFF 可解码（宽度）")
        } else {
            tb.expect(false, "剪贴板同时写入可解码的 TIFF（给只认 TIFF 的 App）")
        }
        pasteboard.clearContents()
        tb.expect(clipDecode(returned) != nil, "清空剪贴板后返回的 PNG 仍可解码（映射不失效）")
    } catch {
        tb.expect(false, "copyToPasteboard 不应抛错：\(error)")
    }

    // MARK: 4) 异步剪贴板：与同步一致；清空剪贴板后返回 PNG 仍有效

    let asyncPasteboard = NSPasteboard.withUniqueName()
    defer { asyncPasteboard.releaseGlobally() }
    let asyncResult = clipRunAsync {
        try await ScreenshotOutput.copyToPasteboardAsync(image, pasteboard: asyncPasteboard)
    }
    switch asyncResult {
    case .success(let asyncPNG):
        tb.expectEqual(asyncPNG, png, "copyToPasteboardAsync 返回的 PNG = pngData")
        tb.expectEqual(asyncPasteboard.data(forType: .png), png, "异步写剪贴板 PNG = pngData")
        tb.expect(asyncPasteboard.data(forType: .tiff) != nil, "异步写剪贴板同时写 TIFF")
        asyncPasteboard.clearContents()
        tb.expect(clipDecode(asyncPNG) != nil, "清空剪贴板后异步返回的 PNG 仍可解码")
    case .failure(let error):
        tb.expect(false, "copyToPasteboardAsync 不应抛错：\(error)")
    case nil:
        tb.expect(false, "copyToPasteboardAsync 超时未完成")
    }

    // MARK: 5) 连续多次复制：临时文件名不冲突、字节稳定、不残留

    var stable = true
    let loopPasteboard = NSPasteboard.withUniqueName()
    defer { loopPasteboard.releaseGlobally() }
    for _ in 0..<5 {
        if let again = try? ScreenshotOutput.copyToPasteboard(image, pasteboard: loopPasteboard), again == png {
            continue
        }
        stable = false
    }
    tb.expect(stable, "连续 5 次复制 PNG 字节稳定、临时文件不冲突")
    tb.expect(clipEncodeTempFiles().subtracting(tempsBefore).isEmpty, "连续复制后不残留临时文件")

    if tb.failures == 0 {
        print("✅ 剪贴板编码 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 剪贴板编码 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
