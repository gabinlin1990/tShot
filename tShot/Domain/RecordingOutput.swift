import Cocoa
import UniformTypeIdentifiers
import os

private let recordingOutputLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordingOutput")

/// 录屏出口：直接保存到目录 / 写剪贴板（视频数据按格式 UTType 写入，可单测）。
enum RecordingOutput {
    enum OutputError: LocalizedError {
        case readFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .readFailed(let message):
                return L10n.t("读取录屏文件失败：%@", "Failed to read recording file: %@", String(describing: (message)))
            case .writeFailed(let message):
                return L10n.t("保存录屏文件失败：%@", "Failed to save recording file: %@", String(describing: (message)))
            }
        }
    }

    /// 把临时录屏文件落到目标路径。**不在目标目录新建任何兄弟临时文件**（App Sandbox 兼容）：
    /// - 目标是符号链接：直接拒绝（`lstat` 先查，`open` 也带 `O_NOFOLLOW`），不跟链、不读也不改链接指向的文件；
    /// - 目标不存在：直接 `moveItem` 落盘（同卷 rename；跨卷由 moveItem 内部复制+删除）；
    /// - 目标已存在（另存 / 覆盖用户已有的文件）：先把原文件备份到「容器临时目录」（App 容器 tmp 始终可写），
    ///   再 `O_WRONLY|O_TRUNC` 直接覆写目标 URL 本身（流式写入，不把整段录像读进内存），成功后收口 0600、
    ///   删掉源临时文件；任何失败都把备份搬回还原原文件（搬回也失败则保留备份并把路径带进错误里）。
    ///
    /// 为什么不能像旧实现那样在目标同目录建 `.tshot-replace-*.tmp` 再 `replaceItemAt`：
    /// App Sandbox 下 NSSavePanel（user-selected 单文件授权）只授予「选中的这一个文件 URL」的写权限，
    /// 同目录里新建兄弟文件 / rename 都被拒 → 录屏另存到已存在文件时保存失败。
    ///
    /// 不做「先删目标再写」——目标那份可能是用户已有的文件，磁盘满 / 外置卷拔出 / 权限不足时
    /// 一失败就把旧文件毁了。任何失败都不删源文件（调用方据此保留唯一成品）。
    /// `chunkWriter` 可注入（模拟写到一半失败 / 短写；默认走 `writeBytes` 把每块写进 fd）
    static func install(_ source: URL, at destination: URL, fileManager: FileManager = .default,
                        chunkWriter: ((Data, Int32) throws -> Void)? = nil) throws {
        do {
            // 目标是符号链接（哪怕指向普通文件 / 悬空）一律拒绝：不跟链备份，也不截断链接指向的文件
            var linkInfo = stat()
            if lstat(destination.path, &linkInfo) == 0, (linkInfo.st_mode & S_IFMT) == S_IFLNK {
                throw OutputError.writeFailed("目标文件是符号链接，拒绝覆盖：\(destination.path)")
            }
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory)
            guard exists else {
                try fileManager.moveItem(at: source, to: destination)
                return
            }
            // 目标已存在：备份到容器临时目录（不在目标目录建任何文件）。
            // 目标是目录时不做备份（copyItem 会把整棵目录拷一份），交给下面的 open 报 EISDIR。
            var backupURL: URL?
            if !isDirectory.boolValue {
                let backup = fileManager.temporaryDirectory
                    .appendingPathComponent("tshot-replace-backup-\(UUID().uuidString).tmp")
                do {
                    try fileManager.copyItem(at: destination, to: backup)
                    backupURL = backup
                } catch {
                    // 连旧文件都备份不了就不碰它（宁可不写，也不能截断后写失败把旧文件弄丢）
                    throw OutputError.writeFailed(error.localizedDescription)
                }
            }
            var keepBackup = false
            defer { if let backupURL, !keepBackup { try? fileManager.removeItem(at: backupURL) } }

            // 直接打开目标 URL 本身：已存在 → 原地截断覆写（保留原权限，成功后收口 0600）；
            // 不存在（上面 fileExists 后被抢建也一样）→ 以 0600 新建
            let fd = open(destination.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
            guard fd >= 0 else {
                // 打开失败（权限不足 / 目标是目录 / 父目录不存在）：目标本身还没被改过，不需要回滚
                throw OutputError.writeFailed(String(cString: strerror(errno)))
            }
            let writer = chunkWriter ?? { try writeBytes($0, to: $1) }
            var writeError: Error?
            do {
                let handle = try FileHandle(forReadingFrom: source)
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 1 << 18), !chunk.isEmpty {
                    try writer(chunk, fd)
                }
            } catch {
                writeError = error
            }
            if close(fd) != 0, writeError == nil {
                writeError = OutputError.writeFailed(String(cString: strerror(errno)))
            }

            if let writeError {
                // 失败回滚：有备份 → 删掉写了一半 / 被截断的目标，把备份搬回原位；没有备份 → 删掉半成品。
                // 源临时文件全程只读、原封不动，「临时文件保留在 result.url」的提示仍然属实。
                if let backupURL, fileManager.fileExists(atPath: backupURL.path) {
                    try? fileManager.removeItem(at: destination)
                    do {
                        try fileManager.moveItem(at: backupURL, to: destination)
                    } catch {
                        keepBackup = fileManager.fileExists(atPath: backupURL.path)
                        throw OutputError.writeFailed(L10n.t(
                            "还原原文件失败（%@），原文件备份保留在：%@",
                            "Failed to restore the original file (%@); the original file's backup remains at: %@",
                            String(describing: error.localizedDescription),
                            backupURL.path
                        ))
                    }
                } else {
                    try? fileManager.removeItem(at: destination)
                }
                if let outputError = writeError as? OutputError { throw outputError }
                throw OutputError.writeFailed(writeError.localizedDescription)
            }

            // 成功后收口 0600（只允许属主读写，与旧实现「暂存文件 0600 换入」一致）；失败不静默但继续
            do {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            } catch {
                recordingOutputLogger.error("录屏文件收紧权限 0600 失败：\(error.localizedDescription, privacy: .private)")
            }
            // 源临时文件在成功落盘后删除（与旧 moveItem 语义一致：调用方不再需要它）
            try? fileManager.removeItem(at: source)
        } catch {
            if let outputError = error as? OutputError { throw outputError }
            throw OutputError.writeFailed(error.localizedDescription)
        }
    }

    /// 把一块字节完整写进 fd（处理短写与 EINTR）；失败抛 OutputError.writeFailed
    private static func writeBytes(_ data: Data, to fd: Int32) throws {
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

    /// 启动清理：删掉临时目录里遗留的录屏 / 裁剪临时文件（`tShot-recording-*` / `tShot-trim-*`）。
    /// 只删普通文件且修改时间早于 `olderThan`（默认 24 小时）的，避免误删其它实例正在写入 / 刚生成的成品；
    /// 非本前缀、目录、无权限项都跳过。
    /// - Returns: 实际删除的文件数
    @discardableResult
    static func cleanupStaleTemporaryFiles(in directory: URL = FileManager.default.temporaryDirectory,
                                           olderThan maxAge: TimeInterval = 24 * 60 * 60,
                                           now: Date = Date(),
                                           fileManager: FileManager = .default) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        let threshold = max(maxAge, 0)
        for name in names where name.hasPrefix("tShot-recording-") || name.hasPrefix("tShot-trim-") {
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let modified = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) >= threshold else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// 把临时录屏文件移到目标目录下的默认文件名（重名自动 -2/-3 后缀），返回落盘 URL。
    @discardableResult
    static func save(_ source: URL,
                     to directory: URL,
                     format: VideoFormat,
                     date: Date = Date(),
                     timeZone: TimeZone = .current,
                     fileManager: FileManager = .default) throws -> URL {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw OutputError.writeFailed(error.localizedDescription)
        }
        let defaultName = RecordingGeometry.defaultOutputFileName(date: date, timeZone: timeZone, format: format)
        guard let fileName = ScreenshotOutput.uniqueFileName(defaultName, exists: { candidate in
            fileManager.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }) else {
            throw OutputError.writeFailed(L10n.t("同名文件过多，无法生成不重名的文件名。",
                                                  "Too many files with the same name; could not generate a unique file name."))
        }
        let destination = directory.appendingPathComponent(fileName)
        // 万一去重后目标仍被抢建（并发写同名文件），交给 install 走「备份 + 直接覆写」覆盖，不预先删目标
        try install(source, at: destination, fileManager: fileManager)
        return destination
    }

    /// 复制到剪贴板：按视频格式的 UTType 写入文件数据；仅视频容器额外写 public.movie 兜底，GIF 只写 GIF 类型。
    /// 清空剪贴板 / 写数据失败一律抛错（调用方据此保留唯一临时录像、不弹「已复制」提示）。
    static func copyToPasteboard(_ fileURL: URL,
                                 format: VideoFormat = .mp4,
                                 pasteboard: NSPasteboard = .general) throws {
        let data: Data
        do {
            // 录屏文件可能很大：内存映射读取，不整块拷进堆
            data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        } catch {
            throw OutputError.readFailed(error.localizedDescription)
        }
        try writeToPasteboard(data, types: pasteboardTypes(for: format), pasteboard: pasteboard)
    }

    /// 异步版（不占主线程）：文件读取（内存映射，可能触发磁盘 I/O）在后台队列，写剪贴板回主线程；
    /// 读失败抛 `readFailed`，清空 / 写剪贴板失败抛 `writeFailed`。
    static func copyToPasteboardAsync(_ fileURL: URL,
                                      format: VideoFormat = .mp4,
                                      pasteboard: NSPasteboard = .general) async throws {
        let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: OutputError.readFailed(error.localizedDescription))
                }
            }
        }
        let box = PasteboardBox(pasteboard)
        try await MainActor.run {
            try writeToPasteboard(data, types: pasteboardTypes(for: format), pasteboard: box.pasteboard)
        }
    }

    /// 把 NSPasteboard 跨到主线程闭包里的 Sendable 包装（只在主线程读写）
    private final class PasteboardBox: @unchecked Sendable {
        let pasteboard: NSPasteboard
        init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    }

    /// 剪贴板要写的类型（按顺序）：格式 UTType 必写；视频容器（非 GIF 等）额外写 public.movie 兜底
    static func pasteboardTypes(for format: VideoFormat) -> [NSPasteboard.PasteboardType] {
        var types = [NSPasteboard.PasteboardType(format.contentType.identifier)]
        if format.contentType.conforms(to: .movie), format.contentType != .movie {
            types.append(NSPasteboard.PasteboardType(UTType.movie.identifier))
        }
        return types
    }

    /// 写剪贴板并检查 clearContents / setData 的返回；任一失败抛 OutputError.writeFailed。
    /// `clear` / `write` 可注入（单测模拟清空失败 / setData 返回 false，真实调用走 pasteboard）。
    static func writeToPasteboard(_ data: Data,
                                  types: [NSPasteboard.PasteboardType],
                                  pasteboard: NSPasteboard,
                                  clear: (() -> Int)? = nil,
                                  write: ((Data, NSPasteboard.PasteboardType) -> Bool)? = nil) throws {
        // clearContents 返回 changeCount（不是 Bool）：0 视为没清成功
        let changeCount = clear?() ?? pasteboard.clearContents()
        guard changeCount > 0 else {
            throw OutputError.writeFailed(L10n.t("无法清空剪贴板", "Could not clear the clipboard"))
        }
        for type in types {
            let didWrite = write?(data, type) ?? pasteboard.setData(data, forType: type)
            guard didWrite else {
                throw OutputError.writeFailed(L10n.t(
                    "无法写入剪贴板（%@）",
                    "Could not write to the clipboard (%@)",
                    String(describing: type.rawValue)
                ))
            }
        }
    }
}

/// 「写入暂存 / 覆盖备份」临时文件（容器临时目录 `FileManager.default.temporaryDirectory`，即
/// `~/Library/Containers/io.github.gabinlin1990.tshot/Data/tmp/`）的命名约定与陈旧文件清理。
///
/// - `tshot-write-<uuid>.tmp`：`ScreenshotOutput.write` 编码暂存（编码完到写目标之间短暂存在）；
/// - `tshot-backup-<uuid>.tmp`：`ScreenshotOutput.write` 覆盖已存在目标前的旧文件备份；
/// - `tshot-replace-backup-<uuid>.tmp`：`RecordingOutput.install` 覆盖已存在录屏前的旧文件备份。
/// - `tshot-livetext-<uuid>/`：`LiveTextFlowController` 选字 helper 的私有工作目录（0700，含选区裁剪图）；
/// - `tshot-ocr-<uuid>/`：`VisionOCRRecognizer` OCR helper 的私有工作目录（0700，含待识别图与请求）。
///
/// 这些文件都**不在用户选中的目标目录**（沙盒单文件授权下那里不能建兄弟文件），只在一次写入 / 覆盖期间存在：
/// 正常路径与失败回滚都由 `defer` 立刻删除。只有进程被强杀 / 崩溃 / 断电才可能残留
/// （最坏：一次覆盖写一半时崩溃 → 留一份旧文件备份，体积 ≤ 被覆盖的旧文件；写暂存同理 ≤ 成品大小）；
/// 唯一「有意保留」的是 `RecordingOutput.install` / `ScreenshotOutput.installDirect` 还原旧文件失败时的备份
/// （随错误信息把路径告诉用户，可在那里找回）。
/// 两个工作目录只由选字 / OCR 流程创建与收尾，正常路径（含抛错路径）都会删；强杀 / 崩溃 / helper 被系统停掉
/// 才可能残留（含整屏截图原始像素）——同样归这里清理。
/// 启动时调用 `cleanupStale` 扫一遍：只删超过 `maxAge`（默认 24 小时）的普通文件 / 命名模式完全匹配的工作目录，
/// 本次 / 其它实例正在写的新文件（刚创建，mtime 很新）不会被误删。
enum PrivateTemporaryFiles {
    /// 归本清理函数管的**普通文件**前缀（`tshot-replace-` 已涵盖 `tshot-replace-backup-`）
    static let prefixes = ["tshot-write-", "tshot-backup-", "tshot-replace-"]
    /// 归本清理函数管的**私有工作目录**前缀：只有「前缀 + 合法 UUID」且本身是目录（不是符号链接）的才删
    static let workDirectoryPrefixes = ["tshot-livetext-", "tshot-ocr-"]

    /// 启动清理：删掉容器临时目录里过期（修改时间早于 `now - maxAge`）的暂存 / 备份普通文件
    /// 和选字 / OCR 私有工作目录（递归删目录内我们创建的文件）。返回实际删除的条目数。
    @discardableResult
    static func cleanupStale(in directory: URL = FileManager.default.temporaryDirectory,
                             olderThan maxAge: TimeInterval = 24 * 60 * 60,
                             now: Date = Date(),
                             fileManager: FileManager = .default) -> Int {
        cleanupStaleFiles(in: directory, olderThan: maxAge, now: now, fileManager: fileManager)
            + cleanupWorkDirectories(in: directory, olderThan: maxAge, now: now, fileManager: fileManager)
    }

    /// 删掉容器临时目录里过期的暂存 / 备份普通文件：非本前缀、目录、符号链接、无权限项都跳过；返回删除数。
    @discardableResult
    static func cleanupStaleFiles(in directory: URL = FileManager.default.temporaryDirectory,
                                  olderThan maxAge: TimeInterval = 24 * 60 * 60,
                                  now: Date = Date(),
                                  fileManager: FileManager = .default) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        let threshold = max(maxAge, 0)
        for name in names where prefixes.contains(where: { name.hasPrefix($0) }) {
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let modified = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) >= threshold else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// 删掉过期的选字 / OCR 私有工作目录（`tshot-livetext-<UUID>` / `tshot-ocr-<UUID>`）。
    /// 只认「前缀 + 合法 UUID」且 `attributesOfItem` 判定是普通目录（不是符号链接 / 文件）；返回删除的目录数。
    @discardableResult
    static func cleanupWorkDirectories(in directory: URL = FileManager.default.temporaryDirectory,
                                       olderThan maxAge: TimeInterval = 24 * 60 * 60,
                                       now: Date = Date(),
                                       fileManager: FileManager = .default) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var removed = 0
        let threshold = max(maxAge, 0)
        for name in names {
            guard let prefix = workDirectoryPrefixes.first(where: { name.hasPrefix($0) }),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeDirectory,
                  let modified = attributes[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) >= threshold else { continue }
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}
