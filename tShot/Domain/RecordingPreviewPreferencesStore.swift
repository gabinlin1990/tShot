import Foundation

/// 录屏预览窗偏好。
struct RecordingPreviewPreferences: Equatable, Sendable {
    /// 打开录屏预览窗时自动开始播放（默认关：先停在第一帧，点「播放」/ 空格再播）
    var autoPlay: Bool = false
}

/// 录屏预览偏好的唯一持久化入口（版本化 JSON 快照）。
/// 缺失 / 损坏 / 未知版本一律回退默认值（默认不自动播放）。
enum RecordingPreviewPreferencesStore {
    /// 默认 UserDefaults 键
    static let persistenceKey = "tShot.recordingPreview.preferences.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = RecordingPreviewPreferencesStore.currentSnapshotVersion
        var version: Int
        var autoPlay: Bool
    }

    // MARK: - 读 / 写

    static func load(defaults: UserDefaults = .standard,
                     key: String = RecordingPreviewPreferencesStore.persistenceKey) -> RecordingPreviewPreferences {
        preferences(from: defaults.data(forKey: key))
    }

    static func save(_ preferences: RecordingPreviewPreferences,
                     defaults: UserDefaults = .standard,
                     key: String = RecordingPreviewPreferencesStore.persistenceKey) {
        let snapshot = Snapshot(version: currentSnapshotVersion, autoPlay: preferences.autoPlay)
        VersionedSnapshotStore.save(snapshot, to: defaults, key: key)
    }

    // MARK: - 纯编解码（可单测）

    static func preferences(from data: Data?) -> RecordingPreviewPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return RecordingPreviewPreferences()
        }
        return RecordingPreviewPreferences(autoPlay: snapshot.autoPlay)
    }
}
