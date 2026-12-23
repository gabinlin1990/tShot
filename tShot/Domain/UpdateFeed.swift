import Foundation

/// 更新源清单（appcast.json）：纯数据 + 严格解析，可单测。
/// 约定 JSON 字段：version / minOS(可选) / zipURL / sha256 / notes(可选)。
struct UpdateFeed: Equatable {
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

    /// 单个版本的更新说明（markdown-lite 正文）
    struct HistoryEntry: Equatable {
        let version: String
        let notes: String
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

        // 可选 history：版本号不合法 / 没正文的条目直接忽略（不影响主字段解析）
        var history: [HistoryEntry] = []
        for item in raw.history ?? [] {
            let entryVersion = (item.version ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard SemVer(entryVersion) != nil else { continue }
            let entryNotes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !entryNotes.isEmpty else { continue }
            history.append(HistoryEntry(version: entryVersion, notes: entryNotes))
        }
        return UpdateFeed(version: version, minOS: raw.minOS, zipURL: url, sha256: digest,
                          notes: notes, history: history)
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
    }

    private struct RawHistory: Decodable {
        var version: String?
        var notes: String?
    }
}

/// 更新器错误（面向用户的中文/英文描述）
enum UpdateError: LocalizedError, Equatable {
    case checksumMismatch
    case unzipFailed
    case bundleMismatch

    var errorDescription: String? {
        switch self {
        case .checksumMismatch:
            return L10n.t("更新包校验失败（SHA-256 不匹配），已取消。", "The update package failed verification (SHA-256 mismatch).")
        case .unzipFailed:
            return L10n.t("无法解压更新包。", "Could not unzip the update package.")
        case .bundleMismatch:
            return L10n.t("更新包里的 App 与当前应用不匹配。", "The app inside the update does not match this application.")
        }
    }
}
