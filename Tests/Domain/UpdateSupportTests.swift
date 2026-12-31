import Foundation
import CryptoKit

private let tb = TestBed("UpdateSupportTests.swift")

/// 更新器接入 AppUpdater 包后的 tShot 侧校验：
/// - 宿主配置（UpdateConfig）与发版脚本 / 工程一致（公钥、签名域标签、仓库、bundle id、UserDefaults 键）；
/// - 9 语言文案模板（UpdateTexts）完整、占位符成对，且每条在 L10nCatalog 的 9 种语言里都有译文。
///
/// 包本身的逻辑（SemVer / appcast 解析与验签 / 多源竞速 / 下载 / 安装 / 回滚 / 偏好）由
/// AppUpdater 仓库的 69 个 XCTest 覆盖；这里不再重复。
func runUpdateSupportTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: - 1) 宿主配置（tShot 原行为逐项保留）

    tb.expectEqual(UpdateConfig.appName, "tShot", "appName")
    tb.expectEqual(UpdateConfig.bundleIdentifier, "io.github.gabinlin1990.tshot", "bundle id")
    tb.expectEqual(UpdateConfig.signingTag, "tShot-appcast-v1", "appcast 签名域标签")
    tb.expectEqual(UpdateConfig.expectedTeamIdentifier, "47P7D42GZW", "签名 Team")
    tb.expectEqual(UpdateConfig.publicKeyBase64, "ismfqPviw/1FlVylhPvWoWZ0JEsXt7qfNdfdwqG1UzM=", "原 tShot appcast 公钥（老客户端只认它）")

    // 公钥能解成合法 Ed25519 公钥（32 字节）
    if let keyData = Data(base64Encoded: UpdateConfig.publicKeyBase64) {
        tb.expectEqual(keyData.count, 32, "公钥解码 32 字节")
        tb.expect((try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)) != nil, "公钥是合法 Ed25519 公钥")
    } else {
        tb.expect(false, "公钥不是合法 base64")
    }

    // UserDefaults 键沿用原 tShot 名称：老用户的偏好 / 目录授权书签 / 上次检查时间不丢
    tb.expectEqual(UpdateConfig.defaultsKeyPrefix, "tShot.update", "defaults 前缀（包按它派生键）")
    tb.expectEqual(UpdateConfig.lastCheckedAtKey, "tShot.update.lastCheckedAt", "上次自动检查时间键")
    tb.expectEqual(UpdateConfig.installFolderBookmarkKey, "tShot.update.installFolderBookmark", "目录授权书签键")
    tb.expectEqual(UpdateConfig.preferencesKey, "tShot.update.preferences.v1", "更新偏好快照键（原 UpdatePreferencesStore.persistenceKey）")
    tb.expectEqual(UpdateConfig.autoCheckDelay, 1.5, "启动后自动检查延迟（秒）")
    tb.expectEqual(UpdateConfig.debugAppcastOverrideKey, "TSHOTAppcastURL", "DEBUG appcast 覆盖键")
    tb.expectEqual(UpdateConfig.debugReleasesPageOverrideKey, "TSHOTReleasesPageURL", "DEBUG 发布页覆盖键")

    // MARK: - 2) 更新源（GitHub 主源 + Gitee 镜像）

    tb.expectEqual(UpdateConfig.githubOwner, "gabinlin1990", "GitHub owner")
    tb.expectEqual(UpdateConfig.githubRepo, "tShot", "GitHub repo")
    tb.expectEqual(UpdateConfig.giteeOwner, "gabinlin", "Gitee owner")
    tb.expectEqual(UpdateConfig.giteeRepo, "tShop", "Gitee 镜像 repo（仓库名与 GitHub 不同，保持原样）")
    tb.expectEqual(UpdateConfig.githubAppcastURL.absoluteString,
                   "https://github.com/gabinlin1990/tShot/releases/latest/download/appcast.json", "GitHub appcast 地址")
    tb.expectEqual(UpdateConfig.githubReleasesPageURL.absoluteString,
                   "https://github.com/gabinlin1990/tShot/releases/latest", "GitHub 发布页")
    tb.expectEqual(UpdateConfig.giteeLatestReleaseAPIURL.absoluteString,
                   "https://gitee.com/api/v5/repos/gabinlin/tShop/releases/latest", "Gitee latest Release API")
    tb.expectEqual(UpdateConfig.giteeReleasesPageURL.absoluteString,
                   "https://gitee.com/gabinlin/tShop/releases/latest", "Gitee 发布页")
    for url in [UpdateConfig.githubAppcastURL, UpdateConfig.githubReleasesPageURL,
                UpdateConfig.giteeLatestReleaseAPIURL, UpdateConfig.giteeReleasesPageURL] {
        tb.expectEqual(url.scheme?.lowercased(), "https", "更新源都走 https：\(url)")
    }

    // MARK: - 3) 与发版脚本 / 工程一致（改一边忘改另一边会红）

    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func repoFile(_ relativePath: String) -> String {
        (try? String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)) ?? ""
    }

    let makeRelease = repoFile("scripts/make-release.sh")
    tb.expect(!makeRelease.isEmpty, "读得到 scripts/make-release.sh")
    tb.expect(makeRelease.contains("parts = [b\"\(UpdateConfig.signingTag)\\n\"]"),
              "make-release.sh 的 appcast 签名原文第一行与 signingTag 一致")
    tb.expect(makeRelease.contains("tShot/Domain/UpdateConfig.swift"),
              "make-release.sh 的公钥提示指向 UpdateConfig.swift")
    tb.expect(makeRelease.contains("publicKeyBase64"),
              "make-release.sh 提示里的字段名与 UpdateConfig.publicKeyBase64 一致")

    // 双变体：更新器只随 direct 变体发（store 变体打包时编译裁剪更新器并把 network.client 去掉）
    tb.expect(makeRelease.contains("VARIANT=\"${VARIANT:-direct}\""),
              "make-release.sh 默认变体 direct（appcast feed 渠道只跟 direct 走）")
    tb.expect(makeRelease.contains("Config/tShot.direct.entitlements"),
              "make-release.sh direct 变体用非沙盒 entitlements（更新器写 /Applications 需要）")

    let releaseConf = repoFile("scripts/release.conf")
    tb.expect(releaseConf.contains("REPO=\"\(UpdateConfig.githubOwner)/\(UpdateConfig.githubRepo)\""),
              "release.conf 的 REPO 与 GitHub 更新源一致")
    tb.expect(releaseConf.contains("--variant direct"),
              "release.conf 的 direct 发布线显式走 --variant direct（appcast 随 direct 发布）")
    tb.expect(releaseConf.contains("GITEE_REPO=\"\(UpdateConfig.giteeOwner)/\(UpdateConfig.giteeRepo)\""),
              "release.conf 的 GITEE_REPO 与 Gitee 更新源一致（镜像仓库名 tShop）")

    let projectFile = repoFile("tShot.xcodeproj/project.xcproj")
    tb.expect(projectFile.contains("\"PRODUCT_BUNDLE_IDENTIFIER\": \"\(UpdateConfig.bundleIdentifier)\""),
              "xcodeproj 的 PRODUCT_BUNDLE_IDENTIFIER 与 UpdateConfig.bundleIdentifier 一致")
    tb.expect(projectFile.contains("\"repository\": \"https://github.com/gabinlin1990/AppUpdater.git\""),
              "xcodeproj 用 GitHub URL 依赖 AppUpdater（不是本地 path）")
    tb.expect(projectFile.contains("\"up-to-next-major-version\": \"0.1.0\""),
              "xcodeproj 的 AppUpdater 版本约束是 from 0.1.0（up-to-next-major-version）")

    let resolved = repoFile("tShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    tb.expect(resolved.contains("https://github.com/gabinlin1990/AppUpdater.git"), "Package.resolved 锁定 GitHub URL")
    tb.expect(resolved.contains("a6d0a6681bdf7e15910e00c1622edb80615dd6e8"), "Package.resolved 锁定 AppUpdater 0.1.0 修订")

    // MARK: - 3b) 接线（App/UpdateSupport.swift）把上面这些配置真正传给 AppUpdaterConfiguration

    let adapter = repoFile("tShot/App/UpdateSupport.swift")
    tb.expect(!adapter.isEmpty, "读得到 tShot/App/UpdateSupport.swift")
    for line in [
        "appName: UpdateConfig.appName",
        "bundleIdentifier: UpdateConfig.bundleIdentifier",
        "sources: sources",
        "publicKeyBase64: UpdateConfig.publicKeyBase64",
        "signingTag: UpdateConfig.signingTag",
        "defaultsKeyPrefix: UpdateConfig.defaultsKeyPrefix",
        "expectedTeamIdentifier: UpdateConfig.expectedTeamIdentifier",
        "strings: makeStrings()",
    ] {
        tb.expect(adapter.contains(line), "UpdateSupport 传入配置：\(line)")
    }
    tb.expectEqual(adapter.components(separatedBy: "t(UpdateTexts.").count - 1, 62,
                   "UpdaterStrings 的 62 个字段都从 UpdateTexts 映射（一条不漏）")
    // 只有 DEBUG 才开 ad-hoc 安装 + 回环覆盖（Release fail-closed）
    if let start = adapter.range(of: "#if DEBUG"),
       let end = adapter.range(of: "#endif", range: start.upperBound..<adapter.endIndex) {
        let debugBlock = String(adapter[start.upperBound..<end.lowerBound])
        let outside = String(adapter[..<start.lowerBound]) + String(adapter[end.upperBound...])
        tb.expect(debugBlock.contains("configuration.allowAdHocInstall = true"), "ad-hoc 安装只在 #if DEBUG 里打开")
        tb.expect(debugBlock.contains("configuration.debugAppcastOverrideURL = loopbackOverrideURL"),
                  "DEBUG appcast 覆盖只在 #if DEBUG 里设置")
        tb.expect(debugBlock.contains("configuration.debugReleasesPageOverrideURL = loopbackOverrideURL"),
                  "DEBUG 发布页覆盖只在 #if DEBUG 里设置")
        tb.expect(!outside.contains("allowAdHocInstall") && !outside.contains("debugAppcastOverrideURL")
                    && !outside.contains("debugReleasesPageOverrideURL"),
                  "DEBUG 块之外不碰 ad-hoc / 覆盖配置（Release 保持默认 false / nil）")
    } else {
        tb.expect(false, "UpdateSupport 缺少 #if DEBUG ... #endif 配置块")
    }

    // MARK: - 4) 9 语言文案模板

    tb.expectEqual(UpdateTexts.all.count, 62, "UpdaterStrings 的 62 个字段都有 tShot 模板")
    var allNonEmpty = true
    var placeholdersPaired = true
    for pair in UpdateTexts.all {
        if pair.zh.isEmpty || pair.en.isEmpty { allNonEmpty = false }
        let zhCount = pair.zh.components(separatedBy: "%@").count - 1
        let enCount = pair.en.components(separatedBy: "%@").count - 1
        if zhCount != enCount { placeholdersPaired = false }
    }
    tb.expect(allNonEmpty, "每条模板中英文都非空")
    tb.expect(placeholdersPaired, "每条模板中英文的 %@ 占位符数量一致")

    // 每条模板在 9 种语言（繁體 / 日 / 韓 / 法 / 德 / 西 / 葡 / 意 / 俄）都有译文，不会回退英文
    var untranslated: [String] = []
    for pair in UpdateTexts.all {
        let key = pair.zh + "\u{1F}" + pair.en
        for language in L10nCatalog.languages {
            guard let value = L10nCatalog.translation(for: key, language: language),
                  !value.isEmpty else {
                untranslated.append("\(language): \(pair.en.prefix(40))")
                continue
            }
        }
    }
    tb.expect(untranslated.isEmpty, "全部更新文案 9 种语言均有译文（缺：\(untranslated.prefix(3))）")

    // 简中 / 英文解析与原 L10n.t 一致；其它语言拿到的不是英文回退
    let sample = UpdateTexts.notesTitle
    tb.expectEqual(L10n.t(language: .simplifiedChinese, preferredLanguages: [], sample.zh, sample.en), sample.zh, "简中直接用中文模板")
    tb.expectEqual(L10n.t(language: .english, preferredLanguages: [], sample.zh, sample.en), sample.en, "英文直接用英文模板")
    let ja = L10n.t(language: .japanese, preferredLanguages: [], sample.zh, sample.en)
    tb.expect(!ja.isEmpty && ja != sample.en, "日文选到译文（不是回退英文）")
    let busy = UpdateTexts.installing
    let jaInstalling = L10n.t(language: .japanese, preferredLanguages: [], busy.zh, busy.en)
    tb.expect(jaInstalling != busy.en, "「正在安装」日文也有译文")
    tb.expect(UpdateTexts.installing.en.contains("tShot"),
              "进度文案保留 tShot 名字（原 L10n 英文原文）")
    tb.expect(UpdateTexts.relaunchFailedMessage.zh.contains("%@") && UpdateTexts.relaunchFailedMessage.zh.contains("tShot.app"),
              "重启失败提示保留 %@ 备份路径 + tShot.app 原文")
    tb.expectEqual(UpdateTexts.relaunchFailedMessage.zh.components(separatedBy: "%@").count - 1, 1,
                   "重启失败提示只有 1 个 %@（与旧 L10n 一致）")

    if tb.failures == 0 {
        print("✅ UpdateSupport \(tb.checks) 项断言全部通过")
    } else {
        print("❌ UpdateSupport \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
