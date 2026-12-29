import AudioToolbox
import CoreGraphics
import CoreMedia
import Foundation

private let tb = TestBed("RecordingAudioTests.swift")

// 录屏音频单测：LPCM 编解码 / 重采样 / 混音 / 限幅（纯逻辑）+ 两路对齐混音器
// + 麦克风选项持久化 + 麦克风权限决策 + ScreenRecorder 麦克风接线（mock 采集 / mock 流 / mock 写入器）

private func aExpectChunk(_ chunk: RecordingAudioChunk?, left: [Float], right: [Float],
                          _ message: String, line: Int = #line) {
    guard let chunk else {
        tb.expect(false, "\(message)（chunk 为 nil）", line: line)
        return
    }
    tb.expectEqual(chunk.left.count, left.count, "\(message) 左声道长度", line: line)
    tb.expectEqual(chunk.right.count, right.count, "\(message) 右声道长度", line: line)
    guard chunk.left.count == left.count, chunk.right.count == right.count else { return }
    var leftOK = true
    var rightOK = true
    for index in 0..<left.count {
        if abs(chunk.left[index] - left[index]) > 0.0005 { leftOK = false }
        if abs(chunk.right[index] - right[index]) > 0.0005 { rightOK = false }
    }
    tb.expect(leftOK, "\(message) 左声道值 \(chunk.left)", line: line)
    tb.expect(rightOK, "\(message) 右声道值 \(chunk.right)", line: line)
}

// MARK: - 构造测试用 LPCM CMSampleBuffer

private func aFloatBytes(_ values: [Float]) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(values.count * 4)
    for value in values {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
    }
    return bytes
}

private func aFloat64Bytes(_ values: [Double]) -> [UInt8] {
    var bytes: [UInt8] = []
    for value in values {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
    }
    return bytes
}

private func aInt16Bytes(_ values: [Int16]) -> [UInt8] {
    var bytes: [UInt8] = []
    for value in values {
        var bits = UInt16(bitPattern: value).littleEndian
        withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
    }
    return bytes
}

private func aMakeLPCMBuffer(sampleRate: Double,
                             channels: Int,
                             bits: Int,
                             isFloat: Bool,
                             nonInterleaved: Bool,
                             payload: [UInt8],
                             frames: Int,
                             pts: CMTime,
                             formatID: AudioFormatID = kAudioFormatLinearPCM) -> CMSampleBuffer? {
    var flags: AudioFormatFlags = 0
    if isFloat { flags |= kAudioFormatFlagIsFloat }
    if !nonInterleaved { flags |= kAudioFormatFlagIsPacked }
    if nonInterleaved { flags |= kAudioFormatFlagIsNonInterleaved }
    let bytesPerSample = bits / 8
    let bytesPerFrame = nonInterleaved ? UInt32(bytesPerSample) : UInt32(bytesPerSample * channels)
    var asbd = AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: formatID,
        mFormatFlags: flags,
        mBytesPerPacket: bytesPerFrame,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytesPerFrame,
        mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: UInt32(bits),
        mReserved: 0
    )
    var format: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
                                         layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                         extensions: nil, formatDescriptionOut: &format) == noErr,
          let format else { return nil }

    let length = max(1, payload.count)
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                             blockLength: length, blockAllocator: kCFAllocatorDefault,
                                             customBlockSource: nil, offsetToData: 0, dataLength: payload.count,
                                             flags: kCMBlockBufferAssureMemoryNowFlag,
                                             blockBufferOut: &block) == kCMBlockBufferNoErr,
          let block else { return nil }
    if !payload.isEmpty {
        let status = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block,
                                                 offsetIntoDestination: 0, dataLength: payload.count)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
    }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                                    presentationTimeStamp: pts,
                                    decodeTimeStamp: .invalid)
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true,
                                      makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                                      sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                      sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                      sampleBufferOut: &sampleBuffer)
    guard status == noErr else { return nil }
    return sampleBuffer
}

/// 规范 48kHz 立体声 Float32 交错缓冲（和混音器输出同格式）
private func aCanonicalBuffer(left: [Float], right: [Float], pts: CMTime) -> CMSampleBuffer? {
    RecordingAudioPCM.makeSampleBuffer(RecordingAudioChunk(left: left, right: right), pts: pts)
}

/// 单声道 48kHz Float32 缓冲（模拟麦克风采集输出）
private func aMonoBuffer(_ samples: [Float], pts: CMTime) -> CMSampleBuffer? {
    aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 32, isFloat: true, nonInterleaved: false,
                    payload: aFloatBytes(samples), frames: samples.count, pts: pts)
}

private func aPTS(seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 48000)
}

private func aPTS(sample: Int64) -> CMTime {
    CMTime(value: sample, timescale: 48000)
}

// MARK: - Mock 流 / 麦克风 / 写入器

private final class AudioMockStream: ScreenStreaming {
    var startCount = 0
    var stopCount = 0
    var startError: Error?
    var lastOptions: RecordingOptions?
    var onFrame: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?

    func start(region: RecordingRegion,
               options: RecordingOptions,
               excludingWindowNumbers: Set<CGWindowID>,
               onFrame: @escaping (CMSampleBuffer) -> Void,
               onAudio: @escaping (CMSampleBuffer) -> Void) async throws {
        startCount += 1
        if let startError { throw startError }
        lastOptions = options
        self.onFrame = onFrame
        self.onAudio = onAudio
    }

    func stop() async {
        stopCount += 1
        onFrame = nil
        onAudio = nil
    }

    func emit(_ sampleBuffer: CMSampleBuffer) { onFrame?(sampleBuffer) }
    func emitAudio(_ sampleBuffer: CMSampleBuffer) { onAudio?(sampleBuffer) }
}

private final class MockMicrophone: MicrophoneCapturing {
    var onSample: ((CMSampleBuffer) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    var startError: Error?

    func start() throws {
        startCount += 1
        if let startError { throw startError }
    }

    func stop() {
        stopCount += 1
    }

    func emit(_ sampleBuffer: CMSampleBuffer) {
        onSample?(sampleBuffer)
    }
}

private final class AudioMockWriter: VideoFrameWriting {
    var isReadyForMoreMediaData = true
    private(set) var frameCount = 0
    private(set) var audioFrameCount = 0
    var startError: Error?
    var startedURL: URL?
    var startedIncludesAudio: Bool?
    var appendCount = 0
    var appendAudioCount = 0
    var appendedAudio: [CMSampleBuffer] = []
    var finished = false
    var cancelled = false

    func start(writingTo url: URL, pixelSize: RecordingPixelSize, frameRate: Int, includesAudio: Bool, format: VideoFormat) throws {
        if let startError { throw startError }
        startedURL = url
        startedIncludesAudio = includesAudio
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        appendCount += 1
        frameCount += 1
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        appendAudioCount += 1
        audioFrameCount += 1
        appendedAudio.append(sampleBuffer)
    }

    func finish() async throws -> RecordingResult {
        finished = true
        return RecordingResult(url: startedURL ?? URL(fileURLWithPath: "/tmp/audio-mock.mp4"),
                               duration: 1,
                               frameCount: appendCount,
                               pixelSize: RecordingPixelSize(width: 2, height: 2),
                               audioFrameCount: appendAudioCount)
    }

    func cancel() {
        cancelled = true
    }
}

private func aRun<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error> = .failure(RecordingError.notRecording)
    Task {
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()
    return result
}

/// 视频测试帧：只带 PTS 的最小 CMSampleBuffer（写入器用 mock，不校验格式）
private func aVideoBuffer(ptsSeconds: Double) -> CMSampleBuffer? {
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 60),
        presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                                      makeDataReadyCallback: nil, refcon: nil, formatDescription: nil,
                                      sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                      sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                      sampleBufferOut: &sampleBuffer)
    return status == noErr ? sampleBuffer : nil
}

// MARK: - 测试入口

func runRecordingAudioTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let region = RecordingRegion(displayID: 1, selection: CGRect(x: 0, y: 0, width: 200, height: 100),
                                 screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
    let outputURL = URL(fileURLWithPath: "/tmp/tShot-audio-test.mp4")

    // MARK: 限幅
    tb.expectClose(RecordingAudioPCM.clampSample(0.5), 0.5, "0.5 不限幅")
    tb.expectClose(RecordingAudioPCM.clampSample(1.5), 1, "1.5 限到 1")
    tb.expectClose(RecordingAudioPCM.clampSample(-1.5), -1, "-1.5 限到 -1")
    tb.expectClose(RecordingAudioPCM.clampSample(1), 1, "1 保持 1")
    tb.expectClose(RecordingAudioPCM.clampSample(-1), -1, "-1 保持 -1")
    tb.expectClose(RecordingAudioPCM.clampSample(.nan), 0, "NaN 归零")
    tb.expectClose(RecordingAudioPCM.clampSample(.infinity), 0, "无穷归零")

    // MARK: 重采样（线性插值，确定性）
    let sameRate = RecordingAudioPCM.resampleLinear([0.1, 0.2, 0.3], from: 48_000, to: 48_000)
    tb.expectEqual(sameRate.count, 3, "同采样率不改长度")
    tb.expectClose(sameRate[1], 0.2, "同采样率原值返回")
    tb.expectEqual(RecordingAudioPCM.resampleLinear([], from: 44_100, to: 48_000).count, 0, "空数组重采样仍是空")
    let upsampled = RecordingAudioPCM.resampleLinear([0, 1], from: 24_000, to: 48_000)
    tb.expectEqual(upsampled.count, 4, "24k→48k 2 帧变 4 帧")
    tb.expectClose(upsampled[0], 0, "插值 0")
    tb.expectClose(upsampled[1], 0.5, "插值 0.5")
    tb.expectClose(upsampled[2], 1, "插值 1")
    tb.expectClose(upsampled[3], 1, "末尾夹取 1")
    let downsampled = RecordingAudioPCM.resampleLinear([0, 0.5, 1, 1], from: 48_000, to: 24_000)
    tb.expectEqual(downsampled.count, 2, "48k→24k 4 帧变 2 帧")
    tb.expectClose(downsampled[0], 0, "降采样第 0 帧")
    tb.expectClose(downsampled[1], 1, "降采样第 1 帧")
    let resampled441 = RecordingAudioPCM.resampleLinear([Float](repeating: 0.25, count: 441), from: 44_100, to: 48_000)
    tb.expectEqual(resampled441.count, 480, "44.1k 441 帧重采样成 48k 480 帧")
    tb.expectClose(resampled441[200], 0.25, "常量信号重采样保持值")

    // MARK: 混音纯函数
    let sum = RecordingAudioPCM.mix(RecordingAudioChunk(left: [0.2, -0.1], right: [0.1, 0.3]),
                                    RecordingAudioChunk(left: [0.3, -0.2], right: [0.2, -0.1]))
    aExpectChunk(sum, left: [0.5, -0.3], right: [0.3, 0.2], "同长度两路相加")
    let uneven = RecordingAudioPCM.mix(RecordingAudioChunk(left: [0.1, 0.2], right: [0.1, 0.2]),
                                       RecordingAudioChunk(left: [0.3], right: [0.3]))
    aExpectChunk(uneven, left: [0.4, 0.2], right: [0.4, 0.2], "长度不等短边补零")
    let clippedHigh = RecordingAudioPCM.mix(RecordingAudioChunk(left: [0.8], right: [0.9]),
                                            RecordingAudioChunk(left: [0.5], right: [0.6]))
    aExpectChunk(clippedHigh, left: [1], right: [1], "正相加硬限幅到 1")
    let clippedLow = RecordingAudioPCM.mix(RecordingAudioChunk(left: [-0.8], right: [-0.9]),
                                           RecordingAudioChunk(left: [-0.5], right: [-0.6]))
    aExpectChunk(clippedLow, left: [-1], right: [-1], "负相加硬限幅到 -1")
    tb.expectEqual(RecordingAudioPCM.mix(.empty, .empty).frameCount, 0, "两个空块混音仍为空")
    let monoChunk = RecordingAudioChunk(mono: [0.4, -0.4])
    aExpectChunk(monoChunk, left: [0.4, -0.4], right: [0.4, -0.4], "单声道块左右复制")

    // MARK: 绝对采样位置（PTS 对齐用）
    tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: CMTime(seconds: 2, preferredTimescale: 48000)), 96000, "2 秒 = 96000 样本")
    tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: CMTime(value: 3, timescale: 1)), 144000, "整数秒 timescale 换算")
    tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: .invalid), 0, "非法 PTS 归零不崩")

    // MARK: 规范格式封装 / 解析往返
    let roundtripLeft: [Float] = [0.1, -0.2, 0.3]
    let roundtripRight: [Float] = [-0.1, 0.5, -0.6]
    if let canonical = aCanonicalBuffer(left: roundtripLeft, right: roundtripRight, pts: aPTS(seconds: 1.5)) {
        if let decoded = RecordingAudioPCM.chunk(from: canonical) {
            tb.expectEqual(decoded.pts.seconds, 1.5, "往返 PTS 保留")
            aExpectChunk(decoded.chunk, left: roundtripLeft, right: roundtripRight, "往返 Float32 立体声样本一致")
        } else {
            tb.expect(false, "规范缓冲应能解析")
        }
        tb.expectEqual(CMSampleBufferGetNumSamples(canonical), 3, "规范缓冲帧数")
    } else {
        tb.expect(false, "makeSampleBuffer 应生成缓冲")
    }
    tb.expect(RecordingAudioPCM.makeSampleBuffer(.empty, pts: aPTS(seconds: 0)) == nil, "空块不生成缓冲")
    tb.expect(RecordingAudioPCM.makeSampleBuffer(RecordingAudioChunk(left: [0.1], right: [0.1]), pts: .invalid) == nil,
            "非法 PTS 不生成缓冲")
    tb.expect(RecordingAudioPCM.canonicalFormatDescription != nil, "规范格式描述可用")

    // MARK: 解析各种 LPCM 输入
    // 1) 单声道 Float32 48k → 复制到双声道
    if let mono = aMonoBuffer([0.25, -0.5], pts: aPTS(seconds: 0.5)),
       let decoded = RecordingAudioPCM.chunk(from: mono) {
        aExpectChunk(decoded.chunk, left: [0.25, -0.5], right: [0.25, -0.5], "单声道 Float32 复制到左右声道")
        tb.expectEqual(decoded.pts.seconds, 0.5, "单声道 PTS 保留")
    } else {
        tb.expect(false, "单声道 Float32 应能解析")
    }
    // 2) 立体声 Float32 48k 交错
    if let stereo = aMakeLPCMBuffer(sampleRate: 48_000, channels: 2, bits: 32, isFloat: true, nonInterleaved: false,
                                    payload: aFloatBytes([0.1, -0.3, 0.2, 0.4]), frames: 2, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: stereo) {
        aExpectChunk(decoded.chunk, left: [0.1, 0.2], right: [-0.3, 0.4], "立体声 Float32 交错解析")
    } else {
        tb.expect(false, "立体声 Float32 应能解析")
    }
    // 3) 立体声 Int16 48k 交错
    if let int16 = aMakeLPCMBuffer(sampleRate: 48_000, channels: 2, bits: 16, isFloat: false, nonInterleaved: false,
                                   payload: aInt16Bytes([16384, -16384, 32767, 0]), frames: 2, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: int16) {
        tb.expectEqual(decoded.chunk.frameCount, 2, "Int16 解析帧数")
        tb.expectClose(decoded.chunk.left[0], 0.5, "Int16 16384 → 0.5")
        tb.expectClose(decoded.chunk.right[0], -0.5, "Int16 -16384 → -0.5")
        tb.expectClose(decoded.chunk.left[1], 0.99997, "Int16 32767 → 接近 1")
        tb.expectClose(decoded.chunk.right[1], 0, "Int16 0 → 0")
    } else {
        tb.expect(false, "Int16 立体声应能解析")
    }
    // 4) 单声道 Int16
    if let int16Mono = aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 16, isFloat: false, nonInterleaved: false,
                                       payload: aInt16Bytes([-8192]), frames: 1, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: int16Mono) {
        tb.expectClose(decoded.chunk.left[0], -0.25, "单声道 Int16 左")
        tb.expectClose(decoded.chunk.right[0], -0.25, "单声道 Int16 复制到右")
    } else {
        tb.expect(false, "单声道 Int16 应能解析")
    }
    // 5) 非交错立体声 Float32
    let planarPayload = aFloatBytes([0.1, 0.2]) + aFloatBytes([-0.4, 0.6])
    if let planar = aMakeLPCMBuffer(sampleRate: 48_000, channels: 2, bits: 32, isFloat: true, nonInterleaved: true,
                                    payload: planarPayload, frames: 2, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: planar) {
        aExpectChunk(decoded.chunk, left: [0.1, 0.2], right: [-0.4, 0.6], "非交错（planar）解析")
    } else {
        tb.expect(false, "非交错 Float32 应能解析")
    }
    // 6) Float64
    if let doubleBuffer = aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 64, isFloat: true, nonInterleaved: false,
                                          payload: aFloat64Bytes([0.5, -0.25]), frames: 2, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: doubleBuffer) {
        tb.expectClose(decoded.chunk.left[0], 0.5, "Float64 解析 0.5")
        tb.expectClose(decoded.chunk.left[1], -0.25, "Float64 解析 -0.25")
    } else {
        tb.expect(false, "Float64 应能解析")
    }
    // 7) 44.1kHz 单声道 → 重采样到 48kHz
    if let lowRate = aMakeLPCMBuffer(sampleRate: 44_100, channels: 1, bits: 32, isFloat: true, nonInterleaved: false,
                                     payload: aFloatBytes([Float](repeating: 0.5, count: 441)),
                                     frames: 441, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: lowRate) {
        tb.expectEqual(decoded.chunk.frameCount, 480, "44.1k 441 帧 → 48k 480 帧")
        tb.expectClose(decoded.chunk.left[100], 0.5, "44.1k 常量信号重采样后保持 0.5")
        tb.expectClose(decoded.chunk.right[100], 0.5, "44.1k 单声道重采样后复制到右")
    } else {
        tb.expect(false, "44.1k 缓冲应能解析")
    }
    // 8) 多声道（4 声道）只取前两声道
    let fourChannel = aFloatBytes([0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8])
    if let quad = aMakeLPCMBuffer(sampleRate: 48_000, channels: 4, bits: 32, isFloat: true, nonInterleaved: false,
                                  payload: fourChannel, frames: 2, pts: aPTS(seconds: 0)),
       let decoded = RecordingAudioPCM.chunk(from: quad) {
        aExpectChunk(decoded.chunk, left: [0.1, 0.5], right: [0.2, 0.6], "4 声道取前两声道")
    } else {
        tb.expect(false, "4 声道应能解析")
    }
    // 9) 非法输入：非 LPCM / 非法 PTS / 空数据 → nil（丢样不崩）
    if let aac = aMakeLPCMBuffer(sampleRate: 48_000, channels: 2, bits: 16, isFloat: false, nonInterleaved: false,
                                 payload: [UInt8](repeating: 0, count: 16), frames: 2, pts: aPTS(seconds: 0),
                                 formatID: kAudioFormatMPEG4AAC) {
        tb.expect(RecordingAudioPCM.chunk(from: aac) == nil, "非 LPCM（AAC）格式解析返回 nil")
    } else {
        tb.expect(false, "构造 AAC 占位缓冲失败")
    }
    if let invalidPTS = aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 32, isFloat: true, nonInterleaved: false,
                                        payload: aFloatBytes([0.1, 0.2]), frames: 2, pts: .invalid) {
        tb.expect(RecordingAudioPCM.chunk(from: invalidPTS) == nil, "非法 PTS 缓冲解析返回 nil")
    } else {
        tb.expect(false, "构造非法 PTS 缓冲失败")
    }

    // MARK: 混音器：单路
    if let systemBuffer = aCanonicalBuffer(left: [0.1, 0.2], right: [-0.1, -0.2], pts: aPTS(seconds: 3)) {
        let passthroughMixer = RecordingAudioMixer(mode: .systemOnly)
        let passthrough = passthroughMixer.process(systemBuffer, source: .system)
        tb.expect(passthrough != nil, "systemOnly 系统声音直通非 nil")
        if let passthrough, let decoded = RecordingAudioPCM.chunk(from: passthrough) {
            tb.expectEqual(decoded.pts.seconds, 3, "systemOnly 直通保留 PTS")
            aExpectChunk(decoded.chunk, left: [0.1, 0.2], right: [-0.1, -0.2], "systemOnly 直通不改样本")
        } else {
            tb.expect(false, "systemOnly 输出应可解析")
        }
        tb.expect(passthroughMixer.process(systemBuffer, source: .microphone) == nil, "systemOnly 忽略麦克风输入")
    } else {
        tb.expect(false, "构造系统声音测试缓冲失败")
    }

    if let monoMic = aMonoBuffer([0.25, -0.25], pts: aPTS(seconds: 4)) {
        let micMixer = RecordingAudioMixer(mode: .microphoneOnly)
        tb.expect(micMixer.process(monoMic, source: .system) == nil, "microphoneOnly 忽略系统声音")
        if let converted = micMixer.process(monoMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: converted) {
            tb.expectEqual(decoded.pts.seconds, 4, "microphoneOnly 保留 PTS")
            aExpectChunk(decoded.chunk, left: [0.25, -0.25], right: [0.25, -0.25], "microphoneOnly 单声道转立体声")
        } else {
            tb.expect(false, "microphoneOnly 应输出转换后的缓冲")
        }
        if let garbage = aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 32, isFloat: true, nonInterleaved: false,
                                         payload: aFloatBytes([0.1]), frames: 1, pts: .invalid) {
            tb.expect(micMixer.process(garbage, source: .microphone) == nil, "microphoneOnly 非法缓冲丢弃")
        }
    } else {
        tb.expect(false, "构造麦克风测试缓冲失败")
    }

    // MARK: 混音器：双路混音（同 PTS 对齐相加）
    let sysPTS = aPTS(seconds: 2)
    if let system2 = aCanonicalBuffer(left: [0.2, 0.1], right: [-0.2, 0.3], pts: sysPTS),
       let mic2 = aCanonicalBuffer(left: [0.3, 0.6], right: [0.5, -0.6], pts: sysPTS) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        tb.expect(mixer.process(system2, source: .system) == nil, "双路：只有系统声音时等待麦克风不出样")
        if let mixed = mixer.process(mic2, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.pts.seconds, 2, "双路混音 PTS 对齐")
            aExpectChunk(decoded.chunk, left: [0.5, 0.7], right: [0.3, -0.3], "双路同 PTS 样本相加")
        } else {
            tb.expect(false, "双路混音应输出")
        }
        tb.expect(mixer.process(mic2, source: .microphone) == nil, "双路：只有麦克风时同样等待")

        // 到达顺序反过来结果一致
        let reverseMixer = RecordingAudioMixer(mode: .mixed)
        tb.expect(reverseMixer.process(mic2, source: .microphone) == nil, "双路反序：先麦克风等待")
        if let mixed = reverseMixer.process(system2, source: .system),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            aExpectChunk(decoded.chunk, left: [0.5, 0.7], right: [0.3, -0.3], "双路反序混音结果一致")
        } else {
            tb.expect(false, "双路反序混音应输出")
        }

        // 不同 timescale 但同一时刻 → 也能对齐
        let sameMomentMixer = RecordingAudioMixer(mode: .mixed)
        if let systemSec = aCanonicalBuffer(left: [0.1, 0.2], right: [0.1, 0.2], pts: CMTime(value: 2, timescale: 1)),
           let micSamples = aCanonicalBuffer(left: [0.2, 0.3], right: [0.2, 0.3], pts: CMTime(value: 96000, timescale: 48000)) {
            tb.expect(sameMomentMixer.process(systemSec, source: .system) == nil, "不同 timescale：先系统声音等待")
            if let mixed = sameMomentMixer.process(micSamples, source: .microphone),
               let decoded = RecordingAudioPCM.chunk(from: mixed) {
                aExpectChunk(decoded.chunk, left: [0.3, 0.5], right: [0.3, 0.5], "不同 timescale 同一时刻对齐相加")
                tb.expectClose(Float(decoded.pts.seconds), 2, "对齐后 PTS = 2 秒")
            } else {
                tb.expect(false, "不同 timescale 混音应输出")
            }
        } else {
            tb.expect(false, "构造不同 timescale 缓冲失败")
        }
    } else {
        tb.expect(false, "构造双路测试缓冲失败")
    }

    // MARK: 混音器：双路限幅（两路都很响也不溢出）
    if let loudSystem = aCanonicalBuffer(left: [0.8, -0.8], right: [0.9, -0.9], pts: aPTS(seconds: 5)),
       let loudMic = aCanonicalBuffer(left: [0.8, -0.8], right: [0.9, -0.9], pts: aPTS(seconds: 5)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        _ = mixer.process(loudSystem, source: .system)
        if let mixed = mixer.process(loudMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            aExpectChunk(decoded.chunk, left: [1, -1], right: [1, -1], "双路相加硬限幅不溢出")
        } else {
            tb.expect(false, "双路限幅应输出")
        }
    }

    // MARK: 混音器：长度不等 / 分块补齐
    if let sysLong = aCanonicalBuffer(left: [0.1, 0.2, 0.3, 0.4], right: [0.1, 0.2, 0.3, 0.4], pts: aPTS(sample: 100)),
       let micShort = aCanonicalBuffer(left: [0.5, 0.6], right: [0.5, 0.6], pts: aPTS(sample: 100)),
       let micRest = aCanonicalBuffer(left: [0.7, 0.8], right: [0.7, 0.8], pts: aPTS(sample: 102)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        tb.expect(mixer.process(sysLong, source: .system) == nil, "长度不等：先系统等待")
        if let first = mixer.process(micShort, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: first) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "长度不等：先输出重叠的 2 帧")
            aExpectChunk(decoded.chunk, left: [0.6, 0.8], right: [0.6, 0.8], "长度不等：前 2 帧相加")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 100, "长度不等：PTS 对齐首样本")
        } else {
            tb.expect(false, "长度不等：首个混音应输出")
        }
        if let second = mixer.process(micRest, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: second) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "长度不等：补齐后输出余下 2 帧")
            // 0.3+0.7=1.0、0.4+0.8=1.2 → 硬限幅成 1.0
            aExpectChunk(decoded.chunk, left: [1, 1], right: [1, 1],
                         "长度不等：余下 2 帧相加并限幅")
        } else {
            tb.expect(false, "长度不等：余下 2 帧应输出")
        }
    } else {
        tb.expect(false, "构造长度不等测试缓冲失败")
    }

    // MARK: 混音器：PTS 错位（一路领先）只输出重叠区间，余下缓存等后续
    if let sysOffset = aCanonicalBuffer(left: [0.1, 0.2, 0.3, 0.4], right: [0, 0, 0, 0], pts: aPTS(sample: 1000)),
       let micOffset = aCanonicalBuffer(left: [0.5, 0.6, 0.7, 0.8], right: [0, 0, 0, 0], pts: aPTS(sample: 1002)),
       let sysTail = aCanonicalBuffer(left: [0.1, 0.2], right: [0, 0], pts: aPTS(sample: 1004)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        tb.expect(mixer.process(sysOffset, source: .system) == nil, "错位：系统先到等待")
        if let overlap = mixer.process(micOffset, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: overlap) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "错位：只输出重叠的 2 帧")
            aExpectChunk(decoded.chunk, left: [0.8, 1.0], right: [0, 0], "错位：重叠区间相加（0.3+0.5、0.4+0.6）")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 1002, "错位：输出从较晚的 PTS 开始")
        } else {
            tb.expect(false, "错位：重叠区间应输出")
        }
        if let tail = mixer.process(sysTail, source: .system),
           let decoded = RecordingAudioPCM.chunk(from: tail) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "错位：后续补齐 2 帧")
            aExpectChunk(decoded.chunk, left: [0.8, 1.0], right: [0, 0], "错位：后续 2 帧相加（0.1+0.7、0.2+0.8）")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 1004, "错位：后续从 PTS 1004 开始")
        } else {
            tb.expect(false, "错位：后续应输出")
        }
    } else {
        tb.expect(false, "构造错位测试缓冲失败")
    }

    // MARK: 混音器：乱序旧块丢弃 / 重叠块去重 / 间隔补零 / 间隔过大重开 / 兜底单路输出
    if let base = aCanonicalBuffer(left: [0.1, 0.2, 0.3, 0.4], right: [0, 0, 0, 0], pts: aPTS(sample: 5000)),
       let older = aCanonicalBuffer(left: [0.9, 0.9], right: [0, 0], pts: aPTS(sample: 4998)),
       let overlapChunk = aCanonicalBuffer(left: [0.5, 0.6, 0.7, 0.8], right: [0, 0, 0, 0], pts: aPTS(sample: 5002)),
       let micSix = aCanonicalBuffer(left: [Float](repeating: 0.1, count: 6), right: [Float](repeating: 0.1, count: 6),
                                     pts: aPTS(sample: 5000)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        _ = mixer.process(base, source: .system)
        _ = mixer.process(older, source: .system)          // 乱序旧块：丢
        _ = mixer.process(overlapChunk, source: .system)   // 重叠 2 帧：只补后 2 帧 [0.7, 0.8]
        if let mixed = mixer.process(micSix, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.chunk.frameCount, 6, "重叠去重后共 6 帧")
            aExpectChunk(decoded.chunk,
                         left: [0.2, 0.3, 0.4, 0.5, 0.8, 0.9],
                         right: [0.1, 0.1, 0.1, 0.1, 0.1, 0.1],
                         "乱序丢弃 + 重叠去重后相加")
        } else {
            tb.expect(false, "重叠去重混音应输出")
        }
    } else {
        tb.expect(false, "构造乱序/重叠测试缓冲失败")
    }

    if let gapFirst = aCanonicalBuffer(left: [0.5, 0.5], right: [0.5, 0.5], pts: aPTS(sample: 20000)),
       let gapSecond = aCanonicalBuffer(left: [0.5, 0.5], right: [0.5, 0.5], pts: aPTS(sample: 20004)),
       let gapMic = aCanonicalBuffer(left: [Float](repeating: 0.1, count: 6), right: [Float](repeating: 0.1, count: 6),
                                     pts: aPTS(sample: 20000)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 1000, maxGapFrames: 8, soloFallbackFrames: 100)
        _ = mixer.process(gapFirst, source: .system)
        _ = mixer.process(gapSecond, source: .system)   // 间隔 2 帧 ≤ 8：补零成 [0.5,0.5,0,0,0.5,0.5]
        if let mixed = mixer.process(gapMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.chunk.frameCount, 6, "小间隔补零后 6 帧")
            aExpectChunk(decoded.chunk,
                         left: [0.6, 0.6, 0.1, 0.1, 0.6, 0.6],
                         right: [0.6, 0.6, 0.1, 0.1, 0.6, 0.6],
                         "小间隔补零后逐样本相加")
        } else {
            tb.expect(false, "间隔补零混音应输出")
        }
    } else {
        tb.expect(false, "构造间隔测试缓冲失败")
    }

    if let bigGapFirst = aCanonicalBuffer(left: [0.5, 0.5], right: [0, 0], pts: aPTS(sample: 30000)),
       let bigGapSecond = aCanonicalBuffer(left: [0.2, 0.2], right: [0, 0], pts: aPTS(sample: 30010)),
       let bigGapMic = aCanonicalBuffer(left: [0.1, 0.1], right: [0, 0], pts: aPTS(sample: 30010)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 1000, maxGapFrames: 4, soloFallbackFrames: 100)
        _ = mixer.process(bigGapFirst, source: .system)
        _ = mixer.process(bigGapSecond, source: .system)   // 间隔 8 > 4：丢掉旧段，从 30010 重开
        if let mixed = mixer.process(bigGapMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "大间隔重开后只 2 帧")
            aExpectChunk(decoded.chunk, left: [0.3, 0.3], right: [0, 0], "大间隔重开后不含旧段")
        } else {
            tb.expect(false, "大间隔重开混音应输出")
        }
    } else {
        tb.expect(false, "构造大间隔测试缓冲失败")
    }

    // 兜底：另一路长期没数据时领先一路单独输出（保留尾部等待）
    if let soloSystem = aCanonicalBuffer(left: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6], right: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
                                         pts: aPTS(sample: 40000)),
       let lateMic = aCanonicalBuffer(left: [0.01, 0.01, 0.01, 0.01], right: [0.01, 0.01, 0.01, 0.01], pts: aPTS(sample: 40002)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 100, maxGapFrames: 100, soloFallbackFrames: 4)
        if let solo = mixer.process(soloSystem, source: .system),
           let decoded = RecordingAudioPCM.chunk(from: solo) {
            tb.expectEqual(decoded.chunk.frameCount, 2, "兜底单路：超过 4 帧门槛先单独输出前 2 帧")
            aExpectChunk(decoded.chunk, left: [0.1, 0.2], right: [0.1, 0.2], "兜底单路输出的是领先一路的原样本")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 40000, "兜底单路 PTS 正确")
        } else {
            tb.expect(false, "兜底单路应输出")
        }
        if let mixed = mixer.process(lateMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.chunk.frameCount, 4, "另一路迟到后与剩余 4 帧重叠混音")
            aExpectChunk(decoded.chunk,
                         left: [0.31, 0.41, 0.51, 0.61],
                         right: [0.31, 0.41, 0.51, 0.61],
                         "迟到一路只和还没输出的尾部混音")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 40002, "迟到混音 PTS = 剩余段起点")
        } else {
            tb.expect(false, "迟到一路重叠混音应输出")
        }
    } else {
        tb.expect(false, "构造兜底测试缓冲失败")
    }

    // 两路完全没有重叠且落后超过门槛：落后一段直接丢弃，不卡死
    if let staleSystem = aCanonicalBuffer(left: [0.2, 0.2], right: [0.2, 0.2], pts: aPTS(sample: 50000)),
       let lateMic = aCanonicalBuffer(left: [0.3, 0.3], right: [0.3, 0.3], pts: aPTS(sample: 50010)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 100, maxGapFrames: 100, soloFallbackFrames: 4)
        _ = mixer.process(staleSystem, source: .system)
        // 麦克风晚到 10 帧 > 门槛 4 帧：旧的系统声音段被丢掉，麦克风还没超过门槛 → 不出样、不崩
        tb.expect(mixer.process(lateMic, source: .microphone) == nil, "两路完全错开：落后段丢弃后等待，不输出也不崩")
    } else {
        tb.expect(false, "构造错开测试缓冲失败")
    }

    // 缓存上限：单路严重超前时只保留最后 maxBacklogFrames 帧
    if let backlogSystem = aCanonicalBuffer(left: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
                                            right: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6], pts: aPTS(sample: 60000)),
       let backlogMic = aCanonicalBuffer(left: [0.04, 0.04, 0.04, 0.04], right: [0.04, 0.04, 0.04, 0.04],
                                         pts: aPTS(sample: 60002)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 4, maxGapFrames: 100, soloFallbackFrames: 100)
        _ = mixer.process(backlogSystem, source: .system)   // 6 帧超上限 4 → 只留后 4 帧（起点 60002）
        if let mixed = mixer.process(backlogMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            tb.expectEqual(decoded.chunk.frameCount, 4, "超缓存上限只留最后 4 帧")
            aExpectChunk(decoded.chunk, left: [0.34, 0.44, 0.54, 0.64], right: [0.34, 0.44, 0.54, 0.64],
                         "丢弃前 2 帧后与麦克风对齐相加")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 60002, "保留段的 PTS 正确")
        } else {
            tb.expect(false, "缓存上限混音应输出")
        }
    } else {
        tb.expect(false, "构造缓存上限测试缓冲失败")
    }

    // 读游标缓冲压缩：丢前缀只移游标，攒够阈值才搬移一次；压缩后剩余样本 / PTS 仍精确对齐
    if let compactSystem = aCanonicalBuffer(left: [Float](repeating: 0.25, count: 6000),
                                            right: [Float](repeating: 0.5, count: 6000),
                                            pts: aPTS(sample: 1000)),
       let compactMic = aCanonicalBuffer(left: [Float](repeating: 0.5, count: 5000),
                                         right: [Float](repeating: 0.5, count: 5000),
                                         pts: aPTS(sample: 1000)),
       let compactMicTail = aCanonicalBuffer(left: [Float](repeating: 0.1, count: 1000),
                                             right: [Float](repeating: 0.25, count: 1000),
                                             pts: aPTS(sample: 6000)) {
        let mixer = RecordingAudioMixer(mode: .mixed, maxBacklogFrames: 20000, maxGapFrames: 100000, soloFallbackFrames: 100000)
        tb.expect(mixer.process(compactSystem, source: .system) == nil, "压缩测试：单路未过兜底门槛不出样")
        if let overlap = mixer.process(compactMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: overlap) {
            tb.expectEqual(decoded.chunk.frameCount, 5000, "压缩测试：重叠段 5000 帧")
            tb.expectClose(Double(decoded.chunk.left.first ?? -1), 0.75, "压缩测试：重叠段样本 = 两路相加")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 1000, "压缩测试：重叠段 PTS")
        } else {
            tb.expect(false, "压缩测试：重叠段应输出")
        }
        // 系统声音剩 1000 帧（读游标 5000 ≥ 阈值且 ≥ 一半 → 已压缩），与迟到 1000 帧麦克风混音仍精确
        if let tail = mixer.process(compactMicTail, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: tail) {
            tb.expectEqual(decoded.chunk.frameCount, 1000, "压缩后剩余 1000 帧与迟到一路混音")
            tb.expectClose(Double(decoded.chunk.left.first ?? -1), 0.35, "压缩后样本值仍是剩余尾段（0.25 + 0.1）")
            tb.expectClose(Double(decoded.chunk.right.first ?? -1), 0.75, "压缩后右声道仍是剩余尾段（0.5 + 0.25）")
            tb.expectEqual(RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts), 6000, "压缩后 PTS = 剩余段起点 6000")
        } else {
            tb.expect(false, "压缩后剩余段应输出")
        }
    } else {
        tb.expect(false, "构造读游标压缩测试缓冲失败")
    }

    // reset 清空缓冲
    if let leftoverSystem = aCanonicalBuffer(left: [0.1, 0.2], right: [0, 0], pts: aPTS(sample: 70000)),
       let leftoverMic = aCanonicalBuffer(left: [0.3, 0.4], right: [0, 0], pts: aPTS(sample: 70000)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        _ = mixer.process(leftoverSystem, source: .system)
        mixer.reset()
        tb.expect(mixer.process(leftoverMic, source: .microphone) == nil, "reset 后只剩单路数据不出样")
    } else {
        tb.expect(false, "构造 reset 测试缓冲失败")
    }

    // 空 / 非法输入在混合模式下被丢弃且不影响后续
    if let invalidForMix = aMakeLPCMBuffer(sampleRate: 48_000, channels: 1, bits: 32, isFloat: true, nonInterleaved: false,
                                           payload: aFloatBytes([0.1]), frames: 1, pts: .invalid),
       let validSystem = aCanonicalBuffer(left: [0.1], right: [0.1], pts: aPTS(sample: 80000)),
       let validMic = aCanonicalBuffer(left: [0.2], right: [0.2], pts: aPTS(sample: 80000)) {
        let mixer = RecordingAudioMixer(mode: .mixed)
        tb.expect(mixer.process(invalidForMix, source: .system) == nil, "混合模式非法缓冲丢弃")
        tb.expect(mixer.process(invalidForMix, source: .microphone) == nil, "混合模式非法麦克风缓冲丢弃")
        _ = mixer.process(validSystem, source: .system)
        if let mixed = mixer.process(validMic, source: .microphone),
           let decoded = RecordingAudioPCM.chunk(from: mixed) {
            aExpectChunk(decoded.chunk, left: [0.3], right: [0.3], "非法缓冲之后仍能正常混音")
        } else {
            tb.expect(false, "非法缓冲之后应能正常混音")
        }
    } else {
        tb.expect(false, "构造非法混合测试缓冲失败")
    }

    // MARK: 录制选项：capturesMicrophone 默认值 + 持久化（独立 UserDefaults suite）
    tb.expectEqual(RecordingOptions.default.capturesMicrophone, false, "默认不录麦克风")
    let suiteName = "tShot.tests.recording.audio"
    if let suite = UserDefaults(suiteName: suiteName) {
        suite.removePersistentDomain(forName: suiteName)
        let fresh = RecordingOptionsStore.load(from: suite)
        tb.expectEqual(fresh.capturesMicrophone, false, "缺失键时 capturesMicrophone 默认关")
        tb.expectEqual(fresh.frameRate, 15, "缺失键时帧率沿用默认 15")
        tb.expectEqual(fresh.showsCursor, true, "缺失键时光标沿用默认开")

        // 只写旧键（模拟旧版本数据）：麦克风沿用默认关，其它键照常读
        suite.set(30, forKey: "tShot.recording.frameRate")
        suite.set(false, forKey: "tShot.recording.showsCursor")
        suite.set("hd", forKey: "tShot.recording.quality")
        suite.set(3, forKey: "tShot.recording.countdownSeconds")
        suite.set(true, forKey: "tShot.recording.capturesSystemAudio")
        let legacy = RecordingOptionsStore.load(from: suite)
        tb.expectEqual(legacy.capturesMicrophone, false, "旧数据缺麦克风键时默认关")
        tb.expectEqual(legacy.frameRate, 30, "旧数据帧率照常读")
        tb.expectEqual(legacy.quality, .hd, "旧数据清晰度照常读")
        tb.expectEqual(legacy.capturesSystemAudio, true, "旧数据系统声音照常读")
        tb.expectEqual(legacy.showsCursor, false, "旧数据光标照常读")
        tb.expectEqual(legacy.countdownSeconds, 3, "旧数据倒计时照常读")

        // 保存麦克风开 → 版本化快照持久化（合并了「配置健壮性」后不再写裸 key）+ 回读一致
        var toSave = RecordingOptions.default
        toSave.capturesMicrophone = true
        toSave.capturesSystemAudio = true
        toSave.frameRate = 24
        toSave.quality = .sd
        toSave.countdownSeconds = 5
        toSave.showsCursor = false
        RecordingOptionsStore.save(toSave, to: suite)
        tb.expect(suite.data(forKey: RecordingOptionsStore.persistenceKey) != nil,
                "录屏选项写入版本化快照 key")
        tb.expect(suite.object(forKey: RecordingOptionsStore.LegacyKey.capturesMicrophone) == nil,
                "迁移后旧裸 key 已清掉，不再两份打架")
        let reloaded = RecordingOptionsStore.load(from: suite)
        tb.expectEqual(reloaded, toSave, "全字段保存后回读一致")
        tb.expectEqual(reloaded.capturesMicrophone, true, "回读麦克风开")
        tb.expectEqual(reloaded.capturesSystemAudio, true, "回读系统声音开（与麦克风共存）")

        // 再关掉 → 回读 false
        toSave.capturesMicrophone = false
        RecordingOptionsStore.save(toSave, to: suite)
        tb.expectEqual(RecordingOptionsStore.load(from: suite).capturesMicrophone, false, "关闭后回读 false")

        // 另一个 suite 不受影响（隔离）
        let otherName = "tShot.tests.recording.audio.other"
        if let other = UserDefaults(suiteName: otherName) {
            other.removePersistentDomain(forName: otherName)
            tb.expectEqual(RecordingOptionsStore.load(from: other).capturesMicrophone, false, "另一个 suite 不受影响")
            other.removePersistentDomain(forName: otherName)
        } else {
            tb.expect(false, "创建第二个 UserDefaults suite 失败")
        }
        suite.removePersistentDomain(forName: suiteName)
        tb.expectEqual(RecordingOptionsStore.load(from: suite).capturesMicrophone, false, "清理后回默认关")
    } else {
        tb.expect(false, "创建 UserDefaults suite 失败")
    }

    // MARK: 麦克风权限决策（纯函数）
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: false, authorization: .authorized), .skip,
                 "选项关：已授权也不碰麦克风")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: false, authorization: .notDetermined), .skip,
                 "选项关：不去请求权限")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: false, authorization: .denied), .skip,
                 "选项关：拒绝也不弹提示")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: false, authorization: .restricted), .skip,
                 "选项关：受限于系统也不弹提示")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: true, authorization: .authorized), .capture,
                 "选项开 + 已授权：采集麦克风")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: true, authorization: .notDetermined), .requestAccess,
                 "选项开 + 未询问：异步请求权限")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: true, authorization: .denied), .skipWithAlert,
                 "选项开 + 已拒绝：提示并剔除麦克风")
    tb.expectEqual(MicrophoneCapturePolicy.action(capturesMicrophone: true, authorization: .restricted), .skipWithAlert,
                 "选项开 + 受限：提示并剔除麦克风")
    tb.expectEqual(MicrophoneCapturePolicy.effectiveCapturesMicrophone(capturesMicrophone: true, authorization: .authorized), true,
                 "生效麦克风：已授权")
    tb.expectEqual(MicrophoneCapturePolicy.effectiveCapturesMicrophone(capturesMicrophone: true, authorization: .denied), false,
                 "生效麦克风：拒绝后剔除")
    tb.expectEqual(MicrophoneCapturePolicy.effectiveCapturesMicrophone(capturesMicrophone: true, authorization: .notDetermined), false,
                 "生效麦克风：未询问时还没定")
    tb.expectEqual(MicrophoneCapturePolicy.effectiveCapturesMicrophone(capturesMicrophone: false, authorization: .authorized), false,
                 "生效麦克风：选项关")

    // MARK: 麦克风错误文案
    tb.expect(RecordingError.microphoneUnavailable.errorDescription?.contains(L10n.t("麦克风", "microphone")) == true,
            "microphoneUnavailable 描述提到麦克风")
    tb.expect(RecordingError.microphoneFailed("abc").errorDescription?.contains("abc") == true,
            "microphoneFailed 带原因")
    tb.expect(RecordingError.microphoneFailed("abc").errorDescription?.contains(L10n.t("麦克风", "Microphone")) == true,
            "microphoneFailed 描述提到麦克风")

    // MARK: ScreenRecorder 麦克风接线（mock）
    // 1) 选项全关：不创建麦克风、不加音轨
    do {
        var micCreated = 0
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in
            micCreated += 1
            return MockMicrophone()
        })
        let startResult = aRun { try await recorder.start(region: region, outputURL: outputURL) }
        if case .failure(let error) = startResult { tb.expect(false, "全关 start 不应失败：\(error)") }
        tb.expectEqual(micCreated, 0, "选项全关不创建麦克风")
        tb.expectEqual(writer.startedIncludesAudio, false, "选项全关不加音轨")
        tb.expectEqual(recorder.isRecording, true, "全关 start 后录制中")
        tb.expect(recorder.microphoneStartFailureDescription == nil, "全关无麦克风失败原因")
        _ = aRun { try await recorder.stop() }
    }

    // 2) 只开麦克风：启动麦克风、写入器加音轨、麦克风样本转立体声写入
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        let startResult = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        if case .failure(let error) = startResult { tb.expect(false, "只开麦克风 start 不应失败：\(error)") }
        tb.expectEqual(mic.startCount, 1, "只开麦克风：麦克风启动一次")
        tb.expectEqual(writer.startedIncludesAudio, true, "只开麦克风：写入器加音轨")
        tb.expectEqual(stream.lastOptions?.capturesMicrophone, true, "流收到麦克风选项")
        if let video = aVideoBuffer(ptsSeconds: 0) { stream.emit(video) }
        if let micBuffer = aMonoBuffer([0.3, -0.3], pts: aPTS(seconds: 0.5)) { mic.emit(micBuffer) }
        if let micBuffer2 = aMonoBuffer([0.1, 0.1], pts: aPTS(seconds: 0.5 + 2.0 / 48000)) { mic.emit(micBuffer2) }
        // 只开麦克风时系统声音回调被忽略（即使流意外回调也不写入）
        if let sysBuffer = aCanonicalBuffer(left: [0.6], right: [0.6], pts: aPTS(seconds: 0.6)) {
            stream.emitAudio(sysBuffer)
        }
        let stopResult = aRun { try await recorder.stop() }
        switch stopResult {
        case .success(let result):
            tb.expectEqual(result.audioFrameCount, 2, "只开麦克风：2 块麦克风音频写入")
            tb.expectEqual(result.frameCount, 1, "只开麦克风：视频帧照常写入")
        case .failure(let error):
            tb.expect(false, "只开麦克风 stop 不应失败：\(error)")
        }
        tb.expectEqual(writer.appendAudioCount, 2, "只开麦克风：写入器收到 2 次音频")
        tb.expectEqual(mic.stopCount, 1, "只开麦克风：stop 时停麦克风")
        tb.expectEqual(recorder.isRecording, false, "stop 后不在录制")
        if writer.appendedAudio.count == 2, let decoded = RecordingAudioPCM.chunk(from: writer.appendedAudio[0]) {
            aExpectChunk(decoded.chunk, left: [0.3, -0.3], right: [0.3, -0.3], "只开麦克风：单声道转立体声后写入")
            tb.expectClose(Float(decoded.pts.seconds), 0.5, "只开麦克风：保留原始 PTS")
        } else {
            tb.expect(false, "只开麦克风：写入的音频应可解析")
        }
        tb.expectEqual(writer.appendAudioCount, 2, "只开麦克风：系统声音回调被忽略")
    }

    // 3) 系统声音 + 麦克风同时开：两路混成一路写入同一音轨
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesSystemAudio = true
        options.capturesMicrophone = true
        _ = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        tb.expectEqual(mic.startCount, 1, "双路：麦克风启动一次")
        tb.expectEqual(writer.startedIncludesAudio, true, "双路：写入器加一条音轨")
        if let video = aVideoBuffer(ptsSeconds: 0) { stream.emit(video) }
        let mixPTS = aPTS(seconds: 1)
        if let sysBuffer = aCanonicalBuffer(left: [0.2, 0.1], right: [0.4, 0.2], pts: mixPTS) {
            stream.emitAudio(sysBuffer)
        }
        if let micBuffer = aCanonicalBuffer(left: [0.3, 0.6], right: [0.1, 0.3], pts: mixPTS) {
            mic.emit(micBuffer)
        }
        _ = aRun { try await recorder.stop() }
        tb.expectEqual(writer.appendAudioCount, 1, "双路：两路混成 1 块音频写入")
        if writer.appendedAudio.count == 1, let decoded = RecordingAudioPCM.chunk(from: writer.appendedAudio[0]) {
            aExpectChunk(decoded.chunk, left: [0.5, 0.7], right: [0.5, 0.5], "双路：写入的是两路之和")
            tb.expectClose(Float(decoded.pts.seconds), 1, "双路：混音 PTS 对齐")
        } else {
            tb.expect(false, "双路：写入的混音应可解析")
        }
        tb.expectEqual(mic.stopCount, 1, "双路：stop 时停麦克风")
        tb.expectEqual(stream.stopCount, 1, "双路：stop 时停抓屏流")
        tb.expectEqual(writer.finished, true, "双路：写入器收尾")
    }

    // 4) 麦克风启动失败（没设备）：不中止录制，降级为不带麦克风继续
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        mic.startError = RecordingError.microphoneUnavailable
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        let startResult = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        if case .failure(let error) = startResult {
            tb.expect(false, "麦克风启动失败不应中止录制：\(error)")
        }
        tb.expectEqual(recorder.isRecording, true, "麦克风失败后仍在录制")
        tb.expectEqual(mic.startCount, 1, "麦克风失败：尝试启动过一次")
        tb.expect(mic.stopCount >= 1, "麦克风失败：启动失败的采集被清理")
        tb.expectEqual(writer.startedIncludesAudio, false, "麦克风失败且无系统声音：不加空音轨")
        tb.expect(recorder.microphoneStartFailureDescription?.contains(L10n.t("麦克风", "microphone")) == true,
                "麦克风失败：记录失败原因")
        if let video = aVideoBuffer(ptsSeconds: 0) { stream.emit(video) }
        if let micBuffer = aMonoBuffer([0.5], pts: aPTS(seconds: 0)) { mic.emit(micBuffer) }
        let stopResult = aRun { try await recorder.stop() }
        switch stopResult {
        case .success(let result):
            tb.expectEqual(result.audioFrameCount, 0, "麦克风失败降级：无音频写入")
            tb.expectEqual(result.frameCount, 1, "麦克风失败降级：画面照常写入")
        case .failure(let error):
            tb.expect(false, "麦克风失败降级 stop 不应失败：\(error)")
        }
        tb.expectEqual(writer.appendAudioCount, 0, "麦克风失败降级：音频回调被忽略")
    }

    // 5) 麦克风启动失败但系统声音开着：系统声音照常直通
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        mic.startError = RecordingError.microphoneFailed("没权限")
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesSystemAudio = true
        options.capturesMicrophone = true
        _ = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        tb.expectEqual(writer.startedIncludesAudio, true, "麦克风失败但有系统声音：仍加音轨")
        tb.expectEqual(recorder.microphoneStartFailureDescription,
                       L10n.t("麦克风采集失败：没权限", "Microphone capture failed: 没权限"),
                       "记录失败原因文案")
        if let video = aVideoBuffer(ptsSeconds: 0) { stream.emit(video) }
        if let sysBuffer = aCanonicalBuffer(left: [0.25, 0.25], right: [0.25, 0.25], pts: aPTS(seconds: 0.2)) {
            stream.emitAudio(sysBuffer)
        }
        _ = aRun { try await recorder.stop() }
        tb.expectEqual(writer.appendAudioCount, 1, "麦克风失败降级：系统声音照常写入")
    }

    // 6) 没接麦克风工厂（makeMicrophone = nil）：降级不带麦克风
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        let startResult = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        if case .failure(let error) = startResult {
            tb.expect(false, "未接线麦克风不应中止录制：\(error)")
        }
        tb.expectEqual(recorder.isRecording, true, "未接线麦克风：仍在录制")
        tb.expect(recorder.microphoneStartFailureDescription != nil, "未接线麦克风：记录原因")
        tb.expectEqual(writer.startedIncludesAudio, false, "未接线麦克风：不加空音轨")
        _ = aRun { try await recorder.stop() }
    }

    // 7) 抓屏流启动失败：已启动的麦克风要停掉，写入器 cancel
    do {
        let stream = AudioMockStream()
        stream.startError = RecordingError.streamFailed("没权限")
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        if case .failure(let error) = aRun({ try await recorder.start(region: region, outputURL: outputURL, options: options) }) {
            tb.expectEqual((error as? RecordingError), .streamFailed("没权限"), "流失败原样抛出（即使带麦克风）")
        } else {
            tb.expect(false, "流失败应该抛错")
        }
        tb.expectEqual(mic.startCount, 1, "流失败：麦克风已先启动")
        tb.expectEqual(mic.stopCount, 1, "流失败：麦克风被停掉")
        tb.expectEqual(writer.cancelled, true, "流失败：写入器 cancel")
        tb.expectEqual(recorder.isRecording, false, "流失败后未录制")
    }

    // 8) 写入器启动失败：麦克风也要停掉；流与写入器并发起步，已起来/起了一半的流回滚停掉
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        writer.startError = RecordingError.writerFailed("磁盘满了")
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        if case .failure(let error) = aRun({ try await recorder.start(region: region, outputURL: outputURL, options: options) }) {
            tb.expectEqual((error as? RecordingError), .writerFailed("磁盘满了"), "写入器失败原样抛出")
        } else {
            tb.expect(false, "写入器失败应该抛错")
        }
        tb.expectEqual(mic.stopCount, 1, "写入器失败：麦克风被停掉")
        tb.expect(stream.startCount <= 1, "写入器失败：流最多并发起步一次")
        tb.expectEqual(stream.stopCount, stream.startCount, "写入器失败：已并发启动的流回滚停掉（start/stop 配对）")
        tb.expectEqual(recorder.isRecording, false, "写入器失败后未录制")
    }

    // 9) cancel：停麦克风 + 取消写入器，之后麦克风样本被忽略
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesMicrophone = true
        _ = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        _ = aRun { await recorder.cancel() }
        tb.expectEqual(mic.stopCount, 1, "cancel：麦克风被停掉")
        tb.expectEqual(stream.stopCount, 1, "cancel：抓屏流被停掉")
        tb.expectEqual(writer.cancelled, true, "cancel：写入器被取消")
        tb.expectEqual(writer.finished, false, "cancel：不调用 finish")
        tb.expectEqual(recorder.isRecording, false, "cancel 后未录制")
        if let micBuffer = aMonoBuffer([0.5], pts: aPTS(seconds: 0)) { mic.emit(micBuffer) }
        tb.expectEqual(writer.appendAudioCount, 0, "cancel 后麦克风样本被忽略")
        if case .failure(let error) = aRun({ try await recorder.stop() }) {
            tb.expectEqual((error as? RecordingError), .notRecording, "cancel 后 stop → notRecording")
        } else {
            tb.expect(false, "cancel 后 stop 应该抛错")
        }
    }

    // 10) 双路但只有系统声音到达：混合模式等待另一路，不写半成品；stop 也能正常收尾
    do {
        let stream = AudioMockStream()
        let writer = AudioMockWriter()
        let mic = MockMicrophone()
        let recorder = ScreenRecorder(stream: stream, makeWriter: { _ in writer }, makeMicrophone: { _ in mic })
        var options = RecordingOptions.default
        options.capturesSystemAudio = true
        options.capturesMicrophone = true
        _ = aRun { try await recorder.start(region: region, outputURL: outputURL, options: options) }
        if let video = aVideoBuffer(ptsSeconds: 0) { stream.emit(video) }
        if let sysBuffer = aCanonicalBuffer(left: [0.2, 0.2], right: [0.2, 0.2], pts: aPTS(seconds: 0.1)) {
            stream.emitAudio(sysBuffer)
        }
        let stopResult = aRun { try await recorder.stop() }
        switch stopResult {
        case .success(let result):
            tb.expectEqual(result.audioFrameCount, 0, "双路只有系统声音：不写未对齐的音频")
        case .failure(let error):
            tb.expect(false, "双路只有系统声音 stop 不应失败：\(error)")
        }
        tb.expectEqual(writer.appendAudioCount, 0, "双路只有系统声音：写入器未收到音频")
    }

    if tb.failures == 0 {
        print("✅ RecordingAudio \(tb.checks) 项断言全部通过")
    } else {
        print("❌ RecordingAudio \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
