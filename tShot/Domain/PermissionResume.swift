import Foundation

/// 权限被挡下后「授权完自动继续」要恢复的操作（纯数据，不依赖 UI / 系统权限）。
/// 截图 / 录屏 / 取色缺「屏幕录制」权限时记下是哪一个入口被挡，授权生效后原样再触发一次。
enum PermissionResumeAction: String, Equatable, Sendable {
    case capture
    case ocr
    case fullScreenCapture
    case windowCapture
    case repeatLastSelection
    case recording
    case fullScreenRecording
    case windowRecording
    case colorPicker
}

/// 「授权后自动继续」偏好（设置 → 通用 → 权限 的开关；默认开启）
struct PermissionResumePreferences: Equatable, Sendable {
    var autoContinueAfterGrant: Bool = true
}

/// 偏好持久化（版本化 JSON 快照）：缺失 / 损坏 / 未知版本一律回退默认（开启）。
enum PermissionResumePreferencesStore {
    /// 默认 UserDefaults 键
    static let persistenceKey = "tShot.permissionResume.preferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = PermissionResumePreferencesStore.currentSnapshotVersion
        var version: Int
        var autoContinueAfterGrant: Bool
    }

    static func load(defaults: UserDefaults = .standard,
                     key: String = PermissionResumePreferencesStore.persistenceKey) -> PermissionResumePreferences {
        preferences(from: defaults.data(forKey: key))
    }

    static func save(_ preferences: PermissionResumePreferences,
                     defaults: UserDefaults = .standard,
                     key: String = PermissionResumePreferencesStore.persistenceKey) {
        let snapshot = Snapshot(version: currentSnapshotVersion,
                                autoContinueAfterGrant: preferences.autoContinueAfterGrant)
        VersionedSnapshotStore.save(snapshot, to: defaults, key: key)
    }

    /// 纯编解码（可单测）：解不出来就当默认值
    static func preferences(from data: Data?) -> PermissionResumePreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return PermissionResumePreferences()
        }
        return PermissionResumePreferences(autoContinueAfterGrant: snapshot.autoContinueAfterGrant)
    }
}

/// 「被权限挡下的操作」等待状态机（纯逻辑，计时与系统通知由调用方驱动）：
/// - `arm`：记下刚才被挡的操作与时间；
/// - `consumeIfGranted`：每次检查权限时调用，已授权且在时限内 → 返回要恢复的操作并清空；
/// - 超时：用户很久之后才去授权，不再突然自动开遮罩，直接丢弃。
struct PermissionResumeState: Equatable {
    /// 等待恢复的操作（nil = 没在等）
    private(set) var pending: PermissionResumeAction?
    /// 何时记下的（超时判断用）
    private(set) var armedAt: Date?

    /// 等待时限（秒）：授权后多久内回来还会自动继续
    static let timeout: TimeInterval = 300

    var hasPending: Bool { pending != nil }

    mutating func arm(_ action: PermissionResumeAction, at now: Date) {
        pending = action
        armedAt = now
    }

    mutating func cancel() {
        pending = nil
        armedAt = nil
    }

    /// 权限检查结果：
    /// - 没在等 → nil；
    /// - 已超时 → 清掉并返回 nil（不管有没有授权都不再自动继续）；
    /// - 还没授权 → 保留等待，返回 nil；
    /// - 已授权且在时限内 → 消费掉并返回要恢复的操作（只返回一次）。
    mutating func consumeIfGranted(granted: Bool, at now: Date) -> PermissionResumeAction? {
        guard let action = pending, let armedAt else { return nil }
        guard now.timeIntervalSince(armedAt) <= Self.timeout else {
            cancel()
            return nil
        }
        guard granted else { return nil }
        cancel()
        return action
    }

    /// 定时检查时清理过期等待；返回 true = 已过期并清掉
    @discardableResult
    mutating func expireIfNeeded(at now: Date) -> Bool {
        guard let armedAt else { return false }
        guard now.timeIntervalSince(armedAt) > Self.timeout else { return false }
        cancel()
        return true
    }
}
