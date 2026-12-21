import Cocoa

/// 截图输出：PNG 编码、默认文件名、写文件、剪贴板（PNG + TIFF 两份）。
/// 纯输出逻辑，与捕获流程 / 遮罩 UI 解耦（可单测）。
enum ScreenshotOutput {
    enum OutputError: LocalizedError {
        case encodeFailed
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .encodeFailed:
                return L10n.t("无法把截图编码成 PNG。", "Could not encode the screenshot to PNG.")
            case .writeFailed(let message):
                return L10n.t("保存文件失败：\(message)", "Failed to save file: \(message)")
            }
        }
    }

    /// 默认文件名：`tShot yyyy-MM-dd HH.mm.ss.png`（固定 POSIX 区域，不受系统语言影响）
    static func defaultSaveName(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        formatter.timeZone = timeZone
        return "tShot \(formatter.string(from: date)).png"
    }

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// 编码并原子写入 PNG；编码/写入失败抛 OutputError
    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let png = pngData(image) else { throw OutputError.encodeFailed }
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            throw OutputError.writeFailed(error.localizedDescription)
        }
    }

    /// 把截图放进系统剪贴板（PNG + TIFF 两份，粘贴到聊天/文档/预览都认）
    static func copyToPasteboard(_ image: CGImage) throws {
        try copyToPasteboard(image, pasteboard: .general)
    }

    /// 指定剪贴板（单测注入用）
    static func copyToPasteboard(_ image: CGImage, pasteboard: NSPasteboard) throws {
        guard let png = pngData(image) else { throw OutputError.encodeFailed }

        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)

        let nsImage = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        if let tiff = nsImage.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }
}
