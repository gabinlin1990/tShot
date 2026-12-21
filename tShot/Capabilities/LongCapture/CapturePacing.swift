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
}
