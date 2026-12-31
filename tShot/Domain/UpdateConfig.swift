// store 变体（-D TSHOT_STORE）：更新器配置不参与编译（store 版不带更新源 / 公钥等字符串）。
#if !TSHOT_STORE
import Foundation

/// tShot 更新器的宿主配置（纯值，不依赖 AppUpdater 包，便于单测对照发版脚本校验）。
///
/// 更新逻辑 / 面板 / 弹窗都在独立 SwiftPM 包 AppUpdater 里
/// （https://github.com/gabinlin1990/AppUpdater，Xcode 工程通过 GitHub URL 依赖 0.1.0+）；
/// 这里只放 tShot 自己的配置值，真正的接线在 `tShot/App/UpdateSupport.swift`：
/// 用它构造 `AppUpdaterConfiguration` 并创建 `UpdaterController`。
///
/// 改动这里的值要同步发版脚本（`Tests/Domain/UpdateSupportTests.swift` 会对照脚本校验）：
/// - 签名域标签 `tShot-appcast-v1`：`scripts/make-release.sh` 的 APPCAST_SIGNING_TAG
/// - Ed25519 公钥：`scripts/make-release.sh` 构造签名原文用同一个标签，公钥只固定在 App 里；
///   私钥在发版机 `~/.config/tshot/appcast-signing-key`（不进仓库）
/// - 更新源：GitHub `gabinlin1990/tShot`（`scripts/release.conf` 的 REPO）与 Gitee 镜像 `gabinlin/tShop`
/// - 签名 Team `47P7D42GZW`：发布包用 Apple Development 签名（`scripts/make-release.sh`）
enum UpdateConfig {
    /// 应用显示名（用于文案占位、User-Agent「tShot-Updater」、备份 / 暂存路径前缀「tShot-update-*」）
    static let appName = "tShot"
    /// 当前 App 的 bundle id（校验解压出的新包、生成代码签名 requirement）
    static let bundleIdentifier = "io.github.gabinlin1990.tshot"
    /// appcast 签名原文第一行（域分隔）；必须与 scripts/make-release.sh 的 APPCAST_SIGNING_TAG 一致
    static let signingTag = "tShot-appcast-v1"
    /// Ed25519 公钥（base64 原始 32 字节）；只存公钥，私钥不进仓库
    static let publicKeyBase64 = "ismfqPviw/1FlVylhPvWoWZ0JEsXt7qfNdfdwqG1UzM="
    /// 期望新包具备的签名 Team（当前版本 / 新版本都要求这个 Team）
    static let expectedTeamIdentifier = "47P7D42GZW"

    // MARK: - 更新源（GitHub 主源 + Gitee 镜像）

    static let githubOwner = "gabinlin1990"
    static let githubRepo = "tShot"
    /// Gitee 镜像仓库（仓库名与 GitHub 不同：tShop）
    static let giteeOwner = "gabinlin"
    static let giteeRepo = "tShop"

    /// GitHub Releases 直链 appcast（`releases/latest/download/appcast.json`）
    static let githubAppcastURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)/releases/latest/download/appcast.json")!
    static let githubReleasesPageURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)/releases/latest")!
    /// Gitee 没有 `releases/latest/download/...` 直链：公开仓库 latest Release API 免令牌可读，再取 assets 里的 appcast.json
    static let giteeLatestReleaseAPIURL = URL(string: "https://gitee.com/api/v5/repos/\(giteeOwner)/\(giteeRepo)/releases/latest")!
    static let giteeReleasesPageURL = URL(string: "https://gitee.com/\(giteeOwner)/\(giteeRepo)/releases/latest")!

    // MARK: - UserDefaults 键（沿用原 tShot 键名，老用户的偏好 / 授权书签 / 检查时间不丢）

    /// 键前缀：包按 `<prefix>.lastCheckedAt` / `<prefix>.installFolderBookmark` / `<prefix>.preferences.v1` 派生
    static let defaultsKeyPrefix = "tShot.update"
    static let lastCheckedAtKey = "tShot.update.lastCheckedAt"
    static let installFolderBookmarkKey = "tShot.update.installFolderBookmark"
    static let preferencesKey = "tShot.update.preferences.v1"

    /// 启动后延迟多久做自动检查（秒）；「24 小时内最多自动查一次」由包按 lastCheckedAt 管
    static let autoCheckDelay: TimeInterval = 1.5

    /// 仅 DEBUG 构建可用的回环调试覆盖键（启动参数 `-TSHOTAppcastURL http://127.0.0.1:.../appcast.json`）
    static let debugAppcastOverrideKey = "TSHOTAppcastURL"
    static let debugReleasesPageOverrideKey = "TSHOTReleasesPageURL"
}
#endif
