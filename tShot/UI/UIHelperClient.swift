import Cocoa
import Darwin
import Foundation
import os

private let uiHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "UIHelper")

/// 主进程侧的 ui-helper 客户端：按需拉起子进程（同一个可执行文件 + `--ui-helper` + `TSHOT_UI_HELPER=1`），
/// 走 JSON Lines（`UIHelperWire`）发命令 / 收事件，把回调统一送主线程。
///
/// 生命周期：
/// - 第一次要开设置 / 历史 / 引导 / OCR 结果面板时才懒启动（`startIfNeeded`）；
/// - 一个 ui-helper 承载全部四个窗口（共享一次 AppKit 首窗缓存）；
/// - helper 在最后一个窗口关闭 `UIHelperProtocol.idleExitDelay` 秒后自己退出 → `terminationHandler`
///   回主线程清理进程引用，下次再开窗口时 `startIfNeeded` 重新拉起；
/// - 主进程退出：`shutdown()` 关掉 stdin，helper 读到 EOF 立即退出；
/// - helper 崩了 / 被杀了：`onExit` 回主线程（主进程不崩不卡，下次开窗重新拉起）。
final class UIHelperClient {
    /// 主进程全局唯一一份（AppDelegate 启动时接管 `onEvent`，OCR 服务等直接发命令）
    static let shared = UIHelperClient()

    /// helper 事件（主线程回调）：返回非 nil = 要给这条带 `requestID` 的 event 回一条 `response`
    var onEvent: ((UIHelperMessage) -> UIHelperReply?)?
    /// helper 进程退出 / 启动失败（主线程回调）
    var onExit: (() -> Void)?

    /// 当前这一代 helper 进程（nil = 没在跑）
    private var process: Process?
    private var stdin: HelperStdinChannel?
    private var outputPipe: Pipe?
    /// 主进程正在退出：之后不再拉起 / 发送
    private var shuttingDown = false
    /// 串行切行（增量解析的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.UIHelperClient.read")
    private var lineBuffer = UIHelperLineBuffer()

    private init() {}

    /// helper 是否正跑着（只读主线程）
    var isRunning: Bool { process != nil }

    // MARK: - 启动 / 发送

    /// 发一条命令给 helper；没在跑就先拉起来
    func send(_ message: UIHelperMessage) {
        guard !shuttingDown else { return }
        startIfNeeded()
        guard let stdin else {
            uiHelperClientLogger.error("ui-helper 未启动，命令丢弃: \(String(describing: message.command), privacy: .public)")
            return
        }
        stdin.send(UIHelperWire.encode(message))
    }

    /// 暂存变了：只在 helper 正跑着时告诉它（没开窗口就别为这个把 helper 拉起来）
    func notifyShelfChanged() {
        guard !shuttingDown, process != nil else { return }
        stdin?.send(UIHelperWire.encode(UIHelperMessage(command: .shelfDidChange)))
    }

    /// 关掉 helper 的 stdin（它读到 EOF 自己退出）；主进程退出收尾用，之后不再拉起
    func shutdown() {
        shuttingDown = true
        stdin?.close()
    }

    // MARK: - 常用命令

    func openSettings(page: String? = nil) {
        send(UIHelperMessage(command: .openSettings, page: page))
    }

    func openHistory() {
        send(UIHelperMessage(command: .openHistory))
    }

    func openGuide() {
        send(UIHelperMessage(command: .openGuide))
    }

    // MARK: - 私有

    /// 拉起一份新的 helper（主线程调用）
    private func startIfNeeded() {
        guard process == nil else { return }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [UIHelperProtocol.flag]
        var environment = ProcessInfo.processInfo.environment
        environment[UIHelperProtocol.envKey] = "1"
        child.environment = environment
        let inputChannel = HelperStdinChannel()
        let output = Pipe()
        child.standardInput = inputChannel.inputPipe
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { self?.handleTermination(finished) }
        }
        do {
            try child.run()
        } catch {
            uiHelperClientLogger.error("ui-helper 启动失败: \(error.localizedDescription, privacy: .public)")
            inputChannel.close()
            DispatchQueue.main.async { [weak self] in self?.notifyExit() }
            return
        }
        inputChannel.attach(queueLabel: "tShot.UIHelperClient.write")
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // EOF：剩下的交给 terminationHandler
                handle.readabilityHandler = nil
                return
            }
            self?.consume(data)
        }
        process = child
        stdin = inputChannel
        outputPipe = output
    }

    /// helper 退出（自己空退出 / 崩溃 / 被杀 / 启动失败）：清掉这一代的引用，下次用到重新拉起
    private func handleTermination(_ finished: Process) {
        guard finished === process else { return }
        cleanUp()
        notifyExit()
    }

    private func notifyExit() {
        onExit?()
    }

    private func cleanUp() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        stdin?.close()
        process = nil
        stdin = nil
        outputPipe = nil
        readQueue.sync { lineBuffer = UIHelperLineBuffer() }
    }

    /// 从 stdout 读到的字节（读队列）：切行 → 逐条送主线程
    private func consume(_ data: Data) {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.lineBuffer.append(data)
            var messages: [UIHelperMessage] = []
            while let message = self.lineBuffer.nextMessage() {
                messages.append(message)
            }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for message in messages {
                    self.dispatch(message)
                }
            }
        }
    }

    /// 把事件交给主进程处理；带 `requestID` 的再把回应发回去（`response`）
    private func dispatch(_ message: UIHelperMessage) {
        guard let reply = onEvent?(message) else { return }
        guard let response = UIHelperMessage.response(to: message, reply: reply) else { return }
        send(response)
    }

    deinit {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        stdin?.close()
    }
}
