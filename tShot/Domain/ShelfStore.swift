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
        // `../x.png` 这类值能读写 / 删到暂存目录之外。不是纯文件名 → 抛错，让上层只丢这一条（其余条目照旧可用）。
        guard ShelfStore.isSafeFileName(rawID), ShelfStore.isSafeFileName(rawFileName) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath + [CodingKeys.fileName],
                      debugDescription: "id / fileName 不是纯文件名")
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
        // 老索引没有 revision → 1；写坏成 <= 0 也归 1
        let rawRevision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        revision = max(1, rawRevision)
        // 老索引没有 naming / 字段类型坏 → nil（回退 .empty）；内部字段由 FileNameContext 宽松解码
        naming = (try? c.decode(FileNameContext.self, forKey: .naming)) ?? nil
    }

    var pointSize: CGSize { CGSize(width: pointWidth, height: pointHeight) }

    /// 还原命名上下文（没有存过 → 空上下文）
    var namingContext: FileNameContext { naming ?? .empty }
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
    static let minSourceBudgetBytes = 256 * 1024 * 1024
    static let maxSourceBudgetBytes = 4096 * 1024 * 1024
    static let sourceBudgetOptionsBytes: [Int] = [
        256 * 1024 * 1024, 512 * 1024 * 1024, 1024 * 1024 * 1024,
        2048 * 1024 * 1024, 4096 * 1024 * 1024
    ]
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

    /// 纯文件名判定：非空、不含路径分隔符、不是 `.` / `..`、等于自己的 lastPathComponent。
    /// 索引里的 `id` / `fileName` 会被直接拼成暂存目录里的路径（历史窗口、文档读写、删除都在拼），
    /// 只有纯文件名才保证落点始终在暂存目录内 → 不合法就把整条丢弃。
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\0") else { return false }
        return (name as NSString).lastPathComponent == name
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
        var dropped = 0
        for item in lossy {
            guard let entry = item.entry else {
                dropped += 1
                continue
            }
            // 重复 id 只留先出现的（最新在前）：下游拿 id 建字典（历史窗口）时才不会 trap
            guard seen.insert(entry.id).inserted else {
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
            return false
        }
    }

    /// 把当前（坏掉的）index.json 另存为 `index.corrupt-<毫秒时间戳>.json`；
    /// 同名已存在时追加序号，避免连坏两次时把上一份证据覆盖掉。
    private func backupCorruptIndex() {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        // 只备份普通文件（index.json 若被一个目录占住，复制它没有意义）
        guard fm.fileExists(atPath: indexURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        var name = "index.corrupt-\(stamp).json"
        var attempt = 1
        while fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = "index.corrupt-\(stamp)-\(attempt).json"
            attempt += 1
        }
        try? fm.copyItem(at: indexURL, to: directory.appendingPathComponent(name))
    }

    /// 存入一张截图：写 PNG → 插到最前 → 超出 `maxCount` 删最旧（连文件）。
    /// `pointSize` 传 .zero 时按 1/2 像素尺寸兜底（Retina 2x 截图 ≈ 原点数）。写盘失败返回 nil。
    @discardableResult
    func add(image: CGImage, pointSize: CGSize, createdAt: Date = Date(),
             maxCount: Int = ShelfStore.loadMaxCount(),
             naming: FileNameContext = .empty) -> ShelfEntry? {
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
                           naming: naming)
    }

    /// 直接给已经编码好的 PNG 数据入库（复制到剪贴板时顺手复用那份 PNG，别整幅再编码一次）
    @discardableResult
    func add(pngData: Data, pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
             createdAt: Date = Date(), maxCount: Int = ShelfStore.loadMaxCount(),
             naming: FileNameContext = .empty) -> ShelfEntry? {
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
                               naming: naming)
        } catch {
            return nil
        }
    }

    /// 文件写好后的统一收尾：建条目 → 插到最前 → 存索引 → 超上限删最旧 → 发变更通知
    private func finalizeAdd(id: String, fileName: String,
                             pixelWidth: Int, pixelHeight: Int, pointSize: CGSize,
                             createdAt: Date, maxCount: Int,
                             naming: FileNameContext = .empty) -> ShelfEntry? {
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
        postDidChange()
        return entry
    }

    // MARK: - 路径拼装（全部收敛到这里，防止拼到暂存目录之外）

    /// 非法文件名时用的哨兵 URL：暂存目录内一个必然不存在的名字 —— 读它当缺失、删它是空操作，
    /// 绝不越出暂存目录（替代把 `../x` 直接拼进路径的做法）。
    private var rejectedURL: URL { directory.appendingPathComponent(".tshot-rejected-path") }

    /// 合法纯文件名 → 暂存目录内的 URL；不合法（含 `/`、`.`、`..`）→ nil，拒绝拼到目录外
    private func containedFileURL(_ fileName: String) -> URL? {
        guard Self.isSafeFileName(fileName) else { return nil }
        return directory.appendingPathComponent(fileName)
    }

    // MARK: - 可编辑文档（`{id}.doc.json` + 可选未标注源图 `{id}.source.png`）

    /// 文档在暂存目录里的文件名（`{id}.doc.json`）；id 非法 → 哨兵路径（读写都当缺失，不越界）
    func documentURL(id: String) -> URL {
        containedFileURL("\(id).doc.json") ?? rejectedURL
    }

    /// 独立源图在暂存目录里的文件名（`{id}.source.png`）；id 非法 → 哨兵路径
    func sourceImageURL(id: String) -> URL {
        containedFileURL("\(id).source.png") ?? rejectedURL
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

    /// 是否可进历史编辑器（文档合法且引用的源图文件实际存在）
    func hasDocument(id: String) -> Bool {
        guard let entry = entries().first(where: { $0.id == id }),
              let document = document(for: entry),
              let sourceURL = containedFileURL(document.sourceFileName) else { return false }
        return FileManager.default.fileExists(atPath: sourceURL.path)
    }

    /// 是否可进历史编辑器且未超过大图保护阈值（历史窗口 / 菜单据此置灰；超大图条目只读）
    func canEditDocument(id: String) -> Bool {
        guard let entry = entries().first(where: { $0.id == id }),
              let document = document(for: entry),
              let sourceURL = containedFileURL(document.sourceFileName) else { return false }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return false }
        return CaptureEditorPolicy.canEdit(width: document.sourcePixelWidth,
                                           height: document.sourcePixelHeight)
    }

    /// 读文档引用的未标注源图；缺失 / 损坏 / 像素尺寸与文档不符 → nil
    func sourceImage(for document: CaptureDocument) -> CGImage? {
        guard let url = containedFileURL(document.sourceFileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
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
                transform: draft.transform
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
                transform: draft.transform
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
        postDidChange()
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
                        for entryID: String) -> ShelfEntry? {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == entryID }),
              let existing = document(for: list[index]) else { return nil }
        guard image.width > 0, image.height > 0,
              draft.canvasSize.width > 0, draft.canvasSize.height > 0 else { return nil }
        // 成品路径（entries() 已校验过 fileName 是纯文件名，这里再收敛一次拼装，绝不落到目录外）
        guard let finalURL = containedFileURL(list[index].fileName) else { return nil }

        // 1) 源图原本指回成品：先转存成独立源图，再覆盖成品
        var sourceFileName = existing.sourceFileName
        if sourceFileName == list[index].fileName {
            let sourceURL = sourceImageURL(id: entryID)
            do {
                if FileManager.default.fileExists(atPath: sourceURL.path) {
                    try FileManager.default.removeItem(at: sourceURL)
                }
                try FileManager.default.copyItem(at: finalURL, to: sourceURL)
            } catch {
                return nil
            }
            sourceFileName = sourceURL.lastPathComponent
        }

        let updatedDocument = CaptureDocument(
            sourceFileName: sourceFileName,
            sourcePixelWidth: existing.sourcePixelWidth,
            sourcePixelHeight: existing.sourcePixelHeight,
            canvasSize: draft.canvasSize,
            selection: draft.selection,
            annotations: draft.annotations,
            transform: draft.transform
        )
        guard updatedDocument.isValid, let docData = CaptureDocument.encode(updatedDocument) else {
            return nil
        }

        // 2) 新成品先写临时文件，再原子替换（写失败不动旧成品）
        guard Self.writePNGAtomically(image, to: finalURL) else { return nil }

        // 3) 文档 + 条目元数据（宽高随旋转 / 裁剪变化，revision +1）
        do {
            try docData.write(to: documentURL(id: entryID), options: .atomic)
        } catch {
            return nil
        }
        let old = list[index]
        let width = pointSize.width > 0 ? pointSize.width : CGFloat(image.width) / 2
        let height = pointSize.height > 0 ? pointSize.height : CGFloat(image.height) / 2
        let updated = ShelfEntry(
            id: old.id, fileName: old.fileName, createdAt: old.createdAt,
            pixelWidth: image.width, pixelHeight: image.height,
            pointWidth: Double(width), pointHeight: Double(height),
            revision: old.revision + 1,
            naming: old.naming
        )
        list[index] = updated
        // 索引写失败要能看到（以前 `try?` 静默吞掉）：成品 / 文档已替换但元数据没落盘 → 报 nil
        guard saveEntries(list) else { return nil }
        _ = pruneSourcesIfNeeded(protecting: entryID)
        postDidChange()
        return updated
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
    /// 索引被改坏也删不到暂存目录之外
    private func removeFiles(id: String, fileName: String) {
        let fm = FileManager.default
        if let url = containedFileURL(fileName) { try? fm.removeItem(at: url) }
        try? fm.removeItem(at: documentURL(id: id))
        try? fm.removeItem(at: sourceImageURL(id: id))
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
                  let url = containedFileURL(doc.sourceFileName) else { continue }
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
            if let url = containedFileURL(item.sourceFile) { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: documentURL(id: item.entryID))
            total -= item.bytes
            evicted += 1
        }
        return evicted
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
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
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
        guard maxPixel > 0, let url = containedFileURL(entry.fileName),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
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

    /// 删掉一条暂存（索引 + 成品 / 文档 / 源图文件）；不存在 / 索引写失败返回 false
    @discardableResult
    func remove(id: String) -> Bool {
        var list = entries()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
        let entry = list.remove(at: index)
        // 先写索引再删文件：索引写失败时条目与文件都还在，不会留下「索引里有、文件已经没了」的幽灵条目
        guard saveEntries(list) else { return false }
        removeFiles(id: entry.id, fileName: entry.fileName)
        postDidChange()
        return true
    }

    /// 清空全部暂存（索引 + 所有成品 / 文档 / 源图）。
    /// 先删索引：索引删不掉就不动文件（否则索引还在却把图片删了，条目变成幽灵）
    func clear() {
        let fm = FileManager.default
        let list = entries()
        if fm.fileExists(atPath: indexURL.path) {
            try? fm.removeItem(at: indexURL)
        }
        guard !fm.fileExists(atPath: indexURL.path) else { return }
        for entry in list {
            removeFiles(id: entry.id, fileName: entry.fileName)
        }
        postDidChange()
    }

}
