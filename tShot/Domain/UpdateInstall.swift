import Foundation

/// 自动安装更新：把解压校验好的新 App 换到当前 App 的位置（一键更新，不用再拖 Finder）。
///
/// 纯 FileManager 操作，不依赖 AppKit，可单测。顺序：
/// 1. 新 App 先拷到目标同目录的隐藏暂存位置（同卷 rename，最后一步是原子的）
/// 2. 旧 App 挪到备份目录（`backupDirectory`，由调用方之后清理）
/// 3. 暂存的新 App 挪到目标位置；失败就把旧 App 挪回去（回滚），不会出现「旧的没了新的也没装上」
enum UpdateInstall {
    /// 备份目录前缀（调用方清理时按前缀找）
    static let backupPrefix = "tShot-update-backup-"
    /// 目标同目录暂存前缀（隐藏目录，成功后不残留；失败会清掉）
    static let stagingPrefix = ".tShot-update-staging-"

    struct Result: Equatable {
        /// 新 App 就位后的位置（= 原 App 位置）
        let appURL: URL
        /// 旧 App 的备份位置（调用方重启后清理）
        let backupURL: URL
    }

    @discardableResult
    static func install(newApp: URL, replacing targetApp: URL,
                        backupDirectory: URL, fileManager fm: FileManager = .default) throws -> Result {
        let target = targetApp.standardizedFileURL
        let parent = target.deletingLastPathComponent()

        // 1) 新 App 必须和旧 App 是同一个 bundle id（防止装错包）
        guard let newID = Bundle(url: newApp)?.bundleIdentifier,
              let oldID = Bundle(url: target)?.bundleIdentifier,
              newID == oldID else {
            throw UpdateInstallError.bundleIDMismatch
        }

        // 2) 暂存：拷到目标同目录（同卷），最后一步 rename 是原子的
        let staging = parent.appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(at: newApp, to: staging.appendingPathComponent(target.lastPathComponent))
        } catch {
            try? fm.removeItem(at: staging)
            throw UpdateInstallError.stagingFailed
        }

        // 3) 旧 App → 备份
        let backup = backupDirectory.appendingPathComponent(backupPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            try fm.moveItem(at: target, to: backup.appendingPathComponent(target.lastPathComponent))
        } catch {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: backup)
            throw UpdateInstallError.cannotReplace
        }

        // 4) 新 App 就位；失败回滚
        let stagedApp = staging.appendingPathComponent(target.lastPathComponent)
        do {
            try fm.moveItem(at: stagedApp, to: target)
        } catch {
            try? fm.moveItem(at: backup.appendingPathComponent(target.lastPathComponent), to: target)
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: backup)
            throw UpdateInstallError.cannotReplace
        }
        try? fm.removeItem(at: staging)
        return Result(appURL: target, backupURL: backup)
    }

    /// 清理上次更新留下的旧 App 备份（只删早于 `olderThan` 秒的：旧进程可能还没退干净）
    static func cleanupStaleBackups(in backupDirectory: URL, olderThan: TimeInterval = 60,
                                    now: Date = Date(), fileManager fm: FileManager = .default) {
        guard let items = try? fm.contentsOfDirectory(
            at: backupDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where item.lastPathComponent.hasPrefix(backupPrefix) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(modified) >= olderThan {
                try? fm.removeItem(at: item)
            }
        }
    }
}

enum UpdateInstallError: LocalizedError, Equatable {
    case bundleIDMismatch
    case stagingFailed
    case cannotReplace

    var errorDescription: String? {
        switch self {
        case .bundleIDMismatch:
            return L10n.t("更新包和当前版本不是同一个 App，已取消安装。",
                          "The update package is a different app; installation was cancelled.")
        case .stagingFailed:
            return L10n.t("准备更新文件失败（磁盘空间不足？）。",
                          "Couldn't stage the update files (out of disk space?).")
        case .cannotReplace:
            return L10n.t("无法替换当前 App（可能没有该目录的写入权限）。",
                          "Couldn't replace the current app (no write permission for its folder?).")
        }
    }
}
