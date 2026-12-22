import Cocoa
import ImageIO
import UniformTypeIdentifiers

// 输出格式单测：ImageFormat / ImageQuality / VideoFormat / RecordingSaveBehavior（含国际化问号说明）、
// 多格式截图编码与质量、录屏输出偏好快照、录屏文件落盘 / 剪贴板、诊断信息新字段
private var oftFailures = 0
private var oftChecks = 0

private func oftExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    oftChecks += 1
    if !condition {
        oftFailures += 1
        print("  ✗ OutputFormatTests.swift:\(line)  \(message)")
    }
}

private func oftExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    oftExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 带伪随机噪声的图：有损压缩低/高质量档的体积差异才明显
private func oftMakeNoisyImage(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt32 = 0x1234_5678
    for index in stride(from: 0, to: bytes.count, by: 4) {
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[index] = UInt8((state >> 24) & 0xFF)
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[index + 1] = UInt8((state >> 24) & 0xFF)
        state = state &* 1_664_525 &+ 1_013_904_223
        bytes[index + 2] = UInt8((state >> 24) & 0xFF)
        bytes[index + 3] = 255
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let space = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: space, bitmapInfo: bitmapInfo,
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func oftDecode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func oftContainsBytes(_ data: Data, _ needle: [UInt8]) -> Bool {
    let all = [UInt8](data)
    guard all.count >= needle.count else { return false }
    for index in 0...(all.count - needle.count) where Array(all[index..<(index + needle.count)]) == needle {
        return true
    }
    return false
}

func runOutputFormatTests() -> Int {
    oftFailures = 0
    oftChecks = 0

    let oldLanguage = L10n.language
    defer { L10n.language = oldLanguage }

    // ============================================================
    // MARK: - 1) 图片格式 / 质量 / 视频格式 / 保存行为模型
    // ============================================================

    oftExpectEqual(ImageFormat.allCases, [.png, .jpeg, .heic, .tiff], "图片格式四选")
    oftExpectEqual(ImageFormat.png.fileExtension, "png", "PNG 扩展名")
    oftExpectEqual(ImageFormat.jpeg.fileExtension, "jpg", "JPEG 扩展名")
    oftExpectEqual(ImageFormat.heic.fileExtension, "heic", "HEIC 扩展名")
    oftExpectEqual(ImageFormat.tiff.fileExtension, "tiff", "TIFF 扩展名")
    oftExpectEqual(ImageFormat.jpeg.contentType, .jpeg, "JPEG UTType")
    oftExpectEqual(ImageFormat.heic.contentType, .heic, "HEIC UTType")
    oftExpectEqual(ImageFormat.tiff.contentType, .tiff, "TIFF UTType")
    oftExpectEqual(ImageFormat.png.contentType, .png, "PNG UTType")
    oftExpect(!ImageFormat.png.supportsQuality, "PNG 无损，不需要质量")
    oftExpect(!ImageFormat.tiff.supportsQuality, "TIFF 无损，不需要质量")
    oftExpect(ImageFormat.jpeg.supportsQuality, "JPEG 用质量档位")
    oftExpect(ImageFormat.heic.supportsQuality, "HEIC 用质量档位")
    oftExpect(ImageFormat.allCases.allSatisfy { !$0.displayName.isEmpty }, "格式短名都非空")
    oftExpectEqual(Set(ImageFormat.allCases.map(\.displayName)).count, ImageFormat.allCases.count, "格式短名互不相同")
    oftExpectEqual(Set(ImageFormat.allCases.map(\.fileExtension)).count, ImageFormat.allCases.count, "扩展名互不相同")

    oftExpectEqual(ImageQuality.allCases, [.low, .medium, .high], "质量三档：低 / 中 / 高")
    oftExpect(ImageQuality.low.compressionQuality < ImageQuality.medium.compressionQuality, "低质量压缩率低于中")
    oftExpect(ImageQuality.medium.compressionQuality < ImageQuality.high.compressionQuality, "中质量压缩率低于高")
    oftExpect(ImageQuality.allCases.allSatisfy { !$0.title.isEmpty }, "质量档位名字非空")
    oftExpectEqual(Set(ImageQuality.allCases.map(\.title)).count, ImageQuality.allCases.count, "质量档位名字互不相同")

    oftExpectEqual(VideoFormat.allCases, [.mp4], "视频格式当前只有 MP4（模型可扩展）")
    oftExpectEqual(VideoFormat.mp4.displayName, "MP4", "MP4 短名")
    oftExpectEqual(VideoFormat.mp4.fileExtension, "mp4", "MP4 扩展名")
    oftExpectEqual(VideoFormat.mp4.contentType, .mpeg4Movie, "MP4 UTType")

    oftExpectEqual(RecordingSaveBehavior.allCases, [.saveToDirectory, .copyToClipboard, .chooseSaveLocation],
                   "录屏保存行为三选")
    let behaviorTitles = RecordingSaveBehavior.allCases.map(\.title)
    let behaviorShortTitles = RecordingSaveBehavior.allCases.map(\.shortTitle)
    oftExpect(behaviorTitles.allSatisfy { !$0.isEmpty }, "录屏保存行为名字非空")
    oftExpectEqual(Set(behaviorTitles).count, 3, "录屏保存行为名字互不相同")
    oftExpectEqual(Set(behaviorShortTitles).count, 3, "录屏保存行为短名互不相同")

    // ============================================================
    // MARK: - 2) 国际化问号说明（中 / 英切换）
    // ============================================================

    L10n.language = .simplifiedChinese
    let zhFormatHelp = ImageFormat.allCases.map(\.helpText)
    let zhVideoHelp = VideoFormat.allCases.map(\.helpText)
    L10n.language = .english
    let enFormatHelp = ImageFormat.allCases.map(\.helpText)
    let enVideoHelp = VideoFormat.allCases.map(\.helpText)

    oftExpect(zhFormatHelp.allSatisfy { !$0.isEmpty } && enFormatHelp.allSatisfy { !$0.isEmpty }, "每种图片格式都有中英文说明")
    for (index, format) in ImageFormat.allCases.enumerated() {
        oftExpect(zhFormatHelp[index].contains(format.displayName), "中文说明提到格式名 \(format.displayName)")
        oftExpect(enFormatHelp[index].contains(format.displayName), "英文说明提到格式名 \(format.displayName)")
        oftExpect(zhFormatHelp[index] != enFormatHelp[index], "\(format.displayName) 中英文说明不同")
    }
    oftExpectEqual(Set(zhFormatHelp).count, ImageFormat.allCases.count, "不同图片格式的中文说明各不相同")
    oftExpectEqual(Set(enFormatHelp).count, ImageFormat.allCases.count, "不同图片格式的英文说明各不相同")
    oftExpect(zhVideoHelp.allSatisfy { $0.contains("MP4") } && enVideoHelp.allSatisfy { $0.contains("MP4") }, "视频格式说明提到 MP4")
    oftExpect(zhVideoHelp[0] != enVideoHelp[0], "视频格式中英文说明不同")

    // 停止录屏确认框按默认保存行为 / 视频格式拼文案
    L10n.language = .simplifiedChinese
    oftExpect(RecordingStopConfirmation.message(behavior: .saveToDirectory, format: .mp4).contains("默认目录"),
              "中文：直接存目录说明")
    oftExpect(RecordingStopConfirmation.message(behavior: .copyToClipboard, format: .mp4).contains("剪贴板"),
              "中文：复制到剪贴板说明")
    oftExpect(RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4).contains("保存面板"),
              "中文：自行选择保存路径说明")
    oftExpectEqual(RecordingStopConfirmation.message, RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4),
                   "默认确认文案保持旧行为（弹保存面板）")
    L10n.language = .english
    oftExpect(RecordingStopConfirmation.message(behavior: .saveToDirectory, format: .mp4).contains("default folder"),
              "英文：直接存目录说明")
    oftExpect(RecordingStopConfirmation.message(behavior: .copyToClipboard, format: .mp4).contains("clipboard"),
              "英文：复制到剪贴板说明")
    oftExpect(RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4).contains("asked where to save"),
              "英文：自行选择保存路径说明")

    // ============================================================
    // MARK: - 3) 输出偏好快照：图片格式 / 质量（v1 向后兼容）
    // ============================================================

    let defaultPreferences = OutputPreferences.default
    oftExpectEqual(defaultPreferences.imageFormat, .png, "默认图片格式 PNG（保持旧行为）")
    oftExpectEqual(defaultPreferences.imageQuality, .high, "默认图片质量高")

    var formatPrefs = OutputPreferences.default
    formatPrefs.confirmAction = .saveToDirectory
    formatPrefs.imageFormat = .jpeg
    formatPrefs.imageQuality = .low
    if let data = OutputPreferencesStore.snapshotData(formatPrefs) {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            oftExpectEqual(json["version"] as? Int, 1, "仍写 v1 快照（新字段可选，老版本可读）")
            oftExpectEqual(json["confirmAction"] as? String, "saveToDirectory", "保存行为稳定字符串")
            oftExpectEqual(json["imageFormat"] as? String, "jpeg", "快照存图片格式稳定键")
            oftExpectEqual(json["imageQuality"] as? String, "low", "快照存质量稳定键")
        } else {
            oftExpect(false, "快照应是 JSON 对象")
        }
        oftExpectEqual(OutputPreferencesStore.preferences(from: data), formatPrefs, "格式 / 质量 / 保存行为往返一致")
    } else {
        oftExpect(false, "带图片格式的快照应能编码")
    }

    // 老快照（没有 imageFormat / imageQuality）→ 保持 PNG / 高质量
    let legacySnapshot = Data(#"{"version":1,"confirmAction":"copy","autoSaveEnabled":false}"#.utf8)
    let legacyPrefs = OutputPreferencesStore.preferences(from: legacySnapshot)
    oftExpectEqual(legacyPrefs.imageFormat, .png, "老快照没有格式 → PNG")
    oftExpectEqual(legacyPrefs.imageQuality, .high, "老快照没有质量 → 高质量")

    // 格式 / 质量字段不认 → 只回退对应字段，不动保存行为
    let unknownFormatSnapshot = Data(#"{"version":1,"confirmAction":"saveToDirectory","autoSaveEnabled":false,"imageFormat":"bmp","imageQuality":"ultra"}"#.utf8)
    let unknownLoaded = OutputPreferencesStore.preferences(from: unknownFormatSnapshot)
    oftExpectEqual(unknownLoaded.confirmAction, .saveToDirectory, "其它合法字段照常生效")
    oftExpectEqual(unknownLoaded.imageFormat, .png, "未知图片格式 → PNG")
    oftExpectEqual(unknownLoaded.imageQuality, .high, "未知质量 → 高质量")

    // ============================================================
    // MARK: - 4) ScreenshotOutput：多格式编码 / 质量 / 写文件 / 自动保存命名
    // ============================================================

    let noisy = oftMakeNoisyImage(width: 64, height: 64)
    var encodedSizes: [ImageFormat: Int] = [:]
    for format in ImageFormat.allCases {
        guard let data = ScreenshotOutput.encode(noisy, format: format, quality: .high) else {
            oftExpect(false, "\(format.displayName) 应能编码出数据")
            continue
        }
        encodedSizes[format] = data.count
        oftExpect(!data.isEmpty, "\(format.displayName) 编码数据非空")
        if let decoded = oftDecode(data) {
            oftExpectEqual(decoded.width, 64, "\(format.displayName) 解码宽度一致")
            oftExpectEqual(decoded.height, 64, "\(format.displayName) 解码高度一致")
        } else {
            oftExpect(false, "\(format.displayName) 编码结果应能被 ImageIO 解码")
        }
        switch format {
        case .png:
            oftExpect(Array(data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "PNG 魔数正确")
        case .jpeg:
            oftExpect(Array(data.prefix(2)) == [0xFF, 0xD8], "JPEG 魔数正确")
        case .tiff:
            let prefix = Array(data.prefix(2))
            oftExpect(prefix == [0x49, 0x49] || prefix == [0x4D, 0x4D], "TIFF 魔数正确")
        case .heic:
            oftExpect(oftContainsBytes(Data(data.prefix(16)), Array("ftyp".utf8)), "HEIC 容器带 ftyp 标识")
        }
    }

    if let jpegLow = ScreenshotOutput.encode(noisy, format: .jpeg, quality: .low),
       let jpegHigh = ScreenshotOutput.encode(noisy, format: .jpeg, quality: .high) {
        oftExpect(jpegLow.count < jpegHigh.count,
                  "JPEG 低质量体积小于高质量（\(jpegLow.count) < \(jpegHigh.count)）")
    } else {
        oftExpect(false, "JPEG 低 / 高质量都应能编码")
    }
    if let heicLow = ScreenshotOutput.encode(noisy, format: .heic, quality: .low),
       let heicHigh = ScreenshotOutput.encode(noisy, format: .heic, quality: .high) {
        oftExpect(heicLow.count <= heicHigh.count,
                  "HEIC 低质量体积不应大于高质量（\(heicLow.count) ≤ \(heicHigh.count)）")
    } else {
        oftExpect(false, "HEIC 低 / 高质量都应能编码")
    }

    // 默认文件名扩展名跟随格式
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    let utc = TimeZone(identifier: "UTC")!
    for format in ImageFormat.allCases {
        let name = ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc, format: format)
        oftExpect(name.hasPrefix("tShot "), "\(format.displayName) 文件名用 tShot 前缀")
        oftExpect(name.hasSuffix(".\(format.fileExtension)"), "\(format.displayName) 文件名扩展名 .\(format.fileExtension)")
    }
    oftExpectEqual(ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc), ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc, format: .png),
                   "不传 format 默认仍是 PNG")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tShot-output-format-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let jpegURL = root.appendingPathComponent("manual.jpg")
        try ScreenshotOutput.write(noisy, to: jpegURL, format: .jpeg, quality: .medium)
        let written = try Data(contentsOf: jpegURL)
        oftExpect(Array(written.prefix(2)) == [0xFF, 0xD8], "write(format: .jpeg) 写出的是 JPEG")

        let first = try ScreenshotOutput.autoSave(noisy, in: root, format: .jpeg, quality: .low,
                                                  date: fixedDate, timeZone: utc)
        oftExpect(first.lastPathComponent.hasSuffix(".jpg"), "自动保存按 JPEG 扩展名 .jpg（实际 \(first.lastPathComponent)）")
        oftExpect(oftDecode(try Data(contentsOf: first)) != nil, "自动保存的 JPEG 能解码")
        let second = try ScreenshotOutput.autoSave(noisy, in: root, format: .jpeg, quality: .low,
                                                   date: fixedDate, timeZone: utc)
        oftExpect(second.lastPathComponent.contains("-2.jpg"), "JPEG 重名也自动加 -2 后缀（实际 \(second.lastPathComponent)）")
    } catch {
        oftExpect(false, "按格式写文件 / 自动保存不应抛错：\(error)")
    }

    // ============================================================
    // MARK: - 5) RecordingOutputPreferencesStore：默认 / 往返 / 损坏回退
    // ============================================================

    oftExpectEqual(RecordingOutputPreferencesStore.currentSnapshotVersion, 1, "录屏输出快照版本 = 1")
    let suiteName = "tShot.tests.recordingOutputPreferences"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let defaultsValue = RecordingOutputPreferencesStore.load(defaults: defaults)
    oftExpectEqual(defaultsValue, RecordingOutputPreferences.default, "没配过 → 默认录屏输出偏好")
    oftExpectEqual(defaultsValue.saveBehavior, .chooseSaveLocation, "默认保存行为沿用旧行为：保存面板")
    oftExpectEqual(defaultsValue.videoFormat, .mp4, "默认视频格式 MP4")
    oftExpect(RecordingOutputPreferencesStore.isUsingDefaultDirectory(defaultsValue), "没配目录 → 默认目录")

    var recordingPrefs = RecordingOutputPreferences.default
    recordingPrefs.saveBehavior = .saveToDirectory
    recordingPrefs.directoryPath = "/tmp/tShotRecordings"
    recordingPrefs.directoryBookmark = Data([4, 3, 2, 1])
    recordingPrefs.videoFormat = .mp4
    RecordingOutputPreferencesStore.save(recordingPrefs, defaults: defaults)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), recordingPrefs, "录屏输出偏好往返一致")
    oftExpect(!RecordingOutputPreferencesStore.isUsingDefaultDirectory(recordingPrefs), "配过目录 → 不是默认目录")

    if let raw = defaults.data(forKey: RecordingOutputPreferencesStore.defaultPersistenceKey),
       let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        oftExpectEqual(json["version"] as? Int, 1, "录屏输出快照带 version = 1")
        oftExpectEqual(json["saveBehavior"] as? String, "saveToDirectory", "快照存保存行为稳定串")
        oftExpectEqual(json["videoFormat"] as? String, "mp4", "快照存视频格式稳定串")
    } else {
        oftExpect(false, "录屏输出写入的应是 JSON Data 快照")
    }

    let customKey = "tShot.tests.recordingOutputPreferences.custom"
    RecordingOutputPreferencesStore.save(recordingPrefs, defaults: defaults, key: customKey)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults, key: customKey), recordingPrefs, "自定义 key 能往返")
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults, key: "tShot.tests.recordingOutput.missing"),
                   RecordingOutputPreferences.default, "缺 key → 默认值")

    // 损坏 / 非 Data / 未来版本 → 回退默认
    defaults.set(Data("not json".utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 默认")
    defaults.set("oops", forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "非 Data 类型 → 默认")
    defaults.set(Data(#"{"version":99,"saveBehavior":"copyToClipboard"}"#.utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "未来版本 → 默认")
    defaults.set(Data(#"{"version":1,"saveBehavior":"teleport","videoFormat":"avi"}"#.utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    let unknownRecording = RecordingOutputPreferencesStore.load(defaults: defaults)
    oftExpectEqual(unknownRecording.saveBehavior, .chooseSaveLocation, "未知保存行为 → 回退保存面板")
    oftExpectEqual(unknownRecording.videoFormat, .mp4, "未知视频格式 → 回退 MP4")
    let blankPathRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"saveToDirectory","directoryPath":"   "}"#.utf8))
    oftExpect(blankPathRecording.directoryPath == nil, "空白目录路径当没设过")
    RecordingOutputPreferencesStore.clearPersistence(defaults: defaults)
    oftExpectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "清除后 → 默认值")

    // 目录解析
    let desktop = OutputPreferencesStore.defaultAutoSaveDirectory(environment: [:])
    var recordingDir = RecordingOutputPreferences.default
    recordingDir.directoryPath = "/tmp/tShotRecordings"
    oftExpectEqual(RecordingOutputPreferencesStore.resolvedDirectory(recordingDir, environment: [:]).path,
                   "/tmp/tShotRecordings", "配了目录 → 用配置路径")
    oftExpectEqual(RecordingOutputPreferencesStore.displayPath(recordingDir), "/tmp/tShotRecordings", "展示路径一致")
    oftExpectEqual(RecordingOutputPreferencesStore.resolvedDirectory(.default, environment: [:]).path,
                   desktop.path, "没配目录 → 默认目录")
    var recordingTilde = RecordingOutputPreferences.default
    recordingTilde.directoryPath = "~/Movies/tShot"
    oftExpect(RecordingOutputPreferencesStore.resolvedDirectory(recordingTilde).path.hasSuffix("/Movies/tShot"),
              "录屏目录也支持 ~ 简写")
    var recordingBookmarkOnly = RecordingOutputPreferences.default
    recordingBookmarkOnly.directoryBookmark = Data([9])
    oftExpect(!RecordingOutputPreferencesStore.isUsingDefaultDirectory(recordingBookmarkOnly),
              "只设 bookmark 也不算默认目录")

    // ============================================================
    // MARK: - 6) RecordingGeometry 默认文件名 / RecordingOutput 保存与剪贴板
    // ============================================================

    oftExpectEqual(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .mp4),
                   RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc),
                   "传默认格式与旧调用一致")
    oftExpect(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .mp4).hasSuffix(".mp4"),
              "视频默认文件名以 .mp4 结尾")

    let recordingRoot = fm.temporaryDirectory.appendingPathComponent("tShot-recording-output-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: recordingRoot) }
    do {
        let source = recordingRoot.appendingPathComponent("source.tmp")
        try fm.createDirectory(at: recordingRoot, withIntermediateDirectories: true)
        let payload = Data([0x01, 0x02, 0x03, 0x04])
        try payload.write(to: source)
        let outDir = recordingRoot.appendingPathComponent("out", isDirectory: true)
        let saved = try RecordingOutput.save(source, to: outDir, format: .mp4, date: fixedDate, timeZone: utc)
        let expectedName = RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .mp4)
        oftExpectEqual(saved.lastPathComponent, expectedName, "直接保存用默认文件名")
        oftExpect(!fm.fileExists(atPath: source.path), "直接保存后临时文件被移走")
        oftExpectEqual(try Data(contentsOf: saved), payload, "保存后的文件内容不变")

        let source2 = recordingRoot.appendingPathComponent("source2.tmp")
        try payload.write(to: source2)
        let saved2 = try RecordingOutput.save(source2, to: outDir, format: .mp4, date: fixedDate, timeZone: utc)
        oftExpect(saved2.lastPathComponent.contains("-2.mp4"), "重名自动 -2 后缀（实际 \(saved2.lastPathComponent)）")

        let badDir = URL(fileURLWithPath: "/dev/null/nope")
        let source3 = recordingRoot.appendingPathComponent("source3.tmp")
        try payload.write(to: source3)
        do {
            _ = try RecordingOutput.save(source3, to: badDir, format: .mp4)
            oftExpect(false, "非法目录应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                oftExpect(true, "非法目录抛 OutputError.writeFailed")
            } else {
                oftExpect(false, "应抛 writeFailed，实际 \(error)")
            }
        } catch {
            oftExpect(false, "应抛 OutputError，实际 \(type(of: error))")
        }

        // 剪贴板写入：按格式 UTType + 通用 movie 兜底
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try RecordingOutput.copyToPasteboard(saved, format: .mp4, pasteboard: pasteboard)
        oftExpectEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier)), payload,
                       "剪贴板写入 MP4 数据")
        oftExpectEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.movie.identifier)), payload,
                       "剪贴板同时写通用 movie 类型")

        // 源文件不存在 → readFailed
        do {
            try RecordingOutput.copyToPasteboard(recordingRoot.appendingPathComponent("missing.mp4"), format: .mp4, pasteboard: pasteboard)
            oftExpect(false, "缺文件复制剪贴板应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .readFailed = error {
                oftExpect(true, "缺文件抛 OutputError.readFailed")
            } else {
                oftExpect(false, "应抛 readFailed，实际 \(error)")
            }
        } catch {
            oftExpect(false, "应抛 OutputError，实际 \(type(of: error))")
        }
    } catch {
        oftExpect(false, "RecordingOutput 保存 / 剪贴板测试不应抛错：\(error)")
    }

    // ============================================================
    // MARK: - 7) 通知 / 诊断信息
    // ============================================================

    let directNotice = OutputNotice.make(action: .saveToDirectory, pixelWidth: 10, pixelHeight: 20,
                                         savedFileName: "tShot x.jpg")
    oftExpectEqual(directNotice.title, L10n.t("已保存", "Saved"), "直接存目录 → 标题已保存")
    oftExpect(directNotice.detail.contains("tShot x.jpg"), "通知带保存的文件名")

    var diagnosticsInput = DiagnosticsReport.Input()
    diagnosticsInput.macOSVersion = "macOS 26.0"
    diagnosticsInput.imageFormat = "JPEG"
    diagnosticsInput.imageQuality = "Low"
    diagnosticsInput.recordingSaveBehavior = "Folder"
    diagnosticsInput.recordingDirectory = "/tmp/rec"
    diagnosticsInput.recordingVideoFormat = "MP4"
    let report = DiagnosticsReport.text(diagnosticsInput)
    oftExpect(report.contains("JPEG"), "诊断信息含图片格式")
    oftExpect(report.contains("Low"), "诊断信息含图片质量")
    oftExpect(report.contains("/tmp/rec"), "诊断信息含录屏保存目录")
    oftExpect(report.contains("MP4"), "诊断信息含视频格式")

    defaults.removePersistentDomain(forName: suiteName)

    if oftFailures == 0 {
        print("✅ 输出格式与录屏输出 \(oftChecks) 项断言全部通过")
    } else {
        print("❌ 输出格式与录屏输出 \(oftFailures)/\(oftChecks) 项断言失败")
    }
    return oftFailures
}
