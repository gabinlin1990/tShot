import Foundation

/// 「滚轮事件 → 滚动方向提示」的累积判定（纯逻辑，可单测）。
///
/// 长截图进行中由 `ScrollWheelDirectionMonitor` 把选区内收到的滚轮事件增量喂进来；
/// 攒够一点位移就给出用户想滚的方向，让会话把该方向排到候选最前、预览面板立刻显示方向 ——
/// 不用干等帧配准。
///
/// **只当提示，不做最终判定**：拖滚动条、键盘翻页、点锚点跳转收不到滚轮事件；
/// 光标压在滑块 / 地图 / 根本不能滚的区域上时，滚轮事件也不代表页面真动了。
/// 最终锁方向、拼画布仍由 `LongCaptureSession` 的帧配准决定（提示错了它也会照常试其它方向）。
///
/// 符号约定（`NSEvent.scrollingDeltaX/Y`，系统已按「自然滚动」偏好自动翻转，不用再乘 -1）：
/// - `dy < 0` = 内容上移（露出下面的内容）→ `.down`；`dy > 0` → `.up`
/// - `dx < 0` = 内容左移（露出右边的栏）→ `.right`；`dx > 0` → `.left`
struct ScrollEventDirectionResolver {
    /// 攒够多少位移才算方向：触控板 / 精细滚轮（点）要几点累计，普通滚轮（行）一格就够
    static let preciseThreshold: Double = 4
    static let lineThreshold: Double = 1

    /// 还没判定完的累计位移（同向相加、反向抵消）
    private var accumX: Double = 0
    private var accumY: Double = 0
    /// 上一次报出去的方向：同向的后续事件不重复回调；换方向后才再报
    private(set) var lastReported: ScrollDirection?

    /// 喂一个滚轮事件增量；返回新判定出的方向（nil = 还没攒够 / 方向没变）
    mutating func add(deltaX: Double, deltaY: Double, precise: Bool) -> ScrollDirection? {
        guard deltaX.isFinite, deltaY.isFinite else { return nil }
        accumX += deltaX
        accumY += deltaY
        let threshold = precise ? Self.preciseThreshold : Self.lineThreshold
        let ax = abs(accumX)
        let ay = abs(accumY)
        let direction: ScrollDirection
        if ay >= ax {
            guard ay >= threshold else { return nil }
            direction = accumY < 0 ? .down : .up
        } else {
            guard ax >= threshold else { return nil }
            direction = accumX < 0 ? .right : .left
        }
        // 判定后清零：换方向要重新攒，不拿旧累计当新方向
        accumX = 0
        accumY = 0
        guard direction != lastReported else { return nil }
        lastReported = direction
        return direction
    }

    /// 清掉累计和上次方向（暂停 / 重开会话时用）
    mutating func reset() {
        accumX = 0
        accumY = 0
        lastReported = nil
    }
}
