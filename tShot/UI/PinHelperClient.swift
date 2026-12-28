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

    private let process = Process()
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    /// 串行写 stdin（命令按顺序落进管道）
    private let writeQueue = DispatchQueue(label: "tShot.PinHelperClient.write")
    /// 串行切行（增量解析的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.PinHelperClient.read")
    private var lineBuffer = PinHelperLineBuffer()
    private var exited = false

    /// 启动 helper 并开始读它的事件；启动失败也走 `onExit`，调用方只需按一条路径清理
    func run() {
        process.executableURL = Bundle.main.executableURL
        process.arguments = [PinHelper.flag]
        var environment = ProcessInfo.processInfo.environment
        environment[PinHelper.envKey] = "1"
        process.environment = environment
        process.standardInput = inputPipe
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

    /// 发一条命令给 helper（主线程调用；写失败忽略 —— helper 已经没了就交给 `onExit` 清理）
    func send(_ message: PinHelperMessage) {
        let data = PinHelperWire.encode(message)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.inputPipe.fileHandleForWriting.write(contentsOf: data)
            } catch {
                pinHelperClientLogger.error("写 helper stdin 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 关掉 helper 的 stdin（它读到 EOF 自己退出），停止读事件
    func stop() {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        try? inputPipe.fileHandleForWriting.close()
    }

    deinit {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        try? inputPipe.fileHandleForWriting.close()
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
