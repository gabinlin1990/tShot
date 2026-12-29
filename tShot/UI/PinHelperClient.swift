import Cocoa
import Darwin
import Foundation
import os

private let pinHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "PinHelper")

/// 主进程侧的贴图 helper 客户端：拉起子进程（同一个可执行文件 + `--pin-helper` + `TSHOT_PIN_HELPER=1`），
/// 走 JSON Lines（`PinHelperWire`）发命令 / 收事件，把回调统一送主线程。
///
/// 生命周期：第一次贴图时懒启动（`PinManager.ensureClient`）；helper 空退出或被关掉后
/// `onExit` 回主线程，`PinManager` 清空镜像并在下次贴图时重新拉起。
final class PinHelperClient {
    /// helper 事件（主线程回调）
    var onEvent: ((PinHelperMessage) -> Void)?
    /// helper 进程退出 / 启动失败（主线程回调，只调一次）
    var onExit: (() -> Void)?

    /// 单测注入的假 helper（可执行文件 / 参数 / 环境）；nil = 默认拉自家可执行文件的 `--pin-helper`
    private let launch: (executableURL: URL, arguments: [String], environment: [String: String])?
    private let process = Process()
    /// stdin 写端（dup 裸 fd + 串行写队列；`send` / `stop` 都走它，不再碰 NSFileHandle）
    private let stdin = HelperStdinChannel()
    private let outputPipe = Pipe()
    /// 串行切行（增量解析的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.PinHelperClient.read")
    private var lineBuffer = PinHelperLineBuffer()
    private var exited = false

    init() {
        launch = nil
    }

    /// 单测用：指定假 helper 可执行文件 / 参数 / 环境（不拉自家 `--pin-helper`）
    init(executableURL: URL, arguments: [String] = [], environment: [String: String] = [:]) {
        launch = (executableURL, arguments, environment)
    }

    /// 启动 helper 并开始读它的事件；启动失败也走 `onExit`，调用方只需按一条路径清理
    func run() {
        if let launch {
            process.executableURL = launch.executableURL
            process.arguments = launch.arguments
            process.environment = launch.environment
        } else {
            process.executableURL = Bundle.main.executableURL
            process.arguments = [PinHelperProtocol.flag]
            var environment = ProcessInfo.processInfo.environment
            environment[PinHelperProtocol.envKey] = "1"
            process.environment = environment
        }
        process.standardInput = stdin.inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.notifyExit() }
        }

        do {
            try process.run()
        } catch {
            pinHelperClientLogger.error("贴图 helper 启动失败: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { [weak self] in self?.notifyExit() }
            return
        }
        stdin.attach(queueLabel: "tShot.PinHelperClient.write")

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // EOF：剩下的交给 terminationHandler
                handle.readabilityHandler = nil
                return
            }
            self?.consume(data)
        }
    }

    /// 外观设置变化：通知已运行的贴图 helper 重新应用外观并重画贴图窗（没跑就不发，下次拉起会读同一份设置）
    func appearanceChanged() {
        guard process.isRunning else { return }
        send(PinHelperMessage(command: .appearanceChanged))
    }

    /// 发一条命令给 helper（主线程调用；排进写通道 FIFO，写失败 / 已关闭直接丢弃 —— helper 已经没了就交给 `onExit` 清理）
    func send(_ message: PinHelperMessage) {
        stdin.send(PinHelperWire.encode(message))
    }

    /// 关掉 helper 的 stdin（它读到 EOF 自己退出），停止读事件。
    /// 关闭排在写通道里：之前 `send` 的命令（比如刚发的 `clampToScreens`）一定先写完，再关管道。
    func stop() {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
    }

    deinit {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
        // 兜底：还没退的 helper 直接收掉（正常路径靠 stdin EOF 自退）
        if process.isRunning {
            process.terminate()
        }
    }

    // MARK: - 私有

    private func consume(_ data: Data) {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.lineBuffer.append(data)
            var messages: [PinHelperMessage] = []
            while let message = self.lineBuffer.nextMessage() {
                messages.append(message)
            }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for message in messages {
                    self.onEvent?(message)
                }
            }
        }
    }

    private func notifyExit() {
        guard !exited else { return }
        exited = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        onExit?()
    }
}
