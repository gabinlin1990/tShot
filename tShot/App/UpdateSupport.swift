// store 变体（-D TSHOT_STORE）：更新器整块不参与编译——不 import AppUpdater，binary 里没有更新入口。
#if !TSHOT_STORE
import Foundation
import AppUpdaterCore
import AppUpdaterUI

/// AppUpdater 在 tShot 里的唯一接入点：配置、9 语言文案映射、全局控制器、启动后的自动检查。
///
/// 更新逻辑 / 面板 / 弹窗都在独立 SwiftPM 包 AppUpdater 里
/// （https://github.com/gabinlin1990/AppUpdater，Xcode 工程按 GitHub URL 依赖 0.1.0+）；
/// tShot 专属配置在 `UpdateConfig`（纯值），文案模板在 `UpdateTexts`（纯值，9 语言经 L10n 解析）。
enum UpdateSupport {
    /// 更新检查源：GitHub Releases 主源 + Gitee 镜像（与原来 `UpdateSourceCatalog.productionSources` 一致）。
    static var sources: [UpdateCheckSource] {
        [
            UpdateCheckSource(kind: .appcast(UpdateConfig.githubAppcastURL),
                              releasesPageURL: UpdateConfig.githubReleasesPageURL),
            UpdateCheckSource(kind: .giteeLatestRelease(apiURL: UpdateConfig.giteeLatestReleaseAPIURL),
                              releasesPageURL: UpdateConfig.giteeReleasesPageURL),
        ]
    }

    /// 把 `UpdateTexts` 的（中文, English）模板按当前生效语言经 L10n 解析后填入 `UpdaterStrings`。
    /// 繁體 / 日 / 韓 / 法 / 德 / 西 / 葡 / 意 / 俄 命中 `L10nCatalog` 译文，缺译文时 L10n 回退英文；
    /// 包不再只有中 / 英两套文案。
    static func makeStrings() -> UpdaterStrings {
        func t(_ pair: UpdateTexts.Pair) -> String { L10n.t(pair.zh, pair.en) }
        var s = UpdaterStrings()
        s.errorChecksumMismatch = t(UpdateTexts.checksumMismatch)
        s.errorUnzipFailed = t(UpdateTexts.unzipFailed)
        s.errorBundleMismatch = t(UpdateTexts.bundleMismatch)
        s.errorSignatureInvalid = t(UpdateTexts.signatureInvalid)
        s.errorSourceConflict = t(UpdateTexts.sourceConflict)
        s.errorInsecureURL = t(UpdateTexts.insecureURL)
        s.errorDownloadTooLarge = t(UpdateTexts.downloadTooLarge)
        s.errorResponseTooLarge = t(UpdateTexts.responseTooLarge)
        s.installErrorBundleIDMismatch = t(UpdateTexts.installBundleIDMismatch)
        s.installErrorStagingFailed = t(UpdateTexts.installStagingFailed)
        s.installErrorCannotReplace = t(UpdateTexts.installCannotReplace)
        s.installErrorRollbackFailed = t(UpdateTexts.installRollbackFailed)
        s.progressDownloadingWithTotal = t(UpdateTexts.downloadingWithTotal)
        s.progressDownloadingReceived = t(UpdateTexts.downloadingReceived)
        s.progressVerifying = t(UpdateTexts.verifying)
        s.progressUnzipping = t(UpdateTexts.unzipping)
        s.progressInstalling = t(UpdateTexts.installing)
        s.checkingUpdates = t(UpdateTexts.checkingUpdates)
        s.notesWindowTitle = t(UpdateTexts.notesWindowTitle)
        s.notesTitle = t(UpdateTexts.notesTitle)
        s.notesSubtitle = t(UpdateTexts.notesSubtitle)
        s.notesSubtitleMulti = t(UpdateTexts.notesSubtitleMulti)
        s.notesEmpty = t(UpdateTexts.notesEmpty)
        s.buttonLater = t(UpdateTexts.buttonLater)
        s.buttonInstall = t(UpdateTexts.buttonInstall)
        s.buttonOpenReleases = t(UpdateTexts.buttonOpenReleases)
        s.buttonSkipVersion = t(UpdateTexts.buttonSkipVersion)
        s.buttonDontRemind = t(UpdateTexts.buttonDontRemind)
        s.skipVersionTooltip = t(UpdateTexts.skipVersionTooltip)
        s.dontRemindTooltip = t(UpdateTexts.dontRemindTooltip)
        s.progressWindowTitle = t(UpdateTexts.progressWindowTitle)
        s.progressTitle = t(UpdateTexts.progressTitle)
        s.progressBarLabel = t(UpdateTexts.progressBarLabel)
        s.downloadSourceLabel = t(UpdateTexts.downloadSourceLabel)
        s.buttonCancel = t(UpdateTexts.buttonCancel)
        s.upToDateTitle = t(UpdateTexts.upToDateTitle)
        s.upToDateMessage = t(UpdateTexts.upToDateMessage)
        s.buttonOK = t(UpdateTexts.buttonOK)
        s.checkFailedTitle = t(UpdateTexts.checkFailedTitle)
        s.checkFailedMessage = t(UpdateTexts.checkFailedMessage)
        s.needsSystemTitle = t(UpdateTexts.needsSystemTitle)
        s.needsSystemMessage = t(UpdateTexts.needsSystemMessage)
        s.downloadFailedTitle = t(UpdateTexts.downloadFailedTitle)
        s.triedDownloadSources = t(UpdateTexts.triedDownloadSources)
        s.authPanelPrompt = t(UpdateTexts.authPanelPrompt)
        s.authPanelMessage = t(UpdateTexts.authPanelMessage)
        s.manualInstallTitle = t(UpdateTexts.manualInstallTitle)
        s.reasonTranslocated = t(UpdateTexts.reasonTranslocated)
        s.reasonFolderAccess = t(UpdateTexts.reasonFolderAccess)
        s.manualInstallInstructions = t(UpdateTexts.manualInstallInstructions)
        s.relaunchRolledBackTitle = t(UpdateTexts.relaunchRolledBackTitle)
        s.relaunchRolledBackMessage = t(UpdateTexts.relaunchRolledBackMessage)
        s.relaunchFailedTitle = t(UpdateTexts.relaunchFailedTitle)
        s.relaunchFailedMessage = t(UpdateTexts.relaunchFailedMessage)
        s.menuCheckForUpdates = t(UpdateTexts.menuCheckForUpdates)
        s.settingsAutoCheckLabel = t(UpdateTexts.settingsAutoCheckLabel)
        s.settingsCheckNowButton = t(UpdateTexts.settingsCheckNowButton)
        s.settingsVersionFormat = t(UpdateTexts.settingsVersionFormat)
        s.settingsAutoCheckHint = t(UpdateTexts.settingsAutoCheckHint)
        s.settingsStatusChecking = t(UpdateTexts.settingsStatusChecking)
        s.settingsStatusUpToDate = t(UpdateTexts.settingsStatusUpToDate)
        s.settingsStatusFailed = t(UpdateTexts.settingsStatusFailed)
        return s
    }

    /// 纯配置（单测可直接调；不创建控制器、不联网、不弹窗）。
    static func makeConfiguration(defaults: UserDefaults = .standard) -> AppUpdaterConfiguration {
        var configuration = AppUpdaterConfiguration(
            appName: UpdateConfig.appName,
            bundleIdentifier: UpdateConfig.bundleIdentifier,
            sources: sources,
            publicKeyBase64: UpdateConfig.publicKeyBase64,
            signingTag: UpdateConfig.signingTag,
            defaultsKeyPrefix: UpdateConfig.defaultsKeyPrefix,
            defaults: defaults,
            expectedTeamIdentifier: UpdateConfig.expectedTeamIdentifier,
            strings: makeStrings()
        )
        #if DEBUG
        // 仅本地调试构建（build-app.sh 出来的 ad-hoc 包没有 Team ID）：允许安装同样 ad-hoc 的新包
        // （仍要求签名有效 + bundle id 一致）。Release 保持默认 false（fail-closed）。
        configuration.allowAdHocInstall = true
        // 仅 DEBUG：可用 `-TSHOTAppcastURL http://127.0.0.1:.../appcast.json` 指到本机假更新源
        //（只认回环地址；Release 里这两个键连读都不读）。
        configuration.debugAppcastOverrideURL = loopbackOverrideURL(defaults: defaults, key: UpdateConfig.debugAppcastOverrideKey)
        configuration.debugReleasesPageOverrideURL = loopbackOverrideURL(defaults: defaults, key: UpdateConfig.debugReleasesPageOverrideKey)
        #endif
        return configuration
    }

    // MARK: - 设置页开关（读写包里的偏好存储）

    /// 「自动检查并提醒更新」开关：读写的键沿用 `tShot.update.preferences.v1`（老用户设置不丢）。
    /// 开 = 包里 `autoRemindersDisabled == false`。
    static var autoRemindersEnabled: Bool {
        get { !UpdatePreferencesStore.load(key: UpdateConfig.preferencesKey).autoRemindersDisabled }
        set {
            var preferences = UpdatePreferencesStore.load(key: UpdateConfig.preferencesKey)
            preferences.autoRemindersDisabled = !newValue
            UpdatePreferencesStore.save(preferences, key: UpdateConfig.preferencesKey)
        }
    }

    // MARK: - 全局控制器（语言切换后按新语言重建）

    @MainActor private static var controller: UpdaterController?
    @MainActor private static var controllerLanguage: String?

    /// 全局唯一更新器（菜单「检查更新…」、设置页、启动自动检查共用同一个实例）。
    /// 文案在构造配置时按当前语言固化；用户切换界面语言后，下次取用（且当前没有在检查 / 下载 / 安装）时
    /// 用新语言重建控制器 —— 否则更新弹窗会停在旧语言（原实现是每句现查 L10n）。
    @MainActor
    static var shared: UpdaterController {
        let language = L10n.effectiveLanguage
        if let controller, controllerLanguage == language { return controller }
        if let controller, controller.isChecking || controller.isDownloading || controller.isInstalling {
            return controller
        }
        let fresh = UpdaterController(configuration: makeConfiguration())
        controller = fresh
        controllerLanguage = language
        return fresh
    }

    /// 手动「检查更新…」（状态栏菜单 / 设置页按钮）：强制检查，已是最新 / 失败都会弹提示。
    @MainActor
    static func checkForUpdates() {
        shared.check(force: true)
    }

    /// 启动后延迟 1.5 秒自动检查（照原时序：主线程延迟、失败静默）。
    /// 「24 小时内最多查一次」「已关闭自动提醒 / 跳过此版本」的判定都在包里（读 `UpdateConfig` 的 UserDefaults 键）。
    static func scheduleAutoCheckAfterLaunch() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(UpdateConfig.autoCheckDelay * 1_000_000_000))
            shared.autoCheckIfDue()
        }
    }

    #if DEBUG
    /// 只认回环地址 + http(s)（与原来的调试覆盖同一限制）。
    private static func loopbackOverrideURL(defaults: UserDefaults, key: String) -> URL? {
        guard let raw = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1" else { return nil }
        return url
    }
    #endif
}
#endif
