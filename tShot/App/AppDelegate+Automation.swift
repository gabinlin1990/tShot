import Cocoa
import ObjectiveC
import os

private let automationLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Automation")

/// 关联对象键：扩展里保存「带原始来源的待发队列」。
/// AppDelegate 主类只声明了旧的 `pendingAutomationCommands`，扩展不能新增存储属性，故用关联对象承载。
private var pendingAutomationQueueKey: UInt8 = 0

/// 系统级自动化入口（URL Scheme `tshot://` / 快捷指令 App Intents）的统一路由。
/// 只把解析后的 `AutomationCommand` 派发到现有入口方法（与热键 / 菜单同一套流程），
/// 不复制流程逻辑、不新增输出设置；互斥判断走 `AutomationPolicy` + 各 flow 的 `isBusy`。
extension AppDelegate {
    /// 待发命令队列（命令 + 原始来源），挂在 AppDelegate 实例上，随实例释放。
    private var pendingAutomationQueue: PendingAutomationQueue {
        get {
            (objc_getAssociatedObject(self, &pendingAutomationQueueKey) as? PendingAutomationQueue)
                ?? PendingAutomationQueue()
        }
        set {
            objc_setAssociatedObject(self, &pendingAutomationQueueKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    /// 入队待发命令；超出上限丢最旧并记一条日志。
    private func enqueuePendingAutomation(_ command: AutomationCommand, source: AutomationSource) {
        var queue = pendingAutomationQueue
        if let dropped = queue.enqueue(command, source: source) {
            automationLogger.error("待发自动化命令超过上限 \(queue.capacity, privacy: .public)，丢弃最旧：\(dropped.command.rawValue, privacy: .public)（来源 \(dropped.source.rawValue, privacy: .public)）")
        }
        pendingAutomationQueue = queue
    }

    /// 当前交互流程占用状态（唯一来源：各 flow 自身的 `isBusy`）
    var automationBusyState: AutomationBusyState {
        AutomationBusyState(capture: captureFlow.isBusy,
                            recording: recordingFlow.isBusy,
                            colorPicker: colorPickerFlow.isBusy)
    }

    /// 启动完成收尾：标记就绪，并补发启动期间缓存的命令（冷启动 URL / 快捷指令）
    func flushPendingAutomationCommands() {
        automationReady = true
        var queue = pendingAutomationQueue
        let pending = queue.drain()
        pendingAutomationQueue = queue
        for entry in pending {
            DispatchQueue.main.async { [weak self] in
                self?.dispatchAutomation(entry.command, source: entry.source)
            }
        }
    }

    /// 系统把 `tshot://...` 交给 App（已运行直接派发；未启动先缓存，didFinish 后补发）
    func handleAutomationURL(_ url: URL) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleAutomationURL(url) }
            return
        }
        switch AutomationURLParser.command(from: url) {
        case .success(let command):
            if automationReady {
                dispatchAutomation(command, source: .url)
            } else {
                enqueuePendingAutomation(command, source: .url)
            }
        case .failure(let error):
            reportAutomationError(error)
        }
    }

    /// 快捷指令（App Intents）入口：返回错误给快捷指令界面展示；成功返回 nil。
    /// 未就绪时命令仍入队等启动完成补发，但返回 `.appNotReady` 让快捷指令明确显示“尚未准备好”，不再假成功。
    @discardableResult
    func handleAutomationFromShortcut(_ command: AutomationCommand) -> AutomationError? {
        guard Thread.isMainThread else { return .appNotReady }
        if !automationReady {
            enqueuePendingAutomation(command, source: .shortcut)
            return .appNotReady
        }
        return dispatchAutomation(command, source: .shortcut)
    }

    @discardableResult
    private func dispatchAutomation(_ command: AutomationCommand, source: AutomationSource) -> AutomationError? {
        if let rejection = AutomationPolicy.rejection(for: command, busy: automationBusyState) {
            automationLogger.info("自动化命令被拒绝：\(command.rawValue, privacy: .public)（流程占用）")
            if source == .url { reportAutomationError(rejection) }
            return rejection
        }
        switch command {
        case .capture:
            startCapture()
        case .captureFullScreen:
            startFullScreenCapture()
        case .captureWindow:
            startWindowCapture()
        case .ocr:
            startOCR()
        case .colorPicker:
            startColorPicker()
        case .pinLatest:
            pinLatestScreenshot()
        case .history:
            openHistoryWindow()
        case .repeatLast:
            repeatLastCapture()
        }
        automationLogger.info("自动化命令已派发：\(command.rawValue, privacy: .public)")
        return nil
    }

    private func reportAutomationError(_ error: AutomationError) {
        automationLogger.error("自动化入口错误：\(error.localizedDescription, privacy: .public)")
        DispatchQueue.main.async {
            NSSound.beep()
            AutomationToastPresenter.shared.show(
                message: error.errorDescription ?? L10n.t("自动化命令无法执行", "Unable to run automation command")
            )
        }
    }
}
