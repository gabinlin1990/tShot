import Foundation

/// 导出 helper 的 IPC 消息（主进程 ↔ 子进程共用，纯 Codable）。
///
/// 背景：GIF / HEIC 动图导出（`RecordingTrimmer`：ImageIO 逐帧解码 + 整段编码缓冲）在长动图上
/// 峰值能顶到几百 MB。这段内存搬进一次性导出子进程（`--export-helper`，见 `ExportHelper`）：
/// 主进程只收发 JSON 行、不再扛 ImageIO 的整段缓冲；helper 导完就退出，内存全还给系统。
///
/// 协议（stdin / stdout 各走 JSON Lines：一行一条 UTF-8 JSON + `\n`）：
/// - 主进程 → helper：第一行是导出请求 `ExportHelperRequest`（输入文件 + 参数 + 输出路径）；
///   之后主进程关掉 stdin（EOF）表示取消 / 不要结果了，helper 立刻丢掉半成品退出
/// - helper → 主进程：若干 `progress` 事件（可选，0...1）+ 一条终态 `completed` / `failed`
struct ExportHelperRequest: Codable, Equatable, Sendable {
    /// 一段要保留的区间（秒），对应 `RecordingTrimSegment`
    struct Segment: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
    }

    /// 输入文件路径（主进程录出来的临时动图）
    var inputPath: String
    /// 输出文件路径（主进程指定的临时成品路径；成功后才由主进程拿去保存 / 写剪贴板）
    var outputPath: String
    /// 目标格式：`VideoFormat.rawValue`（只支持 `gif` / `heics`）
    var format: String
    /// 保留段（升序、非空；主进程已按原片时长夹取过）
    var segments: [Segment]
    /// 原片元数据（helper 据此还原 `RecordingResult` 交给 `RecordingTrimmer`）
    var sourceDuration: Double
    var sourceFrameCount: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var audioFrameCount: Int

    /// 主进程打包一次导出请求（`trim` 应为已夹取的区间；输出路径由调用方指定）
    static func make(result: RecordingResult, trim: RecordingTrim, format: VideoFormat, outputURL: URL) -> ExportHelperRequest {
        ExportHelperRequest(inputPath: result.url.path,
                            outputPath: outputURL.path,
                            format: format.rawValue,
                            segments: trim.segments.map { Segment(start: $0.start, end: $0.end) },
                            sourceDuration: result.duration,
                            sourceFrameCount: result.frameCount,
                            pixelWidth: result.pixelSize.width,
                            pixelHeight: result.pixelSize.height,
                            audioFrameCount: result.audioFrameCount)
    }

    /// 目标格式解析（只认 GIF / HEIC 动图；MP4 / HEVC 不走这套 helper）
    var resolvedFormat: VideoFormat? {
        guard let format = VideoFormat(rawValue: format), AnimatedImageContainer.resolve(format) != nil else { return nil }
        return format
    }

    var resolvedTrim: RecordingTrim {
        RecordingTrim(segments: segments.map { RecordingTrimSegment(start: $0.start, end: $0.end) })
    }

    func resolvedSourceResult() -> RecordingResult {
        RecordingResult(url: URL(fileURLWithPath: inputPath),
                        duration: sourceDuration,
                        frameCount: sourceFrameCount,
                        pixelSize: RecordingPixelSize(width: pixelWidth, height: pixelHeight),
                        audioFrameCount: audioFrameCount)
    }

    /// 校验不通过的原因（纯逻辑：主进程打包后与 helper 收到请求后各跑一遍，坏请求不走到 ImageIO）
    enum ValidationFailure: String, Equatable, Sendable {
        case emptyInputPath
        case emptyOutputPath
        case inputEqualsOutput
        case unsupportedFormat
        case noSegments
        case invalidSegment
        case invalidSource
        /// 区间夹取后等于全程（没什么可导的；调用方本该走「不裁剪」原样返回）
        case fullRange

        /// 面向用户的说明（主进程 / helper 两边共用，不新增数据库条目以外的文案）
        var message: String {
            L10n.t("导出请求无效。", "Invalid export request.")
        }
    }

    /// 请求是否可执行；合法返回 nil
    func validationFailure() -> ValidationFailure? {
        guard !inputPath.isEmpty else { return .emptyInputPath }
        guard !outputPath.isEmpty else { return .emptyOutputPath }
        guard URL(fileURLWithPath: inputPath).standardizedFileURL.path
            != URL(fileURLWithPath: outputPath).standardizedFileURL.path else { return .inputEqualsOutput }
        guard resolvedFormat != nil else { return .unsupportedFormat }
        guard !segments.isEmpty else { return .noSegments }
        for segment in segments {
            guard segment.start.isFinite, segment.end.isFinite,
                  segment.start >= 0, segment.end > segment.start else { return .invalidSegment }
        }
        guard sourceDuration.isFinite, sourceDuration >= 0, sourceFrameCount >= 0,
              pixelWidth >= 0, pixelHeight >= 0, audioFrameCount >= 0 else { return .invalidSource }
        guard !resolvedTrim.clamped(to: sourceDuration).isFull(duration: sourceDuration) else { return .fullRange }
        return nil
    }
}

/// helper → 主进程的事件（一行一条）
struct ExportHelperMessage: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable {
        case progress, completed, failed
    }

    /// 事件类型；缺省 / 未知值解成 nil（调用方按坏行丢掉）
    var event: Event? = nil
    /// progress：0...1 的导出进度（可选）
    var progress: Double? = nil
    /// completed：导出结果元数据（主进程据此还原 `RecordingResult`，输出路径沿用请求里的）
    var duration: Double? = nil
    var frameCount: Int? = nil
    var pixelWidth: Int? = nil
    var pixelHeight: Int? = nil
    var audioFrameCount: Int? = nil
    /// failed：面向用户的失败说明（已经是 `RecordingError.trimFailed` 内层文案，主进程直接包回去）
    var error: String? = nil
}

/// JSON Lines 线协议：一条消息一行（UTF-8 JSON + `\n`），两边共用同一套编解码。
enum ExportHelperWire {
    /// 编码请求为一行（JSON + `\n`）；编码失败时退化成只有换行的空行（对端解码得到 nil）
    static func encodeRequest(_ request: ExportHelperRequest) -> Data {
        encodeLine(request)
    }

    /// 编码事件为一行（JSON + `\n`）
    static func encodeMessage(_ message: ExportHelperMessage) -> Data {
        encodeLine(message)
    }

    /// 解码一行请求（空行 / 坏 JSON → nil）
    static func decodeRequest(line: Data) -> ExportHelperRequest? {
        decodeLine(ExportHelperRequest.self, line: line)
    }

    /// 解码一行事件（空行 / 坏 JSON → nil）
    static func decodeMessage(line: Data) -> ExportHelperMessage? {
        decodeLine(ExportHelperMessage.self, line: line)
    }

    private static func encodeLine<T: Encodable>(_ value: T) -> Data {
        var out = (try? JSONEncoder().encode(value)) ?? Data()
        out.append(0x0A)
        return out
    }

    private static func decodeLine<T: Decodable>(_ type: T.Type, line: Data) -> T? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(type, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到任意切分（半行 / 多行 / 一行拆两次）都能拼回完整行。
/// `nextLine` 返回不含 `\n` 的一行（空行返回空 Data，由上层决定要不要丢）。
struct ExportHelperLineSplitter {
    private var buffer = Data()

    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    mutating func nextLine() -> Data? {
        guard let newline = buffer.firstIndex(of: 0x0A) else { return nil }
        let line = Data(buffer[..<newline])
        buffer = Data(buffer[buffer.index(after: newline)...])
        return line
    }
}

/// 按字节流解出完整事件：`append` 喂读到的字节，`nextMessage` 每次吐一条完整消息；
/// 解不出来的坏行（空行 / 坏 JSON）直接跳过，不挡住后面的好行。
struct ExportHelperMessageBuffer {
    private var splitter = ExportHelperLineSplitter()

    mutating func append(_ data: Data) {
        splitter.append(data)
    }

    mutating func nextMessage() -> ExportHelperMessage? {
        while let line = splitter.nextLine() {
            if let message = ExportHelperWire.decodeMessage(line: line) {
                return message
            }
        }
        return nil
    }
}
