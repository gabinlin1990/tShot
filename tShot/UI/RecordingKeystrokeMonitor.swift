import Cocoa
import os

private let keystrokeLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordingKeystroke")

/// 录制中「键盘按键显示」的按键来源：全局 + 本地 NSEvent 监听（监听不拦截事件，按键照常传给前台 App）。
/// 读到 keyDown 后用 `KeystrokeFormatter` 拼成显示文字写进 `RecordingOverlayState`，由合成器烧进画面。
/// 全局监听需要「输入监控 / 辅助功能」授权；拿不到监听时不报错，只是不显示按键。
final class RecordingKeystrokeMonitor {
    private let overlay: RecordingOverlayState
    private var globalMonitor: Any?
    private var localMonitor: Any?

    init(overlay: RecordingOverlayState) {
        self.overlay = overlay
    }

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.record(event)
        }
        // 本地监听：tShot 自己的窗口是 key 时也能记到按键（返回事件不拦截）
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.record(event)
            return event
        }
        if globalMonitor == nil {
            keystrokeLogger.info("全局键盘监听不可用（未授权输入监控 / 辅助功能），本次录制只记录 tShot 内的按键")
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func record(_ event: NSEvent) {
        guard let label = KeystrokeFormatter.label(keyCode: event.keyCode,
                                                   characters: event.charactersIgnoringModifiers,
                                                   modifierRaw: event.modifierFlags.rawValue) else { return }
        overlay.addKeystroke(KeystrokeEntry(label: label, timestamp: Date()))
    }
}
