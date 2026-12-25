import Cocoa

/// 录制中的红色停止按钮：**独立的 NSStatusItem**，不和主状态栏图标（相机）耦合。
/// - 显示：红色停止圆点 + 等宽计时 `mm:ss`，只在录制期间出现，录制结束就移除
/// - 左键点一下 = 停止录制（`onStop` 回调）
/// - 右键 = 弹出菜单：暂停 / 继续录制、停止录制（录制中控制条不常驻，暂停入口放这里）
/// - 暂停时计时冻结、文案变「已暂停」
/// - 主状态栏图标默认隐藏 / 用户关掉，都不影响它出现
final class RecordingStatusItemController {
    /// 点击红色停止按钮
    var onStop: (() -> Void)?
    /// 菜单里点「暂停 / 继续录制」
    var onTogglePause: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var startedAt: Date?
    /// 是否暂停（暂停时计时冻结）
    private(set) var isPaused = false
    /// 已经暂停过的累计时长（秒）
    private var pausedTotal: TimeInterval = 0
    /// 本次暂停开始的时刻
    private var pauseStartedAt: Date?

    /// 当前是否正在显示（录制中）
    var isActive: Bool { statusItem != nil }

    /// 录制开始：新建（或复用）独立的红色停止状态项，开始逐 0.5 秒刷新计时
    func start(startedAt: Date) {
        stopTimer()
        self.startedAt = startedAt
        isPaused = false
        pausedTotal = 0
        pauseStartedAt = nil

        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.length = NSStatusItem.variableLength

        if let button = item.button {
            button.image = NSImage(systemSymbolName: "stop.circle.fill",
                                   accessibilityDescription: L10n.t("停止录制", "Stop Recording"))
            button.image?.isTemplate = true
            button.contentTintColor = .systemRed
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.target = self
            button.action = #selector(didClick)
            _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = AccessibilityLabels.recordingStatusHelp()
            button.setAccessibilityIdentifier("status.recording")
            button.setAccessibilityHelp(AccessibilityLabels.recordingStatusHelp())
            button.setAccessibilityLabel(AccessibilityLabels.recordingStatusLabel(paused: false))
        }
        updateTitle()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateTitle()
        }
    }

    /// 暂停：计时冻结，文案变「已暂停」
    func setPaused(_ paused: Bool) {
        guard statusItem != nil, paused != isPaused else { return }
        if paused {
            isPaused = true
            pauseStartedAt = Date()
            if let button = statusItem?.button {
                button.image = NSImage(systemSymbolName: "pause.circle.fill",
                                       accessibilityDescription: L10n.t("已暂停", "Paused"))
                button.image?.isTemplate = true
                button.contentTintColor = .systemOrange
            }
        } else {
            if let pauseStartedAt {
                pausedTotal += Date().timeIntervalSince(pauseStartedAt)
            }
            pauseStartedAt = nil
            isPaused = false
            if let button = statusItem?.button {
                button.image = NSImage(systemSymbolName: "stop.circle.fill",
                                       accessibilityDescription: L10n.t("停止录制", "Stop Recording"))
                button.image?.isTemplate = true
                button.contentTintColor = .systemRed
            }
        }
        updateTitle()
    }

    /// 状态项按钮的无障碍标签 / 值（暂停状态与当前计时同步给 VoiceOver）
    private func updateAccessibility(elapsed: String) {
        guard let button = statusItem?.button else { return }
        button.setAccessibilityLabel(AccessibilityLabels.recordingStatusLabel(paused: isPaused))
        button.setAccessibilityValue(AccessibilityLabels.recordingStatusValue(elapsed: elapsed, paused: isPaused))
    }

    /// 录制结束（停止 / 出错 / 取消）：收起状态项
    func stop() {
        stopTimer()
        startedAt = nil
        isPaused = false
        pausedTotal = 0
        pauseStartedAt = nil
        if let item = statusItem {
            if let button = item.button {
                button.target = nil
                button.action = nil
                button.title = ""
            }
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
    }

    private func updateTitle() {
        guard let startedAt else { return }
        let now = isPaused ? (pauseStartedAt ?? Date()) : Date()
        let elapsed = RecordingGeometry.formatElapsed(max(0, now.timeIntervalSince(startedAt) - pausedTotal))
        statusItem?.button?.title = isPaused
            ? " " + L10n.t("已暂停", "Paused") + " " + elapsed
            : " " + elapsed
        updateAccessibility(elapsed: elapsed)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func didClick() {
        // 右键弹菜单（暂停 / 继续 + 停止），左键直接停止
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            onStop?()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        let pause = NSMenuItem(title: isPaused ? L10n.t("继续录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording"),
                               action: #selector(togglePauseFromMenu), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        let stop = NSMenuItem(title: L10n.t("停止录制", "Stop Recording"),
                              action: #selector(stopFromMenu), keyEquivalent: "")
        stop.target = self
        menu.addItem(stop)
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil   // 用完就摘掉，左键仍然直接停止（不弹菜单）
    }

    @objc private func togglePauseFromMenu() {
        onTogglePause?()
    }

    @objc private func stopFromMenu() {
        onStop?()
    }
}
