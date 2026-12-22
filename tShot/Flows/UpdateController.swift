import Cocoa
import CryptoKit
import os

private let updateLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Update")

/// 轻量自建更新器（GitHub Releases）：
/// - 更新源：`releases/latest/download/appcast.json`（version / zipURL / sha256 / notes / minOS）
/// - 启动后延迟自动检查（24h 一次，失败静默、不阻塞启动）+ 状态栏菜单「检查更新…」强制检查
/// - 发现新版：弹窗显示更新说明 → 下载 zip → SHA-256 校验 → ditto 解压 → bundle id 校验 →
///   在 Finder 中显示新 App，用户拖到「应用程序」覆盖（App Sandbox 下不做自替换）
/// - 任何失败 / 无新版 / 手动检查 → 都能降级到「打开发布页」
final class UpdateController {
    static let shared = UpdateController()

    /// 更新源 appcast.json（默认 GitHub Releases 最新版本的资产；调试时可改为本地 file:// 或本地 http）
    var appcastURL = URL(string: "https://github.com/gabinlin1990/tShot/releases/latest/download/appcast.json")!
    /// 发布页（检查失败 / 用户想看全部版本时打开）
    var releasesPageURL = URL(string: "https://github.com/gabinlin1990/tShot/releases/latest")!
    /// 24 小时内自动检查过就不再查（手动「检查更新…」不受限）
    let lastCheckedKey = "tShot.update.lastCheckedAt"
    let autoCheckInterval: TimeInterval = 24 * 3600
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

    private init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.appcastOverrideKey), let url = URL(string: raw) {
            appcastURL = url
        }
        if let raw = defaults.string(forKey: Self.releasesPageOverrideKey), let url = URL(string: raw) {
            releasesPageURL = url
        }
    }

    // MARK: - 入口

    /// 启动后延迟调用：距上次检查超过 24h 才自动查（没新版 / 失败都静默）
    @MainActor
    func autoCheckIfDue() {
        if let last = UserDefaults.standard.object(forKey: lastCheckedKey) as? Date,
           Date().timeIntervalSince(last) < autoCheckInterval {
            return
        }
        check(force: false)
    }

    /// 检查更新；`force = true`（菜单「检查更新…」）时：已是最新 / 失败都会弹提示
    @MainActor
    func check(force: Bool) {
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
                            title: L10n.t("发现新版本 \(feed.version)", "Update Available: \(feed.version)"),
                            message: L10n.t("这个版本需要 macOS \(feed.minOS ?? "?")，当前系统是 \(systemVersionProvider())。",
                                            "This version requires macOS \(feed.minOS ?? "?"); you are on \(systemVersionProvider())."),
                            buttons: [L10n.t("打开发布页", "Open Releases Page"), L10n.t("取消", "Cancel")],
                            primaryOpensReleases: true
                        )
                    }
                    return
                }
                promptUpdate(feed, current: current)
            } catch {
                updateLogger.info("检查更新失败: \(error.localizedDescription, privacy: .public)")
                if force { showCheckFailed(error) }
            }
        }
    }

    // MARK: - 网络

    private func fetchFeed() async throws -> UpdateFeed {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        var request = URLRequest(url: appcastURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5)
        request.setValue("tShot-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: config).data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard let feed = UpdateFeed.parse(data) else {
            throw URLError(.cannotParseResponse)
        }
        return feed
    }

    /// 下载 zip 并校验 SHA-256；返回临时文件 URL
    func downloadAndVerify(_ feed: UpdateFeed) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        var request = URLRequest(url: feed.zipURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("tShot-Updater", forHTTPHeaderField: "User-Agent")
        let (temporaryURL, response) = try await URLSession(configuration: config).download(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let data = try Data(contentsOf: temporaryURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == feed.sha256 else {
            updateLogger.error("更新包校验失败：期望 \(feed.sha256, privacy: .public)，实际 \(digest, privacy: .public)")
            throw UpdateError.checksumMismatch
        }
        return temporaryURL
    }

    /// ditto 解压到临时目录并校验解出来的 App 的 bundle id；返回新 App 的 URL
    func unzipAndValidate(_ zipURL: URL,
                          expectedBundleID: String? = Bundle.main.bundleIdentifier) async throws -> URL {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory
            .appendingPathComponent("tShot-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, directory.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.unzipFailed }

        let entries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        guard let appURL = entries.first(where: { $0.pathExtension == "app" }),
              let bundle = Bundle(url: appURL),
              bundle.bundleIdentifier == expectedBundleID else {
            throw UpdateError.bundleMismatch
        }
        return appURL
    }

    /// 无 UI 的完整准备流程：下载 → SHA-256 校验 → 解压 → bundle id 校验；返回新 App 的 URL。
    /// 供测试 / 命令行复用（界面流程在 `startDownload` 里调用它）。
    func downloadAndPrepare(feed: UpdateFeed,
                            expectedBundleID: String? = Bundle.main.bundleIdentifier) async throws -> URL {
        let zipURL = try await downloadAndVerify(feed)
        return try await unzipAndValidate(zipURL, expectedBundleID: expectedBundleID)
    }

    // MARK: - UI 弹窗（MainActor）

    @MainActor
    private func promptUpdate(_ feed: UpdateFeed, current: String) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("发现新版本 \(feed.version)", "Update Available: \(feed.version)")
        let currentLine = L10n.t("当前版本 \(current)", "Current version \(current)")
        alert.informativeText = feed.notes.isEmpty ? currentLine : "\(feed.notes)\n\n\(currentLine)"
        alert.addButton(withTitle: L10n.t("下载并安装", "Download & Install"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        alert.addButton(withTitle: L10n.t("打开发布页", "Open Releases Page"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            startDownload(feed)
        case .alertThirdButtonReturn:
            openReleasesPage()
        default:
            break
        }
    }

    @MainActor
    private func showUpToDate(current: String) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = L10n.t("已是最新版本", "You're Up to Date")
        alert.informativeText = L10n.t("当前版本 \(current)", "Current version \(current)")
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

    @MainActor
    private func startDownload(_ feed: UpdateFeed) {
        guard !isDownloading else { return }
        isDownloading = true
        Task { @MainActor in
            defer { self.isDownloading = false }
            do {
                updateLogger.info("开始下载更新 \(feed.version, privacy: .public)")
                let newApp = try await downloadAndPrepare(feed: feed)
                updateLogger.info("更新下载并解压完成: \(newApp.lastPathComponent, privacy: .public)")
                NSWorkspace.shared.activateFileViewerSelecting([newApp])
                showAlert(
                    title: L10n.t("新版本已下载", "New Version Downloaded"),
                    message: L10n.t("请把 Finder 里的 tShot 拖到「应用程序」文件夹覆盖旧版（系统会询问一次是否替换），然后重新打开 tShot。",
                                    "Drag the new tShot from Finder into the Applications folder to replace the old version (macOS will ask once), then reopen tShot."),
                    buttons: [L10n.t("好", "OK")]
                )
            } catch {
                updateLogger.info("下载更新失败: \(error.localizedDescription, privacy: .public)")
                showAlert(
                    title: L10n.t("下载更新失败", "Update Download Failed"),
                    message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                    buttons: [L10n.t("打开发布页", "Open Releases Page"), L10n.t("取消", "Cancel")],
                    primaryOpensReleases: true
                )
            }
        }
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
