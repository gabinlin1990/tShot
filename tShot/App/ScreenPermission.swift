import Cocoa

/// 屏幕录制（Screen Recording）权限：TCC 管的那个开关
enum ScreenPermission {
    /// 只查询，不弹窗
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// 当前是否还没请求过系统授权（第一次触发才弹系统弹窗）
    static var shouldRequest: Bool {
        ScreenPermissionPromptPolicy.shouldRequestSystemPrompt(granted: isGranted)
    }

    /// 弹系统授权弹窗（只在没请求过时调用；调用即记下「已请求」，拒绝后不再重弹）。
    /// 返回调用当下是否已授权。
    @discardableResult
    static func request() -> Bool {
        ScreenPermissionPromptPolicy.markRequested()
        return CGRequestScreenCaptureAccess()
    }

    /// 已经授权时调用：清掉「已请求」标记，以后权限被关掉还能再弹一次系统弹窗
    static func noteGranted() {
        ScreenPermissionPromptPolicy.clearRequested()
    }

    /// 跳到 系统设置 → 隐私与安全性 → 屏幕录制
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
