import CoreGraphics
import Foundation
import ImageIO
import os

private let shelfStoreLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Shelf")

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
    /// 内容修订号：历史重编辑原地更新成品 / 文档后 +1（缩略图缓存按它失效）；
    /// 老索引没有该字段 → 解码为 1（兼容旧 index.json）
    var revision: Int
    /// 截图命名上下文（`{app}` / `{title}` / `{seq}`）：历史重编辑保存时还原原文件名上下文；
    /// 老索引没有该字段 / 损坏 → nil（回退 `.empty`，不崩）
    var naming: FileNameContext?

    init(id: String, fileName: String, createdAt: Date, pixelWidth: Int, pixelHeight: Int,
         pointWidth: Double, pointHeight: Double, revision: Int = 1,
         naming: FileNameContext? = nil) {
        self.id = id
        self.fileName = fileName
        self.createdAt = createdAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.revision = revision
        self.naming = naming
    }

    private enum CodingKeys: String, CodingKey {
        case id, fileName, createdAt, pixelWidth, pixelHeight, pointWidth, pointHeight, revision, naming
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(String.self, forKey: .id)
        let rawFileName = try c.decode(String.self, forKey: .fileName)
        // id / fileName 之后会被直接拼成暂存目录里的路径（`{fileName}`、`{id}.doc.json`、`{id}.source.png`）：
        // id 只需是纯文件名；fileName 收紧为合法 PNG 成品名（排除 index.json / .doc.json / .source.png 等），
        // 否则伪造的 fileName 在淘汰 / 删除时可能删掉索引或别的条目的文档 / 源图。
        guard ShelfStore.isSafeIdentifier(rawID), ShelfStore.isSafeFileName(rawFileName) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath + [CodingKeys.fileName],
                      debugDescription: "id / fileName 不是合法暂存文件名")
            )
        }
        id = rawID
        fileName = rawFileName
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        // 数值字段钳制：缺字段 / 类型不对仍然抛错（上层丢弃整条，不会解出半条坏数据），
        // 但负数 / 非有限值只归零、条目保留 —— 别让负尺寸流进缩略图与贴图窗口的尺寸计算。
        let rawPixelWidth = try c.decode(Int.self, forKey: .pixelWidth)
        let rawPixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        let rawPointWidth = try c.decode(Double.self, forKey: .pointWidth)
        let rawPointHeight = try c.decode(Double.self, forKey: .pointHeight)
        pixelWidth = max(0, rawPixelWidth)
        pixelHeight = max(0, rawPixelHeight)
        pointWidth = ShelfStore.sanitizedPoint(rawPointWidth)
        pointHeight = ShelfStore.sanitizedPoint(rawPointHeight)
        // 老索引没有 revision → 1；写坏成 <= 0 也归 1；上限钳到 Int.max - 1，避免后续 +1 溢出 trap
        let rawRevision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        revision = ShelfStore.clampedRevision(rawRevision)
        // 老索引没有 naming / 字段类型坏 → nil（回退 .empty）；内部字段由 FileNameContext 宽松解码
        naming = (try? c.decode(FileNameContext.self, forKey: .naming)) ?? nil
    }

    var pointSize: CGSize { CGSize(width: pointWidth, height: pointHeight) }

    /// 还原命名上下文（没有存过 → 空上下文）
    var namingContext: FileNameContext { naming ?? .empty }
}

/// 菜单小缩略图的内存缓存（线程安全，FIFO 淘汰）。
/// 存的是 72px 级小位图（每张约十几 KB），不是原图；键 = `id#revision#maxPixel`，
/// 条目内容更新（`revision` +1）、删除 / 清空、换条目都自然落到新键，不会读到旧图。
final class ShelfThumbnailCache {
    static let shared = ShelfThumbnailCache(limit: 64)
    let limit: Int
    private let lock = NSLock()
    private var storage: [String: CGImage] = [:]
    private var order: [String] = []

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    static func key(id: String, revision: Int, maxPixel: Int) -> String {
        "\(id)#\(revision)#\(maxPixel)"
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return storage.count
    }

    func image(forKey key: String) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    func store(_ image: CGImage, forKey key: String) {
        guard limit > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        if storage[key] == nil { order.append(key) }
        storage[key] = image
        while order.count > limit {
            let oldest = order.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
        order.removeAll()
    }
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
    /// 可编辑文档的「未标注源图 / 合成底图」总占用上限（字节，默认 512 MB，选项 256 MB–4 GB）：
    /// 超预算从最旧的源图开始清理（删 doc + source，成品保留 → 条目降级只读）；最新一张源图始终保留。
    static let defaultSourceBudgetBytes = 512 * 1024 * 1024
    /// 成品 PNG 总占用上限（字节，默认 2 GB）：超预算从最旧条目开始淘汰（连文档 / 源图一起删，最新一条保留）；
    /// 与源图预算独立：源图预算只清理源图 / 文档，不动成品。
    static let defaultFinalBudgetBytes: Int64 = 2 * 1024 * 1024 * 1024
    /// 条目 revision 上界（留 1 给 +1，避免溢出 trap）
    static let maxRevision = Int.max - 1
    static let minSourceBudgetBytes = 256 * 1024 * 1024
    static let maxSourceBudgetBytes = 4096 * 1024 * 1024
    static let sourceBudgetOptionsBytes: [Int] = [
        256 * 1024 * 1024, 512 * 1024 * 1024, 1024 * 1024 * 1024,
        2048 * 1024 * 1024, 4096 * 1024 * 1024
    ]
    /// 暂存数据变化通知（新增 / 删除 / 清空）：历史截图窗口等视图据此实时刷新
    static let didChangeNotification = Notification.Name("tShot.shelfDidChange")
    /// 读图 / 读缩略图的 ImageIO 选项：不把解码结果留进 source 的可清除缓存
    /// （否则每次解码都会多留一块 purgeable 解码位图，直到系统内存吃紧才回收）
    private static let decodeOptions = [kCGImageSourceShouldCache: false] as CFDictionary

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

    /// 快照内容（version = 1；`sourceBudgetBytes` 为后加可选字段，老快照缺省按默认 512 MB）
    private struct SettingsSnapshot: Codable, VersionedSnapshot {
        static let currentVersion = ShelfStore.currentSnapshotVersion
        var version: Int
        var maxCount: Int
        var sourceBudgetBytes: Int?
    }

    /// 夹到 1...30
    static func clampedMaxCount(_ value: Int) -> Int {
        min(max(value, minMaxCount), maxMaxCount)
    }

    /// 源图容量上限夹到 256 MB...4 GB
    static func clampedSourceBudgetBytes(_ value: Int) -> Int {
        min(max(value, minSourceBudgetBytes), maxSourceBudgetBytes)
    }

    /// 设置页下拉展示用（固定档位；跨语言直接用数字 + 单位）
    static func sourceBudgetLabel(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 * 1024, bytes % (1024 * 1024 * 1024) == 0 {
            return "\(bytes / (1024 * 1024 * 1024)) GB"
        }
        return "\(bytes / (1024 * 1024)) MB"
    }

    /// 读配置：版本化快照 → 老版本裸 Int key（迁移兜底）→ 默认 10。
    /// 数据缺失 / 损坏 / 版本不认 / 数字越界一律回退默认（不崩）。
    static func loadMaxCount(defaults: UserDefaults = .standard) -> Int {
        if let snapshot = VersionedSnapshotStore.load(SettingsSnapshot.self, from: defaults, key: settingsKey) {
            return clampedMaxCount(snapshot.maxCount)
        }
        // 老 key（裸 Int）迁移兜底：类型不对（比如被写成字符串）当没配过
        if let legacy = defaults.object(forKey: maxCountKey) as? Int {
            return clampedMaxCount(legacy)
        }
        return defaultMaxCount
    }

    static func saveMaxCount(_ value: Int, defaults: UserDefaults = .standard) {
        let snapshot = SettingsSnapshot(version: currentSnapshotVersion,
                                        maxCount: clampedMaxCount(value),
                                        sourceBudgetBytes: loadSourceBudgetBytes(defaults: defaults))
        VersionedSnapshotStore.save(snapshot, to: defaults, key: settingsKey)
        // 老 key 已迁进快照：清掉免得两份打架
        defaults.removeObject(forKey: maxCountKey)
    }

    /// 读源图容量上限：快照缺失 / 损坏 / 老快照没有该字段 → 默认 512 MB；越界夹到 256 MB–4 GB
    static func loadSourceBudgetBytes(defaults: UserDefaults = .standard) -> Int {
        if let snapshot = VersionedSnapshotStore.load(SettingsSnapshot.self, from: defaults, key: settingsKey),
           let raw = snapshot.sourceBudgetBytes {
            return clampedSourceBudgetBytes(raw)
        }
        return defaultSourceBudgetBytes
    }

    /// 保存源图容量上限（同时保留当前最多保存张数；老裸 key 一起迁进快照）
    static func saveSourceBudgetBytes(_ value: Int, defaults: UserDefaults = .standard) {
        let snapshot = SettingsSnapshot(version: currentSnapshotVersion,
                                        maxCount: loadMaxCount(defaults: defaults),
                                        sourceBudgetBytes: clampedSourceBudgetBytes(value))
        VersionedSnapshotStore.save(snapshot, to: defaults, key: settingsKey)
        defaults.removeObject(forKey: maxCountKey)
    }

    /// 解析快照 Data（纯函数，单测用）：非 JSON / 版本不认 → nil
    static func maxCount(fromSnapshot data: Data) -> Int? {
        guard let snapshot = VersionedSnapshotStore.decode(SettingsSnapshot.self, from: data) else {
            return nil
        }
        return clampedMaxCount(snapshot.maxCount)
    }

    /// 解析快照里的源图容量上限（纯函数）：非 JSON / 版本不认 → nil；老快照无该字段 → 默认值
    static func sourceBudget(fromSnapshot data: Data) -> Int? {
        guard let snapshot = VersionedSnapshotStore.decode(SettingsSnapshot.self, from: data) else {
            return nil
        }
        guard let raw = snapshot.sourceBudgetBytes else { return defaultSourceBudgetBytes }
        return clampedSourceBudgetBytes(raw)
    }

    static func snapshotData(maxCount: Int) -> Data? {
        VersionedSnapshotStore.encode(SettingsSnapshot(version: currentSnapshotVersion,
                                                       maxCount: clampedMaxCount(maxCount),
                                                       sourceBudgetBytes: nil))
    }

    // MARK: - 暂存条目

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    /// 纯文件名判定（id 等内部标识用）：非空、不含路径分隔符、不是 `.` / `..`、等于自己的 lastPathComponent。
    static func isSafeIdentifier(_ name: String) -> Bool {
        isPlainFileName(name)
    }

    /// 纯文件名基础判定：非空、不含路径分隔符、不是 `.` / `..`、等于自己的 lastPathComponent。
    private static func isPlainFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\0") else { return false }
        return (name as NSString).lastPathComponent == name
    }

    /// 条目成品文件名判定：收紧为合法 PNG 成品名（非空纯文件名、`.png` 结尾、非隐藏、非 `*.source.png`），
    /// 排除 `index.json` / `*.doc.json` / 临时文件等跨用途名 —— 索引里伪造的 fileName 不能再删到索引或别条文件。
    static func isSafeFileName(_ name: String) -> Bool {
        guard isPlainFileName(name) else { return false }
        let lower = name.lowercased()
        guard lower.hasSuffix(".png"), !lower.hasSuffix(".source.png"), lower != "index.json" else {
            return false
        }
        let stem = String(name.dropLast(4))
        return !stem.isEmpty && !stem.hasPrefix(".")
    }

    /// 可编辑文档文件名判定（`{id}.doc.json`；用于回收孤儿 / 清空时扫描，不当作成品名）
    private static func isSafeDocFileName(_ name: String) -> Bool {
        guard isPlainFileName(name) else { return false }
        let lower = name.lowercased()
        guard lower.hasSuffix(".doc.json") else { return false }
        let stem = String(name.dropLast(".doc.json".count))
        return !stem.isEmpty && !stem.hasPrefix(".")
    }

    /// 独立源图文件名判定（`{id}.source.png`；用于回收孤儿 / 清空时扫描，不当作成品名）
    private static func isSafeSourceFileName(_ name: String) -> Bool {
        guard isPlainFileName(name) else { return false }
        let lower = name.lowercased()
        guard lower.hasSuffix(".source.png") else { return false }
        let stem = String(name.dropLast(".source.png".count))
        return !stem.isEmpty && !stem.hasPrefix(".")
    }

    /// revision 夹到 1...Int.max-1；+1 时不会再溢出
    static func clampedRevision(_ value: Int) -> Int {
        min(max(1, value), maxRevision)
    }

    static func nextRevision(_ value: Int) -> Int {
        let current = clampedRevision(value)
        return current >= maxRevision ? maxRevision : current + 1
    }

    /// 点尺寸钳制：非有限（NaN / ±inf）与负数一律按 0 —— 非法数值不能流进布局与渲染计算
    static func sanitizedPoint(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(0, value)
    }

    /// 读取索引时的单条容错包装：一条坏数据（缺字段 / 类型不对 / id、fileName 不是纯文件名）
    /// 只丢掉它自己，不连累整表 —— 否则「一条坏记录 → 整表作废 → 下次存入把索引覆盖成只剩新条目」，
    /// 旧条目的图片 / 文档文件会永久变成孤儿。
    private struct LossyShelfEntry: Decodable {
        let entry: ShelfEntry?

        init(from decoder: Decoder) throws {
            entry = try? ShelfEntry(from: decoder)
        }
    }

    /// 索引读取结果（内部用）
    private struct IndexLoad {
        /// 可用条目（逐条容错 + 按 id 去重，最新在前）
        let entries: [ShelfEntry]
        /// 覆写前是否需要把现有 index.json 另存为 `index.corrupt-<ts>.json`（原始证据别丢）
        let needsBackup: Bool
    }

    /// 读索引：文件不存在 → 空；整份不是合法 JSON 数组 → 空但标记要备份；
    /// 单条坏数据只丢那一条（同时标记要备份），重复 id 只保留先出现的（索引最新在前）。
    private func loadIndex() -> IndexLoad {
        guard let data = try? Data(contentsOf: indexURL) else {
            // 还没有索引（首次运行 / 已清空）或读不出来：都没有可保留的原始证据
            return IndexLoad(entries: [], needsBackup: false)
        }
        guard let lossy = try? JSONDecoder().decode([LossyShelfEntry].self, from: data) else {
            // 顶层就不是 JSON 数组（截断 / 乱码 / 被占成目录）→ 当空，但要备份，别被新索引静默覆盖
            return IndexLoad(entries: [], needsBackup: true)
        }
        var list: [ShelfEntry] = []
        var seen = Set<String>()
        var seenFileNames = Set<String>()
        var dropped = 0
        for item in lossy {
            guard let entry = item.entry else {
                dropped += 1
                continue
            }
            // 重复 id / 重复 fileName（大小写不敏感，macOS 文件系统口径）只保留先出现的（索引最新在前）：
            // 下游按 id 建字典才不会 trap，也不会两条互相删掉对方的成品文件。
            guard seen.insert(entry.id).inserted,
                  seenFileNames.insert(entry.fileName.lowercased()).inserted else {
                dropped += 1
                continue
            }
            list.append(entry)
        }
        return IndexLoad(entries: list, needsBackup: dropped > 0)
    }

    /// 全部暂存条目（最新在前）；索引缺失 / 损坏当空，单条坏数据跳过，重复 id 去重
    func entries() -> [ShelfEntry] {
        loadIndex().entries
    }

    /// 原子写索引。覆盖前若现有 index.json 已经坏了（整体解不出 / 有条目被丢弃），
    /// 先把原始内容另存为 `index.corrupt-<timestamp>.json`：既留下排障证据，也保证
    /// 「坏索引 → 新索引」这一步不静默丢掉原始数据（旧条目文件还在盘上，索引不能被悄悄抹平）。
    /// - Returns: 是否写成功；失败时调用方要回滚刚写进暂存目录的图片文件并向上报失败
    @discardableResult
    private func saveEntries(_ list: [ShelfEntry]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }
        if loadIndex().needsBackup {
            // 备份不成功也继续写：否则用户再也存不进新截图（备份只是尽力留证据）
            backupCorruptIndex()
        }
        do {
            try data.write(to: indexURL, options: .atomic)
            return true
        } catch {
            shelfStoreLogger.error("暂存索引写入失败 \(indexURL.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return false
        }
    }

    /// 把当前（坏掉的）index.json 另存为 `index.corrupt-<毫秒时间戳>.json`；
    /// 同名已存在时追加序号，避免连坏两次时把上一份证据覆盖掉。
    /// 备份失败不再静默：写日志并返回 false（调用方仍继续写新索引，备份只是尽力留证据）。
    @discardableResult
    private func backupCorruptIndex() -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        // 只备份普通文件（index.json 若被一个目录占住，复制它没有意义）
        guard fm.fileExists(atPath: indexURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        var name = "index.corrupt-\(stamp).json"
        var attempt = 1
        while fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = "index.corrupt-\(stamp)-\(attempt).json"
            attempt += 1
        }
        let backupURL = directory.appendingPathComponent(name)
        do {
            try fm.copyItem(at: indexURL, to: backupURL)
            return true
        } catch {
            shelfStoreLogger.error("坏索引备份失败 \(backupURL.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return false
        }
    }

    /// 存入一张截图：写 PNG → 插到最前 → 超出 `maxCount` 删最旧（连文件）。
    /// `pointSize` 传 .zero 时按 1/2 像素尺寸兜底（Retina 2x 截图 ≈ 原点数）。写盘失败返回 nil。
    @discardableResult
    func add(image: CGImage, pointSize: CGSize, createdAt: Date = Date(),
             maxCount: Int = ShelfStore.loadMaxCount(),
             naming: FileNameContext = .empty,
             finalBudgetBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) -> ShelfEntry? {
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
                           pointSize: pointSize, createdAt: createdAt, maxCount: maxCount,
                           naming: naming, finalBudgetBytes: finalBudgetBytes)
    }

    /// 直接给已经编码好的 PNG 数据入库（复制到剪贴板时顺手复用那份 PNG，别整幅再编码一次）
    @discardableResult
    func add(pngData: Data, pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
             createdAt: Date = Date(), maxCount: Int = ShelfStore.loadMaxCount(),
             naming: FileNameContext = .empty,
             finalBudgetBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) -> ShelfEntry? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let fileName = "\(id).png"
            try pngData.write(to: directory.appendingPathComponent(fileName), options: .atomic)
            return finalizeAdd(id: id, fileName: fileName,
                               pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                               pointSize: pointSize, createdAt: createdAt, maxCount: maxCount,
                               naming: naming, finalBudgetBytes: finalBudgetBytes)
        } catch {
            return nil
        }
    }

    /// 文件写好后的统一收尾：建条目 → 插到最前 → 存索引 → 超上限删最旧 → 成品预算清理 → 发变更通知
    /// （索引的读改写整段在写锁里；通知在锁外发，别让观察者被锁住）
    private func finalizeAdd(id: String, fileName: String,
                             pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
                             createdAt: Date, maxCount: Int,
                             naming: FileNameContext = .empty,
                             finalBudgetBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) -> ShelfEntry? {
        let added = withWriteLock { () -> ShelfEntry? in
            let width = pointSize.width > 0 ? pointSize.width : CGFloat(pixelWidth) / 2
            let height = pointSize.height > 0 ? pointSize.height : CGFloat(pixelHeight) / 2
            let entry = ShelfEntry(
                id: id,
                fileName: fileName,
                createdAt: createdAt,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                pointWidth: Double(width),
                pointHeight: Double(height),
                naming: naming == .empty ? nil : naming
            )
            var list = entries()
            list.insert(entry, at: 0)
            let limit = Self.clampedMaxCount(maxCount)
            // 超上限的条目先从索引里剔掉，等索引写成功后再删它们的文件：
            // 顺序不能反 —— 先删文件再写索引的话，索引写失败就成了「索引里还在、文件已经没了」的幽灵条目。
            var evicted: [ShelfEntry] = []
            while list.count > limit {
                evicted.append(list.removeLast())
            }
            guard saveEntries(list) else {
                // 索引没写上：回滚刚写进目录的成品 PNG 并报失败，别留一个谁也指不到的孤儿文件
                if let url = containedFileURL(fileName) { try? FileManager.default.removeItem(at: url) }
                return nil
            }
            for dropped in evicted {
                removeFiles(id: dropped.id, fileName: dropped.fileName)
            }
            // 成品 PNG 总字节预算：超了从最旧开始淘汰（保留最新一条 / 当前条目），同步删掉对应文档与源图
            _ = pruneFinalsIfNeeded(protecting: entry.id, maxBytes: finalBudgetBytes)
            return entry
        }
        if added != nil { postDidChange() }
        return added
    }

    // MARK: - 路径拼装（全部收敛到这里，防止拼到暂存目录之外）

    /// 非法文件名时用的哨兵 URL：暂存目录内一个必然不存在的名字 —— 读它当缺失、删它是空操作，
    /// 绝不越出暂存目录（替代把 `../x` 直接拼进路径的做法）。
    private var rejectedURL: URL { directory.appendingPathComponent(".tshot-rejected-path") }

    /// 合法 PNG 成品名 → 暂存目录内的 URL；非法（含 `/`、`.`、`..`、非 `.png`、索引 / 文档 / 源图名）→ nil
    private func containedFileURL(_ fileName: String) -> URL? {
        guard Self.isSafeFileName(fileName) else { return nil }
        return directory.appendingPathComponent(fileName)
    }

    /// 文档引用的图片（成品 `{id}.png` 或独立源图 `{id}.source.png`）→ 暂存目录内的 URL；非法 → nil
    private func containedImageReferenceURL(_ fileName: String) -> URL? {
        if Self.isSafeFileName(fileName) {
            return directory.appendingPathComponent(fileName)
        }
        guard Self.isSafeSourceFileName(fileName) else { return nil }
        return directory.appendingPathComponent(fileName)
    }

    // MARK: - 可编辑文档（`{id}.doc.json` + 可选未标注源图 `{id}.source.png`）

    /// 文档在暂存目录里的文件名（`{id}.doc.json`）；id 非法 → 哨兵路径（读写都当缺失，不越界）
    func documentURL(id: String) -> URL {
        guard Self.isSafeIdentifier(id) else { return rejectedURL }
        return directory.appendingPathComponent("\(id).doc.json")
    }

    /// 独立源图在暂存目录里的文件名（`{id}.source.png`）；id 非法 → 哨兵路径
    func sourceImageURL(id: String) -> URL {
        guard Self.isSafeIdentifier(id) else { return rejectedURL }
        return directory.appendingPathComponent("\(id).source.png")
    }

    /// 读某条条目的可编辑文档；文件缺失 / 损坏 / 版本不认 → nil（降级只读）
    func document(for entry: ShelfEntry) -> CaptureDocument? {
        guard let data = try? Data(contentsOf: documentURL(id: entry.id)),
              let document = CaptureDocument.decode(from: data),
              document.sourceFileName == entry.fileName
                || document.sourceFileName == sourceImageURL(id: entry.id).lastPathComponent else {
            return nil
        }
        return document
    }

    /// 全部可编辑文档里的水印图片资产 id（清理水印资产时作为引用来源之一）
    func watermarkAssetIDs() -> Set<String> {
        WatermarkReferences.assetIDs(in: entries().map { document(for: $0)?.watermark })
    }

    /// 是否可进历史编辑器（文档合法且引用的源图文件实际存在）
    func hasDocument(id: String) -> Bool {
        guard let entry = entries().first(where: { $0.id == id }),
              let document = document(for: entry),
              let sourceURL = containedImageReferenceURL(document.sourceFileName) else { return false }
        return FileManager.default.fileExists(atPath: sourceURL.path)
    }

    /// 是否可进历史编辑器且未超过大图保护阈值（历史窗口 / 菜单据此置灰；超大图条目只读）
    func canEditDocument(id: String) -> Bool {
        guard let entry = entries().first(where: { $0.id == id }),
              let document = document(for: entry),
              let sourceURL = containedImageReferenceURL(document.sourceFileName) else { return false }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return false }
        return CaptureEditorPolicy.canEdit(width: document.sourcePixelWidth,
                                           height: document.sourcePixelHeight)
    }

    /// 读文档引用的未标注源图；缺失 / 损坏 / 像素尺寸与文档不符 → nil
    func sourceImage(for document: CaptureDocument) -> CGImage? {
        guard let url = containedImageReferenceURL(document.sourceFileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, Self.decodeOptions),
              let image = CGImageSourceCreateImageAtIndex(source, 0, Self.decodeOptions),
              image.width == document.sourcePixelWidth,
              image.height == document.sourcePixelHeight else {
            return nil
        }
        return image
    }

    /// 给条目挂上可编辑文档（初次保存时调用）。
    /// - `sourceImageData` 非 nil：写 `{id}.source.png`（未标注源图，独立于成品）
    /// - `sourceImageData` 为 nil：源图 = 成品 `{id}.png`（要求无标注 / 无变换，避免拿烧录图当源图）
    /// 不递增 revision（成品未变）；写失败 / 条目已不在索引里 → false。
    @discardableResult
    func attachDocument(_ draft: CaptureDocumentDraft,
                        sourceImageData: Data?,
                        sourcePixelSize: CGSize? = nil,
                        to entryID: String) -> Bool {
        let attached = withWriteLock { () -> Bool in
            attachDocumentLocked(draft, sourceImageData: sourceImageData,
                                 sourcePixelSize: sourcePixelSize, to: entryID)
        }
        if attached { postDidChange() }
        return attached
    }

    /// `attachDocument` 的持锁实现（调用方已持写锁；不发通知，由外层统一发）
    private func attachDocumentLocked(_ draft: CaptureDocumentDraft,
                                      sourceImageData: Data?,
                                      sourcePixelSize: CGSize?,
                                      to entryID: String) -> Bool {
        let list = entries()
        guard let entry = list.first(where: { $0.id == entryID }) else { return false }
        let document: CaptureDocument
        let sourceURL: URL?
        if let data = sourceImageData, !data.isEmpty {
            guard let pixelSize = sourcePixelSize, pixelSize.width >= 1, pixelSize.height >= 1 else {
                return false
            }
            let url = sourceImageURL(id: entryID)
            sourceURL = url
            document = CaptureDocument(
                sourceFileName: url.lastPathComponent,
                sourcePixelWidth: Int(pixelSize.width),
                sourcePixelHeight: Int(pixelSize.height),
                canvasSize: draft.canvasSize,
                selection: draft.selection,
                annotations: draft.annotations,
                transform: draft.transform,
                watermark: draft.watermark
            )
        } else {
            guard draft.isPristineFullCanvas else { return false }
            sourceURL = nil
            document = CaptureDocument(
                sourceFileName: entry.fileName,
                sourcePixelWidth: entry.pixelWidth,
                sourcePixelHeight: entry.pixelHeight,
                canvasSize: draft.canvasSize,
                selection: draft.selection,
                annotations: draft.annotations,
                transform: draft.transform,
                watermark: draft.watermark
            )
        }
        // 先校验 / 编码文档再落盘：非法草稿不留孤立的源图文件
        guard let data = CaptureDocument.encode(document) else { return false }
        if let sourceURL, let sourceData = sourceImageData {
            do {
                try sourceData.write(to: sourceURL, options: .atomic)
            } catch {
                return false
            }
        }
        do {
            try data.write(to: documentURL(id: entryID), options: .atomic)
        } catch {
            if let sourceURL { try? FileManager.default.removeItem(at: sourceURL) }
            return false
        }
        _ = pruneSourcesIfNeeded(protecting: entryID)
        return true
    }

    /// 历史编辑保存：更新同一条目的成品 PNG + 文档（保留源图，递增 revision）。
    /// 若原文档的源图指回成品（`{id}.png`），先把旧成品转存为 `{id}.source.png` 再覆盖成品，
    /// 保证重新编辑后源图仍是未标注原图。
    /// - Returns: 更新后的条目；条目 / 文档 / 源图缺失或写入失败 → nil（原条目尽量保持不动）
    @discardableResult
    func updateDocument(_ draft: CaptureDocumentDraft,
                        image: CGImage,
                        pointSize: CGSize,
                        for entryID: String,
                        finalBudgetBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) -> ShelfEntry? {
        let updated = withWriteLock { () -> ShelfEntry? in
            updateDocumentLocked(draft, image: image, pointSize: pointSize,
                                 entryID: entryID, finalBudgetBytes: finalBudgetBytes)
        }
        if updated != nil { postDidChange() }
        return updated
    }

    /// 异步版 `updateDocument`（不占主线程）：PNG 编码 + 文档 / 索引两阶段写盘都在后台队列跑，
    /// 索引读改写仍由 `writeLock` 串行化（与前台直接调用 `updateDocument` 互斥）。
    @discardableResult
    func updateDocumentAsync(_ draft: CaptureDocumentDraft,
                             image: CGImage,
                             pointSize: CGSize,
                             for entryID: String,
                             finalBudgetBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) async -> ShelfEntry? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let updated = self.updateDocument(draft, image: image, pointSize: pointSize,
                                                  for: entryID, finalBudgetBytes: finalBudgetBytes)
                continuation.resume(returning: updated)
            }
        }
    }

    /// `updateDocument` 的持锁实现（调用方已持写锁；不发通知，由外层统一发）：
    /// 索引的读 — 改 — 写与成品 / 文档 / 源图的两阶段替换必须在同一把锁里，
    /// 否则并发的 `add` 会用旧列表覆盖掉这里的 `revision +1`（历史窗口缩略图不刷新），或反过来被这里覆盖掉新截图。
    private func updateDocumentLocked(_ draft: CaptureDocumentDraft,
                                      image: CGImage,
                                      pointSize: CGSize,
                                      entryID: String,
                                      finalBudgetBytes: Int64) -> ShelfEntry? {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == entryID }),
              let existing = document(for: list[index]) else { return nil }
        guard image.width > 0, image.height > 0,
              draft.canvasSize.width > 0, draft.canvasSize.height > 0 else { return nil }
        let old = list[index]
        // 成品路径（entries() 已校验过 fileName 是合法 PNG 纯文件名，这里再收敛一次拼装，绝不落到目录外）
        guard let finalURL = containedFileURL(old.fileName) else { return nil }

        // 1) 先算好新文档 / 新元数据（源图原本指回成品时，先把旧成品转存为独立 `{id}.source.png`）
        let needsSourceConversion = existing.sourceFileName == old.fileName
        let sourceURL = sourceImageURL(id: entryID)
        let sourceFileName = needsSourceConversion ? sourceURL.lastPathComponent : existing.sourceFileName
        let updatedDocument = CaptureDocument(
            sourceFileName: sourceFileName,
            sourcePixelWidth: existing.sourcePixelWidth,
            sourcePixelHeight: existing.sourcePixelHeight,
            canvasSize: draft.canvasSize,
            selection: draft.selection,
            annotations: draft.annotations,
            transform: draft.transform,
            watermark: draft.watermark
        )
        guard updatedDocument.isValid, let docData = CaptureDocument.encode(updatedDocument) else {
            return nil
        }
        let width = pointSize.width > 0 ? pointSize.width : CGFloat(image.width) / 2
        let height = pointSize.height > 0 ? pointSize.height : CGFloat(image.height) / 2
        let updated = ShelfEntry(
            id: old.id, fileName: old.fileName, createdAt: old.createdAt,
            pixelWidth: image.width, pixelHeight: image.height,
            pointWidth: Double(width), pointHeight: Double(height),
            revision: Self.nextRevision(old.revision),
            naming: old.naming
        )
        list[index] = updated
        guard let indexData = try? JSONEncoder().encode(list) else { return nil }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        // 2) 两阶段：新成品 / 新源图 / 新文档 / 新索引先全部写进同目录临时文件，全部成功后再提交；
        // 任一准备阶段失败直接清理临时文件，磁盘上旧成品 / 旧文档 / 旧索引完全不动。
        let token = UUID().uuidString
        let stagedFinal = directory.appendingPathComponent(".tshot-shelf-new-\(token).tmp")
        let stagedDoc = directory.appendingPathComponent(".tshot-shelf-doc-\(token).tmp")
        let stagedIndex = directory.appendingPathComponent(".tshot-shelf-index-\(token).tmp")
        let stagedSource = directory.appendingPathComponent(".tshot-shelf-source-\(token).tmp")
        var stagedFiles = [stagedFinal, stagedDoc, stagedIndex]
        if needsSourceConversion { stagedFiles.append(stagedSource) }
        var didCommit = false
        defer {
            if !didCommit {
                for url in stagedFiles { try? fm.removeItem(at: url) }
            }
        }

        guard Self.writePNGAtomically(image, to: stagedFinal) else { return nil }
        do {
            try docData.write(to: stagedDoc, options: .atomic)
            if needsSourceConversion {
                try fm.copyItem(at: finalURL, to: stagedSource)
                do {
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedSource.path)
                } catch {
                    // 权限收紧失败不中止提交（文件仍写在私有暂存目录内），但不能静默吞掉
                    shelfStoreLogger.error("暂存源图收紧为 0600 失败 \(stagedSource.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
                }
            }
            if loadIndex().needsBackup { backupCorruptIndex() }
            try indexData.write(to: stagedIndex, options: .atomic)
        } catch {
            shelfStoreLogger.error("暂存更新准备阶段失败 \(entryID, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            return nil
        }

        // 3) 提交：逐个替换（旧文件先移到备份临时名），任意一步失败按逆序回滚已替换文件，
        // 保证返回 nil 时磁盘上的成品 / 源图 / 文档 / 索引仍是更新前那一份；
        // 回滚本身失败也不再静默（`rollbackReplacedFiles` 记日志并把 `.tshot-shelf-bak-*` 备份留在原处）。
        let backupToken = UUID().uuidString
        let finalBackup = directory.appendingPathComponent(".tshot-shelf-bak-final-\(backupToken).tmp")
        let docBackup = directory.appendingPathComponent(".tshot-shelf-bak-doc-\(backupToken).tmp")
        let indexBackup = directory.appendingPathComponent(".tshot-shelf-bak-index-\(backupToken).tmp")
        let sourceBackup = directory.appendingPathComponent(".tshot-shelf-bak-source-\(backupToken).tmp")
        var committed: [ReplacedFile] = []

        func commitReplacing(_ staged: URL, _ target: URL, backup: URL) -> Bool {
            let hadOriginal = fm.fileExists(atPath: target.path)
            if hadOriginal {
                do {
                    try fm.moveItem(at: target, to: backup)
                } catch {
                    shelfStoreLogger.error("暂存提交失败：无法备份 \(target.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
                    return false
                }
            }
            do {
                try fm.moveItem(at: staged, to: target)
            } catch {
                if hadOriginal {
                    do {
                        try fm.moveItem(at: backup, to: target)
                    } catch {
                        shelfStoreLogger.error("暂存提交失败：无法还原备份 \(backup.path, privacy: .private) → \(target.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）；备份保留在原处")
                    }
                }
                return false
            }
            committed.append(ReplacedFile(target: target, backup: backup, hadOriginal: hadOriginal))
            return true
        }

        var commitOK = commitReplacing(stagedFinal, finalURL, backup: finalBackup)
        if commitOK && needsSourceConversion {
            commitOK = commitReplacing(stagedSource, sourceURL, backup: sourceBackup)
        }
        if commitOK {
            commitOK = commitReplacing(stagedDoc, documentURL(id: entryID), backup: docBackup)
        }
        if commitOK {
            commitOK = commitReplacing(stagedIndex, indexURL, backup: indexBackup)
        }
        guard commitOK else {
            // 回滚失败时未还原的备份（`.tshot-shelf-bak-*`）留在原处，不再删掉兜底证据
            _ = Self.rollbackReplacedFiles(committed, fileManager: fm)
            return nil
        }
        didCommit = true
        for item in committed where item.hadOriginal {
            do {
                try fm.removeItem(at: item.backup)
            } catch {
                shelfStoreLogger.error("暂存提交后清理旧备份失败 \(item.backup.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
            }
        }
        _ = pruneFinalsIfNeeded(protecting: entryID, maxBytes: finalBudgetBytes)
        _ = pruneSourcesIfNeeded(protecting: entryID)
        return updated
    }

    /// 两阶段替换里已经提交的一项：新文件已落到 `target`，旧文件（若有）已挪到 `backup`
    struct ReplacedFile {
        let target: URL
        let backup: URL
        let hadOriginal: Bool
    }

    /// 逆序回滚已经提交的替换：删掉新文件，再把旧文件从备份搬回原位。
    /// 回滚失败不再用 `try?` 静默吞掉：写日志并把没还原的备份路径（`.tshot-shelf-bak-*`）原样留在盘上返回；
    /// 删新文件失败时不强搬备份（会连仅存的旧文件一起毁掉），只记录并保留备份。
    /// - Parameters:
    ///   - committed: 已提交的替换（按提交顺序；回滚按逆序进行）
    ///   - fileManager: 文件系统（单测可注入）
    ///   - log: 失败日志回调（默认写系统日志）
    /// - Returns: 回滚失败 / 未还原的路径列表（未还原的备份或无法删除的新文件）；空 = 全部还原成功
    @discardableResult
    static func rollbackReplacedFiles(_ committed: [ReplacedFile],
                                      fileManager fm: FileManager = .default,
                                      log: (String) -> Void = { shelfStoreLogger.error("\($0, privacy: .private)") }) -> [String] {
        var unresolved: [String] = []
        for item in committed.reversed() {
            if fm.fileExists(atPath: item.target.path) {
                do {
                    try fm.removeItem(at: item.target)
                } catch {
                    let kept = (item.hadOriginal && fm.fileExists(atPath: item.backup.path))
                        ? item.backup.path : item.target.path
                    log("暂存回滚失败：无法删除新文件 \(item.target.path)（\(error.localizedDescription)）；保留备份：\(kept)")
                    unresolved.append(kept)
                    continue
                }
            }
            guard item.hadOriginal else { continue }
            do {
                try fm.moveItem(at: item.backup, to: item.target)
            } catch {
                log("暂存回滚失败：无法还原备份 \(item.backup.path) → \(item.target.path)（\(error.localizedDescription)）；备份保留在原处")
                unresolved.append(item.backup.path)
            }
        }
        return unresolved
    }

    /// 原子写 PNG（临时文件 + 替换）；失败不留半截目标
    private static func writePNGAtomically(_ image: CGImage, to url: URL) -> Bool {
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".tshot-shelf-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL, "public.png" as CFString, 1, nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
    }

    /// 删掉一条目对应的全部文件（成品 PNG + 文档 + 独立源图）；每个路径都过纯文件名校验，
    /// 索引被改坏也删不到暂存目录之外；失败写日志并返回 false（文件本来就不存在算成功）
    @discardableResult
    private func removeFiles(id: String, fileName: String) -> Bool {
        let fm = FileManager.default
        var allRemoved = true
        func removeIfPresent(_ url: URL) {
            do {
                try fm.removeItem(at: url)
            } catch {
                if let cocoa = error as? CocoaError, cocoa.code == .fileNoSuchFile { return }
                shelfStoreLogger.error("暂存删除文件失败 \(url.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
                allRemoved = false
            }
        }
        if let url = containedFileURL(fileName) { removeIfPresent(url) }
        removeIfPresent(documentURL(id: id))
        removeIfPresent(sourceImageURL(id: id))
        return allRemoved
    }

    // MARK: - 源图容量预算（只算独立源图 / 合成底图，不含成品 PNG）

    /// 独立源图文件条目（不含「源图引用成品」的条目；按暂存顺序最新在前）
    private struct ExtraSourceItem {
        let entryID: String
        let sourceFile: String
        let bytes: Int64
    }

    private func extraSourceItems() -> [ExtraSourceItem] {
        let fm = FileManager.default
        var items: [ExtraSourceItem] = []
        for entry in entries() {
            guard let doc = document(for: entry), doc.sourceFileName != entry.fileName,
                  let url = containedImageReferenceURL(doc.sourceFileName) else { continue }
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber else { continue }
            items.append(ExtraSourceItem(entryID: entry.id,
                                         sourceFile: doc.sourceFileName,
                                         bytes: size.int64Value))
        }
        return items
    }

    /// 当前可编辑源图总占用（字节；不含成品 PNG；源图引用成品的条目不计）
    func sourceStorageBytes() -> Int64 {
        extraSourceItems().reduce(Int64(0)) { $0 + $1.bytes }
    }

    /// 超预算清理最旧的源图：删 `{id}.source.png` + `{id}.doc.json`（成品 PNG 保留 → 条目降级只读）。
    /// 保护规则：`protecting` 指定的条目（刚挂载 / 刚更新的）与最新一张带独立源图的条目始终保留，
    /// 即使单张源图本身超过预算也不清（避免刚拍完就不可编辑）；不会发变更通知（由调用方统一发）。
    /// - Parameters:
    ///   - entryID: 本次操作对应的条目（nil = 只保护最新一张源图）
    ///   - maxBytes: nil = 读设置里的容量上限；测试可传小值
    /// - Returns: 被清理的源图条数
    @discardableResult
    func pruneSourcesIfNeeded(protecting entryID: String? = nil, maxBytes: Int? = nil,
                              defaults: UserDefaults = .standard) -> Int {
        withWriteLock {
            let budget = maxBytes ?? Self.loadSourceBudgetBytes(defaults: defaults)
            let items = extraSourceItems()
            var total = items.reduce(Int64(0)) { $0 + $1.bytes }
            guard total > Int64(max(budget, 0)) else { return 0 }
            // items 最新在前：第一项（最新源图）+ 指定保护项不清理
            var protected: Set<String> = []
            if let newest = items.first?.entryID { protected.insert(newest) }
            if let entryID { protected.insert(entryID) }
            var evicted = 0
            let fm = FileManager.default
            for item in items.reversed() {          // 从最旧开始清理
                guard total > Int64(budget) else { break }
                guard !protected.contains(item.entryID) else { continue }
                if let url = containedImageReferenceURL(item.sourceFile) { try? fm.removeItem(at: url) }
                try? fm.removeItem(at: documentURL(id: item.entryID))
                total -= item.bytes
                evicted += 1
            }
            return evicted
        }
    }

    // MARK: - 成品 PNG 容量预算（总字节；源图预算只清源图 / 文档，不动成品）

    /// 当前成品 PNG 总占用（字节；只统计条目引用的合法普通文件）
    func finalStorageBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for entry in entries() {
            guard let url = containedFileURL(entry.fileName),
                  let attributes = try? fm.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let size = attributes[.size] as? NSNumber else { continue }
            total += max(0, size.int64Value)
        }
        return total
    }

    /// 成品 PNG 总字节超预算时从最旧条目开始淘汰（连文档 / 源图一起删，释放源图预算）；
    /// 最新一条与 `protecting` 指定条目始终保留（即使单张已超预算也不删最新）。
    /// 索引写成功后才删文件；不会发变更通知（由调用方统一发）。
    /// - Parameters:
    ///   - entryID: 本次操作对应的条目（nil = 只保护最新一条）
    ///   - maxBytes: 默认 2 GB；测试可传小值
    /// - Returns: 被淘汰的条目数
    @discardableResult
    func pruneFinalsIfNeeded(protecting entryID: String? = nil,
                             maxBytes: Int64 = ShelfStore.defaultFinalBudgetBytes) -> Int {
        withWriteLock {
            let list = entries()
            guard let newest = list.first else { return 0 }
            let fm = FileManager.default
            var sizes: [String: Int64] = [:]
            var total: Int64 = 0
            for entry in list {
                guard let url = containedFileURL(entry.fileName),
                      let attributes = try? fm.attributesOfItem(atPath: url.path),
                      (attributes[.type] as? FileAttributeType) == .typeRegular,
                      let size = attributes[.size] as? NSNumber else { continue }
                let bytes = max(0, size.int64Value)
                sizes[entry.id] = bytes
                total += bytes
            }
            let budget = max(0, maxBytes)
            guard total > budget else { return 0 }
            var protected: Set<String> = [newest.id]
            if let entryID { protected.insert(entryID) }
            var evicted: [ShelfEntry] = []
            var evictedIDs = Set<String>()
            // 列表最新在前：从最旧（末尾）往前淘汰；保护最新一条与本次操作条目
            for entry in list.reversed() {
                guard total > budget else { break }
                guard !protected.contains(entry.id) else { continue }
                evictedIDs.insert(entry.id)
                evicted.append(entry)
                total -= sizes[entry.id] ?? 0
            }
            guard !evicted.isEmpty else { return 0 }
            let kept = list.filter { !evictedIDs.contains($0.id) }
            guard saveEntries(kept) else { return 0 }
            for entry in evicted {
                removeFiles(id: entry.id, fileName: entry.fileName)
            }
            return evicted.count
        }
    }

    /// 启动 / 手动回收暂存目录里的孤儿文件：索引可正常读取时，把顶层不再被任何条目引用的
    /// 成品 `*.png` / 文档 `*.doc.json` / 源图 `*.source.png` 移到 `orphans/` 子目录（保留可找回，不直接删）；
    /// 只处理早于 `olderThan`（默认 24 小时）的普通文件，跳过隐藏临时文件（`.` 开头）、子目录与正在写入的新文件；
    /// 索引损坏 / 有条目被丢弃（需要备份）时直接跳过，避免把暂时读不到引用的旧图全搬走。
    /// - Returns: 被移走的孤儿文件数
    @discardableResult
    func reclaimOrphans(olderThan maxAge: TimeInterval = 24 * 60 * 60,
                        now: Date = Date(),
                        fileManager fm: FileManager = .default) -> Int {
        withWriteLock {
            let loaded = loadIndex()
            guard !loaded.needsBackup else { return 0 }
            var referenced = Set<String>()
            for entry in loaded.entries {
                referenced.insert(entry.fileName.lowercased())
                referenced.insert(documentURL(id: entry.id).lastPathComponent.lowercased())
                referenced.insert(sourceImageURL(id: entry.id).lastPathComponent.lowercased())
            }
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return 0 }
            let threshold = max(maxAge, 0)
            let orphanDir = directory.appendingPathComponent("orphans", isDirectory: true)
            var moved = 0
            for name in names {
                guard Self.isSafeFileName(name) || Self.isSafeDocFileName(name) || Self.isSafeSourceFileName(name),
                      !referenced.contains(name.lowercased()) else { continue }
                let url = directory.appendingPathComponent(name)
                guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                      (attributes[.type] as? FileAttributeType) == .typeRegular,
                      let modified = attributes[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) >= threshold else { continue }
                do {
                    try fm.createDirectory(at: orphanDir, withIntermediateDirectories: true)
                    var target = orphanDir.appendingPathComponent(name)
                    if fm.fileExists(atPath: target.path) {
                        let stamp = Int(now.timeIntervalSince1970)
                        target = orphanDir.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(8))-\(name)")
                    }
                    try fm.moveItem(at: url, to: target)
                    moved += 1
                } catch {
                    continue
                }
            }
            return moved
        }
    }

    /// 设置页调整上限 / 手动清理（Enforce）入口：按当前设置清理超预算的最旧源图并发通知刷新历史窗口
    @discardableResult
    func enforceSourceBudget(protecting entryID: String? = nil,
                             defaults: UserDefaults = .standard) -> Int {
        let evicted = pruneSourcesIfNeeded(protecting: entryID, maxBytes: nil, defaults: defaults)
        if evicted > 0 { postDidChange() }
        return evicted
    }

    private func postDidChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    /// 读回某条暂存的图片；文件丢了 / 损坏 / 文件名不合法返回 nil
    func image(for entry: ShelfEntry) -> CGImage? {
        guard let url = containedFileURL(entry.fileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, Self.decodeOptions) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, Self.decodeOptions)
    }

    /// 条目的成品 PNG 在暂存目录里的 URL（不读文件）：
    /// 贴图走 helper 子进程解码，主进程直接把路径传过去，不必先把整幅解进内存
    func fileURL(for entry: ShelfEntry) -> URL? {
        containedFileURL(entry.fileName)
    }

    /// 按 id 读图片（菜单操作用）
    func image(id: String) -> CGImage? {
        guard let entry = entries().first(where: { $0.id == id }) else { return nil }
        return image(for: entry)
    }

    /// 读缩略图：ImageIO 直接按最长边缩到 maxPixel，不把整张原图解码进内存
    /// （菜单 / 历史网格用；原图可能是一屏 4K 或几万像素的长图）
    func thumbnail(for entry: ShelfEntry, maxPixel: Int = 96) -> CGImage? {
        guard maxPixel > 0, let url = containedFileURL(entry.fileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, Self.decodeOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCache: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 按 id 读缩略图
    func thumbnail(id: String, maxPixel: Int = 96) -> CGImage? {
        guard let entry = entries().first(where: { $0.id == id }) else { return nil }
        return thumbnail(for: entry, maxPixel: maxPixel)
    }

    /// 菜单等「会被反复重建」场景用的缩略图：解码一次后按 `ShelfThumbnailCache.shared` 缓存（只存 maxPixel 级小图）。
    /// 注意：每次未命中仍会让 ImageIO 全尺寸解 PNG（4K 图临时 ~4MB 大块，释放后页留在 malloc 里直到进程退出），
    /// **不要**在启动路径（`applicationDidFinishLaunching`）对整库调用——真实 10 条暂存会把 idle 抬高 ~7–8MB；
    /// 等「最近截图」子菜单真正展开（`menuNeedsUpdate`）时再调。
    func cachedThumbnail(for entry: ShelfEntry, maxPixel: Int = 72) -> CGImage? {
        guard maxPixel > 0 else { return nil }
        let key = ShelfThumbnailCache.key(id: entry.id, revision: entry.revision, maxPixel: maxPixel)
        if let hit = ShelfThumbnailCache.shared.image(forKey: key) { return hit }
        guard let thumb = thumbnail(for: entry, maxPixel: maxPixel) else { return nil }
        ShelfThumbnailCache.shared.store(thumb, forKey: key)
        return thumb
    }

    /// 删掉一条暂存（索引 + 成品 / 文档 / 源图文件）；
    /// 不存在 / 索引写失败 / 文件删不掉都返回 false（失败写日志，调用方据此提示用户）
    @discardableResult
    func remove(id: String) -> Bool {
        let outcome = withWriteLock { () -> (posts: Bool, filesRemoved: Bool) in
            var list = entries()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return (false, false) }
            let entry = list.remove(at: index)
            // 先写索引再删文件：索引写失败时条目与文件都还在，不会留下「索引里有、文件已经没了」的幽灵条目
            guard saveEntries(list) else { return (false, false) }
            return (true, removeFiles(id: entry.id, fileName: entry.fileName))
        }
        if outcome.posts { postDidChange() }
        return outcome.filesRemoved
    }

    /// 清空全部暂存（索引 + 所有成品 / 文档 / 源图）。
    /// 先备份坏索引（若当前索引损坏 / 有条目解码失败）再删；索引删不掉就不动文件（否则索引还在却把图片删了，条目变成幽灵）。
    /// - Returns: 是否全部删干净（索引删不掉 / 有暂存文件删不掉 → false，调用方应提示用户）
    @discardableResult
    func clear() -> Bool {
        let allRemoved = withWriteLock { () -> Bool in
            let fm = FileManager.default
            let loaded = loadIndex()
            if loaded.needsBackup {
                backupCorruptIndex()
            }
            var allRemoved = true
            if fm.fileExists(atPath: indexURL.path) {
                do {
                    try fm.removeItem(at: indexURL)
                } catch {
                    shelfStoreLogger.error("清空暂存：删除索引失败 \(indexURL.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）；暂存文件保留")
                    allRemoved = false
                }
            }
            guard !fm.fileExists(atPath: indexURL.path) else { return false }
            for entry in loaded.entries {
                if !removeFiles(id: entry.id, fileName: entry.fileName) { allRemoved = false }
            }
            // 坏索引 / 孤儿残留：按已知安全文件名扫描顶层目录一并清掉（不碰 index.corrupt-* 备份与隐藏临时文件）
            do {
                let names = try fm.contentsOfDirectory(atPath: directory.path)
                for name in names {
                    guard Self.isSafeFileName(name) || Self.isSafeDocFileName(name) || Self.isSafeSourceFileName(name) else {
                        continue
                    }
                    let url = directory.appendingPathComponent(name)
                    do {
                        try fm.removeItem(at: url)
                    } catch {
                        if let cocoa = error as? CocoaError, cocoa.code == .fileNoSuchFile { continue }
                        shelfStoreLogger.error("清空暂存：删除残留文件失败 \(url.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
                        allRemoved = false
                    }
                }
            } catch {
                // 暂存目录还没建过不算失败
                if fm.fileExists(atPath: directory.path) {
                    shelfStoreLogger.error("清空暂存：无法读取暂存目录 \(directory.path, privacy: .private)（\(error.localizedDescription, privacy: .private)）")
                    allRemoved = false
                }
            }
            return allRemoved
        }
        postDidChange()
        return allRemoved
    }

    // MARK: - 并发互斥（索引「整份读 → 改 → 整份写」的临界区）

    /// 暂存索引 / 文件的写锁。
    ///
    /// 为什么必须互斥：`add` / `finalizeAdd` / `updateDocument` / `remove` / `clear` / `reclaimOrphans` /
    /// `prune*` 都是「整份读索引 → 改 → 整份写回 index.json」。写的人分两路：
    /// - 后台：截图 / 长截图在 `CaptureOutputWork.shelfQueue` 上串行调用；
    /// - 主线程：历史重编辑（`DocumentEditFlowController`）、历史窗口删除（`HistoryWindowController`）、
    ///   状态栏菜单增删（`AppDelegate+Menu`）、设置页清理（`SettingsWindowController`）**直接**调用，不走那条队列。
    /// 两路并发时后写的会用自己读到的旧列表覆盖先写的：刚截的图从历史列表 / 暂存菜单里消失
    /// （PNG 于是变孤儿，还会被 `reclaimOrphans` 挪进 `orphans/`），或丢掉 `revision +1` 让历史缩略图不刷新。
    ///
    /// 为什么挂在类型上：`ShelfStore` 是 struct，每个调用点都 `ShelfStore()` 新建一个实例，
    /// 实例属性各锁各的等于没锁 —— 必须所有实例共用同一把。
    /// 为什么用递归锁：入口内部会继续调 `entries()` / `document(for:)` / `pruneFinalsIfNeeded` 等
    /// 已上同一把锁的方法（同一线程重入），递归锁不会自锁死。
    /// 为什么只读查询不加锁：索引与文件都是原子写（`Data.write(options: .atomic)` / 临时文件 + 替换），
    /// 读者看到的要么是旧的一份、要么是新的一份，不会读到半截；不加锁也就不会让主线程刷菜单 / 历史网格时被后台写盘卡住。
    /// 持锁期间不回调外部：变更通知统一在**锁外**发（见各入口的 `postDidChange()`）。
    private static let writeLock = NSRecursiveLock()

    /// 在写锁内执行「读索引 → 改 → 写索引」（可嵌套重入；`body` 内不要回调外部、不要做 `DispatchQueue.*.sync`）
    private func withWriteLock<T>(_ body: () -> T) -> T {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        return body()
    }
}
