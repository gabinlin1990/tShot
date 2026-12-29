import Cocoa
import Foundation
import os

private let recordHelperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "RecordHelper")

/// 录屏子进程隔离。
///
/// 背景：录制期间 ScreenCaptureKit / AVFoundation / CoreMedia 的采样缓冲、写入器缓冲和框架页都算在进程头上，
/// 实测剖面录制中约 31–39MB、停止后还有 ~7.5MB 不回落。所以把录屏主体（`ScreenRecorder`：SCStream +
/// AVAssetWriter + 音频混合 + 摄像头画中画）整体搬进子进程：同一个可执行文件 + 隐藏参数 `--record-helper`
/// （照 `OCRHelper` / `PinHelper` 的做法），主进程只保留控制条 / 状态栏 / 录后预览，
/// 经 JSON Lines（`RecordHelperWire`）发命令、收事件。
///
/// 生命周期：
/// - 主进程每次开录拉起一个 helper（`RecordHelperClient`），把区域 / 参数 / 输出路径发过去；
/// - helper 里跑原本的 `ScreenRecorder.live()`（摄像头 / 麦克风 / 系统声音 / 暂停恢复 / 实时标注全都照旧）；
/// - 停止 / 取消收尾完成后主进程关掉它的 stdin，helper 读到 EOF 立即 exit（内存全还给系统）；
/// - helper 自己在会话结束 1.5s 后也会自行退出（防主进程漏关 stdin 留孤儿进程）。
///
/// 权限：helper 是同一个 App bundle 里的同一个可执行文件（同样的签名 / Bundle ID / 沙盒），
/// 屏幕录制 / 麦克风 / 摄像头权限跟随 App 本体；主进程开录前已经确认过权限。
///
/// 叠加层：实时标注 / 键盘按键由主进程 UI 产生，经 `overlay` 命令 / start 命令同步给 helper；
/// 摄像头画面由 helper 自己的 `AVCaptureCameraCapture` 采集，不过管道（不传像素）。
enum RecordHelper {
    /// 隐藏子进程入口参数
    static let flag = RecordHelperProtocol.flag
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --record-helper` 误触
    static let envKey = RecordHelperProtocol.envKey

    /// 是否应作为录屏 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        RecordHelperProtocol.shouldRun(arguments: arguments, environment: environment)
    }

    /// 子进程入口：起一个只跑录屏服务的 accessory NSApplication（不返回）
    static func runAsHelperAndExit() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let server = RecordHelperServer()
        // 强引用保活到 app.run() 返回（ARC 可能提前放掉只用过一次的局部变量）
        withExtendedLifetime(server) {
            app.run()
        }
        exit(0)
    }
}

/// helper 侧服务端：收主进程命令（stdin）→ 跑 `ScreenRecorder` → 回事件（stdout）。
/// 命令在**主线程**按到达顺序处理（`ScreenRecorder` 的 start / stop / cancel 并发安全由它自己的锁兜底：
/// 启动中收到 stop / cancel 会中止并回滚那次 start，与主进程内直接用时同一套语义）。
final class RecordHelperServer {
    private let output = FileHandle.standardOutput
    /// 串行写 stdout（start / audioLevel 等事件来自不同线程，统一排队写整行）
    private let writeQueue = DispatchQueue(label: "tShot.RecordHelper.write")
    /// 串行读 stdin（增量切行的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.RecordHelper.read")
    private var lineBuffer = RecordHelperLineBuffer()
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readSource: DispatchSourceRead?

    /// 当前录制会话（一段录制一个 `ScreenRecorder`；停完可以再接下一段 start）
    private var recorder: ScreenRecorder?
    /// 当前会话的叠加层状态柜（合成器读它；摄像头帧由本进程采集写进来）
    private var overlay: RecordingOverlayState?
    /// 主进程最近一次下发的标注 / 按键（start 之前 / 录制中都能落进 overlay）
    private var annotations: [Annotation] = []
    private var keystrokes: [KeystrokeEntry] = []
    /// 还在跑的异步命令数（start / stop / cancel）
    private var inFlight = 0
    /// 会话结束后的空退出（防主进程漏关 stdin 留孤儿进程）
    static let idleExitDelay: TimeInterval = 1.5
    private var idleExitWork: DispatchWorkItem?

    init() {
        startReadingStdin()
    }

    // MARK: - stdin（主进程命令）

    /// 从 stdin 读命令；**读到 EOF（主进程退出 / 主动关管道）直接 exit(0)**，绝不留孤儿进程
    private func startReadingStdin() {
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: readQueue)
        source.setEventHandler { [weak self] in
            guard let self else { exit(0) }
            let count = self.readBuffer.withUnsafeMutableBytes { raw in
                read(STDIN_FILENO, raw.baseAddress, raw.count)
            }
            if count > 0 {
                self.consume(Data(self.readBuffer[0..<count]))
            } else if count == 0 {
                recordHelperLogger.info("stdin EOF，录屏 helper 退出")
                exit(0)
            } else if errno != EINTR {
                recordHelperLogger.error("读 stdin 失败（errno \(errno)），录屏 helper 退出")
                exit(0)
            }
        }
        source.resume()
        readSource = source
    }

    /// 切行 + 回主线程按顺序处理（在 `readQueue` 上跑）
    private func consume(_ data: Data) {
        lineBuffer.append(data)
        var messages: [RecordHelperMessage] = []
        while let message = lineBuffer.nextMessage() {
            messages.append(message)
        }
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            for message in messages {
                self?.handle(message)
            }
        }
    }

    // MARK: - stdout（往主进程回事件）

    private func send(_ message: RecordHelperMessage) {
        let data = RecordHelperWire.encode(message)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.output.write(contentsOf: data)
            } catch {
                // 主进程已经不读了（正在退出）：没有清理要做的，等它的 stdin 关掉我们自然退出
                recordHelperLogger.error("写 stdout 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - 命令处理（全部主线程）

    private func handle(_ message: RecordHelperMessage) {
        guard let command = message.command else {
            recordHelperLogger.error("收到没有 command 的消息，忽略")
            return
        }
        switch command {
        case .start: handleStart(message)
        case .stop: handleStop(message)
        case .cancel: handleCancel(message)
        case .pause: handlePause()
        case .resume: handleResume()
        case .overlay: handleOverlay(message)
        case .shutdown: exit(0)
        }
    }

    private func handleStart(_ message: RecordHelperMessage) {
        cancelIdleExit()
        guard let id = message.id else { return }
        guard recorder == nil else {
            send(RecordHelperMessage(event: .startResult, id: id, ok: false,
                                     error: RecordHelperErrorPayload(kind: .alreadyRecording)))
            scheduleIdleExitIfNeeded()
            return
        }
        guard let region = message.region, let path = message.outputPath, let format = message.format else {
            send(RecordHelperMessage(event: .startResult, id: id, ok: false,
                                     error: RecordHelperErrorPayload(kind: .invalidRegion)))
            scheduleIdleExitIfNeeded()
            return
        }
        let options = message.options ?? .default
        let sampleRate = message.gifSampleRate ?? RecordingGeometry.defaultGIFSampleRate
        // 随 start 一起下发的标注 / 按键（正常是空的；先于 start 到达的 overlay 命令也不能丢）
        if let annotations = message.annotations { self.annotations = annotations }
        if let keystrokes = message.keystrokes { self.keystrokes = keystrokes }

        let overlay = RecordingOverlayState()
        overlay.applyRemoteContent(annotations: annotations, keystrokes: keystrokes)
        let recorder = ScreenRecorder.live(overlay: overlay)
        // 抓屏流被系统停掉 / 停流失败：原样回传给主进程（主进程再走它自己的收尾与错误提示）
        recorder.onStreamFailure = { [weak self] error in
            let reason: String
            if case .streamFailed(let message) = error {
                reason = message
            } else {
                reason = error.localizedDescription
            }
            self?.send(RecordHelperMessage(event: .streamFailure, streamFailure: reason))
        }
        // 输入音量峰值：转发给主进程音量表
        recorder.onAudioLevel = { [weak self] peak in
            self?.send(RecordHelperMessage(event: .audioLevel, audioLevel: peak))
        }
        self.overlay = overlay
        self.recorder = recorder
        inFlight += 1
        let url = URL(fileURLWithPath: path)
        Task { @MainActor in
            do {
                try await recorder.start(region: region, outputURL: url, options: options,
                                         format: format, gifSampleRate: sampleRate)
                self.send(RecordHelperMessage(event: .startResult, id: id, ok: true,
                                              microphoneFailure: recorder.microphoneStartFailureDescription,
                                              cameraFailure: recorder.cameraStartFailureDescription))
            } catch {
                self.send(RecordHelperMessage(event: .startResult, id: id, ok: false,
                                              error: RecordHelperErrorPayload(error: error)))
                // 启动回滚完成：清掉会话（并发 stop / cancel 各自持有 recorder 引用、各自收尾）
                self.clearSession(ifMatching: recorder)
            }
            self.finishCommand()
        }
    }

    private func handleStop(_ message: RecordHelperMessage) {
        cancelIdleExit()
        guard let id = message.id else { return }
        guard let recorder else {
            // 和主进程内直接调 `ScreenRecorder.stop()` 一样：不在录制就报 notRecording
            send(RecordHelperMessage(event: .stopResult, id: id, ok: false,
                                     error: RecordHelperErrorPayload(kind: .notRecording)))
            scheduleIdleExitIfNeeded()
            return
        }
        inFlight += 1
        Task { @MainActor in
            do {
                let result = try await recorder.stop()
                self.send(RecordHelperMessage(event: .stopResult, id: id, ok: true, result: result))
            } catch {
                self.send(RecordHelperMessage(event: .stopResult, id: id, ok: false,
                                              error: RecordHelperErrorPayload(error: error)))
            }
            self.clearSession(ifMatching: recorder)
            self.finishCommand()
        }
    }

    private func handleCancel(_ message: RecordHelperMessage) {
        cancelIdleExit()
        guard let id = message.id else { return }
        guard let recorder else {
            send(RecordHelperMessage(event: .cancelDone, id: id))
            scheduleIdleExitIfNeeded()
            return
        }
        inFlight += 1
        Task { @MainActor in
            await recorder.cancel()
            self.send(RecordHelperMessage(event: .cancelDone, id: id))
            self.clearSession(ifMatching: recorder)
            self.finishCommand()
        }
    }

    private func handlePause() {
        recorder?.pause()
    }

    private func handleResume() {
        recorder?.resume()
    }

    private func handleOverlay(_ message: RecordHelperMessage) {
        if let annotations = message.annotations { self.annotations = annotations }
        if let keystrokes = message.keystrokes { self.keystrokes = keystrokes }
        overlay?.applyRemoteContent(annotations: annotations, keystrokes: keystrokes)
    }

    // MARK: - 会话收尾 / 空退出

    /// 清掉当前会话（只在还是这个 recorder 时动，避免并发命令互相清错）
    private func clearSession(ifMatching recorder: ScreenRecorder) {
        guard self.recorder === recorder else { return }
        self.recorder = nil
        self.overlay = nil
        annotations = []
        keystrokes = []
    }

    /// 一条异步命令处理完：没有在途命令、也没有会话了就排空退出
    private func finishCommand() {
        inFlight -= 1
        // 会话还活着（录制中 / 还有并发命令在跑）就不排退出
        scheduleIdleExitIfNeeded()
    }

    private func scheduleIdleExitIfNeeded() {
        guard inFlight == 0, recorder == nil else { return }
        cancelIdleExit()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleExitWork = nil
            guard self.inFlight == 0, self.recorder == nil else { return }
            recordHelperLogger.info("录屏结束，helper 退出")
            exit(0)
        }
        idleExitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleExitDelay, execute: work)
    }

    private func cancelIdleExit() {
        idleExitWork?.cancel()
        idleExitWork = nil
    }
}
