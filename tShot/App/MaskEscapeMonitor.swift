import Cocoa

/// 遮罩显示期间的「Esc 能退出」保障：
///
/// 遮罩窗口（截图 / 录屏选区 / 取色）都靠成为 key window 后本地的 `SelectionView.keyDown / cancelOperation`、
/// `ColorPickerOverlayView.keyDown / cancelOperation`、`RecordingControlPanel.keyDown / cancelOperation` 收 Esc。
/// 一旦 App 失活（系统弹窗、通知抢焦点、其它 App 被切到前台等），本地键盘事件就到不了遮罩，
/// 此时按 Esc 完全没反应——遮罩盖满全屏，用户只能点回遮罩或切回 tShot 才能退出。
///
/// 以前 App 失活（`didResignActive`）时这里会注册一个无修饰的 Carbon 全局 Esc 热键：虽然能按 Esc 退出，
/// 但会吞掉系统权限弹窗与其它 App 自己的 Esc（用户按 Esc 关不掉系统弹窗 / 误触取消），所以已移除全局热键。
/// 现在改为**焦点看门狗**：遮罩存续期间监听 `didResignActive`，下一轮主线程把 tShot 重新激活（最多试 3 次），
/// 让遮罩窗口重新拿到键盘焦点；不注册任何全局热键、不吞任何按键，Esc 仍走本地事件分发。
/// 保序：各流程的 `close` 都是先 `MaskEscapeMonitor.shared.stop()` 再关窗 / 把焦点还给原 App，
/// 所以正常退出时不会再被拉回前台。
final class MaskEscapeMonitor {
    static let shared = MaskEscapeMonitor()

    /// 兼容自检：全局 Esc 兜底热键已移除，始终为 false
    private(set) var isFallbackRegistered = false
    /// 当前是否有遮罩登记了 Esc 取消回调（仅诊断用，不再经由全局热键转发）
    private(set) var hasActiveCallback = false

    private var onEscape: (() -> Void)?
    private var resignObserver: NSObjectProtocol?
    private var reactivationWorkItem: DispatchWorkItem?
    private var reactivationAttempts = 0

    /// 每次失活最多重试几次激活（避免系统一直拒绝时死循环）
    private static let maxReactivationAttempts = 3
    /// 重试间隔：激活请求偶尔要过一轮 runloop 才生效
    private static let reactivationRetryDelay: TimeInterval = 0.12

    private init() {}

    /// 遮罩上屏时调用：记录取消回调，并开始看住 App 激活状态
    func start(onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
        hasActiveCallback = true
        isFallbackRegistered = false
        installObserverIfNeeded()
        scheduleReactivation(resetAttempts: true)
    }

    /// 遮罩退场（或临时隐藏去弹保存面板）时调用：停掉看门狗并取消待执行的重试
    func stop() {
        onEscape = nil
        hasActiveCallback = false
        isFallbackRegistered = false
        reactivationWorkItem?.cancel()
        reactivationWorkItem = nil
        reactivationAttempts = 0
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    private func installObserverIfNeeded() {
        guard resignObserver == nil else { return }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReactivation(resetAttempts: true)
        }
    }

    private func scheduleReactivation(resetAttempts: Bool) {
        guard onEscape != nil else { return }
        if resetAttempts { reactivationAttempts = 0 }
        reactivationWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reactivateIfNeeded()
        }
        reactivationWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func reactivateIfNeeded() {
        reactivationWorkItem = nil
        guard onEscape != nil else { return }
        guard !NSApp.isActive else {
            reactivationAttempts = 0
            return
        }
        guard reactivationAttempts < Self.maxReactivationAttempts else { return }
        reactivationAttempts += 1
        NSApp.activate(ignoringOtherApps: true)
        guard !NSApp.isActive else {
            reactivationAttempts = 0
            return
        }
        // 激活请求可能异步生效：过一会儿再看一眼，仍没激活就再试（有上限）
        let work = DispatchWorkItem { [weak self] in
            self?.reactivateIfNeeded()
        }
        reactivationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reactivationRetryDelay, execute: work)
    }
}
