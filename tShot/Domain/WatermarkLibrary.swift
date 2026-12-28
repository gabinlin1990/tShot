import Cocoa
import CryptoKit
import ImageIO
import os

private let watermarkLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Watermark")

// MARK: - 水印库条目

/// 水印库里的一条：名称 + 一份水印配置。
/// 值类型：库里改条目不会影响已经应用到某张图上的 `Watermark`（应用 = 复制一份值）。
struct WatermarkLibraryEntry: Equatable, Codable {
    /// 稳定身份（列表选中 / 删除按它找，不依赖数组下标）
    let id: UUID
    var name: String
    var watermark: Watermark

    init(id: UUID = UUID(), name: String, watermark: Watermark) {
        self.id = id
        self.name = name
        self.watermark = watermark
    }

    private enum CodingKeys: String, CodingKey { case id, name, watermark }

    /// 宽容解码：`watermark` 必须有（没有内容的水印条目没有意义），
    /// `id` / `name` 缺失或类型不对就用新 id / 默认名补齐（不让一条坏数据把整库条目一起丢掉）。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        name = trimmed.isEmpty ? L10n.t("未命名水印", "Untitled Watermark") : trimmed
        watermark = try container.decode(Watermark.self, forKey: .watermark)
    }
}

// MARK: - 引用扫描（纯函数，可单测）

/// 哪些图片资产还被引用（删除库条目 / 清理资产时用）
enum WatermarkReferences {
    /// 一组水印里引用的图片资产 id（只有图片水印占资产；空 assetID 忽略）
    static func assetIDs(in watermarks: [Watermark?]) -> Set<String> {
        var ids = Set<String>()
        for watermark in watermarks.compactMap({ $0 }) where watermark.kind == .image {
            if !watermark.assetID.isEmpty { ids.insert(watermark.assetID) }
        }
        return ids
    }

    /// 水印库条目引用的资产 id
    static func assetIDs(in entries: [WatermarkLibraryEntry]) -> Set<String> {
        assetIDs(in: entries.map { Optional($0.watermark) })
    }
}

// MARK: - 图片资产库

/// 图片水印的资产库：导入的图片按内容哈希存在 `Application Support/tShot/watermarks/<sha256>.<ext>`，
/// 文档 / 库条目只存 assetID（不存位图），同一张图重复导入自动去重。
struct WatermarkAssetStore {
    /// 资产目录（默认 Application Support/tShot/watermarks）
    let directory: URL

    init(directory: URL = WatermarkAssetStore.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("tShot", isDirectory: true)
            .appendingPathComponent("watermarks", isDirectory: true)
    }

    /// 允许的图片扩展名（小写；不在表里的导入落成 png）
    static let supportedExtensions: [String] = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "bmp", "webp"]

    /// ImageIO 读图选项：不让 source 留住解码结果的 purgeable 缓存（内存由 `WatermarkAssetCache` 统一管）
    private static let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary

    /// 内容哈希（SHA-256 十六进制小写）——资产 id 就是它
    static func contentID(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 扩展名归一：去掉前导点、小写，不在白名单里的回退 `png`
    static func safeExtension(_ fileExtension: String) -> String {
        let cleaned = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return supportedExtensions.contains(cleaned) ? cleaned : "png"
    }

    /// 资产文件名 → assetID（必须是 `<64 位小写十六进制>.<白名单扩展名>`；其它文件一律不认）
    static func assetID(fromFileName name: String) -> String? {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent else { return nil }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let stem = String(parts[0])
        let ext = String(parts[1]).lowercased()
        guard supportedExtensions.contains(ext), stem.count == 64 else { return nil }
        guard stem.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return stem
    }

    static func isAssetFileName(_ name: String) -> Bool {
        assetID(fromFileName: name) != nil
    }

    /// 资产文件名：`<id>.<ext>`
    static func assetFileName(id: String, fileExtension: String) -> String {
        "\(id).\(safeExtension(fileExtension))"
    }

    // MARK: 写入 / 读取

    /// 把导入的图片数据存进资产库（按内容哈希去重）；返回 assetID。
    /// 数据解码不出图片 / 写盘失败 → nil（不留半截文件）。
    @discardableResult
    func store(data: Data, fileExtension: String) -> String? {
        guard !data.isEmpty, WatermarkAssetStore.canDecode(data) else { return nil }
        let id = WatermarkAssetStore.contentID(for: data)
        // 同内容已存在（不管当初是什么扩展名）→ 直接复用，不重复落盘
        if url(for: id) != nil { return id }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            watermarkLogger.error("水印资产目录创建失败 \(directory.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return nil
        }
        let target = directory.appendingPathComponent(
            WatermarkAssetStore.assetFileName(id: id, fileExtension: fileExtension))
        do {
            try data.write(to: target, options: .atomic)
        } catch {
            watermarkLogger.error("水印资产写入失败 \(target.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return nil
        }
        return id
    }

    /// 从磁盘导入一个图片文件（NSOpenPanel 选的文件）
    @discardableResult
    func importFile(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return store(data: data, fileExtension: url.pathExtension)
    }

    /// 资产目录里全部资产文件名（不含索引等其它文件）
    func storedFileNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter(WatermarkAssetStore.isAssetFileName).sorted()
    }

    /// 按 assetID 找资产文件（得到文件路径；找不到 → nil）
    func url(for assetID: String) -> URL? {
        guard !assetID.isEmpty else { return nil }
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return nil }
        for name in names.sorted() where WatermarkAssetStore.assetID(fromFileName: name) == assetID {
            return directory.appendingPathComponent(name)
        }
        return nil
    }

    /// 资产的像素尺寸（不解码整图，只读头部）
    func pixelSize(for assetID: String) -> CGSize? {
        guard let url = url(for: assetID),
              let source = CGImageSourceCreateWithURL(url as CFURL, Self.sourceOptions),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = props[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0 else { return nil }
        return CGSize(width: width.intValue, height: height.intValue)
    }

    /// 解码资产图片（带内存缓存：预览 / 导出重画时不必每次重解码）
    func image(for assetID: String) -> CGImage? {
        guard let url = url(for: assetID) else { return nil }
        let key = url.path
        if let cached = WatermarkAssetCache.shared.image(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, Self.sourceOptions),
              let image = CGImageSourceCreateImageAtIndex(source, 0, Self.sourceOptions) else { return nil }
        WatermarkAssetCache.shared.store(image, forKey: key)
        return image
    }

    // MARK: 清理

    /// 删掉**没有被任何地方引用**的资产文件；返回删掉的文件名（按文件名排序）。
    /// - Parameter referenced: 仍被引用的 assetID 集合（库条目 + 当前文档 + 暂存文档的引用合并后传入）
    @discardableResult
    func pruneUnreferenced(referenced: Set<String>) -> [String] {
        var removed: [String] = []
        let fm = FileManager.default
        for name in storedFileNames() {
            guard let id = WatermarkAssetStore.assetID(fromFileName: name), !referenced.contains(id) else { continue }
            let url = directory.appendingPathComponent(name)
            do {
                try fm.removeItem(at: url)
                removed.append(name)
                WatermarkAssetCache.shared.remove(forKey: url.path)
            } catch {
                watermarkLogger.error("水印资产删除失败 \(name, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            }
        }
        return removed
    }

    /// 数据能不能解成图片（导入前校验，避免把坏文件存进资产库）
    /// 仍然真的解一遍：只读属性会把「头部正常、数据截断」的坏文件放进来；
    /// 解出来的位图带 `ShouldCache: false` 立刻放掉，不留在 ImageIO 的 purgeable 缓存里。
    static func canDecode(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) != nil
    }
}

/// 资产位图缓存（预览与导出共用；带锁，`AnnotationRenderer` 可能被后台线程调用）。
/// 上限按解码后的像素字节数算（`width * height * 4`），超了按最久未用淘汰：
/// 水印图尺寸差别很大（小 logo 几十 KB，整屏底图几十 MB），按张数限量拦不住大图。
final class WatermarkAssetCache: @unchecked Sendable {
    static let shared = WatermarkAssetCache()
    /// 整表字节预算上限（24MB）：够放常用的一批水印图，又不会长期压着内存
    static let defaultByteBudget = 24 * 1024 * 1024

    private let lock = NSLock()
    /// 单张位图按 4 字节/像素估算的成本
    private let byteBudget: Int
    private var images: [String: CGImage] = [:]
    private var costs: [String: Int] = [:]
    /// 最近使用顺序：队尾最新
    private var recency: [String] = []
    private var totalBytes = 0

    init(byteBudget: Int = WatermarkAssetCache.defaultByteBudget) {
        self.byteBudget = max(0, byteBudget)
    }

    /// 当前占用的字节数（单测 / 诊断用）
    var currentBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalBytes
    }

    /// 当前缓存的张数（单测 / 诊断用）
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return images.count
    }

    func image(forKey key: String) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let image = images[key] else { return nil }
        touch(key)
        return image
    }

    func store(_ image: CGImage, forKey key: String) {
        let cost = max(1, image.width) * max(1, image.height) * 4
        lock.lock()
        defer { lock.unlock() }
        if let old = costs[key] {
            totalBytes -= old
            recency.removeAll { $0 == key }
        }
        images[key] = image
        costs[key] = cost
        recency.append(key)
        totalBytes += cost
        // 超预算就淘汰最久没用的（刚存进来的这张永远留着：否则同一张大图会反复解）
        while totalBytes > byteBudget, recency.count > 1 {
            let victim = recency.removeFirst()
            images.removeValue(forKey: victim)
            totalBytes -= costs.removeValue(forKey: victim) ?? 0
        }
    }

    func remove(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        removeLocked(key)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        images.removeAll()
        costs.removeAll()
        recency.removeAll()
        totalBytes = 0
    }

    private func touch(_ key: String) {
        guard let index = recency.firstIndex(of: key), index != recency.count - 1 else { return }
        recency.remove(at: index)
        recency.append(key)
    }

    private func removeLocked(_ key: String) {
        if let cost = costs.removeValue(forKey: key) { totalBytes -= cost }
        images.removeValue(forKey: key)
        recency.removeAll { $0 == key }
    }
}

// MARK: - 水印库（条目列表，版本化快照存盘）

/// 水印库：条目列表存在 `Application Support/tShot/watermarks/library.json`（版本化快照），
/// 图片资产在同一目录（`<sha256>.<ext>`，见 `WatermarkAssetStore`）。
/// 纯 Foundation，可单测（注入临时目录）。
struct WatermarkLibrary {
    /// 数据目录（默认 Application Support/tShot/watermarks；资产与索引同目录）
    let directory: URL

    init(directory: URL = WatermarkLibrary.defaultDirectory) {
        self.directory = directory
    }

    static var defaultDirectory: URL { WatermarkAssetStore.defaultDirectory }

    var indexURL: URL { directory.appendingPathComponent("library.json") }

    /// 落盘快照（版本化信封：`{ "version": 1, "entries": [...] }`）
    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = 1
        var version: Int
        var entries: [WatermarkLibraryEntry]
    }

    /// 逐条容错包装：一条坏数据只丢它自己，不连累整表
    private struct LossyEntry: Decodable {
        let entry: WatermarkLibraryEntry?

        init(from decoder: Decoder) throws {
            entry = try? WatermarkLibraryEntry(from: decoder)
        }
    }

    private struct LossySnapshot: Decodable {
        var version: Int?
        var entries: [LossyEntry]?
    }

    // MARK: 读

    /// 全部库条目（缺失 / 损坏 / 版本不认 → 空；单条坏数据跳过；重复 id 只保留先出现的）
    func entries() -> [WatermarkLibraryEntry] {
        guard let data = try? Data(contentsOf: indexURL),
              let snapshot = try? JSONDecoder().decode(LossySnapshot.self, from: data),
              (snapshot.version ?? Snapshot.currentVersion) == Snapshot.currentVersion,
              let raw = snapshot.entries else { return [] }
        var list: [WatermarkLibraryEntry] = []
        var seen = Set<UUID>()
        for item in raw {
            guard let entry = item.entry, seen.insert(entry.id).inserted else { continue }
            list.append(entry)
        }
        return list
    }

    // MARK: 写

    @discardableResult
    private func save(_ list: [WatermarkLibraryEntry]) -> Bool {
        let snapshot = Snapshot(version: Snapshot.currentVersion, entries: list)
        guard let data = VersionedSnapshotStore.encode(snapshot) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: indexURL, options: .atomic)
            return true
        } catch {
            watermarkLogger.error("水印库写入失败 \(indexURL.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return false
        }
    }

    /// 存一条新库条目（名称去首尾空白，空名回退默认名）；返回落库后的条目
    @discardableResult
    func add(name: String, watermark: Watermark) -> WatermarkLibraryEntry? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = WatermarkLibraryEntry(name: trimmed.isEmpty ? L10n.t("未命名水印", "Untitled Watermark") : trimmed,
                                          watermark: watermark)
        var list = entries()
        list.insert(entry, at: 0)      // 最新的在前
        guard save(list) else { return nil }
        return entry
    }

    /// 改条目（名称 / 配置）；条目不存在 → false
    @discardableResult
    func update(_ entry: WatermarkLibraryEntry) -> Bool {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == entry.id }) else { return false }
        list[index] = entry
        return save(list)
    }

    /// 删一条；返回删掉后的剩余列表（条目不存在 → 原样返回，不写盘）
    @discardableResult
    func remove(id: UUID) -> [WatermarkLibraryEntry] {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return list }
        list.remove(at: index)
        _ = save(list)
        return list
    }

    /// 清空全部库条目
    @discardableResult
    func clear() -> Bool {
        save([])
    }
}

// MARK: - 资产引用清理（库条目 + 文档引用一起看）

extension WatermarkAssetStore {
    /// 删掉没有被任何地方引用的资产，返回被删掉的文件名。
    /// - Parameters:
    ///   - entries: 水印库条目
    ///   - documents: 其它仍存活的文档水印（当前会话里的图 + 暂存里的历史文档）
    @discardableResult
    func pruneUnreferenced(entries: [WatermarkLibraryEntry],
                           documents: [Watermark?]) -> [String] {
        var referenced = WatermarkReferences.assetIDs(in: entries)
        referenced.formUnion(WatermarkReferences.assetIDs(in: documents))
        return pruneUnreferenced(referenced: referenced)
    }
}

// MARK: - 上次用过的水印参数（新开开关时预填这一套）

/// 记住「上次用过的水印参数」（UserDefaults + 版本化快照）：
/// 新图默认**没有**水印（`AnnotationDocument.watermark == nil`），
/// 但用户打开「为当前图片加水印」开关时，预填上次那套而不是硬默认值。
enum WatermarkPreferencesStore {
    static let defaultsKey = "tShot.watermark.last.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = WatermarkPreferencesStore.currentSnapshotVersion
        var version: Int
        var watermark: Watermark
    }

    /// 读上次用过的水印；没存过 / 损坏 / 版本不认 → nil（调用方回退 `Watermark.default`）
    static func load(defaults: UserDefaults = .standard) -> Watermark? {
        VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: defaultsKey)?.watermark
    }

    /// 记下这次用的水印（传 nil = 清掉记忆）
    @discardableResult
    static func save(_ watermark: Watermark?, defaults: UserDefaults = .standard) -> Bool {
        guard let watermark else {
            VersionedSnapshotStore.clear(in: defaults, key: defaultsKey)
            return true
        }
        return VersionedSnapshotStore.save(Snapshot(version: currentSnapshotVersion, watermark: watermark),
                                           to: defaults, key: defaultsKey)
    }
}
