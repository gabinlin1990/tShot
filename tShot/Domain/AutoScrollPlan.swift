import CoreGraphics
import Foundation

/// 自动滚动的节奏与步长（纯逻辑，可单测）。
///
/// 为什么不匀速一直滚：
/// - 现有配准靠「相邻两帧找重叠」，一次滚太多 → 两帧没重叠 → 拼不上；
/// - 所以一次只滚一小步（约 1/4 视口高，和 `CapturePacer` 的目标位移对上），
///   连续几步之后停一下（等现有抓帧循环把这一拨位移都拼进画布）再继续；
/// - 会话状态不好（上一帧没拼上 / 出现对齐歧义 / 到最大长度上限）就跟着放慢或停下。
/// 这些判断全在这里，控制器只照着 `AutoScrollPlan.Action` 做（发事件 / 等 / 收工）。
struct AutoScrollPolicy: Equatable, Sendable {
    /// 基准步长（CGEvent 的 `.line` 单位）
    var baseLines: Int32 = 8
    /// 最小步长（连续失败把步长减半时的底线）
    var minLines: Int32 = 2
    /// 最大步长（恢复时的上限）
    var maxLines: Int32 = 24
    /// 连续发几步小步滚动后短暂停顿
    var burstSteps: Int = 4
    /// 一步与下一步之间的间隔（秒）
    var stepInterval: TimeInterval = 0.07
    /// 一轮（`burstSteps` 步）之后的停顿：让配准追上（秒）
    var pauseAfterBurst: TimeInterval = 0.5
    /// 上一帧没拼上时停多久（同时把步长减半）
    var holdAfterFailure: TimeInterval = 0.9
    /// 步长恢复：每完成一轮不失败的滚动，步长加几行
    var recoveryStep: Int32 = 2
    /// 连续拼不上到这个数就自动停止（别再往一个拼不上的页面上怼）
    var failureStopThreshold: Int = 4
    /// 连续多少拍画布高度没再增长就自动停止（页面大概率已经滚到底，再发滚轮只是空转）
    var noProgressStopBeats: Int = 12

    static let `default` = AutoScrollPolicy()

    init() {}

    /// 步长夹在 `minLines...maxLines`
    func clampLines(_ lines: Int32) -> Int32 {
        min(max(lines, minLines), max(maxLines, minLines))
    }

    /// 恢复正常步长时的上限（不超过基准，也不越过最大步长）
    var recoveryCap: Int32 {
        min(max(baseLines, minLines), max(maxLines, minLines))
    }
}

/// 自动滚动自动停下来的原因（UI 侧据此提示用户，文案见 `AccessibilityLabels.autoScrollStopReason`）
enum AutoScrollStopReason: Equatable, Sendable {
    /// 用户又点了一次按钮
    case userRequested
    /// 长截图流程结束（完成 / 保存 / 取消 / 贴图）
    case finished
    /// 到达最大长度上限
    case reachedLimit
    /// 出现对齐歧义（继续滚只会更糟）
    case alignmentRisk
    /// 连续拼不上的次数到了阈值
    case tooManyFailures(Int)
    /// 连续 N 拍画布高度没再增长（页面多半已经滚到底）
    case noProgress(Int)
}

/// 自动滚动的决策状态机（纯逻辑）：喂进当前会话状态，吐出「这一拍发多少 / 等多久 / 收工」。
/// 不碰 CGEvent、不碰计时器、不碰窗口——控制器负责按 `Action` 执行。
struct AutoScrollPlan: Equatable, Sendable {
    /// 每一步要参考的会话状态（控制器从 `LongCaptureSession` 同步过来）
    struct Feedback: Equatable, Sendable {
        /// 连续拼不上的次数
        var consecutiveFailures: Int
        /// 是否已到最大长度上限
        var isAtLimit: Bool
        /// 是否出现过对齐歧义
        var hasAlignmentRisk: Bool
        /// 画布当前高度（像素）；nil = 这一拍拿不到画布尺寸（不参与「无进度」判断）
        var canvasHeight: Int?

        init(consecutiveFailures: Int = 0, isAtLimit: Bool = false,
             hasAlignmentRisk: Bool = false, canvasHeight: Int? = nil) {
            self.consecutiveFailures = consecutiveFailures
            self.isAtLimit = isAtLimit
            self.hasAlignmentRisk = hasAlignmentRisk
            self.canvasHeight = canvasHeight
        }
    }

    /// 这一拍该做什么
    enum Action: Equatable, Sendable {
        /// 发一次向下滚动 `lines` 行，隔 `after` 秒再问下一拍
        case scroll(lines: Int32, after: TimeInterval)
        /// 这一拍不发事件（停顿 / 等配准追上），隔 `after` 秒再问下一拍
        case wait(after: TimeInterval)
        /// 自动滚动结束：控制器停计时器、按钮回到「自动滚动」
        case stop(AutoScrollStopReason)
    }

    let policy: AutoScrollPolicy
    /// 当前步长（行）
    private(set) var lines: Int32
    /// 这一轮已经发了几步
    private(set) var stepsInBurst: Int = 0
    /// 一共发了几步（诊断 / 单测用）
    private(set) var totalSteps: Int = 0
    /// 上一拍看到的画布高度（nil = 还没看到画布，只记基准不计数）
    private(set) var lastCanvasHeight: Int?
    /// 连续多少拍画布高度没再增长
    private(set) var noProgressBeats: Int = 0
    /// 上一次「减半 + 停顿」是对第几次连续失败做的（0 = 最近没在处理失败）。
    /// 用来区分「新的失败」和「停过一拍、反馈里还是同一个失败数」——后者必须发一小步试探，
    /// 否则不滚动 → 画面不动 → 永远等不到新帧来把 consecutiveFailures 清零 → 卡死到无进度误停
    private(set) var respondedFailureCount: Int = 0

    init(policy: AutoScrollPolicy = .default) {
        self.policy = policy
        self.lines = policy.clampLines(policy.baseLines)
    }

    /// 下一拍：按会话状态决定「滚 / 等 / 停」
    mutating func next(_ feedback: Feedback) -> Action {
        observeProgress(feedback.canvasHeight)
        // 到上限 / 有歧义：再滚也拼不出东西，直接停
        if feedback.isAtLimit { return .stop(.reachedLimit) }
        if feedback.hasAlignmentRisk { return .stop(.alignmentRisk) }
        guard feedback.consecutiveFailures < policy.failureStopThreshold else {
            return .stop(.tooManyFailures(feedback.consecutiveFailures))
        }
        // 画布高度连续好几拍没长：页面到底了，别再空转发滚轮事件
        if noProgressBeats >= policy.noProgressStopBeats {
            return .stop(.noProgress(noProgressBeats))
        }
        // 有失败：这一轮作废、步长减半、停久一点等配准追上（不直接停）
        if feedback.consecutiveFailures > 0 {
            if feedback.consecutiveFailures == respondedFailureCount {
                // 已经为这个失败数停过一拍，反馈里还是同一个数（没有新帧拼上把它清零）：
                // 不能再接着等 —— 不滚就没有画面位移、就没有新帧、失败永远清不掉。
                // 用减半后的步长发一小步试探：拼上了自然清零，拼不上失败数会累加到阈值
                stepsInBurst += 1
                totalSteps += 1
                return .scroll(lines: lines, after: policy.stepInterval)
            }
            respondedFailureCount = feedback.consecutiveFailures
            stepsInBurst = 0
            lines = policy.clampLines(lines / 2)
            return .wait(after: policy.holdAfterFailure)
        }
        respondedFailureCount = 0
        // 一轮发满 → 停顿一下，并让步长慢慢恢复到基准
        if stepsInBurst >= policy.burstSteps {
            stepsInBurst = 0
            lines = min(policy.recoveryCap, lines + policy.recoveryStep)
            return .wait(after: policy.pauseAfterBurst)
        }
        stepsInBurst += 1
        totalSteps += 1
        return .scroll(lines: lines, after: policy.stepInterval)
    }

    /// 每一拍记一下画布高度：长高了 → 无进度计数清零；没长 → 累加。
    /// 第一拍只记基准（之前没有可比的高度），`nil`（拿不到画布）不参与判断。
    private mutating func observeProgress(_ height: Int?) {
        guard let height else { return }
        if let last = lastCanvasHeight {
            if height > last {
                noProgressBeats = 0
            } else {
                noProgressBeats += 1
            }
            lastCanvasHeight = max(last, height)
        } else {
            lastCanvasHeight = height
        }
    }
}

/// 点「自动滚动」那一刻该做什么（纯逻辑）：已授权就开滚，没授权就先引导、绝不发事件
enum AutoScrollStartOutcome: Equatable, Sendable {
    /// 已经拿到「辅助功能」授权 → 可以开始发滚动事件
    case start
    /// 还没授权 → 不发送；`promptSystemDialog` = true 时带上系统授权弹窗（第一次），
    /// 之后只打开系统设置页（系统弹窗对同一个 App 只会弹一次）
    case needsPermission(promptSystemDialog: Bool)

    static func resolve(isAccessibilityTrusted: Bool, didPromptBefore: Bool) -> AutoScrollStartOutcome {
        guard isAccessibilityTrusted else {
            return .needsPermission(promptSystemDialog: !didPromptBefore)
        }
        return .start
    }
}

/// 自动滚动的坐标换算（纯逻辑）：滚动事件要落在选区中心，且不挪用户的鼠标光标
enum AutoScrollGeometry {
    /// 选区中心（Cocoa 全局坐标，左下原点，点）→ CGEvent 的全局坐标（左上原点，y 向下）。
    /// - Parameter primaryScreenHeight: 主屏高度（`NSScreen.screens` 里原点为 0,0 那块屏的 frame 高）
    static func eventLocation(forCocoaGlobalRect rect: CGRect, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: rect.midX, y: primaryScreenHeight - rect.midY)
    }
}
