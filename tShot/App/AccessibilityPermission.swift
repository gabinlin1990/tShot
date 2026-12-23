import Cocoa
import ApplicationServices

/// 「辅助功能」（Accessibility）权限：自动滚动要用 `CGEvent` 往其它 App 发滚动事件，系统要这个授权。
///
/// 只查询 / 引导，不自作主张地申请别的权限；没授权时调用方一律不发事件（见 `AutoScrollStartOutcome`）。
enum AccessibilityPermission {
    /// 只查询，不弹窗（TCC 的辅助功能开关）
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// 带系统授权弹窗查询：第一次调用会弹「允许控制这台电脑」，并把这 App 加进
    /// 系统设置 → 隐私与安全性 → 辅助功能 列表。返回调用当下是否已授权
    @discardableResult
    static func requestSystemPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// 跳到 系统设置 → 隐私与安全性 → 辅助功能（系统弹窗只弹一次，之后得用户自己拨开关）
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
