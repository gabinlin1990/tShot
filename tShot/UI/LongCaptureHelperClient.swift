import Cocoa
import Darwin
import Foundation
import os

private let longCaptureHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCaptureHelper")

/// 主进程侧的长截图 helper 客户端：拉起子进程（同一个可执行文件 + `--longcapture-helper` +
/// `TSHOT_LONGCAPTURE_HELPER=1`），走 JSON Lines（`LongCaptureHelperWire`）发命令 / 收事件，
/// 把回调统一送主线程；`export` 请求按 requestID 配对成 async 调用。
///
/// 生命周期：`LongCaptureController.start()` 建一个客户端并 `run()`；`finish()` 发 `stop` 后 `stop()`
/// 关掉 stdin（helper 读到 EOF 自己退出）。helper 意外退出 → 先在等的导出请求全部以 `nil` 结束，
/// 再回主线程调 `onExit`（`LongCaptureController` 据此收尾并弹错）。
///
/// 线程约定：所有公开方法 / 回调都在**主线程**使用（`onEvent` / `onExit` 都由主队列投递）。
final class LongCaptureHelperClient {
    /// helper 事件（主线程回调；`exported` / `exportFailed` 由客户端内部消费，不转发）
    var onEvent: ((LongCaptureHelperMessage) -> Void)?
    /// helper 进程退出 / 启动失败（主线程回调，只调一次）
    var onExit: (() -> Void)?

    private let process = Process()
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    /// 有序写 stdin（写与关闭同队列串行，关掉之后来的消息丢弃）；进程起来后建立
    private var writeChannel: LongCaptureHelperWriteChannel?
    /// `stop()` 只在主线程调用，重复调用幂等
    private var stopped = false
    /// 串行切行（增量解析的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.LongCaptureHelperClient.read")
    private var lineBuffer = LongCaptureHelperLineBuffer()
    private var exited = false
    /// 导出请求表（只在主线程读写）
    private var exportTable = LongCaptureHelperExportTable()
    /// 等待导出回包的 continuation（只在主线程读写；requestID → continuation）
    private var exportContinuations: [Int: CheckedContinuation<URL?, Never>] = [:]

    /// 启动 helper 并开始读它的事件；启动失败也走 `onExit`，调用方只需按一条路径清理
    func run() {
        process.executableURL = Bundle.main.executableURL
        process.arguments = [LongCaptureHelperProtocol.flag]
        var environment = ProcessInfo.processInfo.environment
        environment[LongCaptureHelperProtocol.envKey] = "1"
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
            longCaptureHelperClientLogger.error("长截图 helper 启动失败: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { [weak self] in self?.notifyExit() }
            return
        }

        installWriteChannel()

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

    /// 把 stdin 写端交给 `LongCaptureHelperWriteChannel`：dup 一份自己管（`CLOEXEC` 别让 helper
    /// 继承写端，否则关了管道它也看不到 EOF；`NOSIGPIPE` 让对端没了时写只是失败），
    /// `Pipe` 自带的写端立刻关掉 —— 之后写 / 关都只走 writeChannel，不再碰 `NSFileHandle`。
    private func installWriteChannel() {
        // `stop()` 已经关过管道（极端时序）：没东西可装，消息也不会再发
        guard !stopped else { return }
        let duplicate = dup(inputPipe.fileHandleForWriting.fileDescriptor)
        guard duplicate >= 0 else {
            // 复制失败：保留 Pipe 自带的写端，stop() / deinit 走 `else` 分支把它关掉（消息丢弃）
            longCaptureHelperClientLogger.error("复制 stdin 写端失败（errno \(errno, privacy: .public)）")
            return
        }
        _ = fcntl(duplicate, F_SETFD, FD_CLOEXEC)
        try? inputPipe.fileHandleForWriting.close()
        writeChannel = LongCaptureHelperWriteChannel(fd: duplicate)
        if stopped { writeChannel?.close() }
    }

    /// 发一条命令给 helper（主线程调用；写失败 / 已关闭 / helper 已经没了都静默忽略，交给 `onExit` 清理）
    func send(_ message: LongCaptureHelperMessage) {
        let data = LongCaptureHelperWire.encode(message)
        writeChannel?.send(data)
    }

    /// 请求 helper 把当前画布导出成 PNG 到 `url`；成功返回文件 URL，失败 / helper 退出返回 nil。
    /// 主线程调用（`LongCaptureController` 的 @MainActor 导出流程里）。
    func requestExport(to url: URL) async -> URL? {
        let requestID = exportTable.makeRequest()
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            exportContinuations[requestID] = continuation
            send(LongCaptureHelperMessage(command: .export, requestID: requestID, path: url.path))
        }
    }

    /// 关掉 helper 的 stdin（它读到 EOF 自己退出），停止读事件；还在等回包的导出请求全部以 nil 结束。
    /// 关闭排进写通道队列：之前 `send(...)` 的消息（包括 `finish()` 里的 `stop`）一定先写完才关管道；
    /// 重复调用幂等。
    func stop() {
        guard !stopped else { return }
        stopped = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        if let writeChannel {
            writeChannel.close()
        } else {
            try? inputPipe.fileHandleForWriting.close()
        }
        failPendingExports()
    }

    deinit {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        if let writeChannel {
            writeChannel.close()
        } else if !stopped {
            try? inputPipe.fileHandleForWriting.close()
        }
        failPendingExports()
        // 兜底：还没退的 helper 直接收掉（正常路径靠 stdin EOF 自退）
        if process.isRunning {
            process.terminate()
        }
    }

    /// 主线程：把还没回包的导出请求全部以 nil 结束（不能让主进程的导出 Task 永远挂着）
    private func failPendingExports() {
        for requestID in exportTable.failAll() {
            exportContinuations.removeValue(forKey: requestID)?.resume(returning: nil)
        }
    }

    // MARK: - 私有

    private func consume(_ data: Data) {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.lineBuffer.append(data)
            var messages: [LongCaptureHelperMessage] = []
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

    /// 主线程：导出回包按 requestID 唤醒等待方；其余事件转给 `onEvent`
    private func dispatch(_ message: LongCaptureHelperMessage) {
        switch message.event {
        case .exported?, .exportFailed?:
            guard let requestID = message.requestID, exportTable.resolve(requestID),
                  let continuation = exportContinuations.removeValue(forKey: requestID) else { return }
            let url = message.event == .exported ? message.path.map { URL(fileURLWithPath: $0) } : nil
            continuation.resume(returning: url)
        default:
            onEvent?(message)
        }
    }

    private func notifyExit() {
        guard !exited else { return }
        exited = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        // 还在等导出的调用全部以失败结束（不能把主进程的导出 Task 永远挂着）
        failPendingExports()
        onExit?()
    }
}
