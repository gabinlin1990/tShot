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
    /// 老版本用的裸 Int key（只读，用于迁移）
    static let maxCountKey = "tShot.shelf.maxCount"
    /// 版本化快照 key
    static let settingsKey = "tShot.shelf.settings.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1
    static let defaultMaxCount = 10
    static let minMaxCount = 1
    static let maxMaxCount = 30
    /// 暂存数据变化通知（新增 / 删除 / 清空）：历史截图窗口等视图据此实时刷新
    static let didChangeNotification = Notification.Name("tShot.shelfDidChange")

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

    // MARK: - 最多保存张数（配置：版本化快照 + 损坏回退）

    /// 快照内容（version = 1）
    private struct SettingsSnapshot: Codable {
        var version: Int
        var maxCount: Int
    }

    /// 夹到 1...30
    static func clampedMaxCount(_ value: Int) -> Int {
        min(max(value, minMaxCount), maxMaxCount)
    }

    /// 读配置：版本化快照 → 老版本裸 Int key（迁移兜底）→ 默认 10。
    /// 数据缺失 / 损坏 / 版本不认 / 数字越界一律回退默认（不崩）。
    static func loadMaxCount(defaults: UserDefaults = .standard) -> Int {
        if let data = defaults.data(forKey: settingsKey),
           let snapshot = try? JSONDecoder().decode(SettingsSnapshot.self, from: data),
           snapshot.version == currentSnapshotVersion {
            return clampedMaxCount(snapshot.maxCount)
        }
        // 老 key（裸 Int）迁移兜底：类型不对（比如被写成字符串）当没配过
        if let legacy = defaults.object(forKey: maxCountKey) as? Int {
            return clampedMaxCount(legacy)
        }
        return defaultMaxCount
    }

    static func saveMaxCount(_ value: Int, defaults: UserDefaults = .standard) {
        let snapshot = SettingsSnapshot(version: currentSnapshotVersion, maxCount: clampedMaxCount(value))
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: settingsKey)
        // 老 key 已迁进快照：清掉免得两份打架
        defaults.removeObject(forKey: maxCountKey)
    }

    /// 解析快照 Data（纯函数，单测用）：非 JSON / 版本不认 → nil
    static func maxCount(fromSnapshot data: Data) -> Int? {
        guard let snapshot = try? JSONDecoder().decode(SettingsSnapshot.self, from: data),
              snapshot.version == currentSnapshotVersion else {
            return nil
        }
        return clampedMaxCount(snapshot.maxCount)
    }

    static func snapshotData(maxCount: Int) -> Data? {
        try? JSONEncoder().encode(SettingsSnapshot(version: currentSnapshotVersion,
                                                  maxCount: clampedMaxCount(maxCount)))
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
        guard image.width > 0, image.height > 0 else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let id = UUID().uuidString
        let fileName = "\(id).png"
        let fileURL = directory.appendingPathComponent(fileName)
        // 直接用 ImageIO 写文件（PNG），不先把整张编码进内存 Data（长图省一份堆缓冲）
        guard let destination = CGImageDestinationCreateWithURL(
            fileURL as CFURL, "public.png" as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? fm.removeItem(at: fileURL)
            return nil
        }
        return finalizeAdd(id: id, fileName: fileName,
                           pixelWidth: image.width, pixelHeight: image.height,
                           pointSize: pointSize, createdAt: createdAt, maxCount: maxCount)
    }

    /// 直接给已经编码好的 PNG 数据入库（复制到剪贴板时顺手复用那份 PNG，别整幅再编码一次）
    @discardableResult
    func add(pngData: Data, pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
             createdAt: Date = Date(), maxCount: Int = ShelfStore.loadMaxCount()) -> ShelfEntry? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let fileName = "\(id).png"
            try pngData.write(to: directory.appendingPathComponent(fileName), options: .atomic)
            return finalizeAdd(id: id, fileName: fileName,
                               pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                               pointSize: pointSize, createdAt: createdAt, maxCount: maxCount)
        } catch {
            return nil
        }
    }

    /// 文件写好后的统一收尾：建条目 → 插到最前 → 超上限删最旧 → 存索引 → 发变更通知
    private func finalizeAdd(id: String, fileName: String,
                             pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
                             createdAt: Date, maxCount: Int) -> ShelfEntry? {
        let fm = FileManager.default
        let width = pointSize.width > 0 ? pointSize.width : CGFloat(pixelWidth) / 2
        let height = pointSize.height > 0 ? pointSize.height : CGFloat(pixelHeight) / 2
        let entry = ShelfEntry(
            id: id,
            fileName: fileName,
            createdAt: createdAt,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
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
        postDidChange()
        return entry
    }

    private func postDidChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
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

    /// 读缩略图：ImageIO 直接按最长边缩到 maxPixel，不把整张原图解码进内存
    /// （菜单 / 历史网格用；原图可能是一屏 4K 或几万像素的长图）
    func thumbnail(for entry: ShelfEntry, maxPixel: Int = 96) -> CGImage? {
        guard maxPixel > 0 else { return nil }
        let url = directory.appendingPathComponent(entry.fileName)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 按 id 读缩略图
    func thumbnail(id: String, maxPixel: Int = 96) -> CGImage? {
        guard let entry = entries().first(where: { $0.id == id }) else { return nil }
        return thumbnail(for: entry, maxPixel: maxPixel)
    }

    /// 删掉一条暂存（索引 + 文件）；不存在返回 false
    @discardableResult
    func remove(id: String) -> Bool {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        let entry = list.remove(at: index)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.fileName))
        saveEntries(list)
        postDidChange()
        return true
    }

    /// 清空全部暂存（索引 + 所有 PNG）
    func clear() {
        let fm = FileManager.default
        for entry in entries() {
            try? fm.removeItem(at: directory.appendingPathComponent(entry.fileName))
        }
        try? fm.removeItem(at: indexURL)
        postDidChange()
    }

}
