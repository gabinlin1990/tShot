import CoreGraphics

/// 自动滚动只做一件事：往系统里发「向下滚一点」的滚轮事件（`CGEvent`）。
///
/// 关键点：全局滚轮事件按**真实光标所在窗口**派发，而不是只认 `event.location`。
/// 用户点预览面板上的「自动滚动」时，光标停在面板上（属于 tShot），
/// 所以开始前把光标临时移到选区中心，停止时如果用户没动过鼠标再挪回原位。
///
/// 其余刻意不做：不抢焦点、不发键盘事件、不合成别的鼠标事件；
/// 不参与抓帧 / 拼接 —— 帧照旧由现有抓帧循环 + `LongCaptureSession` 处理。
///
/// 需要「辅助功能」授权（`AccessibilityPermission`）；没授权时事件会被系统丢掉，
/// 所以调用方必须先查权限再开始。
final class AutoScrollEventPoster {
    /// 选区中心的屏幕坐标（CGEvent 全局坐标：左上原点、y 向下、点）
    let location: CGPoint
    /// 选区矩形（CGEvent 全局坐标）：用户把鼠标挪出这里后就该停下自动滚动
    let selectionRect: CGRect?
    /// 挪光标前用户光标的位置（停止且用户没再动过时恢复）
    private let originalCursor: CGPoint?

    init(location: CGPoint, selectionRect: CGRect? = nil) {
        self.location = location
        self.selectionRect = selectionRect
        self.originalCursor = CGEvent(source: nil)?.location
    }

    deinit {
        // 兜底：即使停止清理块还没跑到控制器就被释放，也不能把用户光标留在选区里
        restoreCursorIfUnmoved()
    }

    /// 把光标停到选区中心，让滚轮事件真正命中底下的 App（调用方在鼠标点击的同一个事件结束后再调）
    func parkCursor() {
        // 若被别的 App 解除了鼠标关联，先恢复关联再 warp
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        _ = CGWarpMouseCursorPosition(location)
    }

    /// 停止自动滚动：光标还停在我们放的位置（用户没动过）才恢复原位，避免抢走用户刚挪到的按钮上
    func restoreCursorIfUnmoved() {
        guard let originalCursor, let current = CGEvent(source: nil)?.location else { return }
        let dx = current.x - location.x
        let dy = current.y - location.y
        guard dx * dx + dy * dy <= 9 else { return }   // 3pt 内算没动过
        _ = CGWarpMouseCursorPosition(originalCursor)
    }

    /// 用户是否把鼠标挪出了选区：全局滚轮按真实光标所在窗口派发，光标移到选区外后
    /// 再发事件可能滚到别的 App / tShot 自己的面板上，必须停下来（返回 false = 没设选区矩形，不判）。
    func cursorLeftSelection() -> Bool {
        guard let selectionRect, let current = CGEvent(source: nil)?.location else { return false }
        return !selectionRect.contains(current)
    }

    /// 发一次向下滚动（`lines` 行）；返回是否成功交给系统
    @discardableResult
    func scrollDown(lines: Int32) -> Bool {
        guard lines > 0 else { return false }
        // wheel1 为负 = 内容向下滚（页面往下看）；units: .line 和系统滚轮「一行一行」的刻度一致
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(scrollWheelEvent2Source: source,
                                  units: .line,
                                  wheelCount: 1,
                                  wheel1: -lines,
                                  wheel2: 0,
                                  wheel3: 0) else { return false }
        event.location = location
        event.flags = []
        // 走 HID tap：和用户的真实滚轮同一级入口，目标 App 收到的是普通滚动事件
        event.post(tap: .cghidEventTap)
        return true
    }
}
