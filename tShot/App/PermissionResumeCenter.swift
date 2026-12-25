import Cocoa

/// 「授权后自动继续」运行时协调器：
/// 截图 / 录屏 / 取色 / OCR 因为还没拿到「屏幕录制」权限被挡下时，把那次操作记下来；
/// 用户去系统设置勾上 tShot 回到本 App（或在系统授权弹窗里直接允许）时，
/// 自动重新触发刚才那个操作，不用再按一次快捷键。
/// 开关在 设置 → 通用 → 权限（`PermissionResumePreferencesStore`，默认开启）。
final class PermissionResumeCenter {
    static let shared = PermissionResumeCenter()

    /// 权限到手时把动作交回 AppDelegate → 现有入口（`startCapture` / `startRecording` / …）
    var onResume: ((PermissionResumeAction) -> Void)?

    private var state = PermissionResumeState()
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    /// 系统没有可监听的「屏幕录制权限变化」通知，只能轻量轮询
    private let pollInterval: TimeInterval = 0.5

    private init() {}

    var hasPending: Bool { state.hasPending }

    /// 权限被挡下时记下这次操作；「授权后自动继续」关掉时不记（清掉旧的等待）
    func arm(_ action: PermissionResumeAction, at now: Date = Date()) {
        guard PermissionResumePreferencesStore.load().autoContinueAfterGrant else {
            cancel()
            return
        }
        state.arm(action, at: now)
        startWatching()
    }

    /// 清掉等待（用户点了「稍后」/ 别的入口已正常开始 / 超时 / 关掉开关）
    func cancel() {
        state.cancel()
        stopWatching()
    }

    /// 检查权限：已授权且在时限内 → 消费等待中的操作，异步交回 `onResume` 重新触发
    func checkNow(at now: Date = Date()) {
        let action = state.consumeIfGranted(granted: ScreenPermission.isGranted, at: now)
        if !state.hasPending {
            stopWatching()
        }
        guard let action else { return }
        ScreenPermission.noteGranted()
        // 异步到下一轮 runloop：避免在通知回调 / 模态弹窗收尾里同步开遮罩
        DispatchQueue.main.async { [weak self] in
            self?.onResume?(action)
        }
    }

    private func startWatching() {
        if timer == nil {
            let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
                self?.checkNow()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.checkNow()
            }
        }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }
}

/// 屏幕录制权限检查统一入口（截图 / 录屏 / 取色共用）：
/// - 已授权 → 返回 true（清掉「已请求」标记，同时取消任何等待中的自动继续）；
/// - 没授权 → 把 App 顶到前台，按 `ScreenPermissionPromptPolicy` 只请求一次系统授权弹窗，
///   再弹自家说明（`presentAlert`）；用户点了「打开系统设置」时记下 `action`，
///   回到 tShot 且授权生效后由 `PermissionResumeCenter` 自动继续；点「稍后」则清掉等待。
/// 返回 false 时调用方直接 return。
@discardableResult
func ensureScreenRecordingPermission(_ action: PermissionResumeAction,
                                     presentAlert: () -> Bool) -> Bool {
    if ScreenPermission.isGranted {
        ScreenPermission.noteGranted()
        return true
    }
    if !NSApp.isActive {
        NSApp.activate(ignoringOtherApps: true)
    }
    // 系统授权弹窗只弹一次：用户拒绝过就不再调 request（否则 macOS 15+ 每次按热键都重弹），只给自家提示
    if ScreenPermission.shouldRequest {
        ScreenPermission.request()
    }
    // 系统授权弹窗里刚刚允许：直接继续原操作，不用再弹自家说明
    if ScreenPermission.isGranted {
        ScreenPermission.noteGranted()
        return true
    }
    if presentAlert() {
        PermissionResumeCenter.shared.arm(action)
        PermissionResumeCenter.shared.checkNow()
    } else {
        PermissionResumeCenter.shared.cancel()
    }
    return false
}

/// 默认用通用说明弹窗（截图 / 取色 / OCR）；录屏流程传自己的文案版本
@discardableResult
func ensureScreenRecordingPermission(_ action: PermissionResumeAction) -> Bool {
    ensureScreenRecordingPermission(action, presentAlert: { ScreenPermissionAlert.present() })
}
