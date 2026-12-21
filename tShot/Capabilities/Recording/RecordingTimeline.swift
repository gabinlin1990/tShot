import Foundation

/// 录制时间轴（纯计算，可单测）：把「源 PTS」换算成「成片 PTS」，把暂停期间的时间从成片里扣掉。
///
/// 背景：`SCStream` 给的时间戳是绝对时间，暂停期间我们丢掉所有帧/音频（不写进文件），
/// 恢复后的第一帧时间戳会比上一帧大一整个暂停时长。如果原样写进 `AVAssetWriter`，
/// 成片里会出现一段「时间空洞」（播放到那里卡住，或者时长把暂停也算进去）。
/// 所以恢复时把累计暂停时长记下来，后面所有帧的时间戳统一往回平移。
struct RecordingTimeline: Equatable, Sendable {
    /// 累计扣掉的暂停时长（秒）
    private(set) var pausedTotal: TimeInterval = 0
    /// 是否正在暂停
    private(set) var isPaused = false
    /// 最近一次真正写进文件的源 PTS（暂停起点）
    private(set) var lastSourcePTS: TimeInterval?
    /// 暂停开始时冻结住的源 PTS
    private var pauseStartPTS: TimeInterval?
    /// 成片里留一帧的位置给「恢复后的第一帧」，保证时间戳连续而不重叠
    var frameInterval: TimeInterval

    init(frameInterval: TimeInterval = 1.0 / Double(RecordingGeometry.defaultFrameRate)) {
        self.frameInterval = frameInterval
    }

    /// 记一帧（或一段音频）的源 PTS：只对真正写进文件的帧调用。
    /// 视频和音频是两条流水线，到达顺序不保证，所以取「写进去的最大 PTS」当最后一帧位置。
    mutating func note(sourcePTS: TimeInterval) {
        guard !isPaused else { return }
        lastSourcePTS = max(lastSourcePTS ?? sourcePTS, sourcePTS)
    }

    /// 开始暂停：把暂停起点冻在当前时间（还没写过任何帧时算不出来，就等恢复时再看）
    mutating func pause() {
        guard !isPaused else { return }
        isPaused = true
        pauseStartPTS = lastSourcePTS
    }

    /// 恢复：`sourcePTS` 是恢复后第一帧（或第一段音频）的源 PTS，用它量出这次暂停了多久。
    /// 扣掉的时长 = 暂停跨度 - 一帧间隔（给恢复后的第一帧留出位置，成片上不出现重复时间戳）。
    mutating func resume(sourcePTS: TimeInterval) {
        guard isPaused else { return }
        isPaused = false
        if let start = pauseStartPTS {
            pausedTotal += max(0, (sourcePTS - start) - frameInterval)
        }
        pauseStartPTS = nil
    }

    /// 源 PTS → 成片 PTS（减去累计暂停时长）
    func outputPTS(for sourcePTS: TimeInterval) -> TimeInterval {
        max(0, sourcePTS - pausedTotal)
    }

    /// 成片时长（秒）：用成片 PTS 算首尾跨度 + 一帧，暂停时长自然被扣掉
    func outputDuration(firstSourcePTS: TimeInterval, lastSourcePTS: TimeInterval,
                        frameCount: Int) -> TimeInterval {
        RecordingGeometry.duration(
            firstPTS: outputPTS(for: firstSourcePTS),
            lastPTS: outputPTS(for: lastSourcePTS),
            frameCount: frameCount,
            frameInterval: frameInterval
        )
    }
}
