import Cocoa
import Darwin
import Foundation
import os

private let recordHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordHelper")

/// 主进程侧的录屏 helper 客户端：拉起子进程（同一个可执行文件 + `--record-helper` + `TSHOT_RECORD_HELPER=1`），
/// 走 JSON Lines（`RecordHelperWire`）发命令 / 收事件。对外的属性与方法跟 `ScreenRecorder` 一一对应，
/// `RecordingFlowController` 只是把 `ScreenRecorder.live(overlay:)` 换成 `RecordHelperClient.live(overlay:)`，
/// 控制条 / 状态栏 / 录后预览 / 错误提示流程不变。
///
/// 生命周期（一段录制一个客户端 = 一个 helper 子进程）：
/// - `start` 时懒拉起 helper；start / stop / cancel 都是请求-回应（按请求 id 配对）；
/// - 停止 / 取消收尾完成后自动关掉 helper 的 stdin（helper 读到 EOF 退出，内存全还给系统）；
/// - helper 意外退出（被 kill / 崩溃）：在途的 start / stop 以 `.helperUnavailable` 失败；
///   录制中丢进程回调 `onStreamFailure`（流程立刻走停止收尾并弹一次错）；
/// - 释放（`deinit`）兜底关闭 stdin + terminate，不留孤儿进程。
///
/// 线程约定：所有公开方法 / 回调都在主线程（`RecordingFlowController` 是 `@MainActor`；helper 事件统一送主线程）。
final class RecordHelperClient {
    /// 录制中抓屏流异常结束 / helper 意外退出（主线程回调；与 `ScreenRecorder.onStreamFailure` 同语义）
    var onStreamFailure: ((RecordingError) -> Void)?
    /// 输入音量峰值（主线程回调；由 helper 转发，0...1）
    var onAudioLevel: ((Float) -> Void)?

    /// 主进程的叠加层状态柜（标注 / 按键变化同步给 helper；摄像头帧由 helper 自己采）
    private let overlay: RecordingOverlayState
    /// 单测注入的假 helper（可执行文件 / 参数 / 环境）；nil = 默认拉自家可执行文件的 `--record-helper`
    private let launch: (executableURL: URL, arguments: [String], environment: [String: String])?
    private var state = RecordHelperSessionState()
    private let process = Process()
    /// stdin 写端（dup 裸 fd + 串行写队列；`send` / `closeHelper` 都走它，不再碰 NSFileHandle）
    private let stdin = HelperStdinChannel()
    private let outputPipe = Pipe()
    /// 串行切行（增量解析的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.RecordHelperClient.read")
    private var lineBuffer = RecordHelperLineBuffer()
    private var launched = false
    private var exited = false
    /// 我们已经主动关掉 helper 的 stdin（正常收尾）：之后的进程退出不算异常
    private var closedByUs = false
    /// 启动失败 / helper 意外退出的原因（`stop` 没在录时要把它抛给上层，而不是报「没在录制」被当正常取消）
    private var launchFailure: String?
    private var failureError: RecordingError?

    // 等回应的 continuation（按请求 id 配对）
    private var pendingStarts: [Int: CheckedContinuation<Void, Error>] = [:]
    private var pendingStops: [Int: CheckedContinuation<RecordingResult, Error>] = [:]
    private var pendingCancels: [Int: CheckedContinuation<Void, Never>] = [:]

    init(overlay: RecordingOverlayState) {
        self.overlay = overlay
        self.launch = nil
        // 主进程改了标注 / 按键（UI 主线程）就同步给 helper
        overlay.onChange = { [weak self] annotations, keystrokes in
            self?.sendOverlay(annotations: annotations, keystrokes: keystrokes)
        }
    }

    /// 单测用：指定假 helper 可执行文件 / 参数 / 环境（不拉自家 `--record-helper`）
    init(overlay: RecordingOverlayState, executableURL: URL,
         arguments: [String] = [], environment: [String: String] = [:]) {
        self.overlay = overlay
        self.launch = (executableURL, arguments, environment)
        overlay.onChange = { [weak self] annotations, keystrokes in
            self?.sendOverlay(annotations: annotations, keystrokes: keystrokes)
        }
    }

    deinit {
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
        // 兜底：还没退的 helper 直接收掉（正常路径靠 stdin EOF 自退）
        if process.isRunning {
            process.terminate()
        }
    }

    // MARK: - 对外接口（与 ScreenRecorder 同名同语义）

    var isRecording: Bool { state.isRecording }
    var isPaused: Bool { state.isPaused }
    var microphoneStartFailureDescription: String? { state.microphoneFailure }
    var cameraStartFailureDescription: String? { state.cameraFailure }
    var streamFailureDescription: String? { state.streamFailure }

    func start(region: RecordingRegion,
               outputURL: URL,
               options: RecordingOptions = .default,
               format: VideoFormat = .mp4,
               gifSampleRate: Int = RecordingGeometry.defaultGIFSampleRate) async throws {
        let id = state.beginStart()
        if let failureError {
            _ = state.completeStart(id: id, ok: false, error: RecordHelperErrorPayload(error: failureError),
                                    microphoneFailure: nil, cameraFailure: nil)
            throw failureError
        }
        guard ensureRunning() else {
            let message = launchFailure ?? L10n.t("无法启动录屏子进程", "Could not start the recording process")
            let error = RecordingError.helperUnavailable(message)
            _ = state.completeStart(id: id, ok: false, error: RecordHelperErrorPayload(error: error),
                                    microphoneFailure: nil, cameraFailure: nil)
            failureError = error
            throw error
        }
        // 随 start 一起带上当前叠加内容（正常是空的；保证先于 start 改的标注 / 按键不丢）
        let content = overlay.exportedContent()
        send(RecordHelperMessage(command: .start, id: id,
                                 region: region, outputPath: outputURL.path,
                                 options: options, format: format, gifSampleRate: gifSampleRate,
                                 annotations: content.annotations, keystrokes: content.keystrokes))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pendingStarts[id] = continuation
        }
    }

    func stop() async throws -> RecordingResult {
        // 没在录 / 没在启动：和原 ScreenRecorder 一样报 notRecording（启动被取消时上层当正常取消处理）；
        // 但 helper 已经意外退出 / 起不来时抛真实错误，让上层弹「录屏失败」
        guard let id = state.beginStop() else {
            throw failureError ?? RecordingError.notRecording
        }
        send(RecordHelperMessage(command: .stop, id: id))
        do {
            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RecordingResult, Error>) in
                pendingStops[id] = continuation
            }
            finishSessionIfIdle()
            return result
        } catch {
            finishSessionIfIdle()
            throw error
        }
    }

    func cancel() async {
        guard let id = state.beginCancel() else { return }
        send(RecordHelperMessage(command: .cancel, id: id))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pendingCancels[id] = continuation
        }
        finishSessionIfIdle()
    }

    func pause() {
        guard state.requestPause() else { return }
        send(RecordHelperMessage(command: .pause))
    }

    func resume() {
        guard state.requestResume() else { return }
        send(RecordHelperMessage(command: .resume))
    }

    /// 主进程退出 / 放弃这次录制：关掉 helper 的 stdin 并兜底 terminate（不等它自己收尾）
    func shutdown() {
        closeHelper()
        if process.isRunning {
            process.terminate()
        }
    }

    // MARK: - 子进程拉起 / 退出

    /// 懒拉起 helper（只拉一次）；失败时返回 false 并把原因记在 `launchFailure`
    private func ensureRunning() -> Bool {
        if exited {
            launchFailure = launchFailure ?? failureError?.errorDescription
                ?? L10n.t("录屏子进程已经退出", "The recording process has exited")
            return false
        }
        if launched { return true }

        if let launch {
            process.executableURL = launch.executableURL
            process.arguments = launch.arguments
            process.environment = launch.environment
        } else {
            process.executableURL = Bundle.main.executableURL
            process.arguments = [RecordHelperProtocol.flag]
            var environment = ProcessInfo.processInfo.environment
            environment[RecordHelperProtocol.envKey] = "1"
            process.environment = environment
        }
        process.standardInput = stdin.inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.handleProcessExit() }
        }
        do {
            try process.run()
        } catch {
            launchFailure = L10n.t("无法启动录屏子进程：%@", "Could not start the recording process: %@",
                                   error.localizedDescription)
            recordHelperClientLogger.error("录屏 helper 启动失败: \(error.localizedDescription, privacy: .public)")
            exited = true
            return false
        }
        stdin.attach(queueLabel: "tShot.RecordHelperClient.write")
        launched = true
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // EOF：剩下的交给 terminationHandler
                handle.readabilityHandler = nil
                return
            }
            self?.consume(data)
        }
        recordHelperClientLogger.info("录屏 helper 已拉起（pid \(self.process.processIdentifier)）")
        return true
    }

    /// helper 进程退出（主线程）：正常收尾（我们关的 stdin）直接返回；否则把所有在途请求按失败收尾
    private func handleProcessExit() {
        guard !exited else { return }
        exited = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
        if closedByUs && !state.hasPendingRequests { return }

        let status = process.terminationStatus
        let reason = process.terminationReason == .uncaughtSignal
            ? L10n.t("录屏子进程被信号终止（signal %@）", "The recording process was terminated by a signal (%@)",
                     String(status))
            : L10n.t("录屏子进程退出（退出码 %@）", "The recording process exited (code %@)", String(status))
        recordHelperClientLogger.error("录屏 helper 意外退出：\(reason, privacy: .public)")

        let resolution = state.helperExited(reason: reason)
        let error = resolution.error.toError()
        if let recordingError = error as? RecordingError {
            failureError = recordingError
        }
        let starts = pendingStarts
        pendingStarts.removeAll()
        for (_, continuation) in starts {
            continuation.resume(throwing: error)
        }
        let stops = pendingStops
        pendingStops.removeAll()
        for (_, continuation) in stops {
            continuation.resume(throwing: error)
        }
        let cancels = pendingCancels
        pendingCancels.removeAll()
        for (_, continuation) in cancels {
            continuation.resume()
        }
        if resolution.notifyStreamFailure, let recordingError = error as? RecordingError {
            onStreamFailure?(recordingError)
        }
    }

    // MARK: - 收发

    /// 发一条命令给 helper（排进写通道 FIFO；写失败 / 已关闭忽略 —— helper 已经没了就交给 `handleProcessExit` 收尾）
    private func send(_ message: RecordHelperMessage) {
        guard !closedByUs else { return }
        stdin.send(RecordHelperWire.encode(message))
    }

    /// 标注 / 按键变了：录制会话期间才同步（start 之前的变化由 start 命令自带快照带上）
    private func sendOverlay(annotations: [Annotation], keystrokes: [KeystrokeEntry]) {
        guard launched, !closedByUs, !exited, state.phase != .idle else { return }
        send(RecordHelperMessage(command: .overlay, annotations: annotations, keystrokes: keystrokes))
    }

    private func consume(_ data: Data) {
        readQueue.async { [weak self] in
            guard let self else { return }
            self.lineBuffer.append(data)
            var messages: [RecordHelperMessage] = []
            while let message = self.lineBuffer.nextMessage() {
                messages.append(message)
            }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for message in messages {
                    self.handle(message)
                }
            }
        }
    }

    /// helper 事件（主线程）
    private func handle(_ message: RecordHelperMessage) {
        guard let event = message.event else { return }
        switch event {
        case .startResult:
            guard let id = message.id else { return }
            let ok = message.ok ?? false
            guard state.completeStart(id: id, ok: ok, error: message.error,
                                       microphoneFailure: message.microphoneFailure,
                                       cameraFailure: message.cameraFailure) else { return }
            guard let continuation = pendingStarts.removeValue(forKey: id) else { return }
            if ok {
                continuation.resume()
            } else {
                continuation.resume(throwing: message.error?.toError() ?? RecordingError.helperUnavailable(""))
                finishSessionIfIdle()
            }
        case .stopResult:
            guard let id = message.id else { return }
            let ok = message.ok ?? false
            guard state.completeStop(id: id, ok: ok, error: message.error) else { return }
            guard let continuation = pendingStops.removeValue(forKey: id) else { return }
            if ok, let result = message.result {
                continuation.resume(returning: result)
            } else {
                continuation.resume(throwing: message.error?.toError() ?? RecordingError.helperUnavailable(""))
            }
        case .cancelDone:
            guard let id = message.id else { return }
            _ = state.completeCancel(id: id)
            pendingCancels.removeValue(forKey: id)?.resume()
        case .streamFailure:
            guard let reason = message.streamFailure else { return }
            // 同 ScreenRecorder：只在录制中回调（停止 / 收尾期间只记原因）
            if state.streamFailureReported(reason) {
                onStreamFailure?(.streamFailed(reason))
            }
        case .audioLevel:
            if let level = message.audioLevel {
                onAudioLevel?(level)
            }
        }
    }

    /// 会话结束（没有在途请求 + 不在录）：关掉 helper 的 stdin → helper 读到 EOF 退出
    private func finishSessionIfIdle() {
        guard !state.hasPendingRequests, !state.isRecording, state.phase == .idle else { return }
        closeHelper()
    }

    /// 会话结束 / 主进程退出：关掉 helper 的 stdin（排在写通道里，之前 `send` 的请求先写完再关管道）
    private func closeHelper() {
        guard !closedByUs else { return }
        closedByUs = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
    }
}

extension RecordHelperClient {
    /// 录屏流程用：每段录制新建一个客户端（对应一个 helper 子进程）
    static func live(overlay: RecordingOverlayState) -> RecordHelperClient {
        RecordHelperClient(overlay: overlay)
    }
}
