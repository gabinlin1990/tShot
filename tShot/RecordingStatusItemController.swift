import Cocoa

/// 录制中的红色停止按钮：**独立的 NSStatusItem**，不和主状态栏图标（相机）耦合。
/// - 显示：红色停止圆点 + 等宽计时 `mm:ss`，只在录制期间出现，录制结束就移除
/// - 点一下 = 停止录制（`onStop` 回调）
/// - 主状态栏图标默认隐藏 / 用户关掉，都不影响它出现
final class RecordingStatusItemController {
    /// 点击红色停止按钮
    var onStop: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var startedAt: Date?

    /// 当前是否正在显示（录制中）
    var isActive: Bool { statusItem != nil }

    /// 录制开始：新建（或复用）独立的红色停止状态项，开始逐 0.5 秒刷新计时
    func start(startedAt: Date) {
        stopTimer()
        self.startedAt = startedAt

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
            button.toolTip = L10n.t("点击停止录制", "Click to stop recording")
        }
        updateTitle()

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateTitle()
        }
    }

    /// 录制结束（停止 / 出错 / 取消）：收起状态项
    func stop() {
        stopTimer()
        startedAt = nil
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
        let elapsed = RecordingGeometry.formatElapsed(Date().timeIntervalSince(startedAt))
        statusItem?.button?.title = " " + elapsed
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func didClick() {
        onStop?()
    }
}
