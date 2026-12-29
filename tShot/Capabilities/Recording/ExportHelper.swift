import Darwin
import Foundation
import os

private let exportHelperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "ExportHelper")

/// GIF / HEIC 导出子进程隔离。
///
/// 背景：GIF / HEIC 动图导出（`RecordingTrimmer`：ImageIO 逐帧解码 + 整段编码缓冲）在长动图上
/// 峰值能顶到几百 MB，这段内存在导出结束后也不一定立刻还给系统。所以导出本身放到一个
/// 「干完活就退」的子进程里跑：同一个可执行文件 + 隐藏参数 `--export-helper`
/// （照 `OCRHelper` / `PinHelper` 的做法）。主进程只收发 JSON 行（`ExportHelperRequest` +
/// `ExportHelperMessage`，见 `ExportHelperMessages`），ImageIO 的整段缓冲算在 helper 头上；
/// 导出完成 / 失败 / 被取消后 helper 退出，内存全还给系统。
///
/// - 主进程：`ExportHelperClient` 拉起 `Process`（同可执行文件 + flag + env 标记），
///   把请求写成一行 JSON 进 stdin，读 stdout 的事件行，拿到终态后收掉子进程
/// - 子进程：`main.swift` 最顶部（`NSApplication` 之前）看到 flag + env 直接跑本文件、
///   不建 NSApplication / 菜单栏 / 热键；读 stdin 第一行请求 → 跑 `RecordingTrimmer` →
///   写终态事件 → exit(0)
/// - 不留孤儿：stdin 读到 EOF（主进程退出 / 取消 / 关管道）就删掉半成品立刻退出；
///   主进程若把 helper 杀掉 / helper 崩溃，客户端按「导出子进程出错」失败收尾并删半成品
enum ExportHelper {
    /// 隐藏子进程入口参数
    static let flag = "--export-helper"
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --export-helper` 误触（那会读不到请求行、立刻退出）
    static let envKey = "TSHOT_EXPORT_HELPER"

    /// 是否应作为导出 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }

    /// 子进程入口：只跑一次导出任务（不返回；任务收尾或 stdin EOF 时自己 exit）
    static func runAsHelperAndExit() -> Never {
        let server = ExportHelperServer()
        // 强引用保活到进程结束（ARC 可能提前放掉只用过一次的局部变量）
        withExtendedLifetime(server) {
            server.start()
            // 导出一跑完就 exit（在任务 / 读 stdin 的队列里直接退出），主线程在这里挂着
            dispatchMain()
        }
        // dispatchMain 不返回；这里只是让编译器看到 Never 路径
        exit(0)
    }
}

/// 导出任务执行失败（请求不合法）
enum ExportHelperJobError: LocalizedError, Equatable {
    case invalidRequest(ExportHelperRequest.ValidationFailure)

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let failure): return failure.message
        }
    }
}

/// 一次导出任务的实际执行（helper 进程内跑；单测也直接调这一份，与子进程走同一段代码）
enum ExportHelperJob {
    /// 按请求跑一遍 `RecordingTrimmer`（GIF / HEIC 动图裁剪导出），把成品写到请求指定的输出路径
    static func execute(_ request: ExportHelperRequest,
                        onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> RecordingResult {
        if let failure = request.validationFailure() {
            throw ExportHelperJobError.invalidRequest(failure)
        }
        guard let format = request.resolvedFormat else {
            throw ExportHelperJobError.invalidRequest(.unsupportedFormat)
        }
        return try await RecordingTrimmer.trimmed(request.resolvedSourceResult(),
                                                  trim: request.resolvedTrim,
                                                  format: format,
                                                  destination: URL(fileURLWithPath: request.outputPath),
                                                  onProgress: onProgress)
    }

    /// 把执行错误转成回给主进程的内层文案（主进程会包进 `RecordingError.trimFailed`，不重复「裁剪失败：」前缀）
    static func userMessage(for error: Error) -> String {
        if let jobError = error as? ExportHelperJobError {
            return jobError.errorDescription ?? L10n.t("导出请求无效。", "Invalid export request.")
        }
        if let recordingError = error as? RecordingError {
            if case .trimFailed(let message) = recordingError { return message }
            return recordingError.errorDescription ?? recordingError.localizedDescription
        }
        return error.localizedDescription
    }
}

/// helper 侧服务端：读 stdin 的请求行 → 跑一次导出 → 写 stdout 事件 → 退出。
final class ExportHelperServer: @unchecked Sendable {
    /// 进度事件的最小间隔（朝向 1.0 每跨过 5% 才写一行，长导出不会刷屏）
    static let progressStep = 0.05

    private let output = FileHandle.standardOutput
    /// 串行写 stdout（进度在任务线程、终态在收尾处，统一排队写整行）
    private let writeQueue = DispatchQueue(label: "tShot.ExportHelper.write")
    /// 串行读 stdin（增量切行的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.ExportHelper.read")
    private var splitter = ExportHelperLineSplitter()
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readSource: DispatchSourceRead?

    private let lock = NSLock()
    private var requestReceived = false
    private var finished = false
    private var destinationPath: String?
    private var lastProgress = -1.0

    // MARK: - 生命周期

    func start() {
        // 主进程已经退出时写 stdout 会命中 EPIPE：抑制 SIGPIPE，写失败只记日志、照常收尾退出
        _ = fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1)
        startReadingStdin()
    }

    /// 从 stdin 读请求 / 取消：**读到 EOF（主进程退出 / 取消 / 关管道）立刻删半成品退出**，绝不留孤儿进程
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
                exportHelperLogger.info("stdin EOF，helper 退出")
                self.finishAndExit(nil, exitCode: 0)
            } else if errno != EINTR {
                exportHelperLogger.error("读 stdin 失败（errno \(errno)），helper 退出")
                self.finishAndExit(nil, exitCode: 1)
            }
        }
        source.resume()
        readSource = source
    }

    // MARK: - stdin

    private func consume(_ data: Data) {
        splitter.append(data)
        while let line = splitter.nextLine() {
            handleLine(line)
        }
    }

    private func handleLine(_ line: Data) {
        lock.lock()
        let isFirst = !requestReceived
        if isFirst { requestReceived = true }
        lock.unlock()

        guard isFirst else {
            // 请求之后主进程不再发命令；后续行（若有）忽略，取消走 stdin EOF / 终止信号
            return
        }
        guard let request = ExportHelperWire.decodeRequest(line: line) else {
            exportHelperLogger.error("导出请求无法解析，helper 退出")
            finishAndExit(ExportHelperMessage(event: .failed,
                                              error: L10n.t("导出请求无效。", "Invalid export request.")),
                          exitCode: 0)
        }
        startJob(request)
    }

    // MARK: - 任务

    private func startJob(_ request: ExportHelperRequest) {
        if let failure = request.validationFailure() {
            exportHelperLogger.error("导出请求不合法：\(failure.rawValue, privacy: .public)")
            finishAndExit(ExportHelperMessage(event: .failed, error: failure.message), exitCode: 0)
        }
        lock.lock()
        destinationPath = request.outputPath
        lock.unlock()

        let progress: @Sendable (Double) -> Void = { [weak self] fraction in
            guard let self, fraction.isFinite else { return }
            let clamped = min(max(fraction, 0), 1)
            self.lock.lock()
            let shouldSend = clamped >= 1 || clamped - self.lastProgress >= Self.progressStep
            if shouldSend { self.lastProgress = clamped }
            self.lock.unlock()
            if shouldSend { self.send(ExportHelperMessage(event: .progress, progress: clamped)) }
        }

        Task { [self] in
            do {
                let trimmed = try await ExportHelperJob.execute(request, onProgress: progress)
                finishAndExit(ExportHelperMessage(event: .completed,
                                                  duration: trimmed.duration,
                                                  frameCount: trimmed.frameCount,
                                                  pixelWidth: trimmed.pixelSize.width,
                                                  pixelHeight: trimmed.pixelSize.height,
                                                  audioFrameCount: trimmed.audioFrameCount),
                              exitCode: 0)
            } catch {
                let message = ExportHelperJob.userMessage(for: error)
                exportHelperLogger.error("动图导出失败：\(message, privacy: .public)")
                finishAndExit(ExportHelperMessage(event: .failed, error: message), exitCode: 0)
            }
        }
    }

    // MARK: - stdout / 退出

    private func send(_ message: ExportHelperMessage) {
        let data = ExportHelperWire.encodeMessage(message)
        writeQueue.sync {
            do {
                try output.write(contentsOf: data)
            } catch {
                // 主进程已经不读了（正在退出）：等它的 stdin 关掉 / 进程结束
                exportHelperLogger.error("写 stdout 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 收尾并退出：`message == nil` = 被取消 / EOF（删掉半成品）；终态不是 `completed` 同样删半成品
    private func finishAndExit(_ message: ExportHelperMessage?, exitCode: Int32) -> Never {
        lock.lock()
        if finished {
            // 另一个线程已经在退出流程里：本线程挂住，等进程结束
            lock.unlock()
            while true { pause() }
        }
        finished = true
        let destination = destinationPath
        let succeeded = message?.event == .completed
        lock.unlock()

        if !succeeded, let destination {
            try? FileManager.default.removeItem(atPath: destination)
        }
        if let message {
            send(message)
        }
        exit(exitCode)
    }
}
