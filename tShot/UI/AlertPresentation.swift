import Cocoa

/// 遮罩 / 录制面板期间的弹窗展示约定（层级 + 安全按键）。
///
/// 全屏遮罩窗口（`MaskWindow`）与录制红框 / 控制条都在 `screenSaver + 1` 层级，
/// 所以这期间弹的 `NSAlert` 必须再抬一层才盖得住——否则用户完全看不见弹窗，
/// 却又被模态会话抢走输入（表现为「卡住、什么都点不动」）。
enum AlertPresentation {
    /// 遮罩之上的弹窗层级：比遮罩 / 录制面板（`screenSaver + 1`）高一档
    static let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)

    /// 把弹窗抬到遮罩之上再跑模态（失败提示这类只需要可见 + 可点的弹窗）
    @discardableResult
    static func runModalAboveOverlay(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.window.level = overlayLevel
        return alert.runModal()
    }

    /// 删除 / 清空 / 重置这类破坏性操作的统一确认框：
    /// 取消在前（默认 / 回车 / Esc 都落在取消上），危险按钮在后并标 `hasDestructiveAction`（系统红色）。
    /// - Returns: true = 用户明确点击了危险按钮；false = 取消 / Esc / 关闭。
    @discardableResult
    static func runDestructiveConfirmation(_ confirmation: DestructiveConfirmation) -> Bool {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.message
        for button in confirmation.buttons {
            alert.addButton(withTitle: button.title)
        }
        if alert.buttons.indices.contains(confirmation.destructiveButtonIndex),
           confirmation.buttons.indices.contains(confirmation.destructiveButtonIndex),
           confirmation.buttons[confirmation.destructiveButtonIndex].role == .destructive {
            alert.buttons[confirmation.destructiveButtonIndex].hasDestructiveAction = true
        }
        let response = runSafeConfirmation(alert)
        return response == .alertSecondButtonReturn
    }

    /// 危险操作确认（退出 / 结束录制）：弹窗抬到遮罩之上，且**回车与 Esc 都落到第一个「安全项」按钮**。
    ///
    /// `NSAlert` 本来把第一个按钮绑在回车（`\r`）上；之前只把它改成 `\u{1b}` 承接 Esc，
    /// 结果回车没了归属（注释里承诺的「回车 = 安全项」并不成立）。
    /// 现在显式把第一个按钮绑回 `\r`，Esc 交给本地键盘监听映射到同一个按钮。
    @discardableResult
    static func runSafeConfirmation(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.window.level = overlayLevel
        alert.buttons.first?.keyEquivalent = "\r"
        // NSAlert 第一个按钮已经绑了回车，Esc 只能另走本地监听（同 AppDelegate+Automation 的确认框做法）
        let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }   // 53 = Esc
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        defer {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        }
        return alert.runModal()
    }
}
