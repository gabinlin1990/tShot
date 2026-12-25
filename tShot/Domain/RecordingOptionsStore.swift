import Foundation

/// 录屏选项持久化：设置窗口读写，`RecordingFlowController` 每次开始录制时读取。
/// 存 UserDefaults 的**版本化 JSON 快照**（带 version 字段）：缺失 / 损坏 / 版本不识别 / 字段越界
/// 一律逐项回退默认（不崩）；老版本写的裸 key 仍能读出来（迁移兜底）。
enum RecordingOptionsStore {
    /// 版本化快照 key
    static let persistenceKey = "tShot.recording.options.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    /// 老版本用的裸 key（只读，用于迁移）
    enum LegacyKey {
        static let frameRate = "tShot.recording.frameRate"
        static let showsCursor = "tShot.recording.showsCursor"
        static let quality = "tShot.recording.quality"
        static let countdownSeconds = "tShot.recording.countdownSeconds"
        static let capturesSystemAudio = "tShot.recording.capturesSystemAudio"
        static let capturesMicrophone = "tShot.recording.capturesMicrophone"
        static let all = [frameRate, showsCursor, quality, countdownSeconds, capturesSystemAudio, capturesMicrophone]
    }

    /// 设置窗口「帧率」下拉里可选的档位（UI 演示默认 15 fps 足够、体积小）
    static let selectableFrameRates = [10, 15, 24, 30, 60]
    /// 设置窗口「倒计时」下拉里可选的秒数（0 = 不用倒计时）
    static let selectableCountdowns = [0, 3, 5]
    /// 倒计时允许的最大秒数（脏数据夹到这里）
    static let maxCountdownSeconds = 60

    /// 快照内容（version = 1）
    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = RecordingOptionsStore.currentSnapshotVersion
        var version: Int
        var frameRate: Int
        var showsCursor: Bool
        var quality: String
        var countdownSeconds: Int
        var capturesSystemAudio: Bool
        var capturesMicrophone: Bool?
        /// 以下为后加的可选字段：老快照缺失时按默认值处理
        var microphoneDeviceID: String?
        var liveAnnotation: Bool?
        var displaysKeystrokes: Bool?
        var showsCamera: Bool?
    }

    // MARK: - 读写

    static func load(defaults: UserDefaults = .standard) -> RecordingOptions {
        if let data = defaults.data(forKey: persistenceKey), let options = options(fromSnapshot: data) {
            return options
        }
        return migratedLegacyOptions(defaults: defaults)
    }

    static func save(_ options: RecordingOptions, defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.save(snapshot(options), to: defaults, key: persistenceKey)
        // 老 key 已迁进快照：清掉免得两份打架
        for key in LegacyKey.all { defaults.removeObject(forKey: key) }
    }

    /// 清掉持久化（回到默认选项）
    static func clearPersistence(defaults: UserDefaults = .standard) {
        VersionedSnapshotStore.clear(in: defaults, key: persistenceKey)
        for key in LegacyKey.all { defaults.removeObject(forKey: key) }
    }

    /// 兼容旧调用名（等价 `load(defaults:)`）
    static func load(from defaults: UserDefaults) -> RecordingOptions {
        load(defaults: defaults)
    }

    /// 兼容旧调用名（等价 `save(_:defaults:)`）
    static func save(_ options: RecordingOptions, to defaults: UserDefaults) {
        save(options, defaults: defaults)
    }

    // MARK: - 快照解析（纯逻辑，可单测）

    private static func snapshot(_ options: RecordingOptions) -> Snapshot {
        Snapshot(
            version: currentSnapshotVersion,
            frameRate: options.frameRate,
            showsCursor: options.showsCursor,
            quality: options.quality.rawValue,
            countdownSeconds: options.countdownSeconds,
            capturesSystemAudio: options.capturesSystemAudio,
            capturesMicrophone: options.capturesMicrophone,
            microphoneDeviceID: options.microphoneDeviceID,
            liveAnnotation: options.liveAnnotation,
            displaysKeystrokes: options.displaysKeystrokes,
            showsCamera: options.showsCamera
        )
    }

    static func snapshotData(_ options: RecordingOptions) -> Data? {
        VersionedSnapshotStore.encode(snapshot(options))
    }

    /// 解析快照 Data：非 JSON / 版本不认 → nil（调用方回退）；单个字段不认只丢那个字段
    static func options(fromSnapshot data: Data) -> RecordingOptions? {
        guard let snapshot = VersionedSnapshotStore.decode(Snapshot.self, from: data) else {
            return nil
        }
        return normalized(RecordingOptions(
            frameRate: snapshot.frameRate,
            showsCursor: snapshot.showsCursor,
            capturesSystemAudio: snapshot.capturesSystemAudio,
            capturesMicrophone: snapshot.capturesMicrophone ?? RecordingOptions.default.capturesMicrophone,
            quality: RecordingQuality(rawValue: snapshot.quality) ?? RecordingOptions.default.quality,
            countdownSeconds: snapshot.countdownSeconds,
            microphoneDeviceID: snapshot.microphoneDeviceID,
            liveAnnotation: snapshot.liveAnnotation ?? RecordingOptions.default.liveAnnotation,
            displaysKeystrokes: snapshot.displaysKeystrokes ?? RecordingOptions.default.displaysKeystrokes,
            showsCamera: snapshot.showsCamera ?? RecordingOptions.default.showsCamera
        ))
    }

    /// 越界值夹回合法范围（帧率 1...60、倒计时 0...60）
    static func normalized(_ options: RecordingOptions) -> RecordingOptions {
        var result = options
        result.frameRate = RecordingGeometry.normalizedFrameRate(options.frameRate)
        result.countdownSeconds = min(max(options.countdownSeconds, 0), maxCountdownSeconds)
        return result
    }

    /// 老版本裸 key 迁移：读得出来就用，认不出的字段用默认
    static func migratedLegacyOptions(defaults: UserDefaults = .standard) -> RecordingOptions {
        var options = RecordingOptions.default
        guard LegacyKey.all.contains(where: { defaults.object(forKey: $0) != nil }) else {
            return options
        }
        if defaults.object(forKey: LegacyKey.frameRate) != nil {
            options.frameRate = RecordingGeometry.normalizedFrameRate(defaults.integer(forKey: LegacyKey.frameRate))
        }
        if defaults.object(forKey: LegacyKey.showsCursor) != nil {
            options.showsCursor = defaults.bool(forKey: LegacyKey.showsCursor)
        }
        if let rawQuality = defaults.string(forKey: LegacyKey.quality),
           let quality = RecordingQuality(rawValue: rawQuality) {
            options.quality = quality
        }
        if defaults.object(forKey: LegacyKey.countdownSeconds) != nil {
            options.countdownSeconds = min(max(defaults.integer(forKey: LegacyKey.countdownSeconds), 0), maxCountdownSeconds)
        }
        if defaults.object(forKey: LegacyKey.capturesSystemAudio) != nil {
            options.capturesSystemAudio = defaults.bool(forKey: LegacyKey.capturesSystemAudio)
        }
        if defaults.object(forKey: LegacyKey.capturesMicrophone) != nil {
            options.capturesMicrophone = defaults.bool(forKey: LegacyKey.capturesMicrophone)
        }
        return options
    }
}
