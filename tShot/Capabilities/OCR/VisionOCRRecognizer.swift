import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Vision 引擎（VNRecognizeTextRequest）：本地离线、无需额外权限。
/// 依赖库：Vision.framework（系统自带）；最低系统版本：macOS 14.0（见 `OCRDependency`）。
///
/// **实现方式：子进程隔离**（见 `OCRHelper`）——主进程不直接跑 Vision：
/// 把待识别图写成临时 PNG + 请求 JSON，拉起自己（`--ocr-helper`）识别，读 stdout 的 JSON 结果。
/// 子进程退出会把 Vision/CoreML/Espresso 加载的 OCR 模型（实测常驻 +40~60MB、无 API 释放）一起带走，
/// 主进程内存保持干净。热态子进程耗时：accurate ~0.4s / fast ~0.06s（另加一次进程启动）。
struct VisionOCRRecognizer: OCRRecognizing {
    let name = "vision"

    /// VNRecognizeTextRequest 从 macOS 10.15 起就有；当前实现依赖 macOS 14.0+ 部署能力
    var isAvailable: Bool { OCRDependency.isSupported() }

    func recognizeText(in image: CGImage, options: OCROptions) async throws -> OCRResult {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else { throw OCRError.invalidImage }

        // 一次性私有工作目录（0700）：请求/图片都放这里，结束（含抛错/取消）即删
        let workDir = try Self.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: workDir) }

        _ = try Self.writeRequest(image: image, options: options, into: workDir, twoPhase: false)
        let requestURL = workDir.appendingPathComponent("request.json")

        let data = try await Self.runHelper(requestPath: requestURL.path)
        switch OCRHelper.decodePayload(data) {
        case .success(let decoded):
            return OCRResult(lines: decoded.lines, engine: name, barcodes: decoded.barcodes)
        case .failure(let error):
            throw error
        }
    }

    /// 两段式识别：同一个 helper 子进程先算快速档（回一行 `stage=fast`）、接着算精确档（回一行
    /// `stage=accurate`），两段都跑完（或收到取消）才退出。流的取消 / 任务取消会立刻终止 helper。
    func recognizeStages(in image: CGImage, options: OCROptions) async throws -> AsyncThrowingStream<OCRStageUpdate, Error> {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else { throw OCRError.invalidImage }
        let workDir = try Self.makePrivateWorkDirectory()
        do {
            _ = try Self.writeRequest(image: image, options: options, into: workDir, twoPhase: true)
            let requestURL = workDir.appendingPathComponent("request.json")
            guard let executable = Bundle.main.executableURL else {
                throw OCRError.engineUnavailable("vision")
            }
            var environment = ProcessInfo.processInfo.environment
            environment[OCRHelper.envKey] = "1"
            return Self.stagedUpdates(executableURL: executable,
                                      arguments: [OCRHelper.flag, requestURL.path],
                                      environment: environment,
                                      timeout: Self.helperTimeout,
                                      workDir: workDir)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
    }

    /// 把待识别图与请求写进 workDir，返回请求对象；`twoPhase` 时请求带 `twoPhase = true`。
    /// - 优先写原始 RGBA 字节：helper 直接按字节建 CGImage 给 Vision，省掉主进程 PNG 编码 + 子进程 PNG 解码
    /// - 兜底：位图上下文创建失败时退回原来的 PNG 路径
    private static func writeRequest(image: CGImage, options: OCROptions, into workDir: URL,
                                     twoPhase: Bool) throws -> OCRHelper.Request {
        let request: OCRHelper.Request
        if let raw = Self.writeRawInput(image, into: workDir) {
            request = OCRHelper.makeRawRequest(inputPath: raw.path, options: options,
                                               width: image.width, height: image.height,
                                               bytesPerRow: image.width * 4,
                                               twoPhase: twoPhase)
        } else {
            let inputURL = workDir.appendingPathComponent("input.png")
            guard let destination = CGImageDestinationCreateWithURL(
                inputURL as CFURL, UTType.png.identifier as CFString, 1, nil
            ) else {
                throw OCRError.recognitionFailed(L10n.t("无法准备待识别的图像。", "Could not prepare the image for recognition."))
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw OCRError.recognitionFailed(L10n.t("无法写入待识别的图像。", "Could not write the image for recognition."))
            }
            // 整屏像素文件收口为仅当前用户可读写（0600）；收口失败按写入失败处理，避免 helper 校验拒绝
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
            } catch {
                throw OCRError.recognitionFailed(L10n.t("无法写入待识别的图像。", "Could not write the image for recognition."))
            }
            request = OCRHelper.makeRequest(inputPath: inputURL.path, options: options,
                                            twoPhase: twoPhase)
        }
        let requestURL = workDir.appendingPathComponent("request.json")
        try Self.writePrivateFile(JSONEncoder().encode(request), to: requestURL)
        return request
    }

    /// 把 CGImage 画成 sRGB RGBA8（预乘 last、32 位大端字节序）写进临时文件；
    /// 位图上下文创建/写入失败返回 nil（调用方回退 PNG）。用 bytesNoCopy 避免大图再多拷一份。
    private static func writeRawInput(_ image: CGImage, into workDir: URL) -> URL? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        let bitmapInfo = OCRHelper.rawBitmapInfoValue
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space,
                                      bitmapInfo: bitmapInfo),
              let base = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rawURL = workDir.appendingPathComponent("input.rgba")
        // bytesNoCopy 只借用上下文内存，context 仍活到函数结束，这里同步写完即可
        let data = Data(bytesNoCopy: base, count: bytesPerRow * height, deallocator: .none)
        do {
            // 0600 独占创建：整屏 RGBA 像素只允许当前用户读写
            try Self.writePrivateFile(data, to: rawURL)
            return rawURL
        } catch {
            return nil
        }
    }

    // MARK: - 私有临时文件（0700 目录 / 0600 文件）

    /// 建一次性私有工作目录（权限 0700，仅当前用户可访问）
    static func makePrivateWorkDirectory() throws -> URL {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-ocr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // 显式 chmod 收口（防止继承 / umask 等因素放宽权限）
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
        return workDir
    }

    /// 以 0600 权限独占创建并写满整个文件（O_EXCL 防止符号链接 / 已有文件被劫持）
    static func writePrivateFile(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        guard fchmod(fd, mode_t(S_IRUSR | S_IWUSR)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                offset += written
            }
        }
    }

    /// helper 子进程超时（秒）：超时后先 terminate、宽限期后 SIGKILL，并报友好的文字识别失败。
    /// 精确档首次识别可能触发系统一次性模型编译（实测可达几十秒），因此给 60 秒；
    /// 两段式下快速档结果通常 ~0.1–0.3 秒就先送到面板（用户可取消），不受这个超时影响。
    static let helperTimeout: TimeInterval = 60

    /// stop 信号发出后等多久仍未退出就升级 SIGKILL（防忽略/卡住 SIGTERM 的子进程泄漏）
    static let helperKillGrace: TimeInterval = 0.5

    /// 拉起 helper 子进程（同一个可执行文件 + `--ocr-helper <requestPath>`），返回它 stdout 的 JSON
    private static func runHelper(requestPath: String) async throws -> Data {
        guard let executable = Bundle.main.executableURL else {
            throw OCRError.engineUnavailable("vision")
        }
        var environment = ProcessInfo.processInfo.environment
        environment[OCRHelper.envKey] = "1"
        return try await runHelperProcess(executableURL: executable,
                                          arguments: [OCRHelper.flag, requestPath],
                                          environment: environment,
                                          timeout: helperTimeout)
    }

    // MARK: - 两段式 helper（逐行阶段响应）

    /// 把阶段消息流转成 `OCRStageUpdate` 流；流结束 / 取消 / 抛错时删掉 `workDir`（给了的话）
    static func stagedUpdates(executableURL: URL, arguments: [String],
                              environment: [String: String]? = nil,
                              timeout: TimeInterval,
                              workDir: URL? = nil) -> AsyncThrowingStream<OCRStageUpdate, Error> {
        let messages = runStagedHelper(executableURL: executableURL, arguments: arguments,
                                       environment: environment, timeout: timeout)
        return AsyncThrowingStream { continuation in
            let task = Task {
                defer {
                    if let workDir { try? FileManager.default.removeItem(at: workDir) }
                }
                do {
                    for try await message in messages {
                        continuation.yield(Self.stageUpdate(from: message))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 阶段消息 → 客户端阶段更新（纯映射）：缺 `stage` 的旧响应按精确档处理
    static func stageUpdate(from message: OCRHelper.StageMessage) -> OCRStageUpdate {
        let stage: OCRRecognitionLevel = message.stage == .fast ? .fast : .accurate
        if message.ok {
            let result = OCRResult(lines: message.lines, engine: "vision", barcodes: message.barcodes)
            return OCRStageUpdate(stage: stage, result: result, failureMessage: nil)
        }
        return OCRStageUpdate(stage: stage, result: nil,
                              failureMessage: message.error ?? L10n.t("未知错误", "Unknown error"))
    }

    /// 拉一个「按行吐阶段响应」的 OCR helper 子进程（两段式用）：
    /// stdout 每解出一行响应就 `yield` 一条 `StageMessage`（顺序 = helper 写出顺序）；
    /// 进程退出后流结束（或抛错：取消 / 超时 / 什么都没输出 / 没回准确档就退出）。
    /// 消费任务取消（流的 termination = .cancelled）会立刻取消 helper（取消控制行 + 关 stdin + terminate + 宽限 SIGKILL）。
    /// 单独抽出便于单测用 `/bin/sh` 假 helper 验证逐行流 / 取消 / 超时 / 提前退出（不依赖真实 Vision）。
    static func runStagedHelper(executableURL: URL, arguments: [String],
                                environment: [String: String]? = nil,
                                timeout: TimeInterval) -> AsyncThrowingStream<OCRHelper.StageMessage, Error> {
        AsyncThrowingStream { continuation in
            let controller = StagedHelperController(executableURL: executableURL, arguments: arguments,
                                                    environment: environment, timeout: timeout)
            controller.onMessage = { message in continuation.yield(message) }
            controller.onFinish = { result in
                switch result {
                case .success:
                    continuation.finish()
                case .failure(let error):
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in controller.cancel() }
            controller.start()
        }
    }

    /// 通用子进程运行：超时 / 取消 → terminate → 宽限期后 SIGKILL，保证 continuation 只 resume 一次；
    /// 单独抽出便于单测用系统命令验证正常输出 / 超时 / 取消路径（不依赖真实 Vision）。
    static func runHelperProcess(executableURL: URL, arguments: [String],
                                 environment: [String: String]? = nil,
                                 timeout: TimeInterval) async throws -> Data {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let controller = HelperProcessController(process: process, stdoutPipe: stdoutPipe,
                                                 timeout: timeout)
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                controller.attach(continuation)
                controller.start()
            }
        } onCancel: {
            controller.cancel()
        }
        try Task.checkCancellation()
        return data
    }
}

/// 管理一次 OCR helper 子进程：超时/取消可发生在启动前、run 途中、读 stdout 阻塞中或进程退出后任意时窗。
/// - 停止请求统一走 terminate，宽限期后仍未退出则 SIGKILL（避免卡死的子进程/线程泄漏）
/// - 所有状态由锁保护；continuation 只由 worker 线程通过 `finish` resume 一次
private final class HelperProcessController: @unchecked Sendable {
    enum StopReason {
        case cancelled
        case timedOut
    }

    private let process: Process
    private let stdoutPipe: Pipe
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var stopReason: StopReason?
    private var didFinish = false
    private var killEscalationScheduled = false
    private var timeoutWork: DispatchWorkItem?
    private var killWork: DispatchWorkItem?

    init(process: Process, stdoutPipe: Pipe, timeout: TimeInterval) {
        self.process = process
        self.stdoutPipe = stdoutPipe
        self.timeout = timeout
    }

    func attach(_ continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func start() {
        let timeoutWork = DispatchWorkItem { [weak self] in
            self?.requestStop(.timedOut)
        }
        lock.lock()
        self.timeoutWork = timeoutWork
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.runWorker()
        }
    }

    func cancel() {
        requestStop(.cancelled)
    }

    private func runWorker() {
        lock.lock()
        let alreadyStopped = stopReason != nil
        lock.unlock()
        if alreadyStopped {
            finish(.failure(stopFailure(stopReasonOrCancelled())))
            return
        }

        do {
            try process.run()
        } catch {
            finish(.failure(OCRError.recognitionFailed(error.localizedDescription)))
            return
        }
        // 子进程已继承 stdout 写端：关闭父进程这份写端，保证子进程退出后 readDataToEndOfFile 能拿到 EOF
        try? stdoutPipe.fileHandleForWriting.close()
        stopIfRequested()

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if let reason = currentStopReason() {
            finish(.failure(stopFailure(reason)))
            return
        }
        if data.isEmpty {
            let reason = process.terminationReason == .uncaughtSignal
                ? L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")
                : L10n.t("文字识别子进程没有输出（状态 %@）。", "The OCR helper produced no output (status %@).", String(describing: (process.terminationStatus)))
            finish(.failure(OCRError.recognitionFailed(reason)))
            return
        }
        finish(.success(data))
    }

    private func stopReasonOrCancelled() -> StopReason {
        currentStopReason() ?? .cancelled
    }

    /// 复用已有「子进程被终止」文案（超时也走这里），不新增 L10n 词条
    private func stopFailure(_ reason: StopReason) -> Error {
        switch reason {
        case .cancelled:
            return CancellationError()
        case .timedOut:
            return OCRError.recognitionFailed(L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."))
        }
    }

    private func currentStopReason() -> StopReason? {
        lock.lock()
        defer { lock.unlock() }
        return stopReason
    }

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
        if shouldStop { terminateIfRunning() }
        if scheduleKill { scheduleKillEscalation() }
    }

    /// 覆盖「attach 时未取消 → cancel 检查 isRunning 时进程还没 run → run 后已取消」的竞态；
    /// 也覆盖取消恰在 process.run() 持续期间（首次 SIGKILL 定时器可能在子进程真正运行前就跳过），
    /// 所以这里终止后重新挂一次 SIGKILL 升级定时器。
    private func stopIfRequested() {
        lock.lock()
        let shouldStop = !didFinish && stopReason != nil
        lock.unlock()
        if shouldStop {
            terminateIfRunning()
            scheduleKillEscalation()
        }
    }

    private func terminateIfRunning() {
        if process.isRunning {
            process.terminate()
        }
    }

    private func scheduleKillEscalation() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldKill = !self.didFinish && self.process.isRunning
            let pid = self.process.processIdentifier
            self.lock.unlock()
            if shouldKill {
                _ = kill(pid, SIGKILL)
            }
        }
        lock.lock()
        let previous = killWork
        killWork = work
        lock.unlock()
        previous?.cancel()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGrace, execute: work)
    }

    private static let killGrace = VisionOCRRecognizer.helperKillGrace

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        if didFinish {
            lock.unlock()
            return
        }
        didFinish = true
        let continuation = self.continuation
        self.continuation = nil
        let timeoutWork = self.timeoutWork
        self.timeoutWork = nil
        let killWork = self.killWork
        self.killWork = nil
        lock.unlock()

        timeoutWork?.cancel()
        killWork?.cancel()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stdoutPipe.fileHandleForReading.close()
        continuation?.resume(with: result)
    }
}

/// 管理一次两段式 OCR helper 子进程：stdin 控制管道（取消控制行）+ stdout 逐行解析阶段响应。
/// - 取消：送 `{"cancel":true}` 控制行 → 关 stdin → terminate → 宽限期后 SIGKILL
/// - 超时：同取消路径，失败原因是「文字识别子进程被终止」
/// - 结束判定：取消 / 超时 → 失败；一条消息都没有 → 失败（沿用旧的「没有输出」文案）；
///   只回了快速档就退出（缺精确档）→ 失败（终止文案）；两段都回了 → 正常结束（各段成败在消息里）
/// - `onMessage` 在读取线程按顺序回调（取消之后不再回调）；`onFinish` 只回调一次
private final class StagedHelperController: @unchecked Sendable {
    enum StopReason {
        case cancelled
        case timedOut
    }

    private let executableURL: URL
    private let arguments: [String]
    private let environment: [String: String]?
    private let timeout: TimeInterval
    private let process = Process()
    private let stdinChannel = HelperStdinChannel()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var lineBuffer = OCRHelper.LineBuffer()
    private var stopReason: StopReason?
    private var didFinish = false
    private var killEscalationScheduled = false
    private var messagesDelivered = 0
    private var sawAccurateStage = false
    private var timeoutWork: DispatchWorkItem?
    private var killWork: DispatchWorkItem?

    var onMessage: ((OCRHelper.StageMessage) -> Void)?
    var onFinish: ((Result<Void, Error>) -> Void)?

    init(executableURL: URL, arguments: [String], environment: [String: String]?, timeout: TimeInterval) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
    }

    func start() {
        let timeoutWork = DispatchWorkItem { [weak self] in
            self?.requestStop(.timedOut)
        }
        lock.lock()
        self.timeoutWork = timeoutWork
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.runWorker()
        }
    }

    func cancel() {
        requestStop(.cancelled)
    }

    private func runWorker() {
        lock.lock()
        let alreadyStopped = stopReason != nil
        lock.unlock()
        if alreadyStopped {
            finish(.failure(stopFailure(currentStopReason() ?? .cancelled)))
            return
        }
        process.executableURL = executableURL
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardInput = stdinChannel.inputPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            finish(.failure(OCRError.recognitionFailed(error.localizedDescription)))
            return
        }
        stdinChannel.attach(queueLabel: "tShot.OCRStagedHelper.write")
        stopIfRequested()

        let handle = stdoutPipe.fileHandleForReading
        while true {
            let data = handle.availableData
            if data.isEmpty { break }
            consume(data)
        }
        consumeFlush()
        process.waitUntilExit()
        finishAfterExit()
    }

    private func consume(_ data: Data) {
        var lines: [Data] = []
        lock.lock()
        lineBuffer.append(data)
        while let line = lineBuffer.nextLine() {
            lines.append(line)
        }
        lock.unlock()
        deliver(lines)
    }

    /// EOF：把最后没有换行结尾的残留也当一行响应
    private func consumeFlush() {
        lock.lock()
        let rest = lineBuffer.flush()
        lock.unlock()
        if let rest {
            deliver([rest])
        }
    }

    private func deliver(_ lines: [Data]) {
        for line in lines {
            lock.lock()
            let stopping = stopReason != nil || didFinish
            lock.unlock()
            if stopping { return }
            guard let message = OCRHelper.decodeStageLine(line) else { continue }
            lock.lock()
            messagesDelivered += 1
            if message.stage == .accurate { sawAccurateStage = true }
            lock.unlock()
            onMessage?(message)
        }
    }

    private func finishAfterExit() {
        lock.lock()
        let reason = stopReason
        let delivered = messagesDelivered
        let accurate = sawAccurateStage
        let terminatedBySignal = process.terminationReason == .uncaughtSignal
        let status = process.terminationStatus
        lock.unlock()
        if let reason {
            finish(.failure(stopFailure(reason)))
            return
        }
        if delivered == 0 {
            let message = terminatedBySignal
                ? L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")
                : L10n.t("文字识别子进程没有输出（状态 %@）。", "The OCR helper produced no output (status %@).", String(describing: status))
            finish(.failure(OCRError.recognitionFailed(message)))
            return
        }
        if !accurate {
            // 只回了快速档就退出（崩溃 / 被杀）：精确阶段缺失按终止处理
            finish(.failure(OCRError.recognitionFailed(L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."))))
            return
        }
        finish(.success(()))
    }

    private func currentStopReason() -> StopReason? {
        lock.lock()
        defer { lock.unlock() }
        return stopReason
    }

    private func stopFailure(_ reason: StopReason) -> Error {
        switch reason {
        case .cancelled:
            return CancellationError()
        case .timedOut:
            return OCRError.recognitionFailed(L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."))
        }
    }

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
        if shouldStop { cancelChild() }
        if scheduleKill { scheduleKillEscalation() }
    }

    /// 覆盖「attach 时未取消 → cancel 时进程还没 run → run 后已取消」的竞态
    private func stopIfRequested() {
        lock.lock()
        let shouldStop = !didFinish && stopReason != nil
        lock.unlock()
        if shouldStop {
            cancelChild()
            scheduleKillEscalation()
        }
    }

    /// 取消子进程：先送取消控制行（helper 的 stdin 监视读到立刻 `_exit`），再关 stdin，最后 SIGTERM
    private func cancelChild() {
        stdinChannel.send(OCRHelper.cancelControlLine)
        stdinChannel.close()
        if process.isRunning {
            process.terminate()
        }
    }

    private func scheduleKillEscalation() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldKill = !self.didFinish && self.process.isRunning
            let pid = self.process.processIdentifier
            self.lock.unlock()
            if shouldKill {
                _ = kill(pid, SIGKILL)
            }
        }
        lock.lock()
        let previous = killWork
        killWork = work
        lock.unlock()
        previous?.cancel()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + VisionOCRRecognizer.helperKillGrace,
                                                        execute: work)
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if didFinish {
            lock.unlock()
            return
        }
        didFinish = true
        let timeoutWork = self.timeoutWork
        self.timeoutWork = nil
        let killWork = self.killWork
        self.killWork = nil
        lock.unlock()
        timeoutWork?.cancel()
        killWork?.cancel()
        stdinChannel.close()
        try? stdoutPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        let handler = onFinish
        onFinish = nil
        onMessage = nil
        handler?(result)
    }
}
