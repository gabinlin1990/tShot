import Cocoa
import CryptoKit
import os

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
    /// 调试覆盖的单个 appcast 地址（`-TSHOTAppcastURL ...`；设置后只用它，不查 Gitee，且不要求签名）
    private var overrideAppcastURL: URL?
    /// 是否用 `-TSHOTReleasesPageURL` 固定了发布页（固定后不再随可用源切换）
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
    static let appcastOverrideKey = "TSHOTAppcastURL"
    static let releasesPageOverrideKey = "TSHOTReleasesPageURL"

    private var isChecking = false
    private var isDownloading = false
    /// 下载 / 校验 / 解压期间显示的进度面板（可取消）
    private var progressPanel: UpdateProgressPanelController?
    /// 下载任务（取消 = 取消整个下载 / 校验 / 解压）
    private var downloadTask: Task<Void, Never>?
    /// 本次下载尝试过的下载源显示名（失败提示里告诉用户查过哪些源）
    private var attemptedDownloadSources: [String] = []

    private init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.appcastOverrideKey), let url = URL(string: raw) {
            overrideAppcastURL = url
        }
        if let raw = defaults.string(forKey: Self.releasesPageOverrideKey), let url = URL(string: raw) {
            releasesPageURL = url
            releasesPageOverridden = true
        }
    }

    // MARK: - 入口

    /// 启动后延迟调用：距上次检查超过 24h 才自动查（没新版 / 失败都静默）
    @MainActor
    func autoCheckIfDue() {
        // 顺手清掉上次更新留下的旧 App 备份（沙盒容器临时目录里）
        UpdateInstall.cleanupStaleBackups(in: FileManager.default.temporaryDirectory)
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
        guard !isChecking else { return }
        isChecking = true
        Task { @MainActor in
            defer { self.isChecking = false }
            do {
                let feed = try await fetchFeed()
                UserDefaults.standard.set(Date(), forKey: lastCheckedKey)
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
            } catch {
                updateLogger.info("检查更新失败: \(error.localizedDescription, privacy: .public)")
                if force { showCheckFailed(error) }
            }
        }
    }

    // MARK: - 网络

    private struct SourceLoadOutcome: Sendable {
        let releasesPageURL: URL
        let feed: UpdateFeed?
        let failureError: UpdateError?
    }

    /// 拉取 appcast：调试覆盖走单源不验签；生产并发查 GitHub + Gitee 两源，选验签通过且版本最高的一份
    @MainActor
    private func fetchFeed() async throws -> UpdateFeed {
        if let overrideAppcastURL {
            return try await Self.fetchFeed(kind: .appcast(overrideAppcastURL), requireSignature: false)
        }
        let outcomes = await withTaskGroup(of: SourceLoadOutcome.self) { group -> [SourceLoadOutcome] in
            for source in UpdateSourceCatalog.productionSources {
                group.addTask { await Self.loadSource(source) }
            }
            var collected: [SourceLoadOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }
        let feeds = outcomes.compactMap(\.feed)
        if !releasesPageOverridden, feeds.count == 1,
           let only = outcomes.first(where: { $0.feed != nil }) {
            releasesPageURL = only.releasesPageURL
        }
        if let best = UpdateFeedSelection.select(from: feeds) {
            return best
        }
        if feeds.count > 1 {
            throw UpdateError.sourceConflict
        }
        let errors = outcomes.compactMap(\.failureError)
        if errors.contains(.signatureInvalid) {
            throw UpdateError.signatureInvalid
        }
        throw errors.first ?? URLError(.badServerResponse)
    }

    private static func loadSource(_ source: UpdateCheckSource) async -> SourceLoadOutcome {
        do {
            let feed = try await fetchFeed(kind: source.kind, requireSignature: true)
            updateLogger.info("更新源成功：\(source.releasesPageURL.absoluteString, privacy: .public) → v\(feed.version, privacy: .public)")
            return SourceLoadOutcome(releasesPageURL: source.releasesPageURL, feed: feed, failureError: nil)
        } catch let error as UpdateError {
            updateLogger.info("更新源失败：\(source.releasesPageURL.absoluteString, privacy: .public)（\(String(describing: error), privacy: .public)）")
            return SourceLoadOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: error)
        } catch {
            updateLogger.info("更新源失败：\(source.releasesPageURL.absoluteString, privacy: .public)（\(error.localizedDescription, privacy: .public)）")
            return SourceLoadOutcome(releasesPageURL: source.releasesPageURL, feed: nil, failureError: nil)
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
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5)
        request.setValue("tShot-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: config).data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private enum CandidateOutcome: Sendable {
        /// 下好了：候选地址 + 临时 zip 文件（还没校验）
        case downloaded(url: URL, file: URL)
        case failed
        case cancelled
    }

    /// 并发尝试所有下载地址（GitHub 主地址 + Gitee 镜像）：下完一个校验一个，第一个 SHA-256 校验通过的胜出并取消其余；
    /// 返回校验通过的临时 zip 文件 URL。
    /// - `reporter`：聚合各候选的下载进度并推进阶段（校验 / 校验失败退回下载中）
    /// - 被取消（`Task.cancel`）→ 抛 `CancellationError`，已下好的临时文件一并删掉
    func downloadAndVerify(_ feed: UpdateFeed,
                           reporter: UpdateProgressReporter? = nil) async throws -> URL {
        let fm = FileManager.default
        let candidates = feed.downloadURLs
        let outcome = await withTaskGroup(of: CandidateOutcome.self) { group -> (winnerFile: URL?, winnerSource: URL?, checksumMismatch: Bool) in
            for url in candidates {
                group.addTask { await Self.downloadCandidate(from: url, reporter: reporter) }
            }
            var winnerFile: URL?
            var winnerSource: URL?
            var sawChecksumMismatch = false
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
                case .failed, .cancelled:
                    break
                }
            }
            return (winnerFile, winnerSource, sawChecksumMismatch)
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
        } catch {
            updateLogger.info("候选下载失败：\(UpdateProgressText.sourceName(for: url), privacy: .public)（\(url.absoluteString, privacy: .public)）（\(error.localizedDescription, privacy: .public)）")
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

    /// ditto 解压到临时目录并校验解出来的 App 的 bundle id；返回新 App 的 URL。
    /// 取消（`Task.cancel`）时 terminate ditto、删掉解压目录并抛 `CancellationError`。
    func unzipAndValidate(_ zipURL: URL,
                          expectedBundleID: String? = Bundle.main.bundleIdentifier) async throws -> URL {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory
            .appendingPathComponent("tShot-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            let process = CancelableProcess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
                                            arguments: ["-x", "-k", zipURL.path, directory.path])
            let status = try await process.run()
            guard status == 0 else { throw UpdateError.unzipFailed }
            try Task.checkCancellation()

            let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            guard let appURL = entries.first(where: { $0.pathExtension == "app" }),
                  let bundle = Bundle(url: appURL),
                  bundle.bundleIdentifier == expectedBundleID else {
                throw UpdateError.bundleMismatch
            }
            // 沙盒里 URLSession 下的 zip 带 com.apple.quarantine，解压后 .app 也带着 —— 不清掉的话
            // 替换安装（或拖进「应用程序」）后一启动就被 Gatekeeper 拦成「打不开」
            UpdateInstall.stripQuarantine(from: appURL)
            return appURL
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// 无 UI 的完整准备流程：下载 → SHA-256 校验 → 解压 → bundle id 校验；返回新 App 的 URL。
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
            startDownload(feed)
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
            }
            do {
                updateLogger.info("开始下载更新 \(feed.version, privacy: .public)")
                let newApp = try await self.downloadAndPrepare(feed: feed, reporter: reporter)
                try Task.checkCancellation()
                updateLogger.info("更新下载并解压完成: \(newApp.lastPathComponent, privacy: .public)")
                reporter.enterInstalling()
                // 让「正在安装」先画出来；安装开始后不再允许取消
                try? await Task.sleep(nanoseconds: 250_000_000)
                self.closeProgressPanel()
                self.installAndRelaunch(newApp: newApp)
            } catch is CancellationError {
                updateLogger.info("已取消更新")
                self.finishDownload(cancelled: true)
            } catch let error as URLError where error.code == .cancelled {
                updateLogger.info("已取消更新")
                self.finishDownload(cancelled: true)
            } catch {
                updateLogger.info("下载更新失败: \(error.localizedDescription, privacy: .public)")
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

    /// 点「取消」/ Esc：取消整个下载 / 校验 / 解压任务
    @MainActor
    private func cancelDownload() {
        guard isDownloading, let task = downloadTask, !task.isCancelled else { return }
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

        guard hasInstallFolderAccess(to: parent) else {
            // 用户没授权（取消）或选的不是当前目录 → 退回手动安装
            fallbackToManualInstall(newApp: newApp,
                                    reason: L10n.t("需要授权访问 tShot 所在文件夹才能自动安装（选「应用程序」文件夹即可，之后更新就不用再授权了）。",
                                                   "Access to the folder containing tShot is needed to install automatically (choose the Applications folder; you'll only be asked once)."))
            return
        }

        do {
            let result = try UpdateInstall.install(newApp: newApp, replacing: target,
                                                   backupDirectory: FileManager.default.temporaryDirectory)
            updateLogger.info("更新已安装: \(result.appURL.path, privacy: .public)（旧版备份 \(result.backupURL.lastPathComponent, privacy: .public)）")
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
            relaunch(at: result.appURL, quarantineRemaining: quarantineLeft)
        } catch {
            updateLogger.error("自动安装更新失败: \(error.localizedDescription, privacy: .public)")
            fallbackToManualInstall(newApp: newApp,
                                    reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// 拿到「App 所在目录」的写权限：存过的 bookmark 还能用就直接用；没有就弹一次 NSOpenPanel（沙盒要求用户选目录）。
    @MainActor
    private func hasInstallFolderAccess(to parent: URL) -> Bool {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: installFolderBookmarkKey),
           let resolved = OutputPreferencesStore.resolveBookmark(data),
           resolved.url.startAccessingSecurityScopedResource() {
            return true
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
        guard panel.runModal() == .OK, let url = panel.url else { return false }

        // 必须就是当前 App 所在目录（选别处换不到原位）
        let chosen = url.standardizedFileURL.resolvingSymlinksInPath().path
        let expected = parent.standardizedFileURL.resolvingSymlinksInPath().path
        guard chosen == expected else {
            updateLogger.error("授权目录不对：选的是 \(chosen, privacy: .public)，应为 \(expected, privacy: .public)")
            return false
        }
        if let data = try? url.bookmarkData(options: [.withSecurityScope],
                                            includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: installFolderBookmarkKey)
        }
        return url.startAccessingSecurityScopedResource()
    }

    /// 启动新版本，**确认新进程真的起来了**再退出当前进程。
    /// `openApplication` 报错为 nil 不算数：未公证 App 首次启动会被 Gatekeeper 评估 / 拦下
    /// （实测新版本被拦后直接退出），所以隔一会儿查一下进程列表，没起来就留在当前版本并提示手动打开。
    ///
    /// - Parameter quarantineRemaining: 安装后仍带 quarantine 的文件数（>0 = 沙盒里清不掉，首次启动会弹系统确认框 /
    ///   需要用户去「系统设置 → 隐私与安全性」点一下「仍要打开」）。这种情况要等用户去点，不能 1.5s 就判失败。
    @MainActor
    private func relaunch(at appURL: URL, quarantineRemaining: Int = 0) {
        // 当前实例若是 AppTranslocation 只读副本：挂载点还被自己占着，
        // 直接 open 带 quarantine 的新版本 → LaunchServices 想卸载旧挂载点 → EBUSY(16) →「无法打开 (-47)」
        if UpdateInstall.relaunchPlan(runningApp: Bundle.main.bundleURL) == .delayedOpen {
            scheduleDetachedOpen(at: appURL)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let ourPID = ProcessInfo.processInfo.processIdentifier
        let ourBundleID = Bundle.main.bundleIdentifier
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error {
                    updateLogger.error("重启新版本失败: \(error.localizedDescription, privacy: .public)")
                    Self.showOpenManuallyAlert()
                    return
                }
                // 带 quarantine 时需要等用户过 Gatekeeper（可能去系统设置点「仍要打开」），多给点时间
                let timeout: TimeInterval = quarantineRemaining > 0 ? 120 : 5
                let deadline = Date().addingTimeInterval(timeout)
                Self.waitForNewInstance(ourPID: ourPID, ourBundleID: ourBundleID, deadline: deadline)
            }
        }
    }

    /// 当前实例在 AppTranslocation 里时：用 /bin/sh 起一个「等 2 秒再 open」的子进程，自己先退出。
    /// 沙盒里实测可以起 /bin/sh、子进程能活到父进程退出之后；挂载点随自己退出释放，新版本才打得开。
    @MainActor
    private func scheduleDetachedOpen(at appURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 2; /usr/bin/open \"\(appURL.path)\""]
        do {
            try process.run()
            updateLogger.info("当前实例在 AppTranslocation：延迟打开新版本，旧实例先退出腾挂载点")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
        } catch {
            updateLogger.error("延迟打开新版本失败: \(error.localizedDescription, privacy: .public)")
            Self.showOpenManuallyAlert()
        }
    }

    /// 轮询等新实例起来；起来了就退出自己（单实例保护兜底），超时再提示手动打开。
    @MainActor
    private static func waitForNewInstance(ourPID: pid_t, ourBundleID: String?, deadline: Date) {
        let running = NSWorkspace.shared.runningApplications.map {
            (pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
        }
        if UpdateInstall.isRelaunched(ourPID: ourPID, bundleIdentifier: ourBundleID, running: running) {
            updateLogger.info("新版本已启动，旧进程退出")
            NSApp.terminate(nil)
            return
        }
        if Date() >= deadline {
            updateLogger.error("重启新版本失败：新进程没有起来（可能被 Gatekeeper 拦下）")
            Self.showOpenManuallyAlert()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            Self.waitForNewInstance(ourPID: ourPID, ourBundleID: ourBundleID, deadline: deadline)
        }
    }

    /// 新版本已装好但没能自动拉起来：留在旧进程里提示用户手动打开（不静默消失）
    @MainActor
    private static func showOpenManuallyAlert() {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("新版本已安装", "Update Installed")
        alert.informativeText = L10n.t("""
            macOS 拦下了新版本的第一次启动（首次打开需要确认一次）。

            请到「应用程序」里打开 tShot 完成更新；如果弹「仍要打开」，点它确认一次即可。
            """, """
            macOS blocked the first launch of the new version (it needs a one-time confirmation).

            Please open tShot from the Applications folder to finish updating; if macOS offers "Open Anyway", confirm it once.
            """)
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

/// 跑一个子进程并等它退出（不阻塞调用线程）；支持协作取消：取消时 terminate 子进程，`run()` 抛 `CancellationError`。
final class CancelableProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var cancelled = false
    private var finished = false
    private var terminated = false

    init(executableURL: URL, arguments: [String]) {
        process.executableURL = executableURL
        process.arguments = arguments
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
        continuation.resume(throwing: error)
    }
}
