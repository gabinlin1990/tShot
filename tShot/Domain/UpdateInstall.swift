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
    /// 目标同目录暂存前缀（隐藏目录，成功后不残留；失败 / 崩溃残留由清理逻辑顺带清）
    static let stagingPrefix = ".tShot-update-staging-"
    /// 备份「待确认」标记文件名：新版确认能正常启动前，清理逻辑不删这份备份
    /// （否则新版没起来 / 用户还没确认时，60 秒后旧版备份就被 cleanupStaleBackups 清掉了）
    static let backupPendingMarker = ".tShot-backup-pending"

    struct Result: Equatable {
        /// 新 App 就位后的位置（= 原 App 位置）
        let appURL: URL
        /// 旧 App 的备份位置（调用方重启后清理）
        let backupURL: URL
    }

    @discardableResult
    static func install(newApp: URL, replacing targetApp: URL,
                        backupDirectory: URL, fileManager fm: FileManager = .default,
                        verify: (URL) throws -> Void = { _ in }) throws -> Result {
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
        let stagedApp = staging.appendingPathComponent(target.lastPathComponent)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(at: newApp, to: stagedApp)
        } catch {
            try? fm.removeItem(at: staging)
            throw UpdateInstallError.stagingFailed
        }

        // 3) 暂存副本落盘后、动旧 App 之前先验一次（防下载临时目录里的新 App 在拷贝前被整体调包）
        do {
            try verify(stagedApp)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }

        // 4) 旧 App → 备份（同时写「待确认」标记 + 新版本号：新版成功启动 / 回滚成功前不删这份备份）
        let pendingVersion = (Bundle(url: stagedApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let backup = backupDirectory.appendingPathComponent(backupPrefix + UUID().uuidString, isDirectory: true)
        let backupApp = backup.appendingPathComponent(target.lastPathComponent)
        do {
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            try Data(pendingVersion.utf8).write(to: backup.appendingPathComponent(backupPendingMarker), options: .atomic)
            try fm.moveItem(at: target, to: backupApp)
        } catch {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: backup)
            throw UpdateInstallError.cannotReplace
        }

        // 5) 旧 App 已移走：真正替换前再验一次 staging（缩小「验完到 rename 之间被调包」的窗口）
        do {
            try verify(stagedApp)
        } catch {
            if restoreBackupAfterFailedInstall(backupApp: backupApp, backup: backup, staging: staging,
                                               target: target, verify: verify, fileManager: fm) {
                throw error
            }
            throw UpdateInstallError.rollbackFailed(backupURL: backup)
        }

        // 6) 新 App 就位；失败回滚前先验证备份里的旧 App 确实是有效的同一开发者旧版
        do {
            try fm.moveItem(at: stagedApp, to: target)
        } catch {
            if restoreBackupAfterFailedInstall(backupApp: backupApp, backup: backup, staging: staging,
                                               target: target, verify: verify, fileManager: fm) {
                throw UpdateInstallError.cannotReplace
            }
            throw UpdateInstallError.rollbackFailed(backupURL: backup)
        }
        try? fm.removeItem(at: staging)
        return Result(appURL: target, backupURL: backup)
    }

    /// 安装失败后把备份里的旧 App 放回原位：放回前必须验证备份仍是有效旧版（同 Team / 验签通过）。
    /// - Returns: true = 旧 App 已回到 target（staging 与备份已清）；false = 回滚失败，备份原样保留
    private static func restoreBackupAfterFailedInstall(backupApp: URL, backup: URL, staging: URL,
                                                        target: URL, verify: (URL) throws -> Void,
                                                        fileManager fm: FileManager) -> Bool {
        do {
            try verify(backupApp)
            try fm.moveItem(at: backupApp, to: target)
            guard fm.fileExists(atPath: target.path) else {
                try? fm.removeItem(at: staging)
                return false
            }
        } catch {
            try? fm.removeItem(at: staging)
            return false
        }
        try? fm.removeItem(at: staging)
        try? fm.removeItem(at: backup)
        return true
    }

    /// 新版启动失败时把备份里的旧 App 放回原位。
    /// 回滚前先验证备份（verify）确实是同一开发者的有效旧版，避免被调包的备份进 /Applications。
    /// - Returns: true = 旧 App 已回到原位（备份清掉）；false = 回滚失败，备份原样保留，调用方要在提示/日志里给恢复路径
    @discardableResult
    static func rollback(backupURL: URL, to targetApp: URL, fileManager fm: FileManager = .default,
                         verify: (URL) throws -> Void = { _ in }) -> Bool {
        let target = targetApp.standardizedFileURL
        let backupApp = backupURL.appendingPathComponent(target.lastPathComponent)
        guard fm.fileExists(atPath: backupApp.path) else { return false }
        do {
            try verify(backupApp)
        } catch {
            return false
        }

        // 先把没起来的新 App 移到目标同目录的隐藏暂存位置；旧 App 成功归位后再删掉它
        let displaced = target.deletingLastPathComponent()
            .appendingPathComponent(stagingPrefix + "rollback-" + UUID().uuidString, isDirectory: true)
        var displacedExisting = false
        if fm.fileExists(atPath: target.path) {
            do {
                try fm.moveItem(at: target, to: displaced)
                displacedExisting = true
            } catch {
                return false
            }
        }
        do {
            try fm.moveItem(at: backupApp, to: target)
        } catch {
            // 旧 App 没放回去：把新 App 挪回原位，备份保留
            if displacedExisting { try? fm.moveItem(at: displaced, to: target) }
            return false
        }
        if displacedExisting { try? fm.removeItem(at: displaced) }
        try? fm.removeItem(at: backupURL)
        return true
    }

    /// 新版确认正常启动后，去掉备份上的「待确认」标记（之后 cleanupStaleBackups 才会按时间清掉）
    static func confirmBackup(_ backupURL: URL, fileManager fm: FileManager = .default) {
        try? fm.removeItem(at: backupURL.appendingPathComponent(backupPendingMarker))
    }

    /// 备份是否还处于「待确认」状态（新版还没确认启动 / 回滚还没完成）
    static func isBackupPendingConfirmation(_ backupURL: URL, fileManager fm: FileManager = .default) -> Bool {
        fm.fileExists(atPath: backupURL.appendingPathComponent(backupPendingMarker).path)
    }

    /// 新版本自己启动后（例如 AppTranslocation 延迟重启，旧进程已退出没法等结果）：
    /// 若待确认备份里记录的目标版本不高于当前运行版本，说明新版本已经跑起来了，确认这些备份。
    static func confirmPendingBackups(in backupDirectory: URL, runningVersion: String,
                                      fileManager fm: FileManager = .default) {
        guard let current = SemVer(runningVersion),
              let items = try? fm.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix(backupPrefix) {
            let marker = item.appendingPathComponent(backupPendingMarker)
            guard let data = try? Data(contentsOf: marker),
                  let raw = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  let target = SemVer(raw), current >= target else { continue }
            try? fm.removeItem(at: marker)
        }
    }

    /// 两个目录路径是否指向同一个位置（都先解析符号链接，对照 /private/tmp 与 /tmp 这类等价路径）
    static func isSameDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        let left = lhs.standardizedFileURL.resolvingSymlinksInPath().path
        let right = rhs.standardizedFileURL.resolvingSymlinksInPath().path
        return left == right
    }

    /// 当前运行的 App 是否被系统「移植」（App Translocation）到了只读随机路径。
    /// 从下载目录 / 磁盘映像里直接双击带隔离属性的 App 时会这样：路径里带 `/AppTranslocation/`，
    /// 那个位置是只读的，没法原地替换安装（再往那里拷文件只会得到「准备更新文件失败」）。
    static func isTranslocated(_ appURL: URL) -> Bool {
        appURL.standardizedFileURL.path.contains("/AppTranslocation/")
    }

    /// 更新装好后怎么重启新版本：
    /// - `.direct`：当前实例在 /Applications 原位 → 直接 `NSWorkspace.openApplication`
    /// - `.delayedOpen`：当前实例在 AppTranslocation 只读副本里 → 这个挂载点还被自己占着；
    ///   新版本带 quarantine 时 LaunchServices 要重新 translocation，会试图卸载旧挂载点
    ///   → EBUSY(16) →「应用程序“tShot”无法打开 (-47)」。得先起一个延迟 open 的子进程、
    ///   自己先退出（把挂载点腾出来），等 2 秒后再由子进程去打开新版本
    enum RelaunchPlan: Equatable {
        case direct
        case delayedOpen
    }

    static func relaunchPlan(runningApp: URL) -> RelaunchPlan {
        isTranslocated(runningApp) ? .delayedOpen : .direct
    }

    /// 自动安装的「目标 App 位置」：
    /// - 正常运行 → 就是当前运行的 App 本身（原位替换）
    /// - 被 App Translocation → 原位只读装不了，改为 `applicationsFolder` 里的同名 App
    ///   （存在且 bundle id 一致时；装到那之后重启出来的新版本就不再是移植副本）
    /// - 找不到可替换的位置 → nil（调用方退回手动安装）
    static func installTarget(runningApp: URL,
                              applicationsFolder: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
                              fileManager fm: FileManager = .default) -> URL? {
        let running = runningApp.standardizedFileURL
        guard isTranslocated(running) else { return running }
        let candidate = applicationsFolder.appendingPathComponent(running.lastPathComponent, isDirectory: true)
        guard fm.fileExists(atPath: candidate.path),
              let runningID = Bundle(url: running)?.bundleIdentifier,
              let candidateID = Bundle(url: candidate)?.bundleIdentifier,
              runningID == candidateID else { return nil }
        return candidate
    }

    /// 重启后新版本是否真的起来了：在跑着的进程里找一个同 bundle id、不是自己、**且可执行文件路径就是新 App**
    /// 的进程。`NSWorkspace.openApplication` 的 error 为 nil 不代表新进程真的跑起来了：
    /// 未公证的 App 首次启动可能被 Gatekeeper 拦下后直接退出；只按 bundle id 判又可能被旧同 id 进程骗过，
    /// 所以加上可执行路径校验。
    static func isRelaunched(ourPID: pid_t, bundleIdentifier: String?,
                             expectedExecutableURL: URL?,
                             running: [(pid: pid_t, bundleIdentifier: String?, executableURL: URL?)]) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty,
              let expectedExecutableURL else { return false }
        let expectedPath = expectedExecutableURL.standardizedFileURL.resolvingSymlinksInPath().path
        return running.contains { proc in
            guard proc.pid != ourPID,
                  proc.bundleIdentifier == bundleIdentifier,
                  let executableURL = proc.executableURL else { return false }
            return executableURL.standardizedFileURL.resolvingSymlinksInPath().path == expectedPath
        }
    }

    /// 清理上次更新留下的旧 App 备份（只删早于 `olderThan` 秒的：旧进程可能还没退干净）；
    /// 「待确认」备份不删（新版成功启动 / 回滚成功前还要留着恢复）。
    /// - Parameter stagingParent: App 所在目录（如 /Applications）：顺带清掉崩溃残留的
    ///   `.tShot-update-staging-*` 暂存目录（需要调用方已有该目录访问权限，没权限时会安静跳过）
    static func cleanupStaleBackups(in backupDirectory: URL, olderThan: TimeInterval = 60,
                                    now: Date = Date(), fileManager fm: FileManager = .default,
                                    stagingParent: URL? = nil) {
        cleanupStale(in: backupDirectory, prefix: backupPrefix, olderThan: olderThan, now: now,
                     fileManager: fm, skipPendingBackup: true)
        // 解压出来的临时目录（tShot-update-<uuid>）也一起清：正常装完会立刻删，进程异常退出时会残留；
        // 注意"tShot-update-"前缀也会匹配备份目录 "tShot-update-backup-"，同样要跳过待确认备份
        cleanupStale(in: backupDirectory, prefix: "tShot-update-", olderThan: olderThan, now: now,
                     fileManager: fm, skipPendingBackup: true)
        // URLSession 下载更新包留下的临时文件（CFNetworkDownload_*.tmp）：以前没删，攒多了白占容器空间
        cleanupStale(in: backupDirectory, prefix: "CFNetworkDownload_", olderThan: olderThan, now: now, fileManager: fm)
        // 暂存目录建在目标 App 同目录（如 /Applications/.tShot-update-staging-*），崩溃后会留在那儿
        if let stagingParent {
            cleanupStale(in: stagingParent, prefix: stagingPrefix, olderThan: olderThan, now: now, fileManager: fm)
        }
    }

    private static func cleanupStale(in directory: URL, prefix: String, olderThan: TimeInterval,
                                     now: Date, fileManager fm: FileManager,
                                     skipPendingBackup: Bool = false) {
        guard let items = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where item.lastPathComponent.hasPrefix(prefix) {
            if skipPendingBackup && isBackupPendingConfirmation(item, fileManager: fm) { continue }
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(modified) >= olderThan {
                try? fm.removeItem(at: item)
            }
        }
    }

    /// 清掉解压出来的 App 上的 quarantine（隔离）属性 —— 沙盒里 NSURLSession 下载的 zip 会自动带
    /// `com.apple.quarantine`，`ditto` 解压会把它带到 .app 上，替换安装后启动会被 Gatekeeper 拦成「打不开」。
    /// 包内容已由 appcast.json 的 SHA-256 校验 + 调用方的代码签名校验过，可以安全清掉。
    ///
    /// ⚠️ App Sandbox 里 `removexattr` 可能被拒（实测 macOS 26/27 沙盒里对本容器文件也返回 EPERM），
    /// 而且沙盒进程写出的文件还会自动再带一层 quarantine —— 清不掉时**不能假装清掉了**：
    /// 返回仍带 quarantine 的文件数，调用方要按「系统会弹 Gatekeeper 确认」处理。
    /// - Returns: 清完后仍带 `com.apple.quarantine` 的路径数（0 = 全清干净）
    @discardableResult
    static func stripQuarantine(from appURL: URL, fileManager fm: FileManager = .default) -> Int {
        let keys: [URLResourceKey] = []
        let root = appURL.standardizedFileURL
        var paths: [String] = [root.path]
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) {
            for case let url as URL in enumerator { paths.append(url.path) }
        }
        var remaining = 0
        for path in paths {
            // `XATTR_NOFOLLOW`（Darwin 里的 `<sys/xattr.h>` 常量，Swift 直接可见）：不跟随符号链接。
            // 包里的软链如果指向包外（比如 /Applications 里的别的 App、或 ~/Library 下的文件），
            // 不带这个标志就会把**外面**那个路径的隔离属性也清掉 —— 只清我们自己解压出来的文件。
            if removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) != 0,
               getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
                remaining += 1
            }
        }
        return remaining
    }

    /// zip 条目路径是否安全（`ditto -x -k` 解压**之前**逐条检查）：
    /// 拒绝绝对路径（以 `/` 开头）和含 `..` 上跳组件的条目。
    /// `ditto` 按 zip 里写的相对路径原样落盘，`../../foo` 能写到解压目录之外 —— 更新流程还拿过「App 所在目录」的
    /// 目录授权，等于给了往别处写文件的口子，所以清单里有可疑条目就整包拒掉，别解。
    static func isSafeArchiveEntry(_ entry: String) -> Bool {
        guard !entry.isEmpty, !entry.hasPrefix("/") else { return false }
        // 只有整段等于 `..` 才是上跳（`a..b`、`..foo` 是普通文件名）；空段（`a//b`）忽略
        return !entry.split(separator: "/").contains("..")
    }

    /// `candidate` 解析符号链接之后是否仍落在 `directory` 里面。
    /// zip 里可以塞一个指向目录外的软链（或直接把整个 .app 做成软链），不检查的话后面安装 / 清隔离属性都会作用到目录外的路径。
    /// 用 `realpath(3)` 而不是 `URL.resolvingSymlinksInPath()`：后者对**悬空**软链原样返回（看起来还在目录里），
    /// `realpath` 解不出来就返回 nil → 直接当越界拒掉。
    static func isInside(_ candidate: URL, directory: URL) -> Bool {
        guard let root = realPath(of: directory), let target = realPath(of: candidate) else { return false }
        if target == root { return true }
        return target.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// `realpath(3)` 解析出的规范绝对路径（把符号链接走到底）；路径不存在 / 软链悬空 → nil
    private static func realPath(of url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// 单实例守卫：同 bundle id 的其它正在运行的实例 PID（新进程启动时把它们收掉，
    /// 避免更新后新旧两个版本并存 / 两套热键 / 两套权限状态）
    static func otherInstancePIDs(ourPID: pid_t, bundleIdentifier: String?,
                                  running: [(pid: pid_t, bundleIdentifier: String?)]) -> [pid_t] {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return [] }
        return running
            .filter { $0.pid != ourPID && $0.bundleIdentifier == bundleIdentifier }
            .map(\.pid)
    }

    /// 统计目录内文件总大小与文件数（只统计普通文件与符号链接，不跟随软链到目录外；任一属性读取失败 → nil 交调用方 fail-closed）。
    static func directoryContentStats(at directory: URL,
                                      fileManager fm: FileManager = .default) -> (totalBytes: Int64, fileCount: Int)? {
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: keys) else { return nil }
        var totalBytes: Int64 = 0
        var fileCount = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isSymbolicLink == true {
                fileCount += 1
                continue
            }
            guard values.isRegularFile == true else { continue }
            fileCount += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }
        return (totalBytes, fileCount)
    }
}

/// 更新包 .app 代码签名校验策略（纯逻辑，可单测）：fail-closed。
/// - 当前 App 有 Team ID：新包必须满足 `identifier + anchor apple generic + leaf[subject.OU] == Team`
/// - 当前 App 无 Team ID（本地 ad-hoc 调试）：Release 直接拒绝；仅 DEBUG 允许 ad-hoc
enum UpdateCodeSignaturePolicy {
    enum TeamPolicy: Equatable {
        /// 要求新包满足指定 Team 的 requirement（正常发布版）
        case requireTeam(String)
        /// 仅 DEBUG 本地调试：当前 App 没有 Team 时允许 ad-hoc 新包（仍要求签名有效 + identifier 一致）
        case allowAdHoc
        /// Release 下当前 App 没有 Team → 一律拒绝，不能退化成「签名有效即可」
        case rejectMissingTeam
    }

    static func teamPolicy(currentTeamIdentifier: String?, allowAdHocCurrentApp: Bool) -> TeamPolicy {
        if let team = currentTeamIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !team.isEmpty {
            return .requireTeam(team)
        }
        return allowAdHocCurrentApp ? .allowAdHoc : .rejectMissingTeam
    }

    /// bundle id 只允许字母 / 数字 / `.` / `-`（防 requirement 字符串注入）
    static func isValidBundleIdentifierToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 255 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 46 || v == 45
        }
    }

    /// Team ID 只允许字母 / 数字
    static func isValidTeamIdentifierToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        }
    }

    /// 生成 Security requirement 字符串；bundle id / Team ID 非法（含引号、空白等）→ nil（拒绝）
    static func requirement(bundleIdentifier: String, teamIdentifier: String) -> String? {
        guard isValidBundleIdentifierToken(bundleIdentifier),
              isValidTeamIdentifierToken(teamIdentifier) else { return nil }
        return "identifier \"\(bundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }
}

/// 更新包压缩/解压输入上限（纯逻辑，可单测）：防清单输出、条目数、解压体积 / 文件数炸弹。
enum UpdateArchivePolicy {
    /// `unzip -Z1` 条目清单最大字节数（当前 zip 清单约几 KB）
    static let maxListingBytes = 1 * 1024 * 1024
    /// zip 条目数上限（当前发布包约 77 条）
    static let maxEntryCount = 2000
    /// 解压后目录总大小上限（当前发布包解压约 13 MB）
    static let maxExtractedBytes: Int64 = 200 * 1024 * 1024
    /// 解压后文件数上限
    static let maxExtractedFileCount = 2000

    static func isListingSizeAllowed(_ byteCount: Int) -> Bool {
        byteCount > 0 && byteCount <= maxListingBytes
    }

    static func isEntryCountAllowed(_ count: Int) -> Bool {
        count > 0 && count <= maxEntryCount
    }

    static func isExtractedContentAllowed(totalBytes: Int64, fileCount: Int) -> Bool {
        guard totalBytes >= 0, fileCount >= 0 else { return false }
        return totalBytes <= maxExtractedBytes && fileCount <= maxExtractedFileCount
    }
}

enum UpdateInstallError: LocalizedError, Equatable {
    case bundleIDMismatch
    case stagingFailed
    case cannotReplace
    /// 新 App 没能就位，回滚旧 App 也失败了；备份原样保留在 `backupURL`
    case rollbackFailed(backupURL: URL)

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
        case .rollbackFailed(let backupURL):
            return L10n.t("无法替换当前 App，且自动恢复旧版本失败。旧版本备份保留在：%@",
                          "Couldn't replace the current app, and restoring the previous version failed. Your previous version is backed up at: %@",
                          backupURL.path)
        }
    }
}
