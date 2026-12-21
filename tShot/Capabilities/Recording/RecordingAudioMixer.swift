import AudioToolbox
import CoreMedia
import Foundation

/// 统一的 PCM 块：48kHz、双声道、Float32（planar），样本限幅在 -1...1。
/// 系统声音 / 麦克风都先解成这个形态，再相加、限幅、重新封成 CMSampleBuffer。
struct RecordingAudioChunk: Equatable {
    var left: [Float]
    var right: [Float]

    init(left: [Float], right: [Float]) {
        self.left = left
        self.right = right
    }

    /// 单声道 → 双声道（左右相同）
    init(mono: [Float]) {
        self.left = mono
        self.right = mono
    }

    static let empty = RecordingAudioChunk(left: [], right: [])

    /// 有效帧数（左右声道取较短的一边，保证对齐）
    var frameCount: Int { min(left.count, right.count) }
    var isEmpty: Bool { frameCount == 0 }
}

/// 音频来源（双路混音时用来区分缓冲）
enum RecordingAudioSource: Equatable, Sendable {
    case system
    case microphone
}

/// LPCM 编解码纯逻辑：CMSampleBuffer ⇄ 48kHz 立体声 Float32。
/// 支持 Float32 / Float64 / Int16 / Int32、交错 / 非交错、单声道 / 多声道（取前两声道，单声道复制到双声道）、
/// 非 48kHz 用线性插值重采样（麦克风与系统声默认都是 48kHz，只有设备给别的采样率才走这里）。
enum RecordingAudioPCM {
    static let sampleRate: Double = 48_000
    static let sampleRateInt: Int = 48_000
    static let channelCount: Int = 2

    // MARK: - CMSampleBuffer → 统一 PCM

    /// 解析 LPCM CMSampleBuffer，产出 48kHz 立体声 Float32 块 + 原始 PTS。
    /// 非 LPCM / 空 / 非法 / 数据不完整一律返回 nil（调用方丢样，不崩）。
    static func chunk(from sampleBuffer: CMSampleBuffer) -> (chunk: RecordingAudioChunk, pts: CMTime)? {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return nil }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return nil }
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else { return nil }
        let asbd = asbdPointer.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }

        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return nil }
        let channels = Int(asbd.mChannelsPerFrame)
        guard channels >= 1 else { return nil }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isBigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = Int(asbd.mBitsPerChannel)
        let bytesPerSample = bits / 8
        guard bytesPerSample > 0 else { return nil }

        guard let storage = AudioBufferStorage(sampleBuffer: sampleBuffer),
              let decoded = storage.decode(frames: frames, channels: channels, bits: bits,
                                           isFloat: isFloat, bigEndian: isBigEndian,
                                           isNonInterleaved: isNonInterleaved) else { return nil }
        var left = decoded.left
        var right = decoded.right

        // 非 48kHz → 线性插值重采样到 48kHz
        let sourceRate = asbd.mSampleRate
        if sourceRate > 0, abs(sourceRate - sampleRate) > 0.5 {
            left = resampleLinear(left, from: sourceRate, to: sampleRate)
            right = resampleLinear(right, from: sourceRate, to: sampleRate)
        }
        let count = min(left.count, right.count)
        guard count > 0 else { return nil }
        return (RecordingAudioChunk(left: Array(left.prefix(count)), right: Array(right.prefix(count))), pts)
    }

    /// 持有 CMSampleBuffer 音频数据的临时存储：raw 是 AudioBufferList 内存，blockBuffer 保活数据指针。
    /// 生命周期跟着对象走（ARC 释放时 deinit 释放 raw 并连带释放 blockBuffer）。
    private final class AudioBufferStorage {
        private let raw: UnsafeMutableRawPointer
        private let blockBuffer: CMBlockBuffer?

        init?(sampleBuffer: CMSampleBuffer) {
            var neededSize = 0
            _ = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: &neededSize,
                bufferListOut: nil,
                bufferListSize: 0,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0,
                blockBufferOut: nil)
            guard neededSize > 0 else { return nil }
            let rawPointer = UnsafeMutableRawPointer.allocate(byteCount: neededSize, alignment: MemoryLayout<AudioBufferList>.alignment)
            let listPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)
            var retainedBlock: CMBlockBuffer?
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: listPointer,
                bufferListSize: neededSize,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0,
                blockBufferOut: &retainedBlock)
            guard status == noErr else {
                rawPointer.deallocate()
                return nil
            }
            raw = rawPointer
            blockBuffer = retainedBlock
        }

        deinit {
            raw.deallocate()
            _ = blockBuffer
        }

        /// 解码成 48kHz 采样率下的立体声 Float 数组（未重采样）
        func decode(frames: Int, channels: Int, bits: Int,
                    isFloat: Bool, bigEndian: Bool, isNonInterleaved: Bool) -> (left: [Float], right: [Float])? {
            let buffers = UnsafeMutableAudioBufferListPointer(raw.bindMemory(to: AudioBufferList.self, capacity: 1))
            let bytesPerSample = bits / 8
            guard bytesPerSample > 0 else { return nil }
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)

            if isNonInterleaved {
                guard buffers.count >= channels,
                      let leftRaw = buffers[0].mData,
                      Int(buffers[0].mDataByteSize) >= frames * bytesPerSample else { return nil }
                let leftBase = UnsafeRawPointer(leftRaw)
                var rightBase = leftBase
                if channels >= 2 {
                    guard let rightRaw = buffers[1].mData,
                          Int(buffers[1].mDataByteSize) >= frames * bytesPerSample else { return nil }
                    rightBase = UnsafeRawPointer(rightRaw)
                }
                for frame in 0..<frames {
                    let value = RecordingAudioPCM.readSample(leftBase, index: frame, bits: bits,
                                                             isFloat: isFloat, bigEndian: bigEndian)
                    left[frame] = value
                    right[frame] = channels >= 2
                        ? RecordingAudioPCM.readSample(rightBase, index: frame, bits: bits,
                                                       isFloat: isFloat, bigEndian: bigEndian)
                        : value
                }
            } else {
                guard buffers.count >= 1, let dataRaw = buffers[0].mData,
                      Int(buffers[0].mDataByteSize) >= frames * channels * bytesPerSample else { return nil }
                let base = UnsafeRawPointer(dataRaw)
                for frame in 0..<frames {
                    let baseIndex = frame * channels
                    let leftValue = RecordingAudioPCM.readSample(base, index: baseIndex, bits: bits,
                                                                 isFloat: isFloat, bigEndian: bigEndian)
                    left[frame] = leftValue
                    right[frame] = channels >= 2
                        ? RecordingAudioPCM.readSample(base, index: baseIndex + 1, bits: bits,
                                                       isFloat: isFloat, bigEndian: bigEndian)
                        : leftValue
                }
            }
            return (left, right)
        }
    }

    /// 从裸 LPCM 字节读一个样本（按位深 / 浮点 / 大小端）
    private static func readSample(_ base: UnsafeRawPointer,
                                   index: Int,
                                   bits: Int,
                                   isFloat: Bool,
                                   bigEndian: Bool) -> Float {
        let byteOffset = index * (bits / 8)
        if isFloat {
            switch bits {
            case 32:
                var raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)
                if bigEndian { raw = UInt32(bigEndian: raw) }
                return Float(bitPattern: raw)
            case 64:
                var raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt64.self)
                if bigEndian { raw = UInt64(bigEndian: raw) }
                return Float(Double(bitPattern: raw))
            default:
                return 0
            }
        }
        switch bits {
        case 16:
            var raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self)
            if bigEndian { raw = UInt16(bigEndian: raw) }
            return Float(Int16(bitPattern: raw)) / 32_768.0
        case 32:
            var raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)
            if bigEndian { raw = UInt32(bigEndian: raw) }
            return Float(Int32(bitPattern: raw)) / 2_147_483_648.0
        default:
            return 0
        }
    }

    // MARK: - 重采样 / 混音 / 限幅

    /// 线性插值重采样（确定性；同采样率直接返回原数组）
    static func resampleLinear(_ input: [Float], from sourceRate: Double, to targetRate: Double) -> [Float] {
        guard !input.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 0.5 { return input }
        let step = sourceRate / targetRate
        let outputCount = max(1, Int((Double(input.count) / step).rounded()))
        var output = [Float](repeating: 0, count: outputCount)
        for index in 0..<outputCount {
            let position = Double(index) * step
            let lower = min(input.count - 1, Int(position))
            let upper = min(input.count - 1, lower + 1)
            let fraction = Float(position - Double(lower))
            output[index] = input[lower] + (input[upper] - input[lower]) * fraction
        }
        return output
    }

    /// 硬限幅到 -1...1（NaN / 无穷 → 0）
    static func clampSample(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(max(value, -1), 1)
    }

    /// 两块 PCM 相加并限幅（长度不等时短的一边按 0 补齐）
    static func mix(_ first: RecordingAudioChunk, _ second: RecordingAudioChunk) -> RecordingAudioChunk {
        let frames = max(first.frameCount, second.frameCount)
        guard frames > 0 else { return .empty }
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            let firstLeft = index < first.frameCount ? first.left[index] : 0
            let secondLeft = index < second.frameCount ? second.left[index] : 0
            let firstRight = index < first.frameCount ? first.right[index] : 0
            let secondRight = index < second.frameCount ? second.right[index] : 0
            left[index] = clampSample(firstLeft + secondLeft)
            right[index] = clampSample(firstRight + secondRight)
        }
        return RecordingAudioChunk(left: left, right: right)
    }

    /// PTS → 48kHz 绝对采样位置（两路主机时钟 PTS 对齐用）
    static func absoluteSampleIndex(for pts: CMTime) -> Int64 {
        guard pts.isValid, pts.timescale != 0 else { return 0 }
        let seconds = Double(pts.value) / Double(pts.timescale)
        return Int64((seconds * Double(sampleRate)).rounded())
    }

    // MARK: - 统一 PCM → CMSampleBuffer

    /// 规范输出格式：48kHz 立体声 Float32 交错 LPCM（AVAssetWriter 的 AAC 输入接受）
    static let canonicalFormatDescription: CMAudioFormatDescription? = {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: UInt32(channelCount * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channelCount * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channelCount),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr else { return nil }
        return formatDescription
    }()

    /// 把统一 PCM 块封成 CMSampleBuffer（48kHz 立体声 Float32 交错 LPCM，自带 PTS）。
    /// 空块 / 非法 PTS / 创建失败返回 nil。
    static func makeSampleBuffer(_ chunk: RecordingAudioChunk, pts: CMTime) -> CMSampleBuffer? {
        let frames = chunk.frameCount
        guard frames > 0, pts.isValid else { return nil }
        guard let formatDescription = canonicalFormatDescription else { return nil }

        var interleaved = [Float](repeating: 0, count: frames * channelCount)
        for index in 0..<frames {
            interleaved[index * channelCount] = chunk.left[index]
            interleaved[index * channelCount + 1] = chunk.right[index]
        }
        let byteCount = interleaved.count * MemoryLayout<Float>.size

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let block = blockBuffer else { return nil }

        let replaceStatus = interleaved.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block,
                                                 offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRateInt)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr else { return nil }
        return sampleBuffer
    }
}

// MARK: - 两路混音器

/// 把系统声音 / 麦克风整理成一条 48kHz 立体声音轨：
/// - `.systemOnly`：系统声音原样直通（不重采样、不重封装，保持原行为）
/// - `.microphoneOnly`：麦克风统一成 48kHz 立体声 Float32（单声道复制到双声道）后输出
/// - `.mixed`：两路统一成 48kHz 立体声后，按 PTS（换算成 48kHz 绝对采样位置）对齐逐样本相加并硬限幅
///
/// 时间对齐说明：两路样本都带主机时钟 PTS；混音只输出「两路都有数据」的重叠区间，
/// 领先一路的前导 / 另一路迟到段允许丢弃；单路长期没数据（> soloFallbackFrames）时领先一路单独输出，避免整段静音。
/// 空 / 无法解析 / 乱序 / 间隔过大 / 单路严重滞后一律丢样不崩。调用方需保证串行访问（ScreenRecorder 用帧写入队列）。
final class RecordingAudioMixer {
    enum Mode: Equatable {
        case systemOnly
        case microphoneOnly
        case mixed
    }

    /// 每路最多缓存帧数（默认约 5 秒 @48k）：另一路严重滞后时丢旧样，防止内存无限涨
    static let defaultMaxBacklogFrames = RecordingAudioPCM.sampleRateInt * 5
    /// 同一路相邻两段之间允许补零的最大间隔（默认约 0.5 秒），超过就当作重新开始
    static let defaultMaxGapFrames = RecordingAudioPCM.sampleRateInt / 2
    /// 另一路长期没数据时，领先一路单独输出的门槛（默认 1 秒）：先攒够这么多帧才走兜底，并始终保留最后这么多帧等另一路
    static let defaultSoloFallbackFrames = RecordingAudioPCM.sampleRateInt

    let mode: Mode
    private let maxBacklogFrames: Int
    private let maxGapFrames: Int
    private let soloFallbackFrames: Int

    private var system = PendingSource()
    private var microphone = PendingSource()

    init(mode: Mode,
         maxBacklogFrames: Int = RecordingAudioMixer.defaultMaxBacklogFrames,
         maxGapFrames: Int = RecordingAudioMixer.defaultMaxGapFrames,
         soloFallbackFrames: Int = RecordingAudioMixer.defaultSoloFallbackFrames) {
        self.mode = mode
        self.maxBacklogFrames = max(1, maxBacklogFrames)
        self.maxGapFrames = max(0, maxGapFrames)
        self.soloFallbackFrames = max(0, soloFallbackFrames)
    }

    /// 清空缓冲（收尾 / cancel 时调用）
    func reset() {
        system.reset()
        microphone.reset()
    }

    /// 处理一块输入样本：返回要写入音轨的样本（nil = 丢弃 / 还在等另一路凑齐）
    func process(_ sampleBuffer: CMSampleBuffer, source: RecordingAudioSource) -> CMSampleBuffer? {
        switch mode {
        case .systemOnly:
            // 单路系统声音：原样直通
            return source == .system ? sampleBuffer : nil
        case .microphoneOnly:
            guard source == .microphone,
                  let decoded = RecordingAudioPCM.chunk(from: sampleBuffer) else { return nil }
            return RecordingAudioPCM.makeSampleBuffer(decoded.chunk, pts: decoded.pts)
        case .mixed:
            guard let decoded = RecordingAudioPCM.chunk(from: sampleBuffer) else { return nil }
            let sample = RecordingAudioPCM.absoluteSampleIndex(for: decoded.pts)
            switch source {
            case .system:
                system.append(decoded.chunk, at: sample, maxGap: maxGapFrames)
                system.trimBacklog(maxFrames: maxBacklogFrames)
            case .microphone:
                microphone.append(decoded.chunk, at: sample, maxGap: maxGapFrames)
                microphone.trimBacklog(maxFrames: maxBacklogFrames)
            }
            return emitMixed()
        }
    }

    // MARK: - 双路对齐输出

    private func emitMixed() -> CMSampleBuffer? {
        guard !system.isEmpty || !microphone.isEmpty else { return nil }
        if !system.isEmpty && !microphone.isEmpty {
            let start = max(system.startSample, microphone.startSample)
            let end = min(system.endSample, microphone.endSample)
            if end > start {
                return emitOverlap(start: start, end: end)
            }
            // 两路完全没有重叠：落后超过兜底门槛的那段直接丢掉，避免永远对不上
            if system.endSample <= microphone.startSample,
               microphone.startSample - system.endSample > Int64(soloFallbackFrames) {
                system.reset()
            } else if microphone.endSample <= system.startSample,
                      system.startSample - microphone.endSample > Int64(soloFallbackFrames) {
                microphone.reset()
            }
        }
        // 兜底：另一路一直没有数据时，领先一路攒过门槛后单独输出（保留尾部继续等）
        if microphone.isEmpty && system.count > soloFallbackFrames {
            return emitSolo(from: .system)
        }
        if system.isEmpty && microphone.count > soloFallbackFrames {
            return emitSolo(from: .microphone)
        }
        return nil
    }

    private func emitOverlap(start: Int64, end: Int64) -> CMSampleBuffer? {
        let frames = Int(end - start)
        guard frames > 0 else { return nil }
        let systemOffset = Int(start - system.startSample)
        let microphoneOffset = Int(start - microphone.startSample)
        guard systemOffset >= 0, microphoneOffset >= 0,
              systemOffset + frames <= system.count,
              microphoneOffset + frames <= microphone.count else { return nil }

        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            left[index] = RecordingAudioPCM.clampSample(
                system.left[systemOffset + index] + microphone.left[microphoneOffset + index])
            right[index] = RecordingAudioPCM.clampSample(
                system.right[systemOffset + index] + microphone.right[microphoneOffset + index])
        }
        system.dropPrefix(Int(end - system.startSample))
        microphone.dropPrefix(Int(end - microphone.startSample))
        let chunk = RecordingAudioChunk(left: left, right: right)
        return RecordingAudioPCM.makeSampleBuffer(chunk, pts: samplePTS(start))
    }

    private func emitSolo(from source: RecordingAudioSource) -> CMSampleBuffer? {
        switch source {
        case .system:
            let frames = system.count - soloFallbackFrames
            guard frames > 0 else { return nil }
            let start = system.startSample
            let chunk = RecordingAudioChunk(left: Array(system.left.prefix(frames)),
                                            right: Array(system.right.prefix(frames)))
            system.dropPrefix(frames)
            return RecordingAudioPCM.makeSampleBuffer(chunk, pts: samplePTS(start))
        case .microphone:
            let frames = microphone.count - soloFallbackFrames
            guard frames > 0 else { return nil }
            let start = microphone.startSample
            let chunk = RecordingAudioChunk(left: Array(microphone.left.prefix(frames)),
                                            right: Array(microphone.right.prefix(frames)))
            microphone.dropPrefix(frames)
            return RecordingAudioPCM.makeSampleBuffer(chunk, pts: samplePTS(start))
        }
    }

    private func samplePTS(_ sample: Int64) -> CMTime {
        CMTime(value: sample, timescale: CMTimeScale(RecordingAudioPCM.sampleRateInt))
    }

    // MARK: - 单路按采样位置的环形缓冲（前缀可丢）

    private struct PendingSource {
        private(set) var startSample: Int64 = 0
        private(set) var left: [Float] = []
        private(set) var right: [Float] = []

        var count: Int { left.count }
        var isEmpty: Bool { left.isEmpty }
        var endSample: Int64 { startSample + Int64(left.count) }

        mutating func reset() {
            startSample = 0
            left = []
            right = []
        }

        /// 追加一段 48k PCM：按绝对采样位置接在尾部；间隔小就补零、重叠就裁掉重复部分
        mutating func append(_ chunk: RecordingAudioChunk, at sample: Int64, maxGap: Int) {
            let frames = chunk.frameCount
            guard frames > 0 else { return }
            guard !left.isEmpty else {
                startSample = sample
                left = Array(chunk.left.prefix(frames))
                right = Array(chunk.right.prefix(frames))
                return
            }
            guard sample >= startSample else { return }   // 乱序旧样本：丢
            let end = endSample
            if sample > end {
                let gap = Int(sample - end)
                guard gap <= maxGap else {
                    // 间隔太大（中途停过 / 时钟跳变）：重新开一段
                    reset()
                    startSample = sample
                    left = Array(chunk.left.prefix(frames))
                    right = Array(chunk.right.prefix(frames))
                    return
                }
                left.append(contentsOf: [Float](repeating: 0, count: gap))
                right.append(contentsOf: [Float](repeating: 0, count: gap))
            } else if sample < end {
                let overlap = Int(end - sample)
                guard overlap < frames else { return }
                left.append(contentsOf: chunk.left[overlap..<frames])
                right.append(contentsOf: chunk.right[overlap..<frames])
                return
            }
            left.append(contentsOf: chunk.left[0..<frames])
            right.append(contentsOf: chunk.right[0..<frames])
        }

        mutating func dropPrefix(_ frames: Int) {
            guard frames > 0 else { return }
            if frames >= count {
                startSample += Int64(count)
                left.removeAll(keepingCapacity: true)
                right.removeAll(keepingCapacity: true)
                return
            }
            left.removeFirst(frames)
            right.removeFirst(frames)
            startSample += Int64(frames)
        }

        mutating func trimBacklog(maxFrames: Int) {
            guard count > maxFrames else { return }
            dropPrefix(count - maxFrames)
        }
    }
}
