import Foundation

/// 「更多字体…」完整字体列表的缓存快照（磁盘 JSON）：`{ version, fingerprint, entries }`。
/// `entries` 是已按显示名排序的完整列表（family = 内部家族名，display = 本地化显示名）。
struct FontCatalogCacheSnapshot: Codable, VersionedSnapshot, Equatable {
    static let currentVersion = 1
    var version: Int
    /// 系统字体环境指纹（系统版本 + 系统语言 + 字体目录状态）；与当前不一致即整份作废
    var fingerprint: String
    var entries: [FontCatalogEntry]
}

/// 字体列表磁盘缓存的纯逻辑：序列化 / 失效指纹 / 名称回退。
///
/// 背景：`NSFontManager.availableFontFamilies` 首次冷枚举 ~150–240ms，再逐个
/// `localizedName(forFamily:)` ~180ms（307 个家族里其实只有 57 个本地化名与原名不同）。
/// 把「按显示名排序好的完整列表」按系统字体环境指纹缓存到磁盘，下次「更多字体…」展开
/// 直接读缓存（读盘 + 解码 ~1ms），只在系统版本 / 语言 / 字体目录变化后重新枚举。
enum FontCatalogCache {
    /// 参与指纹的字体目录（系统 / 补充 / 资产 / 本机 / 用户）：
    /// 任一目录 mtime 变化（安装、卸载、改名）→ 指纹变化 → 缓存失效重新枚举。
    static let fontDirectoryPaths: [String] = [
        "/System/Library/Fonts",
        "/System/Library/Fonts/Supplemental",
        "/System/Library/AssetsV2",
        "/Library/Fonts",
        NSHomeDirectory() + "/Library/Fonts"
    ]

    /// 默认缓存文件：Application Support/tShot/font-cache.json（与暂存 / 水印库同目录）
    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("tShot", isDirectory: true)
            .appendingPathComponent("font-cache.json", isDirectory: false)
    }

    // MARK: - 名称回退

    /// 显示名回退：本地化名为空 → 家族原名（与旧 `localizedFamilyName` 口径一致）
    static func displayName(localized: String, family: String) -> String {
        localized.isEmpty ? family : localized
    }

    // MARK: - 失效指纹（纯逻辑，可注入）

    /// 目录状态戳：mtime（秒.纳秒）。目录不存在 / 无权限 → "-"（仍参与指纹，不会崩）
    static func directoryStamp(path: String) -> String {
        var info = stat()
        guard stat(path, &info) == 0 else { return "-" }
        return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// 指纹文本：系统版本 + 系统语言 + 各字体目录状态。
    /// 任一项变化（系统升级、切换语言、装/卸字体）都会得到不同指纹，旧缓存随之失效。
    static func fingerprint(osVersion: String,
                            language: String,
                            directoryStamps: [(path: String, stamp: String)]) -> String {
        var lines = ["fontcache-v\(FontCatalogCacheSnapshot.currentVersion)",
                     "os=\(osVersion)",
                     "lang=\(language)"]
        for item in directoryStamps {
            lines.append("dir=\(item.path)=\(item.stamp)")
        }
        return lines.joined(separator: "\n")
    }

    /// 当前进程环境的指纹（os 版本 + 系统首选语言 + 字体目录 mtime）
    static func currentFingerprint(paths: [String] = fontDirectoryPaths) -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        let language = Locale.preferredLanguages.prefix(3).joined(separator: ",")
        let stamps = paths.map { (path: $0, stamp: directoryStamp(path: $0)) }
        return fingerprint(osVersion: osVersion, language: language, directoryStamps: stamps)
    }

    // MARK: - 编解码（纯逻辑，可单测）

    /// 条目数组 + 指纹 → JSON Data（走统一 `VersionedSnapshotStore` 信封）
    static func encode(entries: [FontCatalogEntry], fingerprint: String) -> Data? {
        let snapshot = FontCatalogCacheSnapshot(version: FontCatalogCacheSnapshot.currentVersion,
                                                fingerprint: fingerprint,
                                                entries: entries)
        return VersionedSnapshotStore.encode(snapshot)
    }

    /// JSON Data → 条目数组：损坏 / 未知版本 / 字段缺失 / 指纹不匹配 → nil。
    /// 顺带清洗：空 family 丢弃、重复 family 只留第一条、空 display 回退 family 原名；清完为空 → nil。
    static func entries(from data: Data?, fingerprint: String) -> [FontCatalogEntry]? {
        guard let snapshot = VersionedSnapshotStore.decode(FontCatalogCacheSnapshot.self, from: data),
              snapshot.fingerprint == fingerprint else {
            return nil
        }
        var seen = Set<String>()
        var cleaned: [FontCatalogEntry] = []
        cleaned.reserveCapacity(snapshot.entries.count)
        for entry in snapshot.entries where !entry.family.isEmpty {
            guard seen.insert(entry.family).inserted else { continue }
            cleaned.append(FontCatalogEntry(family: entry.family,
                                            display: displayName(localized: entry.display, family: entry.family)))
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - 文件读写

    /// 读缓存文件并校验指纹；文件缺失 / 损坏 / 指纹过期 → nil（调用方回退到枚举）
    static func load(from url: URL, fingerprint: String) -> [FontCatalogEntry]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return entries(from: data, fingerprint: fingerprint)
    }

    /// 写缓存文件（原子写，自动建目录）；失败不影响功能，返回是否写成功
    @discardableResult
    static func save(entries: [FontCatalogEntry], fingerprint: String, to url: URL) -> Bool {
        guard let data = encode(entries: entries, fingerprint: fingerprint) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
