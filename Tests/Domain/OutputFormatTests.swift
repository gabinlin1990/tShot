import Cocoa
import ImageIO
import UniformTypeIdentifiers

private let tb = TestBed("OutputFormatTests.swift")

// 输出格式单测：ImageFormat / ImageQuality / VideoFormat / RecordingSaveBehavior（含国际化问号说明）、
// 多格式截图编码与质量、录屏输出偏好快照、录屏文件落盘 / 剪贴板、诊断信息新字段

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

/// 注入给 `RecordingOutput.install` 的 FileManager 桩：
/// 记下每一次 `removeItem`（旧实现「先删目标再 move」的护栏），并能让 `moveItem` 直接失败
/// （验证落盘失败时目标已有文件与源录像都不被删）。
private final class OFTFailingFileManager: FileManager {
    var removes: [URL] = []
    var failMove = false
    /// 模拟 replaceItemAt 失败后「把暂存文件搬回源路径」也失败
    var failRestoreMove = false

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if failMove || (failRestoreMove && srcURL.lastPathComponent.hasPrefix(".tshot-replace-")) {
            throw NSError(domain: "tShotTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "injected move failure"])
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }

    override func removeItem(at URL: URL) throws {
        removes.append(URL)
        try super.removeItem(at: URL)
    }
}

func runOutputFormatTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldLanguage = L10n.language
    defer { L10n.language = oldLanguage }

    // ============================================================
    // MARK: - 1) 图片格式 / 质量 / 视频格式 / 保存行为模型
    // ============================================================

    tb.expectEqual(ImageFormat.allCases, [.png, .jpeg, .heic, .tiff], "图片格式四选")
    tb.expectEqual(ImageFormat.png.fileExtension, "png", "PNG 扩展名")
    tb.expectEqual(ImageFormat.jpeg.fileExtension, "jpg", "JPEG 扩展名")
    tb.expectEqual(ImageFormat.heic.fileExtension, "heic", "HEIC 扩展名")
    tb.expectEqual(ImageFormat.tiff.fileExtension, "tiff", "TIFF 扩展名")
    tb.expectEqual(ImageFormat.jpeg.contentType, .jpeg, "JPEG UTType")
    tb.expectEqual(ImageFormat.heic.contentType, .heic, "HEIC UTType")
    tb.expectEqual(ImageFormat.tiff.contentType, .tiff, "TIFF UTType")
    tb.expectEqual(ImageFormat.png.contentType, .png, "PNG UTType")
    tb.expect(!ImageFormat.png.supportsQuality, "PNG 无损，不需要质量")
    tb.expect(!ImageFormat.tiff.supportsQuality, "TIFF 无损，不需要质量")
    tb.expect(ImageFormat.jpeg.supportsQuality, "JPEG 用质量档位")
    tb.expect(ImageFormat.heic.supportsQuality, "HEIC 用质量档位")
    tb.expect(ImageFormat.allCases.allSatisfy { !$0.displayName.isEmpty }, "格式短名都非空")
    tb.expectEqual(Set(ImageFormat.allCases.map(\.displayName)).count, ImageFormat.allCases.count, "格式短名互不相同")
    tb.expectEqual(Set(ImageFormat.allCases.map(\.fileExtension)).count, ImageFormat.allCases.count, "扩展名互不相同")

    tb.expectEqual(ImageQuality.allCases, [.low, .medium, .high], "质量三档：低 / 中 / 高")
    tb.expect(ImageQuality.low.compressionQuality < ImageQuality.medium.compressionQuality, "低质量压缩率低于中")
    tb.expect(ImageQuality.medium.compressionQuality < ImageQuality.high.compressionQuality, "中质量压缩率低于高")
    tb.expect(ImageQuality.allCases.allSatisfy { !$0.title.isEmpty }, "质量档位名字非空")
    tb.expectEqual(Set(ImageQuality.allCases.map(\.title)).count, ImageQuality.allCases.count, "质量档位名字互不相同")

    tb.expectEqual(VideoFormat.allCases, [.mp4, .hevc, .gif, .heics], "视频格式：MP4 (H.264) / MP4 (HEVC) / GIF / HEIC 动图")
    tb.expectEqual(VideoFormat.mp4.displayName, "MP4 (H.264)", "MP4 短名")
    tb.expectEqual(VideoFormat.mp4.fileExtension, "mp4", "MP4 扩展名")
    tb.expectEqual(VideoFormat.mp4.contentType, .mpeg4Movie, "MP4 UTType")
    tb.expectEqual(VideoFormat.hevc.displayName, "MP4 (HEVC)", "HEVC 短名")
    tb.expectEqual(VideoFormat.hevc.fileExtension, "mp4", "HEVC 复用 MP4 扩展名")
    tb.expectEqual(VideoFormat.hevc.contentType, .mpeg4Movie, "HEVC 也用 MP4 UTType")
    tb.expectEqual(VideoFormat.gif.displayName, "GIF", "GIF 短名")
    tb.expectEqual(VideoFormat.gif.fileExtension, "gif", "GIF 扩展名")
    tb.expectEqual(VideoFormat.gif.contentType, .gif, "GIF UTType")
    tb.expectEqual(VideoFormat.heics.displayName, "HEIC", "HEIC 动图短名")
    tb.expectEqual(VideoFormat.heics.fileExtension, "heics", "HEIC 动图扩展名")
    tb.expectEqual(VideoFormat.heics.contentType.identifier, "public.heics", "HEIC 动图 UTType")
    tb.expectEqual(Set(VideoFormat.allCases.map(\.displayName)).count, VideoFormat.allCases.count, "视频格式短名互不相同")
    tb.expectEqual(Set(VideoFormat.allCases.map(\.fileExtension)), Set(["mp4", "gif", "heics"]),
                   "视频格式扩展名：mp4（H.264 / HEVC 共用）/ gif / heics")
    tb.expect(VideoFormat.mp4.supportsAudio, "MP4 支持音频")
    tb.expect(VideoFormat.hevc.supportsAudio, "HEVC 支持音频")
    tb.expect(!VideoFormat.gif.supportsAudio, "GIF 不支持音频")
    tb.expect(!VideoFormat.heics.supportsAudio, "HEIC 动图不支持音频")
    tb.expect(!VideoFormat.mp4.supportsSamplingRate, "MP4 没有独立采样率配置")
    tb.expect(!VideoFormat.hevc.supportsSamplingRate, "HEVC 没有独立采样率配置")
    tb.expect(VideoFormat.gif.supportsSamplingRate, "GIF 支持采样率配置")
    tb.expect(VideoFormat.heics.supportsSamplingRate, "HEIC 动图支持采样率配置")
    tb.expect(VideoFormat.mp4.samplingRateHelpText == nil, "MP4 采样率说明为 nil")
    tb.expect(VideoFormat.hevc.samplingRateHelpText == nil, "HEVC 采样率说明为 nil")
    tb.expect(VideoFormat.heics.samplingRateHelpText?.isEmpty == false, "HEIC 动图采样率说明非空")

    tb.expectEqual(RecordingSaveBehavior.allCases, [.saveToDirectory, .copyToClipboard, .chooseSaveLocation],
                   "录屏保存行为三选")
    let behaviorTitles = RecordingSaveBehavior.allCases.map(\.title)
    let behaviorShortTitles = RecordingSaveBehavior.allCases.map(\.shortTitle)
    tb.expect(behaviorTitles.allSatisfy { !$0.isEmpty }, "录屏保存行为名字非空")
    tb.expectEqual(Set(behaviorTitles).count, 3, "录屏保存行为名字互不相同")
    tb.expectEqual(Set(behaviorShortTitles).count, 3, "录屏保存行为短名互不相同")

    // ============================================================
    // MARK: - 2) 国际化问号说明（中 / 英切换）
    // ============================================================

    L10n.language = .simplifiedChinese
    let zhFormatHelp = ImageFormat.allCases.map(\.helpText)
    let zhVideoHelp = VideoFormat.allCases.map(\.helpText)
    let zhGifSamplingHelp = VideoFormat.gif.samplingRateHelpText ?? ""
    L10n.language = .english
    let enFormatHelp = ImageFormat.allCases.map(\.helpText)
    let enVideoHelp = VideoFormat.allCases.map(\.helpText)
    let enGifSamplingHelp = VideoFormat.gif.samplingRateHelpText ?? ""

    tb.expect(zhFormatHelp.allSatisfy { !$0.isEmpty } && enFormatHelp.allSatisfy { !$0.isEmpty }, "每种图片格式都有中英文说明")
    for (index, format) in ImageFormat.allCases.enumerated() {
        tb.expect(zhFormatHelp[index].contains(format.displayName), "中文说明提到格式名 \(format.displayName)")
        tb.expect(enFormatHelp[index].contains(format.displayName), "英文说明提到格式名 \(format.displayName)")
        tb.expect(zhFormatHelp[index] != enFormatHelp[index], "\(format.displayName) 中英文说明不同")
    }
    tb.expectEqual(Set(zhFormatHelp).count, ImageFormat.allCases.count, "不同图片格式的中文说明各不相同")
    tb.expectEqual(Set(enFormatHelp).count, ImageFormat.allCases.count, "不同图片格式的英文说明各不相同")
    for (index, format) in VideoFormat.allCases.enumerated() {
        tb.expect(zhVideoHelp[index].contains(format.displayName), "中文说明提到格式名 \(format.displayName)")
        tb.expect(enVideoHelp[index].contains(format.displayName), "英文说明提到格式名 \(format.displayName)")
        tb.expect(zhVideoHelp[index] != enVideoHelp[index], "\(format.displayName) 中英文说明不同")
    }
    tb.expectEqual(Set(zhVideoHelp).count, VideoFormat.allCases.count, "不同视频格式的中文说明各不相同")
    tb.expectEqual(Set(enVideoHelp).count, VideoFormat.allCases.count, "不同视频格式的英文说明各不相同")
    L10n.language = .simplifiedChinese
    let gifHelpZh = VideoFormat.gif.helpText
    let samplingHelpZh = VideoFormat.gif.samplingRateHelpText ?? ""
    L10n.language = .english
    let gifHelpEn = VideoFormat.gif.helpText
    let samplingHelpEn = VideoFormat.gif.samplingRateHelpText ?? ""
    tb.expect(gifHelpZh.contains("声音") && gifHelpEn.contains("audio"), "GIF 说明写明不含声音")
    tb.expect(samplingHelpZh.contains("采样率") && samplingHelpEn.contains("sampling"), "GIF 采样率说明含采样率描述")
    tb.expect(!samplingHelpZh.isEmpty && !samplingHelpEn.isEmpty, "GIF 采样率有中英文说明")
    tb.expect(samplingHelpZh != samplingHelpEn, "GIF 采样率说明中英文不同")
    tb.expect(!zhGifSamplingHelp.isEmpty && !enGifSamplingHelp.isEmpty, "采样率说明中英文都非空")

    // 停止录屏确认框按默认保存行为 / 视频格式拼文案
    L10n.language = .simplifiedChinese
    tb.expect(RecordingStopConfirmation.message(behavior: .saveToDirectory, format: .gif).contains("GIF"),
              "中文：GIF 确认文案带 GIF")
    tb.expect(RecordingStopConfirmation.message(behavior: .copyToClipboard, format: .gif).contains("GIF"),
              "中文：GIF 剪贴板确认文案带 GIF")
    tb.expect(RecordingStopConfirmation.message(behavior: .saveToDirectory, format: .mp4).contains("默认目录"),
              "中文：直接存目录说明")
    tb.expect(RecordingStopConfirmation.message(behavior: .copyToClipboard, format: .mp4).contains("剪贴板"),
              "中文：复制到剪贴板说明")
    tb.expect(RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4).contains("保存面板"),
              "中文：自行选择保存路径说明")
    tb.expectEqual(RecordingStopConfirmation.message, RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4),
                   "默认确认文案保持旧行为（弹保存面板）")
    L10n.language = .english
    tb.expect(RecordingStopConfirmation.message(behavior: .saveToDirectory, format: .mp4).contains("default folder"),
              "英文：直接存目录说明")
    tb.expect(RecordingStopConfirmation.message(behavior: .copyToClipboard, format: .mp4).contains("clipboard"),
              "英文：复制到剪贴板说明")
    tb.expect(RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .mp4).contains("asked where to save"),
              "英文：自行选择保存路径说明")
    tb.expect(RecordingStopConfirmation.message(behavior: .chooseSaveLocation, format: .gif).contains("GIF"),
              "英文：GIF 确认文案带 GIF")
    L10n.language = .simplifiedChinese

    // ============================================================
    // MARK: - 3) 输出偏好快照：图片格式 / 质量（v1 向后兼容）
    // ============================================================

    let defaultPreferences = OutputPreferences.default
    tb.expectEqual(defaultPreferences.imageFormat, .png, "默认图片格式 PNG（保持旧行为）")
    tb.expectEqual(defaultPreferences.imageQuality, .high, "默认图片质量高")

    var formatPrefs = OutputPreferences.default
    formatPrefs.confirmAction = .saveToDirectory
    formatPrefs.imageFormat = .jpeg
    formatPrefs.imageQuality = .low
    if let data = OutputPreferencesStore.snapshotData(formatPrefs) {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            tb.expectEqual(json["version"] as? Int, 1, "仍写 v1 快照（新字段可选，老版本可读）")
            tb.expectEqual(json["confirmAction"] as? String, "saveToDirectory", "保存行为稳定字符串")
            tb.expectEqual(json["imageFormat"] as? String, "jpeg", "快照存图片格式稳定键")
            tb.expectEqual(json["imageQuality"] as? String, "low", "快照存质量稳定键")
        } else {
            tb.expect(false, "快照应是 JSON 对象")
        }
        tb.expectEqual(OutputPreferencesStore.preferences(from: data), formatPrefs, "格式 / 质量 / 保存行为往返一致")
    } else {
        tb.expect(false, "带图片格式的快照应能编码")
    }

    // 老快照（没有 imageFormat / imageQuality）→ 保持 PNG / 高质量
    let legacySnapshot = Data(#"{"version":1,"confirmAction":"copy","autoSaveEnabled":false}"#.utf8)
    let legacyPrefs = OutputPreferencesStore.preferences(from: legacySnapshot)
    tb.expectEqual(legacyPrefs.imageFormat, .png, "老快照没有格式 → PNG")
    tb.expectEqual(legacyPrefs.imageQuality, .high, "老快照没有质量 → 高质量")

    // 格式 / 质量字段不认 → 只回退对应字段，不动保存行为
    let unknownFormatSnapshot = Data(#"{"version":1,"confirmAction":"saveToDirectory","autoSaveEnabled":false,"imageFormat":"bmp","imageQuality":"ultra"}"#.utf8)
    let unknownLoaded = OutputPreferencesStore.preferences(from: unknownFormatSnapshot)
    tb.expectEqual(unknownLoaded.confirmAction, .saveToDirectory, "其它合法字段照常生效")
    tb.expectEqual(unknownLoaded.imageFormat, .png, "未知图片格式 → PNG")
    tb.expectEqual(unknownLoaded.imageQuality, .high, "未知质量 → 高质量")

    // ============================================================
    // MARK: - 4) ScreenshotOutput：多格式编码 / 质量 / 写文件 / 自动保存命名
    // ============================================================

    let noisy = oftMakeNoisyImage(width: 64, height: 64)
    var encodedSizes: [ImageFormat: Int] = [:]
    for format in ImageFormat.allCases {
        guard let data = ScreenshotOutput.encode(noisy, format: format, quality: .high) else {
            tb.expect(false, "\(format.displayName) 应能编码出数据")
            continue
        }
        encodedSizes[format] = data.count
        tb.expect(!data.isEmpty, "\(format.displayName) 编码数据非空")
        if let decoded = oftDecode(data) {
            tb.expectEqual(decoded.width, 64, "\(format.displayName) 解码宽度一致")
            tb.expectEqual(decoded.height, 64, "\(format.displayName) 解码高度一致")
        } else {
            tb.expect(false, "\(format.displayName) 编码结果应能被 ImageIO 解码")
        }
        switch format {
        case .png:
            tb.expect(Array(data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "PNG 魔数正确")
        case .jpeg:
            tb.expect(Array(data.prefix(2)) == [0xFF, 0xD8], "JPEG 魔数正确")
        case .tiff:
            let prefix = Array(data.prefix(2))
            tb.expect(prefix == [0x49, 0x49] || prefix == [0x4D, 0x4D], "TIFF 魔数正确")
        case .heic:
            tb.expect(oftContainsBytes(Data(data.prefix(16)), Array("ftyp".utf8)), "HEIC 容器带 ftyp 标识")
        }
    }

    if let jpegLow = ScreenshotOutput.encode(noisy, format: .jpeg, quality: .low),
       let jpegHigh = ScreenshotOutput.encode(noisy, format: .jpeg, quality: .high) {
        tb.expect(jpegLow.count < jpegHigh.count,
                  "JPEG 低质量体积小于高质量（\(jpegLow.count) < \(jpegHigh.count)）")
    } else {
        tb.expect(false, "JPEG 低 / 高质量都应能编码")
    }
    if let heicLow = ScreenshotOutput.encode(noisy, format: .heic, quality: .low),
       let heicHigh = ScreenshotOutput.encode(noisy, format: .heic, quality: .high) {
        tb.expect(heicLow.count <= heicHigh.count,
                  "HEIC 低质量体积不应大于高质量（\(heicLow.count) ≤ \(heicHigh.count)）")
    } else {
        tb.expect(false, "HEIC 低 / 高质量都应能编码")
    }

    // 默认文件名扩展名跟随格式
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    let utc = TimeZone(identifier: "UTC")!
    for format in ImageFormat.allCases {
        let name = ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc, format: format)
        tb.expect(name.hasPrefix("tShot "), "\(format.displayName) 文件名用 tShot 前缀")
        tb.expect(name.hasSuffix(".\(format.fileExtension)"), "\(format.displayName) 文件名扩展名 .\(format.fileExtension)")
    }
    tb.expectEqual(ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc), ScreenshotOutput.defaultSaveName(date: fixedDate, timeZone: utc, format: .png),
                   "不传 format 默认仍是 PNG")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tShot-output-format-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let jpegURL = root.appendingPathComponent("manual.jpg")
        try ScreenshotOutput.write(noisy, to: jpegURL, format: .jpeg, quality: .medium)
        let written = try Data(contentsOf: jpegURL)
        tb.expect(Array(written.prefix(2)) == [0xFF, 0xD8], "write(format: .jpeg) 写出的是 JPEG")

        let first = try ScreenshotOutput.autoSave(noisy, in: root, format: .jpeg, quality: .low,
                                                  date: fixedDate, timeZone: utc)
        tb.expect(first.lastPathComponent.hasSuffix(".jpg"), "自动保存按 JPEG 扩展名 .jpg（实际 \(first.lastPathComponent)）")
        tb.expect(oftDecode(try Data(contentsOf: first)) != nil, "自动保存的 JPEG 能解码")
        let second = try ScreenshotOutput.autoSave(noisy, in: root, format: .jpeg, quality: .low,
                                                   date: fixedDate, timeZone: utc)
        tb.expect(second.lastPathComponent.contains("-2.jpg"), "JPEG 重名也自动加 -2 后缀（实际 \(second.lastPathComponent)）")
    } catch {
        tb.expect(false, "按格式写文件 / 自动保存不应抛错：\(error)")
    }

    // ============================================================
    // MARK: - 5) RecordingOutputPreferencesStore：默认 / 往返 / 损坏回退
    // ============================================================

    tb.expectEqual(RecordingOutputPreferencesStore.currentSnapshotVersion, 1, "录屏输出快照版本 = 1")
    let suiteName = "tShot.tests.recordingOutputPreferences"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let defaultsValue = RecordingOutputPreferencesStore.load(defaults: defaults)
    tb.expectEqual(defaultsValue, RecordingOutputPreferences.default, "没配过 → 默认录屏输出偏好")
    tb.expectEqual(defaultsValue.saveBehavior, .chooseSaveLocation, "默认保存行为沿用旧行为：保存面板")
    tb.expectEqual(defaultsValue.videoFormat, .mp4, "默认视频格式 MP4")
    tb.expectEqual(defaultsValue.gifSampleRate, 15, "默认 GIF 采样率 15 fps")
    tb.expectEqual(defaultsValue.formatSummary, "MP4 (H.264)", "默认诊断格式摘要 MP4 (H.264)")
    tb.expect(RecordingOutputPreferencesStore.isUsingDefaultDirectory(defaultsValue), "没配目录 → 默认目录")

    var recordingPrefs = RecordingOutputPreferences.default
    recordingPrefs.saveBehavior = .saveToDirectory
    recordingPrefs.directoryPath = "/tmp/tShotRecordings"
    recordingPrefs.directoryBookmark = Data([4, 3, 2, 1])
    recordingPrefs.videoFormat = .gif
    recordingPrefs.gifSampleRate = 20
    RecordingOutputPreferencesStore.save(recordingPrefs, defaults: defaults)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), recordingPrefs, "录屏输出偏好往返一致（GIF + 采样率）")
    tb.expectEqual(recordingPrefs.formatSummary, "GIF 20 fps", "GIF 诊断格式摘要带采样率")
    tb.expect(!RecordingOutputPreferencesStore.isUsingDefaultDirectory(recordingPrefs), "配过目录 → 不是默认目录")

    if let raw = defaults.data(forKey: RecordingOutputPreferencesStore.defaultPersistenceKey),
       let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        tb.expectEqual(json["version"] as? Int, 1, "录屏输出快照带 version = 1")
        tb.expectEqual(json["saveBehavior"] as? String, "saveToDirectory", "快照存保存行为稳定串")
        tb.expectEqual(json["videoFormat"] as? String, "gif", "快照存视频格式稳定串")
        tb.expectEqual(json["gifSampleRate"] as? Int, 20, "快照存 GIF 采样率")
    } else {
        tb.expect(false, "录屏输出写入的应是 JSON Data 快照")
    }

    // 老快照（没有 videoFormat / gifSampleRate）→ 保持 MP4 + 15 fps
    let legacyRecordingSnapshot = Data(#"{"version":1,"saveBehavior":"copyToClipboard"}"#.utf8)
    let legacyRecording = RecordingOutputPreferencesStore.preferences(from: legacyRecordingSnapshot)
    tb.expectEqual(legacyRecording.videoFormat, .mp4, "老录屏快照没有视频格式 → MP4")
    tb.expectEqual(legacyRecording.gifSampleRate, 15, "老录屏快照没有采样率 → 15 fps")
    // 有 GIF 但没有采样率 → 15 fps；采样率超范围 / 非标准值 → 归一化保留
    let gifNoRateRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"gif"}"#.utf8))
    tb.expectEqual(gifNoRateRecording.videoFormat, .gif, "只有 videoFormat=gif 也能读")
    tb.expectEqual(gifNoRateRecording.gifSampleRate, 15, "GIF 快照没有采样率 → 15 fps")
    let highRateRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"gif","gifSampleRate":99}"#.utf8))
    tb.expectEqual(highRateRecording.gifSampleRate, 30, "采样率 99 → 归一化上限 30")
    tb.expectEqual(highRateRecording.formatSummary, "GIF 30 fps", "归一化后的格式摘要")
    let lowRateRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"gif","gifSampleRate":0}"#.utf8))
    tb.expectEqual(lowRateRecording.gifSampleRate, 1, "采样率 0 → 归一化下限 1")
    let customRateRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"gif","gifSampleRate":12}"#.utf8))
    tb.expectEqual(customRateRecording.gifSampleRate, 12, "快照里的非标准采样率 12 保留")
    var summaryPrefs = RecordingOutputPreferences.default
    summaryPrefs.videoFormat = .gif
    summaryPrefs.gifSampleRate = 99
    tb.expectEqual(summaryPrefs.formatSummary, "GIF 30 fps", "formatSummary 对采样率归一化")
    summaryPrefs.videoFormat = .heics
    summaryPrefs.gifSampleRate = 15
    tb.expectEqual(summaryPrefs.formatSummary, "\(VideoFormat.heics.displayName) 10 fps",
                   "HEIC 动图 formatSummary 采样率上限 10 fps")
    var hevcPrefs = RecordingOutputPreferences.default
    hevcPrefs.videoFormat = .hevc
    tb.expectEqual(hevcPrefs.formatSummary, "MP4 (HEVC)", "HEVC 诊断格式摘要不带采样率")
    let heicsRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"heics","gifSampleRate":20}"#.utf8))
    tb.expectEqual(heicsRecording.videoFormat, .heics, "快照能读视频格式 heics")
    tb.expectEqual(heicsRecording.gifSampleRate, 20, "快照保留原始采样率 20（HEIC 用的时候再归一化）")
    let hevcRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"chooseSaveLocation","videoFormat":"hevc"}"#.utf8))
    tb.expectEqual(hevcRecording.videoFormat, .hevc, "快照能读视频格式 hevc")

    let customKey = "tShot.tests.recordingOutputPreferences.custom"
    RecordingOutputPreferencesStore.save(recordingPrefs, defaults: defaults, key: customKey)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults, key: customKey), recordingPrefs, "自定义 key 能往返")
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults, key: "tShot.tests.recordingOutput.missing"),
                   RecordingOutputPreferences.default, "缺 key → 默认值")

    // 损坏 / 非 Data / 未来版本 → 回退默认
    defaults.set(Data("not json".utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "损坏快照 → 默认")
    defaults.set("oops", forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "非 Data 类型 → 默认")
    defaults.set(Data(#"{"version":99,"saveBehavior":"copyToClipboard"}"#.utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "未来版本 → 默认")
    defaults.set(Data(#"{"version":1,"saveBehavior":"teleport","videoFormat":"avi"}"#.utf8), forKey: RecordingOutputPreferencesStore.defaultPersistenceKey)
    let unknownRecording = RecordingOutputPreferencesStore.load(defaults: defaults)
    tb.expectEqual(unknownRecording.saveBehavior, .chooseSaveLocation, "未知保存行为 → 回退保存面板")
    tb.expectEqual(unknownRecording.videoFormat, .mp4, "未知视频格式 → 回退 MP4")
    let blankPathRecording = RecordingOutputPreferencesStore.preferences(
        from: Data(#"{"version":1,"saveBehavior":"saveToDirectory","directoryPath":"   "}"#.utf8))
    tb.expect(blankPathRecording.directoryPath == nil, "空白目录路径当没设过")
    RecordingOutputPreferencesStore.clearPersistence(defaults: defaults)
    tb.expectEqual(RecordingOutputPreferencesStore.load(defaults: defaults), .default, "清除后 → 默认值")

    // 目录解析
    let desktop = OutputPreferencesStore.defaultAutoSaveDirectory(environment: [:])
    var recordingDir = RecordingOutputPreferences.default
    recordingDir.directoryPath = "/tmp/tShotRecordings"
    tb.expectEqual(RecordingOutputPreferencesStore.resolvedDirectory(recordingDir, environment: [:]).path,
                   "/tmp/tShotRecordings", "配了目录 → 用配置路径")
    tb.expectEqual(RecordingOutputPreferencesStore.displayPath(recordingDir), "/tmp/tShotRecordings", "展示路径一致")
    tb.expectEqual(RecordingOutputPreferencesStore.resolvedDirectory(.default, environment: [:]).path,
                   desktop.path, "没配目录 → 默认目录")
    var recordingTilde = RecordingOutputPreferences.default
    recordingTilde.directoryPath = "~/Movies/tShot"
    tb.expect(RecordingOutputPreferencesStore.resolvedDirectory(recordingTilde).path.hasSuffix("/Movies/tShot"),
              "录屏目录也支持 ~ 简写")
    var recordingBookmarkOnly = RecordingOutputPreferences.default
    recordingBookmarkOnly.directoryBookmark = Data([9])
    tb.expect(!RecordingOutputPreferencesStore.isUsingDefaultDirectory(recordingBookmarkOnly),
              "只设 bookmark 也不算默认目录")

    // ============================================================
    // MARK: - 6) GIF 采样率 / 默认文件名 / RecordingOutput 保存与剪贴板
    // ============================================================

    // GIF 采样率归一化 / 下拉选项 / 帧延迟量化
    tb.expectEqual(RecordingGeometry.minGIFSampleRate, 1, "GIF 采样率下限 1")
    tb.expectEqual(RecordingGeometry.maxGIFSampleRate, 30, "GIF 采样率上限 30")
    tb.expectEqual(RecordingGeometry.defaultGIFSampleRate, 15, "GIF 默认采样率 15")
    tb.expectEqual(RecordingGeometry.selectableGIFSampleRates, [5, 10, 15, 20, 30], "GIF 采样率档位")
    tb.expectEqual(RecordingGeometry.normalizedGIFSampleRate(0), 1, "GIF 采样率 0 → 1")
    tb.expectEqual(RecordingGeometry.normalizedGIFSampleRate(-5), 1, "GIF 采样率负数 → 1")
    tb.expectEqual(RecordingGeometry.normalizedGIFSampleRate(15), 15, "GIF 采样率 15 不变")
    tb.expectEqual(RecordingGeometry.normalizedGIFSampleRate(30), 30, "GIF 采样率 30 不变")
    tb.expectEqual(RecordingGeometry.normalizedGIFSampleRate(99), 30, "GIF 采样率 99 → 30")
    tb.expectEqual(RecordingGeometry.gifSampleRateOptions(), [5, 10, 15, 20, 30], "默认采样率下拉选项")
    tb.expectEqual(RecordingGeometry.gifSampleRateOptions(current: 15), [5, 10, 15, 20, 30], "当前值在档位里不重复")
    tb.expectEqual(RecordingGeometry.gifSampleRateOptions(current: 12), [5, 10, 12, 15, 20, 30], "非标准当前值补进下拉选项")
    tb.expectEqual(RecordingGeometry.gifSampleRateOptions(current: 99), [5, 10, 15, 20, 30], "越界当前值归一化后不重复")
    tb.expectClose(RecordingGeometry.gifFrameDelay(forFrameIndex: 0, sampleRate: 10), 0.1, "10 fps 第 0 帧延迟 0.1s")
    tb.expectClose(RecordingGeometry.gifFrameDelay(forFrameIndex: 3, sampleRate: 10), 0.1, "10 fps 第 3 帧延迟 0.1s")
    let fifteenFPSDelays = (0..<15).map { RecordingGeometry.gifFrameDelay(forFrameIndex: $0, sampleRate: 15) }
    tb.expectClose(fifteenFPSDelays.reduce(0, +), 1.0, "15 fps 前 15 帧累计延迟正好 1 秒（不漂移）", tolerance: 1e-9)
    tb.expect(fifteenFPSDelays.allSatisfy { $0 == 0.06 || $0 == 0.07 }, "15 fps 帧延迟量化到 0.06/0.07 秒")
    let thirtyFPSDelays = (0..<30).map { RecordingGeometry.gifFrameDelay(forFrameIndex: $0, sampleRate: 99) }
    tb.expectClose(thirtyFPSDelays.reduce(0, +), 1.0, "采样率越界归一化到 30 fps 后 30 帧累计 1 秒", tolerance: 1e-9)
    tb.expect(thirtyFPSDelays.allSatisfy { $0 == 0.03 || $0 == 0.04 }, "30 fps 帧延迟量化到 0.03/0.04 秒")
    tb.expectClose(RecordingGeometry.gifFrameDelay(forFrameIndex: 0, sampleRate: 1), 1.0, "1 fps 帧延迟 1 秒")
    tb.expect(RecordingGeometry.gifFrameDelay(forFrameIndex: 0, sampleRate: 30) >= 0.01, "GIF 帧延迟至少 0.01 秒")

    // HEIC 动图采样率：1...10（HEIF 序列每帧最短 0.1 秒）
    tb.expectEqual(RecordingGeometry.maxHEICSSampleRate, 10, "HEIC 动图采样率上限 10")
    tb.expectEqual(RecordingGeometry.defaultHEICSSampleRate, 10, "HEIC 动图默认采样率 10")
    tb.expectEqual(RecordingGeometry.selectableHEICSSampleRates, [5, 10], "HEIC 动图采样率档位")
    tb.expectEqual(RecordingGeometry.normalizedSampleRate(15, format: .heics), 10, "HEIC 动图 15 fps → 10 fps")
    tb.expectEqual(RecordingGeometry.normalizedSampleRate(0, format: .heics), 1, "HEIC 动图 0 fps → 1 fps")
    tb.expectEqual(RecordingGeometry.normalizedSampleRate(7, format: .gif), 7, "GIF 7 fps 不变")
    tb.expectEqual(RecordingGeometry.normalizedSampleRate(60, format: .mp4), 60, "MP4 不走动图归一化（原样返回）")
    tb.expectEqual(RecordingGeometry.sampleRateOptions(format: .heics), [5, 10], "HEIC 动图采样率下拉档位")
    tb.expectEqual(RecordingGeometry.sampleRateOptions(format: .heics, current: 7), [5, 7, 10], "非标准 7 fps 补进 HEIC 下拉")
    tb.expectEqual(RecordingGeometry.sampleRateOptions(format: .heics, current: 30), [5, 10], "HEIC 当前 30 fps 归一到 10 已在档位里")
    tb.expectEqual(RecordingGeometry.sampleRateOptions(format: .gif), [5, 10, 15, 20, 30], "GIF 采样率下拉档位不变")
    tb.expectEqual(RecordingGeometry.normalizedSampleRate(24, format: .heics), 10, "ScreenRecorder 传给 HEIC 写入器的采样率最高 10")

    tb.expectEqual(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .mp4),
                   RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc),
                   "传默认格式与旧调用一致")
    tb.expect(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .mp4).hasSuffix(".mp4"),
              "视频默认文件名以 .mp4 结尾")
    tb.expect(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .gif).hasSuffix(".gif"),
              "GIF 默认文件名以 .gif 结尾")
    tb.expectEqual(RecordingGeometry.defaultOutputURL(date: fixedDate, timeZone: utc, directory: URL(fileURLWithPath: "/tmp/rec"), format: .gif).path,
                   "/tmp/rec/\(RecordingGeometry.defaultOutputFileName(date: fixedDate, timeZone: utc, format: .gif))",
                   "GIF 默认输出路径按 .gif 命名")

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
        tb.expectEqual(saved.lastPathComponent, expectedName, "直接保存用默认文件名")
        tb.expect(!fm.fileExists(atPath: source.path), "直接保存后临时文件被移走")
        tb.expectEqual(try Data(contentsOf: saved), payload, "保存后的文件内容不变")

        let source2 = recordingRoot.appendingPathComponent("source2.tmp")
        try payload.write(to: source2)
        let saved2 = try RecordingOutput.save(source2, to: outDir, format: .mp4, date: fixedDate, timeZone: utc)
        tb.expect(saved2.lastPathComponent.contains("-2.mp4"), "重名自动 -2 后缀（实际 \(saved2.lastPathComponent)）")

        // GIF 直接保存：文件名 / 扩展名跟随格式
        let gifSource = recordingRoot.appendingPathComponent("gif-source.tmp")
        try payload.write(to: gifSource)
        let savedGif = try RecordingOutput.save(gifSource, to: outDir, format: .gif, date: fixedDate, timeZone: utc)
        tb.expect(savedGif.lastPathComponent.hasSuffix(".gif"), "GIF 保存扩展名 .gif（实际 \(savedGif.lastPathComponent)）")
        tb.expectEqual(try Data(contentsOf: savedGif), payload, "GIF 保存后内容不变")
        let gifSource2 = recordingRoot.appendingPathComponent("gif-source2.tmp")
        try payload.write(to: gifSource2)
        let savedGif2 = try RecordingOutput.save(gifSource2, to: outDir, format: .gif, date: fixedDate, timeZone: utc)
        tb.expect(savedGif2.lastPathComponent.contains("-2.gif"), "GIF 重名自动 -2 后缀（实际 \(savedGif2.lastPathComponent)）")

        // install（落盘 helper）：目标已存在必须原子替换，不能「先删目标再 move」——
        // 后者在 move 失败（磁盘满 / 外置卷拔出 / 权限不足）时会把用户已有文件和唯一录像一起毁掉
        let replaceDir = recordingRoot.appendingPathComponent("replace", isDirectory: true)
        try fm.createDirectory(at: replaceDir, withIntermediateDirectories: true)
        let existing = replaceDir.appendingPathComponent("existing.mp4")
        try Data([0xAA, 0xBB, 0xCC]).write(to: existing)
        let replaceSource = recordingRoot.appendingPathComponent("replace-source.tmp")
        try payload.write(to: replaceSource)
        try RecordingOutput.install(replaceSource, at: existing)
        tb.expectEqual(try Data(contentsOf: existing), payload, "install 覆盖已存在目标：内容换成源文件")
        tb.expect(!fm.fileExists(atPath: replaceSource.path), "install 覆盖成功后源临时文件被移动")
        tb.expectEqual(try fm.contentsOfDirectory(atPath: replaceDir.path).sorted(), ["existing.mp4"],
                       "install 原子替换不在目标目录留临时文件")

        // .tshot-replace-* 暂存文件权限 0600：在 replaceItem 回调里检查真实 staging 文件
        let stagingPermDir = recordingRoot.appendingPathComponent("staging-perm", isDirectory: true)
        try fm.createDirectory(at: stagingPermDir, withIntermediateDirectories: true)
        let stagingPermTarget = stagingPermDir.appendingPathComponent("target.mp4")
        try Data([0xCC]).write(to: stagingPermTarget)
        let stagingPermSource = recordingRoot.appendingPathComponent("staging-perm-source.tmp")
        try payload.write(to: stagingPermSource)
        var observedStagingPerm: Int?
        let inspectStaging: (URL, URL) throws -> URL? = { destination, staged in
            let attrs = try fm.attributesOfItem(atPath: staged.path)
            observedStagingPerm = (attrs[.posixPermissions] as? NSNumber)?.intValue
            return try fm.replaceItemAt(destination, withItemAt: staged)
        }
        try RecordingOutput.install(stagingPermSource, at: stagingPermTarget,
                                    replaceItem: inspectStaging)
        tb.expectEqual(observedStagingPerm ?? -1, 0o600,
                       ".tshot-replace-* 暂存文件创建为 0600")
        tb.expectEqual(try Data(contentsOf: stagingPermTarget), payload,
                       "检查权限后替换仍写入源内容")

        let fresh = replaceDir.appendingPathComponent("fresh.mp4")
        let freshSource = recordingRoot.appendingPathComponent("fresh-source.tmp")
        try payload.write(to: freshSource)
        try RecordingOutput.install(freshSource, at: fresh)
        tb.expectEqual(try Data(contentsOf: fresh), payload, "install 目标不存在：直接 move 落盘")
        tb.expect(!fm.fileExists(atPath: freshSource.path), "install 直接 move 后源临时文件被移走")

        // 落盘失败（目标父目录不存在）：抛 writeFailed，源录像必须还在
        let orphanSource = recordingRoot.appendingPathComponent("orphan-source.tmp")
        try payload.write(to: orphanSource)
        do {
            try RecordingOutput.install(orphanSource, at: recordingRoot.appendingPathComponent("no-such-dir/x.mp4"))
            tb.expect(false, "目标父目录不存在时 install 应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "install 失败抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "install 应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "install 应抛 OutputError，实际 \(type(of: error))")
        }
        tb.expectEqual(try Data(contentsOf: orphanSource), payload, "install 失败后源录像内容不变（唯一成品保留）")

        // moveItem 被注入失败：目标已有文件保持原样、源录像原封不动、全过程不 delete 任何文件
        let stubManager = OFTFailingFileManager()
        let stubSource = recordingRoot.appendingPathComponent("stub-source.tmp")
        try payload.write(to: stubSource)
        stubManager.failMove = true
        do {
            try RecordingOutput.install(stubSource, at: existing, fileManager: stubManager)
            tb.expect(false, "moveItem 失败时 install 应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "moveItem 失败抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "应抛 OutputError，实际 \(type(of: error))")
        }
        tb.expectEqual(try Data(contentsOf: existing), payload, "moveItem 失败时目标已有文件不被删改")
        tb.expectEqual(try Data(contentsOf: stubSource), payload, "moveItem 失败时源录像原封不动")
        tb.expect(stubManager.removes.isEmpty, "install 失败路径不调用 removeItem（实际 \(stubManager.removes.count) 次）")

        // 成功覆盖路径同样一次 removeItem 都不调用（「先删目标再 move」的回归护栏）
        stubManager.failMove = false
        stubManager.removes.removeAll()
        let stubSource2 = recordingRoot.appendingPathComponent("stub-source2.tmp")
        try Data([0x11, 0x22]).write(to: stubSource2)
        do {
            try RecordingOutput.install(stubSource2, at: existing, fileManager: stubManager)
            tb.expect(stubManager.removes.isEmpty, "install 成功覆盖也不调用 removeItem（实际 \(stubManager.removes.count) 次）")
            tb.expectEqual(try Data(contentsOf: existing), Data([0x11, 0x22]), "install 成功后目标内容为源内容")
        } catch {
            tb.expect(false, "install 覆盖已存在目标不应抛错：\(error)")
        }

        // replaceItemAt 失败（目标已存在）：源已先搬到目标目录隐藏暂存名；失败后必须搬回源路径，
        // 保证调用方提示「临时文件保留在 result.url」属实，且目标目录不留隐藏暂存文件
        let replaceFailManager = OFTFailingFileManager()
        let failingReplace: (URL, URL) throws -> URL? = { _, _ in
            throw NSError(domain: "tShotTest", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "injected replace failure"])
        }
        let replaceFailSource = recordingRoot.appendingPathComponent("replace-fail-source.tmp")
        try payload.write(to: replaceFailSource)
        let existingBeforeReplaceFail = try Data(contentsOf: existing)
        do {
            try RecordingOutput.install(replaceFailSource, at: existing, fileManager: replaceFailManager,
                                        replaceItem: failingReplace)
            tb.expect(false, "replaceItemAt 失败时 install 应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "replaceItemAt 失败抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "replaceItemAt 失败应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "replaceItemAt 失败应抛 OutputError，实际 \(type(of: error))")
        }
        tb.expect(fm.fileExists(atPath: replaceFailSource.path), "replaceItemAt 失败后源临时录像回到提示路径（result.url）")
        tb.expectEqual(try Data(contentsOf: replaceFailSource), payload, "replaceItemAt 失败后提示路径上的录像内容完整")
        tb.expectEqual(try Data(contentsOf: existing), existingBeforeReplaceFail, "replaceItemAt 失败时目标已有文件保持原样")
        tb.expectEqual(try fm.contentsOfDirectory(atPath: replaceDir.path).filter { $0.hasPrefix(".tshot-replace-") }.count, 0,
                       "replaceItemAt 失败后目标目录不留隐藏暂存文件")

        // 搬回源路径也失败：错误信息必须给出真实保留路径（隐藏暂存文件仍存在）
        let restoreFailManager = OFTFailingFileManager()
        restoreFailManager.failRestoreMove = true
        let restoreFailSource = recordingRoot.appendingPathComponent("restore-fail-source.tmp")
        try payload.write(to: restoreFailSource)
        var restoreFailMessage = ""
        do {
            try RecordingOutput.install(restoreFailSource, at: existing, fileManager: restoreFailManager,
                                        replaceItem: failingReplace)
            tb.expect(false, "replaceItemAt + 搬回都失败时 install 应抛错")
        } catch {
            restoreFailMessage = error.localizedDescription
        }
        let stagingFiles = try fm.contentsOfDirectory(atPath: replaceDir.path).filter { $0.hasPrefix(".tshot-replace-") }
        tb.expectEqual(stagingFiles.count, 1, "搬回失败时隐藏暂存文件仍在目标目录")
        if let stagingName = stagingFiles.first {
            tb.expect(restoreFailMessage.contains(stagingName), "搬回失败时错误信息给出真实保留路径")
            tb.expect(fm.fileExists(atPath: replaceDir.appendingPathComponent(stagingName).path),
                      "错误信息给出的隐藏暂存路径上能找回唯一录像")
        } else {
            tb.expect(false, "应找到隐藏暂存文件")
        }
        tb.expect(!fm.fileExists(atPath: restoreFailSource.path), "搬回失败时源路径不再有文件（真实路径在错误信息里）")
        // 清掉该测试留下的隐藏暂存，避免影响后续目录断言
        for name in stagingFiles {
            try? fm.removeItem(at: replaceDir.appendingPathComponent(name))
        }

        // 启动清理：只删旧的 tShot-recording-* / tShot-trim-* 普通文件，保留最近 / 非本前缀 / 目录
        let cleanDir = recordingRoot.appendingPathComponent("cleanup", isDirectory: true)
        try fm.createDirectory(at: cleanDir, withIntermediateDirectories: true)
        let cleanupNow = Date(timeIntervalSince1970: 1_700_500_000)
        let cleanupOld = cleanupNow.addingTimeInterval(-7200)
        let cleanupRecent = cleanupNow.addingTimeInterval(-60)
        func cleanFixture(_ name: String, old: Bool, directory: Bool = false) -> URL {
            let url = cleanDir.appendingPathComponent(name)
            if directory {
                try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try? Data([1]).write(to: url)
            }
            try? fm.setAttributes([.modificationDate: old ? cleanupOld : cleanupRecent],
                                  ofItemAtPath: url.path)
            return url
        }
        let oldRecording = cleanFixture("tShot-recording-old.mp4", old: true)
        let oldTrim = cleanFixture("tShot-trim-old.mp4", old: true)
        let recentRecording = cleanFixture("tShot-recording-new.mp4", old: false)
        let unrelatedTemp = cleanFixture("other.mp4", old: true)
        let directoryTemp = cleanFixture("tShot-recording-dir", old: true, directory: true)
        let removedCleanup = RecordingOutput.cleanupStaleTemporaryFiles(in: cleanDir,
                                                                        olderThan: 3600,
                                                                        now: cleanupNow)
        tb.expectEqual(removedCleanup, 2, "启动清理删除 2 个过期录屏 / 裁剪临时文件")
        tb.expect(!fm.fileExists(atPath: oldRecording.path), "过期 tShot-recording-* 被清理")
        tb.expect(!fm.fileExists(atPath: oldTrim.path), "过期 tShot-trim-* 被清理")
        tb.expect(fm.fileExists(atPath: recentRecording.path), "最近 tShot-recording-* 保留")
        tb.expect(fm.fileExists(atPath: unrelatedTemp.path), "非录屏前缀文件不动")
        tb.expect(fm.fileExists(atPath: directoryTemp.path), "同名目录不删（只清普通文件）")

        let badDir = URL(fileURLWithPath: "/dev/null/nope")
        let source3 = recordingRoot.appendingPathComponent("source3.tmp")
        try payload.write(to: source3)
        do {
            _ = try RecordingOutput.save(source3, to: badDir, format: .mp4)
            tb.expect(false, "非法目录应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "非法目录抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "应抛 OutputError，实际 \(type(of: error))")
        }

        // 剪贴板写入：按格式 UTType + 通用 movie 兜底
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try RecordingOutput.copyToPasteboard(saved, format: .mp4, pasteboard: pasteboard)
        tb.expectEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier)), payload,
                       "剪贴板写入 MP4 数据")
        tb.expectEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.movie.identifier)), payload,
                       "剪贴板同时写通用 movie 类型")

        // GIF 剪贴板：只写 GIF 类型，不写 public.movie 兜底
        try RecordingOutput.copyToPasteboard(savedGif, format: .gif, pasteboard: pasteboard)
        tb.expectEqual(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.gif.identifier)), payload,
                       "剪贴板写入 GIF 数据")
        tb.expect(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.movie.identifier)) == nil,
                  "GIF 剪贴板不写通用 movie 类型")

        // 源文件不存在 → readFailed
        do {
            try RecordingOutput.copyToPasteboard(recordingRoot.appendingPathComponent("missing.mp4"), format: .mp4, pasteboard: pasteboard)
            tb.expect(false, "缺文件复制剪贴板应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .readFailed = error {
                tb.expect(true, "缺文件抛 OutputError.readFailed")
            } else {
                tb.expect(false, "应抛 readFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "应抛 OutputError，实际 \(type(of: error))")
        }

        // 剪贴板类型表：视频容器（MP4）写格式类型 + public.movie 兜底；GIF 只写 GIF
        tb.expectEqual(RecordingOutput.pasteboardTypes(for: .mp4),
                       [NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier),
                        NSPasteboard.PasteboardType(UTType.movie.identifier)],
                       "MP4 剪贴板类型 = mpeg4Movie + movie")
        tb.expectEqual(RecordingOutput.pasteboardTypes(for: .gif),
                       [NSPasteboard.PasteboardType(UTType.gif.identifier)],
                       "GIF 剪贴板只写 GIF 类型")

        // clearContents 失败（返回 0）必须抛 writeFailed，不能静默当成功
        do {
            try RecordingOutput.writeToPasteboard(payload, types: [.png], pasteboard: pasteboard,
                                                  clear: { 0 }, write: { _, _ in true })
            tb.expect(false, "清空剪贴板失败应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "清空剪贴板失败抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "清空剪贴板失败应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "清空剪贴板失败应抛 OutputError，实际 \(type(of: error))")
        }

        // setData 返回 false：第一种类型失败即抛错，不继续写后续类型
        var failedWriteCalls = 0
        do {
            try RecordingOutput.writeToPasteboard(payload, types: RecordingOutput.pasteboardTypes(for: .mp4),
                                                  pasteboard: pasteboard, clear: { 1 },
                                                  write: { _, _ in
                                                      failedWriteCalls += 1
                                                      return false
                                                  })
            tb.expect(false, "setData 返回 false 应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "setData 返回 false 抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "setData 返回 false 应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "setData 返回 false 应抛 OutputError，实际 \(type(of: error))")
        }
        tb.expectEqual(failedWriteCalls, 1, "第一种类型写入失败就抛错（不继续写后续类型）")

        // 第二种类型（public.movie 兜底）写失败同样抛错
        var partialWriteCalls = 0
        do {
            try RecordingOutput.writeToPasteboard(payload, types: RecordingOutput.pasteboardTypes(for: .mp4),
                                                  pasteboard: pasteboard, clear: { 1 },
                                                  write: { _, _ in
                                                      partialWriteCalls += 1
                                                      return partialWriteCalls == 1
                                                  })
            tb.expect(false, "第二种类型写入失败应抛错")
        } catch let error as RecordingOutput.OutputError {
            if case .writeFailed = error {
                tb.expect(true, "第二种类型写失败抛 OutputError.writeFailed")
            } else {
                tb.expect(false, "第二种类型写失败应抛 writeFailed，实际 \(error)")
            }
        } catch {
            tb.expect(false, "第二种类型写失败应抛 OutputError，实际 \(type(of: error))")
        }
        tb.expectEqual(partialWriteCalls, 2, "第一种成功后继续写第二种类型")

        // writeToPasteboard 正常路径：真实 pasteboard 写入数据
        let writingPasteboard = NSPasteboard.withUniqueName()
        defer { writingPasteboard.releaseGlobally() }
        try RecordingOutput.writeToPasteboard(payload, types: RecordingOutput.pasteboardTypes(for: .mp4),
                                              pasteboard: writingPasteboard)
        tb.expectEqual(writingPasteboard.data(forType: NSPasteboard.PasteboardType(UTType.mpeg4Movie.identifier)), payload,
                       "writeToPasteboard 写入格式类型数据")
        tb.expectEqual(writingPasteboard.data(forType: NSPasteboard.PasteboardType(UTType.movie.identifier)), payload,
                       "writeToPasteboard 写入 movie 兜底类型数据")
    } catch {
        tb.expect(false, "RecordingOutput 保存 / 剪贴板测试不应抛错：\(error)")
    }

    // ============================================================
    // MARK: - 7) 通知 / 诊断信息
    // ============================================================

    let directNotice = OutputNotice.make(action: .saveToDirectory, pixelWidth: 10, pixelHeight: 20,
                                         savedFileName: "tShot x.jpg")
    tb.expectEqual(directNotice.title, L10n.t("已保存", "Saved"), "直接存目录 → 标题已保存")
    tb.expect(directNotice.detail.contains("tShot x.jpg"), "通知带保存的文件名")

    var diagnosticsInput = DiagnosticsReport.Input()
    diagnosticsInput.macOSVersion = "macOS 26.0"
    diagnosticsInput.imageFormat = "JPEG"
    diagnosticsInput.imageQuality = "Low"
    diagnosticsInput.recordingSaveBehavior = "Folder"
    diagnosticsInput.recordingDirectory = "/tmp/rec"
    diagnosticsInput.recordingVideoFormat = "GIF 15 fps"
    let report = DiagnosticsReport.text(diagnosticsInput)
    tb.expect(report.contains("JPEG"), "诊断信息含图片格式")
    tb.expect(report.contains("Low"), "诊断信息含图片质量")
    tb.expect(report.contains("(…)"), "诊断信息里的录屏目录脱敏为 …")
    tb.expect(!report.contains("/tmp/rec"), "诊断信息不泄露录屏目录绝对路径")
    tb.expect(report.contains("GIF 15 fps"), "诊断信息含视频格式与 GIF 采样率")

    defaults.removePersistentDomain(forName: suiteName)

    if tb.failures == 0 {
        print("✅ 输出格式与录屏输出 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 输出格式与录屏输出 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
