import Cocoa
import Darwin
import Foundation
import os

private let recordHelperClientLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordHelper")

/// 主进程侧的录屏 helper 客户端：拉起子进程（同一个可执行文件 + `--record-helper` + `TSHOT_RECORD_HELPER=1`），
/// 走 JSON Lines（`RecordHelperWire`）发命令 / 收事件。录屏主体（`ScreenRecorder`）与录屏相关 UI 窗口
/// （控制条 / 红框 / 点击光圈 / 实时标注 / 音量表 / 按键监听 / 录后预览裁剪）都在 helper 里，
/// 主进程只留状态机（`RecordingFlowController`）、状态栏、保存面板与错误提示。
///
/// 生命周期（一段流程一个客户端 = 一个 helper 子进程）：
/// - 第一次 UI 命令（选区就绪控制条 / 倒计时红框…）或 `start` 时懒拉起 helper：所以 helper 从选区控制条
///   一直活到录后预览关闭；start / stop / cancel 是请求-回应（按请求 id 配对）；
/// - 录制停止后 helper 不自动退：录后预览窗在 helper 里，等预览关掉 / 丢弃后流程调 `closeIfIdle()` 关 stdin，
///   helper 读到 EOF 退出（内存全还给系统）；
/// - helper 意外退出（被 kill / 崩溃）：在途的 start / stop 以 `.helperUnavailable` 失败；
///   录制中丢进程回调 `onStreamFailure`；没有在途请求时只在还有 UI 挂着（预览 / 控制条）才回调
///   `onUnexpectedUIExit`；
/// - 释放（`deinit`）兜底关闭 stdin + terminate，不留孤儿进程。
///
/// 线程约定：所有公开方法 / 回调都在主线程（`RecordingFlowController` 是 `@MainActor`；helper 事件统一送主线程）。
final class RecordHelperClient {
    /// 录制中抓屏流异常结束 / helper 意外退出（主线程回调；与 `ScreenRecorder.onStreamFailure` 同语义）
    var onStreamFailure: ((RecordingError) -> Void)?
    /// 输入音量峰值（主线程回调；由 helper 转发，0...1；helper 侧音量表已直接用本地峰值）
    var onAudioLevel: ((Float) -> Void)?

    // MARK: UI 回执（helper 里窗口上的用户操作，主线程回调）

    /// 控制条点了「开始录制」（带面板上当前选中的采集选项）
    var onControlStart: ((RecordingOptions) -> Void)?
    /// 控制条点了「停止」（录制态控制条用）
    var onControlStop: (() -> Void)?
    /// 控制条点了取消 / 正计时态 ✕ / Esc
    var onControlCancel: (() -> Void)?
    /// 控制条上改了选项（帧率 / 清晰度 / 倒计时 / 声音 / 麦克风 / 光标 / 标注 / 按键 / 镜头）
    var onControlOptionsChanged: ((RecordingOptions) -> Void)?
    /// 预览窗点了「保存…」（带上当前裁剪区间）
    var onPreviewSave: ((RecordingTrim) -> Void)?
    /// 预览窗点了「丢弃」/ Esc / 红叉：helper 已经把窗口关掉了，主进程删临时文件即可
    var onPreviewDiscard: (() -> Void)?
    /// helper 在没有在途请求时意外退出（预览窗开着 / 选区控制条开着时崩溃、或压根起不来）
    var onUnexpectedUIExit: ((RecordingError) -> Void)?
    /// 主进程关门 helper（`closeHelper`：关 stdin 之后）回调一次 —— 流程据此清掉手里的客户端引用
    var onHelperClosed: (() -> Void)?

    /// 主进程的叠加层状态柜（标注 / 按键变化同步给 helper；摄像头帧由 helper 自己采）
    private let overlay: RecordingOverlayState
    /// 单测注入的假 helper（可执行文件 / 参数 / 环境）；nil = 默认拉自家可执行文件的 `--record-helper`
    private let launch: (executableURL: URL, arguments: [String], environment: [String: String])?
    private var state = RecordHelperSessionState()
    /// helper 侧 UI 窗口记账（哪些命令已经发出去；流程能否放掉 helper 看它是否还有 UI 挂着）
    private var ui = RecordHelperUIState()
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
    /// 已经就「helper 起不来 / 意外退出」通知过上层一次（不重复回调）
    private var didNotifyUIExit = false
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
    /// 本次录制摄像头降级原因（启不来 / 录制中断开或出错；录制照常继续，只是没有画中画）
    var cameraStartFailureDescription: String? { state.cameraFailure }
    var streamFailureDescription: String? { state.streamFailure }
    /// helper 侧还有 UI 窗口 / 叠加层挂着（控制条 / 红框 / 预览…）：流程不能放掉 helper
    var hasActiveUI: Bool { ui.isActive }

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

    /// 停止录制。**不在这里关 helper**：停止后录后预览窗还在 helper 里，
    /// 流程收尾（没预览 / 预览关掉）后由流程调 `releaseHelperIfIdle` / `closeIfIdle` 放掉。
    func stop() async throws -> RecordingResult {
        // 没在录 / 没在启动：和原 ScreenRecorder 一样报 notRecording（启动被取消时上层当正常取消处理）；
        // 但 helper 已经意外退出 / 起不来时抛真实错误，让上层弹「录屏失败」
        guard let id = state.beginStop() else {
            throw failureError ?? RecordingError.notRecording
        }
        send(RecordHelperMessage(command: .stop, id: id))
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RecordingResult, Error>) in
            pendingStops[id] = continuation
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

    /// 会话 / UI 都收干净了就把 helper 关掉（关 stdin → helper 读到 EOF 退出）
    func closeIfIdle() {
        finishSessionIfIdle()
    }

    // MARK: - UI 窗口命令（窗口全在 helper 进程里；主进程只发命令、收回执）

    /// 选区就绪态控制条（贴在选区旁）；选项改动经 `onControlOptionsChanged` / `onControlStart` 回传
    func showControlReady(selection: CGRect, visibleFrame: CGRect, options: RecordingOptions) {
        guard ensureUILaunched() else { return }
        ui.showControlReady()
        send(RecordHelperMessage(command: .controlReady, options: options,
                                 selection: selection, visibleFrame: visibleFrame))
    }

    /// 倒计时控制条（「N 秒后开始录制 / ✕」）；`selection` / `visibleFrame` 非 nil 时按选区重新贴放
    func showControlCountdown(seconds: Int, selection: CGRect?, visibleFrame: CGRect?) {
        guard ensureUILaunched() else { return }
        ui.showControlCountdown()
        send(RecordHelperMessage(command: .controlCountdown,
                                 selection: selection, visibleFrame: visibleFrame, seconds: seconds))
    }

    /// 倒计时递减：只发给已经拉起的 helper（不为了刷新文案去冷启动进程）
    func updateControlCountdown(seconds: Int) {
        sendIfRunning(RecordHelperMessage(command: .controlCountdownUpdate, seconds: seconds))
    }

    /// 收起控制条（开始录制 / 取消 / 弹权限提示前）
    func closeControl() {
        ui.closeControl()
        sendIfRunning(RecordHelperMessage(command: .controlClose))
    }

    /// 倒计时期间红框常驻（不闪）
    func showFrameSteady(selection: CGRect) {
        guard ensureUILaunched() else { return }
        ui.showFrame()
        send(RecordHelperMessage(command: .frameSteady, selection: selection))
    }

    /// 录制中红框：立刻闪一下，之后每 5 秒闪一下
    func startFrameFlashing(selection: CGRect) {
        guard ensureUILaunched() else { return }
        ui.showFrame()
        send(RecordHelperMessage(command: .frameFlashing, selection: selection))
    }

    func closeFrame() {
        ui.closeFrame()
        sendIfRunning(RecordHelperMessage(command: .frameClose))
    }

    /// 点击光圈（录屏区上的点击穿透 overlay）
    func startClickHighlight(selection: CGRect) {
        guard ensureUILaunched() else { return }
        ui.startClickHighlight()
        send(RecordHelperMessage(command: .clickHighlightStart, selection: selection))
    }

    func stopClickHighlight() {
        ui.stopClickHighlight()
        sendIfRunning(RecordHelperMessage(command: .clickHighlightStop))
    }

    /// 实时标注（画布 + 工具条，画进 helper 侧的叠加层状态柜）
    func startAnnotation(selection: CGRect) {
        guard ensureUILaunched() else { return }
        ui.startAnnotation()
        send(RecordHelperMessage(command: .annotationStart, selection: selection))
    }

    func stopAnnotation() {
        ui.stopAnnotation()
        sendIfRunning(RecordHelperMessage(command: .annotationStop))
    }

    /// 输入音量表（helper 里直接用 `recorder.onAudioLevel` 的本地峰值驱动）
    func startAudioMeter(selection: CGRect) {
        guard ensureUILaunched() else { return }
        ui.startAudioMeter()
        send(RecordHelperMessage(command: .audioMeterStart, selection: selection))
    }

    func stopAudioMeter() {
        ui.stopAudioMeter()
        sendIfRunning(RecordHelperMessage(command: .audioMeterStop))
    }

    /// 键盘按键监听（helper 里写进叠加层状态柜，不再每按一下都走管道同步）
    func startKeystrokeMonitor() {
        guard ensureUILaunched() else { return }
        ui.startKeystrokeMonitor()
        send(RecordHelperMessage(command: .keystrokeMonitorStart))
    }

    func stopKeystrokeMonitor() {
        ui.stopKeystrokeMonitor()
        sendIfRunning(RecordHelperMessage(command: .keystrokeMonitorStop))
    }

    /// 录后预览窗（helper 里建 `RecordingPreviewWindowController`）；保存 / 丢弃 / 关窗经事件回传。
    /// - Returns: false = helper 起不来 / 已退出（已回调 `onUnexpectedUIExit`），预览窗没法显示
    @discardableResult
    func showPreview(result: RecordingResult, fileSize: Int64, format: VideoFormat) -> Bool {
        guard ensureUILaunched() else { return false }
        ui.showPreview()
        send(RecordHelperMessage(command: .previewShow, format: format, result: result, fileSize: fileSize))
        return true
    }

    /// 预览窗「正在裁剪…」/ 恢复可操作（对应 `RecordingPreviewWindowController.setTrimming`）
    func setPreviewTrimming(_ trimming: Bool) {
        sendIfRunning(RecordHelperMessage(command: .previewSetTrimming, trimming: trimming))
    }

    /// 主进程收掉预览窗（保存成功 / 流程收尾）；关完没有别的 UI 挂着就把 helper 也放掉
    func closePreview() {
        ui.closePreview()
        sendIfRunning(RecordHelperMessage(command: .previewClose))
        finishSessionIfIdle()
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

    /// UI 命令前确保 helper 已经拉起；起不来 / 已退出时把错误交给 `onUnexpectedUIExit`（整段流程只通知一次）
    private func ensureUILaunched() -> Bool {
        if ensureRunning() { return true }
        guard !didNotifyUIExit else { return false }
        didNotifyUIExit = true
        let message = launchFailure ?? L10n.t("无法启动录屏子进程", "Could not start the recording process")
        let error = RecordingError.helperUnavailable(message)
        if failureError == nil { failureError = error }
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedUIExit?(error)
        }
        return false
    }

    /// helper 进程退出（主线程）：按状态机判定处理（正常收尾忽略 / 空闲自退安静放掉 / 才按意外退出报错）
    private func handleProcessExit() {
        guard !exited else { return }
        exited = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()

        let status = process.terminationStatus
        let terminatedBySignal = process.terminationReason == .uncaughtSignal
        switch state.exitHandling(closedByUs: closedByUs, hasActiveUI: ui.isActive,
                                  terminationStatus: status, terminatedBySignal: terminatedBySignal) {
        case .ignore:
            return
        case .releaseClientQuietly:
            // 空闲自退（退出码 0、没在录、没在途请求、没 UI）：当正常收尾，通知流程放掉这个客户端，
            // 下次要用时重新拉起新 helper；不写 failureError，也不弹「意外退出」。
            recordHelperClientLogger.info("录屏 helper 空闲退出（退出码 \(status, privacy: .public)），按正常收尾放掉客户端")
            ui.reset()
            onHelperClosed?()
            return
        case .unexpected:
            break
        }

        let reason = terminatedBySignal
            ? L10n.t("录屏子进程被信号终止（signal %@）", "The recording process was terminated by a signal (%@)",
                     String(status))
            : L10n.t("录屏子进程退出（退出码 %@）", "The recording process exited (code %@)", String(status))
        recordHelperClientLogger.error("录屏 helper 意外退出：\(reason, privacy: .public)")

        let hadPending = state.hasPendingRequests
        let uiWasActive = ui.isActive
        didNotifyUIExit = true
        ui.reset()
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
        } else if uiWasActive, !hadPending, let recordingError = error as? RecordingError {
            // 没有在途请求、但还有 UI 挂着（预览窗 / 选区控制条）：流程按「helper 意外退出」收尾
            onUnexpectedUIExit?(recordingError)
        }
    }

    // MARK: - 收发

    /// 发一条命令给 helper（排进写通道 FIFO；写失败 / 已关闭忽略 —— helper 已经没了就交给 `handleProcessExit` 收尾）
    private func send(_ message: RecordHelperMessage) {
        guard !closedByUs else { return }
        stdin.send(RecordHelperWire.encode(message))
    }

    /// 外观设置变化：通知已拉起的录屏 helper 重新应用外观并重画控制条 / 预览等窗口
    func appearanceDidChange() {
        sendIfRunning(RecordHelperMessage(command: .appearanceChanged))
    }

    /// 只发给已经拉起的 helper（关窗口 / 更新倒计时这类命令不为了发它去冷启动一个进程）
    private func sendIfRunning(_ message: RecordHelperMessage) {
        guard launched, !exited, !closedByUs else { return }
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
        case .cameraFailure:
            guard let reason = message.cameraFailure else { return }
            // 录制中摄像头断开 / 出错：只记降级原因（录制照常继续，不带画中画）
            _ = state.recordCameraFailure(reason)
        case .audioLevel:
            if let level = message.audioLevel {
                onAudioLevel?(level)
            }
        case .controlStart:
            if let options = message.options {
                onControlStart?(options)
            }
        case .controlStop:
            onControlStop?()
        case .controlCancel:
            onControlCancel?()
        case .controlOptions:
            if let options = message.options {
                onControlOptionsChanged?(options)
            }
        case .previewSave:
            if let trim = message.trim {
                onPreviewSave?(trim)
            }
        case .previewDiscard:
            // helper 自己已经把预览窗关掉了：清掉 UI 记账、通知流程删临时文件，顺手看看能不能放掉 helper
            ui.closePreview()
            onPreviewDiscard?()
            finishSessionIfIdle()
        }
    }

    /// 会话 / UI 都收干净了才关 helper 的 stdin（→ helper 读到 EOF 退出）
    private func finishSessionIfIdle() {
        guard !state.hasPendingRequests, !state.isRecording, state.phase == .idle, !ui.isActive else { return }
        closeHelper()
    }

    /// 会话结束 / 主进程退出：关掉 helper 的 stdin（排在写通道里，之前 `send` 的请求先写完再关管道）
    private func closeHelper() {
        guard !closedByUs else { return }
        closedByUs = true
        outputPipe.fileHandleForReading.readabilityHandler = nil
        stdin.close()
        onHelperClosed?()
    }
}

extension RecordHelperClient {
    /// 录屏流程用：每段录制新建一个客户端（对应一个 helper 子进程）
    static func live(overlay: RecordingOverlayState) -> RecordHelperClient {
        RecordHelperClient(overlay: overlay)
    }
}
