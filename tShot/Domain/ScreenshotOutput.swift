import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// 截图输出：按配置的图片格式 / 质量编码、默认文件名、写文件、剪贴板（PNG + TIFF 两份）。
/// 纯输出逻辑，与捕获流程 / 遮罩 UI 解耦（可单测）。
enum ScreenshotOutput {
    enum OutputError: LocalizedError {
        case encodeFailed
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .encodeFailed:
                return L10n.t("无法把截图编码成图片。", "Could not encode the screenshot.")
            case .writeFailed(let message):
                return L10n.t("保存文件失败：%@", "Failed to save file: %@", String(describing: (message)))
            }
        }
    }

    /// 默认文件名：按「文件名模板」渲染（默认模板 `tShot {datetime}` →
    /// 与旧版 `tShot yyyy-MM-dd HH.mm.ss.<扩展名>` 逐字节一致；固定 POSIX 区域，不受系统语言影响）。
    /// - Parameters:
    ///   - template: 用户配置的文件名模板（`OutputPreferences.fileNameTemplate`；nil / 空 → 默认模板）
    ///   - context: 占位符上下文（`{app}` / `{title}` / `{seq}`）
    static func defaultSaveName(date: Date = Date(),
                                timeZone: TimeZone = .current,
                                format: ImageFormat = .png,
                                template: String? = nil,
                                context: FileNameContext = .empty) -> String {
        FileNameTemplate.fileName(template, format: format, date: date, timeZone: timeZone, context: context)
    }

    /// 用当前偏好里的文件名模板渲染默认文件名（App 各处弹保存面板 / 自动保存共用这一条路径）
    static func saveName(preferences: OutputPreferences,
                         date: Date = Date(),
                         timeZone: TimeZone = .current,
                         context: FileNameContext = .empty) -> String {
        defaultSaveName(date: date, timeZone: timeZone, format: preferences.imageFormat,
                        template: preferences.fileNameTemplate, context: context)
    }

    /// 按指定格式与质量编码（PNG / TIFF 无损，忽略质量；JPEG / HEIC 使用质量档位）
    static func encode(_ image: CGImage, format: ImageFormat, quality: ImageQuality = .high) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, format.contentType.identifier as CFString, 1, nil
        ) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality.compressionQuality
        }
        CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func pngData(_ image: CGImage) -> Data? {
        encode(image, format: .png)
    }

    // MARK: - 不重名的文件名（自动保存用）

    /// 在已有文件里找一个不重名的名字：`base.png` → `base-2.png` → `base-3.png` …
    /// `exists` 可注入（单测不必真建文件）；永不会覆盖已有的图。
    /// 上限 9999 个后缀，超了就直接返回最后一个候选（不会死循环）。
    static func uniqueFileName(_ fileName: String, exists: (String) -> Bool) -> String {
        guard exists(fileName) else { return fileName }
        let ns = fileName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var candidate = fileName
        for index in 2...9999 {
            candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if !exists(candidate) { return candidate }
        }
        return candidate
    }

    /// 自动保存：把图存成目录下的默认文件名（按配置的格式 / 质量，重名自动加 -2/-3 后缀），返回写入的 URL。
    /// 目录不存在会自动建（用户可能把保存目录删了）。
    @discardableResult
    static func autoSave(_ image: CGImage,
                         in directory: URL,
                         format: ImageFormat = .png,
                         quality: ImageQuality = .high,
                         date: Date = Date(),
                         timeZone: TimeZone = .current,
                         template: String? = nil,
                         context: FileNameContext = .empty) throws -> URL {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw OutputError.writeFailed(error.localizedDescription)
        }
        let name = uniqueFileName(defaultSaveName(date: date, timeZone: timeZone, format: format,
                                                 template: template, context: context)) { candidate in
            fm.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        let url = directory.appendingPathComponent(name)
        try write(image, to: url, format: format, quality: quality)
        return url
    }

    /// 编码并按指定图片格式原子写入；编码/写入失败抛 OutputError。
    /// 直接用 ImageIO 写到同目录临时文件再原子替换，不再先把整张编码进内存 `Data`
    /// （长截图 PNG 可能几十 MB，省一份整幅堆缓冲）。
    static func write(_ image: CGImage,
                      to url: URL,
                      format: ImageFormat,
                      quality: ImageQuality = .high) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw OutputError.writeFailed("目标目录不存在：\(directory.path)")
        }
        let tempURL = directory
            .appendingPathComponent(".tshot-write-\(UUID().uuidString).tmp")
        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL, format.contentType.identifier as CFString, 1, nil
        ) else {
            throw OutputError.encodeFailed
        }
        var properties: [CFString: Any] = [:]
        if format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality.compressionQuality
        }
        CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? fm.removeItem(at: tempURL)
            throw OutputError.encodeFailed
        }
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: url)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw OutputError.writeFailed(error.localizedDescription)
        }
    }

    /// 编码并原子写入 PNG；编码/写入失败抛 OutputError
    static func writePNG(_ image: CGImage, to url: URL) throws {
        try write(image, to: url, format: .png)
    }

    /// 把截图放进系统剪贴板（PNG + TIFF 两份，粘贴到聊天/文档/预览都认）。
    /// 返回刚编码出的 PNG 数据，调用方存暂存时可以复用，别再编码一遍。
    @discardableResult
    static func copyToPasteboard(_ image: CGImage) throws -> Data {
        try copyToPasteboard(image, pasteboard: .general)
    }

    /// 指定剪贴板（单测注入用）
    @discardableResult
    static func copyToPasteboard(_ image: CGImage, pasteboard: NSPasteboard) throws -> Data {
        // PNG 与 TIFF 两份编码互相独立：并行跑（长图各 ~300ms → 一起 ~330ms）
        final class EncodeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var png: Data?
            private var tiff: Data?
            func setPNG(_ data: Data?) { lock.lock(); png = data; lock.unlock() }
            func setTIFF(_ data: Data?) { lock.lock(); tiff = data; lock.unlock() }
            func result() -> (png: Data?, tiff: Data?) {
                lock.lock(); defer { lock.unlock() }
                return (png, tiff)
            }
        }
        let box = EncodeBox()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            box.setPNG(Self.pngData(image))
        }
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            box.setTIFF(Self.tiffData(image))
        }
        group.wait()
        let (maybePNG, maybeTIFF) = box.result()
        guard let png = maybePNG else { throw OutputError.encodeFailed }

        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)

        // 注意：不要用 `NSImage.tiffRepresentation`——它编码的是未压缩 TIFF（4K 屏 ~33MB/张），
        // 且实测每张会在 ImageIO 里泄漏约 33MB（每截图一次常驻内存就涨一截）。
        // 改用 ImageIO + LZW 压缩的 TIFF：体积小一个量级，也没有这个泄漏。
        if let tiff = maybeTIFF {
            pasteboard.setData(tiff, forType: .tiff)
        }
        return png
    }

    /// LZW 压缩的 TIFF（给只认 TIFF 的 App 用；ImageIO 直接产出，不走 NSImage）
    static func tiffData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.tiff.identifier as CFString, 1, nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [kCGImagePropertyTIFFCompression: 5] // 5 = LZW
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
