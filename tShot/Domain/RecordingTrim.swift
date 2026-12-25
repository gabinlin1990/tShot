import Foundation

/// 裁剪条上的两个把手（拖哪个端点在改区间）
enum RecordingTrimHandle {
    case start
    case end
}

/// 录屏后期裁剪区间：保留原片的 `[start, end)` 秒（去掉开头 / 结尾）。
///
/// 纯逻辑（不碰 AVFoundation / ImageIO）：只描述区间、夹取、换算与拖动结果；
/// 真正按区间改写文件在 `Capabilities/Recording/RecordingTrimmer`。
struct RecordingTrim: Equatable, Sendable {
    /// 保留片段起点（秒；0 = 原片开头）
    var start: TimeInterval
    /// 保留片段终点（秒；等于原片时长 = 一直保留到结尾）
    var end: TimeInterval

    /// 最短可保留时长（秒）：再短就不成片段（MP4 至少要装下一帧关键帧，GIF 至少一帧），
    /// 同时给裁剪条两个把手留最小间距
    static let minimumDuration: TimeInterval = 0.5
    /// 判定「等于全程」/「落在边界上」的容差（秒）：区间按 0.1 秒显示，误差小于 1 毫秒就算贴边
    static let tolerance: TimeInterval = 0.001

    init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }

    /// 全程（不裁剪）：`0 ... duration`
    static func full(duration: TimeInterval) -> RecordingTrim {
        RecordingTrim(start: 0, end: max(0, duration))
    }

    /// 裁剪后的时长（秒）
    var duration: TimeInterval { max(0, end - start) }

    /// 是否等于全程（= 没裁剪）。调用方据此跳过导出、完全走原流程。
    func isFull(duration totalDuration: TimeInterval) -> Bool {
        let total = max(0, totalDuration)
        return start <= Self.tolerance && end >= total - Self.tolerance
    }

    /// 这段录屏有没有裁剪余地：不足两倍最短时长时，裁了也不剩东西
    static func isTrimmable(duration totalDuration: TimeInterval) -> Bool {
        totalDuration >= minimumDuration * 2
    }

    /// 区间夹到 `[0, totalDuration]`，并保证不短于最短时长；
    /// 原片本身比最短时长还短时退化成全程（= 不裁剪）
    func clamped(to totalDuration: TimeInterval) -> RecordingTrim {
        let total = max(0, totalDuration)
        guard total > Self.minimumDuration else { return .full(duration: total) }
        var lower = min(max(start, 0), total)
        var upper = min(max(end, 0), total)
        if upper < lower { swap(&lower, &upper) }
        if upper - lower < Self.minimumDuration {
            // 太短：先把终点推后，推不动（到片尾了）再整体前移
            upper = lower + Self.minimumDuration
            if upper > total {
                upper = total
                lower = max(0, total - Self.minimumDuration)
            }
        }
        return RecordingTrim(start: lower, end: upper)
    }

    /// 区间是否合法：落在 `[0, totalDuration]` 内且不短于最短时长
    func isValid(totalDuration: TimeInterval) -> Bool {
        let total = max(0, totalDuration)
        return start >= -Self.tolerance
            && end <= total + Self.tolerance
            && end - start >= Self.minimumDuration - Self.tolerance
    }

    /// 把某个把手拖到裁剪条上的 `fraction`（0...1）位置后的新区间。
    /// 两个把手之间保持最短间距：拖开始不会越过结束，拖结束也不会越过开始。
    func dragging(_ handle: RecordingTrimHandle, toFraction fraction: Double, totalDuration: TimeInterval) -> RecordingTrim {
        let total = max(0, totalDuration)
        guard Self.isTrimmable(duration: total) else { return .full(duration: total) }
        let time = min(max(fraction, 0), 1) * total
        switch handle {
        case .start:
            let limit = min(max(end - Self.minimumDuration, 0), total)
            return RecordingTrim(start: min(time, limit), end: end).clamped(to: total)
        case .end:
            let limit = min(start + Self.minimumDuration, total)
            return RecordingTrim(start: start, end: max(time, limit)).clamped(to: total)
        }
    }

    /// 某个时间点在裁剪条上的位置（0...1），给把手定位用
    func fraction(of time: TimeInterval, totalDuration: TimeInterval) -> Double {
        guard totalDuration > 0 else { return 0 }
        return min(max(time / totalDuration, 0), 1)
    }

    /// 按裁剪区间换算新时长对应的帧数（按原帧数等比，至少 1 帧、不超过原帧数）
    func estimatedFrameCount(totalFrames: Int, totalDuration: TimeInterval) -> Int {
        guard totalFrames > 0, totalDuration > 0 else { return max(0, totalFrames) }
        let scaled = (Double(totalFrames) * duration / totalDuration).rounded()
        return max(1, min(totalFrames, Int(scaled)))
    }

    // MARK: - 文案（纯字符串，可单测）

    /// 单点时间显示：`mm:ss.s`（十分之一秒；裁剪精度就取到 0.1 秒，和把手的拖动粒度一致）
    static func formatTime(_ seconds: TimeInterval) -> String {
        let tenths = Int(max(0, seconds) * 10)
        let minutes = tenths / 600
        let rest = tenths % 600
        return String(format: "%02d:%02d.%d", minutes, rest / 10, rest % 10)
    }

    /// 当前区间文案：`00:00.0 / 00:03.5`（起点 / 终点）
    func rangeText() -> String {
        "\(Self.formatTime(start)) / \(Self.formatTime(end))"
    }

    /// 保留时长文案：`保留 3.5 秒` / `3.5s kept`
    var durationText: String {
        let seconds = String(format: "%.1f", duration)
        return L10n.t("保留 %@ 秒", "%@s kept", String(describing: (seconds)))
    }
}
