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
        let fileName = ScreenshotOutput.uniqueFileName(defaultName) { candidate in
            fileManager.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        let destination = directory.appendingPathComponent(fileName)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw OutputError.writeFailed(error.localizedDescription)
        }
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
