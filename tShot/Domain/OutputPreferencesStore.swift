import Foundation

/// 确认动作：回车 / 工具栏 ✓ 按下之后干什么（默认复制到剪贴板）。
/// 存 UserDefaults（版本化快照），设置窗口「输出」分区可改。
enum ConfirmAction: String, CaseIterable, Codable {
    case copy
    case save
    case pin

    /// 设置窗口下拉里的名字
    var title: String {
        switch self {
        case .copy: return L10n.t("复制到剪贴板", "Copy to Clipboard")
        case .save: return L10n.t("保存到文件…", "Save to File…")
        case .pin: return L10n.t("贴到屏幕上", "Pin to Screen")
        }
    }

    /// 通知 / 诊断信息里用的短名
    var shortTitle: String {
        switch self {
        case .copy: return L10n.t("复制", "Copy")
        case .save: return L10n.t("保存", "Save")
        case .pin: return L10n.t("贴图", "Pin")
        }
    }
}

/// 输出偏好：确认动作 / 自动保存开关 / 自动保存目录（nil = 默认目录）。
struct OutputPreferences: Equatable {
    var confirmAction: ConfirmAction = .copy
    var autoSaveEnabled: Bool = false
    /// 自动保存目录路径（展示 / 兜底用）；nil / 空串 = 用默认目录
    var autoSaveDirectoryPath: String?
    /// 自动保存目录的 security-scoped bookmark：App Sandbox 下重启后仍能读写用户选的目录
    var autoSaveDirectoryBookmark: Data?

    static let `default` = OutputPreferences()
}

/// 输出偏好持久化：**版本化 JSON 快照**（带 version 字段），
/// 缺失 / 损坏 / 版本不识别 / 字段越界一律回退默认值（不崩、不污染其它配置）。
/// 纯 Foundation，可单测。
enum OutputPreferencesStore {
    /// 默认 UserDefaults 键（带版本号，后续格式变更可换新键）
    static let defaultPersistenceKey = "tShot.outputPreferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    /// 存放的快照（version = 1；`autoSaveDirectoryBookmark` 是后加的可选字段，老数据解码为 nil）
    private struct Snapshot: Codable {
        var version: Int
        var confirmAction: String
        var autoSaveEnabled: Bool
        var autoSaveDirectoryPath: String?
        var autoSaveDirectoryBookmark: Data?
    }

    // MARK: - 读 / 写

    /// 读出偏好；缺失 / 损坏 / 未知版本 → 默认值
    static func load(defaults: UserDefaults = .standard,
                     key: String = OutputPreferencesStore.defaultPersistenceKey) -> OutputPreferences {
        preferences(from: defaults.data(forKey: key))
    }

    /// 写入偏好（版本化 JSON）；失败静默（持久化不该影响截图）
    static func save(_ preferences: OutputPreferences,
                     defaults: UserDefaults = .standard,
                     key: String = OutputPreferencesStore.defaultPersistenceKey) {
        guard let data = snapshotData(preferences) else { return }
        defaults.set(data, forKey: key)
    }

    /// 清除持久化（回到默认）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = OutputPreferencesStore.defaultPersistenceKey) {
        defaults.removeObject(forKey: key)
    }

    // MARK: - 纯编解码（可单测）

    static func snapshotData(_ preferences: OutputPreferences) -> Data? {
        let snapshot = Snapshot(
            version: currentSnapshotVersion,
            confirmAction: preferences.confirmAction.rawValue,
            autoSaveEnabled: preferences.autoSaveEnabled,
            autoSaveDirectoryPath: preferences.autoSaveDirectoryPath,
            autoSaveDirectoryBookmark: preferences.autoSaveDirectoryBookmark
        )
        return try? JSONEncoder().encode(snapshot)
    }

    /// 从快照 Data 还原偏好：任何一步不认（非 JSON / 版本不对 / 动作未知）都回退默认
    static func preferences(from data: Data?) -> OutputPreferences {
        guard let data,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == currentSnapshotVersion,
              let action = ConfirmAction(rawValue: snapshot.confirmAction) else {
            return .default
        }
        var preferences = OutputPreferences.default
        preferences.confirmAction = action
        preferences.autoSaveEnabled = snapshot.autoSaveEnabled
        // 空路径当没设过（回退默认目录）
        let path = snapshot.autoSaveDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferences.autoSaveDirectoryPath = (path?.isEmpty ?? true) ? nil : path
        preferences.autoSaveDirectoryBookmark = snapshot.autoSaveDirectoryBookmark.flatMap { $0.isEmpty ? nil : $0 }
        return preferences
    }

    // MARK: - 目录（App Sandbox 兼容）

    /// 当前进程是否跑在 App Sandbox 里（系统会注入环境变量；可注入 env 便于单测）
    static func isSandboxed(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// 默认自动保存目录：沙盒里用容器内 `Documents`（沙盒不能直接写桌面）；沙盒外用桌面（保持旧行为）
    static func defaultAutoSaveDirectory(fileManager: FileManager = .default,
                                         environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if isSandboxed(environment: environment),
           let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            return documents
        }
        return fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
    }

    /// 用户选的目录 → security-scoped bookmark（沙盒下重启后仍可读写）；失败返回 nil（退回只存路径）
    static func makeDirectoryBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// 解析 security-scoped bookmark；`isStale` = 目录被移动/重命名后系统标记过期
    static func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        return (url, stale)
    }

    /// bookmark 过期时重造一份；没变化 / 无法解析返回 nil（调用方保持原偏好）
    static func refreshedPreferencesIfBookmarkStale(_ preferences: OutputPreferences) -> OutputPreferences? {
        guard let data = preferences.autoSaveDirectoryBookmark,
              let resolved = resolveBookmark(data), resolved.isStale,
              let fresh = makeDirectoryBookmark(for: resolved.url) else {
            return nil
        }
        var updated = preferences
        updated.autoSaveDirectoryBookmark = fresh
        updated.autoSaveDirectoryPath = resolved.url.path
        return updated
    }

    /// 当前生效的自动保存目录：优先解析 bookmark（沙盒下才有权限）；其次路径（支持 `~`）；都没有 → 默认目录
    static func resolvedAutoSaveDirectory(_ preferences: OutputPreferences,
                                          fileManager: FileManager = .default,
                                          environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let bookmark = preferences.autoSaveDirectoryBookmark,
           let resolved = resolveBookmark(bookmark) {
            return resolved.url
        }
        guard let raw = preferences.autoSaveDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return defaultAutoSaveDirectory(fileManager: fileManager, environment: environment)
        }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// 界面上展示的路径（过长由 UI 自己截断）
    static func displayPath(_ preferences: OutputPreferences, fileManager: FileManager = .default) -> String {
        resolvedAutoSaveDirectory(preferences, fileManager: fileManager).path
    }

    /// 是否用的默认目录（决定「恢复默认目录」按钮是否可点）
    static func isUsingDefaultDirectory(_ preferences: OutputPreferences) -> Bool {
        preferences.autoSaveDirectoryPath == nil && preferences.autoSaveDirectoryBookmark == nil
    }
}
