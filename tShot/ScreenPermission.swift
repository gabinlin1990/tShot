import Cocoa

/// 屏幕录制（Screen Recording）权限：TCC 管的那个开关
enum ScreenPermission {
    /// 只查询，不弹窗
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// 没授权时会弹系统提示（一般只弹一次）。返回调用当下是否已授权。
    @discardableResult
    static func request() -> Bool { CGRequestScreenCaptureAccess() }

    /// 跳到 系统设置 → 隐私与安全性 → 屏幕录制
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
