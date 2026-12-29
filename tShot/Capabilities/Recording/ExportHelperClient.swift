import Darwin
import Foundation
import os

private let exportHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "ExportHelper")

/// 录后裁剪导出的 App 入口：GIF / HEIC 动图走一次性 helper 子进程（`ExportHelper`），
/// 主进程不扛 ImageIO 的逐帧解码 / 整段编码缓冲；MP4 / HEVC 仍在本进程用 AVFoundation 导出。
enum RecordingExport {
    static func trimmed(_ result: RecordingResult, trim: RecordingTrim, format: VideoFormat,
                        onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        guard AnimatedImageContainer.resolve(format) != nil else {
            return try await RecordingTrimmer.trimmed(result, trim: trim, format: format)
        }
        return try await ExportHelperClient.trimmed(result, trim: trim, format: format, onProgress: onProgress)
    }
}

/// 导出 helper 子进程启动 / 通信失败（都归到 `RecordingError.trimFailed` 的「导出子进程出错」）
enum ExportHelperClientError: Error, Equatable {
    /// `Process.run()` 失败（可执行文件不在了 / 权限）
    case launchFailed
    /// helper 没吐终态就退出（崩溃 / 被杀）或终态事件不完整
    case helperFailed
}

/// 主进程侧的导出 helper 客户端：拉起子进程（同一个可执行文件 + `--export-helper` + `TSHOT_EXPORT_HELPER=1`），
/// 把请求写成一行 JSON 进 stdin，读 stdout 的事件行，拿到终态后收掉子进程。
///
/// 生命周期：一次导出起一个 helper（一次性，干完活就退）；取消 → 关 stdin（EOF）+ SIGTERM，
/// 宽限期后仍未退出升级 SIGKILL；helper 崩溃 / 没吐终态就退出 → 按失败收尾并删半成品；
/// 主进程退出时管道关闭，helper 读到 EOF 自己退出，不留孤儿进程。
enum ExportHelperClient {
    /// 取消后等多久仍未退出就升级 SIGKILL（防卡住 SIGTERM 的子进程泄漏）
    static let killGrace: TimeInterval = 0.5

    /// 走 helper 导出 GIF / HEIC 动图（App 里 GIF / HEIC 都从 `RecordingExport` 进来）
    static func trimmed(_ result: RecordingResult, trim: RecordingTrim, format: VideoFormat,
                        onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        try await performTrim(result: result, trim: trim, format: format, executableURL: nil, onProgress: onProgress)
    }

    /// 导出主体（单测可传 `executableURL` 用假 helper 脚本验证成功 / 失败 / 取消路径）：
    /// 校验请求 → 拉起 helper → 收终态事件 → 还原 `RecordingResult`；任何失败都删掉半成品输出文件
    static func performTrim(result: RecordingResult, trim: RecordingTrim, format: VideoFormat,
                            executableURL: URL?, arguments: [String]? = nil,
                            environment: [String: String]? = nil,
                            onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        try Task.checkCancellation()
        let clamped = trim.clamped(to: result.duration)
        guard !clamped.isFull(duration: result.duration) else { return result }

        let outputURL = result.url
            .deletingLastPathComponent()
            .appendingPathComponent("tShot-trim-\(UUID().uuidString).\(format.fileExtension)")
        let request = ExportHelperRequest.make(result: result, trim: clamped, format: format, outputURL: outputURL)
        if let failure = request.validationFailure() {
            throw RecordingError.trimFailed(failure.message)
        }

        let launchURL: URL
        let launchArguments: [String]
        var launchEnvironment = environment
        if let executableURL {
            launchURL = executableURL
            launchArguments = arguments ?? []
        } else {
            let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
            launchURL = executable
            launchArguments = [ExportHelper.flag]
            var env = launchEnvironment ?? ProcessInfo.processInfo.environment
            env[ExportHelper.envKey] = "1"
            launchEnvironment = env
        }

        do {
            let final = try await runHelper(executableURL: launchURL,
                                            arguments: launchArguments,
                                            environment: launchEnvironment,
                                            request: request,
                                            onProgress: onProgress)
            try Task.checkCancellation()
            guard final.event == .completed,
                  let duration = final.duration,
                  let frameCount = final.frameCount else {
                throw RecordingError.trimFailed(final.error ?? L10n.t("导出子进程出错。", "The export helper failed."))
            }
            return RecordingResult(url: outputURL,
                                   duration: duration,
                                   frameCount: frameCount,
                                   pixelSize: RecordingPixelSize(width: final.pixelWidth ?? result.pixelSize.width,
                                                                 height: final.pixelHeight ?? result.pixelSize.height),
                                   audioFrameCount: final.audioFrameCount ?? 0)
        } catch let error as RecordingError {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        } catch {
            exportHelperClientLogger.error("导出 helper 失败: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: outputURL)
            throw RecordingError.trimFailed(L10n.t("导出子进程出错。", "The export helper failed."))
        }
    }

    /// 拉起 helper 跑一次导出，返回它的终态事件（`completed` / `failed`）。
    /// 运行中取消 → 抛 `CancellationError`；helper 没吐终态就退出 / 启动失败 → 抛 `ExportHelperClientError`
    static func runHelper(executableURL: URL, arguments: [String], environment: [String: String]? = nil,
                          request: ExportHelperRequest,
                          onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> ExportHelperMessage {
        let controller = ExportHelperProcessController(executableURL: executableURL,
                                                       arguments: arguments,
                                                       environment: environment,
                                                       onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ExportHelperMessage, Error>) in
                controller.attach(continuation)
                controller.start(request: request)
            }
        } onCancel: {
            controller.cancel()
        }
    }
}

/// 管理一次导出 helper 子进程：写请求 → 读 stdout 的事件行 → 结束（成功 / 失败 / 取消）。
/// 取消 / 崩溃 / 写完请求后 helper 退出各种时窗都由锁与 worker 串行保证 continuation 只 resume 一次。
private final class ExportHelperProcessController: @unchecked Sendable {
    private let executableURL: URL
    private let arguments: [String]
    private let environment: [String: String]?
    private let onProgress: (@Sendable (Double) -> Void)?
    private let killGrace: TimeInterval

    private let process = Process()
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private let workerQueue = DispatchQueue(label: "tShot.ExportHelperClient.worker")
    private let lock = NSLock()
    /// 保护 stdin 写端（写请求与取消时关管道可能在不同线程上）
    private let stdinLock = NSLock()

    private var continuation: CheckedContinuation<ExportHelperMessage, Error>?
    private var stopReason: StopReason?
    private var didFinish = false
    private var killEscalationScheduled = false
    private var killWork: DispatchWorkItem?
    private var lineBuffer = ExportHelperMessageBuffer()

    private enum StopReason {
        case cancelled
    }

    init(executableURL: URL, arguments: [String], environment: [String: String]?,
         killGrace: TimeInterval = ExportHelperClient.killGrace,
         onProgress: (@Sendable (Double) -> Void)?) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
        self.killGrace = killGrace
        self.onProgress = onProgress
    }

    deinit {
        if process.isRunning {
            process.terminate()
        }
    }

    // MARK: - 对外

    func attach(_ continuation: CheckedContinuation<ExportHelperMessage, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func start(request: ExportHelperRequest) {
        workerQueue.async { [self] in
            runWorker(request: request)
        }
    }

    func cancel() {
        requestStop(.cancelled)
    }

    // MARK: - worker（整条导出只在这条串行队列上推进）

    private func runWorker(request: ExportHelperRequest) {
        if currentStopReason() != nil {
            finish(.failure(CancellationError()))
            return
        }

        process.executableURL = executableURL
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        // helper 启动即崩时写请求会命中 EPIPE：抑制 SIGPIPE，让 write 抛错（走「子进程出错」失败路径）而不是杀掉主进程
        _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
        } catch {
            exportHelperClientLogger.error("导出 helper 启动失败: \(error.localizedDescription, privacy: .public)")
            finish(.failure(ExportHelperClientError.launchFailed))
            return
        }
        stopIfRequested()

        // 第一行 = 请求；**不关 stdin**：helper 读到 stdin EOF 会当取消、删半成品退出
        stdinLock.lock()
        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: ExportHelperWire.encodeRequest(request))
        } catch {
            exportHelperClientLogger.error("写导出请求失败（helper 已退出？）")
        }
        stdinLock.unlock()

        var finalMessage: ExportHelperMessage?
        while let message = readMessage() {
            switch message.event {
            case .progress:
                if let progress = message.progress, progress.isFinite {
                    onProgress?(min(max(progress, 0), 1))
                }
            case .completed, .failed:
                finalMessage = message
            case nil:
                break
            }
            if finalMessage != nil { break }
        }

        // 先关 stdin（helper 读到 EOF / 已退出），再等子进程退出，不留僵尸
        closeStdin()
        if process.isRunning {
            process.waitUntilExit()
        }

        if let reason = currentStopReason() {
            finish(.failure(stopFailure(reason)))
            return
        }
        if let finalMessage {
            finish(.success(finalMessage))
        } else {
            exportHelperClientLogger.error("导出 helper 未返回终态就退出（状态 \(self.process.terminationStatus, privacy: .public)）")
            finish(.failure(ExportHelperClientError.helperFailed))
        }
    }

    /// 读下一条完整事件；stdout 关闭（helper 退出）返回 nil
    private func readMessage() -> ExportHelperMessage? {
        while true {
            if let message = lineBuffer.nextMessage() { return message }
            let data = outputPipe.fileHandleForReading.availableData
            if data.isEmpty { return nil }
            lineBuffer.append(data)
        }
    }

    // MARK: - 取消 / 终止

    private func requestStop(_ reason: StopReason) {
        var shouldStop = false
        var scheduleKill = false
        lock.lock()
        if !didFinish {
            if stopReason == nil { stopReason = reason }
            if !killEscalationScheduled {
                killEscalationScheduled = true
                scheduleKill = true
            }
            shouldStop = true
        }
        lock.unlock()
        if shouldStop {
            closeStdin()
            terminateIfRunning()
        }
        if scheduleKill { scheduleKillEscalation() }
    }

    /// 竞态兜底：「检查未取消 → 进程还没 run → cancel 到达 → run 跑起来」
    private func stopIfRequested() {
        lock.lock()
        let shouldStop = !didFinish && stopReason != nil
        lock.unlock()
        if shouldStop {
            closeStdin()
            terminateIfRunning()
            scheduleKillEscalation()
        }
    }

    private func terminateIfRunning() {
        if process.isRunning {
            process.terminate()
        }
    }

    private func closeStdin() {
        stdinLock.lock()
        try? inputPipe.fileHandleForWriting.close()
        stdinLock.unlock()
    }

    private func scheduleKillEscalation() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldKill = !self.didFinish && self.process.isRunning
            let pid = self.process.processIdentifier
            self.lock.unlock()
            if shouldKill {
                exportHelperClientLogger.error("导出 helper 未响应终止信号，升级 SIGKILL（pid \(pid)）")
                _ = kill(pid, SIGKILL)
            }
        }
        lock.lock()
        killWork?.cancel()
        killWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killGrace, execute: work)
    }

    private func currentStopReason() -> StopReason? {
        lock.lock()
        defer { lock.unlock() }
        return stopReason
    }

    private func stopFailure(_ reason: StopReason) -> Error {
        switch reason {
        case .cancelled: return CancellationError()
        }
    }

    private func finish(_ result: Result<ExportHelperMessage, Error>) {
        lock.lock()
        if didFinish {
            lock.unlock()
            return
        }
        didFinish = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
