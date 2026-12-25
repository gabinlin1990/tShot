import AppKit
import CoreGraphics

/// 选区内的全局滚轮监听：把「用户在选区内滚了一下」变成滚动方向提示（`ScrollEventDirectionResolver`）。
///
/// 用 `NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel])`：滚轮属于鼠标类事件，
/// 全局监听不需要辅助功能 / 输入监控授权（Apple 文档：只有按键类事件才要辅助功能）。
/// 只观察、不改事件、不拦滚动 —— 滚轮照常落到光标下那个 App。
///
/// 过滤：
/// - 光标（`cgEvent.location`，CG 全局坐标：左上原点）不在选区内 → 忽略（只测选区内的方向）；
/// - 事件来源进程是自己（`eventSourceUnixProcessID == getpid()`）→ 忽略
///   （自动滚动 `AutoScrollEventPoster` 发的合成滚轮事件投给别的 App，全局监听一样能收到）。
final class ScrollWheelDirectionMonitor {
    /// 选区（CG 全局坐标：左上原点、y 向下）
    private let selectionRect: CGRect
    /// 现在还收不收（暂停 / 结束后传 false，不拆监听；拆监听走 `stop()`）
    private let isActive: () -> Bool
    /// 判定出新方向（主线程回调）
    private let onDirection: (ScrollDirection) -> Void
    private var monitor: Any?
    private var resolver = ScrollEventDirectionResolver()

    init(selectionRect: CGRect,
         isActive: @escaping () -> Bool,
         onDirection: @escaping (ScrollDirection) -> Void) {
        self.selectionRect = selectionRect
        self.isActive = isActive
        self.onDirection = onDirection
    }

    deinit { stop() }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            self?.handle(event)
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// 全局监听的 handler 一般在主线程，保险起见不在主线程就转主线程
    private func handle(_ event: NSEvent) {
        if Thread.isMainThread {
            process(event)
        } else {
            DispatchQueue.main.async { [weak self] in self?.process(event) }
        }
    }

    private func process(_ event: NSEvent) {
        guard isActive() else {
            resolver.reset()   // 暂停 / 结束期间攒了一半的累计不要带回来
            return
        }
        guard let cgEvent = event.cgEvent else { return }
        guard cgEvent.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
        guard selectionRect.contains(cgEvent.location) else { return }
        guard let direction = resolver.add(deltaX: Double(event.scrollingDeltaX),
                                           deltaY: Double(event.scrollingDeltaY),
                                           precise: event.hasPreciseScrollingDeltas) else { return }
        onDirection(direction)
    }
}
