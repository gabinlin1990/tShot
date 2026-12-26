import Foundation
import CryptoKit

/// 更新源清单（appcast.json）：纯数据 + 严格解析，可单测。
/// 约定 JSON 字段：version / minOS(可选) / zipURL / sha256 / notes(可选) / history(可选) / zipMirrors(可选) / signature(可选)。
struct UpdateFeed: Equatable, Sendable {
    /// 目标版本号（如 "1.0.1"；必须能被 SemVer 解析）
    let version: String
    /// 可选：最低 macOS 版本（如 "14.0"）；nil / 解析失败当不限制
    let minOS: String?
    /// 新版本 zip 下载地址（必须 http/https）
    let zipURL: URL
    /// 小写 64 位十六进制 SHA-256
    let sha256: String
    /// 更新说明（最新版的简短说明，可空；老 appcast 只有这个）
    let notes: String
    /// 历史版本说明（新→旧；来自 appcast.json 的 history；旧 appcast 没有则空）
    var history: [HistoryEntry] = []
    /// 同版本 zip 的其它镜像下载地址（如 Gitee Release 资产；必须 http/https）
    var zipMirrors: [URL] = []
    /// appcast 签名（Ed25519 base64；对所有字段签名，防中间人篡改）
    var signature: String? = nil

    /// 单个版本的更新说明（markdown-lite 正文）
    struct HistoryEntry: Equatable, Sendable {
        let version: String
        let notes: String
    }

    /// 下载候选地址：主地址在前 + 去重后的镜像
    var downloadURLs: [URL] {
        var urls: [URL] = [zipURL]
        for mirror in zipMirrors where !urls.contains(mirror) {
            urls.append(mirror)
        }
        return urls
    }

    /// 签名原文（v1）：字段顺序固定、每个字段「UTF-8 字节数:值」+ 换行，避免分隔符歧义。
    /// 与 `scripts/make-release.sh` 里的 Python 生成逻辑保持一致。
    func signingPayload() -> Data {
        var payload = "tShot-appcast-v1\n"
        func appendField(_ value: String) {
            payload += "\(value.utf8.count):"
            payload += value
            payload += "\n"
        }
        appendField(version)
        appendField(minOS ?? "")
        appendField(zipURL.absoluteString)
        appendField(sha256)
        appendField(notes)
        appendField(String(zipMirrors.count))
        for mirror in zipMirrors { appendField(mirror.absoluteString) }
        appendField(String(history.count))
        for entry in history {
            appendField(entry.version)
            appendField(entry.notes)
        }
        return Data(payload.utf8)
    }

    /// 跨版本更新：给用户看的说明 = 当前版本(不含) → 目标版本(含) 之间每个版本的说明（新→旧）。
    /// - `history` 为空（老 appcast）→ 只有最新版 `notes` 一条
    /// - `history` 没覆盖到目标版本 → 用 `notes` 作为目标版本的说明补在最前
    /// - 当前版本解析不了 → 只显示目标版本那一条
    func notesSince(currentVersion: String) -> [HistoryEntry] {
        let target = SemVer(version)
        let current = SemVer(currentVersion)
        var entries = history.filter { entry in
            guard let v = SemVer(entry.version), let t = target, v <= t else { return false }
            if let c = current { return v > c }
            return v == t
        }
        entries.sort { lhs, rhs in
            guard let l = SemVer(lhs.version), let r = SemVer(rhs.version) else { return false }
            return l > r
        }
        if !entries.contains(where: { $0.version == version }), !notes.isEmpty {
            entries.insert(HistoryEntry(version: version, notes: notes), at: 0)
        }
        if entries.isEmpty, !notes.isEmpty {
            return [HistoryEntry(version: version, notes: notes)]
        }
        return entries
    }

    /// 解析 appcast.json：任何必需字段缺失 / 版本号非法 / URL 非法 / sha256 不是 64 位 hex → nil
    static func parse(_ data: Data) -> UpdateFeed? {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }

        let version = raw.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SemVer(version) != nil else { return nil }

        let urlText = raw.zipURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlText),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }

        let digest = raw.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit }) else { return nil }

        let notes = raw.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 可选 zipMirrors：只保留合法 http(s) 地址（非法条目忽略，不挡主字段解析）
        var mirrors: [URL] = []
        for rawMirror in raw.zipMirrors ?? [] {
            let text = rawMirror.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mirror = URL(string: text),
                  let scheme = mirror.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = mirror.host, !host.isEmpty,
                  !mirrors.contains(mirror) else { continue }
            mirrors.append(mirror)
        }

        // 可选 history：版本号不合法 / 没正文的条目直接忽略（不影响主字段解析）
        var history: [HistoryEntry] = []
        for item in raw.history ?? [] {
            let entryVersion = (item.version ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard SemVer(entryVersion) != nil else { continue }
            let entryNotes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !entryNotes.isEmpty else { continue }
            history.append(HistoryEntry(version: entryVersion, notes: entryNotes))
        }
        let minOS = raw.minOS?.trimmingCharacters(in: .whitespacesAndNewlines)
        let signature = raw.signature?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UpdateFeed(version: version, minOS: minOS, zipURL: url, sha256: digest,
                          notes: notes, history: history, zipMirrors: mirrors,
                          signature: signature?.isEmpty == true ? nil : signature)
    }

    /// 当前系统版本是否满足 minOS：没写 minOS / 任一边解析失败 → true（不挡更新）
    func isCompatible(withSystemVersion systemVersion: String) -> Bool {
        guard let minOS, !minOS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let minimum = SemVer(minOS) else { return true }
        guard let current = SemVer(systemVersion) else { return true }
        return current >= minimum
    }

    private struct Raw: Decodable {
        var version: String
        var minOS: String?
        var zipURL: String
        var sha256: String
        var notes: String?
        var history: [RawHistory]?
        var zipMirrors: [String]?
        var signature: String?
    }

    private struct RawHistory: Decodable {
        var version: String?
        var notes: String?
    }
}

/// appcast 签名验证（Ed25519 / CryptoKit；公钥固定在 App 里，防中间人替换更新源或篡改 zip/sha256）
enum UpdateSignature {
    /// 固定公钥（base64 原始 32 字节）；私钥只在本机 ~/.config/tshot/appcast-signing-key，不进仓库
    static let pinnedPublicKeyBase64 = "ismfqPviw/1FlVylhPvWoWZ0JEsXt7qfNdfdwqG1UzM="

    static func verify(feed: UpdateFeed, publicKeyBase64: String) -> Bool {
        guard let signatureText = feed.signature, let signature = Data(base64Encoded: signatureText),
              let keyData = Data(base64Encoded: publicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: feed.signingPayload())
    }

    static func verifyPinned(feed: UpdateFeed) -> Bool {
        verify(feed: feed, publicKeyBase64: pinnedPublicKeyBase64)
    }
}

/// 更新包下载策略（纯逻辑，可单测）：
/// - URL 白名单：生产路径只允许 https（`UpdateFeed.parse` 宽松允许 http 只给测试 / Debug 覆盖用）
/// - 体积硬上限：Content-Length 或累计下载字节任一超限就中止，防异常 / 恶意超大包写满磁盘
enum UpdateDownloadPolicy {
    /// 单个更新包最大 300 MiB（远大于当前安装包体积）
    static let maxDownloadBytes: Int64 = 300 * 1024 * 1024
    /// 更新元数据（appcast / Gitee Release API）响应体上限 4 MiB（实际 appcast ~10 KB）
    static let maxMetadataResponseBytes = 4 * 1024 * 1024

    static func isAllowedDownloadURL(_ url: URL, allowInsecureHTTP: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return allowInsecureHTTP && scheme == "http"
    }

    /// 是否超过体积上限：`totalBytesExpected`（Content-Length，未知传 <= 0）或累计已写字节超过上限
    static func shouldAbortDownload(totalBytesExpected: Int64, totalBytesWritten: Int64,
                                    maxBytes: Int64 = maxDownloadBytes) -> Bool {
        guard maxBytes > 0 else { return false }
        if totalBytesExpected > maxBytes { return true }
        return totalBytesWritten > maxBytes
    }

    /// 元数据响应的 Content-Length 是否可接受（未知 / <= 0 先放行，靠接收时累计上限兜底）
    static func isMetadataResponseSizeAllowed(expectedContentLength: Int64,
                                              maxBytes: Int = maxMetadataResponseBytes) -> Bool {
        guard maxBytes > 0 else { return true }
        guard expectedContentLength > 0 else { return true }
        return expectedContentLength <= Int64(maxBytes)
    }

    /// 再收 `addingBytes` 后是否会超过元数据响应上限（用 Int64 防溢出）
    static func wouldExceedMetadataLimit(currentBytes: Int, addingBytes: Int,
                                         maxBytes: Int = maxMetadataResponseBytes) -> Bool {
        guard maxBytes > 0 else { return false }
        guard currentBytes >= 0, addingBytes >= 0 else { return true }
        return Int64(currentBytes) + Int64(addingBytes) > Int64(maxBytes)
    }
}

/// 更新器错误（面向用户的中文/英文描述）
enum UpdateError: LocalizedError, Equatable {
    case checksumMismatch
    case unzipFailed
    case bundleMismatch
    case signatureInvalid
    case sourceConflict
    case insecureURL
    case downloadTooLarge
    case responseTooLarge

    var errorDescription: String? {
        switch self {
        case .checksumMismatch:
            return L10n.t("更新包校验失败（SHA-256 不匹配），已取消。", "The update package failed verification (SHA-256 mismatch).")
        case .unzipFailed:
            return L10n.t("无法解压更新包。", "Could not unzip the update package.")
        case .bundleMismatch:
            return L10n.t("更新包里的 App 与当前应用不匹配。", "The app inside the update does not match this application.")
        case .signatureInvalid:
            return L10n.t("更新信息签名校验失败，已取消。", "The update feed failed signature verification.")
        case .sourceConflict:
            return L10n.t("多个更新源对同一版本给出的信息不一致，已取消。", "The update sources disagree about the same version.")
        case .insecureURL:
            return L10n.t("更新包下载地址不是 HTTPS，已拒绝。", "The update download URL is not HTTPS; the update was rejected.")
        case .downloadTooLarge:
            return L10n.t("更新包超过允许的最大体积，已取消下载。", "The update package exceeds the maximum allowed size; the download was cancelled.")
        case .responseTooLarge:
            return L10n.t("更新信息超过允许的最大体积，已取消。", "The update metadata exceeds the maximum allowed size; the update was cancelled.")
        }
    }
}
