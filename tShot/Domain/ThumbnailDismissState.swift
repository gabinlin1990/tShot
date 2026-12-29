import Foundation

/// 缩略通知「淡出收尾」状态机（纯逻辑，可单测）。
///
/// 一次 `dismiss()` 的收尾（orderOut + 清理 + 通知呈现器重排）只能发生一次：
/// 正常路径由淡出动画的 `completionHandler` 触发；锁屏等场景下 AppKit 的动画完成回调
/// 可能不执行（窗口 alpha 停在 0、永远留在窗口表上），所以 `dismiss()` 另起一个主队列
/// 延时兜底，超时后强制收尾。两条路谁先到谁收尾，后到的那次被 `complete()` 忽略（幂等）。
struct ThumbnailDismissState {
    /// 淡出完成后等这么久还没回调就强制收尾（正常淡出 0.12s，留足余量；落在 0.3~0.5s 内）
    static let fallbackDelay: TimeInterval = 0.4

    enum Phase: Equatable {
        /// 还在显示
        case presented
        /// 已开始淡出，等收尾（动画回调或兜底超时）
        case dismissing
        /// 已收尾
        case finished
    }

    private(set) var phase: Phase = .presented

    /// 已开始 dismiss（或已收尾）→ 悬停暂停 / 重复 dismiss 不再处理
    var isDismissing: Bool { phase != .presented }
    var isFinished: Bool { phase == .finished }

    /// 开始一次 dismiss：仅第一次返回 `true`（调用方据此启动淡出 + 兜底定时器），重复调用返回 `false`
    mutating func beginDismiss() -> Bool {
        guard phase == .presented else { return false }
        phase = .dismissing
        return true
    }

    /// 收尾：仅第一次返回 `true`（调用方据此执行 orderOut + finish）。
    /// 之后重复调用——例如兜底先跑、动画回调后补到，或窗口本来就不可见时直接收尾——
    /// 一律返回 `false`，不会双收尾。
    mutating func complete() -> Bool {
        guard phase != .finished else { return false }
        phase = .finished
        return true
    }
}
