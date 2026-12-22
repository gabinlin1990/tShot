import CoreMedia
import Foundation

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
