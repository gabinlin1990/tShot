import Cocoa
import os

// 录屏流程里的系统弹窗（权限 / 失败）
extension RecordingFlowController {
    // MARK: - 提示

    /// 屏幕录制权限说明弹窗。
    /// - Returns: true = 用户点了「打开系统设置」（可等授权完自动继续录制）；false = 「稍后」
    @discardableResult
    func showPermissionAlert() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“屏幕录制”权限", "Screen Recording permission needed")
        alert.informativeText = L10n.t("""
            tShot 需要屏幕录制权限才能录制屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，授权后回到 tShot 会自动继续刚才的操作（可在 设置 → 通用 → 权限 里关闭自动继续）；若没有自动继续，请重新打开 tShot 再试一次。
            如果刚更新过版本：请到 系统设置 → 隐私与安全性 → 屏幕录制，把 tShot 从列表里删掉（点「−」），再点「+」重新把它加进去。
            """, """
            tShot needs Screen Recording permission to record the screen.

            Please enable tShot in System Settings → Privacy & Security → Screen Recording. After you grant it and return to tShot, the action you just triggered continues automatically (turn this off in Settings → General → Permissions). If it doesn't continue by itself, reopen tShot and try again.
            If you just updated: in System Settings → Privacy & Security → Screen Recording, remove tShot (click “−”) and add it back with “+” (the old grant doesn't apply to the new build).
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if AlertPresentation.runModalAboveOverlay(alert) == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
            return true
        }
        return false
    }

    /// 麦克风权限被拒绝 / 受限：提示去系统设置；本次录制已经剔除麦克风继续录
    func showMicrophonePermissionAlert() {
        // 控制条（helper 里）是 screenSaver+1 层级：先收起，弹窗本身也抬到遮罩之上（AlertPresentation）
        helper?.closeControl()
        let alert = NSAlert()
        alert.messageText = L10n.t("没有麦克风权限", "Microphone permission needed")
        alert.informativeText = L10n.t("""
            tShot 没有访问麦克风的权限，本次录制不会采集旁白声音（画面和系统声音照常录制）。

            如需录制麦克风，请在 系统设置 → 隐私与安全性 → 麦克风 中勾选 tShot。
            """, """
            tShot can't access the microphone, so this recording continues without voice narration (screen and system audio are still recorded).

            To record the microphone, enable tShot in System Settings → Privacy & Security → Microphone.
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("继续录制", "Continue"))
        if AlertPresentation.runModalAboveOverlay(alert) == .alertFirstButtonReturn {
            openMicrophoneSettings()
        }
    }

    private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 输入监控未授权：本次录制已关闭按键显示（画面 / 声音照常录），非阻塞轻提示说明按键叠加不可用
    func presentKeystrokesDisabledNotice(openedSettings: Bool) {
        recordingFlowLogger.notice("输入监控未授权：本次录制关闭按键显示（用户选择打开系统设置：\(openedSettings)）")
        AutomationToastPresenter.shared.show(message: L10n.t(
            "输入监控未开启，本次录制不显示按键（可在 系统设置 → 隐私与安全性 → 输入监控 中授权）",
            "Input Monitoring isn't enabled, so keystrokes won't be shown in this recording (enable tShot in System Settings → Privacy & Security → Input Monitoring)."
        ))
    }

    /// 本机没有可用摄像头：非阻塞轻提示一次（整个进程只提示一次），本次录制照常、不叠画中画、不请求摄像头权限
    func presentNoCameraNoticeOnce() {
        guard !Self.didPresentNoCameraNotice else { return }
        Self.didPresentNoCameraNotice = true
        recordingFlowLogger.notice("首次提示：未检测到可用的摄像头，本次录制不叠画中画")
        AutomationToastPresenter.shared.show(message: L10n.t(
            "未检测到可用的摄像头，本次录制不叠加画中画，其余照常录制",
            "No camera found. This recording continues without the camera picture-in-picture; everything else is recorded as usual."
        ))
    }

    /// 摄像头启动失败 / 录制中不可用：停录后非阻塞轻提示这次没有画中画（录屏已正常完成）
    func showCameraDegradedNotice(reason: String) {
        AutomationToastPresenter.shared.show(message: L10n.t(
            "摄像头不可用，本次录制未包含画中画：%@",
            "Camera unavailable. This recording has no camera picture-in-picture: %@",
            reason
        ))
    }

    /// 摄像头权限被拒绝 / 受限：提示去系统设置；本次录制不叠画中画继续录
    func showCameraPermissionAlert() {
        helper?.closeControl()
        let alert = NSAlert()
        alert.messageText = L10n.t("没有摄像头权限", "Camera permission needed")
        alert.informativeText = L10n.t("""
            tShot 没有访问摄像头的权限，本次录制不会叠加摄像头画中画（画面和声音照常录制）。

            如需录制画中画，请在 系统设置 → 隐私与安全性 → 摄像头 中勾选 tShot。
            """, """
            tShot can't access the camera, so this recording continues without the camera picture-in-picture (screen and audio are still recorded).

            To include the camera overlay, enable tShot in System Settings → Privacy & Security → Camera.
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("继续录制", "Continue"))
        if AlertPresentation.runModalAboveOverlay(alert) == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("录屏失败", "Recording failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        AlertPresentation.runModalAboveOverlay(alert)
    }
}
