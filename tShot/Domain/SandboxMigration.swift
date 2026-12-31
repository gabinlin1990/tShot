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
        let data = migrateData(configuration)

        let status: Status
        switch (preferences, data) {
        case (.deferred, _), (_, .deferred):
            status = .deferred
        default:
            status = .migrated
        }
        return Report(status: status, preferences: preferences, data: data)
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

    // MARK: - 数据（旧 Application Support/tShot 整棵复制，不覆盖已有、临时名 + move、失败清理）

    static func migrateData(_ configuration: Configuration) -> DataOutcome {
        let fm = configuration.fileManager
        let targetDirectory = configuration.targetSupportDirectory
        let markerURL = targetDirectory.appendingPathComponent(dataMarkerFileName, isDirectory: false)
        if fm.fileExists(atPath: markerURL.path) { return .alreadyDone }

        let sourceDirectory = configuration.containerDataDirectory
            .appendingPathComponent(containerApplicationSupportRelativePath, isDirectory: true)
        guard fm.fileExists(atPath: sourceDirectory.path) else { return .noSource }

        // 先确认旧数据目录真能读（TCC 拒绝 / 权限不足在列目录时就抛）——读不了就安静放弃，不建目标、不写标记
        let entries: [URL]
        do {
            entries = try collectSourceEntries(sourceDirectory, fileManager: fm)
        } catch {
            return .deferred(reason: "枚举旧数据目录失败：\(error.localizedDescription)",
                             filesCopied: 0, keptExisting: 0, failedFiles: 0)
        }
        do {
            try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        } catch {
            return .deferred(reason: "建目标数据目录失败：\(error.localizedDescription)",
                             filesCopied: 0, keptExisting: 0, failedFiles: 0)
        }

        let sourcePrefix = normalizedDirectoryPrefix(sourceDirectory)
        var copied = 0
        var keptExisting = 0
        var failedFiles = 0
        var firstFailure: String?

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

            // 目标已有 → 不覆盖（新数据优先）
            if fm.fileExists(atPath: targetURL.path) {
                keptExisting += 1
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

        if failedFiles > 0 {
            return .deferred(reason: firstFailure ?? "复制失败",
                             filesCopied: copied, keptExisting: keptExisting, failedFiles: failedFiles)
        }

        // 全部成功 → 原子写完成标记文件（幂等依据）
        let stamp = ISO8601DateFormatter().string(from: Date())
        let marker = "version=1\ncompletedAt=\(stamp)\nfilesCopied=\(copied)\nfilesKeptExisting=\(keptExisting)\n"
        do {
            try Data(marker.utf8).write(to: markerURL, options: .atomic)
        } catch {
            return .deferred(reason: "写数据迁移标记失败：\(error.localizedDescription)",
                             filesCopied: copied, keptExisting: keptExisting, failedFiles: 0)
        }
        return .copied(files: copied, keptExisting: keptExisting)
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
