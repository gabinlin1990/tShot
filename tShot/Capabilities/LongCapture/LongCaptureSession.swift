import Foundation

/// 长截图会话状态机（纯 Swift，可单测）：
/// 把一帧一帧的选区画面变成「自动识别滚动方向 + 累进拼接 + 失败计数」。
/// 不负责抓帧、滚动和界面——那些在 LongCaptureController 里。
struct LongCaptureSession {
    enum FrameResult: Equatable {
        /// 第一帧：画布建立
        case started
        /// 拼入了一段新内容（direction = 锁定的滚动方向，newLines = 实测位移）
        case appended(direction: ScrollDirection, newLines: Int)
        /// 画面没动 / 还看不出方向（不算失败，不打扰用户）
        case ignored
        /// 这一帧拼不上（滚太快、画面变化太大等）
        case failed(StitchFailure)
        /// 超过最大长度上限
        case limitReached
    }

    private(set) var canvas: PixelBuffer?
    /// 第一次识别出内容位移后锁定，整个会话不再变
    private(set) var direction: ScrollDirection?
    /// 连续拼不上的次数（成功后清零）
    private(set) var consecutiveFailures = 0
    /// 是否已经到最大长度上限
    private(set) var isAtLimit = false

    let config: StitchConfig
    /// 还没锁定方向时，逐个尝试的方向（默认先竖后横：下、上、右、左）
    let candidateDirections: [ScrollDirection]

    init(config: StitchConfig = .default,
         candidateDirections: [ScrollDirection] = [.down, .up, .right, .left]) {
        self.config = config
        self.candidateDirections = candidateDirections
    }

    /// 喂一帧新画面
    @discardableResult
    mutating func add(_ frame: PixelBuffer) -> FrameResult {
        guard frame.width > 0, frame.height > 0 else { return .failed(.sizeMismatch) }

        guard let current = canvas else {
            canvas = frame
            return .started
        }

        // 方向已锁定：只按这个方向拼
        if let locked = direction {
            let (outcome, newCanvas) = ScrollStitch.append(
                frame: frame, to: current, direction: locked, config: config
            )
            return absorb(outcome, newCanvas: newCanvas, direction: locked)
        }

        // 方向未定：逐个候选方向试配准，第一个能算出正位移的就锁它
        var firstFailure: StitchFailure?
        var sawStill = false
        for candidate in candidateDirections {
            switch ScrollStitch.align(frame: frame, canvas: current, direction: candidate, config: config) {
            case .success(let alignment) where alignment.newLines > 0:
                direction = candidate
                let (outcome, newCanvas) = ScrollStitch.append(
                    frame: frame, to: current, direction: candidate, config: config
                )
                return absorb(outcome, newCanvas: newCanvas, direction: candidate)
            case .success:
                sawStill = true
            case .failure(let failure):
                if firstFailure == nil { firstFailure = failure }
            }
        }
        if sawStill { return .ignored }
        consecutiveFailures += 1
        return .failed(firstFailure ?? .lowConfidence(bestCost: .infinity))
    }

    private mutating func absorb(_ outcome: StitchOutcome, newCanvas: PixelBuffer,
                                 direction: ScrollDirection) -> FrameResult {
        switch outcome {
        case .started:
            return .ignored   // 不会发生：画布已经存在
        case .appended(let newLines):
            canvas = newCanvas
            consecutiveFailures = 0
            return .appended(direction: direction, newLines: newLines)
        case .unchanged:
            return .ignored
        case .limitReached:
            isAtLimit = true
            return .limitReached
        case .failed(let failure):
            consecutiveFailures += 1
            return .failed(failure)
        }
    }
}
