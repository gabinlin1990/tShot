import Foundation

/// 自动滚动「一拍」的接线决策（纯逻辑，可单测）。
///
/// `LongCaptureController.autoScrollTick` 里除了「发滚轮 / 排下一拍 / 收工」这些副作用之外的
/// 判断都收在这里：会话已结束就停表；保存面板开着（暂停）延后 0.3s 再看；
/// 用户把光标挪出选区立刻停（滚轮按真实光标派发，会落到别的窗口）；
/// 其余交给 `AutoScrollPlan` 决定这一步滚多少 / 等多久 / 是否收工。
///
/// 抽出来的目的：控制器这层接线（优先级、暂停后的重试间隔、暂停/光标移出不推进计划状态）
/// 以前只能靠真机验证；现在可以直接在虚拟时钟里断言。
struct AutoScrollTicker {
    /// 暂停（保存面板开着）时多久再看一眼
    static let pausedRetryDelay: TimeInterval = 0.3
    /// 光标还没停进选区中心时多久再看一眼（等主线程把 `parkCursor` 跑完）
    static let cursorParkRetryDelay: TimeInterval = 0.03

    private(set) var plan: AutoScrollPlan

    init(policy: AutoScrollPolicy = .default) {
        self.plan = AutoScrollPlan(policy: policy)
    }

    /// 一拍要参考的外部状态（控制器负责从各自线程/对象上取好，再喂进来）
    struct Input: Equatable, Sendable {
        var isFinished: Bool
        var isPaused: Bool
        var cursorLeftSelection: Bool
        var feedback: AutoScrollPlan.Feedback
        /// 光标已经停进选区中心了吗（`parkCursor` 跑完才 true；默认 true 兼容既有调用）。
        /// `parkCursor` 挂在主线程 asyncAfter 上，主线程忙时会晚到 —— 没停好前先等，
        /// 别把「光标还在按钮上」当成用户把鼠标移出了选区。
        var isCursorParked: Bool

        init(isFinished: Bool = false, isPaused: Bool = false,
             cursorLeftSelection: Bool = false,
             feedback: AutoScrollPlan.Feedback = .init(),
             isCursorParked: Bool = true) {
            self.isFinished = isFinished
            self.isPaused = isPaused
            self.cursorLeftSelection = cursorLeftSelection
            self.feedback = feedback
            self.isCursorParked = isCursorParked
        }
    }

    /// 这一拍该做什么（控制器按它排计时器 / 发事件 / 停表收工）
    enum Decision: Equatable, Sendable {
        /// 会话已结束：取消计时器、不再排期
        case finish
        /// 暂停中：不发事件，隔 after 秒再看
        case pauseRetry(after: TimeInterval)
        /// 收工（光标移出选区 / 计划判定停止）：控制器负责停表 + 收尾
        case stop(AutoScrollStopReason)
        /// 发一次向下滚动 lines 行，隔 nextDelay 秒再问下一拍
        case scroll(lines: Int32, nextDelay: TimeInterval)
        /// 这一拍先不滚，隔 nextDelay 秒再问下一拍
        case wait(nextDelay: TimeInterval)
    }

    mutating func tick(_ input: Input) -> Decision {
        // 已结束最优先：哪怕同时暂停 / 光标不在选区，也先停表
        if input.isFinished { return .finish }
        // 暂停中（保存面板开着）：先别滚底层 App，隔一会儿再看
        if input.isPaused { return .pauseRetry(after: Self.pausedRetryDelay) }
        // 光标还没停进选区中心（parkCursor 还没跑完）：先等等，别误判成「鼠标移出选区」
        if !input.isCursorParked { return .wait(nextDelay: Self.cursorParkRetryDelay) }
        // 光标被挪出选区：滚轮会按真实光标落到别的窗口 → 立刻停（不推进计划状态）
        if input.cursorLeftSelection { return .stop(.cursorLeftSelection) }
        switch plan.next(input.feedback) {
        case .scroll(let lines, let after):
            return .scroll(lines: lines, nextDelay: after)
        case .wait(let after):
            return .wait(nextDelay: after)
        case .stop(let reason):
            return .stop(reason)
        }
    }
}
