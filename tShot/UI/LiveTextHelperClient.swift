import Cocoa
import Darwin
import Foundation
import os

private let liveTextHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot",
                                               category: "LiveTextHelper")

/// 主进程侧的选字 helper 客户端：拉起子进程（同一个可执行文件 + `--livetext-helper <requestPath>`
/// + `TSHOT_LIVETEXT_HELPER=1`），读它 stdout 的 JSON Lines 事件（`LiveTextHelperEvent`），
/// 退出时回调 `onExit`（主线程，只调一次）。
///
/// 生命周期：
/// - 创建方先写好私有工作目录（请求 JSON + 裁剪图），再 `run(requestPath:)`；
/// - 用户 Esc / 点外 / 复制后 0.3s / 空闲 30s → helper 自己退出 → `onExit`（主进程删工作目录）；
/// - 主进程退出或 `stop()` → 关 stdin 管道（`HelperStdinChannel`）→ helper 读到 EOF 立刻退出；
/// - `deinit` 兜底关 stdin / terminate，绝不留孤儿进程。
///
/// 选字 helper 是一次性的：同一时间只跑一个，不需要向它发命令。
final class LiveTextHelperClient {
    /// helper 事件（主线程回调）
    var onEvent: ((LiveTextHelperEvent) -> Void)?
    /// helper 进程退出 / 启动失败（主线程回调，只调一次）
    var onExit: (() -> Void)?

    /// 单测注入的假 helper（可执行文件 / 参数 / 环境）；nil = 默认拉自家可执行文件的 `--livetext-helper`
    private let launch: (executableURL: URL, arguments: [String], environment: [String: String])?
    private let process = Process()
    /// stdin 写端（只用来维持管道：主进程活着管道就开着，关闭 / 主进程没了 helper 读到 EOF 立刻退出）
    private let stdin = HelperStdinChannel()
    private let outputPipe = Pipe()
    /// 串行切行（增量解析缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.LiveTextHelperClient.read")
    private var lineBuffer = LiveTextHelperLineBuffer()
    private var exited = false
    private var launched = false
    /// 主进程主动 `stop()` / `terminate()` 关掉了它（正常收尾，不该按「启动失败 / 意外退出」报错）
    private(set) var wasStoppedByUs = false
    /// 退出信息（`launched == false` / 还没退出时为 nil）：退出码与是否被信号终止
    private(set) var exitStatus: Int32?
    private(set) var exitedBySignal = false

    init() {
        launch = nil
    }

    /// 单测用：指定假 helper 可执行文件 / 参数 / 环境（不拉自家 `--livetext-helper`）
    init(executableURL: URL, arguments: [String] = [], environment: [String: String] = [:]) {
        launch = (executableURL, arguments, environment)
    }

    /// 启动 helper 并开始读它的事件；启动失败也走 `onExit`，调用方只需按一条路径清理
    func run(requestPath: String) {
        if let launch {
            process.executableURL = launch.executableURL
            process.arguments = launch.arguments
            process.environment = launch.environment
        } else {
            guard let executable = Bundle.main.executableURL else {
                DispatchQueue.main.async { [weak self] in self?.notifyExit() }
                return
            }
            process.executableURL = executable
            process.arguments = [LiveTextHelperProtocol.flag, requestPath]
            var environment = ProcessInfo.processInfo.environment
            environment[LiveTextHelperProtocol.envKey] = "1"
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
            liveTextHelperClientLogger.error("选字 helper 启动失败: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { [weak self] in self?.notifyExit() }
            return
        }
        launched = true
        stdin.attach(queueLabel: "tShot.LiveTextHelperClient.write")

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

    /// 关掉 helper 的 stdin（它读到 EOF 自己退出），停止读事件
    func stop() {
        wasStoppedByUs = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
    }

    /// 兜底强杀（正常路径靠 stdin EOF 自退）
    func terminate() {
        stop()
        if process.isRunning { process.terminate() }
    }

    deinit {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
        if process.isRunning { process.terminate() }
    }

    // MARK: - 私有

    private func consume(_ data: Data) {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.lineBuffer.append(data)
            var events: [LiveTextHelperEvent] = []
            while let event = self.lineBuffer.nextEvent() {
                events.append(event)
            }
            guard !events.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for event in events {
                    self.onEvent?(event)
                }
            }
        }
    }

    private func notifyExit() {
        guard !exited else { return }
        exited = true
        if launched {
            exitStatus = process.terminationStatus
            exitedBySignal = process.terminationReason == .uncaughtSignal
        }
        outputPipe.fileHandleForReading.readabilityHandler = nil
        onExit?()
    }
}
