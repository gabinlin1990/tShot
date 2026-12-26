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

    /// 把临时录屏文件落到目标路径：目标不存在直接 move；已存在走「同目录临时名 + `replaceItemAt`」原子替换。
    /// 不做「先删目标再 move」——目标那份可能是用户已有的文件，磁盘满 / 外置卷拔出 / 权限不足时
    /// move 一失败就把两份都毁了。任何失败都不删源文件（调用方据此保留唯一成品）。
    /// `replaceItem` 可注入（模拟 `replaceItemAt` 失败：FileManager.replaceItemAt 在扩展不可 override，单测用闭包注入）
    static func install(_ source: URL, at destination: URL, fileManager: FileManager = .default,
                        replaceItem: ((URL, URL) throws -> URL?)? = nil) throws {
        do {
            guard fileManager.fileExists(atPath: destination.path) else {
                try fileManager.moveItem(at: source, to: destination)
                return
            }
            // 目标已存在：先把源搬到目标同目录的临时名（跨卷由 moveItem 内部复制+删除），
            // 再用 replaceItemAt 原子换掉目标，替换期间目标路径上任何时刻都有一份完整文件
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".tshot-replace-\(UUID().uuidString).tmp")
            try fileManager.moveItem(at: source, to: staging)
            // 暂存替换文件显式收口为 0600（只允许属主读写）；失败不再静默：记录原因后继续替换（替换不改文件内容，
            // 若权限收口失败目标文件仍会替换成功，但权限继承源文件 / umask，日志里留下线索便于排查）
            do {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
            } catch {
                recordingOutputLogger.error("暂存录屏文件收紧权限 0600 失败（继续替换）：\(error.localizedDescription, privacy: .private)")
            }
            do {
                if let replaceItem {
                    _ = try replaceItem(destination, staging)
                } else {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
                }
            } catch {
                // 替换失败：staging 上这一份是唯一成品。尽量搬回调用方认识的源路径（result.url），
                // 让「临时文件保留在 result.url」的提示属实；搬回也失败就把真实保留路径带进错误里。
                if fileManager.fileExists(atPath: staging.path) {
                    do {
                        try fileManager.moveItem(at: staging, to: source)
                    } catch {
                        throw OutputError.writeFailed(L10n.t(
                            "替换目标失败（%@），临时录像保留在：%@",
                            "Failed to replace the target (%@); the temporary recording remains at: %@",
                            String(describing: error.localizedDescription),
                            staging.path
                        ))
                    }
                }
                throw OutputError.writeFailed(error.localizedDescription)
            }
        } catch {
            if let outputError = error as? OutputError { throw outputError }
            throw OutputError.writeFailed(error.localizedDescription)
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
        // 万一去重后目标仍被抢建（并发写同名文件），交给 install 走原子替换，不预先删目标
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
