import Foundation

/// 截图默认保存行为（确认动作）：回车 / 工具栏 ✓ 按下之后干什么（默认复制到剪贴板）。
/// 存 UserDefaults（版本化快照），设置窗口「截图 → 输出」分区可改。
enum ConfirmAction: String, CaseIterable, Codable {
    case saveToDirectory
    case copy
    case save
    case pin

    /// 设置窗口下拉里的名字
    var title: String {
        switch self {
        case .saveToDirectory: return SaveBehaviorText.saveToDirectory
        case .copy: return SaveBehaviorText.copyToClipboard
        case .save: return SaveBehaviorText.chooseSaveLocation
        case .pin: return SaveBehaviorText.pinToScreen
        }
    }

    /// 通知 / 诊断信息里用的短名
    var shortTitle: String {
        switch self {
        case .saveToDirectory: return SaveBehaviorText.saveToDirectoryShort
        case .copy: return SaveBehaviorText.copyShort
        case .save: return SaveBehaviorText.saveShort
        case .pin: return SaveBehaviorText.pinShort
        }
    }
}

/// 跨屏截图：两块屏各有一个选区时，输出拼成一张图还是分别当两次截图。
enum CrossScreenOutputMode: String, CaseIterable, Codable {
    case combined
    case separate

    var title: String {
        switch self {
        case .combined: return L10n.t("拼成一张图", "Combine into one image")
        case .separate: return L10n.t("分别当两次截图", "Treat as two captures")
        }
    }
}

/// 跨屏截图拼成一张图时两块选区的先后顺序。
enum CrossScreenOrderMode: String, CaseIterable, Codable {
    case screenPosition
    case selectionOrder

    var title: String {
        switch self {
        case .screenPosition: return L10n.t("按屏幕位置", "By screen position")
        case .selectionOrder: return L10n.t("按选择顺序", "By selection order")
        }
    }
}

/// 输出偏好：截图默认保存行为 / 自动保存开关 / 默认保存目录（nil = 默认目录）/ 图片格式与质量。
struct OutputPreferences: Equatable {
    var confirmAction: ConfirmAction = .copy
    var autoSaveEnabled: Bool = false
    /// 默认保存目录路径（展示 / 兜底用）；nil / 空串 = 用默认目录
    /// （历史字段名沿用 autoSaveDirectory*，同时作为截图默认保存目录）
    var autoSaveDirectoryPath: String?
    /// 默认保存目录的 security-scoped bookmark：App Sandbox 下重启后仍能读写用户选的目录
    var autoSaveDirectoryBookmark: Data?
    /// 图片默认保存格式（默认 PNG，保持旧行为）
    var imageFormat: ImageFormat = .png
    /// 有损格式（JPEG / HEIC）使用的质量档位（默认高质量）
    var imageQuality: ImageQuality = .high
    /// 截图时是否把系统鼠标指针画进画面（默认关 = 与旧版一致；录屏的光标开关是独立设置，互不影响）
    var showsCursorInCapture: Bool = false
    /// 文件名模板（nil / 空串 = 默认 `tShot {datetime}`，见 `FileNameTemplate`）
    var fileNameTemplate: String?
    /// 跨屏截图：默认关（关时松手仍裁回起始屏并释放其它屏；松手时按住 ⌘ 临时保留其它屏）
    var crossScreenCaptureEnabled: Bool = false
    /// 跨屏截图：两个屏各有一个选区时，拼成一张图（默认）还是分别当两次截图
    var crossScreenOutputMode: CrossScreenOutputMode = .combined
    /// 跨屏截图拼成一张图时的顺序（默认按屏幕位置）
    var crossScreenOrderMode: CrossScreenOrderMode = .screenPosition
    /// 导出装饰模板（默认 `.none` = 保持旧版导出；只影响保存 / 自动保存到文件的图，不影响剪贴板 / 贴图 / 暂存）
    var exportDecoration: ExportDecorationStyle = .none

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

    /// 存放的快照（version = 1；后加的字段都是可选的，老数据解码为 nil 后回退默认）
    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = OutputPreferencesStore.currentSnapshotVersion
        var version: Int
        var confirmAction: String
        var autoSaveEnabled: Bool
        var autoSaveDirectoryPath: String?
        var autoSaveDirectoryBookmark: Data?
        var imageFormat: String?
        var imageQuality: String?
        /// 截图包含鼠标指针（老快照没有 → 默认关）
        var showsCursorInCapture: Bool?
        /// 文件名模板（老快照没有 / 空白 → 默认模板）
        var fileNameTemplate: String?
        /// 跨屏截图（老快照没有 → 默认关）
        var crossScreenCaptureEnabled: Bool?
        /// 跨屏截图输出方式（老快照没有 / 未知 → 拼成一张图）
        var crossScreenOutputMode: String?
        /// 跨屏截图拼接顺序（老快照没有 / 未知 → 按屏幕位置）
        var crossScreenOrderMode: String?
        /// 导出装饰模板（老快照没有 / 未知 → 无装饰）
        var exportDecorationStyle: String?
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
        VersionedSnapshotStore.save(snapshot(preferences), to: defaults, key: key)
    }

    /// 清除持久化（回到默认）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = OutputPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 纯编解码（可单测）

    private static func snapshot(_ preferences: OutputPreferences) -> Snapshot {
        Snapshot(
            version: currentSnapshotVersion,
            confirmAction: preferences.confirmAction.rawValue,
            autoSaveEnabled: preferences.autoSaveEnabled,
            autoSaveDirectoryPath: preferences.autoSaveDirectoryPath,
            autoSaveDirectoryBookmark: preferences.autoSaveDirectoryBookmark,
            imageFormat: preferences.imageFormat.rawValue,
            imageQuality: preferences.imageQuality.rawValue,
            showsCursorInCapture: preferences.showsCursorInCapture,
            fileNameTemplate: FileNameTemplate.normalized(preferences.fileNameTemplate),
            crossScreenCaptureEnabled: preferences.crossScreenCaptureEnabled,
            crossScreenOutputMode: preferences.crossScreenOutputMode.rawValue,
            crossScreenOrderMode: preferences.crossScreenOrderMode.rawValue,
            exportDecorationStyle: preferences.exportDecoration.rawValue
        )
    }

    static func snapshotData(_ preferences: OutputPreferences) -> Data? {
        VersionedSnapshotStore.encode(snapshot(preferences))
    }

    /// 从快照 Data 还原偏好：任何一步不认（非 JSON / 版本不对 / 动作未知）都回退默认
    static func preferences(from data: Data?) -> OutputPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data),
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
        // 新字段逐项回退默认（老快照没有这两个字段 → PNG / 高质量，保持旧行为）
        preferences.imageFormat = snapshot.imageFormat.flatMap(ImageFormat.init(rawValue:)) ?? .png
        preferences.imageQuality = snapshot.imageQuality.flatMap(ImageQuality.init(rawValue:)) ?? .high
        // 老快照没有这两个字段 → 不拍鼠标（旧行为）/ 默认模板
        preferences.showsCursorInCapture = snapshot.showsCursorInCapture ?? false
        preferences.fileNameTemplate = FileNameTemplate.normalized(snapshot.fileNameTemplate)
        // 跨屏截图（老快照没有 → 默认关 / 拼成一张 / 按屏幕位置；未知枚举回退默认）
        preferences.crossScreenCaptureEnabled = snapshot.crossScreenCaptureEnabled ?? false
        preferences.crossScreenOutputMode = snapshot.crossScreenOutputMode
            .flatMap(CrossScreenOutputMode.init(rawValue:)) ?? .combined
        preferences.crossScreenOrderMode = snapshot.crossScreenOrderMode
            .flatMap(CrossScreenOrderMode.init(rawValue:)) ?? .screenPosition
        // 导出装饰（老快照没有 → 无装饰；未知枚举也回退无装饰，保持旧行为）
        preferences.exportDecoration = snapshot.exportDecorationStyle
            .flatMap(ExportDecorationStyle.init(rawValue:)) ?? .none
        return preferences
    }

    // MARK: - 目录（App Sandbox 兼容）

    /// 当前进程是否跑在 App Sandbox 里（系统会注入环境变量；可注入 env 便于单测）
    static func isSandboxed(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// 默认自动保存目录：沙盒里用真实 `~/Downloads`（靠 downloads.read-write entitlement）；
    /// 取不到时回退容器内 `Documents`；沙盒外用桌面（保持旧行为）
    static func defaultAutoSaveDirectory(fileManager: FileManager = .default,
                                         environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if isSandboxed(environment: environment) {
            if let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                return downloads
            }
            if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
                return documents
            }
        }
        return fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
    }

    /// 创建书签用的 options：沙盒里必须带 `.withSecurityScope`；非沙盒（单仓双变体的 direct 版）用普通 bookmark
    /// （路径本身直接可读写，不需要安全作用域授权；`.withSecurityScope` 在非沙盒下 Apple 只标为 App Sandbox 专用，不赌它）
    static func bookmarkCreationOptions(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL.BookmarkCreationOptions {
        isSandboxed(environment: environment) ? [.withSecurityScope] : []
    }

    /// 用户选的目录 → bookmark（沙盒下重启后仍可读写）；失败返回 nil（退回只存路径）
    static func makeDirectoryBookmark(for url: URL,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> Data? {
        try? url.bookmarkData(options: bookmarkCreationOptions(environment: environment),
                              includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// 解析目录 bookmark；`isStale` = 目录被移动/重命名后系统标记过期。
    /// - 沙盒里带 `.withSecurityScope` 解析；
    /// - 非沙盒先用普通 bookmark（`[]`）解析，失败再退回带作用域解析（兼容从旧沙盒容器迁过来的
    ///   security-scoped bookmark）；两者都失败返回 nil，由 `resolvedDirectory` 退回已保存的路径。
    static func resolveBookmark(_ data: Data,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> (url: URL, isStale: Bool)? {
        let optionSets: [URL.BookmarkResolutionOptions] =
            isSandboxed(environment: environment) ? [[.withSecurityScope]] : [[], [.withSecurityScope]]
        for options in optionSets {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: options,
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                return (url, stale)
            }
        }
        return nil
    }

    /// 通用目录解析（截图 / 录屏偏好共用）：bookmark 优先 → 路径（支持 `~`）→ 默认目录
    static func resolvedDirectory(path: String?,
                                  bookmark: Data?,
                                  fileManager: FileManager = .default,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let bookmark, let resolved = resolveBookmark(bookmark, environment: environment) {
            return resolved.url
        }
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return defaultAutoSaveDirectory(fileManager: fileManager, environment: environment)
        }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// bookmark 过期时重造一份（路径 + bookmark 一起返回）；没变化 / 无法解析返回 nil
    static func refreshedBookmark(path: String?, bookmark: Data?,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> (path: String, bookmark: Data)? {
        guard let bookmark,
              let resolved = resolveBookmark(bookmark, environment: environment), resolved.isStale,
              let fresh = makeDirectoryBookmark(for: resolved.url, environment: environment) else {
            return nil
        }
        return (resolved.url.path, fresh)
    }

    /// bookmark 过期时重造一份；没变化 / 无法解析返回 nil（调用方保持原偏好）
    static func refreshedPreferencesIfBookmarkStale(_ preferences: OutputPreferences,
                                                    environment: [String: String] = ProcessInfo.processInfo.environment) -> OutputPreferences? {
        guard let refreshed = refreshedBookmark(path: preferences.autoSaveDirectoryPath,
                                                bookmark: preferences.autoSaveDirectoryBookmark,
                                                environment: environment) else {
            return nil
        }
        var updated = preferences
        updated.autoSaveDirectoryBookmark = refreshed.bookmark
        updated.autoSaveDirectoryPath = refreshed.path
        return updated
    }

    /// 当前生效的自动保存目录：优先解析 bookmark（沙盒下才有权限）；其次路径（支持 `~`）；都没有 → 默认目录
    static func resolvedAutoSaveDirectory(_ preferences: OutputPreferences,
                                          fileManager: FileManager = .default,
                                          environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        resolvedDirectory(path: preferences.autoSaveDirectoryPath,
                          bookmark: preferences.autoSaveDirectoryBookmark,
                          fileManager: fileManager,
                          environment: environment)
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

// MARK: - security-scoped 资源访问守卫（截图 / 录屏 / 贴图共用）

/// 一次 security-scoped 资源访问的守卫：调用 `startAccessingSecurityScopedResource()` 拿到 `true` 才要在结束时
/// 配对 `stopAccessingSecurityScopedResource()`；拿到 **`false` 不阻断**——
/// - 非沙盒（direct 版）下这是常态：路径本身直接可读写，根本没有沙盒授权这回事；
/// - 沙盒里也只表示这份 URL 没带 security-scoped 授权（比如只有路径），继续按路径读写，
///   真没权限交给实际 I/O 抛错（调用方原有错误提示不变）。
/// 零沙盒 / direct 两版共用，不再在四处调用点各写一遍 `let didAccess …; defer { if didAccess … }`。
struct ScopedResourceAccess {
    let url: URL
    /// 是否需要在 `end()` 时配对 stop（只在 `startAccessingSecurityScopedResource()` 返回 true 时）
    let pairsStop: Bool

    init(url: URL) {
        self.url = url
        self.pairsStop = url.startAccessingSecurityScopedResource()
    }

    /// 当前是否应该继续后续读写：恒为 `true`（`didAccess == false` 只决定不配对 stop，不表示没权限）
    static func shouldProceed(didAccess: Bool, isSandboxed: Bool) -> Bool {
        _ = didAccess
        _ = isSandboxed
        return true
    }

    /// 结束访问：只在 start 成功时配对 stop
    func end() {
        if pairsStop { url.stopAccessingSecurityScopedResource() }
    }
}
