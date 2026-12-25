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

    /// 已经授权时调用：清掉「已请求」标记，以后权限被关掉还能再弹一次系统弹窗；
    /// 同时清掉任何还在等的「授权后自动继续」（这次操作已经正常走起来了）
    static func noteGranted() {
        ScreenPermissionPromptPolicy.clearRequested()
        PermissionResumeCenter.shared.cancel()
    }

    /// 跳到 系统设置 → 隐私与安全性 → 屏幕录制
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// 屏幕录制权限未授权时的自家说明弹窗（截图 / 全局取色共用同一段文案与按钮）
enum ScreenPermissionAlert {
    /// 弹说明；点「打开系统设置」直接跳系统设置页（主线程调用）。
    /// - Returns: true = 用户点了「打开系统设置」（调用方可以等授权回来自动继续刚才的操作）；
    ///   false = 点了「稍后」
    @discardableResult
    static func present() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“屏幕录制”权限", "Screen Recording permission needed")
        alert.informativeText = L10n.t("""
            tShot 需要屏幕录制权限才能截取屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，授权后回到 tShot 会自动继续刚才的操作（可在 设置 → 通用 → 权限 里关闭自动继续）；若没有自动继续，请重新打开 tShot 再试一次。
            如果刚更新过版本：请到 系统设置 → 隐私与安全性 → 屏幕录制，把 tShot 从列表里删掉（点「−」），再点「+」重新把它加进去。
            """, """
            tShot needs Screen Recording permission to capture the screen.

            Please enable tShot in System Settings → Privacy & Security → Screen Recording. After you grant it and return to tShot, the action you just triggered continues automatically (turn this off in Settings → General → Permissions). If it doesn't continue by itself, reopen tShot and try again.
            If you just updated: in System Settings → Privacy & Security → Screen Recording, remove tShot (click “−”) and add it back with “+” (the old grant doesn't apply to the new build).
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
            return true
        }
        return false
    }
}
