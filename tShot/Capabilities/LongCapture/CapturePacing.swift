import Foundation

/// 长截图抓帧节奏（纯逻辑，可单测）：决定两次抓帧之间等多久。
///
/// 为什么不固定一个间隔：
/// - 「滚太快没拼上」的根因是两次抓帧之间页面滚过头（相邻两帧不再重叠），间隔越短越不容易发生；
/// - 但一直用最短间隔空转很费电（画面根本没动的时候没意义）。
///
/// 所以按上一帧的结果自适应：
/// - 拼不上（.failed）→ 加密采样，往 `fastest` 收；
/// - 正常拼上（.appended / .started）→ 回到 `normal`；
/// - 画面没动（.ignored）连续几次 → 放慢到 `slowest`；
/// - 到长度上限（.limitReached）→ 直接放慢，没必要再密采。
struct CapturePacer: Equatable, Sendable {
    /// 最快间隔（≈30fps 上限）
    static let fastest: TimeInterval = 0.033
    /// 常态间隔（比原来的 90ms 快一倍，滚一屏的滚动量更容易被切成一串短位移）
    static let normal: TimeInterval = 0.045
    /// 最慢间隔（画面长时间没动时用）
    static let slowest: TimeInterval = 0.12
    /// 画面连续没动几次后开始放慢
    static let idleThreshold = 3
    /// 目标位移占帧长的比例：每采一帧内容最好移动约 1/4 帧长（留 3/4 重叠找分界点）。
    /// 「中庸」就是这个意思：太密（每帧只动一点）白耗电，太疏（重叠太少）一帧就会拼不上
    static let targetShiftFraction: Double = 0.25

    /// 当前间隔（秒），始终在 `fastest...slowest` 之间
    private(set) var interval: TimeInterval
    /// 连续「画面没动」的次数
    private(set) var idleStreak = 0
    /// 连续拼不上的次数
    private(set) var failStreak = 0

    init(interval: TimeInterval = CapturePacer.normal) {
        self.interval = CapturePacer.clamp(interval)
    }

    /// 按这一帧的结果更新间隔，返回下一次抓帧前该睡多久
    @discardableResult
    mutating func adapt(to result: LongCaptureSession.FrameResult) -> TimeInterval {
        switch result {
        case .failed:
            failStreak += 1
            idleStreak = 0
            interval = Self.clamp(interval * 0.6)
        case .appended, .started:
            failStreak = 0
            idleStreak = 0
            interval = Self.normal
        case .ignored:
            idleStreak += 1
            if idleStreak >= Self.idleThreshold {
                interval = Self.clamp(interval * 1.3)
            }
        case .limitReached:
            idleStreak = 0
            failStreak = 0
            interval = Self.slowest
        }
        return interval
    }

    /// 间隔夹在 fastest...slowest
    static func clamp(_ value: TimeInterval) -> TimeInterval {
        min(max(value, fastest), slowest)
    }

    /// 下一轮真正该睡多久：抓帧节奏给的是「两次抓帧起点之间」的目标周期，
    /// 抓屏 + 转像素 + 配准已经花掉 `workElapsed`，睡眠只补剩余部分。
    /// 开销已经超过目标时返回 0（立刻抓下一帧），别把目标周期变成「目标 + 开销」。
    static func remainingDelay(target: TimeInterval, workElapsed: TimeInterval) -> TimeInterval {
        max(0, target - max(0, workElapsed))
    }

    /// 用「快速对比出来的位移比例」+ 距上一帧过了多久，算下一次的采样间隔（中庸的那一档）。
    /// 位移比例 = 这一帧内容移动的线数 / 帧长 → 速度 = 比例 / elapsed
    /// → 想让每帧移动 targetShiftFraction 帧长 → 间隔 = elapsed * targetShiftFraction / 比例
    /// - Returns: nil = 位移太小（没有速度可算），调用方按「没动」处理（放慢）
    static func interval(forShiftFraction fraction: Double, elapsed: TimeInterval) -> TimeInterval? {
        guard elapsed > 0, fraction >= 0.01 else { return nil }
        return clamp(elapsed * targetShiftFraction / fraction)
    }

    /// 按实测速度更新当前间隔（滚动中每帧调用）
    /// - Returns: 下一次抓帧前该睡多久；位移太小时保持当前间隔
    @discardableResult
    mutating func adapt(toShiftFraction fraction: Double, elapsed: TimeInterval) -> TimeInterval {
        guard let next = Self.interval(forShiftFraction: fraction, elapsed: elapsed) else {
            return interval
        }
        failStreak = 0
        idleStreak = 0
        interval = next
        return interval
    }
}
