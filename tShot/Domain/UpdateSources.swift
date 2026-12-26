import Foundation

/// 一个更新检查源：直接拉 appcast，或先查 Gitee 最新 Release 再取它的 appcast 资产。
enum UpdateCheckSourceKind: Equatable, Sendable {
    case appcast(URL)
    case giteeLatestRelease(apiURL: URL)
}

struct UpdateCheckSource: Equatable, Sendable {
    let kind: UpdateCheckSourceKind
    let releasesPageURL: URL
}

/// 更新源清单唯一出处（GitHub + Gitee 双源）。
enum UpdateSourceCatalog {
    static let githubAppcastURL = URL(string: "https://github.com/gabinlin1990/tShot/releases/latest/download/appcast.json")!
    /// Gitee 没有 `releases/latest/download/...` 直链；公开仓库的 latest Release API 实测免令牌可用（HTTP 200）
    static let giteeLatestReleaseAPIURL = URL(string: "https://gitee.com/api/v5/repos/gabinlin/tShop/releases/latest")!

    static let githubReleasesPageURL = URL(string: "https://github.com/gabinlin1990/tShot/releases/latest")!
    static let giteeReleasesPageURL = URL(string: "https://gitee.com/gabinlin/tShop/releases/latest")!

    static let productionSources: [UpdateCheckSource] = [
        UpdateCheckSource(kind: .appcast(githubAppcastURL), releasesPageURL: githubReleasesPageURL),
        UpdateCheckSource(kind: .giteeLatestRelease(apiURL: giteeLatestReleaseAPIURL), releasesPageURL: giteeReleasesPageURL)
    ]
}

/// 解析 Gitee OpenAPI v5「最新 Release」JSON：从 assets 里找 `appcast.json` 的公开下载地址。
enum GiteeReleaseLookup {
    /// Gitee 资产地址主机白名单：只接受官方域名，防被篡改的 API 响应把更新检查引到任意主机
    static let allowedHosts: Set<String> = ["gitee.com"]

    /// 只接受 https + 白名单主机（且不允许带 userinfo 混淆真正主机）
    static func isAllowedAppcastURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              allowedHosts.contains(host),
              url.user == nil, url.password == nil else { return false }
        return true
    }

    static func appcastURL(fromLatestReleaseJSON data: Data) -> URL? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let assets = root["assets"] as? [[String: Any]] else {
            return nil
        }
        for asset in assets {
            let name = (asset["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard name == "appcast.json" else { continue }
            let raw = (asset["browser_download_url"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let url = URL(string: raw), isAllowedAppcastURL(url) else { continue }
            return url
        }
        return nil
    }
}

/// 多源合并（纯逻辑）：输入都是验签通过的 feed。
/// - 选版本号最高的
/// - 同版本时安全字段（sha256 / minOS）必须一致，不一致返回 nil（整次拒绝）
/// - 合并同版本各源给出的下载镜像，去重保序
enum UpdateFeedSelection {
    static func select(from feeds: [UpdateFeed]) -> UpdateFeed? {
        let parsed: [(feed: UpdateFeed, version: SemVer)] = feeds.compactMap { feed in
            guard let version = SemVer(feed.version) else { return nil }
            return (feed, version)
        }
        guard let highest = parsed.map({ $0.version }).max() else { return nil }
        let top = parsed.filter { $0.version == highest }.map(\.feed)
        guard let first = top.first else { return nil }
        guard top.allSatisfy({ $0.sha256 == first.sha256 && $0.minOS == first.minOS }) else {
            return nil
        }
        var urls: [URL] = [first.zipURL]
        for feed in top {
            for url in [feed.zipURL] + feed.zipMirrors where !urls.contains(url) {
                urls.append(url)
            }
        }
        var merged = first
        merged.zipMirrors = Array(urls.dropFirst())
        return merged
    }
}
