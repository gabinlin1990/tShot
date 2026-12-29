import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// OCR 子进程隔离。
///
/// 背景：Vision/CoreML/Espresso 第一次 OCR 会把 OCR 模型（实测常驻 +40~60MB）加载并缓存进
/// 当前进程，没有 API 能释放（调用完、autoreleasepool、等待都不降，只能等进程退出）。
/// 所以识别本身放到一个「用完即退」的子进程里跑：同一个可执行文件 + 隐藏参数 `--ocr-helper`，
/// 结果 JSON 走 stdout 回传；子进程退出后模型内存随之释放，App 主进程保持干净。
///
/// 主进程：`VisionOCRRecognizer` → 写临时 PNG + 请求 JSON → `Process` 拉起 helper → 读响应
/// 子进程：`main.swift` 最顶部（`NSApplication` 之前）看到 `--ocr-helper` 直接跑本文件、不启动 UI
enum OCRHelper {
    /// 隐藏子进程入口参数
    static let flag = "--ocr-helper"
    /// 子进程环境标记（避免 helper 内部再拉起 helper）
    static let envKey = "TSHOT_OCR_HELPER"

    // MARK: - 协议（请求 / 响应 JSON）

    struct Request: Codable, Equatable {
        var inputPath: String
        var level: String            // "accurate" / "fast"
        var usesLanguageCorrection: Bool
        var automaticallyDetectsLanguage: Bool
        var languages: [String]
        var minimumTextHeight: Float
        /// 是否顺带跑一次 Vision 条码检测（默认开）
        var detectBarcodes: Bool = true
        /// 图像格式："rgba" = 原始 RGBA 预乘字节（主进程省掉 PNG 编解码）；nil / "png" = 兼容旧 PNG 路径
        var inputFormat: String? = nil
        var rawWidth: Int? = nil
        var rawHeight: Int? = nil
        var rawBytesPerRow: Int? = nil
        var rawBitmapInfo: UInt32? = nil
        /// 两段式：先把快速档结果回一行（`stage = "fast"`），再算精确档回一行（`stage = "accurate"`），
        /// **两段都跑完（或收到取消）才退出**。nil / false = 旧的一次性请求（只回一条、无 `stage`）。
        /// 两段式请求要求主进程给 helper 接 stdin 控制管道（`{"cancel":true}` 或 EOF 立刻收尾）。
        var twoPhase: Bool? = nil
    }

    /// 主进程写原始 RGBA 图时用的位图格式（与 `VisionOCRRecognizer` 写入保持一致）
    static let rawBitmapInfoValue: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue

    struct BarcodePayload: Codable, Equatable {
        var payload: String
        var symbology: String
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    struct LinePayload: Codable, Equatable {
        var text: String
        var confidence: Float
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    struct Response: Codable, Equatable {
        var ok: Bool
        var lines: [LinePayload]?
        var barcodes: [BarcodePayload]?
        var error: String?
        /// 两段式响应的阶段标记："fast" / "accurate"；一次性响应为 nil（JSON 里不出现该键）
        var stage: String? = nil
    }

    /// 两段式的阶段
    enum Stage: String, Equatable {
        case fast
        case accurate
    }

    /// 一条阶段响应（文字 + 条码 + 成败）；`ok == false` 时 `error` 带原因
    struct StageMessage: Equatable {
        var stage: Stage
        var ok: Bool
        var lines: [OCRTextLine]
        var barcodes: [OCRBarcode]
        var error: String?
    }

    /// 解析后的完整识别结果（文字 + 条码）
    struct Decoded: Equatable {
        var lines: [OCRTextLine]
        var barcodes: [OCRBarcode]
    }

    /// 是否应作为 OCR helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments) -> Bool {
        arguments.contains(flag)
    }

    // MARK: - 选项 ↔ 请求

    static func makeRequest(inputPath: String, options: OCROptions, detectBarcodes: Bool = true,
                            twoPhase: Bool = false) -> Request {
        Request(inputPath: inputPath,
                level: options.level == .accurate ? "accurate" : "fast",
                usesLanguageCorrection: options.usesLanguageCorrection,
                automaticallyDetectsLanguage: options.automaticallyDetectsLanguage,
                languages: options.languages,
                minimumTextHeight: options.minimumTextHeight,
                detectBarcodes: detectBarcodes,
                twoPhase: twoPhase ? true : nil)
    }

    /// 原始 RGBA 版本请求（跳过 PNG 编解码；字段与 `rawBitmapInfoValue` 配套）
    static func makeRawRequest(inputPath: String, options: OCROptions, width: Int, height: Int,
                               bytesPerRow: Int, bitmapInfo: UInt32 = rawBitmapInfoValue,
                               detectBarcodes: Bool = true, twoPhase: Bool = false) -> Request {
        var request = makeRequest(inputPath: inputPath, options: options, detectBarcodes: detectBarcodes,
                                  twoPhase: twoPhase)
        request.inputFormat = "rgba"
        request.rawWidth = width
        request.rawHeight = height
        request.rawBytesPerRow = bytesPerRow
        request.rawBitmapInfo = bitmapInfo
        return request
    }

    static func options(from request: Request) -> OCROptions {
        OCROptions(languages: request.languages,
                   level: request.level == "accurate" ? .accurate : .fast,
                   usesLanguageCorrection: request.usesLanguageCorrection,
                   automaticallyDetectsLanguage: request.automaticallyDetectsLanguage,
                   minimumTextHeight: request.minimumTextHeight)
    }

    // MARK: - 响应编解码

    static func encodeResponse(lines: [OCRTextLine], barcodes: [OCRBarcode] = []) -> Data {
        let response = Response(ok: true, lines: linePayloads(lines),
                                barcodes: barcodePayloadList(barcodes), error: nil)
        return (try? JSONEncoder().encode(response)) ?? Data()
    }

    static func encodeFailure(_ message: String) -> Data {
        (try? JSONEncoder().encode(Response(ok: false, lines: nil, barcodes: nil, error: message))) ?? Data()
    }

    private static func linePayloads(_ lines: [OCRTextLine]) -> [LinePayload] {
        lines.map { line in
            LinePayload(text: line.text,
                        confidence: line.confidence,
                        x: Double(line.boundingBox.origin.x),
                        y: Double(line.boundingBox.origin.y),
                        w: Double(line.boundingBox.size.width),
                        h: Double(line.boundingBox.size.height))
        }
    }

    private static func barcodePayloadList(_ barcodes: [OCRBarcode]) -> [BarcodePayload]? {
        guard !barcodes.isEmpty else { return nil }
        return barcodes.map { code in
            BarcodePayload(payload: code.payload, symbology: code.symbology,
                           x: Double(code.boundingBox.origin.x), y: Double(code.boundingBox.origin.y),
                           w: Double(code.boundingBox.size.width), h: Double(code.boundingBox.size.height))
        }
    }

    // MARK: - 两段式协议（JSON Lines：一行一条响应）

    /// 一行一条的响应编码（带 `stage`，以换行结尾，便于主进程按行增量切）
    private static func encodeLine(_ response: Response) -> Data {
        var data = (try? JSONEncoder().encode(response)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// 阶段成功响应（文字 + 条码），一行
    static func encodeStageResponse(stage: Stage, lines: [OCRTextLine],
                                    barcodes: [OCRBarcode] = []) -> Data {
        encodeLine(Response(ok: true, lines: linePayloads(lines),
                            barcodes: barcodePayloadList(barcodes), error: nil, stage: stage.rawValue))
    }

    /// 阶段失败响应（只说这一步失败；另一阶段照常跑），一行
    static func encodeStageFailure(stage: Stage, message: String) -> Data {
        encodeLine(Response(ok: false, lines: nil, barcodes: nil, error: message, stage: stage.rawValue))
    }

    /// 解码一行阶段响应；坏行 / 不认识 → nil。缺 `stage` 的旧单段响应按 `.accurate` 处理（向后兼容）
    static func decodeStageLine(_ line: Data) -> StageMessage? {
        guard !line.isEmpty,
              let response = try? JSONDecoder().decode(Response.self, from: line) else { return nil }
        let stage = response.stage.flatMap(Stage.init(rawValue:)) ?? .accurate
        let lines = (response.lines ?? []).map { payload in
            OCRTextLine(text: payload.text,
                        confidence: payload.confidence,
                        boundingBox: CGRect(x: payload.x, y: payload.y,
                                            width: payload.w, height: payload.h))
        }
        let barcodes = (response.barcodes ?? []).map { payload in
            OCRBarcode(payload: payload.payload, symbology: payload.symbology,
                       boundingBox: CGRect(x: payload.x, y: payload.y,
                                           width: payload.w, height: payload.h))
        }
        return StageMessage(stage: stage, ok: response.ok, lines: lines, barcodes: barcodes,
                            error: response.error)
    }

    /// 主进程 → 子进程的取消控制（stdin 一行 JSON）：`{"cancel":true}`；关闭 stdin（EOF）同样视为取消。
    /// 子进程读到取消行或 EOF 立刻 `_exit(0)` 收尾，不等当前 Vision 计算跑完。
    struct Control: Codable, Equatable {
        var cancel: Bool
    }

    static let cancelControlLine: Data = {
        var data = (try? JSONEncoder().encode(Control(cancel: true))) ?? Data("{\"cancel\":true}".utf8)
        data.append(0x0A)
        return data
    }()

    /// 是不是取消控制行（只认 `{"cancel":true}`；坏行 / 其它行忽略）
    static func isCancelControl(line: Data) -> Bool {
        guard let control = try? JSONDecoder().decode(Control.self, from: line) else { return false }
        return control.cancel
    }

    /// 子进程 stdout 的增量切行器（任意切分：半行 / 多行 / 一行拆两次）
    struct LineBuffer {
        private var buffer = Data()

        mutating func append(_ data: Data) {
            buffer.append(data)
        }

        /// 下一条完整行（不含换行符）；还没凑够一行 → nil
        mutating func nextLine() -> Data? {
            guard let newline = buffer.firstIndex(of: 0x0A) else { return nil }
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            return line
        }

        /// EOF 后收尾：把没有换行结尾的残留当最后一行吐出（没有残留 → nil）
        mutating func flush() -> Data? {
            guard !buffer.isEmpty else { return nil }
            let line = buffer
            buffer = Data()
            return line
        }
    }

    /// 解析 helper 输出（文字 + 条码）。`ok == false` / 解析失败 → OCRError.recognitionFailed
    static func decodePayload(_ data: Data) -> Result<Decoded, OCRError> {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return .failure(.recognitionFailed(L10n.t("文字识别子进程输出无法解析。",
                                                      "Could not parse the OCR helper output.")))
        }
        guard response.ok else {
            return .failure(.recognitionFailed(response.error ?? L10n.t("未知错误", "Unknown error")))
        }
        let lines = (response.lines ?? []).map { payload in
            OCRTextLine(text: payload.text,
                        confidence: payload.confidence,
                        boundingBox: CGRect(x: payload.x, y: payload.y,
                                            width: payload.w, height: payload.h))
        }
        let barcodes = (response.barcodes ?? []).map { payload in
            OCRBarcode(payload: payload.payload, symbology: payload.symbology,
                       boundingBox: CGRect(x: payload.x, y: payload.y,
                                           width: payload.w, height: payload.h))
        }
        return .success(Decoded(lines: lines, barcodes: barcodes))
    }

    /// 兼容旧调用：只要文字行
    static func decodeResponse(_ data: Data) -> Result<[OCRTextLine], OCRError> {
        decodePayload(data).map(\.lines)
    }

    // MARK: - 子进程入口与纵深防御

    /// 请求 JSON 文件大小上界（正常请求只有几百字节；防异常大文件占内存）
    static let maxRequestBytes = 256 * 1024

    /// 父进程可执行文件是否就是 helper 自身（由主 App 通过 `Process` 拉起同一个二进制）。
    /// 比较文件身份（st_dev/st_ino）防符号链接 / 路径写法差异；stat 失败时退回标准化路径比较。
    static func isTrustedParent(parentPath: String?, ownPath: String?) -> Bool {
        guard let parentPath, let ownPath, !parentPath.isEmpty, !ownPath.isEmpty else { return false }
        var parentInfo = stat()
        var ownInfo = stat()
        if stat(parentPath, &parentInfo) == 0, stat(ownPath, &ownInfo) == 0 {
            return parentInfo.st_dev == ownInfo.st_dev && parentInfo.st_ino == ownInfo.st_ino
        }
        return URL(fileURLWithPath: parentPath).standardizedFileURL.path
            == URL(fileURLWithPath: ownPath).standardizedFileURL.path
    }

    /// 取进程可执行文件路径（proc_pidpath；应用沙盒允许 `process-info-pidinfo`）
    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// 当前 helper 是否由主 App 拉起：环境标记 + 父进程可执行文件 = 自身。
    /// 说明：这是纵深防御（拦住任意同用户进程 / shell 直接 `tShot --ocr-helper ...`）；
    /// 真正可靠的跨进程鉴权需要 XPC + audit token（检查调用方签名），本离线单文件工具不做 XPC。
    static func isTrustedHelperContext(environment: [String: String] = ProcessInfo.processInfo.environment,
                                       parentPID: pid_t = getppid()) -> Bool {
        guard environment[envKey] == "1" else { return false }
        guard let parentPath = executablePath(of: parentPID),
              let ownPath = executablePath(of: getpid()) else { return false }
        return isTrustedParent(parentPath: parentPath, ownPath: ownPath)
    }

    private static func validatePrivateDirectory(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(),
              (info.st_mode & 0o777) == 0o700 else {
            throw POSIXError(POSIXErrorCode.EACCES)
        }
    }

    private static func validatePrivateFileMetadata(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              (info.st_mode & 0o777) == 0o600,
              info.st_nlink == 1 else {
            throw POSIXError(POSIXErrorCode.EACCES)
        }
    }

    /// O_NOFOLLOW 打开 + 已打开 fd 上 fstat 校验 + 定长读（防符号链接 / 校验后换文件 / 超大分配）
    private static func readPrivateRegularFile(atPath path: String, maxBytes: Int) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try validatePrivateFileMetadata(info)
        guard info.st_size > 0, info.st_size <= off_t(maxBytes) else {
            throw POSIXError(POSIXErrorCode.EACCES)
        }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let got = read(fd, base.advanced(by: offset), raw.count - offset)
                if got < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if got == 0 { throw POSIXError(POSIXErrorCode.EIO) }
                offset += got
            }
        }
        return data
    }

    private static func validatePrivateInputFile(atPath path: String) throws {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try validatePrivateFileMetadata(info)
        guard info.st_size > 0, info.st_size <= off_t(maxRawByteCount) else {
            throw POSIXError(POSIXErrorCode.EACCES)
        }
    }

    /// 读取并校验 helper 请求文件：
    /// - 请求路径必须绝对；所在目录属于当前用户且权限 0700；请求文件为当前用户 0600 普通单链接文件（O_NOFOLLOW）
    /// - 请求 JSON 大小不超过 `maxRequestBytes`
    /// - `inputPath` 必须在请求同一 0700 工作目录内且为当前用户 0600 普通文件（主进程写到 workDir/input.rgba|png）
    /// 注意：同用户攻击者仍可自己造 0700/0600 文件，真正拦截直接拉起靠 `isTrustedHelperContext`；
    /// 这里保证 helper 只接受主进程约定格式，避免被指向任意输入路径的文件被利用。
    static func loadValidatedRequest(atPath path: String) throws -> Request {
        guard path.hasPrefix("/") else { throw POSIXError(POSIXErrorCode.EINVAL) }
        let dirPath = (path as NSString).deletingLastPathComponent
        try validatePrivateDirectory(dirPath)
        let data = try readPrivateRegularFile(atPath: path, maxBytes: maxRequestBytes)
        let request = try JSONDecoder().decode(Request.self, from: data)
        let inputPath = request.inputPath
        guard inputPath.hasPrefix("/") else { throw POSIXError(POSIXErrorCode.EINVAL) }
        let inputDir = URL(fileURLWithPath: inputPath).standardizedFileURL.deletingLastPathComponent().path
        let expectedDir = URL(fileURLWithPath: dirPath).standardizedFileURL.path
        guard inputDir == expectedDir else { throw POSIXError(POSIXErrorCode.EACCES) }
        try validatePrivateInputFile(atPath: inputPath)
        return request
    }

    /// 子进程入口：鉴权 + 读请求 → 直接跑 Vision → 响应 JSON 写到 stdout → 退出（不返回）。
    /// 请求带 `twoPhase` 时先接上 stdin 取消监视，再按「快速档 → 精确档」各写一行响应，两段都跑完才退出。
    static func runAsHelperAndExit(arguments: [String] = CommandLine.arguments) -> Never {
        guard let flagIndex = arguments.firstIndex(of: flag), flagIndex + 1 < arguments.count else {
            FileHandle.standardError.write(Data("missing request path\n".utf8))
            exit(2)
        }
        let requestPath = arguments[flagIndex + 1]
        do {
            guard isTrustedHelperContext() else { throw POSIXError(POSIXErrorCode.EPERM) }
            let request = try loadValidatedRequest(atPath: requestPath)
            if request.twoPhase == true {
                installStdinCancelWatch()
                let status = runTwoPhase(request: request) { line in
                    FileHandle.standardOutput.write(line)
                }
                exit(status)
            }
            let recognized = try recognizeAll(request: request)
            let data = encodeResponse(lines: recognized.lines, barcodes: recognized.barcodes)
            FileHandle.standardOutput.write(data)
            exit(0)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let data = encodeFailure(message)
            FileHandle.standardOutput.write(data)
            exit(1)
        }
    }

    /// 两段式主体（纯流程，可单测：`recognize` 默认走真实 Vision，测试可注入假实现）：
    /// 1) 读请求里的图（只读一次）；2) 快速档识别 → `emit` 一行 `stage = fast` 响应；
    /// 3) 精确档识别 → `emit` 一行 `stage = accurate` 响应。**两段都跑完才返回**，返回码 = 精确档是否成功。
    /// 单段失败只影响那一段的响应（快速档失败照样接着跑精确档；精确档失败前快速档结果已经写出）。
    /// 输入图读不出来（两段都用不了）→ 只写一条 `accurate` 失败响应，返回 1。
    static func runTwoPhase(request: Request, emit: (Data) -> Void,
                            recognize: ((CGImage, OCROptions) throws -> Decoded)? = nil) -> Int32 {
        let recognizeImpl: (CGImage, OCROptions) throws -> Decoded = recognize ?? { image, options in
            try recognizeAll(image: image, options: options, detectBarcodes: request.detectBarcodes)
        }
        let image: CGImage
        do {
            image = try loadInputImage(from: request)
        } catch {
            emit(encodeStageFailure(stage: .accurate, message: failureMessage(of: error)))
            return 1
        }
        var accurateOptions = options(from: request)
        accurateOptions.level = .accurate
        var fastOptions = accurateOptions
        fastOptions.level = .fast

        do {
            let fast = try recognizeImpl(image, fastOptions)
            emit(encodeStageResponse(stage: .fast, lines: fast.lines, barcodes: fast.barcodes))
        } catch {
            emit(encodeStageFailure(stage: .fast, message: failureMessage(of: error)))
        }

        do {
            let accurate = try recognizeImpl(image, accurateOptions)
            emit(encodeStageResponse(stage: .accurate, lines: accurate.lines, barcodes: accurate.barcodes))
            return 0
        } catch {
            emit(encodeStageFailure(stage: .accurate, message: failureMessage(of: error)))
            return 1
        }
    }

    private static func failureMessage(of error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// 子进程 stdin 取消监视的读取结果
    enum CancelWatchOutcome: Equatable {
        case cancelled   // 收到 `{"cancel":true}` 控制行
        case eof         // stdin 被主进程关掉（EOF）
        case readError   // 读 stdin 出错
    }

    /// 阻塞读 stdin 直到取消控制行 / EOF / 读错（可单测：传管道读端 fd）。
    /// 只解析按行的取消控制；其它行 / 坏行忽略继续读。
    static func watchStdinForCancel(fd: Int32 = STDIN_FILENO) -> CancelWatchOutcome {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                pending.append(contentsOf: chunk[0..<count])
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[..<newline])
                    pending = Data(pending[pending.index(after: newline)...])
                    if isCancelControl(line: line) { return .cancelled }
                }
            } else if count == 0 {
                return .eof
            } else if errno != EINTR {
                return .readError
            }
        }
    }

    /// 两段式子进程的取消监视：后台线程读 stdin；收到取消行 / EOF / 读错立刻 `_exit(0)`。
    /// 用 `_exit` 而不是 `exit`：此时主线程可能还在 Vision 计算栈里，直接结束进程、不跑清理。
    static func installStdinCancelWatch() {
        let thread = Thread {
            _ = watchStdinForCancel()
            _exit(0)
        }
        thread.start()
    }

    /// 直接在本进程里跑 Vision（**只有 helper 子进程会调**；主进程调会把模型常驻在 App 里）
    static func recognizeDirectly(inputPath: String, options: OCROptions) throws -> [OCRTextLine] {
        try recognizeAllDirectly(inputPath: inputPath, options: options, detectBarcodes: true).lines
    }

    /// 读取原始 RGBA 字节的尺寸 / 步长上界（防恶意请求用超大尺寸触发乘法溢出 / 超大内存分配）
    static let maxRawDimension = 32_768
    static let maxRawByteCount = 512 * 1024 * 1024

    /// 校验原始 RGBA 请求布局：合法返回总字节数，非法 / 溢出返回 nil
    static func validatedRawLayout(width: Int, height: Int, rowBytes: Int) -> (rowBytes: Int, byteCount: Int)? {
        guard width > 0, height > 0,
              width <= maxRawDimension, height <= maxRawDimension else { return nil }
        let (minRowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, rowBytes >= minRowBytes, rowBytes <= maxRawByteCount else { return nil }
        let (byteCount, byteOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !byteOverflow, byteCount > 0, byteCount <= maxRawByteCount else { return nil }
        return (rowBytes, byteCount)
    }

    /// 按请求读取输入图：优先原始 RGBA（主进程省掉 PNG 编解码），兼容旧 PNG 路径
    static func loadInputImage(from request: Request) throws -> CGImage {
        if request.inputFormat == "rgba" {
            guard let width = request.rawWidth,
                  let height = request.rawHeight,
                  let rowBytes = request.rawBytesPerRow,
                  let layout = validatedRawLayout(width: width, height: height, rowBytes: rowBytes),
                  let bitmapInfo = request.rawBitmapInfo else {
                throw OCRError.invalidImage
            }
            let inputURL = URL(fileURLWithPath: request.inputPath)
            // 先看文件大小，避免为非法 / 超大请求把整份文件读进内存
            // mappedIfSafe：整张 RGBA 输入可能十几 MB 以上，改走文件映射（按页读、不计进程脏页），
            // 别把整份文件拷进 helper 自己的堆里
            guard let fileSize = (try? inputURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  fileSize >= layout.byteCount, fileSize <= maxRawByteCount,
                  let data = try? Data(contentsOf: inputURL, options: .mappedIfSafe),
                  data.count >= layout.byteCount,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: layout.rowBytes, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                      provider: provider, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else {
                throw OCRError.invalidImage
            }
            return image
        }
        // 不把解码结果留在 source 的 purgeable 缓存里：识别完这张图就没人要了（helper 是短线进程）
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: request.inputPath) as CFURL, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw OCRError.invalidImage
        }
        return image
    }

    /// helper 按请求识别（rgba / png 都走这里）
    static func recognizeAll(request: Request) throws -> Decoded {
        let image = try loadInputImage(from: request)
        return try recognizeAll(image: image, options: options(from: request),
                                detectBarcodes: request.detectBarcodes)
    }

    /// 一次调用识别文字 + 二维码/条码（条码检测失败不影响文字结果）
    static func recognizeAllDirectly(inputPath: String, options: OCROptions,
                                     detectBarcodes: Bool) throws -> Decoded {
        let decodeOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: inputPath) as CFURL, decodeOptions),
              let image = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions) else {
            throw OCRError.invalidImage
        }
        return try recognizeAll(image: image, options: options, detectBarcodes: detectBarcodes)
    }

    /// 一次识别里文字 / 条码怎么跑（纯逻辑，可单测）
    enum RecognitionKind: Equatable {
        /// 只要文字：单独一次 `perform([text])`
        case textOnly
        /// 文字 + 条码合并在同一次 `perform([text, barcode])` 里跑（省 ~50–65ms）
        case textAndBarcodeCombined
    }

    /// 合并 perform 失败后按顺序回退的步骤：先文字单独跑（失败照旧抛出），再条码单独跑（失败只丢条码）
    enum RecognitionStep: Equatable {
        case textOnly
        case barcodeOnly
    }

    static let combinedFallbackSteps: [RecognitionStep] = [.textOnly, .barcodeOnly]

    static func recognitionKind(detectBarcodes: Bool) -> RecognitionKind {
        detectBarcodes ? .textAndBarcodeCombined : .textOnly
    }

    /// 条码观测的原始字段（只留纯数据，便于单测映射 / 去重逻辑）
    struct RawBarcode: Equatable {
        var payload: String?
        var symbology: String
        var boundingBox: CGRect
    }

    /// 条码映射（纯逻辑，与旧实现逐条等价）：按检测顺序，跳过空 payload、按 payload 去重（保留首次出现），
    /// 码制与归一化框原样带入。
    static func barcodes(fromRaw raw: [RawBarcode]) -> [OCRBarcode] {
        var seen = Set<String>()
        var result: [OCRBarcode] = []
        for item in raw {
            guard let payload = item.payload, !payload.isEmpty,
                  seen.insert(payload).inserted else { continue }
            result.append(OCRBarcode(payload: payload, symbology: item.symbology,
                                     boundingBox: item.boundingBox))
        }
        return result
    }

    /// 文字识别请求（选项 → Vision 请求，语言按当前系统支持列表过滤）
    private static func makeTextRequest(options: OCROptions) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = options.level == .accurate ? .accurate : .fast
        request.usesLanguageCorrection = options.usesLanguageCorrection
        request.automaticallyDetectsLanguage = options.automaticallyDetectsLanguage
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let languages = OCRLanguage.effectiveLanguages(requested: options.languages, supported: supported)
        if !languages.isEmpty {
            request.recognitionLanguages = languages
        }
        request.minimumTextHeight = options.minimumTextHeight
        return request
    }

    private static func lines(from request: VNRecognizeTextRequest) -> [OCRTextLine] {
        (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return OCRTextLine(
                text: candidate.string,
                confidence: candidate.confidence,
                boundingBox: CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
            )
        }
    }

    private static func barcodes(from request: VNDetectBarcodesRequest) -> [OCRBarcode] {
        barcodes(fromRaw: (request.results ?? []).map { observation in
            RawBarcode(payload: observation.payloadStringValue,
                       symbology: observation.symbology.rawValue,
                       boundingBox: observation.boundingBox)
        })
    }

    /// 识别文字 + 二维码/条码：
    /// - 要检测条码时，文字与条码合并在**同一次** `perform([textRequest, barcodeRequest])` 里跑
    ///   （两次请求共用一次 Vision 调度，比串行两次 perform 省 ~50–65ms）；结果分别从各自的 `results` 读，
    ///   映射 / 顺序 / 去重与旧实现完全一致。
    /// - 合并 perform 抛错时回退到旧的分步写法（`combinedFallbackSteps`：文字单独跑，失败照旧抛出；
    ///   条码单独跑，失败只丢条码、不影响文字结果）。
    static func recognizeAll(image: CGImage, options: OCROptions, detectBarcodes: Bool) throws -> Decoded {
        if recognitionKind(detectBarcodes: detectBarcodes) == .textAndBarcodeCombined {
            let textRequest = makeTextRequest(options: options)
            let barcodeRequest = VNDetectBarcodesRequest()
            let combinedHandler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try combinedHandler.perform([textRequest, barcodeRequest])
                return Decoded(lines: lines(from: textRequest), barcodes: barcodes(from: barcodeRequest))
            } catch {
                // 合并失败 → 走下面的分步回退（语义与旧实现一致）
            }
        }
        let textRequest = makeTextRequest(options: options)
        let textHandler = VNImageRequestHandler(cgImage: image, options: [:])
        try textHandler.perform([textRequest])
        let textLines = lines(from: textRequest)
        guard detectBarcodes else { return Decoded(lines: textLines, barcodes: []) }
        let barcodeRequest = VNDetectBarcodesRequest()
        let barcodeHandler = VNImageRequestHandler(cgImage: image, options: [:])
        var detected: [OCRBarcode] = []
        if (try? barcodeHandler.perform([barcodeRequest])) != nil {
            detected = barcodes(from: barcodeRequest)
        }
        return Decoded(lines: textLines, barcodes: detected)
    }
}
