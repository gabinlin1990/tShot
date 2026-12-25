import Foundation

// 长图拼接能力层的数据模型（纯 Swift，不依赖 AppKit / ScreenCaptureKit / 界面）。

/// 长图滚动方向 = 用户往哪边滚（也就是想看哪边的新内容）
enum ScrollDirection: Equatable, Sendable {
    case down   // 向下滚：内容上移，新内容从底部进来
    case up     // 向上滚：内容下移，新内容从顶部进来
    case right  // 向右滚：内容左移，新内容从右侧进来
    case left   // 向左滚：内容右移，新内容从左侧进来

    /// 是否沿水平轴滚动
    var isHorizontal: Bool { self == .left || self == .right }
}

/// 拼接参数
struct StitchConfig: Equatable, Sendable {
    /// 采样步长（像素）：比较时沿「线」方向每隔几个像素取一个点，加快速度
    var sampleStep: Int = 4
    /// 粗筛用的行带高度（像素）：先用新帧重叠区里的一小段去画布上滑窗找位置
    /// （取「紧挨新内容」的那一段，避开吸顶栏之类的固定元素，见 ScrollStitch.align）
    var probeLines: Int = 24
    /// 平均色差上限（0-255）：重叠区逐通道平均绝对差不超过它才算匹配
    var maxMeanDiff: Double = 8
    /// 单条「线」的平均色差上限（0-255）：一条线（行/列）的平均色差超过它就算这条线没对上。
    /// 不能只看整块平均差：页面大片空白时平均差会被稀释，错位的文字行也能混过去（拼歪 / 误判没动）
    var lineTolerance: Double = 18
    /// 允许「没对上的线」占重叠区线数的比例：容忍少量动态元素（光标闪烁 / 小动画），
    /// 但错位时是一整块文字对不上，比例会远超它
    var badLineRatioLimit: Double = 0.02
    /// 最少重叠像素：重叠比这个还小就不可信，判失败
    var minOverlap: Int = 16
    /// 长图最大长度（像素，沿滚动方向）：超过后不再拼，返回 limitReached
    var maxLength: Int = 30000
    /// 固定元素条带高度（行/列，像素）：检测出来的顶部吸顶栏。
    /// 探针会避开这条带；位移大到会把这条带又拼一遍时直接判失败（宁可不拼，也不能出现重影 / 吞内容）。
    /// 0 = 没检测到固定元素（默认，行为与检测前完全一致）
    var fixedBandLines: Int = 0
    /// 尾部（底部）固定条带高度（行/列，像素）：检测出来的底部工具栏 / 悬浮按钮条。
    /// 0 = 没检测到。底部条带不参与配准，也不会被拼进长图（追加新内容时跳过它）。
    var trailingFixedBandLines: Int = 0
    /// 块级预检允许的横向（垂直滚动时）偏移上限（像素）：超过就认为不是同一行内容
    var maxCrossAxisShiftPx: Int = 4

    static let `default` = StitchConfig()

    /// 换掉顶部固定元素条带高度（其余参数不变）
    func withFixedBand(_ lines: Int) -> StitchConfig {
        var copy = self
        copy.fixedBandLines = max(0, lines)
        return copy
    }

    /// 换掉顶部 / 底部固定元素条带高度（其余参数不变）
    func withFixedBands(leading: Int, trailing: Int) -> StitchConfig {
        var copy = self
        copy.fixedBandLines = max(0, leading)
        copy.trailingFixedBandLines = max(0, trailing)
        return copy
    }
}

/// 配准结果（成功时）
struct StitchAlignment: Equatable, Sendable {
    /// 这一帧相对上一帧的实际位移（像素，沿滚动方向）；0 = 画面没动
    let newLines: Int
    /// 重叠区平均色差（越小越可信）
    let cost: Double
    /// 横向（垂直滚动时）/ 纵向（水平滚动时）的小偏移（像素）；0 = 完全对齐
    var crossShift: Int = 0
}

/// 拼接失败原因
enum StitchFailure: Error, Equatable, Sendable {
    /// 新帧和已有长图在垂直于滚动的方向上尺寸对不上
    case sizeMismatch
    /// 所有候选重叠都小于 minOverlap（滚过头了 / 帧本身太小），没法比
    case insufficientOverlap
    /// 找到了候选位置但匹配度不达标（可能是动态内容、吸顶栏等固定元素干扰）
    case lowConfidence(bestCost: Double)
    /// 存在多个同样可信的对齐位置 / 接缝投票分散，宁可不拼也不猜
    case ambiguous
}
