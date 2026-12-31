import Foundation
import os

private let sandboxMigrationLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot",
                                             category: "SandboxMigration")

/// 双变体（direct 非沙盒 / store 沙盒）共用同一 bundle id 后，**非沙盒的 direct 版首次启动**时把旧
/// App Sandbox 容器里的偏好与数据**一次性复制**到非沙盒位置（只迁一次、只复制不删旧容器、可回退）。
///
/// 位置（都以真实文件系统为准）：
/// - 旧容器：`~/Library/Containers/io.github.gabinlin1990.tshot/Data/`
///   - 偏好：`Library/Preferences/io.github.gabinlin1990.tshot.plist`（只取 `tShot.*` 键）
///   - 数据：`Library/Application Support/tShot/`（`shelf/`、`watermarks/`、`font-cache.json` 等全部内容）
/// - 目标：标准 `UserDefaults`（默认 `.standard`）与 `~/Library/Application Support/tShot/`
///
/// 运行条件：**非沙盒** + **旧容器存在** + **还没迁过**。沙盒运行（store 版）永远不跑；全新安装没有旧容器也不跑。
/// 读取被 TCC 拒绝 / I/O 失败时安静放弃（不崩、不弹窗），不写该阶段的完成标记，下次启动再试。
///
/// 两个阶段各自有完成标记（可独立重试 / 独立幂等）：
/// - 偏好：目标 UserDefaults 的 `tShot.sandboxMigration.v1`（Bool）
/// - 数据：目标 `Application Support/tShot/.sandbox-migration-v1`（标记文件）
///
/// 偏好合并语义：只迁 `tShot.*` 前缀的键；**目标已有值的一律保留**（不覆盖新数据），目标缺的键才补上旧值。
/// 数据复制语义：整棵 `Application Support/tShot/` 逐项复制；**目标已有文件不覆盖**；文件先复制到目标目录里的
/// 临时名（`.原名.migrating-<uuid>`）再 `moveItem` 到最终名（不留半成品），失败清理临时文件且不写完成标记；
/// 符号链接不跟着复制。只复制、不动旧容器里的任何东西。
///
/// 例外：两份**索引文件**（`shelf/index.json`、`watermarks/library.json`）目标已存在时不整份跳过，而是
/// **条目合并**——否则容器里已复制的暂存图片 / 水印资产没有索引条目引用，历史窗 / 水印库里看不见。
/// 合并规则：`shelf/index.json` 目标 / 容器条目去重后按 `createdAt` **降序**（最新在前，同一时间戳稳定保持
/// 「目标在前、容器按原顺序」）——`ShelfStore` 约定 `entries().first` 是最新（新条目 `insert(at: 0)`、超
/// `maxCount` 从末尾淘汰、`pruneFinalsIfNeeded` 保护 `items.first`），所以合并结果必须按时间排，不能把旧
/// 条目留在最前；`watermarks/library.json` 条目没有时间戳，仍保留目标现有顺序、容器缺的按原顺序追加。
/// 重复 id（shelf 另有重复 fileName，大小写不敏感）以目标为准；引用的文件不在目标目录的条目不追加
/// （不造幽灵条目）；结果原子写（`.atomic`：临时文件 + rename），解析失败保守保留目标原样，写入失败按失败
/// 处理（不写标记、下次重试）。合并幂等：追加过的条目下次都在目标里 → 没有新增就不写盘（不改字节）。
enum SandboxMigration {
    /// 双变体共用 bundle id（旧沙盒容器目录名 / 旧偏好 plist 文件名）
    static let bundleIdentifier = "io.github.gabinlin1990.tshot"
    /// 偏好迁移完成标记（写进目标 UserDefaults）
    static let preferencesMarkerKey = "tShot.sandboxMigration.v1"
    /// 数据迁移完成标记（目标 `Application Support/tShot/` 下的标记文件）
    static let dataMarkerFileName = ".sandbox-migration-v1"
    /// 只迁移这个前缀的偏好键
    static let preferenceKeyPrefix = "tShot."

    /// 旧容器 Data 目录（相对用户主目录）
    static let containerDataRelativePath = "Library/Containers/\(bundleIdentifier)/Data"
    /// 旧容器内偏好 plist（相对旧容器 Data）
    static let containerPreferencesRelativePath = "Library/Preferences/\(bundleIdentifier).plist"
    /// 旧容器内 tShot 数据目录（相对旧容器 Data）
    static let containerApplicationSupportRelativePath = "Library/Application Support/tShot"
    /// 暂存索引（相对 `Application Support/tShot`；`ShelfStore` 写 JSON 数组 `[ShelfEntry]`）——目标已有也要做条目合并
    static let shelfIndexRelativePath = "shelf/index.json"
    /// 水印库索引（相对 `Application Support/tShot`；`WatermarkLibrary` 写版本化信封 `{version, entries}`）——同上
    static let watermarkLibraryRelativePath = "watermarks/library.json"

    /// 注入点（测试传临时目录 / 单独 suite 的 UserDefaults / 模拟沙盒；也便于将来加 TSHOT_TEST_* 钩子）
    struct Configuration {
        /// 旧沙盒容器 Data 目录（`.../Containers/<bundleID>/Data`）
        var containerDataDirectory: URL
        /// 目标数据目录（`~/Library/Application Support/tShot`）
        var targetSupportDirectory: URL
        /// 目标偏好（默认 `UserDefaults.standard`）
        var defaults: UserDefaults
        var fileManager: FileManager = .default
        /// 当前进程是否在 App Sandbox 里（`OutputPreferencesStore.isSandboxed`）
        var isSandboxed: Bool
    }

    /// 偏好阶段结果
    enum PreferencesOutcome: Equatable {
        case notAttempted
        /// 已有完成标记（之前迁过）
        case alreadyDone
        /// 旧偏好 plist 不存在（无偏好可迁；不写标记，下次再探）
        case noSource
        /// 读取 / 解析失败（TCC 拒绝 / 损坏）：本轮放弃、不写标记，下次再试
        case deferred(reason: String)
        /// 已合并：补上的键数 + 目标已有而保留的键数
        case merged(copied: Int, keptExisting: Int)
    }

    /// 数据阶段结果
    enum DataOutcome: Equatable {
        case notAttempted
        case alreadyDone
        /// 旧容器里没有 `Application Support/tShot`（无数据可迁；不写标记，下次再探）
        case noSource
        /// 有文件复制失败（临时文件已清、不写标记，下次重试；之前已复制成功的保持不变、已有的不覆盖）
        case deferred(reason: String, filesCopied: Int, keptExisting: Int, failedFiles: Int)
        /// 已完成：本次复制的文件数 + 目标已有而跳过的文件数
        case copied(files: Int, keptExisting: Int)
    }

    /// 索引文件条目合并的纯计算结果（写盘前）
    enum IndexMergePlan: Equatable {
        /// 有新条目要追加：要写回的索引数据 + 追加条数 + 跳过条数（重复 id / fileName、引用文件不在目标）
        case append(data: Data, added: Int, skipped: Int)
        /// 没有新条目（目标已覆盖容器索引）→ 目标文件原样不动
        case unchanged(skipped: Int)
        /// 容器索引解析不了 → 目标原样不动
        case sourceUnreadable
        /// 目标索引解析不了 → 目标原样不动（保守：不覆盖坏索引，交给 `ShelfStore` / `WatermarkLibrary` 自己的处理）
        case targetUnreadable
        /// 合并结果编码失败（理论上不会发生）→ 目标原样不动
        case encodeFailed
    }

    /// 本次迁移对两份索引文件做条目合并的摘要（标记文件 / 日志 / 单测断言用）
    struct IndexMergeSummary: Equatable {
        /// `shelf/index.json` 追加的条目数
        var shelfAdded = 0
        /// `shelf/index.json` 跳过的条目数（重复 id / fileName、引用文件不在目标、坏条目）
        var shelfSkipped = 0
        /// `shelf/index.json` 没合并成的原因（容器 / 目标索引解析不了等）
        var shelfNote: String?
        /// `watermarks/library.json` 追加的条目数
        var watermarkAdded = 0
        /// `watermarks/library.json` 跳过的条目数
        var watermarkSkipped = 0
        /// `watermarks/library.json` 没合并成的原因
        var watermarkNote: String?

        /// 两份索引都没碰过（既没追加也没备注）
        var isEmpty: Bool {
            shelfAdded == 0 && shelfSkipped == 0 && shelfNote == nil
                && watermarkAdded == 0 && watermarkSkipped == 0 && watermarkNote == nil
        }

        /// 追加的条目总数（写进数据完成标记）
        var addedTotal: Int { shelfAdded + watermarkAdded }

        var logDescription: String {
            var parts: [String] = []
            if shelfAdded > 0 || shelfSkipped > 0 || shelfNote != nil {
                var text = "shelf 索引 +\(shelfAdded) 条"
                if shelfSkipped > 0 { text += "，跳过 \(shelfSkipped) 条" }
                if let shelfNote { text += "（\(shelfNote)）" }
                parts.append(text)
            }
            if watermarkAdded > 0 || watermarkSkipped > 0 || watermarkNote != nil {
                var text = "水印库索引 +\(watermarkAdded) 条"
                if watermarkSkipped > 0 { text += "，跳过 \(watermarkSkipped) 条" }
                if let watermarkNote { text += "（\(watermarkNote)）" }
                parts.append(text)
            }
            return parts.joined(separator: "；")
        }
    }

    enum Status: Equatable {
        /// 沙盒运行（store 变体）：永远不迁移
        case skippedSandboxed
        /// 非沙盒但找不到旧沙盒容器（全新安装 / 已清理）：不迁移
        case skippedNoContainer
        /// 两个完成标记都在：已迁过，本次什么都没做
        case alreadyMigrated
        /// 本次执行且没有失败
        case migrated
        /// 有阶段读取 / 写入失败（典型：容器数据被 TCC 拒绝 / 权限不足）：安静放弃，下次启动再试
        case deferred
    }

    struct Report: Equatable {
        var status: Status
        var preferences: PreferencesOutcome
        var data: DataOutcome
        /// 本次对两份索引文件做条目合并的摘要（没有需要合并的索引时保持空值）
        var indexMerge = IndexMergeSummary()

        /// 记日志用的一行摘要
        var logDescription: String {
            switch status {
            case .skippedSandboxed: return "跳过：沙盒运行（store 变体）"
            case .skippedNoContainer: return "跳过：找不到旧沙盒容器"
            case .alreadyMigrated: return "跳过：已迁移过（偏好与数据完成标记都在）"
            case .migrated, .deferred: break
            }
            var parts: [String] = []
            switch preferences {
            case .notAttempted: parts.append("偏好：未尝试")
            case .alreadyDone: parts.append("偏好：已迁过")
            case .noSource: parts.append("偏好：旧 plist 不存在")
            case .deferred(let reason): parts.append("偏好：本轮放弃（\(reason)）")
            case .merged(let copied, let kept): parts.append("偏好：补上 \(copied) 键，保留已有 \(kept) 键")
            }
            switch data {
            case .notAttempted: parts.append("数据：未尝试")
            case .alreadyDone: parts.append("数据：已迁过")
            case .noSource: parts.append("数据：旧数据目录不存在")
            case .deferred(let reason, let copied, let kept, let failed):
                parts.append("数据：复制 \(copied) / 保留已有 \(kept) / 失败 \(failed)（\(reason)）")
            case .copied(let files, let kept): parts.append("数据：复制 \(files) 文件，保留已有 \(kept) 文件")
            }
            let indexText = indexMerge.logDescription
            if !indexText.isEmpty { parts.append("索引合并：\(indexText)") }
            return (status == .deferred ? "本轮放弃，下次重试 —— " : "完成 —— ") + parts.joined(separator: "；")
        }
    }

    // MARK: - 入口

    /// 启动早期调用（`main.swift` 里、`AppDelegate()` 构造与任何偏好 / `ShelfStore` / 字体缓存 / 通知读取之前）。
    /// 只记日志，不弹窗、失败不崩。
    @discardableResult
    static func runAtLaunch(environment: [String: String] = ProcessInfo.processInfo.environment,
                            fileManager: FileManager = .default,
                            defaults: UserDefaults = .standard) -> Report {
        let home = fileManager.homeDirectoryForCurrentUser
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let configuration = Configuration(
            containerDataDirectory: home.appendingPathComponent(containerDataRelativePath, isDirectory: true),
            targetSupportDirectory: applicationSupport.appendingPathComponent("tShot", isDirectory: true),
            defaults: defaults,
            fileManager: fileManager,
            isSandboxed: OutputPreferencesStore.isSandboxed(environment: environment)
        )
        let report = migrateIfNeeded(configuration)
        switch report.status {
        case .migrated:
            sandboxMigrationLogger.info("沙盒容器迁移：\(report.logDescription, privacy: .public)")
        case .deferred:
            sandboxMigrationLogger.notice("沙盒容器迁移：\(report.logDescription, privacy: .public)")
        case .skippedSandboxed, .skippedNoContainer, .alreadyMigrated:
            sandboxMigrationLogger.debug("沙盒容器迁移：\(report.logDescription, privacy: .public)")
        }
        return report
    }

    /// 纯逻辑入口（可注入路径 / UserDefaults / FileManager / 沙盒标志）
    static func migrateIfNeeded(_ configuration: Configuration) -> Report {
        if configuration.isSandboxed {
            return Report(status: .skippedSandboxed, preferences: .notAttempted, data: .notAttempted)
        }
        let fm = configuration.fileManager
        guard fm.fileExists(atPath: configuration.containerDataDirectory.path) else {
            return Report(status: .skippedNoContainer, preferences: .notAttempted, data: .notAttempted)
        }
        let dataMarkerURL = configuration.targetSupportDirectory.appendingPathComponent(dataMarkerFileName, isDirectory: false)
        let preferencesDone = configuration.defaults.bool(forKey: preferencesMarkerKey)
        let dataDone = fm.fileExists(atPath: dataMarkerURL.path)
        if preferencesDone && dataDone {
            return Report(status: .alreadyMigrated, preferences: .alreadyDone, data: .alreadyDone)
        }

        let preferences = migratePreferences(configuration)
        let (data, indexMerge) = migrateDataWithSummary(configuration)

        let status: Status
        switch (preferences, data) {
        case (.deferred, _), (_, .deferred):
            status = .deferred
        default:
            status = .migrated
        }
        return Report(status: status, preferences: preferences, data: data, indexMerge: indexMerge)
    }

    // MARK: - 偏好（旧 plist → 目标 UserDefaults，只补缺、保留目标已有）

    static func migratePreferences(_ configuration: Configuration) -> PreferencesOutcome {
        let defaults = configuration.defaults
        if defaults.bool(forKey: preferencesMarkerKey) { return .alreadyDone }
        let plistURL = configuration.containerDataDirectory
            .appendingPathComponent(containerPreferencesRelativePath, isDirectory: false)
        // 容器数据受保护时 fileExists 可能为 false 也可能 true 但读取 EPERM：两种情况都不写完成标记
        guard configuration.fileManager.fileExists(atPath: plistURL.path) else { return .noSource }

        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            return .deferred(reason: "读取旧偏好 plist 失败：\(error.localizedDescription)")
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return .deferred(reason: "旧偏好 plist 不是字符串键字典")
        }

        var copied = 0
        var keptExisting = 0
        for (key, value) in dictionary {
            guard key.hasPrefix(preferenceKeyPrefix), key != preferencesMarkerKey else { continue }
            if defaults.object(forKey: key) != nil {
                keptExisting += 1
                continue
            }
            defaults.set(value, forKey: key)
            copied += 1
        }
        defaults.set(true, forKey: preferencesMarkerKey)
        return .merged(copied: copied, keptExisting: keptExisting)
    }

    // MARK: - 数据（旧 Application Support/tShot 整棵复制，不覆盖已有、临时名 + move、失败清理；
    //              两份索引文件目标已存在时做条目合并）

    static func migrateData(_ configuration: Configuration) -> DataOutcome {
        migrateDataWithSummary(configuration).outcome
    }

    /// 数据阶段 + 索引合并摘要（`migrateData` 的带摘要版本；`migrateIfNeeded` 用它填 `Report.indexMerge`）
    static func migrateDataWithSummary(_ configuration: Configuration) -> (outcome: DataOutcome, indexMerge: IndexMergeSummary) {
        let fm = configuration.fileManager
        let targetDirectory = configuration.targetSupportDirectory
        let markerURL = targetDirectory.appendingPathComponent(dataMarkerFileName, isDirectory: false)
        if fm.fileExists(atPath: markerURL.path) { return (.alreadyDone, IndexMergeSummary()) }

        let sourceDirectory = configuration.containerDataDirectory
            .appendingPathComponent(containerApplicationSupportRelativePath, isDirectory: true)
        guard fm.fileExists(atPath: sourceDirectory.path) else { return (.noSource, IndexMergeSummary()) }

        // 先确认旧数据目录真能读（TCC 拒绝 / 权限不足在列目录时就抛）——读不了就安静放弃，不建目标、不写标记
        let entries: [URL]
        do {
            entries = try collectSourceEntries(sourceDirectory, fileManager: fm)
        } catch {
            return (.deferred(reason: "枚举旧数据目录失败：\(error.localizedDescription)",
                              filesCopied: 0, keptExisting: 0, failedFiles: 0), IndexMergeSummary())
        }
        do {
            try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        } catch {
            return (.deferred(reason: "建目标数据目录失败：\(error.localizedDescription)",
                              filesCopied: 0, keptExisting: 0, failedFiles: 0), IndexMergeSummary())
        }

        let sourcePrefix = normalizedDirectoryPrefix(sourceDirectory)
        var copied = 0
        var keptExisting = 0
        var failedFiles = 0
        var firstFailure: String?
        // 目标已有、留到全部文件复制完之后再做条目合并的两份索引
        var pendingIndexMerges: [PendingIndexMerge] = []

        for url in entries {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(sourcePrefix) else { continue }
            let relativePath = String(path.dropFirst(sourcePrefix.count))
            guard !relativePath.isEmpty else { continue }

            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isSymlink = values?.isSymbolicLink ?? false
            // 符号链接不复制（不跟链、也不把链接带到新位置）
            if isSymlink { continue }
            let isDirectory = values?.isDirectory ?? false
            let targetURL = targetDirectory.appendingPathComponent(relativePath, isDirectory: isDirectory)

            if isDirectory {
                if !fm.fileExists(atPath: targetURL.path) {
                    do {
                        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                    } catch {
                        failedFiles += 1
                        if firstFailure == nil { firstFailure = "\(relativePath)：\(error.localizedDescription)" }
                    }
                }
                continue
            }

            // 目标已有 → 不覆盖（新数据优先）；两份索引文件例外：稍后按条目合并（目标已有条目在前，容器缺的追加）
            if fm.fileExists(atPath: targetURL.path) {
                keptExisting += 1
                if let kind = indexFileKind(relativePath) {
                    pendingIndexMerges.append(PendingIndexMerge(kind: kind, relativePath: relativePath,
                                                                sourceURL: url, targetURL: targetURL))
                }
                continue
            }
            let parent = targetURL.deletingLastPathComponent()
            let tempURL = parent.appendingPathComponent(
                ".\(targetURL.lastPathComponent).migrating-\(UUID().uuidString)", isDirectory: false)
            do {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try fm.copyItem(at: url, to: tempURL)
                if fm.fileExists(atPath: targetURL.path) {
                    // 复制期间目标被别的进程写入（例如 app 自己刚建了文件）→ 不覆盖，删临时文件
                    try? fm.removeItem(at: tempURL)
                    keptExisting += 1
                } else {
                    try fm.moveItem(at: tempURL, to: targetURL)
                    copied += 1
                }
            } catch {
                // 失败清理临时文件（不留半成品 / 不留临时名）；不写完成标记，下次启动重试
                try? fm.removeItem(at: tempURL)
                failedFiles += 1
                if firstFailure == nil { firstFailure = "\(relativePath)：\(error.localizedDescription)" }
            }
        }

        // 索引条目合并：只有文件全部复制成功才做（有文件失败时目标索引保持原样，下次重试一起补上）。
        // 读不出 / 写不进算失败（deferred、不写标记、下次重试）；解析不了一律保守保留目标原样（不算失败）。
        var indexMerge = IndexMergeSummary()
        if failedFiles == 0 {
            for pending in pendingIndexMerges {
                let run = performIndexMerge(pending, fileManager: fm)
                switch pending.kind {
                case .shelf:
                    indexMerge.shelfAdded = run.added
                    indexMerge.shelfSkipped = run.skipped
                    indexMerge.shelfNote = run.note
                case .watermarkLibrary:
                    indexMerge.watermarkAdded = run.added
                    indexMerge.watermarkSkipped = run.skipped
                    indexMerge.watermarkNote = run.note
                }
                if let failure = run.failure {
                    failedFiles += 1
                    if firstFailure == nil { firstFailure = failure }
                }
            }
        }

        if failedFiles > 0 {
            return (.deferred(reason: firstFailure ?? "复制失败",
                              filesCopied: copied, keptExisting: keptExisting, failedFiles: failedFiles),
                    indexMerge)
        }

        // 全部成功 → 原子写完成标记文件（幂等依据）
        let stamp = ISO8601DateFormatter().string(from: Date())
        let marker = "version=1\ncompletedAt=\(stamp)\nfilesCopied=\(copied)\nfilesKeptExisting=\(keptExisting)\n"
            + "indexEntriesMerged=\(indexMerge.addedTotal)\n"
        do {
            try Data(marker.utf8).write(to: markerURL, options: .atomic)
        } catch {
            return (.deferred(reason: "写数据迁移标记失败：\(error.localizedDescription)",
                              filesCopied: copied, keptExisting: keptExisting, failedFiles: 0), indexMerge)
        }
        return (.copied(files: copied, keptExisting: keptExisting), indexMerge)
    }

    // MARK: - 索引文件条目合并（shelf/index.json、watermarks/library.json）

    /// 需要条目合并的两份索引
    private enum IndexFileKind {
        case shelf
        case watermarkLibrary
    }

    /// 目标已有、待合并的索引文件
    private struct PendingIndexMerge {
        let kind: IndexFileKind
        let relativePath: String
        let sourceURL: URL
        let targetURL: URL
    }

    /// 单次索引合并的执行结果（写盘后）
    private struct IndexMergeRun {
        var added = 0
        var skipped = 0
        /// 没合并成但没破坏目标的原因（解析不了 / 目标读不出）
        var note: String?
        /// 算失败的（写盘失败 / 读容器索引失败）→ deferred、不写标记，下次重试
        var failure: String?
    }

    private static func indexFileKind(_ relativePath: String) -> IndexFileKind? {
        switch relativePath.lowercased() {
        case shelfIndexRelativePath: return .shelf
        case watermarkLibraryRelativePath: return .watermarkLibrary
        default: return nil
        }
    }

    /// 逐条容错包装：一条坏条目只丢它自己（与 `ShelfStore.loadIndex` 同一口径）
    private struct LossyShelfEntry: Decodable {
        let entry: ShelfEntry?

        init(from decoder: Decoder) throws {
            entry = try? ShelfEntry(from: decoder)
        }
    }

    /// 逐条容错包装（与 `WatermarkLibrary` 同一口径）
    private struct LossyWatermarkEntry: Decodable {
        let entry: WatermarkLibraryEntry?

        init(from decoder: Decoder) throws {
            entry = try? WatermarkLibraryEntry(from: decoder)
        }
    }

    /// 水印库索引的宽松解码信封（`WatermarkLibrary` 写的是 `{version: 1, entries: [...]}`）
    private struct WatermarkLibraryEnvelope: Decodable {
        var version: Int?
        var entries: [LossyWatermarkEntry]?
    }

    /// 水印库索引写回用的信封
    private struct WatermarkLibraryEnvelopeWriter: Encodable {
        var version: Int
        var entries: [WatermarkLibraryEntry]
    }

    /// 计算 `shelf/index.json` 的合并结果（纯函数，不碰磁盘）：
    /// - 目标现有条目先按原顺序收下（坏条目 / 重复 id / 重复 fileName 只留先出现的，与 `ShelfStore` 同口径），
    ///   容器里目标没有的条目再按原顺序补在后面；重复 id / fileName（大小写不敏感）以目标为准
    /// - **合并结果按 `createdAt` 降序排（最新在前）**：`ShelfStore` 约定 `entries().first` 是最新
    ///   （`insert(at: 0)` / 超 `maxCount` 从末尾淘汰），旧目标条目不能因为「目标在前」被当成最新；
    ///   同一时间戳稳定保留「目标在前、容器按原顺序」（按合并前下标做二级比较，不依赖 `sort` 稳定性）
    /// - 引用的成品 PNG 不在目标目录（`targetFileNames` = 目标 shelf 目录现有文件名小写集合）→ 不追加（不造幽灵条目）
    /// - 目标索引 / 容器索引不是合法 JSON 数组（或单条解不出）→ 对应 `unreadable`，调用方保持目标原样
    static func planShelfIndexMerge(target: Data, container: Data,
                                    targetFileNames: Set<String>) -> IndexMergePlan {
        guard let containerItems = try? JSONDecoder().decode([LossyShelfEntry].self, from: container) else {
            return .sourceUnreadable
        }
        guard let targetItems = try? JSONDecoder().decode([LossyShelfEntry].self, from: target) else {
            return .targetUnreadable
        }
        var merged: [ShelfEntry] = []
        var seenIDs = Set<String>()
        var seenFileNames = Set<String>()
        for item in targetItems {
            guard let entry = item.entry,
                  seenIDs.insert(entry.id).inserted,
                  seenFileNames.insert(entry.fileName.lowercased()).inserted else { continue }
            merged.append(entry)
        }
        var added = 0
        var skipped = 0
        for item in containerItems {
            guard let entry = item.entry,
                  !seenIDs.contains(entry.id),
                  !seenFileNames.contains(entry.fileName.lowercased()),
                  targetFileNames.contains(entry.fileName.lowercased()) else {
                skipped += 1
                continue
            }
            seenIDs.insert(entry.id)
            seenFileNames.insert(entry.fileName.lowercased())
            merged.append(entry)
            added += 1
        }
        guard added > 0 else { return .unchanged(skipped: skipped) }
        // 按 createdAt 降序（最新在前）；同一时间戳按合并前下标升序（目标在前、容器按原顺序）保持稳定
        let ordered = merged.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.createdAt != rhs.element.createdAt {
                    return lhs.element.createdAt > rhs.element.createdAt
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        guard let data = try? JSONEncoder().encode(ordered) else { return .encodeFailed }
        return .append(data: data, added: added, skipped: skipped)
    }

    /// 计算 `watermarks/library.json` 的合并结果（纯函数，不碰磁盘）：
    /// - 信封 `{version: 1, entries: [...]}` 与 `WatermarkLibrary` 一致；版本不认 / 不是信封 → `unreadable`
    /// - 保留 `target` 现有条目及其顺序，把 `container` 里目标没有的 UUID 追加到末尾（重复 id 以目标为准）
    /// - 图片水印引用的资产 id 不在目标资产目录（`targetAssetIDs`，见 `WatermarkAssetStore.assetID(fromFileName:)`）→ 不追加
    static func planWatermarkLibraryMerge(target: Data, container: Data,
                                          targetAssetIDs: Set<String>) -> IndexMergePlan {
        guard let containerEntries = decodeWatermarkLibraryEntries(container) else { return .sourceUnreadable }
        guard let targetEntries = decodeWatermarkLibraryEntries(target) else { return .targetUnreadable }
        var merged: [WatermarkLibraryEntry] = []
        var seen = Set<UUID>()
        for entry in targetEntries where seen.insert(entry.id).inserted {
            merged.append(entry)
        }
        var added = 0
        var skipped = 0
        for entry in containerEntries {
            if seen.contains(entry.id) {
                skipped += 1
                continue
            }
            if entry.watermark.kind == .image
                && (entry.watermark.assetID.isEmpty || !targetAssetIDs.contains(entry.watermark.assetID)) {
                skipped += 1
                continue
            }
            seen.insert(entry.id)
            merged.append(entry)
            added += 1
        }
        guard added > 0 else { return .unchanged(skipped: skipped) }
        let writer = WatermarkLibraryEnvelopeWriter(version: 1, entries: merged)
        guard let data = try? JSONEncoder().encode(writer) else { return .encodeFailed }
        return .append(data: data, added: added, skipped: skipped)
    }

    /// 宽松解码水印库索引条目（version 缺省按 1，与 `WatermarkLibrary.entries()` 同口径；entries 缺失 / 坏信封 → nil）
    private static func decodeWatermarkLibraryEntries(_ data: Data) -> [WatermarkLibraryEntry]? {
        guard let envelope = try? JSONDecoder().decode(WatermarkLibraryEnvelope.self, from: data),
              (envelope.version ?? 1) == 1,
              let raw = envelope.entries else { return nil }
        var list: [WatermarkLibraryEntry] = []
        var seen = Set<UUID>()
        for item in raw {
            guard let entry = item.entry, seen.insert(entry.id).inserted else { continue }
            list.append(entry)
        }
        return list
    }

    /// 执行一份索引文件的合并（读两份 → 纯计算 → 有新条目才原子写回；没新增不碰目标文件）
    private static func performIndexMerge(_ pending: PendingIndexMerge, fileManager fm: FileManager) -> IndexMergeRun {
        let containerData: Data
        do {
            containerData = try Data(contentsOf: pending.sourceURL)
        } catch {
            // 读取失败（TCC / 权限）算失败：不写标记，下次启动重试
            return IndexMergeRun(failure: "\(pending.relativePath)：读取容器索引失败：\(error.localizedDescription)")
        }
        let targetData: Data
        do {
            targetData = try Data(contentsOf: pending.targetURL)
        } catch {
            // 目标是目录 / 读不出：保守原样保留（不覆盖、不删），记为备注
            return IndexMergeRun(note: "目标索引读不出来，原样保留")
        }
        let directory = pending.targetURL.deletingLastPathComponent()
        let existingNames = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        let plan: IndexMergePlan
        switch pending.kind {
        case .shelf:
            let fileNames = Set(existingNames.map { $0.lowercased() })
            plan = planShelfIndexMerge(target: targetData, container: containerData, targetFileNames: fileNames)
        case .watermarkLibrary:
            let assetIDs = Set(existingNames.compactMap { WatermarkAssetStore.assetID(fromFileName: $0) })
            plan = planWatermarkLibraryMerge(target: targetData, container: containerData, targetAssetIDs: assetIDs)
        }
        switch plan {
        case .append(let data, let added, let skipped):
            do {
                // .atomic：同目录写临时文件再 rename 替换，写失败时目标索引原样不动、不留半成品
                try data.write(to: pending.targetURL, options: .atomic)
                return IndexMergeRun(added: added, skipped: skipped)
            } catch {
                return IndexMergeRun(failure: "\(pending.relativePath)：写合并索引失败：\(error.localizedDescription)")
            }
        case .unchanged(let skipped):
            return IndexMergeRun(added: 0, skipped: skipped)
        case .sourceUnreadable:
            return IndexMergeRun(note: "容器索引无法解析，保留目标原样")
        case .targetUnreadable:
            return IndexMergeRun(note: "目标索引无法解析，保留目标原样")
        case .encodeFailed:
            return IndexMergeRun(note: "合并结果编码失败，保留目标原样")
        }
    }

    /// 列旧数据目录里的全部条目（先顶层列目录确认可读，再深度枚举；枚举出错即抛）
    private static func collectSourceEntries(_ sourceDirectory: URL, fileManager: FileManager) throws -> [URL] {
        _ = try fileManager.contentsOfDirectory(atPath: sourceDirectory.path)
        var enumerationError: Error?
        let enumerator = fileManager.enumerator(
            at: sourceDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, error in
                if enumerationError == nil { enumerationError = error }
                return false
            }
        )
        guard let enumerator else { throw CocoaError(.fileReadNoSuchFile) }
        var entries: [URL] = []
        while let next = enumerator.nextObject() as? URL {
            entries.append(next)
        }
        if let enumerationError { throw enumerationError }
        return entries
    }

    private static func normalizedDirectoryPrefix(_ directory: URL) -> String {
        let path = directory.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }
}
