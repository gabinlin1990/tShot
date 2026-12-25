import CoreGraphics
import Foundation

/// 自动滚动的节奏与步长（纯逻辑，可单测）。
///
/// 为什么不匀速一直滚：
/// - 现有配准靠「相邻两帧找重叠」，一次滚太多 → 两帧没重叠 → 拼不上；
/// - 所以一次只滚一小步（约 1/4 视口高，和 `CapturePacer` 的目标位移对上），
///   连续几步之后停一下（等现有抓帧循环把这一拨位移都拼进画布）再继续；
/// - 会话状态不好（上一帧没拼上 / 出现对齐歧义 / 到最大长度上限）就跟着放慢或停下；
/// - 步长不是写死的：按选区帧高 × 目标位移比例，再用「实际拼进画布的像素 / 已发滚轮行数」
///   实测校正 CGEvent `.line` 到像素的换算，不同系统滚动速度 / 不同选区高度都能对上；
/// - 画布高度连续多拍不再增长（页面已滚到底）：自动停止，不再空转发滚轮事件。
/// 这些判断全在这里，控制器只照着 `AutoScrollPlan.Action` 做（发事件 / 等 / 收工）。
struct AutoScrollPolicy: Equatable, Sendable {
    /// 基准步长（CGEvent 的 `.line` 单位；还没测出 lines→像素换算时用）
    var baseLines: Int32 = 8
    /// 最小步长（连续失败把步长减半时的底线）
    var minLines: Int32 = 2
    /// 最大步长（恢复 / 闭环换算时的上限）
    var maxLines: Int32 = 24
    /// 目标单步位移占选区帧高的比例（和 `CapturePacer.targetShiftFraction` 对齐：1/4 帧高，留 3/4 重叠）
    var targetShiftFraction: Double = 0.25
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
    /// 连续多久（秒）画布高度没再增长就自动停止（页面大概率已经滚到底，再发滚轮只是空转）。
    /// **按时间而不是按拍数**：一轮里每拍只有 70ms、轮间停顿 0.5s，同样的拍数在不同节奏下横跨的
    /// 时间能差好几倍；而且从「发出滚轮 → 页面动 → 流帧攒够位移被挑中 → 配准 → 画布快照同步到
    /// 这一拍」本来就有一整条链路（真机上是几百毫秒），按 12 拍算只给了约 1.6–1.9 秒，
    /// 第一帧还没拼出来就被判成「已滚到底」——开自动滚动后立刻误停。
    var noProgressStopAfter: TimeInterval = 3.0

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
    /// 连续 N 秒画布高度没再增长（页面多半已经滚到底）
    case noProgress(Int)
    /// 用户把鼠标挪出了选区（滚轮事件会按真实光标落到别的窗口，不能再发）
    case cursorLeftSelection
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
        /// 当前已拼接画布高度（像素）：和上一次比较的差值 = 这期间实际拼进画布的像素数；
        /// 0 = 这一拍拿不到画布尺寸（不参与闭环换算 / 无进度判断）
        var canvasHeightPx: Int
        /// 选区帧高（像素）：用来把「目标位移 = 帧高 × targetShiftFraction」换算成像素
        var viewportHeightPx: Int

        init(consecutiveFailures: Int = 0, isAtLimit: Bool = false, hasAlignmentRisk: Bool = false,
             canvasHeightPx: Int = 0, viewportHeightPx: Int = 0) {
            self.consecutiveFailures = consecutiveFailures
            self.isAtLimit = isAtLimit
            self.hasAlignmentRisk = hasAlignmentRisk
            self.canvasHeightPx = canvasHeightPx
            self.viewportHeightPx = viewportHeightPx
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
    /// 实测换算：一「行」滚轮事件实际滚动多少像素（nil = 还没量到）
    private(set) var pixelsPerLine: Double?
    /// 上一次看到的画布高度（像素）
    private(set) var lastCanvasHeightPx: Int?
    /// 自上次量到画布增长以来共发出去多少行
    private var linesSinceMeasurement: Int32 = 0
    /// 失败后半步长退避中：恢复期间不直接跳回闭环目标步长
    private var backedOff = false
    /// 画布高度连续多久（秒）没再增长：每拍按上一拍排出去的间隔累加，画布长高就清零
    private(set) var noProgressElapsed: TimeInterval = 0
    /// 上一拍排给下一次调用的间隔（秒）：下一次 `next` 进来先把它记进上面那个时间
    /// （计划自己排的期，所以自己就知道过了多久，不用调用方再传时钟；暂停重排的 0.3s 不经过 plan，不计入）
    private var pendingElapsed: TimeInterval = 0
    /// 上一次「减半 + 停顿」是对第几次连续失败做的（0 = 最近没在处理失败）。
    /// 用来区分「新的失败」和「停过一拍、反馈里还是同一个失败数」——后者必须发一小步试探，
    /// 否则不滚动 → 画面不动 → 永远等不到新帧把 consecutiveFailures 清零 → 卡死到无进度误停
    private(set) var respondedFailureCount: Int = 0
    /// 已经为哪一档连续失败发过「小步试探」滚动（同一失败数只探一次，其余拍继续等反馈）
    private(set) var probedFailureCount: Int = 0
    /// 上一拍发过 wait（停顿/失败等待）：等这一拍（停顿结束）再结算一次换算测量。
    /// 不停顿就结算会把「还在路上的滚动行数」算进分母 → 每行像素被低估、目标步长翻倍
    private var awaitingSettle = false
    /// 这一拍看到的画布高度增量（像素）
    private var tickDelta = 0
    /// 上一次结算以来累计的画布高度增量（像素）：每拍都累，停顿后结算时一起算
    private var unsettledDelta = 0

    init(policy: AutoScrollPolicy = .default) {
        self.policy = policy
        self.lines = policy.clampLines(policy.baseLines)
    }

    /// 下一拍：按会话状态决定「滚 / 等 / 停」
    mutating func next(_ feedback: Feedback) -> Action {
        advanceClock()
        observeProgress(feedback)
        settleMeasurementIfNeeded()
        // 到上限 / 有歧义：再滚也拼不出东西，直接停
        if feedback.isAtLimit { return .stop(.reachedLimit) }
        if feedback.hasAlignmentRisk { return .stop(.alignmentRisk) }
        guard feedback.consecutiveFailures < policy.failureStopThreshold else {
            return .stop(.tooManyFailures(feedback.consecutiveFailures))
        }
        // 画布高度连续这么久没长：页面到底了，别再空转发滚轮事件
        if noProgressElapsed >= policy.noProgressStopAfter {
            return .stop(.noProgress(Int(noProgressElapsed)))
        }
        // 有失败：这一轮作废、步长减半、停久一点等配准追上（不直接停）
        if feedback.consecutiveFailures > 0 {
            if feedback.consecutiveFailures == respondedFailureCount {
                // 已经为这个失败数停过一拍，反馈里还是同一个数（没有新帧拼上把它清零）：
                // 不能一直干等（不滚 → 画面不动 → 永远等不到新帧清零失败），
                // 但也不能每拍都发试探滚（反馈滞后时同一失败数会连着出现好多拍，会把滚动量怼爆）——
                // 每一档失败只发一次小步试探，其余拍继续等新帧把失败数清零或累加
                if probedFailureCount != feedback.consecutiveFailures {
                    probedFailureCount = feedback.consecutiveFailures
                    stepsInBurst += 1
                    totalSteps += 1
                    linesSinceMeasurement += lines
                    return scheduled(.scroll(lines: lines, after: policy.stepInterval))
                }
                awaitingSettle = true
                return scheduled(.wait(after: policy.holdAfterFailure))
            }
            respondedFailureCount = feedback.consecutiveFailures
            stepsInBurst = 0
            backedOff = true
            lines = policy.clampLines(lines / 2)
            awaitingSettle = true
            return scheduled(.wait(after: policy.holdAfterFailure))
        }
        respondedFailureCount = 0
        probedFailureCount = 0
        // 一轮发满 → 停顿一下，并让步长慢慢恢复到目标
        if stepsInBurst >= policy.burstSteps {
            stepsInBurst = 0
            let cap = calibratedLines(for: feedback) ?? policy.recoveryCap
            lines = min(cap, lines + policy.recoveryStep)
            if lines >= cap { backedOff = false }
            awaitingSettle = true
            return scheduled(.wait(after: policy.pauseAfterBurst))
        }
        // 没在退避：按闭环目标步长（选区帧高 × 目标比例 / 实测 lines→像素）走
        if !backedOff, let calibrated = calibratedLines(for: feedback) {
            lines = calibrated
        }
        stepsInBurst += 1
        totalSteps += 1
        linesSinceMeasurement += lines
        return scheduled(.scroll(lines: lines, after: policy.stepInterval))
    }

    /// 记下这一拍排给下一次调用的间隔：下一次 `next` 进来先把这段时间加到无进度计时上
    /// （只有「滚 / 等」有下一次；停止就没有下一拍了）
    private mutating func scheduled(_ action: Action) -> Action {
        switch action {
        case .scroll(_, let after), .wait(let after):
            pendingElapsed = after
        case .stop:
            pendingElapsed = 0
        }
        return action
    }

    /// 时间前进：把上一拍排出去的间隔记进无进度计时（还没见过画布高度时不计——无从判断进度）
    private mutating func advanceClock() {
        if lastCanvasHeightPx != nil {
            noProgressElapsed += pendingElapsed
        }
        pendingElapsed = 0
    }

    /// 每一拍记一下画布高度：
    /// - 长高了 → 无进度计时清零，并用「高度增量 / 已发滚轮行数」校正 lines→像素 换算（1/2 平滑，抗抖动）
    /// - 没长 → 什么都不做（时间靠 `advanceClock` 自己走）
    /// - 第一拍只记基准；`canvasHeightPx == 0` 拿不到画布尺寸时整拍不参与判断
    private mutating func observeProgress(_ feedback: Feedback) {
        tickDelta = 0
        guard feedback.canvasHeightPx > 0 else { return }
        if let previous = lastCanvasHeightPx {
            let height = feedback.canvasHeightPx
            if height > previous {
                noProgressElapsed = 0
            }
            tickDelta = max(0, height - previous)
            unsettledDelta += tickDelta
            lastCanvasHeightPx = max(previous, height)
        } else {
            lastCanvasHeightPx = feedback.canvasHeightPx
            noProgressElapsed = 0
            tickDelta = 0
        }
    }

    /// 结算一次换算测量：只在「上一拍刚停顿过（wait）」的这一拍做——
    /// 停顿期间在途帧都已落地，这一拍看到的画布增量正好对应上一段的 `linesSinceMeasurement`。
    private mutating func settleMeasurementIfNeeded() {
        guard awaitingSettle else { return }
        awaitingSettle = false
        let delta = unsettledDelta
        let lines = linesSinceMeasurement
        unsettledDelta = 0
        linesSinceMeasurement = 0
        guard delta > 0, lines > 0 else { return }
        let observed = Double(delta) / Double(lines)
        if let current = pixelsPerLine {
            // 明显偏离当前估算的样本直接丢掉（典型：临近/已经滚到底，滚动被页面夹住，
            // 画布只涨了一小截 → 每行像素被算小 → 目标步长无端放大）
            guard observed >= current * 0.5, observed <= current * 2.0 else { return }
            pixelsPerLine = (current + observed) * 0.5
        } else {
            pixelsPerLine = observed
        }
    }

    /// 闭环目标步长（行）：选区帧高 × 目标位移比例 ÷ 实测每行像素；还没量到换算 / 没有帧高时返回 nil
    private func calibratedLines(for feedback: Feedback) -> Int32? {
        guard let pixelsPerLine, pixelsPerLine > 0, feedback.viewportHeightPx > 0 else { return nil }
        let targetPx = Double(feedback.viewportHeightPx) * policy.targetShiftFraction
        let desired = (targetPx / pixelsPerLine).rounded()
        guard desired.isFinite, desired > 0 else { return nil }
        let clamped = min(Double(Int32.max), max(1, desired))
        return policy.clampLines(Int32(clamped))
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

    /// 选区矩形（Cocoa 全局坐标，左下原点）→ CGEvent 坐标系的矩形（左上原点，y 向下），
    /// 用来判断用户是否把鼠标挪出了选区（自动滚动依赖真实光标所在窗口，移出后必须停）。
    static func eventRect(forCocoaGlobalRect rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX,
               y: primaryScreenHeight - rect.maxY,
               width: rect.width,
               height: rect.height)
    }
}
