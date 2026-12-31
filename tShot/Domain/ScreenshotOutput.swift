import Cocoa
import Darwin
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
    ///
    /// 编码缓冲不留在进程堆里：走 `encodeFileBacked(_:type:properties:)`（临时文件 + mmap），
    /// 不在进程里分配整幅 `NSMutableData` 编码缓冲，也没有 `NSMutableData`→`Data` 的桥接拷贝。
    static func encode(_ image: CGImage, format: ImageFormat, quality: ImageQuality = .high) -> Data? {
        var properties: [CFString: Any] = [:]
        if format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality.compressionQuality
        }
        guard let data = encodeFileBacked(image, type: format.contentType.identifier as CFString,
                                          properties: properties.isEmpty ? nil : properties as CFDictionary) else {
            return nil
        }
        return data as Data
    }

    /// 编码到「临时文件 + mmap」的 `NSData`（写完立刻 unlink 临时文件，Data 靠映射继续有效）。
    ///
    /// 为什么不用 `CGImageDestinationCreateWithData` + `NSMutableData`：
    /// - 4K 截图单份 PNG / TIFF 编码出来 ~12MB，用完 free 掉后留在 `Malloc Large (empty)` 里
    ///   既不还系统也不被后面的截图复用（`malloc_zone_pressure_relief` 返回 0），
    ///   每张 4K 截图进程 footprint 永久 +~24.5MB（PNG + TIFF 两份，实测确认）；
    /// - `NSMutableData` 逐次增长（`mach_vm_reallocate`）还会多留一份碎片，`as Data` 再整幅桥接拷贝一次。
    ///
    /// 改成 ImageIO 直接写文件（编码缓冲不经过我们的堆）、再 mmap 成只读 `NSData`：
    /// 映射页是 clean 的文件页，不计入 `phys_footprint`，释放后也不留 malloc 大块。
    /// 临时文件在 mmap 之后立刻删掉，不会留在磁盘上；最后一个引用释放前 inode 仍在，映射一直有效。
    private static func encodeFileBacked(_ image: CGImage,
                                         type: CFString,
                                         properties: CFDictionary?) -> NSData? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-encode-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        // mappedIfSafe：普通小文件可能整体读入（量级可忽略），大文件走 mmap
        return try? NSData(contentsOf: url, options: .mappedIfSafe)
    }

    /// 编码 PNG 为 `NSData`（剪贴板路径要拿 NSData 原对象交给 AppKit，见 `setPasteboardData`）
    private static func pngDataNS(_ image: CGImage) -> NSData? {
        encodeFileBacked(image, type: UTType.png.identifier as CFString, properties: nil)
    }

    /// 编码 LZW TIFF 为 `NSData`
    private static func tiffDataNS(_ image: CGImage) -> NSData? {
        let properties: [CFString: Any] = [kCGImagePropertyTIFFCompression: 5] // 5 = LZW
        return encodeFileBacked(image, type: UTType.tiff.identifier as CFString,
                                properties: properties as CFDictionary)
    }

    static func pngData(_ image: CGImage) -> Data? {
        pngDataNS(image).map { $0 as Data }
    }

    // MARK: - 不重名的文件名（自动保存用）

    /// 在已有文件里找一个不重名的名字：`base.png` → `base-2.png` → `base-3.png` …
    /// `exists` 可注入（单测不必真建文件）；永不会覆盖已有的图。
    /// 上限 9999 个后缀，全被占用 → 返回 nil（明确失败，绝不返回一个已存在的名字导致覆盖）。
    static func uniqueFileName(_ fileName: String, exists: (String) -> Bool) -> String? {
        guard exists(fileName) else { return fileName }
        let ns = fileName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        for index in 2...9999 {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if !exists(candidate) { return candidate }
        }
        return nil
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
        guard let name = uniqueFileName(defaultSaveName(date: date, timeZone: timeZone, format: format,
                                                       template: template, context: context), exists: { candidate in
            fm.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }) else {
            throw OutputError.writeFailed(L10n.t("同名文件过多，无法生成不重名的文件名。",
                                                  "Too many files with the same name; could not generate a unique file name."))
        }
        let url = directory.appendingPathComponent(name)
        try write(image, to: url, format: format, quality: quality)
        return url
    }

    /// 编码并按指定图片格式写入；编码/写入失败抛 OutputError。
    ///
    /// 两步都**不在目标目录新建任何兄弟临时文件**（沙盒兼容，见 `installDirect`）：
    /// 1. 用 ImageIO 把整张图编码到「容器临时目录」的暂存文件（编码缓冲不经过进程堆，
    ///    长截图 PNG 可能几十 MB；也不先把整张编码进内存 `Data`）；
    /// 2. 把暂存文件直接流式写入目标 URL 本身（`O_WRONLY|O_CREAT|O_TRUNC`）。
    ///
    /// 为什么不能像旧实现那样在目标同目录建 `.tshot-write-*.tmp` 再 `replaceItemAt`/`moveItem`：
    /// App Sandbox 下 NSSavePanel（user-selected 单文件授权）只授予「这一个文件 URL」的写权限，
    /// 同目录里新建兄弟文件 / rename 都被拒 → 贴图右键「另存为…」弹「保存失败：无法创建临时文件。」。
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
        // 1) 编码到容器临时目录（App 容器 tmp 始终可写，与目标目录授权无关）
        let stagingURL = fm.temporaryDirectory
            .appendingPathComponent("tshot-write-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: stagingURL) }
        // 独占 + 0600 预建暂存文件（不跟随符号链接）；ImageIO finalize 可能重建文件改回默认权限，写后再收口一次
        guard createPrivateTemporaryFile(at: stagingURL) else {
            throw OutputError.writeFailed(L10n.t("无法创建临时文件。", "Could not create a temporary file."))
        }
        guard let destination = CGImageDestinationCreateWithURL(
            stagingURL as CFURL, format.contentType.identifier as CFString, 1, nil
        ) else {
            throw OutputError.encodeFailed
        }
        var properties: [CFString: Any] = [:]
        if format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality.compressionQuality
        }
        CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw OutputError.encodeFailed
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagingURL.path)
        // 2) 直接写目标 URL 本身
        try installDirect(stagingURL: stagingURL, to: url)
    }

    /// 把编码好的暂存文件直接流式写入目标 URL（`O_WRONLY|O_CREAT|O_TRUNC|O_NOFOLLOW`，不建兄弟临时文件）。
    ///
    /// - 目标是符号链接：直接拒绝（`lstat` 先查，`open` 也带 `O_NOFOLLOW`），不跟链、不读也不改链接指向的文件。
    /// - 目标不存在：以 0600 新建（与旧实现「0600 临时文件 move 到目标」的成品权限一致）。
    /// - 目标已存在（覆盖保存）：先把它备份到容器临时目录再截断写入；写失败时把原文件还原回去，
    ///   既不留半成品也不毁掉用户旧文件。不依赖同目录 rename / 同目录临时文件。
    /// - 任何失败都清理：原目标不存在 → 删掉写了一半的目标；原目标存在 → 还原备份；
    ///   还原也失败 → **保留备份**（不删）并把备份路径写进错误文案，用户还能从那里找回原文件。
    /// `fileManager` / `chunkWriter` 可注入（单测模拟写失败 / 还原失败；默认走 FileManager.default / writeAll）。
    static func installDirect(stagingURL: URL, to target: URL,
                              fileManager: FileManager = .default,
                              chunkWriter: ((Data, Int32) throws -> Void)? = nil) throws {
        let fm = fileManager
        // 目标是符号链接（哪怕指向普通文件 / 悬空）一律拒绝：不跟链读取备份，也不截断链接指向的文件
        var linkInfo = stat()
        if lstat(target.path, &linkInfo) == 0, (linkInfo.st_mode & S_IFMT) == S_IFLNK {
            throw OutputError.writeFailed("目标文件是符号链接，拒绝覆盖：\(target.path)")
        }
        var backupURL: URL?
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            let backup = fm.temporaryDirectory
                .appendingPathComponent("tshot-backup-\(UUID().uuidString).tmp")
            do {
                try fm.copyItem(at: target, to: backup)
                backupURL = backup
            } catch {
                // 连旧文件都备份不了就不碰它（宁可不写，也不能截断后写失败把旧文件弄丢）
                throw OutputError.writeFailed(error.localizedDescription)
            }
        }
        var keepBackup = false
        defer { if let backupURL, !keepBackup { try? fm.removeItem(at: backupURL) } }

        let fd = open(target.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else {
            throw OutputError.writeFailed(String(cString: strerror(errno)))
        }
        let writer = chunkWriter ?? { try writeAll($0, to: $1) }
        var writeError: Error?
        do {
            let source = try FileHandle(forReadingFrom: stagingURL)
            defer { try? source.close() }
            while let chunk = try source.read(upToCount: 1 << 18), !chunk.isEmpty {
                try writer(chunk, fd)
            }
        } catch {
            writeError = error
        }
        if close(fd) != 0, writeError == nil {
            writeError = OutputError.writeFailed(String(cString: strerror(errno)))
        }
        guard let writeError else { return }

        // 失败回滚：不留半成品；还原失败时保留备份（与 RecordingOutput.install 的 keepBackup 同一套语义）
        if let backupURL, fm.fileExists(atPath: backupURL.path) {
            try? fm.removeItem(at: target)
            do {
                try fm.moveItem(at: backupURL, to: target)
            } catch {
                keepBackup = fm.fileExists(atPath: backupURL.path)
                throw OutputError.writeFailed(L10n.t(
                    "还原原文件失败（%@），原文件备份保留在：%@",
                    "Failed to restore the original file (%@); the original file's backup remains at: %@",
                    String(describing: error.localizedDescription),
                    backupURL.path
                ))
            }
        } else {
            try? fm.removeItem(at: target)
        }
        if let outputError = writeError as? OutputError { throw outputError }
        throw OutputError.writeFailed(writeError.localizedDescription)
    }

    /// 把一段字节完整写进 fd（处理短写与 EINTR）；失败抛 OutputError.writeFailed
    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw OutputError.writeFailed(String(cString: strerror(errno)))
                }
                offset += written
            }
        }
    }

    /// 以 0600 独占创建临时文件（O_EXCL 防抢建、O_NOFOLLOW 拒符号链接）；已存在 / 失败 → false
    private static func createPrivateTemporaryFile(at url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
                      mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { return false }
        let ok = fchmod(fd, mode_t(S_IRUSR | S_IWUSR)) == 0
        close(fd)
        if !ok { try? FileManager.default.removeItem(at: url) }
        return ok
    }

    /// 后台线程里编码 + 写盘（不占主线程；供编辑窗口保存 / 直接存目录等路径用）。
    /// `preferences` 非 nil 时先按它套「导出装饰」（只影响这次写文件，原图不变）；nil 直接写原图。
    static func writeAsync(_ image: CGImage, to url: URL,
                           format: ImageFormat, quality: ImageQuality = .high,
                           preferences: OutputPreferences? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = preferences.map { ExportDecorator.decorate(image, preferences: $0) } ?? image
                    try write(output, to: url, format: format, quality: quality)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 后台线程里套导出装饰 + 自动保存（含 security-scoped 访问的开始 / 结束；重名 -2/-3 后缀）。
    static func autoSaveAsync(_ image: CGImage,
                              in directory: URL,
                              format: ImageFormat = .png,
                              quality: ImageQuality = .high,
                              date: Date = Date(),
                              timeZone: TimeZone = .current,
                              template: String? = nil,
                              context: FileNameContext = .empty,
                              preferences: OutputPreferences? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            DispatchQueue.global(qos: .utility).async {
                // security-scoped 守卫：start 返回 false（非沙盒下是常态）不阻断，照样按路径读写
                let access = ScopedResourceAccess(url: directory)
                defer { access.end() }
                do {
                    let output = preferences.map { ExportDecorator.decorate(image, preferences: $0) } ?? image
                    let url = try autoSave(output, in: directory, format: format, quality: quality,
                                           date: date, timeZone: timeZone, template: template, context: context)
                    continuation.resume(returning: url)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 编码并写入 PNG；编码/写入失败抛 OutputError
    static func writePNG(_ image: CGImage, to url: URL) throws {
        try write(image, to: url, format: .png)
    }

    /// PNG + TIFF 并行编码的结果收集盒（编码在全局并发队列，完成后由调用方合并结果）
    /// 存 `NSData`（不是 Swift `Data`）：写剪贴板要原样零拷贝交过去，见 `setPasteboardData`。
    private final class EncodeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var png: NSData?
        private var tiff: NSData?

        func setPNG(_ data: NSData?) { lock.lock(); png = data; lock.unlock() }
        func setTIFF(_ data: NSData?) { lock.lock(); tiff = data; lock.unlock() }
        func result() -> (png: NSData?, tiff: NSData?) {
            lock.lock(); defer { lock.unlock() }
            return (png, tiff)
        }
    }

    /// 把截图写进系统剪贴板（PNG + TIFF 两份）：后台并行编码，编码完回主线程写 NSPasteboard，
    /// 不阻塞调用线程（长图编码可达秒级）。
    /// 返回刚编码出的 PNG 数据，调用方存暂存时可以复用，别再编码一遍。
    @discardableResult
    static func copyToPasteboardAsync(_ image: CGImage) async throws -> Data {
        try await copyToPasteboardAsync(image, pasteboard: .general)
    }

    /// 指定剪贴板（单测注入用）：编码在后台，写剪贴板回主线程
    @discardableResult
    static func copyToPasteboardAsync(_ image: CGImage, pasteboard: NSPasteboard) async throws -> Data {
        let encoded = await encodeClipboardPayloads(image)
        guard let png = encoded.png else { throw OutputError.encodeFailed }
        let box = PasteboardBox(pasteboard)
        try await MainActor.run {
            try writeEncodedClipboard(box.pasteboard, payloads: encoded)
        }
        return png as Data
    }

    /// 把 NSPasteboard 跨到主线程闭包里的 Sendable 包装（只在主线程读写）
    private final class PasteboardBox: @unchecked Sendable {
        let pasteboard: NSPasteboard
        init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    }

    /// PNG / TIFF 编码结果的 Sendable 盒（跨到主线程写剪贴板；里面都是不可变 NSData）
    private final class EncodedPayloads: @unchecked Sendable {
        let png: NSData?
        let tiff: NSData?
        init(png: NSData?, tiff: NSData?) {
            self.png = png
            self.tiff = tiff
        }
    }

    /// 后台并行编码 PNG + TIFF（用 DispatchGroup 通知而不是 wait，不阻塞调用线程）
    private static func encodeClipboardPayloads(_ image: CGImage) async -> EncodedPayloads {
        await withCheckedContinuation { continuation in
            let box = EncodeBox()
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                box.setPNG(Self.pngDataNS(image))
            }
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                box.setTIFF(Self.tiffDataNS(image))
            }
            group.notify(queue: .global(qos: .userInitiated)) {
                let result = box.result()
                continuation.resume(returning: EncodedPayloads(png: result.png, tiff: result.tiff))
            }
        }
    }

    /// 主线程写剪贴板（Sendable 盒入参，避免 @Sendable 闭包捕获裸 NSData / 元组）
    private static func writeEncodedClipboard(_ pasteboard: NSPasteboard, payloads: EncodedPayloads) throws {
        guard let png = payloads.png else { throw OutputError.encodeFailed }
        try writeToPasteboard(pasteboard, png: png, tiff: payloads.tiff)
    }

    /// 把编码结果写进剪贴板（主线程调用）：清空 / 写入返回失败一律抛 OutputError.writeFailed，不静默当成功。
    /// `clear` / `write` 可注入（单测模拟清空失败 / setData 返回 false；真实调用走 pasteboard）。
    static func writeToPasteboard(_ pasteboard: NSPasteboard, png: NSData, tiff: NSData?,
                                  clear: (() -> Int)? = nil,
                                  write: ((NSData, NSPasteboard.PasteboardType) -> Bool)? = nil) throws {
        // clearContents 返回 changeCount（不是 Bool）：0 视为没清成功
        let changeCount = clear?() ?? pasteboard.clearContents()
        guard changeCount > 0 else {
            throw OutputError.writeFailed(L10n.t("无法清空剪贴板", "Could not clear the clipboard"))
        }
        let wrotePNG = write?(png, .png) ?? setPasteboardData(png, forType: .png, on: pasteboard)
        guard wrotePNG else {
            throw OutputError.writeFailed(L10n.t(
                "无法写入剪贴板（%@）", "Could not write to the clipboard (%@)",
                String(describing: NSPasteboard.PasteboardType.png.rawValue)
            ))
        }
        // 注意：不要用 `NSImage.tiffRepresentation`——它编码的是未压缩 TIFF（4K 屏 ~33MB/张），
        // 且实测每张会在 ImageIO 里泄漏约 33MB（每截图一次常驻内存就涨一截）。
        // 改用 ImageIO + LZW 压缩的 TIFF：体积小一个量级，也没有这个泄漏。
        if let tiff {
            let wroteTIFF = write?(tiff, .tiff) ?? setPasteboardData(tiff, forType: .tiff, on: pasteboard)
            guard wroteTIFF else {
                throw OutputError.writeFailed(L10n.t(
                    "无法写入剪贴板（%@）", "Could not write to the clipboard (%@)",
                    String(describing: NSPasteboard.PasteboardType.tiff.rawValue)
                ))
            }
        }
    }

    /// 把文件映射的 `NSData` 零拷贝交给剪贴板：NSPasteboard 会按引用 retain 这份数据
    /// （直到剪贴板内容被替换），所以这里绝不能让它再拷一份。
    /// Swift 的 `NSPasteboard.setData(_ data: Data, ...)` 形参是 Swift `Data`，传映射 Data 进
    /// 去时桥接会做整幅拷贝（4K 截图 ~12MB，释放后掉进 malloc large 不还给系统 —— 就是
    /// 每张截图 +24.5MB 不回落的那块）。这里用 `@objc` 协议直调同一个 ObjC 选择器，保留 NSData 原对象。
    @discardableResult
    private static func setPasteboardData(_ data: NSData, forType type: NSPasteboard.PasteboardType,
                                          on pasteboard: NSPasteboard) -> Bool {
        let setter = unsafeBitCast(pasteboard, to: PasteboardDataSetter.self)
        return setter.setData(data, forType: type)
    }

    /// 把截图放进系统剪贴板（PNG + TIFF 两份，粘贴到聊天/文档/预览都认）。
    /// 同步版本保留给单测 / 兜底；App 内调用点走 `copyToPasteboardAsync` 避免阻塞主线程。
    /// 返回刚编码出的 PNG 数据，调用方存暂存时可以复用，别再编码一遍。
    @discardableResult
    static func copyToPasteboard(_ image: CGImage) throws -> Data {
        try copyToPasteboard(image, pasteboard: .general)
    }

    /// 指定剪贴板（单测注入用）
    @discardableResult
    static func copyToPasteboard(_ image: CGImage, pasteboard: NSPasteboard) throws -> Data {
        // PNG 与 TIFF 两份编码互相独立：并行跑（长图各 ~300ms → 一起 ~330ms）
        let box = EncodeBox()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            box.setPNG(Self.pngDataNS(image))
        }
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            box.setTIFF(Self.tiffDataNS(image))
        }
        group.wait()
        let (maybePNG, maybeTIFF) = box.result()
        guard let png = maybePNG else { throw OutputError.encodeFailed }
        try writeToPasteboard(pasteboard, png: png, tiff: maybeTIFF)
        return png as Data
    }

    /// LZW 压缩的 TIFF（给只认 TIFF 的 App 用；ImageIO 直接产出，不走 NSImage）
    static func tiffData(_ image: CGImage) -> Data? {
        tiffDataNS(image).map { $0 as Data }
    }
}

/// `NSPasteboard` 的 ObjC 数据写入选择器（`setData:forType:`）的窄协议声明：
/// 用 `unsafeBitCast` 到它直调 ObjC，就能把 `NSData` 原样交过去（零拷贝，见 `setPasteboardData`）。
@objc fileprivate protocol PasteboardDataSetter {
    func setData(_ data: NSData?, forType type: NSPasteboard.PasteboardType) -> Bool
}
