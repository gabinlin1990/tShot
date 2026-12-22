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
