import Cocoa

/// 遮罩显示期间的「Esc 能退出」保障（焦点看门狗）：
///
/// 遮罩窗口（截图 / 录屏选区 / 取色）都靠成为 key window 后本地的 `SelectionView.keyDown / cancelOperation`、
/// `ColorPickerOverlayView.keyDown / cancelOperation`、`RecordingControlPanel.keyDown / cancelOperation` 收 Esc。
/// 一旦 App 失活（系统弹窗、通知抢焦点、其它 App 被切到前台等），本地键盘事件就到不了遮罩，
/// 此时按 Esc 完全没反应——遮罩盖满全屏，用户只能点回遮罩或切回 tShot 才能退出。
///
/// 以前这里注册过无修饰的 Carbon 全局 Esc 热键：虽然能按 Esc 退出，但会吞掉系统权限弹窗与其它 App
/// 自己的 Esc（用户按 Esc 关不掉系统弹窗 / 误触取消），所以不再注册全局热键。
/// 现在改为**焦点看门狗**：遮罩存续期间监听 `didResignActive`，下一轮主线程把 tShot 重新激活（最多试 3 次），
/// 让遮罩窗口重新拿到键盘焦点；不注册任何全局热键、不吞任何按键，Esc 仍走本地事件分发。
///
/// **不再无条件抢回焦点**：抢回来的前提是「前台不是系统弹窗」（判定见 `MaskFocusPolicy`）。
/// 屏幕上弹着 TCC 权限授权框 / 通知中心 / 登录窗 / 安装器授权时，那些窗口自己才是 key window；
/// 遮罩再 `activate(ignoringOtherApps:)` 会把它顶下去 —— 用户看到弹窗一闪一闪却点不动，整屏像卡死。
/// 所以前台是系统弹窗时看门狗**跳过这一轮**（不消耗 3 次重试额度，稍后按 `systemDialogRecheckDelay` 再看一眼：
/// 弹窗被关掉、焦点回到别处时重新按正常逻辑抢回）。
///
/// 保序：各流程的 `close` 都是先 `MaskFocusKeeper.shared.stop()` 再关窗 / 把焦点还给原 App，
/// 所以正常退出时不会再被拉回前台。
final class MaskFocusKeeper {
    static let shared = MaskFocusKeeper()

    /// 当前是否有遮罩在看守（遮罩在屏期间为 true；看门狗据此判断要不要把 tShot 拉回前台）
    private(set) var hasActiveCallback = false

    private var resignObserver: NSObjectProtocol?
    private var reactivationWorkItem: DispatchWorkItem?
    private var reactivationAttempts = 0

    /// 每次失活最多重试几次激活（避免系统一直拒绝时死循环）
    private static let maxReactivationAttempts = 3
    /// 重试间隔：激活请求偶尔要过一轮 runloop 才生效
    private static let reactivationRetryDelay: TimeInterval = 0.12
    /// 前台是系统弹窗时的复查间隔：不抢焦点，但过一会儿再看一眼（弹窗关了要能及时把 Esc 收回来）
    private static let systemDialogRecheckDelay: TimeInterval = 0.5

    private init() {}

    /// 遮罩上屏时调用：开始看住 App 激活状态。
    /// （不需要「Esc 取消回调」：Esc 始终由遮罩视图自己的本地键盘事件处理，
    /// 这里只负责在 App 失活时把焦点拉回来，所以没有回调参数。）
    func start() {
        hasActiveCallback = true
        installObserverIfNeeded()
        scheduleReactivation(resetAttempts: true)
    }

    /// 遮罩退场（或临时隐藏去弹保存面板）时调用：停掉看门狗并取消待执行的重试
    func stop() {
        hasActiveCallback = false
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
        guard hasActiveCallback else { return }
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
        guard hasActiveCallback else { return }
        guard !NSApp.isActive else {
            reactivationAttempts = 0
            return
        }
        // 前台是系统弹窗（TCC 授权框 / 通知中心 / 登录窗……）时不抢：抢了用户就点不动弹窗。
        // 这一轮不消耗重试额度，过一会儿再复查（弹窗关掉后要能把 Esc 收回来）。
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard MaskFocusPolicy.shouldReactivate(frontmostBundleID: frontmost,
                                               isSelfActive: NSApp.isActive) else {
            scheduleRecheck()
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

    /// 系统弹窗期间不抢焦点，但要隔一会儿复查一次：弹窗被关掉后遮罩得重新拿到 Esc
    private func scheduleRecheck() {
        reactivationAttempts = 0
        let work = DispatchWorkItem { [weak self] in
            self?.reactivateIfNeeded()
        }
        reactivationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.systemDialogRecheckDelay, execute: work)
    }
}
