import Cocoa
import CryptoKit
import os
import Security

private let updateLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Update")

/// 轻量自建更新器（GitHub + Gitee 多源）：
/// - 更新源：同时检查 GitHub `releases/latest/download/appcast.json` 与 Gitee 最新 Release 里的 `appcast.json`，
///   每个源的 appcast 先用固定在 App 里的 Ed25519 公钥验签，再选版本最高的；任一源成功即可，全部失败才算失败
/// - 发现新版：弹窗显示更新说明 → 并发尝试所有下载镜像（GitHub / Gitee）→ SHA-256 校验 → ditto 解压 → bundle id 校验 →
///   自动安装（替换当前 App，见 `UpdateInstall`）→ 重启新版本。
///   沙盒下写不了 App 所在目录，所以第一次会弹一次目录授权（NSOpenPanel，存 security-scoped bookmark），之后直接一键更新；
///   用户不授权 / 失败 → 退回旧的手动安装：Finder 里显示新 App，自己拖到「应用程序」覆盖
/// - 任何失败 / 无新版 / 手动检查 → 都能降级到「打开发布页」
final class UpdateController {
    static let shared = UpdateController()

    /// 发布页（检查失败 / 用户想看全部版本时打开；默认 GitHub，调试覆盖或只成功 Gitee 源时可能切换）
    var releasesPageURL = UpdateSourceCatalog.githubReleasesPageURL
    /// 调试覆盖的单个 appcast 地址（`-TSHOTAppcastURL ...`，仅 Debug 构建；设置后只用它，不查 Gitee，且不要求签名）
    private var overrideAppcastURL: URL?
    /// 是否用 `-TSHOTReleasesPageURL` 固定了发布页（固定后不再随可用源切换；Release 构建恒为 false）
    private var releasesPageOverridden = false
    /// 24 小时内自动检查过就不再查（手动「检查更新…」不受限）
    let lastCheckedKey = "tShot.update.lastCheckedAt"
    let autoCheckInterval: TimeInterval = 24 * 3600
    /// 自动安装所需的「App 所在目录」访问授权（沙盒）：用户选过一次目录就存下来，之后更新不用再问
    let installFolderBookmarkKey = "tShot.update.installFolderBookmark"
    /// 当前版本 / 系统版本（可注入便于调试）
    var currentVersionProvider: () -> String = {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }
    var systemVersionProvider: () -> String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// 调试 / 测试用覆盖键：启动参数 `-TSHOTAppcastURL http://127.0.0.1:8000/appcast.json`（也写入 UserDefaults 可读）
    /// **只有 Debug 构建会读它们**，见 `DebugOverrides`
    static let appcastOverrideKey = "TSHOTAppcastURL"
    static let releasesPageOverrideKey = "TSHOTReleasesPageURL"

    /// 调试覆盖（**仅 Debug 构建**）：`-TSHOTAppcastURL` / `-TSHOTReleasesPageURL`。
    ///
    /// Release 构建里这两个键连读都不读（`#if DEBUG` 直接编译成 nil）：它们是 UserDefaults 里的普通键，
    /// 同一个用户的任何进程 `defaults write` 一下就能改 —— 覆盖 appcast 地址等于「不验签 + 装上任意包」，
    /// 覆盖发布页地址等于「打开发布页」能打开任意 URL。发布构建不能留这样的口子。
    private enum DebugOverrides {
        #if DEBUG
        /// 只认回环地址（本机临时起的假更新源）：调试开关不该变成指向任意地址的信任绕过。
        /// 也要求 scheme 是 http(s)（`file://` 之类不走网络栈，没必要放进来）。
        static func loopbackURL(_ raw: String?) -> URL? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(),
                  host == "127.0.0.1" || host == "localhost" || host == "::1" else { return nil }
            return url
        }

        /// 调试覆盖的单个 appcast 地址；没配 / 不是回环地址 → nil
        static var appcastURL: URL? {
            loopbackURL(UserDefaults.standard.string(forKey: UpdateController.appcastOverrideKey))
        }

        /// 调试覆盖的发布页地址；没配 / 不是回环地址 → nil
        static var releasesPageURL: URL? {
            loopbackURL(UserDefaults.standard.string(forKey: UpdateController.releasesPageOverrideKey))
        }
        #else
        static var appcastURL: URL? { nil }
        static var releasesPageURL: URL? { nil }
        #endif
    }

    private var isChecking = false
    private var isDownloading = false
    /// 最近一次采用的 feed（迟到源比较 / 合并下载镜像用）
    private var adoptedFeed: UpdateFeed?
    /// 本轮检查中迟到源带来的更高版本：等当前弹窗结束后再补提示
    private var pendingUpgradeFeed: UpdateFeed?
    /// 最近一次 check 是否为手动（迟到源补提示沿用同一强度）
    private var lastCheckForce = false
    /// 下载 / 校验 / 解压期间显示的进度面板（可取消）
    private var progressPanel: UpdateProgressPanelController?
    /// 下载任务（取消 = 取消整个下载 / 校验 / 解压）
    private var downloadTask: Task<Void, Never>?
    /// 是否已进入安装阶段：进去之后忽略取消请求（面板关窗也会回调取消，不能把安装/回滚打断）
    private var isInstalling = false
    /// 本次下载尝试过的下载源显示名（失败提示里告诉用户查过哪些源）
    private var attemptedDownloadSources: [String] = []

    /// 当前运行 App 的 Team ID：旧 App 还在原位时缓存一次。
    /// 安装阶段旧 App 被移到备份后 `Bundle.main.bundleURL` 路径已经不存在，不能再现读（会得到 nil → Release fail-closed 误拒）。
    private static let runningTeamIdentifier: String? = teamIdentifier(ofAppAt: Bundle.main.bundleURL)

    private init() {
        _ = Self.runningTeamIdentifier
        // 调试覆盖只在 Debug 构建里生效（Release 里 DebugOverrides 恒返回 nil，连 UserDefaults 都不读）
        if let url = DebugOverrides.appcastURL {
            overrideAppcastURL = url
        }
        if let url = DebugOverrides.releasesPageURL {
            releasesPageURL = url
            releasesPageOverridden = true
        }
    }

    // MARK: - 入口

    /// 启动后延迟调用：距上次检查超过 24h 才自动查（没新版 / 失败都静默）
    @MainActor
    func autoCheckIfDue() {
        // 顺手清掉上次更新留下的旧 App 备份（沙盒容器临时目录里）和 /Applications 下崩溃残留的暂存目录
        // （没有目录访问权限时读不到，安静跳过；拿到授权后的安装流程里还会再清一次）
        let targetParent = UpdateInstall.installTarget(runningApp: Bundle.main.bundleURL)?
            .deletingLastPathComponent()
        // 新版本自己启动成功（例如延迟重启场景旧进程已退出）：确认之前留下的待确认备份
        UpdateInstall.confirmPendingBackups(in: FileManager.default.temporaryDirectory,
                                            runningVersion: currentVersionProvider())
        UpdateInstall.cleanupStaleBackups(in: FileManager.default.temporaryDirectory,
                                          stagingParent: targetParent)
        // 「不再提醒」= 不再自动检查（手动「检查更新…」仍可用，设置里可重新打开）
        if UpdatePreferencesStore.load().autoRemindersDisabled {
            updateLogger.info("自动检查更新：已关闭自动提醒，跳过")
            return
        }
        if let last = UserDefaults.standard.object(forKey: lastCheckedKey) as? Date,
           Date().timeIntervalSince(last) < autoCheckInterval {
            return
        }
        check(force: false)
    }

    /// 检查更新；`force = true`（菜单「检查更新…」）时：已是最新 / 失败都会弹提示
    @MainActor
    func check(force: Bool) {
        // 正在下载：把进度面板提到最前，不重复开一轮
        if isDownloading {
            progressPanel?.show()
            return
        }
        // 正在查（可能还停在上一次「发现新版本」面板等用户选择）：手动检查就把面板提到最前，不静默吞掉
        guard !isChecking else {
            if force { UpdateNotesPanelController.bringActiveToFront() }
            return
        }
        isChecking = true
        lastCheckForce = force
        adoptedFeed = nil
        pendingUpgradeFeed = nil
        // 手动「检查更新…」给个轻提示：延迟 0.15 秒再显示（极快返回时不闪一下）
        let hud: UpdateCheckingHUD? = force ? UpdateCheckingHUD() : nil
        hud?.show(after: 0.15)
        Task { @MainActor in
            defer {
                self.isChecking = false
                self.pendingUpgradeFeed = nil
                hud?.close()
            }
            do {
                let feed = try await fetchFeed()
                hud?.close()
                UserDefaults.standard.set(Date(), forKey: lastCheckedKey)
                await self.runCheckFlow(firstFeed: feed, force: force)
            } catch {
                hud?.close()
                updateLogger.info("检查更新失败: \(error.localizedDescription, privacy: .private)")
                if force { showCheckFailed(error) }
            }
        }
    }

    /// 依次处理本轮检查的 feed：首个采用的结果 + 本轮期间迟到源带来的更高版本（补提示）。
    /// 每个 feed 都要重新过「是否更新 / 系统兼容 / 提醒策略」再弹窗。
    @MainActor
    private func runCheckFlow(firstFeed: UpdateFeed, force: Bool) async {
        var feed = firstFeed
        while true {
            await handleVerifiedFeed(feed, force: force)
            guard let next = pendingUpgradeFeed, Self.isHigherVersion(next.version, than: feed.version) else { return }
            pendingUpgradeFeed = nil
            guard !isDownloading else {
                updateLogger.info("更新源迟到：已开始下载更新，跳过补提示（v\(next.version, privacy: .public)）")
                return
            }
            adoptedFeed = next
            feed = next
        }
    }

    /// 一份验签通过的 feed：是否有新版 → 系统是否兼容 → 提醒策略 → 弹窗并按用户选择分流
    @MainActor
    private func handleVerifiedFeed(_ feed: UpdateFeed, force: Bool) async {
        let current = currentVersionProvider()
        guard SemVer.isNewer(current: current, latest: feed.version) else {
            updateLogger.info("检查更新：已是最新（当前 \(current, privacy: .public)）")
            if force { showUpToDate(current: current) }
            return
        }
        guard feed.isCompatible(withSystemVersion: systemVersionProvider()) else {
            updateLogger.info("检查更新：\(feed.version, privacy: .public) 需要更高系统")
            if force {
                showAlert(
                    title: L10n.t("发现新版本 %@", "Update Available: %@", String(describing: (feed.version))),
                    message: L10n.t("这个版本需要 macOS %@，当前系统是 %@。", "This version requires macOS %@; you are on %@.", String(describing: (feed.minOS ?? "?")), String(describing: (systemVersionProvider()))),
                    buttons: [L10n.t("打开发布页", "Open Releases Page"), L10n.t("取消", "Cancel")],
                    primaryOpensReleases: true
                )
            }
            return
        }
        // 自动检查遵守「跳过此版本 / 不再提醒」；手动「检查更新…」照常弹面板
        if !force {
            let preferences = UpdatePreferencesStore.load()
            guard UpdateReminderPolicy.shouldAutoPrompt(version: feed.version, preferences: preferences) else {
                updateLogger.info("检查更新：\(feed.version, privacy: .public) 已被跳过或已关闭自动提醒，不弹窗")
                return
            }
        }
        await promptUpdate(feed, current: current)
    }

    /// 迟到源结果（首源已采用后才回来，主线程处理）：更高版本 → 补提示；同版本 → 合并镜像；冲突 → 只记录
    @MainActor
    private func handleLateSourceOutcome(_ outcome: UpdateSourceOutcome) {
        guard let late = outcome.feed else {
            updateLogger.info("更新源迟到失败：\(outcome.releasesPageURL.absoluteString, privacy: .public)（首源已采用，忽略）")
            return
        }
        guard let adopted = adoptedFeed else { return }
        switch UpdateFeedSelection.decideLate(adopted: adopted, late: late) {
        case .ignore:
            updateLogger.info("更新源迟到：与已采用结果一致或更低，忽略（v\(late.version, privacy: .public)）")
        case .merge(let merged):
            adoptedFeed = merged
            updateLogger.info("更新源迟到：同版本可合并下载镜像（v\(merged.version, privacy: .public)）")
        case .conflict:
            updateLogger.error("更新源迟到：同版本安全字段不一致（v\(late.version, privacy: .public)）；已采用的首源 appcast 验签通过，仍可用")
        case .upgrade(let higher):
            updateLogger.info("更新源迟到：发现更高版本 v\(higher.version, privacy: .public)，准备补提示")
            offerLateUpgrade(higher)
        }
    }

    /// 迟到源带来的更高版本：本轮还在进行就先记下（等当前弹窗结束由 `runCheckFlow` 接着提示），
    /// 已结束（面板关了 / 结果已提示完）就直接补一轮。
    @MainActor
    private func offerLateUpgrade(_ feed: UpdateFeed) {
        guard !isDownloading else {
            updateLogger.info("更新源迟到：已在下载更新，跳过补提示（v\(feed.version, privacy: .public)）")
            return
        }
        if isChecking {
            if let pending = pendingUpgradeFeed, !Self.isHigherVersion(feed.version, than: pending.version) { return }
            pendingUpgradeFeed = feed
            return
        }
        isChecking = true
        adoptedFeed = feed
        let force = lastCheckForce
        Task { @MainActor in
            defer {
                self.isChecking = false
                self.pendingUpgradeFeed = nil
            }
            await self.runCheckFlow(firstFeed: feed, force: force)
        }
    }

    /// `lhs` 的版本号是否严格高于 `rhs`（任一解析失败 → false）
    private static func isHigherVersion(_ lhs: String, than rhs: String) -> Bool {
        guard let l = SemVer(lhs), let r = SemVer(rhs) else { return false }
        return l > r
    }

    // MARK: - 网络

    /// 拉取 appcast：调试覆盖（仅 Debug 构建，且仅回环地址）走单源不验签；
    /// 生产**首源即出**：并发查 GitHub + Gitee，第一个验签通过的 feed 立刻返回（不等慢源）；
    /// 其余源继续后台查，迟到结果交给 `handleLateSourceOutcome`（更高版本补提示 / 同版本合并镜像 / 冲突记录）。
    /// 全部源都失败才整体失败（错误优先签名失败）。
    @MainActor
    private func fetchFeed() async throws -> UpdateFeed {
        if let overrideAppcastURL {
            let feed = try await Self.fetchFeed(kind: .appcast(overrideAppcastURL), requireSignature: false)
            adoptedFeed = feed
            return feed
        }
        let winner = await UpdateSourceRace.firstAvailable(
            sources: UpdateSourceCatalog.productionSources,
            load: { source in await Self.loadSource(source) },
            onLateOutcome: { [weak self] outcome in
                Task { @MainActor in self?.handleLateSourceOutcome(outcome) }
            }
        )
        guard let feed = winner.feed else {
            if let error = winner.failureError { throw error }
            throw URLError(.badServerResponse)
        }
        // 发布页跟随先到的成功源（两源都成功时即先到的那个；仅影响「打开发布页」降级入口）
        if !releasesPageOverridden {
            releasesPageURL = winner.releasesPageURL
        }
        adoptedFeed = feed
        return feed
    }

    private static func loadSource(_ source: UpdateCheckSource) async -> UpdateSourceOutcome {
        do {
            let feed = try await fetchFeed(kind: source.kind, requireSignature: true)
            updateLogger.info("更新源成功：\(source.releasesPageURL.absoluteString, privacy: .public) → v\(feed.version, privacy: .public)")
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: feed, failureError: nil)
        } catch let error as UpdateError {
            updateLogger.info("更新源失败：\(source.releasesPageURL.absoluteString, privacy: .public)（\(String(describing: error), privacy: .private)）")
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: error)
        } catch {
            updateLogger.info("更新源失败：\(source.releasesPageURL.absoluteString, privacy: .public)（\(error.localizedDescription, privacy: .private)）")
            return UpdateSourceOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: nil)
        }
    }

    private static func fetchFeed(kind: UpdateCheckSourceKind, requireSignature: Bool) async throws -> UpdateFeed {
        switch kind {
        case .appcast(let url):
            let data = try await fetchData(url)
            return try decodeFeed(data, requireSignature: requireSignature)
        case .giteeLatestRelease(let apiURL):
            let releaseData = try await fetchData(apiURL)
            guard let appcastURL = GiteeReleaseLookup.appcastURL(fromLatestReleaseJSON: releaseData) else {
                throw URLError(.cannotParseResponse)
            }
            let data = try await fetchData(appcastURL)
            return try decodeFeed(data, requireSignature: requireSignature)
        }
    }

    private static func decodeFeed(_ data: Data, requireSignature: Bool) throws -> UpdateFeed {
        guard let feed = UpdateFeed.parse(data) else {
            throw URLError(.cannotParseResponse)
        }
        if requireSignature {
            guard UpdateSignature.verifyPinned(feed: feed) else {
                updateLogger.error("appcast 签名校验失败（v\(feed.version, privacy: .public)）")
                throw UpdateError.signatureInvalid
            }
        }
        return feed
    }

    private static func fetchData(_ url: URL) async throws -> Data {
        try await UpdateBoundedDataFetcher.fetch(url: url, timeout: 5, resourceTimeout: 12,
                                                 maxBytes: UpdateDownloadPolicy.maxMetadataResponseBytes)
    }

    private enum CandidateOutcome: Sendable {
        /// 下好了：候选地址 + 临时 zip 文件（还没校验）
        case downloaded(url: URL, file: URL)
        case failed
        case tooLarge
        case cancelled
    }

    /// 并发尝试所有下载地址（GitHub 主地址 + Gitee 镜像）：下完一个校验一个，第一个 SHA-256 校验通过的胜出并取消其余；
    /// 返回校验通过的临时 zip 文件 URL。
    /// 生产路径只接受 HTTPS 下载地址（Debug 的 `-TSHOTAppcastURL` 覆盖才允许 http 方便本地调试）。
    /// - `reporter`：聚合各候选的下载进度并推进阶段（校验 / 校验失败退回下载中）
    /// - 被取消（`Task.cancel`）→ 抛 `CancellationError`，已下好的临时文件一并删掉
    func downloadAndVerify(_ feed: UpdateFeed,
                           reporter: UpdateProgressReporter? = nil) async throws -> URL {
        let fm = FileManager.default
        // 调试覆盖只在 Debug 构建存在且只认回环地址；生产路径一律强制 https
        let allowInsecureHTTP: Bool
        #if DEBUG
        allowInsecureHTTP = overrideAppcastURL != nil
        #else
        allowInsecureHTTP = false
        #endif
        let allURLs = feed.downloadURLs
        let candidates = allURLs.filter {
            UpdateDownloadPolicy.isAllowedDownloadURL($0, allowInsecureHTTP: allowInsecureHTTP)
        }
        if candidates.count != allURLs.count {
            let rejected = allURLs.filter { !candidates.contains($0) }
                .map(\.absoluteString).joined(separator: ", ")
            updateLogger.error("已拒绝非 HTTPS 的更新包下载地址：\(rejected, privacy: .public)")
        }
        guard !candidates.isEmpty else { throw UpdateError.insecureURL }

        let outcome = await withTaskGroup(of: CandidateOutcome.self) { group -> (winnerFile: URL?, winnerSource: URL?, checksumMismatch: Bool, tooLarge: Bool) in
            for url in candidates {
                group.addTask { await Self.downloadCandidate(from: url, reporter: reporter) }
            }
            var winnerFile: URL?
            var winnerSource: URL?
            var sawChecksumMismatch = false
            var sawTooLarge = false
            while let item = await group.next() {
                if winnerFile != nil {
                    // 已决出胜者：其余候选下好的文件直接删掉（任务已取消）
                    if case .downloaded(_, let file) = item { try? fm.removeItem(at: file) }
                    continue
                }
                switch item {
                case .downloaded(let url, let file):
                    reporter?.enterVerifying()
                    let digest = await Self.sha256Hex(ofFile: file)
                    if digest == feed.sha256 {
                        winnerFile = file
                        winnerSource = url
                        group.cancelAll()
                    } else {
                        updateLogger.error("候选包校验失败：\(UpdateProgressText.sourceName(for: url), privacy: .public)（\(url.absoluteString, privacy: .public)）期望 \(feed.sha256, privacy: .public)，实际 \(digest ?? "nil", privacy: .public)")
                        try? fm.removeItem(at: file)
                        sawChecksumMismatch = true
                        // 还有别的候选在下：剔除这个候选，回到下载中继续等
                        reporter?.rejectCandidate(url: url)
                    }
                case .tooLarge:
                    sawTooLarge = true
                case .failed, .cancelled:
                    break
                }
            }
            return (winnerFile, winnerSource, sawChecksumMismatch, sawTooLarge)
        }
        if let winnerFile = outcome.winnerFile {
            if let source = outcome.winnerSource {
                updateLogger.info("更新包下载并校验通过：来自 \(UpdateProgressText.sourceName(for: source), privacy: .public)（\(source.absoluteString, privacy: .public)）")
            } else {
                updateLogger.info("更新包下载并校验通过")
            }
            return winnerFile
        }
        try Task.checkCancellation()
        if outcome.checksumMismatch { throw UpdateError.checksumMismatch }
        if outcome.tooLarge { throw UpdateError.downloadTooLarge }
        throw URLError(.badServerResponse)
    }

    /// 下载一个候选地址（不校验，校验由调用方在拿到文件后做）；进度报给 reporter
    private static func downloadCandidate(from url: URL,
                                          reporter: UpdateProgressReporter?) async -> CandidateOutcome {
        do {
            let file = try await UpdateFileDownload.run(url: url, timeout: 15, resourceTimeout: 300) { received, expected in
                reporter?.update(url: url, receivedBytes: received,
                                 totalBytes: expected > 0 ? expected : nil)
            }
            reporter?.complete(url: url)
            return .downloaded(url: url, file: file)
        } catch is CancellationError {
            return .cancelled
        } catch let error as URLError where error.code == .cancelled {
            return .cancelled
        } catch let error as UpdateError where error == .downloadTooLarge {
            updateLogger.error("候选包超过体积上限：\(UpdateProgressText.sourceName(for: url), privacy: .public)（\(url.absoluteString, privacy: .public)）")
            reporter?.candidateFailed(url: url)
            return .tooLarge
        } catch {
            updateLogger.info("候选下载失败：\(UpdateProgressText.sourceName(for: url), privacy: .public)（\(url.absoluteString, privacy: .public)）（\(error.localizedDescription, privacy: .private)）")
            // 失败的候选从聚合里剔除：进度条和「当前下载源」自动切到还在下的其它源
            reporter?.candidateFailed(url: url)
            return .failed
        }
    }

    /// 算文件的 SHA-256（后台线程算，不阻塞主线程）；读不了返回 nil
    private static func sha256Hex(ofFile file: URL) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// ditto 解压到临时目录并校验解出来的 App（路径安全 → bundle id → 代码签名 / Team ID）；返回新 App 的 URL。
    /// 取消（`Task.cancel`）时 terminate ditto、删掉解压目录并抛 `CancellationError`。
    func unzipAndValidate(_ zipURL: URL,
                          expectedBundleID: String? = Bundle.main.bundleIdentifier) async throws -> URL {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory
            .appendingPathComponent("tShot-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            // 解压前先看条目清单：带 `..` / 绝对路径的 zip 直接拒，别让它往解压目录外写文件
            try await Self.validateZipEntries(zipURL)
            try Task.checkCancellation()

            let process = CancelableProcess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
                                            arguments: ["-x", "-k", zipURL.path, directory.path])
            let status = try await process.run()
            guard status == 0 else { throw UpdateError.unzipFailed }
            try Task.checkCancellation()

            // 解压后限制目录总大小 / 文件数，防 zip 炸弹写满容器磁盘
            guard let stats = UpdateInstall.directoryContentStats(at: directory),
                  UpdateArchivePolicy.isExtractedContentAllowed(totalBytes: stats.totalBytes,
                                                                fileCount: stats.fileCount) else {
                updateLogger.error("更新包解压后超过大小或文件数上限，已拒绝")
                throw UpdateError.unzipFailed
            }

            let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            guard let appURL = entries.first(where: { $0.pathExtension == "app" }) else {
                throw UpdateError.bundleMismatch
            }
            // 解压出来的 .app 必须真在解压目录里（先解析符号链接）：zip 里塞一个指向别处的软链，
            // 后面「验签 / 清隔离 / 装进 Applications」就会作用在解压目录之外的路径上
            guard UpdateInstall.isInside(appURL, directory: directory) else {
                updateLogger.error("更新包解出的 App 解析符号链接后跑出了解压目录，已拒绝：\(appURL.path, privacy: .private)")
                throw UpdateError.bundleMismatch
            }
            guard let bundle = Bundle(url: appURL), bundle.bundleIdentifier == expectedBundleID else {
                throw UpdateError.bundleMismatch
            }
            // bundle id 一样不等于「是同一个开发者发的」：解压后先让系统验签（签名有效 + identifier + Team requirement），
            // 通过才清 quarantine —— 否则「清隔离 + 装进 Applications」等于绕开 Gatekeeper 装任意 App
            try Self.verifyCodeSignature(ofAppAt: appURL, expectedBundleID: expectedBundleID)
            // 沙盒里 URLSession 下的 zip 带 com.apple.quarantine，解压后 .app 也带着 —— 不清掉的话
            // 替换安装（或拖进「应用程序」）后一启动就被 Gatekeeper 拦成「打不开」
            UpdateInstall.stripQuarantine(from: appURL)
            return appURL
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// 解压前用 `/usr/bin/unzip -Z1` 列出 zip 条目（`Process` + 参数数组，不走 shell）：
    /// 列清单失败（退出码非 0 / 解不出条目名 / 输出或条目数超限）或发现绝对路径 / `..` 上跳条目 → 整包拒掉（`unzipFailed`）。
    private static func validateZipEntries(_ zipURL: URL) async throws {
        let process = CancelableProcess(executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
                                        arguments: ["-Z1", zipURL.path],
                                        capturesStandardOutput: true,
                                        maxOutputBytes: UpdateArchivePolicy.maxListingBytes)
        let status = try await process.run()
        guard !process.standardOutputTruncated else {
            updateLogger.error("更新包条目清单超过大小上限，已拒绝")
            throw UpdateError.unzipFailed
        }
        guard status == 0 else {
            updateLogger.error("更新包条目清单读取失败：unzip -Z1 退出码 \(status, privacy: .public)")
            throw UpdateError.unzipFailed
        }
        let outputData = process.standardOutputData
        guard UpdateArchivePolicy.isListingSizeAllowed(outputData.count) else {
            updateLogger.error("更新包条目清单超过大小上限，已拒绝")
            throw UpdateError.unzipFailed
        }
        // 条目名按 UTF-8 解（unzip -Z1 一行一条）；解不出来说明包本身不干净，一并拒掉
        guard let listing = String(data: outputData, encoding: .utf8) else {
            updateLogger.error("更新包条目清单不是 UTF-8 文本，已拒绝")
            throw UpdateError.unzipFailed
        }
        let entries = listing.split(separator: "\n").map(String.init)
        guard UpdateArchivePolicy.isEntryCountAllowed(entries.count) else {
            updateLogger.error("更新包条目数超过上限，已拒绝")
            throw UpdateError.unzipFailed
        }
        if let bad = entries.first(where: { !UpdateInstall.isSafeArchiveEntry($0) }) {
            updateLogger.error("更新包含可疑路径条目，已拒绝：\(bad, privacy: .public)")
            throw UpdateError.unzipFailed
        }
    }

    /// 校验解压出的新包是**同一个开发者**签的（fail-closed）：
    /// - `SecCodeCopySigningInformation` 取到的 identifier 必须等于期望 bundle id
    /// - 当前 App 有 Team ID → 必须满足 `identifier + anchor apple generic + certificate leaf[subject.OU] == Team`
    /// - 当前 App 无 Team（本地 ad-hoc 调试）→ Release 直接拒绝；仅 DEBUG 允许 ad-hoc（仍要求签名有效 + identifier 一致）
    /// - 校验 flags 始终带全架构 + 嵌套代码 + 严格校验
    ///
    /// appcast 的 Ed25519 签名只保证「这份 appcast 是我发的 + zip 的 SHA-256 对得上」，管不到 zip 里的 .app
    /// 是不是同一个 Team 签的、有没有被换过 —— 只有让系统（Security 框架）验签才知道，
    /// 这也是清 quarantine（放开 Gatekeeper）之前必须先过的一关。
    /// 失败一律抛 `UpdateError.bundleMismatch`（复用已有文案，不新增 L10n 词条）。
    private static func verifyCodeSignature(ofAppAt appURL: URL,
                                            expectedBundleID: String? = Bundle.main.bundleIdentifier) throws {
        guard let expectedBundleID, !expectedBundleID.isEmpty else {
            updateLogger.error("签名校验：没有期望的 bundle id，已拒绝")
            throw UpdateError.bundleMismatch
        }
        let currentTeam = Self.runningTeamIdentifier
        switch UpdateCodeSignaturePolicy.teamPolicy(currentTeamIdentifier: currentTeam,
                                                    allowAdHocCurrentApp: allowsAdHocCurrentApp) {
        case .rejectMissingTeam:
            updateLogger.error("签名校验：当前 App 没有 Team ID（ad-hoc / 本地构建），Release 下拒绝安装更新")
            throw UpdateError.bundleMismatch
        case .requireTeam(let expectedTeam):
            guard let requirementText = UpdateCodeSignaturePolicy.requirement(bundleIdentifier: expectedBundleID,
                                                                             teamIdentifier: expectedTeam) else {
                updateLogger.error("签名校验：bundle id / Team ID 非法，无法构造 requirement，已拒绝")
                throw UpdateError.bundleMismatch
            }
            guard isSignatureValid(ofAppAt: appURL, expectedIdentifier: expectedBundleID,
                                   requirementText: requirementText, expectedTeam: expectedTeam) else {
                throw UpdateError.bundleMismatch
            }
        case .allowAdHoc:
            // 仅 DEBUG：本地 ad-hoc 调试没有证书可比，仍要求签名有效 + identifier 一致
            guard isSignatureValid(ofAppAt: appURL, expectedIdentifier: expectedBundleID,
                                   requirementText: nil, expectedTeam: nil) else {
                throw UpdateError.bundleMismatch
            }
        }
    }

    /// 仅 DEBUG 构建允许「当前 App 无 Team 时退回 ad-hoc 校验」；Release 一律 fail-closed
    private static var allowsAdHocCurrentApp: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// 静态代码签名校验 flags：全架构 + 嵌套代码 + 严格校验（常量值已对照 SDK SecStaticCode.h）
    private static let staticCodeValidationFlags = SecCSFlags(
        rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    /// 静态代码签名校验：identifier 必须匹配；有 requirement 时必须满足（anchor + Team）；
    /// 校验含嵌套代码 / 资源封印 / 全架构。未签名 / 签名被改 / 文件被换 → false。
    private static func isSignatureValid(ofAppAt url: URL, expectedIdentifier: String,
                                         requirementText: String?, expectedTeam: String?) -> Bool {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            updateLogger.error("签名校验：无法读取静态代码 \(url.lastPathComponent, privacy: .public)（\(created, privacy: .public)）")
            return false
        }
        var info: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard infoStatus == errSecSuccess,
              let dict = info as? [String: Any],
              let identifier = dict[kSecCodeInfoIdentifier as String] as? String else {
            updateLogger.error("签名校验：无法读取签名信息 \(url.lastPathComponent, privacy: .public)（\(infoStatus, privacy: .public)）")
            return false
        }
        guard identifier == expectedIdentifier else {
            updateLogger.error("签名校验：identifier 不一致（更新包 \(identifier, privacy: .public)，期望 \(expectedIdentifier, privacy: .public)）")
            return false
        }
        if let expectedTeam {
            let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
            guard team == expectedTeam else {
                updateLogger.error("签名校验：Team ID 不一致（更新包 \(team ?? "无", privacy: .public)，当前 App \(expectedTeam, privacy: .public)），已拒绝安装")
                return false
            }
        }
        var requirement: SecRequirement?
        if let requirementText {
            let reqStatus = SecRequirementCreateWithString(requirementText as CFString,
                                                          SecCSFlags(rawValue: 0),
                                                          &requirement)
            guard reqStatus == errSecSuccess, let requirement else {
                updateLogger.error("签名校验：requirement 构造失败（\(reqStatus, privacy: .public)）")
                return false
            }
        }
        let validity = SecStaticCodeCheckValidity(code, staticCodeValidationFlags, requirement)
        guard validity == errSecSuccess else {
            updateLogger.error("签名校验：签名无效 \(url.lastPathComponent, privacy: .public)（\(validity, privacy: .public)）")
            return false
        }
        return true
    }

    /// bundle 签名信息里的 Team ID；读不到 / 没有（ad-hoc 签名、平台二进制）→ nil
    private static func teamIdentifier(ofAppAt url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// 无 UI 的完整准备流程：下载 → SHA-256 校验 → 条目清单检查 → 解压 → bundle id / 代码签名校验；返回新 App 的 URL。
    /// 供测试 / 命令行复用（界面流程在 `startDownload` 里调用它）。
    /// - `reporter`：下载 / 校验 / 解压各阶段的进度出口；取消时抛 `CancellationError` 并清掉临时文件
    func downloadAndPrepare(feed: UpdateFeed,
                            expectedBundleID: String? = Bundle.main.bundleIdentifier,
                            reporter: UpdateProgressReporter? = nil) async throws -> URL {
        let zipURL = try await downloadAndVerify(feed, reporter: reporter)
        defer { try? FileManager.default.removeItem(at: zipURL) }   // 解压完把临时 zip 删掉
        try Task.checkCancellation()
        reporter?.enterUnzipping()
        let appURL = try await unzipAndValidate(zipURL, expectedBundleID: expectedBundleID)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
            throw CancellationError()
        }
        return appURL
    }

    // MARK: - UI 弹窗（MainActor）

    @MainActor
    private func promptUpdate(_ feed: UpdateFeed, current: String) async {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        // 跨版本：把当前版本之后每个版本的说明都列出来（appcast.json 的 history；老源只有最新 notes）
        let entries = feed.notesSince(currentVersion: current)
        let preferences = UpdatePreferencesStore.load()
        let choice = await UpdateNotesPanelController.run(version: feed.version, currentVersion: current, entries: entries,
                                                    showsDisableReminders: !preferences.autoRemindersDisabled)
        switch choice {
        case .install:
            // 弹窗期间若有同版本迟到源合并了下载镜像，优先用合并后的（多一个下载候选）
            let downloadFeed = adoptedFeed?.version == feed.version ? (adoptedFeed ?? feed) : feed
            startDownload(downloadFeed)
        case .openReleases:
            openReleasesPage()
        case .skipVersion:
            // 只跳过这一个版本；更高版本照常提醒
            var updated = preferences
            updated.skippedVersion = SemVer(feed.version)?.string ?? feed.version
            UpdatePreferencesStore.save(updated)
        case .disableReminders:
            var updated = preferences
            updated.autoRemindersDisabled = true
            UpdatePreferencesStore.save(updated)
        case .later:
            break
        }
    }

    @MainActor
    private func showUpToDate(current: String) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("已是最新版本", "You're Up to Date")
        alert.informativeText = L10n.t("当前版本 %@", "Current version %@", String(describing: (current)))
        alert.addButton(withTitle: L10n.t("好", "OK"))
        alert.addButton(withTitle: L10n.t("打开发布页", "Open Releases Page"))
        if alert.runModal() == .alertSecondButtonReturn {
            openReleasesPage()
        }
    }

    @MainActor
    private func showCheckFailed(_ error: Error) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("检查更新失败", "Update Check Failed")
        alert.informativeText = L10n.t("可能是网络问题，可以打开发布页手动查看最新版本。", "This may be a network issue. You can open the releases page to check manually.")
        alert.addButton(withTitle: L10n.t("打开发布页", "Open Releases Page"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            openReleasesPage()
        }
    }

    /// 开始下载更新：显示进度面板（阶段文案 + 进度条 + 取消），下载 / 校验 / 解压完自动进入安装
    @MainActor
    private func startDownload(_ feed: UpdateFeed) {
        guard !isDownloading else { return }
        isDownloading = true
        isInstalling = false

        let panel = UpdateProgressPanelController(version: feed.version)
        panel.onCancel = { [weak self] in
            self?.cancelDownload()
        }
        progressPanel = panel
        attemptedDownloadSources = Self.uniqueSourceNames(feed.downloadURLs)
        // 进度回调来自后台下载线程 / 流程线程：统一经主队列有序刷新面板（FIFO，不会乱序）
        let reporter = UpdateProgressReporter(onPhase: { [weak self] phase in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyProgress(phase) }
            }
        }, onSourceChange: { [weak self] source in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyDownloadSource(source) }
            }
        })
        panel.update(reporter.currentPhase)
        panel.show()

        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isDownloading = false
                self.downloadTask = nil
                self.isInstalling = false
            }
            do {
                updateLogger.info("开始下载更新 \(feed.version, privacy: .public)")
                let newApp = try await self.downloadAndPrepare(feed: feed, reporter: reporter)
                try Task.checkCancellation()
                updateLogger.info("更新下载并解压完成: \(newApp.lastPathComponent, privacy: .public)")
                // 进入安装阶段后忽略取消请求（关窗回调 / 外部 task.cancel 都不能打断安装）
                self.isInstalling = true
                reporter.enterInstalling()
                // 让「正在安装」先画出来；先把 sleep 做完再验签（验签必须留在 sleep 之后，否则中间存在可换包窗口）
                try? await Task.sleep(nanoseconds: 250_000_000)
                do {
                    try Task.checkCancellation()
                } catch {
                    // 安装前被取消：清掉解压出来的新 App 目录，别留在临时目录里
                    try? FileManager.default.removeItem(at: newApp.deletingLastPathComponent())
                    throw error
                }
                // sleep 之后再做最后一次验签；失败清掉临时目录，不进入安装
                do {
                    try Self.verifyCodeSignature(ofAppAt: newApp)
                } catch {
                    try? FileManager.default.removeItem(at: newApp.deletingLastPathComponent())
                    throw error
                }
                self.closeProgressPanel()
                self.installAndRelaunch(newApp: newApp)
            } catch is CancellationError {
                updateLogger.info("已取消更新")
                self.finishDownload(cancelled: true)
            } catch let error as URLError where error.code == .cancelled {
                updateLogger.info("已取消更新")
                self.finishDownload(cancelled: true)
            } catch {
                updateLogger.info("下载更新失败: \(error.localizedDescription, privacy: .private)")
                self.finishDownload(cancelled: false, error: error)
            }
        }
    }

    /// 进度回调（主线程）：刷新面板
    @MainActor
    private func applyProgress(_ phase: UpdateProgressPhase) {
        guard progressPanel != nil else { return }
        progressPanel?.update(phase)
    }

    /// 当前下载源变化（主线程）：刷新面板上的「下载源：…」提示并记日志
    @MainActor
    private func applyDownloadSource(_ source: URL?) {
        if let source {
            updateLogger.info("当前下载源：\(UpdateProgressText.sourceName(for: source), privacy: .public)（\(source.absoluteString, privacy: .public)）")
        } else {
            updateLogger.info("当前没有可用的下载源")
        }
        progressPanel?.updateSource(source)
    }

    /// 下载地址 → 去重后的来源显示名（保持原顺序）
    private static func uniqueSourceNames(_ urls: [URL]) -> [String] {
        var names: [String] = []
        for url in urls {
            let name = UpdateProgressText.sourceName(for: url)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// 点「取消」/ Esc / 关窗：取消整个下载 / 校验 / 解压任务；进入安装阶段后忽略取消
    @MainActor
    private func cancelDownload() {
        guard isDownloading, let task = downloadTask, !task.isCancelled else { return }
        guard !isInstalling else {
            updateLogger.info("正在安装更新，忽略取消请求")
            return
        }
        updateLogger.info("用户取消更新下载")
        task.cancel()
    }

    /// 下载流程结束（失败 / 取消）：关掉进度面板；不是用户主动取消就弹失败提示
    @MainActor
    private func finishDownload(cancelled: Bool, error: Error? = nil) {
        closeProgressPanel()
        guard !cancelled, let error else { return }   // 主动取消：安静关掉面板即可
        var message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if !attemptedDownloadSources.isEmpty {
            message += "\n\n" + L10n.t("已尝试下载源：%@", "Tried download sources: %@",
                                       attemptedDownloadSources.joined(separator: " / "))
        }
        showAlert(
            title: L10n.t("下载更新失败", "Update Download Failed"),
            message: message,
            buttons: [L10n.t("打开发布页", "Open Releases Page"), L10n.t("取消", "Cancel")],
            primaryOpensReleases: true
        )
    }

    @MainActor
    private func closeProgressPanel() {
        progressPanel?.close()
        progressPanel = nil
    }

    // MARK: - 自动安装 + 重启

    /// 下载校验完 → 直接替换当前 App 并重启新版本。
    /// 替换的是 `Bundle.main.bundleURL`（App 自己所在位置，通常是 /Applications/tShot.app）。
    /// 沙盒下写不了 App 所在目录：先看有没有存过的目录授权，没有就弹一次 NSOpenPanel 请用户选一下该目录。
    @MainActor
    private func installAndRelaunch(newApp: URL) {
        let running = Bundle.main.bundleURL.standardizedFileURL
        guard let target = UpdateInstall.installTarget(runningApp: running) else {
            // 被 App Translocation 到了只读随机路径（通常是从下载目录 / 磁盘映像直接双击打开的），
            // 原位替换不了，「应用程序」里也没有可替换的同名 App → 退回手动安装并说清楚
            fallbackToManualInstall(newApp: newApp,
                                    reason: L10n.t("当前运行的 tShot 在系统的只读临时位置（App Translocation，常见于从下载目录直接双击打开）。请把 Finder 里的 tShot 拖到「应用程序」文件夹，然后从「应用程序」里打开，之后就能一键更新了。",
                                                   "The running tShot is at a read-only App Translocation location (usually because it was opened straight from Downloads). Drag tShot from Finder into the Applications folder and open it from there — updates will install in one click afterwards."))
            return
        }
        let parent = target.deletingLastPathComponent()

        guard let access = requestInstallFolderAccess(to: parent) else {
            // 用户没授权（取消）或选的不是当前目录 → 退回手动安装
            fallbackToManualInstall(newApp: newApp,
                                    reason: L10n.t("需要授权访问 tShot 所在文件夹才能自动安装（选「应用程序」文件夹即可，之后更新就不用再授权了）。",
                                                   "Access to the folder containing tShot is needed to install automatically (choose the Applications folder; you'll only be asked once)."))
            return
        }

        // 已经拿到目录授权：顺手清掉上次崩溃残留的暂存目录（/Applications/.tShot-update-staging-*）
        UpdateInstall.cleanupStaleBackups(in: FileManager.default.temporaryDirectory,
                                          stagingParent: parent)
        do {
            let result = try UpdateInstall.install(
                newApp: newApp, replacing: target,
                backupDirectory: FileManager.default.temporaryDirectory,
                verify: { try Self.verifyCodeSignature(ofAppAt: $0) })
            updateLogger.info("更新已安装: \(result.appURL.path, privacy: .private)（旧版备份 \(result.backupURL.lastPathComponent, privacy: .public)）")
            // 装完再清一次 quarantine：App 被替换/修改后系统可能重新打隔离属性（「App 管理」保护），
            // 带着它重启会被 Gatekeeper 拦下（还要用户输密码放行，甚至被 App Translocation 走只读路径）
            let quarantineLeft = UpdateInstall.stripQuarantine(from: result.appURL)
            if quarantineLeft > 0 {
                // 沙盒里 removexattr 会被拒（EPERM），清不掉是常态：如实记下来，下面等系统确认框
                updateLogger.info("quarantine 未清干净：还有 \(quarantineLeft, privacy: .public) 个文件带隔离属性（沙盒里 removexattr 被拒）；新版本首次启动会弹系统确认框")
            } else {
                updateLogger.info("新版本 quarantine 已清掉")
            }
            // 装完把解压临时目录（tShot-update-<uuid>）删掉，别留在容器 tmp 里占地方
            try? FileManager.default.removeItem(at: newApp.deletingLastPathComponent())
            relaunch(at: result.appURL, backupURL: result.backupURL,
                     quarantineRemaining: quarantineLeft, access: access)
        } catch {
            access.stop()
            updateLogger.error("自动安装更新失败: \(error.localizedDescription, privacy: .private)")
            fallbackToManualInstall(newApp: newApp,
                                    reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// 拿到「App 所在目录」的写权限：存过的 bookmark 还能用就直接用；没有就弹一次 NSOpenPanel（沙盒要求用户选目录）。
    /// 返回的访问令牌用完后必须 `stop()`（配对 security-scoped 访问，不能只 start 不 stop）。
    @MainActor
    private func requestInstallFolderAccess(to parent: URL) -> InstallFolderAccess? {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: installFolderBookmarkKey),
           let resolved = OutputPreferencesStore.resolveBookmark(data) {
            // 书签里的目录必须就是当前 App 所在目录（对照下面面板分支的比对），否则换不到原位
            if UpdateInstall.isSameDirectory(resolved.url, parent) {
                if resolved.url.startAccessingSecurityScopedResource() {
                    return InstallFolderAccess(url: resolved.url, didStart: true)
                }
            } else {
                updateLogger.error("已存授权目录不对：书签是 \(resolved.url.path, privacy: .private)，应为 \(parent.path, privacy: .private)")
            }
        }

        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = parent
        panel.prompt = L10n.t("授权更新", "Allow Update")
        panel.message = L10n.t("选择 tShot 所在的文件夹，授权它自动安装新版本（只需授权一次）",
                               "Choose the folder that contains tShot to let it install updates automatically (only asked once).")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        // 必须就是当前 App 所在目录（选别处换不到原位）
        guard UpdateInstall.isSameDirectory(url, parent) else {
            updateLogger.error("授权目录不对：选的是 \(url.standardizedFileURL.resolvingSymlinksInPath().path, privacy: .private)，应为 \(parent.standardizedFileURL.resolvingSymlinksInPath().path, privacy: .private)")
            return nil
        }
        if let data = try? url.bookmarkData(options: [.withSecurityScope],
                                            includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: installFolderBookmarkKey)
        }
        guard url.startAccessingSecurityScopedResource() else { return nil }
        return InstallFolderAccess(url: url, didStart: true)
    }

    /// 启动新版本，**确认新进程真的起来了**再退出当前进程。
    /// `openApplication` 报错为 nil 不算数：未公证 App 首次启动会被 Gatekeeper 评估 / 拦下
    /// （实测新版本被拦后直接退出），所以隔一会儿查一下进程列表（bundle id + 可执行路径）；
    /// 没起来就用备份回滚旧版本；回滚失败则保留备份并在提示 / 日志里给出恢复路径。
    ///
    /// - Parameter quarantineRemaining: 安装后仍带 quarantine 的文件数（>0 = 沙盒里清不掉，首次启动会弹系统确认框 /
    ///   需要用户去「系统设置 → 隐私与安全性」点一下「仍要打开」）。这种情况要等用户去点，不能 1.5s 就判失败。
    @MainActor
    private func relaunch(at appURL: URL, backupURL: URL, quarantineRemaining: Int = 0,
                          access: InstallFolderAccess) {
        // 当前实例若是 AppTranslocation 只读副本：挂载点还被自己占着，
        // 直接 open 带 quarantine 的新版本 → LaunchServices 想卸载旧挂载点 → EBUSY(16) →「无法打开 (-47)」
        if UpdateInstall.relaunchPlan(runningApp: Bundle.main.bundleURL) == .delayedOpen {
            scheduleDetachedOpen(at: appURL, backupURL: backupURL, access: access)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let ourPID = ProcessInfo.processInfo.processIdentifier
        let ourBundleID = Bundle.main.bundleIdentifier
        // 新进程可执行路径校验：同 bundle id 的旧进程不算新版本起来了
        let expectedExecutableURL = Bundle(url: appURL)?.executableURL
            ?? appURL.appendingPathComponent("Contents/MacOS/\(Bundle.main.executableURL?.lastPathComponent ?? "tShot")")
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error {
                    updateLogger.error("重启新版本失败: \(error.localizedDescription, privacy: .private)")
                    Self.handleRelaunchFailure(appURL: appURL, backupURL: backupURL)
                    access.stop()
                    return
                }
                // 带 quarantine 时需要等用户过 Gatekeeper（可能去系统设置点「仍要打开」），多给点时间
                let timeout: TimeInterval = quarantineRemaining > 0 ? 120 : 5
                let deadline = Date().addingTimeInterval(timeout)
                Self.waitForNewInstance(ourPID: ourPID, ourBundleID: ourBundleID,
                                        expectedExecutableURL: expectedExecutableURL,
                                        appURL: appURL, backupURL: backupURL,
                                        deadline: deadline, access: access)
            }
        }
    }

    /// 当前实例在 AppTranslocation 里时：用 /bin/sh 起一个「等 2 秒再 open」的子进程，自己先退出。
    /// 沙盒里实测可以起 /bin/sh、子进程能活到父进程退出之后；挂载点随自己退出释放，新版本才打得开。
    @MainActor
    private func scheduleDetachedOpen(at appURL: URL, backupURL: URL, access: InstallFolderAccess) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 路径作为位置参数 "$1" 传入，不拼进 shell 命令串：路径里有 " / $() / 反引号也不会被当成命令执行
        process.arguments = ["-c", "sleep 2; exec /usr/bin/open \"$1\"", "sh", appURL.path]
        do {
            try process.run()
            updateLogger.info("当前实例在 AppTranslocation：延迟打开新版本，旧实例先退出腾挂载点（旧版备份保留在 \(backupURL.path, privacy: .private)，新版确认启动前不会被清理）")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                access.stop()
                exit(0)
            }
        } catch {
            updateLogger.error("延迟打开新版本失败: \(error.localizedDescription, privacy: .private)")
            Self.handleRelaunchFailure(appURL: appURL, backupURL: backupURL)
            access.stop()
        }
    }

    /// 轮询等新实例起来；起来了确认备份并退出自己（单实例保护兜底），超时回滚旧版本。
    @MainActor
    private static func waitForNewInstance(ourPID: pid_t, ourBundleID: String?,
                                           expectedExecutableURL: URL?,
                                           appURL: URL, backupURL: URL,
                                           deadline: Date, access: InstallFolderAccess) {
        let running = NSWorkspace.shared.runningApplications.map {
            (pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier,
             executableURL: $0.executableURL)
        }
        if UpdateInstall.isRelaunched(ourPID: ourPID, bundleIdentifier: ourBundleID,
                                      expectedExecutableURL: expectedExecutableURL,
                                      running: running) {
            updateLogger.info("新版本已启动，旧进程退出")
            UpdateInstall.confirmBackup(backupURL)
            access.stop()
            NSApp.terminate(nil)
            return
        }
        if Date() >= deadline {
            updateLogger.error("重启新版本失败：新进程没有起来（可能被 Gatekeeper 拦下），尝试回滚旧版本")
            Self.handleRelaunchFailure(appURL: appURL, backupURL: backupURL)
            access.stop()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            Self.waitForNewInstance(ourPID: ourPID, ourBundleID: ourBundleID,
                                    expectedExecutableURL: expectedExecutableURL,
                                    appURL: appURL, backupURL: backupURL,
                                    deadline: deadline, access: access)
        }
    }

    /// 新版本没能启动：优先用安装时的备份回滚旧版本；回滚也失败时保留备份并提示恢复路径
    @MainActor
    private static func handleRelaunchFailure(appURL: URL, backupURL: URL) {
        if UpdateInstall.rollback(backupURL: backupURL, to: appURL,
                                  verify: { try Self.verifyCodeSignature(ofAppAt: $0) }) {
            updateLogger.info("新版本未能启动，已自动回滚到旧版本")
            Self.showRelaunchRolledBackAlert()
        } else {
            updateLogger.error("新版本未能启动，回滚旧版本失败；旧版本备份保留在 \(backupURL.path, privacy: .private)")
            Self.showRelaunchFailedAlert(backupURL: backupURL)
        }
    }

    @MainActor
    private static func showRelaunchRolledBackAlert() {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("新版本未能启动，已恢复旧版本", "Update Couldn't Launch — Previous Version Restored")
        alert.informativeText = L10n.t("""
            macOS 可能拦下了新版本的第一次启动。

            已自动恢复到当前版本，你可以稍后再次检查更新。
            """, """
            macOS may have blocked the first launch of the new version.

            The previous version has been restored automatically. You can check for updates again later.
            """)
        alert.addButton(withTitle: L10n.t("好", "OK"))
        alert.runModal()
    }

    @MainActor
    private static func showRelaunchFailedAlert(backupURL: URL) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("新版本未能启动", "Update Couldn't Launch")
        alert.informativeText = L10n.t("""
            新版本没有启动起来，自动恢复旧版本也失败了。

            旧版本备份保留在：
            %@

            请把备份里的 tShot.app 拖回「应用程序」文件夹，或重新下载安装。
            """, """
            The new version failed to start, and automatic rollback also failed.

            Your previous version is backed up at:
            %@

            Move tShot.app from that backup back into Applications, or download the update again.
            """, backupURL.path)
        alert.addButton(withTitle: L10n.t("好", "OK"))
        alert.runModal()
    }

    /// 自动安装走不通时的退路：Finder 里显示新 App，让用户自己拖（旧的手动流程）
    @MainActor
    private func fallbackToManualInstall(newApp: URL, reason: String) {
        NSWorkspace.shared.activateFileViewerSelecting([newApp])
        showAlert(
            title: L10n.t("新版本已下载", "New Version Downloaded"),
            message: reason + "\n\n" + L10n.t("请把 Finder 里的 tShot 拖到「应用程序」文件夹覆盖旧版（系统会询问一次是否替换），然后重新打开 tShot。",
                                              "Drag the new tShot from Finder into the Applications folder to replace the old version (macOS will ask once), then reopen tShot."),
            buttons: [L10n.t("好", "OK")]
        )
    }

    @MainActor
    private func showAlert(title: String, message: String, buttons: [String], primaryOpensReleases: Bool = false) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for title in buttons { alert.addButton(withTitle: title) }
        if alert.runModal() == .alertFirstButtonReturn, primaryOpensReleases {
            openReleasesPage()
        }
    }

    @MainActor
    private func openReleasesPage() {
        NSWorkspace.shared.open(releasesPageURL)
    }
}

/// 持有一次「App 所在目录」的 security-scoped 访问；用完后必须 stop()（幂等，配对 startAccessing）
private final class InstallFolderAccess: @unchecked Sendable {
    private let url: URL
    private let didStart: Bool
    private let lock = NSLock()
    private var stopped = false

    init(url: URL, didStart: Bool) {
        self.url = url
        self.didStart = didStart
    }

    func stop() {
        lock.lock()
        let shouldStop = didStart && !stopped
        if shouldStop { stopped = true }
        lock.unlock()
        if shouldStop { url.stopAccessingSecurityScopedResource() }
    }
}

/// 跑一个子进程并等它退出（不阻塞调用线程）；支持协作取消：取消时 terminate 子进程，`run()` 抛 `CancellationError`。
/// 可选收集标准输出（`capturesStandardOutput`）：`run()` 返回时输出已经收完，用 `standardOutputData` 读。
final class CancelableProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var cancelled = false
    private var finished = false
    private var terminated = false
    /// 收集标准输出时的管道（不收集 = nil）
    private let outputPipe: Pipe?
    /// 收集标准输出时的字节上限（nil = 不限制；超限时只保留到上限并终止子进程）
    private let maxOutputBytes: Int?
    private let outputLock = NSLock()
    private var outputData = Data()
    private var outputTruncated = false
    /// 收输出的后台读线程已经起来了（`run()` 失败时不会起，也就不用等它的信号量）
    private var drainingOutput = false
    /// 输出读到 EOF 的信号（子进程退出后管道才 EOF）
    private let outputDrained = DispatchSemaphore(value: 0)

    init(executableURL: URL, arguments: [String], capturesStandardOutput: Bool = false,
         maxOutputBytes: Int? = nil) {
        process.executableURL = executableURL
        process.arguments = arguments
        if capturesStandardOutput {
            let pipe = Pipe()
            process.standardOutput = pipe
            outputPipe = pipe
            self.maxOutputBytes = maxOutputBytes
        } else {
            outputPipe = nil
            self.maxOutputBytes = nil
        }
    }

    /// 子进程的标准输出（只有 `capturesStandardOutput: true` 时才有内容；`run()` 返回后调用保证是完整的）
    var standardOutputData: Data {
        outputLock.lock()
        defer { outputLock.unlock() }
        return outputData
    }

    /// 标准输出是否因超过 `maxOutputBytes` 被截断（调用方应把这次执行当作失败 / 拒绝）
    var standardOutputTruncated: Bool {
        outputLock.lock()
        defer { outputLock.unlock() }
        return outputTruncated
    }

    /// 等进程退出；返回退出码。被取消 → 抛 `CancellationError`
    func run() async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()
                process.terminationHandler = { [weak self] proc in
                    self?.resume(status: proc.terminationStatus)
                }
                startDrainingOutput()
                do {
                    try process.run()
                } catch {
                    resume(error: error)
                    return
                }
                // 启动前就被取消（cancel() 那一刻进程还没跑起来）：补一刀
                terminateIfCancelled()
            }
        } onCancel: {
            cancel()
        }
    }

    /// 另起一个后台线程把管道读到 EOF（和 `VisionOCRRecognizer` 收 helper 输出的写法一致）：
    /// 边跑边收，子进程写满管道缓冲也不会卡住；输出在 `resume` 之前收完，调用方拿到的清单是完整的。
    /// 设了 `maxOutputBytes` 时边读边限长：超限立即停止累加并终止子进程（防恶意 zip 清单撑爆内存）。
    private func startDrainingOutput() {
        guard let pipe = outputPipe else { return }
        outputLock.lock()
        if drainingOutput {
            outputLock.unlock()
            return
        }
        drainingOutput = true
        outputLock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let handle = pipe.fileHandleForReading
            while true {
                let chunk: Data
                do {
                    guard let part = try handle.read(upToCount: 64 * 1024), !part.isEmpty else { break }
                    chunk = part
                } catch {
                    break
                }
                guard let self else { break }
                var overflow = false
                self.outputLock.lock()
                if let limit = self.maxOutputBytes, self.outputData.count + chunk.count > limit {
                    let remaining = max(0, limit - self.outputData.count)
                    if remaining > 0 {
                        self.outputData.append(chunk.prefix(remaining))
                    }
                    self.outputTruncated = true
                    overflow = true
                } else {
                    self.outputData.append(chunk)
                }
                self.outputLock.unlock()
                if overflow {
                    self.terminateForOutputOverflow()
                    break
                }
            }
            self?.outputDrained.signal()
        }
    }

    /// 输出超限：terminate 子进程（和取消走同一套安全终止，不碰 continuation）
    private func terminateForOutputOverflow() {
        lock.lock()
        let shouldTerminate = !finished && !terminated && process.isRunning
        if shouldTerminate { terminated = true }
        lock.unlock()
        if shouldTerminate { process.terminate() }
    }

    /// 等标准输出收干净：子进程退出后管道就 EOF 了；万一写端被别处还占着，最多等 1 秒，不无限卡住流程
    private func waitForOutputDrain() {
        outputLock.lock()
        let waiting = drainingOutput
        outputLock.unlock()
        guard waiting else { return }
        _ = outputDrained.wait(timeout: .now() + 1)
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        terminateIfCancelled()
    }

    private func terminateIfCancelled() {
        lock.lock()
        let shouldTerminate = cancelled && !finished && !terminated && process.isRunning
        if shouldTerminate { terminated = true }
        lock.unlock()
        if shouldTerminate { process.terminate() }
    }

    private func resume(status: Int32) {
        lock.lock()
        guard !finished, let continuation = continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        let wasCancelled = cancelled
        lock.unlock()
        // 先等输出收完再回调调用方（否则 `standardOutputData` 可能是半截的）
        waitForOutputDrain()
        if wasCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            continuation.resume(returning: status)
        }
    }

    private func resume(error: Error) {
        lock.lock()
        guard !finished, let continuation = continuation else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        // 进程没拉起来：把自己这端的写端关掉，让收输出的线程读到 EOF 退出（否则它会一直挂着）
        try? outputPipe?.fileHandleForWriting.close()
        continuation.resume(throwing: error)
    }
}
