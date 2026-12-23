import CoreGraphics

/// 自动滚动只做一件事：往系统里发「向下滚一点」的滚轮事件（`CGEvent`）。
///
/// 刻意不做的：
/// - 不移动用户的鼠标光标（事件直接带选区中心的屏幕坐标，不 `CGWarpMouseCursorPosition`）；
/// - 不抢焦点、不发键盘事件、不合成别的鼠标事件；
/// - 不参与抓帧 / 拼接 —— 帧照旧由现有抓帧循环 + `LongCaptureSession` 处理。
///
/// 需要「辅助功能」授权（`AccessibilityPermission`）；没授权时事件会被系统丢掉，
/// 所以调用方必须先查权限再开始。
struct AutoScrollEventPoster {
    /// 事件落点的屏幕坐标（CGEvent 全局坐标：左上原点、y 向下、点）
    let location: CGPoint

    /// 发一次向下滚动（`lines` 行）；返回是否成功交给系统
    @discardableResult
    func scrollDown(lines: Int32) -> Bool {
        guard lines > 0 else { return false }
        // wheel1 为负 = 内容向下滚（页面往下看）；units: .line 和系统滚轮「一行一行」的刻度一致
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .line,
                                  wheelCount: 1,
                                  wheel1: -lines,
                                  wheel2: 0,
                                  wheel3: 0) else { return false }
        event.location = location
        // 走 HID tap：和用户的真实滚轮同一级入口，目标 App 收到的是普通滚动事件
        event.post(tap: .cghidEventTap)
        return true
    }
}
