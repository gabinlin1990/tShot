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

        // 优先写原始 RGBA 字节：helper 直接按字节建 CGImage 给 Vision，省掉主进程 PNG 编码 + 子进程 PNG 解码
        let request: OCRHelper.Request
        if let raw = Self.writeRawInput(image, into: workDir) {
            request = OCRHelper.makeRawRequest(inputPath: raw.path, options: options,
                                               width: image.width, height: image.height,
                                               bytesPerRow: image.width * 4)
        } else {
            // 兜底：位图上下文创建失败时退回原来的 PNG 路径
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
            // 整屏像素文件收口为仅当前用户可读写（0600）
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
            request = OCRHelper.makeRequest(inputPath: inputURL.path, options: options)
        }

        let requestURL = workDir.appendingPathComponent("request.json")
        try Self.writePrivateFile(JSONEncoder().encode(request), to: requestURL)

        let data = try await Self.runHelper(requestPath: requestURL.path)
        switch OCRHelper.decodePayload(data) {
        case .success(let decoded):
            return OCRResult(lines: decoded.lines, engine: name, barcodes: decoded.barcodes)
        case .failure(let error):
            throw error
        }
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

    /// 拉起 helper 子进程（同一个可执行文件 + `--ocr-helper <requestPath>`），返回它 stdout 的 JSON
    private static func runHelper(requestPath: String) async throws -> Data {
        guard let executable = Bundle.main.executableURL else {
            throw OCRError.engineUnavailable("vision")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = [OCRHelper.flag, requestPath]
        var environment = ProcessInfo.processInfo.environment
        environment[OCRHelper.envKey] = "1"
        process.environment = environment
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let box = ProcessCancellationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let attached = box.attach(process)
                        try process.run()
                        if !attached { process.terminate() }
                        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        if data.isEmpty {
                            let reason = process.terminationReason == .uncaughtSignal
                                ? L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")
                                : L10n.t("文字识别子进程没有输出（状态 %@）。", "The OCR helper produced no output (status %@).", String(describing: (process.terminationStatus)))
                            continuation.resume(throwing: OCRError.recognitionFailed(reason))
                            return
                        }
                        continuation.resume(returning: data)
                    } catch {
                        continuation.resume(throwing: OCRError.recognitionFailed(error.localizedDescription))
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// 记录 helper 子进程并处理任务取消：取消时 terminate 子进程；attach 时若已取消返回 false
private final class ProcessCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func attach(_ process: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        self.process = process
        return !cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning { running.terminate() }
    }
}
