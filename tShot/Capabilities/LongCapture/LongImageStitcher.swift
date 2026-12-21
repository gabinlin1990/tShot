import Foundation

/// 长图拼接器的有状态封装：按顺序把每一帧喂进来。
/// - 第一帧直接作为画布起点（`.started`）
/// - 之后的帧自动配准、把新内容拼上去（`.appended(newLines:)`）
/// - 画面没动 / 配准失败 / 超上限时画布保持不变
/// 只做「帧 → 长图」这一段，不管滚动和抓帧（那是驱动/编排层的事）。
struct LongImageStitcher {
    let direction: ScrollDirection
    let config: StitchConfig
    private(set) var canvas: PixelBuffer?

    init(direction: ScrollDirection, config: StitchConfig = .default) {
        self.direction = direction
        self.config = config
    }

    /// 喂一帧新画面，返回这一步的结果
    @discardableResult
    mutating func add(_ frame: PixelBuffer) -> StitchOutcome {
        guard let current = canvas else {
            guard frame.width > 0, frame.height > 0 else { return .failed(.sizeMismatch) }
            canvas = frame
            return .started
        }
        let (outcome, newCanvas) = ScrollStitch.append(
            frame: frame, to: current, direction: direction, config: config
        )
        if case .appended = outcome {
            canvas = newCanvas
        }
        return outcome
    }

    /// 当前拼好的长图（还没喂帧时为 nil）
    var image: PixelBuffer? { canvas }
}
