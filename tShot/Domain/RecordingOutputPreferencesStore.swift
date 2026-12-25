import Foundation

/// 录屏输出偏好：默认保存行为 / 默认保存目录（标题 + security-scoped bookmark）/ 视频格式 / 动图采样率。
struct RecordingOutputPreferences: Equatable {
    /// 默认保存行为（默认沿用旧行为：弹预览 + 保存面板选路径）
    var saveBehavior: RecordingSaveBehavior = .chooseSaveLocation
    /// 默认保存目录路径（展示 / 兜底用）；nil / 空串 = 用默认目录
    var directoryPath: String?
    /// 默认保存目录的 security-scoped bookmark（App Sandbox 下重启后仍能读写）
    var directoryBookmark: Data?
    /// 视频输出格式（默认 mp4；可选 hevc / gif / heics）
    var videoFormat: VideoFormat = .mp4
    /// 动图采样率（每秒采样帧数；GIF 1...30 默认 15，HEIC 动图 1...10；MP4 / HEVC 不使用）
    var gifSampleRate: Int = RecordingGeometry.defaultGIFSampleRate

    static let `default` = RecordingOutputPreferences()

    /// 诊断信息里的格式摘要：MP4 (H.264) / GIF 15 fps / HEIC 动图 10 fps
    var formatSummary: String {
        if videoFormat.supportsSamplingRate {
            return "\(videoFormat.displayName) \(RecordingGeometry.normalizedSampleRate(gifSampleRate, format: videoFormat)) fps"
        }
        return videoFormat.displayName
    }
}

/// 录屏输出偏好持久化：版本化 JSON 快照，缺失 / 损坏 / 未知版本 / 字段非法一律回退默认。
/// 纯 Foundation，可单测。
enum RecordingOutputPreferencesStore {
    static let defaultPersistenceKey = "tShot.recordingOutputPreferences.v1"
    static let currentSnapshotVersion = 1

    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = RecordingOutputPreferencesStore.currentSnapshotVersion
        var version: Int
        var saveBehavior: String
        var directoryPath: String?
        var directoryBookmark: Data?
        var videoFormat: String?
        var gifSampleRate: Int?
    }

    // MARK: - 读 / 写

    static func load(defaults: UserDefaults = .standard,
                     key: String = RecordingOutputPreferencesStore.defaultPersistenceKey) -> RecordingOutputPreferences {
        preferences(from: defaults.data(forKey: key))
    }

    static func save(_ preferences: RecordingOutputPreferences,
                     defaults: UserDefaults = .standard,
                     key: String = RecordingOutputPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.save(snapshot(preferences), to: defaults, key: key)
    }

    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = RecordingOutputPreferencesStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: - 纯编解码（可单测）

    private static func snapshot(_ preferences: RecordingOutputPreferences) -> Snapshot {
        Snapshot(
            version: currentSnapshotVersion,
            saveBehavior: preferences.saveBehavior.rawValue,
            directoryPath: preferences.directoryPath,
            directoryBookmark: preferences.directoryBookmark,
            videoFormat: preferences.videoFormat.rawValue,
            gifSampleRate: RecordingGeometry.normalizedGIFSampleRate(preferences.gifSampleRate)
        )
    }

    static func snapshotData(_ preferences: RecordingOutputPreferences) -> Data? {
        VersionedSnapshotStore.encode(snapshot(preferences))
    }

    static func preferences(from data: Data?) -> RecordingOutputPreferences {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return .default
        }
        var preferences = RecordingOutputPreferences.default
        preferences.saveBehavior = RecordingSaveBehavior(rawValue: snapshot.saveBehavior) ?? .chooseSaveLocation
        preferences.videoFormat = snapshot.videoFormat.flatMap(VideoFormat.init(rawValue:)) ?? .mp4
        if let sampleRate = snapshot.gifSampleRate {
            preferences.gifSampleRate = RecordingGeometry.normalizedGIFSampleRate(sampleRate)
        }
        let path = snapshot.directoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferences.directoryPath = (path?.isEmpty ?? true) ? nil : path
        preferences.directoryBookmark = snapshot.directoryBookmark.flatMap { $0.isEmpty ? nil : $0 }
        return preferences
    }

    // MARK: - 目录（App Sandbox 兼容，复用 OutputPreferencesStore 的 bookmark 工具）

    static func resolvedDirectory(_ preferences: RecordingOutputPreferences,
                                  fileManager: FileManager = .default,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        OutputPreferencesStore.resolvedDirectory(
            path: preferences.directoryPath,
            bookmark: preferences.directoryBookmark,
            fileManager: fileManager,
            environment: environment
        )
    }

    static func displayPath(_ preferences: RecordingOutputPreferences, fileManager: FileManager = .default) -> String {
        resolvedDirectory(preferences, fileManager: fileManager).path
    }

    static func isUsingDefaultDirectory(_ preferences: RecordingOutputPreferences) -> Bool {
        preferences.directoryPath == nil && preferences.directoryBookmark == nil
    }

    /// bookmark 过期时重造一份；没变化 / 无法解析返回 nil（调用方保持原偏好）
    static func refreshedPreferencesIfBookmarkStale(_ preferences: RecordingOutputPreferences) -> RecordingOutputPreferences? {
        guard let refreshed = OutputPreferencesStore.refreshedBookmark(
            path: preferences.directoryPath,
            bookmark: preferences.directoryBookmark
        ) else {
            return nil
        }
        var updated = preferences
        updated.directoryPath = refreshed.path
        updated.directoryBookmark = refreshed.bookmark
        return updated
    }
}
