import Cocoa
import UniformTypeIdentifiers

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
    static func install(_ source: URL, at destination: URL, fileManager: FileManager = .default) throws {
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
            // 替换失败时 staging 上这一份是唯一成品：不删、不还原（还原也是第二次写盘，同样可能失败），
            // 错误照抛给上层展示
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } catch {
            throw OutputError.writeFailed(error.localizedDescription)
        }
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
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(format.contentType.identifier))
        if format.contentType.conforms(to: .movie), format.contentType != .movie {
            pasteboard.setData(data, forType: NSPasteboard.PasteboardType(UTType.movie.identifier))
        }
    }
}
