import Cocoa

/// 外观模式（设置 → 通用 → 外观）：跟随系统 / 浅色 / 深色。
/// - `light` / `dark` 强制所有窗口与浮层面板用对应一套配色；
/// - `system` 跟随 macOS 系统深浅色（默认）。
enum AppearanceMode: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case light
    case dark

    /// 设置窗下拉 / 无障碍文案
    var displayName: String {
        switch self {
        case .system: return L10n.t("跟随系统", "Follow System")
        case .light: return L10n.t("浅色", "Light")
        case .dark: return L10n.t("深色", "Dark")
        }
    }

    /// 强制外观对应的 NSAppearance；跟随系统 = nil（清掉覆盖，回落系统）
    var forcedAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// 外观偏好（默认跟随系统）
struct AppearancePreferences: Equatable, Sendable {
    var mode: AppearanceMode = .system
}

/// 偏好持久化（版本化 JSON 快照）：缺失 / 损坏 / 未知版本 / 未知模式一律回退默认「跟随系统」。
/// UserDefaults 域在同 bundle id 的主进程与所有 helper 子进程之间共享，所以 helper 启动时读同一份设置。
enum AppearancePreferencesStore {
    /// 默认 UserDefaults 键
    static let persistenceKey = "tShot.appearance.preferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = AppearancePreferencesStore.currentSnapshotVersion
        var version: Int
        var mode: String
    }

    static func load(defaults: UserDefaults = .standard,
                     key: String = AppearancePreferencesStore.persistenceKey) -> AppearancePreferences {
        preferences(from: defaults.data(forKey: key))
    }

    static func save(_ preferences: AppearancePreferences,
                     defaults: UserDefaults = .standard,
                     key: String = AppearancePreferencesStore.persistenceKey) {
        let snapshot = Snapshot(version: currentSnapshotVersion, mode: preferences.mode.rawValue)
        VersionedSnapshotStore.save(snapshot, to: defaults, key: key)
    }

    /// 清除持久化（回到默认「跟随系统」）
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = AppearancePreferencesStore.persistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    /// 纯编解码（可单测）：解不出来 / 模式字符串不认识 → 默认「跟随系统」
    static func preferences(from data: Data?) -> AppearancePreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data),
              let mode = AppearanceMode(rawValue: snapshot.mode) else {
            return AppearancePreferences()
        }
        return AppearancePreferences(mode: mode)
    }
}

/// 运行时读写入口：写持久化 + 模式真正变化时发本地通知（设置窗在 ui-helper，主进程与其它 helper
/// 分别靠 UIHelper 事件 / helper 命令同步；系统自动切换深浅色走 `AppearanceSync` 的系统通知监听）。
enum AppearanceSetting {
    static let didChangeNotification = Notification.Name("tShot.appearanceDidChange")

    /// 当前选择的外观模式（默认跟随系统）
    static var mode: AppearanceMode {
        get { AppearancePreferencesStore.load().mode }
        set {
            let old = AppearancePreferencesStore.load().mode
            AppearancePreferencesStore.save(AppearancePreferences(mode: newValue))
            if old != newValue {
                NotificationCenter.default.post(name: didChangeNotification, object: nil)
            }
        }
    }
}

/// 深 / 浅解析（纯函数，可单测）
enum AppearanceResolver {
    /// 指定模式 + 系统当前是否深色 → 生效是否深色
    static func isDark(mode: AppearanceMode, systemIsDark: Bool) -> Bool {
        switch mode {
        case .light: return false
        case .dark: return true
        case .system: return systemIsDark
        }
    }

    /// 无 NSApp 进程（如 `--longcap-helper`）读系统深浅：`AppleInterfaceStyle == Dark`
    static func systemIsDark(interfaceStyle: String?) -> Bool {
        interfaceStyle?.caseInsensitiveCompare("Dark") == .orderedSame
    }

    /// NSAppearance → 深浅（`bestMatch` 在 darkAqua / aqua 之间挑最接近的）
    static func isDark(appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// 当前生效深浅：强制模式直接决定；跟随系统时优先用进程里 NSApp 的 effectiveAppearance，
    /// 没有 NSApp / 取不到时用 AppleInterfaceStyle 兜底（无 NSApp 的 helper 也能算出深浅）
    static func effectiveIsDark(mode: AppearanceMode,
                                appEffectiveAppearance: NSAppearance?,
                                interfaceStyle: String?) -> Bool {
        switch mode {
        case .light: return false
        case .dark: return true
        case .system:
            if let appEffectiveAppearance {
                return isDark(appearance: appEffectiveAppearance)
            }
            return systemIsDark(interfaceStyle: interfaceStyle)
        }
    }
}
