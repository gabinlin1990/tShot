import CoreGraphics
import Foundation
import ImageIO

/// 一张暂存截图的元数据（图片本体是暂存目录里的 PNG 文件）
struct ShelfEntry: Codable, Equatable {
    let id: String
    let fileName: String
    let createdAt: Date
    let pixelWidth: Int
    let pixelHeight: Int
    /// 100% 时的显示尺寸（点）：贴图按它决定窗口初始大小
    let pointWidth: Double
    let pointHeight: Double

    var pointSize: CGSize { CGSize(width: pointWidth, height: pointHeight) }
}

/// 截图暂存：最近 N 张截图存在 Application Support/tShot/shelf（PNG + index.json，最新在前）。
/// 最多保存张数存 UserDefaults（1–30，默认 10）；超出丢最旧（连文件一起删）。
/// 纯 Foundation / CoreGraphics，可单测。
struct ShelfStore {
    static let maxCountKey = "tShot.shelf.maxCount"
    static let defaultMaxCount = 10
    static let minMaxCount = 1
    static let maxMaxCount = 30

    /// 暂存目录（默认 Application Support/tShot/shelf）
    let directory: URL

    init(directory: URL = ShelfStore.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("tShot", isDirectory: true)
            .appendingPathComponent("shelf", isDirectory: true)
    }

    // MARK: - 最多保存张数（配置）

    /// 夹到 1...30
    static func clampedMaxCount(_ value: Int) -> Int {
        min(max(value, minMaxCount), maxMaxCount)
    }

    /// 读配置；没存过 / 脏数据回退默认 10
    static func loadMaxCount(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: maxCountKey) != nil else { return defaultMaxCount }
        return clampedMaxCount(defaults.integer(forKey: maxCountKey))
    }

    static func saveMaxCount(_ value: Int, defaults: UserDefaults = .standard) {
        defaults.set(clampedMaxCount(value), forKey: maxCountKey)
    }

    // MARK: - 暂存条目

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    /// 全部暂存条目（最新在前）；索引缺失 / 损坏当空
    func entries() -> [ShelfEntry] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([ShelfEntry].self, from: data) else {
            return []
        }
        return list
    }

    private func saveEntries(_ list: [ShelfEntry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    /// 存入一张截图：写 PNG → 插到最前 → 超出 `maxCount` 删最旧（连文件）。
    /// `pointSize` 传 .zero 时按 1/2 像素尺寸兜底（Retina 2x 截图 ≈ 原点数）。写盘失败返回 nil。
    @discardableResult
    func add(image: CGImage, pointSize: CGSize, createdAt: Date = Date(),
             maxCount: Int = ShelfStore.loadMaxCount()) -> ShelfEntry? {
        guard image.width > 0, image.height > 0, let png = Self.pngData(image) else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let fileName = "\(id).png"
            try png.write(to: directory.appendingPathComponent(fileName), options: .atomic)

            let width = pointSize.width > 0 ? pointSize.width : CGFloat(image.width) / 2
            let height = pointSize.height > 0 ? pointSize.height : CGFloat(image.height) / 2
            let entry = ShelfEntry(
                id: id,
                fileName: fileName,
                createdAt: createdAt,
                pixelWidth: image.width,
                pixelHeight: image.height,
                pointWidth: Double(width),
                pointHeight: Double(height)
            )

            var list = entries()
            list.insert(entry, at: 0)
            let limit = Self.clampedMaxCount(maxCount)
            while list.count > limit {
                let dropped = list.removeLast()
                try? fm.removeItem(at: directory.appendingPathComponent(dropped.fileName))
            }
            saveEntries(list)
            return entry
        } catch {
            return nil
        }
    }

    /// 读回某条暂存的图片；文件丢了 / 损坏返回 nil
    func image(for entry: ShelfEntry) -> CGImage? {
        let url = directory.appendingPathComponent(entry.fileName)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 按 id 读图片（菜单操作用）
    func image(id: String) -> CGImage? {
        guard let entry = entries().first(where: { $0.id == id }) else { return nil }
        return image(for: entry)
    }

    /// 删掉一条暂存（索引 + 文件）；不存在返回 false
    @discardableResult
    func remove(id: String) -> Bool {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        let entry = list.remove(at: index)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.fileName))
        saveEntries(list)
        return true
    }

    /// 清空全部暂存（索引 + 所有 PNG）
    func clear() {
        let fm = FileManager.default
        for entry in entries() {
            try? fm.removeItem(at: directory.appendingPathComponent(entry.fileName))
        }
        try? fm.removeItem(at: indexURL)
    }

    // MARK: - PNG 编解码（ImageIO，不依赖 AppKit）

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, "public.png" as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
