import Carbon.HIToolbox
import Cocoa
import CoreGraphics
import os

private let keystrokeLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordingKeystroke")

/// 录制中「键盘按键显示」的按键来源：全局 + 本地 NSEvent 监听（监听不拦截事件，按键照常传给前台 App）。
/// 读到 keyDown 后用 `KeystrokeFormatter` 拼成显示文字写进 `RecordingOverlayState`，由合成器烧进画面。
///
/// 隐私提醒：全局键盘监听能读到本机**所有 App** 的按键输入（包括密码、聊天内容等敏感按键）。
/// 只有用户显式打开「按键显示」才会启用，且只把格式化后的键名画进录屏画面，不落盘原文；
/// 安全输入模式（密码框 / 系统授权弹窗）下直接跳过不记录。全局监听需要「输入监控」授权
/// （`CGPreflightListenEventAccess()`），未授权时 `NSEvent` 也可能返回非 nil token 但永不回调，
/// 所以必须先预检授权，不能靠 token 是否为空判断可用性。
final class RecordingKeystrokeMonitor {
    /// 全局监听状态（可查 / 日志诊断用）
    enum GlobalListenStatus: Equatable {
        /// 尚未启动或已停止
        case idle
        /// 全局 + 本地监听都已装上
        case listening
        /// 未授权「输入监控」，只装了本地监听
        case notAuthorized
        /// 已授权但系统仍未给到全局监听，只装了本地监听
        case unavailable
    }

    private let overlay: RecordingOverlayState
    private var globalMonitor: Any?
    private var localMonitor: Any?
    /// 当前全局监听状态（可查）
    private(set) var globalListenStatus: GlobalListenStatus = .idle
    var isGlobalListening: Bool { globalListenStatus == .listening }

    /// 只查询输入监控授权，不弹系统框（单测 / 诊断 / 流程层预检共用）
    static var isInputMonitoringAuthorized: Bool {
        CGPreflightListenEventAccess()
    }

    /// 整个 App 进程只提示一次，避免每次录屏都弹窗
    private static var didPresentAuthorizationNotice = false

    init(overlay: RecordingOverlayState) {
        self.overlay = overlay
    }

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        // 先预检输入监控授权：未授权时 addGlobalMonitorForEvents 仍可能返回非 nil token，
        // 但回调永远不会触发；不能把它当「已监听成功」。
        if Self.isInputMonitoringAuthorized {
            // 注意：全局监听取所有 App 的按键，含密码等敏感按键；仅在本机录制时使用、不拦截事件，
            // 安全输入模式下由 record(_:) 直接丢弃。
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                self?.record(event)
            }
            if globalMonitor == nil {
                globalListenStatus = .unavailable
                keystrokeLogger.error("已获输入监控授权但全局键盘监听创建失败，本次录制只记录 tShot 窗口内按键")
            } else {
                globalListenStatus = .listening
                keystrokeLogger.info("全局键盘监听已启用（含敏感按键；安全输入模式不记录）")
            }
        } else {
            globalMonitor = nil
            globalListenStatus = .notAuthorized
            keystrokeLogger.notice("输入监控未授权（CGPreflightListenEventAccess=false），全局键盘监听未启用；本次录制只记录 tShot 窗口内按键")
        }
        // 本地监听：tShot 自己的窗口是 key 时也能记到按键（返回事件不拦截）
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.record(event)
            return event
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
        globalListenStatus = .idle
    }

    /// 未授权时在「开始录制前」提示一次（整个进程只提示一次）：引导去系统设置；
    /// 本次录制继续，但会关掉按键显示（画面 / 声音照常录）。
    /// 调用方负责在弹窗前收起盖不住的浮层（控制条）。
    /// - Returns: true = 用户点了「打开系统设置」（已打开设置页）；false = 「继续录制」/ 之前已提示过
    @discardableResult
    static func presentAuthorizationNoticeOnce() -> Bool {
        guard !isInputMonitoringAuthorized, !didPresentAuthorizationNotice else { return false }
        didPresentAuthorizationNotice = true
        keystrokeLogger.notice("首次提示用户开启输入监控权限")
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“输入监控”权限", "Input Monitoring permission needed")
        alert.informativeText = L10n.t("""
            tShot 没有读取全局键盘按键的权限，本次录制会关闭「按键显示」（画面和声音照常录制）。

            如需在录制中显示其它 App 的按键，请在 系统设置 → 隐私与安全性 → 输入监控 中勾选 tShot（可能需要重新打开 tShot）。
            """, """
            tShot can't read keystrokes from other apps, so key display will be turned off for this recording (screen and audio are still recorded as usual).

            To show keys pressed in other apps during recording, enable tShot in System Settings → Privacy & Security → Input Monitoring (you may need to reopen tShot).
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("继续录制", "Continue"))
        // 控制条 / 红框在 helper 的 screenSaver+1 层级：弹窗抬到遮罩之上才不会被盖住
        if AlertPresentation.runModalAboveOverlay(alert) == .alertFirstButtonReturn {
            openInputMonitoringSettings()
            return true
        }
        return false
    }

    private static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    private func record(_ event: NSEvent) {
        // 安全输入模式（密码框 / 锁屏 / 系统授权弹窗）下系统会禁止读取按键；
        // 这里再显式兜底跳过，避免任何敏感按键进入 overlay 被烧进视频。
        guard !IsSecureEventInputEnabled() else { return }
        guard let label = KeystrokeFormatter.label(keyCode: event.keyCode,
                                                   characters: event.charactersIgnoringModifiers,
                                                   modifierRaw: event.modifierFlags.rawValue) else { return }
        overlay.addKeystroke(KeystrokeEntry(label: label, timestamp: Date()))
    }
}
