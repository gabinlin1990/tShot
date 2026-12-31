// store 变体（-D TSHOT_STORE）：更新器文案模板不参与编译（store 版无更新 UI）。
#if !TSHOT_STORE
import Foundation

/// tShot 更新器全部用户可见文案的（简体中文, English）模板。
///
/// 更新 UI 搬进 AppUpdater 包后，文案由 `UpdaterStrings`（62 个字段）提供；为了不丢 tShot 的 9 语言，
/// `UpdateSupport` 用 `L10n.t(zh, en)` 把这里每条模板解析成当前生效语言（繁體 / 日 / 韓 / 法 / 德 / 西 / 葡 / 意 / 俄
/// 走 `L10nCatalog` 以 `中文\u{1F}English` 为键的译文表），再填进 `UpdaterStrings`。
/// 模板里的 `%@` 与包里的占位符顺序一致；含 tShot 名字的整句保留原文（不改成占位符）——
/// 包里对没有 `%@` 的模板调用 `format` 会原样返回，结果和原来的 L10n.t 文案逐字一致。
enum UpdateTexts {
    typealias Pair = (zh: String, en: String)

    // MARK: - Core 错误描述

    static let checksumMismatch: Pair = ("更新包校验失败（SHA-256 不匹配），已取消。", "The update package failed verification (SHA-256 mismatch).")
    static let unzipFailed: Pair = ("无法解压更新包。", "Could not unzip the update package.")
    static let bundleMismatch: Pair = ("更新包里的 App 与当前应用不匹配。", "The app inside the update does not match this application.")
    static let signatureInvalid: Pair = ("更新信息签名校验失败，已取消。", "The update feed failed signature verification.")
    static let sourceConflict: Pair = ("多个更新源对同一版本给出的信息不一致，已取消。", "The update sources disagree about the same version.")
    static let insecureURL: Pair = ("更新包下载地址不是 HTTPS，已拒绝。", "The update download URL is not HTTPS; the update was rejected.")
    static let downloadTooLarge: Pair = ("更新包超过允许的最大体积，已取消下载。", "The update package exceeds the maximum allowed size; the download was cancelled.")
    static let responseTooLarge: Pair = ("更新信息超过允许的最大体积，已取消。", "The update metadata exceeds the maximum allowed size; the update was cancelled.")
    static let installBundleIDMismatch: Pair = ("更新包和当前版本不是同一个 App，已取消安装。", "The update package is a different app; installation was cancelled.")
    static let installStagingFailed: Pair = ("准备更新文件失败（磁盘空间不足？）。", "Couldn't stage the update files (out of disk space?).")
    static let installCannotReplace: Pair = ("无法替换当前 App（可能没有该目录的写入权限）。", "Couldn't replace the current app (no write permission for its folder?).")
    static let installRollbackFailed: Pair = ("无法替换当前 App，且自动恢复旧版本失败。旧版本备份保留在：%@", "Couldn't replace the current app, and restoring the previous version failed. Your previous version is backed up at: %@")

    // MARK: - 进度阶段

    static let downloadingWithTotal: Pair = ("已下载 %@ / %@（%@）", "Downloaded %@ of %@ (%@)")
    static let downloadingReceived: Pair = ("已下载 %@", "Downloaded %@")
    static let verifying: Pair = ("正在校验更新包…", "Verifying the update package…")
    static let unzipping: Pair = ("正在解压更新包…", "Unzipping the update package…")
    static let installing: Pair = ("正在安装，完成后会自动重启…", "Installing — tShot will relaunch when it's done…")

    // MARK: - 检查中 HUD

    static let checkingUpdates: Pair = ("正在检查更新…", "Checking for Updates…")

    // MARK: - 「发现新版本」面板

    static let notesWindowTitle: Pair = ("发现新版本", "Update Available")
    static let notesTitle: Pair = ("发现新版本 %@", "Update Available: %@")
    static let notesSubtitle: Pair = ("当前版本 %@ → %@", "Current version %@ → %@")
    static let notesSubtitleMulti: Pair = ("当前版本 %@ → %@（含 %@ 个版本的更新说明）", "Current version %@ → %@ (notes for %@ versions)")
    static let notesEmpty: Pair = ("本次更新没有附带说明。", "No update notes were provided.")
    static let buttonLater: Pair = ("稍后", "Later")
    static let buttonInstall: Pair = ("下载并安装", "Download & Install")
    static let buttonOpenReleases: Pair = ("打开发布页", "Open Releases Page")
    static let buttonSkipVersion: Pair = ("跳过此版本", "Skip This Version")
    static let buttonDontRemind: Pair = ("不再提醒", "Don't Remind Again")
    static let skipVersionTooltip: Pair = ("不再自动提示 %@ 这个版本；出了更新的版本仍会提醒", "Stop prompting for %@ automatically; newer versions will still be announced")
    static let dontRemindTooltip: Pair = ("关闭自动更新提醒；手动「检查更新…」仍可用，可在 设置 → 更新 重新开启", "Turn off automatic update reminders; manual Check for Updates still works and can be re-enabled in Settings → Updates")

    // MARK: - 下载进度面板

    static let progressWindowTitle: Pair = ("下载更新", "Download Update")
    static let progressTitle: Pair = ("正在下载更新 %@", "Downloading Update %@")
    static let progressBarLabel: Pair = ("下载进度", "Download progress")
    static let downloadSourceLabel: Pair = ("下载源：%@", "Download source: %@")
    static let buttonCancel: Pair = ("取消", "Cancel")

    // MARK: - 提示框

    static let upToDateTitle: Pair = ("已是最新版本", "You're Up to Date")
    static let upToDateMessage: Pair = ("当前版本 %@", "Current version %@")
    static let buttonOK: Pair = ("好", "OK")
    static let checkFailedTitle: Pair = ("检查更新失败", "Update Check Failed")
    static let checkFailedMessage: Pair = ("可能是网络问题，可以打开发布页手动查看最新版本。", "This may be a network issue. You can open the releases page to check manually.")
    static let needsSystemTitle: Pair = ("发现新版本 %@", "Update Available: %@")
    static let needsSystemMessage: Pair = ("这个版本需要 macOS %@，当前系统是 %@。", "This version requires macOS %@; you are on %@.")
    static let downloadFailedTitle: Pair = ("下载更新失败", "Update Download Failed")
    static let triedDownloadSources: Pair = ("已尝试下载源：%@", "Tried download sources: %@")

    // MARK: - 自动安装 / 目录授权 / 手动安装退路

    static let authPanelPrompt: Pair = ("授权更新", "Allow Update")
    static let authPanelMessage: Pair = ("选择 tShot 所在的文件夹，授权它自动安装新版本（只需授权一次）", "Choose the folder that contains tShot to let it install updates automatically (only asked once).")
    static let manualInstallTitle: Pair = ("新版本已下载", "New Version Downloaded")
    static let reasonTranslocated: Pair = (
        "当前运行的 tShot 在系统的只读临时位置（App Translocation，常见于从下载目录直接双击打开）。请把 Finder 里的 tShot 拖到「应用程序」文件夹，然后从「应用程序」里打开，之后就能一键更新了。",
        "The running tShot is at a read-only App Translocation location (usually because it was opened straight from Downloads). Drag tShot from Finder into the Applications folder and open it from there — updates will install in one click afterwards."
    )
    static let reasonFolderAccess: Pair = (
        "需要授权访问 tShot 所在文件夹才能自动安装（选「应用程序」文件夹即可，之后更新就不用再授权了）。",
        "Access to the folder containing tShot is needed to install automatically (choose the Applications folder; you'll only be asked once)."
    )
    static let manualInstallInstructions: Pair = (
        "请把 Finder 里的 tShot 拖到「应用程序」文件夹覆盖旧版（系统会询问一次是否替换），然后重新打开 tShot。",
        "Drag the new tShot from Finder into the Applications folder to replace the old version (macOS will ask once), then reopen tShot."
    )
    static let relaunchRolledBackTitle: Pair = ("新版本未能启动，已恢复旧版本", "Update Couldn't Launch — Previous Version Restored")
    static let relaunchRolledBackMessage: Pair = (
        "macOS 可能拦下了新版本的第一次启动。\n\n已自动恢复到当前版本，你可以稍后再次检查更新。",
        "macOS may have blocked the first launch of the new version.\n\nThe previous version has been restored automatically. You can check for updates again later."
    )
    static let relaunchFailedTitle: Pair = ("新版本未能启动", "Update Couldn't Launch")
    static let relaunchFailedMessage: Pair = (
        "新版本没有启动起来，自动恢复旧版本也失败了。\n\n旧版本备份保留在：\n%@\n\n请把备份里的 tShot.app 拖回「应用程序」文件夹，或重新下载安装。",
        "The new version failed to start, and automatic rollback also failed.\n\nYour previous version is backed up at:\n%@\n\nMove tShot.app from that backup back into Applications, or download the update again."
    )

    // MARK: - 菜单 / 设置

    static let menuCheckForUpdates: Pair = ("检查更新…", "Check for Updates…")
    static let settingsAutoCheckLabel: Pair = ("自动检查并提醒更新", "Check for Updates Automatically")
    static let settingsCheckNowButton: Pair = ("检查更新…", "Check for Updates…")
    static let settingsVersionFormat: Pair = ("当前版本 %@", "Current version %@")
    static let settingsAutoCheckHint: Pair = (
        "启动后 24 小时内最多自动检查一次；发现新版本时可选择跳过该版本或不再提醒（关掉上面的开关）。手动检查始终可用。",
        "Checks automatically at most once every 24 hours after launch. When an update is found you can skip that version or turn reminders off (the switch above). Manual checks always work."
    )
    static let settingsStatusChecking: Pair = ("正在检查更新…", "Checking for Updates…")
    static let settingsStatusUpToDate: Pair = ("已是最新版本", "You're Up to Date")
    static let settingsStatusFailed: Pair = ("检查更新失败", "Update Check Failed")

    /// 去重后的全部模板（单测用：逐条确认 9 种语言都有译文，不会回退英文）。
    static let all: [Pair] = [
        checksumMismatch, unzipFailed, bundleMismatch, signatureInvalid, sourceConflict, insecureURL,
        downloadTooLarge, responseTooLarge, installBundleIDMismatch, installStagingFailed, installCannotReplace,
        installRollbackFailed, downloadingWithTotal, downloadingReceived, verifying, unzipping, installing,
        checkingUpdates, notesWindowTitle, notesTitle, notesSubtitle, notesSubtitleMulti, notesEmpty,
        buttonLater, buttonInstall, buttonOpenReleases, buttonSkipVersion, buttonDontRemind,
        skipVersionTooltip, dontRemindTooltip, progressWindowTitle, progressTitle, progressBarLabel,
        downloadSourceLabel, buttonCancel, upToDateTitle, upToDateMessage, buttonOK, checkFailedTitle,
        checkFailedMessage, needsSystemTitle, needsSystemMessage, downloadFailedTitle, triedDownloadSources,
        authPanelPrompt, authPanelMessage, manualInstallTitle, reasonTranslocated, reasonFolderAccess,
        manualInstallInstructions, relaunchRolledBackTitle, relaunchRolledBackMessage, relaunchFailedTitle,
        relaunchFailedMessage, menuCheckForUpdates, settingsAutoCheckLabel, settingsCheckNowButton,
        settingsVersionFormat, settingsAutoCheckHint, settingsStatusChecking, settingsStatusUpToDate,
        settingsStatusFailed,
    ]
}
#endif
