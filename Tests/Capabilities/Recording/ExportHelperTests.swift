import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let tb = TestBed("ExportHelperTests.swift")

// 导出 helper（--export-helper）单测：
// - 协议消息：请求 / 事件的 JSON Lines 编解码往返、坏行跳过、增量切行（任意切分 / 半行 / 多行）
// - 请求校验：路径 / 格式 / 区间 / 源元数据 / 夹取后等于全程
// - 导出任务：同一份 `ExportHelperJob.execute` 跑真实 GIF / HEIC 裁剪，结果与进程内 `RecordingTrimmer` 一致
// - 子进程生命周期（假 helper 脚本）：成功 / 失败事件 / 崩溃无输出 / 终态不完整 / 启动失败 / 取消（含 SIGKILL 兜底）
// - 真 helper 进程（测试可执行文件自己当 helper）：请求 → 导出 → 终态 → 退出；stdin EOF 立即退出；坏输入走失败事件

// MARK: - 同步桥接（测试入口是同步顶层代码）

private func ehAwaitBounded<T>(seconds: TimeInterval = 20,
                               _ operation: @escaping @Sendable () async throws -> T)
    -> (result: Result<T, Error>?, elapsed: TimeInterval) {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error>!
    let started = Date()
    Task.detached {
        do { result = .success(try await operation()) }
        catch { result = .failure(error) }
        semaphore.signal()
    }
    let waited = semaphore.wait(timeout: .now() + seconds)
    let elapsed = Date().timeIntervalSince(started)
    return (waited == .success ? result : nil, elapsed)
}

// MARK: - 小工具

private final class EHProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func record(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private func ehTempURL(_ prefix: String, ext: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-\(prefix)-\(UUID().uuidString).\(ext)")
}

private func ehPixelBuffer(width: Int, height: Int, gray: UInt8) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferCGImageCompatibilityKey: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey: true
    ]
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let pointer = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        let row = pointer + y * bytesPerRow
        for x in 0..<width {
            let pixel = row + x * 4
            pixel[0] = gray
            pixel[1] = gray
            pixel[2] = gray
            pixel[3] = 255
        }
    }
    return buffer
}

private func ehImageSampleBuffer(ptsSeconds: Double, width: Int = 8, height: Int = 8,
                                 gray: UInt8 = 128) -> CMSampleBuffer? {
    guard let pixelBuffer = ehPixelBuffer(width: width, height: height, gray: gray) else { return nil }
    var formatDescription: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                       imageBuffer: pixelBuffer,
                                                       formatDescriptionOut: &formatDescription) == noErr,
          let format = formatDescription else { return nil }
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 60),
        presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                          imageBuffer: pixelBuffer,
                                                          formatDescription: format,
                                                          sampleTiming: &timing,
                                                          sampleBufferOut: &sampleBuffer)
    return status == noErr ? sampleBuffer : nil
}

/// 造一段 frames 帧 × 0.1 秒的动图（GIF / HEIC 序列）
private func ehMakeAnimation(at url: URL, format: VideoFormat, frames: Int = 10) throws {
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let writer = AnimatedImageVideoWriter()
    try writer.start(writingTo: url, pixelSize: RecordingPixelSize(width: 8, height: 8),
                     frameRate: 10, includesAudio: false, format: format)
    for index in 0..<frames {
        guard let buffer = ehImageSampleBuffer(ptsSeconds: Double(index) / 10.0,
                                               gray: UInt8((index * 20) % 256)) else {
            throw RecordingError.writerFailed("测试动图帧构造失败")
        }
        writer.append(buffer)
    }
    let finished = ehAwaitBounded(seconds: 30) { try await writer.finish() }
    if case .failure(let error)? = finished.result {
        throw error
    }
}

/// 读回动图帧数与各帧延迟合计（GIF / HEIC 序列通用）
private func ehAnimationInfo(_ url: URL, format: VideoFormat) -> (frames: Int, totalDelay: Double, loopCount: Int?) {
    guard let container = AnimatedImageContainer.resolve(format),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (0, 0, nil) }
    let count = CGImageSourceGetCount(source)
    var total = 0.0
    for index in 0..<count {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let dictionary = properties?[container.dictionaryKey] as? [String: Any]
        let unclamped = (dictionary?[container.unclampedDelayKey] as? NSNumber)?.doubleValue
        let clamped = (dictionary?[container.delayKey] as? NSNumber)?.doubleValue
        total += unclamped ?? clamped ?? 0
    }
    let containerProperties = CGImageSourceCopyProperties(source, nil) as? [String: Any]
    let containerDictionary = containerProperties?[container.dictionaryKey] as? [String: Any]
    let loop = (containerDictionary?[container.loopKey] as? NSNumber)?.intValue
    return (count, total, loop)
}

private func ehDelete(_ urls: URL...) {
    for url in urls {
        try? FileManager.default.removeItem(at: url)
    }
}

private func ehMessageText(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

/// 按当前界面语言拼「裁剪失败：」外层前缀（给跨语言断言用）
private func ehTrimFailedPrefix() -> String {
    let probe = "__EH_PROBE__"
    return L10n.t("裁剪失败：%@", "Trim failed: %@", probe).replacingOccurrences(of: probe, with: "")
}

/// 跑导出 helper 单测，返回失败断言数（0 = 全过）
func runExportHelperTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 请求构造 / 格式解析 / 校验
    // ============================================================

    let reqSourceURL = URL(fileURLWithPath: "/tmp/tshot-eh-source-\(UUID().uuidString).gif")
    let reqOutputURL = URL(fileURLWithPath: "/tmp/tshot-eh-output-\(UUID().uuidString).gif")
    let reqSource = RecordingResult(url: reqSourceURL, duration: 2.0, frameCount: 20,
                                    pixelSize: RecordingPixelSize(width: 16, height: 12), audioFrameCount: 0)
    let reqTrim = RecordingTrim(segments: [
        RecordingTrimSegment(start: 0.2, end: 0.9),
        RecordingTrimSegment(start: 1.1, end: 1.7)
    ])
    let request = ExportHelperRequest.make(result: reqSource, trim: reqTrim, format: .gif, outputURL: reqOutputURL)
    tb.expectEqual(request.inputPath, reqSourceURL.path, "请求 inputPath = 原片路径")
    tb.expectEqual(request.outputPath, reqOutputURL.path, "请求 outputPath = 输出路径")
    tb.expectEqual(request.format, "gif", "请求 format = VideoFormat.rawValue")
    tb.expectEqual(request.segments, [ExportHelperRequest.Segment(start: 0.2, end: 0.9),
                                      ExportHelperRequest.Segment(start: 1.1, end: 1.7)],
                   "请求 segments 按段映射")
    tb.expectClose(request.sourceDuration, 2.0, "请求带原片时长")
    tb.expectEqual(request.sourceFrameCount, 20, "请求带原片帧数")
    tb.expectEqual(request.pixelWidth, 16, "请求带原片像素宽")
    tb.expectEqual(request.pixelHeight, 12, "请求带原片像素高")
    tb.expectEqual(request.audioFrameCount, 0, "请求带原片音频帧数")
    tb.expectEqual(request.resolvedFormat, .gif, "format=gif 解析成 .gif")
    tb.expectEqual(request.resolvedTrim, reqTrim, "resolvedTrim 还原保留段")
    tb.expectEqual(request.resolvedSourceResult(), reqSource, "resolvedSourceResult 还原原片信息")
    tb.expect(request.validationFailure() == nil, "合法 GIF 请求通过校验")

    // 格式：只接 GIF / HEIC 动图
    var formatProbe = request
    for animated in [VideoFormat.gif, .heics] {
        formatProbe.format = animated.rawValue
        tb.expectEqual(formatProbe.resolvedFormat, animated, "resolvedFormat 认 \(animated.rawValue)")
        tb.expect(formatProbe.validationFailure() == nil, "\(animated.rawValue) 请求通过校验")
    }
    for unsupported in ["mp4", "hevc", "GIF", "", "jpeg"] {
        formatProbe.format = unsupported
        tb.expect(formatProbe.resolvedFormat == nil, "resolvedFormat 拒绝 \(unsupported.isEmpty ? "空串" : unsupported)")
        tb.expectEqual(formatProbe.validationFailure(), .unsupportedFormat, "校验拒绝非动图格式 \(unsupported)")
    }

    // 校验：路径
    var badProbe = request
    badProbe.inputPath = ""
    tb.expectEqual(badProbe.validationFailure(), .emptyInputPath, "空输入路径 → emptyInputPath")
    badProbe = request
    badProbe.outputPath = ""
    tb.expectEqual(badProbe.validationFailure(), .emptyOutputPath, "空输出路径 → emptyOutputPath")
    badProbe = request
    badProbe.outputPath = reqSourceURL.path
    tb.expectEqual(badProbe.validationFailure(), .inputEqualsOutput, "输入输出同一文件 → inputEqualsOutput")
    badProbe = request
    badProbe.inputPath = "/tmp/a/b/../out.gif"
    badProbe.outputPath = "/tmp/a/out.gif"
    tb.expectEqual(badProbe.validationFailure(), .inputEqualsOutput, "标准化后同一路径也判 inputEqualsOutput")

    // 校验：区间
    badProbe = request
    badProbe.segments = []
    tb.expectEqual(badProbe.validationFailure(), .noSegments, "空区间 → noSegments")
    badProbe = request
    badProbe.segments = [.init(start: 1.0, end: 1.0)]
    tb.expectEqual(badProbe.validationFailure(), .invalidSegment, "零长度区间 → invalidSegment")
    badProbe = request
    badProbe.segments = [.init(start: 1.0, end: 0.5)]
    tb.expectEqual(badProbe.validationFailure(), .invalidSegment, "倒置区间 → invalidSegment")
    badProbe = request
    badProbe.segments = [.init(start: -0.1, end: 0.5)]
    tb.expectEqual(badProbe.validationFailure(), .invalidSegment, "负起点 → invalidSegment")
    badProbe = request
    badProbe.segments = [.init(start: Double.nan, end: 0.5)]
    tb.expectEqual(badProbe.validationFailure(), .invalidSegment, "NaN 起点 → invalidSegment")
    badProbe = request
    badProbe.segments = [.init(start: 0.1, end: .infinity)]
    tb.expectEqual(badProbe.validationFailure(), .invalidSegment, "无穷终点 → invalidSegment")

    // 校验：源元数据
    let sourceMutators: [(inout ExportHelperRequest) -> Void] = [
        { $0.sourceDuration = -1 },
        { $0.sourceDuration = .nan },
        { $0.sourceFrameCount = -1 },
        { $0.pixelWidth = -1 },
        { $0.pixelHeight = -1 },
        { $0.audioFrameCount = -1 }
    ]
    for mutate in sourceMutators {
        badProbe = request
        mutate(&badProbe)
        tb.expectEqual(badProbe.validationFailure(), .invalidSource, "源元数据越界 → invalidSource")
    }

    // 校验：夹取后等于全程（没有可导的区间）
    badProbe = request
    badProbe.segments = [.init(start: 0, end: 2.0)]
    tb.expectEqual(badProbe.validationFailure(), .fullRange, "正好全程 → fullRange")
    badProbe.segments = [.init(start: 0, end: 99)]
    tb.expectEqual(badProbe.validationFailure(), .fullRange, "越界夹取后等于全程 → fullRange")
    tb.expectEqual(ExportHelperRequest.ValidationFailure.emptyInputPath.message,
                   L10n.t("导出请求无效。", "Invalid export request."), "校验失败文案统一")
    tb.expectEqual(ExportHelperRequest.ValidationFailure.fullRange.message,
                   L10n.t("导出请求无效。", "Invalid export request."), "全部校验失败共用同一文案")

    // ============================================================
    // MARK: - 线协议：请求 / 事件 JSON Lines 编解码
    // ============================================================

    do {
        let line = ExportHelperWire.encodeRequest(request)
        tb.expectEqual(line.last, 0x0A, "请求编码以换行结尾")
        tb.expect(!line.dropLast().contains(0x0A), "请求编码是单行（正文里没有换行）")
        tb.expectEqual(ExportHelperWire.decodeRequest(line: Data(line.dropLast())), request, "请求 JSON 往返一致")
        tb.expect(ExportHelperWire.decodeRequest(line: Data()) == nil, "空行解不出请求")
        tb.expect(ExportHelperWire.decodeRequest(line: Data("not json".utf8)) == nil, "坏 JSON 解不出请求")
        tb.expect(ExportHelperWire.decodeRequest(line: Data("{\"inputPath\":\"only\"}".utf8)) == nil,
                  "缺字段的请求解不出来")
    }

    do {
        let progress = ExportHelperMessage(event: .progress, progress: 0.4)
        let completed = ExportHelperMessage(event: .completed, duration: 0.75, frameCount: 8,
                                            pixelWidth: 16, pixelHeight: 12, audioFrameCount: 0)
        let failed = ExportHelperMessage(event: .failed, error: "裁剪区间里没有动图帧")
        for message in [progress, completed, failed] {
            let line = ExportHelperWire.encodeMessage(message)
            tb.expectEqual(line.last, 0x0A, "事件编码以换行结尾（\(message.event?.rawValue ?? "nil")）")
            tb.expectEqual(ExportHelperWire.decodeMessage(line: Data(line.dropLast())), message,
                           "事件 JSON 往返一致（\(message.event?.rawValue ?? "nil")）")
        }
        let unknownField = Data("{\"event\":\"completed\",\"duration\":1.5,\"frameCount\":3,\"futureField\":123}".utf8)
        tb.expectEqual(ExportHelperWire.decodeMessage(line: unknownField),
                       ExportHelperMessage(event: .completed, duration: 1.5, frameCount: 3),
                       "多出来的未知字段被忽略")
        let unknownEvent = Data("{\"event\":\"weird\"}".utf8)
        tb.expect(ExportHelperWire.decodeMessage(line: unknownEvent)?.event == nil, "未知事件名解成 nil（不崩）")
        tb.expect(ExportHelperWire.decodeMessage(line: Data()) == nil, "空行解不出事件")
        tb.expect(ExportHelperWire.decodeMessage(line: Data("{".utf8)) == nil, "坏 JSON 解不出事件")
        let empty = ExportHelperMessage()
        let emptyLine = ExportHelperWire.encodeMessage(empty)
        tb.expectEqual(ExportHelperWire.decodeMessage(line: Data(emptyLine.dropLast())), empty,
                       "全空事件编解码往返")
    }

    // ============================================================
    // MARK: - 增量切行 / 事件缓冲（任意切分都能拼回完整消息）
    // ============================================================

    do {
        var splitter = ExportHelperLineSplitter()
        splitter.append(Data("ab".utf8))
        tb.expect(splitter.nextLine() == nil, "没有换行前不吐行")
        splitter.append(Data("c\nde".utf8))
        tb.expectEqual(splitter.nextLine(), Data("abc".utf8), "跨块拼出第一行")
        tb.expect(splitter.nextLine() == nil, "第二行还没换行")
        splitter.append(Data("f\n\ng\n".utf8))
        tb.expectEqual(splitter.nextLine(), Data("def".utf8), "续上半行得到第二行")
        tb.expectEqual(splitter.nextLine(), Data(), "空行也原样吐出（空 Data）")
        tb.expectEqual(splitter.nextLine(), Data("g".utf8), "同一块里的后续行依次吐出")
        tb.expect(splitter.nextLine() == nil, "行吐完后没有剩余")
    }

    do {
        var buffer = ExportHelperMessageBuffer()
        let progressLine = ExportHelperWire.encodeMessage(ExportHelperMessage(event: .progress, progress: 0.5))
        let completedLine = ExportHelperWire.encodeMessage(ExportHelperMessage(event: .completed, duration: 0.5,
                                                                               frameCount: 5, pixelWidth: 8,
                                                                               pixelHeight: 8, audioFrameCount: 0))
        buffer.append(Data("garbage line\n".utf8))
        buffer.append(progressLine.prefix(4))
        tb.expect(buffer.nextMessage() == nil, "坏行 + 半行：什么都解不出来")
        buffer.append(progressLine.dropFirst(4))
        tb.expectEqual(buffer.nextMessage(), ExportHelperMessage(event: .progress, progress: 0.5),
                       "坏行被跳过、半行拼好：拿到 progress")
        tb.expect(buffer.nextMessage() == nil, "progress 后面没有更多完整消息")
        buffer.append(Data("{\"broken\n".utf8))
        buffer.append(completedLine.prefix(10))
        tb.expect(buffer.nextMessage() == nil, "坏 JSON 行 + 半行 completed：还没凑齐")
        buffer.append(completedLine.dropFirst(10) + progressLine)
        tb.expectEqual(buffer.nextMessage(),
                       ExportHelperMessage(event: .completed, duration: 0.5, frameCount: 5,
                                           pixelWidth: 8, pixelHeight: 8, audioFrameCount: 0),
                       "跳过坏行后拿到 completed")
        tb.expectEqual(buffer.nextMessage(), ExportHelperMessage(event: .progress, progress: 0.5),
                       "同一块里的下一条（progress）也拿到")
        tb.expect(buffer.nextMessage() == nil, "没有剩余消息")
    }

    // ============================================================
    // MARK: - shouldRun：隐藏参数 + 环境标记缺一不可
    // ============================================================

    tb.expect(ExportHelper.shouldRun(arguments: ["tShot", ExportHelper.flag],
                                     environment: [ExportHelper.envKey: "1"]),
              "参数 + 环境标记都在 → 作为 helper 启动")
    tb.expect(!ExportHelper.shouldRun(arguments: ["tShot"], environment: [ExportHelper.envKey: "1"]),
              "缺 --export-helper 参数 → 不当 helper")
    tb.expect(!ExportHelper.shouldRun(arguments: ["tShot", ExportHelper.flag], environment: [:]),
              "缺环境标记 → 不当 helper（防命令行误触）")
    tb.expect(!ExportHelper.shouldRun(arguments: ["tShot", ExportHelper.flag],
                                      environment: [ExportHelper.envKey: "0"]),
              "环境标记不是 1 → 不当 helper")
    tb.expectEqual(ExportHelper.flag, "--export-helper", "隐藏参数名固定")
    tb.expectEqual(ExportHelper.envKey, "TSHOT_EXPORT_HELPER", "环境标记名固定")

    // ============================================================
    // MARK: - 导出任务（与进程内 RecordingTrimmer 同一口径）
    // ============================================================

    for format in [VideoFormat.gif, .heics] {
        let sourceURL = ehTempURL("eh-job-src-\(format.rawValue)", ext: format.fileExtension)
        let directDest = ehTempURL("eh-job-direct-\(format.rawValue)", ext: format.fileExtension)
        let jobDest = ehTempURL("eh-job-helper-\(format.rawValue)", ext: format.fileExtension)
        do {
            try ehMakeAnimation(at: sourceURL, format: format, frames: 10)
            let source = RecordingResult(url: sourceURL, duration: 1.0, frameCount: 10,
                                         pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
            let trim = RecordingTrim(start: 0.2, end: 0.8)
            let clamped = trim.clamped(to: source.duration)

            let directOutcome = ehAwaitBounded {
                try await RecordingTrimmer.trimmed(source, trim: trim, format: format, destination: directDest)
            }
            let request = ExportHelperRequest.make(result: source, trim: clamped, format: format, outputURL: jobDest)
            let recorder = EHProgressRecorder()
            let jobOutcome = ehAwaitBounded {
                try await ExportHelperJob.execute(request) { recorder.record($0) }
            }
            switch (directOutcome.result, jobOutcome.result) {
            case (.success(let direct)?, .success(let job)?):
                tb.expectEqual(job.duration, direct.duration, "\(format.rawValue) 任务结果时长与进程内一致")
                tb.expectEqual(job.frameCount, direct.frameCount, "\(format.rawValue) 任务结果帧数与进程内一致")
                tb.expectEqual(job.pixelSize, direct.pixelSize, "\(format.rawValue) 任务结果像素尺寸与进程内一致")
                tb.expectEqual(job.audioFrameCount, 0, "\(format.rawValue) 动图导出无音频帧")
                tb.expectEqual(job.url.path, jobDest.path, "\(format.rawValue) 成品写到请求指定的输出路径")
                tb.expect(FileManager.default.fileExists(atPath: jobDest.path), "\(format.rawValue) 成品文件存在")
                tb.expect(FileManager.default.fileExists(atPath: directDest.path), "\(format.rawValue) 对照成品存在")
                let info = ehAnimationInfo(jobDest, format: format)
                let directInfo = ehAnimationInfo(directDest, format: format)
                tb.expectEqual(info.frames, directInfo.frames, "\(format.rawValue) 写出的帧数与进程内一致")
                tb.expectClose(info.totalDelay, directInfo.totalDelay, "\(format.rawValue) 总时长与进程内一致",
                               tolerance: 0.02)
                tb.expectClose(info.totalDelay, clamped.duration, "\(format.rawValue) 总时长 = 保留区间时长",
                               tolerance: 0.02)
                let progress = recorder.snapshot()
                tb.expect(!progress.isEmpty, "\(format.rawValue) 任务上报了进度")
                tb.expect(progress.allSatisfy { $0 >= 0 && $0 <= 1 }, "\(format.rawValue) 进度都落在 0...1")
                tb.expectClose(progress.last ?? -1, 1.0, "\(format.rawValue) 最后一帧进度到 1.0")
            case (.failure(let error)?, _):
                tb.expect(false, "\(format.rawValue) 进程内对照导出失败：\(error)")
            case (_, .failure(let error)?):
                tb.expect(false, "\(format.rawValue) helper 任务导出失败：\(error)")
            default:
                tb.expect(false, "\(format.rawValue) 导出超时未返回")
            }
        } catch {
            tb.expect(false, "\(format.rawValue) 造测试动图失败：\(error)")
        }
        ehDelete(sourceURL, directDest, jobDest)
    }

    // 任务失败：输入文件不存在 → 透传 RecordingTrimmer 的内层文案（不重复「裁剪失败：」前缀）
    do {
        let missingURL = ehTempURL("eh-missing", ext: "gif")
        let destURL = ehTempURL("eh-missing-out", ext: "gif")
        let source = RecordingResult(url: missingURL, duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
        let request = ExportHelperRequest.make(result: source, trim: RecordingTrim(start: 0.2, end: 0.8),
                                               format: .gif, outputURL: destURL)
        let outcome = ehAwaitBounded { try await ExportHelperJob.execute(request) }
        switch outcome.result {
        case .failure(let error)?:
            tb.expect(error is RecordingError, "输入不存在时任务抛 RecordingError")
            let message = ExportHelperJob.userMessage(for: error)
            tb.expect(!message.isEmpty, "失败有非空内层文案")
            tb.expect(!message.hasPrefix(ehTrimFailedPrefix()), "内层文案不带「裁剪失败：」前缀（外层会包）")
        case .success?:
            tb.expect(false, "输入不存在不该导出成功")
        case nil:
            tb.expect(false, "输入不存在任务超时未返回")
        }
        tb.expect(!FileManager.default.fileExists(atPath: destURL.path), "失败后输出路径没有残留")
    }

    // 任务拒绝不支持的格式（校验先于 ImageIO）
    do {
        let sourceURL = ehTempURL("eh-badfmt-src", ext: "gif")
        let destURL = ehTempURL("eh-badfmt-out", ext: "mp4")
        let source = RecordingResult(url: sourceURL, duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
        var mp4Probe = ExportHelperRequest.make(result: source, trim: RecordingTrim(start: 0.2, end: 0.8),
                                                format: .gif, outputURL: destURL)
        mp4Probe.format = "mp4"
        let mp4Request = mp4Probe
        let outcome = ehAwaitBounded { try await ExportHelperJob.execute(mp4Request) }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? ExportHelperJobError, .invalidRequest(.unsupportedFormat),
                           "任务先校验格式，拒绝 mp4")
            tb.expectEqual(ExportHelperJob.userMessage(for: error),
                           L10n.t("导出请求无效。", "Invalid export request."), "校验失败文案")
        case .success?:
            tb.expect(false, "mp4 请求不该被 helper 任务接受")
        case nil:
            tb.expect(false, "格式校验任务超时未返回")
        }
        tb.expect(!FileManager.default.fileExists(atPath: destURL.path), "被拒绝的请求没有产出文件")
    }

    // userMessage 映射：trimFailed 取内层；其它 RecordingError 取自身描述；未知错误取 localizedDescription
    do {
        tb.expectEqual(ExportHelperJob.userMessage(for: RecordingError.trimFailed("内层原因")), "内层原因",
                       "trimFailed 只取内层文案")
        tb.expectEqual(ExportHelperJob.userMessage(for: RecordingError.emptyRecording),
                       L10n.t("没有录到任何画面", "No frames were recorded"), "其它 RecordingError 用自身描述")
        let unknown = NSError(domain: "tshot.test", code: 42, userInfo: [NSLocalizedDescriptionKey: "陌生错误"])
        tb.expectEqual(ExportHelperJob.userMessage(for: unknown), "陌生错误", "未知错误用 localizedDescription")
    }

    // ============================================================
    // MARK: - 客户端：假 helper 脚本（成功 / 失败 / 崩溃 / 坏输出 / 启动失败）
    // ============================================================

    let stubDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-eh-stub-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: stubDir, withIntermediateDirectories: true)
    let stubSource = RecordingResult(url: stubDir.appendingPathComponent("src.gif"),
                                     duration: 1.0, frameCount: 10,
                                     pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
    let stubTrim = RecordingTrim(start: 0.2, end: 0.8)

    // 成功：读请求行 → 回 progress + completed
    do {
        let script = """
        IFS= read -r line
        case "$line" in
          *'"format":"gif"'*) ;;
          *) printf '{"event":"failed","error":"请求里缺 format=gif"}\\n'; exit 0 ;;
        esac
        printf '{"event":"progress","progress":0.5}\\n'
        printf '{"event":"completed","duration":0.6,"frameCount":6,"pixelWidth":8,"pixelHeight":8,"audioFrameCount":0}\\n'
        """
        let recorder = EHProgressRecorder()
        let outcome = ehAwaitBounded {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", script], onProgress: { recorder.record($0) })
        }
        switch outcome.result {
        case .success(let trimmed)?:
            tb.expectClose(trimmed.duration, 0.6, "假 helper 的 completed 时长被采用")
            tb.expectEqual(trimmed.frameCount, 6, "假 helper 的 completed 帧数被采用")
            tb.expectEqual(trimmed.pixelSize, RecordingPixelSize(width: 8, height: 8), "假 helper 的像素尺寸被采用")
            tb.expectEqual(trimmed.audioFrameCount, 0, "假 helper 的音频帧数被采用")
            tb.expectEqual(trimmed.url.deletingLastPathComponent().standardizedFileURL.path,
                           stubDir.standardizedFileURL.path, "输出落在原片同目录")
            tb.expect(trimmed.url.lastPathComponent.hasPrefix("tShot-trim-"), "输出文件名沿用 tShot-trim- 前缀")
            tb.expectEqual(trimmed.url.pathExtension, "gif", "输出扩展名跟随格式")
            let progress = recorder.snapshot()
            tb.expectEqual(progress, [0.5], "假 helper 的 progress 事件透传给回调")
        case .failure(let error)?:
            tb.expect(false, "假 helper 成功路径不该失败：\(error)")
        case nil:
            tb.expect(false, "假 helper 成功路径超时未返回")
        }
    }

    // 失败事件：错误文案原样包进 RecordingError.trimFailed
    do {
        let script = """
        IFS= read -r line
        printf '{"event":"failed","error":"裁剪区间里没有动图帧"}\\n'
        """
        let outcome = ehAwaitBounded {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", script])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError, .trimFailed("裁剪区间里没有动图帧"),
                           "failed 事件的内层文案原样包进 trimFailed")
            tb.expectEqual(ehMessageText(error), ehTrimFailedPrefix() + "裁剪区间里没有动图帧",
                           "失败对外文案 = 裁剪失败：+ 内层原因")
        case .success?:
            tb.expect(false, "failed 事件不该当成功")
        case nil:
            tb.expect(false, "假 helper 失败路径超时未返回")
        }
    }

    // 崩溃 / 没吐终态就退出（不读请求直接 exit 3）→ 「导出子进程出错。」，不挂死
    do {
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", "exit 3"])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError,
                           .trimFailed(L10n.t("导出子进程出错。", "The export helper failed.")),
                           "helper 无输出退出 → 导出子进程出错")
            tb.expect(outcome.elapsed < 3, "helper 崩溃后立刻收尾（\(outcome.elapsed)s）")
        case .success?:
            tb.expect(false, "helper 崩溃不该成功")
        case nil:
            tb.expect(false, "helper 崩溃路径超时未返回")
        }
    }

    // 输出坏行 / 没终态（有输出但都不是终态）→ 同样按「导出子进程出错」失败
    do {
        let script = """
        IFS= read -r line
        printf 'hello\\n{"event":"progress","progress":0.2}\\nnot json\\n'
        """
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", script])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError,
                           .trimFailed(L10n.t("导出子进程出错。", "The export helper failed.")),
                           "只有 progress / 坏行、没有终态 → 导出子进程出错")
        case .success?:
            tb.expect(false, "没有终态不该成功")
        case nil:
            tb.expect(false, "坏输出路径超时未返回")
        }
    }

    // 终态不完整（completed 缺 duration / frameCount）→ 导出子进程出错
    do {
        let script = """
        IFS= read -r line
        printf '{"event":"completed"}\\n'
        """
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", script])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError,
                           .trimFailed(L10n.t("导出子进程出错。", "The export helper failed.")),
                           "completed 缺元数据 → 导出子进程出错")
        case .success?:
            tb.expect(false, "completed 缺元数据不该成功")
        case nil:
            tb.expect(false, "不完整终态路径超时未返回")
        }
    }

    // 启动失败（可执行文件不存在）→ 导出子进程出错，很快返回
    do {
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/nonexistent/tshot-export-helper"),
                                                     arguments: [])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError,
                           .trimFailed(L10n.t("导出子进程出错。", "The export helper failed.")),
                           "helper 启动失败 → 导出子进程出错")
            tb.expect(outcome.elapsed < 2, "启动失败立刻返回（\(outcome.elapsed)s）")
        case .success?:
            tb.expect(false, "helper 启动失败不该成功")
        case nil:
            tb.expect(false, "启动失败路径超时未返回")
        }
    }

    // 全程裁剪（无需导出）→ 直接返回原结果，不拉起 helper（可执行文件不存在也不会失败）
    do {
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource,
                                                     trim: RecordingTrim.full(duration: stubSource.duration),
                                                     format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/nonexistent/tshot-export-helper"),
                                                     arguments: [])
        }
        if case .success(let result)? = outcome.result {
            tb.expectEqual(result, stubSource, "全程区间原样返回原结果、不拉 helper")
        } else {
            tb.expect(false, "全程区间不该走 helper 也不该失败")
        }
    }

    // 非动图格式直接拒（校验先于拉起进程）
    do {
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .mp4,
                                                     executableURL: URL(fileURLWithPath: "/nonexistent/tshot-export-helper"),
                                                     arguments: [])
        }
        switch outcome.result {
        case .failure(let error)?:
            tb.expectEqual(error as? RecordingError,
                           .trimFailed(L10n.t("导出请求无效。", "Invalid export request.")),
                           "非动图格式请求直接判无效（不拉 helper）")
        case .success?:
            tb.expect(false, "非动图格式不该成功")
        case nil:
            tb.expect(false, "非动图格式路径超时未返回")
        }
    }

    // 失败时删掉半成品：先放一个同名前缀的旧产物？输出路径由客户端生成，这里验证 helper 自己写了一半的输出会被清掉
    do {
        let script = """
        IFS= read -r line
        printf 'partial-data' > "$(printf '%s' "$line" | sed -n 's/.*"outputPath":"\\([^"]*\\)".*/\\1/p')"
        printf '{"event":"failed","error":"动图收尾失败"}\\n'
        """
        let outcome = ehAwaitBounded(seconds: 5) {
            try await ExportHelperClient.performTrim(result: stubSource, trim: stubTrim, format: .gif,
                                                     executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                     arguments: ["-c", script])
        }
        switch outcome.result {
        case .failure?:
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: stubDir.path)) ?? []
            tb.expect(!leftovers.contains { $0.hasPrefix("tShot-trim-") },
                      "失败后客户端删掉了 helper 写的半成品（残留：\(leftovers)）")
        case .success?:
            tb.expect(false, "写半成品后 failed 不该成功")
        case nil:
            tb.expect(false, "半成品清理路径超时未返回")
        }
    }

    // 取消：运行中取消 → 终止子进程（SIGTERM，必要时 SIGKILL）并抛 CancellationError
    do {
        let pidFile = stubDir.appendingPathComponent("helper-pid.txt")
        let script = """
        echo $$ > "$1"
        exec sleep 30
        """
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<RecordingResult, Error>?
        let task = Task.detached {
            do {
                let trimmed = try await ExportHelperClient.performTrim(
                    result: stubSource, trim: stubTrim, format: .gif,
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", script, "sh", pidFile.path])
                result = .success(trimmed)
            } catch {
                result = .failure(error)
            }
            semaphore.signal()
        }
        // 等 helper 写下 pid（已经真的跑起来了）再取消
        let pidDeadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: pidFile.path), Date() < pidDeadline {
            usleep(20_000)
        }
        let cancelStarted = Date()
        task.cancel()
        let waited = semaphore.wait(timeout: .now() + 4) == .success
        let cancelElapsed = Date().timeIntervalSince(cancelStarted)
        tb.expect(waited, "运行中取消 4 秒内返回")
        if waited {
            switch result {
            case .failure(let error)?:
                tb.expect(error is CancellationError, "运行中取消抛 CancellationError")
            case .success?:
                tb.expect(false, "运行中取消不该成功")
            case nil:
                tb.expect(false, "取消路径没有结果")
            }
            tb.expect(cancelElapsed < 3, "取消后及时终止子进程（\(cancelElapsed)s）")
        } else {
            tb.expect(false, "取消计时略过")
        }
        if let text = try? String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), let pid = Int32(text) {
            // 等一小会儿让 SIGKILL 兜底（0.5s）生效
            let aliveDeadline = Date().addingTimeInterval(2)
            var alive = true
            while Date() < aliveDeadline {
                errno = 0
                alive = kill(pid, 0) == 0 || errno == EPERM
                if !alive { break }
                usleep(20_000)
            }
            tb.expect(!alive, "取消后 helper 子进程已退出（pid \(pid)）")
        } else {
            tb.expect(false, "未拿到被取消 helper 的 pid")
        }
    }

    // 启动前 / 启动中立即取消：不挂死，抛 CancellationError
    do {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<RecordingResult, Error>?
        let task = Task.detached {
            do {
                let trimmed = try await ExportHelperClient.performTrim(
                    result: stubSource, trim: stubTrim, format: .gif,
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: ["-c", "exec sleep 30"])
                result = .success(trimmed)
            } catch {
                result = .failure(error)
            }
            semaphore.signal()
        }
        task.cancel()
        let waited = semaphore.wait(timeout: .now() + 4) == .success
        tb.expect(waited, "启动前 / 启动中立即取消 4 秒内返回")
        if waited {
            switch result {
            case .failure(let error)?:
                tb.expect(error is CancellationError, "立即取消抛 CancellationError")
            case .success?:
                tb.expect(false, "立即取消不该成功")
            case nil:
                tb.expect(false, "立即取消没有结果")
            }
        }
    }

    // 取消与请求写竞态（旧实现：取消先到先关 stdin，worker 随后对已关 FileHandle 写请求 → ObjC 异常崩进程）：
    // 反复在不同时刻取消，要求每次都干净返回 CancellationError、不崩不挂
    do {
        var okRounds = 0
        let rounds = 12
        for round in 0..<rounds {
            let semaphore = DispatchSemaphore(value: 0)
            var result: Result<RecordingResult, Error>?
            let task = Task.detached {
                do {
                    let trimmed = try await ExportHelperClient.performTrim(
                        result: stubSource, trim: stubTrim, format: .gif,
                        executableURL: URL(fileURLWithPath: "/bin/sh"),
                        arguments: ["-c", "exec sleep 30"])
                    result = .success(trimmed)
                } catch {
                    result = .failure(error)
                }
                semaphore.signal()
            }
            // 取消时刻铺开：0ms / 1ms / 2ms … 让取消落在启动前、启动中、请求写前后各个时窗
            if round > 0 { usleep(UInt32(round) * 1_000) }
            task.cancel()
            let waited = semaphore.wait(timeout: .now() + 4) == .success
            if waited, case .failure(let error)? = result, error is CancellationError { okRounds += 1 }
        }
        tb.expectEqual(okRounds, rounds, "取消与请求写竞态：12 轮立即 / 错峰取消都干净抛 CancellationError（不崩不挂）")
    }

    // ============================================================
    // MARK: - 真 helper 进程端到端（测试可执行文件自己当 helper）
    // ============================================================

    // Xcode 的 XCTest 宿主不是本仓库可执行文件（`Tests/Support/main.swift` 不参与该 target），跳过进程级 e2e
    let runningUnderXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
    if !runningUnderXCTest, let selfExecutable = Bundle.main.executableURL {
        let e2eDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-eh-e2e-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: e2eDir, withIntermediateDirectories: true)
        let e2eSourceURL = e2eDir.appendingPathComponent("source.gif")
        do {
            try ehMakeAnimation(at: e2eSourceURL, format: .gif, frames: 10)
            let source = RecordingResult(url: e2eSourceURL, duration: 1.0, frameCount: 10,
                                         pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
            let trim = RecordingTrim(start: 0.2, end: 0.8)
            let recorder = EHProgressRecorder()
            let e2eOutcome = ehAwaitBounded(seconds: 30) {
                try await RecordingExport.trimmed(source, trim: trim, format: .gif,
                                                  onProgress: { recorder.record($0) })
            }
            switch e2eOutcome.result {
            case .success(let trimmed)?:
                tb.expect(FileManager.default.fileExists(atPath: trimmed.url.path),
                          "真 helper 进程导出的成品文件存在")
                tb.expectEqual(trimmed.url.pathExtension, "gif", "真 helper 成品扩展名 gif")
                tb.expectClose(trimmed.duration, 0.6, "真 helper 返回的时长 = 保留区间 0.2→0.8 里的 0.6s")
                tb.expectEqual(trimmed.frameCount, 6, "真 helper 返回的帧数 = 10 帧 × 0.6s")
                let info = ehAnimationInfo(trimmed.url, format: .gif)
                tb.expectEqual(info.frames, 6, "真 helper 写出的 GIF 是 6 帧")
                tb.expectClose(info.totalDelay, 0.6, "真 helper 写出的 GIF 总时长 0.6s", tolerance: 0.02)
                let progress = recorder.snapshot()
                tb.expect(!progress.isEmpty, "真 helper 透传了进度事件")
                tb.expectClose(progress.last ?? -1, 1.0, "真 helper 的最后进度到 1.0")
                // 与进程内导出的对照：同参数结果一致
                let directDest = ehTempURL("eh-e2e-direct", ext: "gif")
                let directOutcome = ehAwaitBounded {
                    try await RecordingTrimmer.trimmed(source, trim: trim, format: .gif, destination: directDest)
                }
                if case .success? = directOutcome.result {
                    let directInfo = ehAnimationInfo(directDest, format: .gif)
                    tb.expectEqual(info.frames, directInfo.frames, "真 helper 与进程内导出的帧数一致")
                    tb.expectClose(info.totalDelay, directInfo.totalDelay, "真 helper 与进程内导出的总时长一致",
                                   tolerance: 0.02)
                } else {
                    tb.expect(false, "进程内对照导出失败")
                }
                ehDelete(trimmed.url, directDest)
            case .failure(let error)?:
                tb.expect(false, "真 helper 导出不该失败：\(error)")
            case nil:
                tb.expect(false, "真 helper 导出 30 秒内未返回")
            }

            // 真 helper 走失败事件：坏输入 → 失败文案以「裁剪失败：」开头、不是通用「导出子进程出错」
            let corruptDir = e2eDir.appendingPathComponent("corrupt", isDirectory: true)
            try? FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
            let corruptURL = corruptDir.appendingPathComponent("corrupt.gif")
            try? Data("this is not a gif".utf8).write(to: corruptURL)
            let corruptResult = RecordingResult(url: corruptURL, duration: 1.0, frameCount: 10,
                                                pixelSize: RecordingPixelSize(width: 8, height: 8), audioFrameCount: 0)
            let helperEnvironment: [String: String] = {
                var env = ProcessInfo.processInfo.environment
                env[ExportHelper.envKey] = "1"
                return env
            }()
            let failureOutcome = ehAwaitBounded(seconds: 30) {
                try await ExportHelperClient.performTrim(result: corruptResult, trim: trim, format: .gif,
                                                         executableURL: selfExecutable,
                                                         arguments: [ExportHelper.flag],
                                                         environment: helperEnvironment)
            }
            switch failureOutcome.result {
            case .failure(let error)?:
                let text = ehMessageText(error)
                tb.expect(text.hasPrefix(ehTrimFailedPrefix()), "坏输入经真 helper 失败：文案以「裁剪失败：」开头（\(text)）")
                tb.expect(!text.contains(L10n.t("导出子进程出错。", "The export helper failed.")),
                          "坏输入是 helper 明确回报的失败，不是通用的「导出子进程出错」")
            case .success?:
                tb.expect(false, "坏输入经真 helper 不该成功")
            case nil:
                tb.expect(false, "坏输入经真 helper 超时未返回")
            }
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: corruptDir.path)) ?? []
            tb.expect(!leftovers.contains { $0.hasPrefix("tShot-trim-") },
                      "真 helper 失败后没有留下 tShot-trim- 半成品（残留：\(leftovers.filter { $0.hasPrefix("tShot-trim-") })）")
            ehDelete(corruptURL)

            // stdin 直接关掉（等价主进程退出 / 取消）：helper 读到 EOF 立刻退出，不留孤儿进程
            let eofProcess = Process()
            eofProcess.executableURL = selfExecutable
            eofProcess.arguments = [ExportHelper.flag]
            eofProcess.environment = helperEnvironment
            let eofInput = Pipe()
            eofProcess.standardInput = eofInput
            eofProcess.standardOutput = Pipe()
            eofProcess.standardError = FileHandle.nullDevice
            do {
                try eofProcess.run()
                try eofInput.fileHandleForWriting.close()
                let deadline = Date().addingTimeInterval(3)
                while eofProcess.isRunning, Date() < deadline {
                    usleep(20_000)
                }
                tb.expect(!eofProcess.isRunning, "stdin 关闭后 helper 读到 EOF 立刻退出")
                if eofProcess.isRunning {
                    eofProcess.terminate()
                }
            } catch {
                tb.expect(false, "拉起真 helper 测 EOF 失败：\(error)")
            }
        } catch {
            tb.expect(false, "真 helper e2e 造素材失败：\(error)")
        }
        ehDelete(e2eSourceURL)
        try? FileManager.default.removeItem(at: e2eDir)
    }

    try? FileManager.default.removeItem(at: stubDir)
    if tb.failures == 0 {
        print("✅ 导出 helper \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 导出 helper \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
