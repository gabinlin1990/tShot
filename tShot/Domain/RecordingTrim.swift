import CoreGraphics
import Foundation

/// 保留段的边界把手：第 `segment` 段的起点或终点。
/// `.start` / `.end` 是单段裁剪（第 0 段）的简写，旧调用继续可用。
struct RecordingTrimHandle: Equatable, Hashable, Sendable {
    enum Edge: Equatable, Hashable, Sendable {
        case start
        case end
    }

    /// 第几段保留区间（从 0 开始）
    var segment: Int
    /// 这段的哪一端
    var edge: Edge

    init(segment: Int = 0, edge: Edge) {
        self.segment = max(0, segment)
        self.edge = edge
    }

    static let start = RecordingTrimHandle(segment: 0, edge: .start)
    static let end = RecordingTrimHandle(segment: 0, edge: .end)
}

/// 一段要保留的区间 `[start, end)`（秒）
struct RecordingTrimSegment: Codable, Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval

    init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = end
    }

    /// 这段保留多长（倒置或零长度按 0）
    var duration: TimeInterval { max(0, end - start) }
}

/// 录屏后期裁剪：要保留的各段原片区间（按时间升序、互不重叠、每段不短于最短时长）。
///
/// 单段就是传统的「保留中段、去头去尾」；多段可剪掉中间几段，导出时按顺序拼接成一条。
/// 纯逻辑（不碰 AVFoundation / ImageIO）：只描述区间、夹取、拆分 / 删除、换算与拖动结果；
/// 真正按区间改写文件在 `Capabilities/Recording/RecordingTrimmer`。
struct RecordingTrim: Equatable, Sendable, Codable {
    /// 要保留的各段（至少一段；两段端点相邻 = 切口还没拉开，仍算两段）
    var segments: [RecordingTrimSegment]

    /// 最短可保留时长（秒）：再短就不成片段（MP4 至少要装下一帧关键帧，GIF 至少一帧），
    /// 同时给裁剪条每个把手留最小间距
    static let minimumDuration: TimeInterval = 0.5
    /// 判定「等于全程」/「落在边界上」的容差（秒）：区间按 0.1 秒显示，误差小于 1 毫秒就算贴边
    static let tolerance: TimeInterval = 0.001
    /// 预览播放到段尾 / 空隙后跳转的判定容差（秒）
    static let playbackTolerance: TimeInterval = 0.02

    init(segments: [RecordingTrimSegment]) {
        self.segments = segments.isEmpty ? [RecordingTrimSegment(start: 0, end: 0)] : segments
    }

    init(start: TimeInterval, end: TimeInterval) {
        self.segments = [RecordingTrimSegment(start: start, end: end)]
    }

    /// 第一段起点（秒；0 = 原片开头）。单段时就是传统「裁剪起点」
    var start: TimeInterval { segments.first?.start ?? 0 }
    /// 最后一段终点（秒；等于原片时长 = 一直保留到结尾）。单段时就是传统「裁剪终点」
    var end: TimeInterval { segments.last?.end ?? 0 }

    /// 保留段数
    var segmentCount: Int { segments.count }

    /// 全程（不裁剪）：`0 ... duration`
    static func full(duration: TimeInterval) -> RecordingTrim {
        RecordingTrim(start: 0, end: max(0, duration))
    }

    /// 裁剪后的总时长（各保留段时长之和，秒）；多段 = 拼接后的成片时长
    var duration: TimeInterval {
        segments.reduce(0) { $0 + max(0, $1.end - $1.start) }
    }

    /// 是否等于全程（= 没裁掉任何内容）。调用方据此跳过导出、完全走原流程。
    func isFull(duration totalDuration: TimeInterval) -> Bool {
        let total = max(0, totalDuration)
        guard start <= Self.tolerance, end >= total - Self.tolerance else { return false }
        return duration >= total - Self.tolerance
    }

    /// 这段录屏有没有裁剪余地：不足两倍最短时长时，裁了也不剩东西
    static func isTrimmable(duration totalDuration: TimeInterval) -> Bool {
        totalDuration >= minimumDuration * 2
    }

    /// 区间夹到 `[0, totalDuration]`，并保证每段不短于最短时长；
    /// 原片本身比最短时长还短时退化成全程（= 不裁剪）
    func clamped(to totalDuration: TimeInterval) -> RecordingTrim {
        let total = max(0, totalDuration)
        guard total > Self.minimumDuration else { return .full(duration: total) }

        // 单段：保持原来的夹取规则（先交换倒置端点，再补足最短时长）
        if segments.count == 1 {
            var lower = min(max(segments[0].start, 0), total)
            var upper = min(max(segments[0].end, 0), total)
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

        // 多段：逐段夹进片内、丢掉空段、按时间排序、合并重叠（相邻两段保留，切开但还没拉开）
        var cleaned: [RecordingTrimSegment] = []
        for segment in segments {
            var lower = min(max(segment.start, 0), total)
            var upper = min(max(segment.end, 0), total)
            if upper < lower { swap(&lower, &upper) }
            guard upper - lower > Self.tolerance else { continue }
            cleaned.append(RecordingTrimSegment(start: lower, end: upper))
        }
        guard !cleaned.isEmpty else { return .full(duration: total) }
        cleaned.sort { $0.start < $1.start }
        var merged: [RecordingTrimSegment] = []
        for segment in cleaned {
            if let last = merged.last, segment.start < last.end - Self.tolerance {
                merged[merged.count - 1].end = max(last.end, segment.end)
            } else {
                merged.append(segment)
            }
        }

        // 每段至少最短时长：优先往后扩，顶到片尾再整体前移
        var adjusted: [RecordingTrimSegment] = []
        var previousEnd: TimeInterval = 0
        for index in merged.indices {
            var segment = merged[index]
            if segment.start < previousEnd { segment.start = previousEnd }
            if segment.end - segment.start < Self.minimumDuration {
                segment.end = min(total, segment.start + Self.minimumDuration)
                if segment.end - segment.start < Self.minimumDuration {
                    segment.start = max(0, segment.end - Self.minimumDuration)
                }
            }
            guard segment.end - segment.start > Self.tolerance else { continue }
            adjusted.append(segment)
            previousEnd = segment.end
        }
        guard !adjusted.isEmpty else { return .full(duration: total) }

        // 前移可能和上一段重叠：再合并一次重叠
        var final: [RecordingTrimSegment] = []
        for segment in adjusted {
            if let last = final.last, segment.start < last.end - Self.tolerance {
                final[final.count - 1].end = max(last.end, segment.end)
            } else {
                final.append(segment)
            }
        }
        return RecordingTrim(segments: final.isEmpty ? [RecordingTrimSegment(start: 0, end: total)] : final)
    }

    /// 区间是否合法：每段落在 `[0, totalDuration]` 内、不短于最短时长，且按时间升序互不重叠
    func isValid(totalDuration: TimeInterval) -> Bool {
        let total = max(0, totalDuration)
        guard !segments.isEmpty else { return false }
        var previousEnd = -Self.tolerance
        for segment in segments {
            guard segment.start >= -Self.tolerance,
                  segment.end <= total + Self.tolerance,
                  segment.end - segment.start >= Self.minimumDuration - Self.tolerance,
                  segment.start >= previousEnd - Self.tolerance else { return false }
            previousEnd = segment.end
        }
        return true
    }

    // MARK: - 把手

    /// 把手对应的时间（段下标越界时夹到首 / 末段）
    func time(for handle: RecordingTrimHandle) -> TimeInterval {
        guard !segments.isEmpty else { return 0 }
        let index = min(max(handle.segment, 0), segments.count - 1)
        return handle.edge == .start ? segments[index].start : segments[index].end
    }

    /// 把某个把手拖到裁剪条上的 `fraction`（0...1）位置后的新区间。
    /// 每段至少保留最短时长；把手拖不过相邻段：拖起点最左到上一段终点，拖终点最右到下一段起点
    func dragging(_ handle: RecordingTrimHandle, toFraction fraction: Double, totalDuration: TimeInterval) -> RecordingTrim {
        let total = max(0, totalDuration)
        guard Self.isTrimmable(duration: total) else { return .full(duration: total) }
        let time = min(max(fraction, 0), 1) * total
        return moving(handle, to: time, totalDuration: total)
    }

    /// 用键盘 / VoiceOver 把某个把手挪动 `delta` 秒（夹在 [0, total] 且保持最短时长、不越过相邻段）
    func nudging(_ handle: RecordingTrimHandle, by delta: TimeInterval, totalDuration: TimeInterval) -> RecordingTrim {
        let total = max(0, totalDuration)
        guard Self.isTrimmable(duration: total) else { return .full(duration: total) }
        guard delta != 0 else { return clamped(to: total) }
        // 单段沿用旧规则：直接按原端点微调，再整体夹取（输入本身短于最短时长时也先按原端点算）
        if segments.count == 1 {
            switch handle.edge {
            case .start:
                let upper = min(max(segments[0].end - Self.minimumDuration, 0), total)
                let newStart = min(max(segments[0].start + delta, 0), upper)
                return RecordingTrim(start: newStart, end: segments[0].end).clamped(to: total)
            case .end:
                let lower = min(max(segments[0].start + Self.minimumDuration, 0), total)
                let newEnd = min(max(segments[0].end + delta, lower), total)
                return RecordingTrim(start: segments[0].start, end: newEnd).clamped(to: total)
            }
        }
        // 多段：按段内约束夹取，不越过相邻段
        var current = segments
        let index = min(max(handle.segment, 0), current.count - 1)
        switch handle.edge {
        case .start:
            let lower = index == 0 ? 0 : current[index - 1].end
            let upper = max(lower, current[index].end - Self.minimumDuration)
            current[index].start = min(max(current[index].start + delta, lower), upper)
        case .end:
            let upper = index == current.count - 1 ? total : current[index + 1].start
            let lower = min(upper, current[index].start + Self.minimumDuration)
            current[index].end = min(max(current[index].end + delta, lower), upper)
        }
        return RecordingTrim(segments: current).clamped(to: total)
    }

    /// 把把手挪到 `time`（秒）并夹进合法范围
    private func moving(_ handle: RecordingTrimHandle, to time: TimeInterval, totalDuration total: TimeInterval) -> RecordingTrim {
        let base = clamped(to: total)
        var current = base.segments
        guard !current.isEmpty else { return .full(duration: total) }
        let index = min(max(handle.segment, 0), current.count - 1)
        switch handle.edge {
        case .start:
            let lower = index == 0 ? 0 : current[index - 1].end
            let upper = max(lower, current[index].end - Self.minimumDuration)
            current[index].start = min(max(time, lower), upper)
        case .end:
            let upper = index == current.count - 1 ? total : current[index + 1].start
            let lower = min(upper, current[index].start + Self.minimumDuration)
            current[index].end = min(max(time, lower), upper)
        }
        return RecordingTrim(segments: current).clamped(to: total)
    }

    /// 某个时间点在裁剪条上的位置（0...1），给把手定位用
    func fraction(of time: TimeInterval, totalDuration: TimeInterval) -> Double {
        guard totalDuration > 0 else { return 0 }
        return min(max(time / totalDuration, 0), 1)
    }

    /// 键盘 / VoiceOver 每次微调把手的步长（秒）：普通 0.1 秒（与显示精度一致），按住 Shift 1 秒
    static let nudgeStep: TimeInterval = 0.1
    static let coarseNudgeStep: TimeInterval = 1.0

    // MARK: - 多段编辑（分割 / 剪掉一段）

    /// `time` 落在哪一段保留区间（落在两段交界处算后一段；空隙里返回 nil）
    func segmentIndex(containing time: TimeInterval, tolerance: TimeInterval = RecordingTrim.tolerance) -> Int? {
        if let index = segments.lastIndex(where: { time >= $0.start - tolerance && time < $0.end - tolerance }) {
            return index
        }
        return segments.lastIndex(where: { time >= $0.start - tolerance && time <= $0.end + tolerance })
    }

    /// 在 `time` 处把所在保留段切成两段（两边都保留，只是多出一个切口）；
    /// 切点离该段任一端不足最短时长、或落在空隙里时返回 nil
    func splitting(at time: TimeInterval, totalDuration: TimeInterval) -> RecordingTrim? {
        let total = max(0, totalDuration)
        guard Self.isTrimmable(duration: total) else { return nil }
        let base = clamped(to: total)
        guard let index = base.segments.firstIndex(where: {
            time >= $0.start + Self.minimumDuration - Self.tolerance
                && time <= $0.end - Self.minimumDuration + Self.tolerance
        }) else { return nil }
        let segment = base.segments[index]
        let left = RecordingTrimSegment(start: segment.start, end: time)
        let right = RecordingTrimSegment(start: time, end: segment.end)
        guard left.duration >= Self.minimumDuration - Self.tolerance,
              right.duration >= Self.minimumDuration - Self.tolerance else { return nil }
        var updated = base.segments
        updated.replaceSubrange(index...index, with: [left, right])
        return RecordingTrim(segments: updated)
    }

    /// 剪掉第 `index` 段（只剩一段时不能删，返回 nil）
    func removingSegment(at index: Int) -> RecordingTrim? {
        guard segments.count > 1, segments.indices.contains(index) else { return nil }
        var remaining = segments
        remaining.remove(at: index)
        return RecordingTrim(segments: remaining)
    }

    /// 剪掉 `time` 所在的保留段（只剩一段 / 落在空隙里返回 nil）
    func removingSegment(containing time: TimeInterval, totalDuration: TimeInterval) -> RecordingTrim? {
        let base = clamped(to: totalDuration)
        guard let index = base.segmentIndex(containing: time) else { return nil }
        return base.removingSegment(at: index)
    }

    // MARK: - 预览播放

    /// 播放时的时间校正：若 `time` 已落到剪掉的空隙里、或已经播到某段保留段的末尾，
    /// 返回应该跳去的时间（下一段开头；播完最后一段则回到第一段开头循环）；
    /// 仍在保留段中间（或全程未裁剪）返回 nil，继续播即可。
    func playbackJump(from time: TimeInterval, totalDuration: TimeInterval) -> TimeInterval? {
        let total = max(0, totalDuration)
        let base = clamped(to: total)
        guard !base.isFull(duration: total) else { return nil }
        guard !base.segments.isEmpty else { return nil }
        for segment in base.segments where time < segment.end - Self.playbackTolerance {
            if time < segment.start - Self.playbackTolerance {
                return segment.start
            }
            return nil
        }
        return base.segments.first?.start
    }

    /// 点裁剪条跳转用：把任意时间点夹到最近的保留位置（段内留出 0.05 秒不贴段尾）
    func nearestKeptTime(to time: TimeInterval, totalDuration: TimeInterval) -> TimeInterval {
        let total = max(0, totalDuration)
        let base = clamped(to: total)
        guard let first = base.segments.first, let last = base.segments.last else { return 0 }
        if time < first.start { return first.start }
        for (index, segment) in base.segments.enumerated() {
            if time >= segment.start && time <= segment.end {
                return min(max(time, segment.start), max(segment.start, segment.end - 0.05))
            }
            if time < segment.start, index > 0 {
                let previous = base.segments[index - 1]
                if time - previous.end < segment.start - time {
                    return max(previous.start, previous.end - 0.05)
                }
                return segment.start
            }
        }
        return max(last.start, last.end - 0.05)
    }

    /// `time` 所在（或其后最近）保留段的结束时间；已经播过最后一段则返回 nil
    func keptEnd(for time: TimeInterval) -> TimeInterval? {
        for segment in segments where time < segment.end {
            return segment.end
        }
        return nil
    }

    // MARK: - 换算与文案

    /// 按裁剪区间换算新时长对应的帧数（按原帧数等比，至少 1 帧、不超过原帧数）
    func estimatedFrameCount(totalFrames: Int, totalDuration: TimeInterval) -> Int {
        guard totalFrames > 0, totalDuration > 0 else { return max(0, totalFrames) }
        let scaled = (Double(totalFrames) * duration / totalDuration).rounded()
        return max(1, min(totalFrames, Int(scaled)))
    }

    /// 单点时间显示：`mm:ss.s`（十分之一秒；裁剪精度就取到 0.1 秒，和把手的拖动粒度一致）
    static func formatTime(_ seconds: TimeInterval) -> String {
        let tenths = Int(max(0, seconds) * 10)
        let minutes = tenths / 600
        let rest = tenths % 600
        return String(format: "%02d:%02d.%d", minutes, rest / 10, rest % 10)
    }

    /// 当前区间文案：单段 `00:00.0 / 00:03.5`（起点 / 终点）；
    /// 多段用 `00:00.5–00:02.0 / 00:04.0–00:06.0` 依次列出各段
    func rangeText() -> String {
        if segments.count == 1 {
            return "\(Self.formatTime(segments[0].start)) / \(Self.formatTime(segments[0].end))"
        }
        return segments
            .map { "\(Self.formatTime($0.start))–\(Self.formatTime($0.end))" }
            .joined(separator: " / ")
    }

    /// 保留时长文案：`保留 3.5 秒` / `3.5s kept`（多段 = 各段合计）
    var durationText: String {
        let seconds = String(format: "%.1f", duration)
        return L10n.t("保留 %@ 秒", "%@s kept", String(describing: (seconds)))
    }
}

// MARK: - Codable（录屏 helper 协议：预览保存事件带回裁剪区间）

extension RecordingTrim {
    private enum CodingKeys: String, CodingKey {
        case segments
    }

    /// 解码也走 `init(segments:)`：空数组 / 缺段回退成单段占位（不让坏载荷破坏「至少一段」的不变量）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(segments: try container.decode([RecordingTrimSegment].self, forKey: .segments))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(segments, forKey: .segments)
    }
}

/// 裁剪条几何（绘制 / 鼠标命中 / 键盘焦点 / 无障碍元素共用这一份，不会对不上）
enum RecordingTrimLayout {
    static let handleWidth: CGFloat = 11
    static let trackHeight: CGFloat = 5
    /// 下面 18pt 是轨道和把手，上面 18pt 留给拖动/悬停时的时间气泡
    static let trackAreaHeight: CGFloat = 18
    static let bubbleHeight: CGFloat = 15

    /// 某个 0...1 位置在轨道上的 x（视图坐标）
    static func handleCenterX(fraction: Double, width: CGFloat) -> CGFloat {
        let usable = max(0, width - handleWidth)
        let clamped = min(max(fraction, 0), 1)
        return handleWidth / 2 + usable * CGFloat(clamped)
    }

    /// 把手命中 / 无障碍元素矩形
    static func handleRect(handle: RecordingTrimHandle, trim: RecordingTrim,
                           duration: TimeInterval, in bounds: CGRect) -> CGRect {
        let time = trim.time(for: handle)
        let fraction = trim.fraction(of: time, totalDuration: duration)
        let centerX = handleCenterX(fraction: fraction, width: bounds.width)
        return CGRect(x: bounds.minX + centerX - handleWidth / 2,
                      y: bounds.minY,
                      width: handleWidth,
                      height: trackAreaHeight)
    }
}
