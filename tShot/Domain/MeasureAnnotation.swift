import Cocoa
import CoreText

/// 「标尺」（测量线）的纯逻辑：像素长度换算、两端刻度、数值标签的默认位置 / 边缘翻转 / 拖过后的放置换算、命中。
///
/// 设计要点（与 `AnnotationPainter` / `SelectionView` 共用同一份口径）：
/// - **数值不落文档**：长度永远从几何现算，`px` = 线段两端视图坐标距离 × 当前出图口径的「每点像素数」，
///   四舍五入取整（斜线按欧氏距离）；
/// - 标签位置默认「贴线中点、朝法线方向偏移」（偏移量按标签矩形在法线上的投影算，斜线也不压线），
///   贴到画布 / 屏幕边缘放不下就翻到另一侧；
/// - 用户拖过之后存 `MeasureLabelPlacement`（沿线比例 t + 沿法线的垂直偏移点数）：
///   拖两端点改线长时标签按比例跟着走，不会飘；默认态存 nil（不写进文档）。
enum MeasureAnnotation {
    /// 两端刻度长度 = 线宽 × 该倍数（跟随线宽）
    static let tickMultiplier: CGFloat = 3
    /// 刻度长度下限（细线也看得见）
    static let minTickLength: CGFloat = 6
    /// 标签与线 / 刻度之间的间隙（点）
    static let labelGap: CGFloat = 4
    /// 标签内边距 = 字号 × 该比例（下限 4 点）
    static let labelPaddingRatio: CGFloat = 0.36
    /// 标签最小可点热区（点）
    static let minHitSize: CGFloat = 20
    /// 标签字号范围（点）：跟随线宽，太细的线也保持可读
    static let minFontSize: CGFloat = 11
    static let maxFontSize: CGFloat = 22
    /// 标签文字描边宽度（CoreText `strokeWidth` 百分比口径；负值 = 填充 + 描边，反差色描边当 halo 用）
    static let labelOutlineWidth: CGFloat = -6

    // MARK: - 数值

    /// 线段长度（视图坐标，点）
    static func length(from: CGPoint, to: CGPoint) -> CGFloat {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let value = (dx * dx + dy * dy).squareRoot()
        return value.isFinite ? value : 0
    }

    /// 线段对应的像素数（长度 × 每点像素数，四舍五入取整；非有限值回退 0）
    static func pixelLength(from: CGPoint, to: CGPoint, pixelScale: CGFloat) -> Int {
        let raw = length(from: from, to: to) * max(pixelScale, 0)
        guard raw.isFinite, raw > 0 else { return 0 }
        return Int(raw.rounded())
    }

    /// 标签文字：`<N> px`（单位也走 L10n，译文可调整语序）
    static func labelText(from: CGPoint, to: CGPoint, pixelScale: CGFloat) -> String {
        let value = pixelLength(from: from, to: to, pixelScale: pixelScale)
        return L10n.t("%@ px", "%@ px", String(describing: value))
    }

    // MARK: - 刻度

    /// 一条线段（起点 → 终点）
    struct Segment: Equatable {
        let start: CGPoint
        let end: CGPoint
    }

    /// 线的单位法线（左手侧；零长度返回 nil）
    static func unitNormal(from: CGPoint, to: CGPoint) -> CGPoint? {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0, length.isFinite else { return nil }
        return CGPoint(x: -dy / length, y: dx / length)
    }

    /// 刻度长度：线宽 × 倍数，不低于下限
    static func tickLength(lineWidth: CGFloat) -> CGFloat {
        let width = lineWidth.isFinite ? max(lineWidth, 0) : 0
        return max(width * tickMultiplier, minTickLength)
    }

    /// 两端短竖刻度（垂直线，端点居中）——零长度线返回空数组
    static func tickSegments(from: CGPoint, to: CGPoint, lineWidth: CGFloat) -> [Segment] {
        guard let normal = unitNormal(from: from, to: to) else { return [] }
        let half = tickLength(lineWidth: lineWidth) / 2
        return [from, to].map { point in
            Segment(start: CGPoint(x: point.x + normal.x * half, y: point.y + normal.y * half),
                    end: CGPoint(x: point.x - normal.x * half, y: point.y - normal.y * half))
        }
    }

    // MARK: - 标签度量

    /// 标签的度量：文字 / 字号 / 底块尺寸（都随线宽走）
    struct LabelMetrics: Equatable {
        let text: String
        let fontSize: CGFloat
        let size: CGSize
    }

    /// 标签字号：跟随线宽（细线也有下限，粗线不过分大）
    static func fontSize(lineWidth: CGFloat) -> CGFloat {
        let width = lineWidth.isFinite ? max(lineWidth, 0) : 0
        return min(max(width * 2 + 7, minFontSize), maxFontSize)
    }

    /// 标签内边距（点）
    static func labelPadding(fontSize: CGFloat) -> CGFloat {
        max(fontSize * labelPaddingRatio, 4)
    }

    /// 标签字体（等宽数字，数字变化时不抖）
    static func labelFont(size: CGFloat) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    /// 按文字量出标签底块尺寸（文字 + 内边距）
    static func labelMetrics(text: String, lineWidth: CGFloat) -> LabelMetrics {
        let size = fontSize(lineWidth: lineWidth)
        let font = labelFont(size: size)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed as CFAttributedString)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let padding = labelPadding(fontSize: size)
        let box = CGSize(width: (width.isFinite ? width : 0) + padding * 2,
                         height: (ascent.isFinite ? ascent : 0) + (descent.isFinite ? descent : 0) + padding * 2)
        return LabelMetrics(text: text, fontSize: size, size: box)
    }

    /// 线段 + 出图口径 + 线宽 → 标签文字与尺寸
    static func labelMetrics(from: CGPoint, to: CGPoint, pixelScale: CGFloat,
                             lineWidth: CGFloat) -> LabelMetrics {
        labelMetrics(text: labelText(from: from, to: to, pixelScale: pixelScale), lineWidth: lineWidth)
    }

    // MARK: - 标签位置

    /// 标签矩形（以 center 为中心）
    static func labelRect(center: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
               width: size.width, height: size.height)
    }

    /// 默认垂直偏移：标签矩形在法线上的投影（半宽 / 半高按法线分量取）+ 线宽一半 + 间隙，
    /// 这样标签底块整块落在线的外侧，斜线也不压线
    static func defaultOffset(labelSize: CGSize, lineWidth: CGFloat, normal: CGPoint) -> CGFloat {
        let extent = abs(normal.x) * labelSize.width / 2 + abs(normal.y) * labelSize.height / 2
        let halfLine = (lineWidth.isFinite ? max(lineWidth, 0) : 0) / 2
        return extent + halfLine + labelGap
    }

    /// 默认标签中心：贴线中点、朝法线偏移；`bounds` 里放不下就翻到另一侧（两侧都放不下取露出更多的那个）
    /// - Parameter bounds: 画布 / 选区范围；`.null` = 不做翻转判断
    static func defaultLabelCenter(from: CGPoint, to: CGPoint, labelSize: CGSize,
                                   lineWidth: CGFloat, bounds: CGRect = .null) -> CGPoint {
        let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        guard let normal = unitNormal(from: from, to: to) else { return mid }
        let offset = defaultOffset(labelSize: labelSize, lineWidth: lineWidth, normal: normal)
        let preferred = CGPoint(x: mid.x + normal.x * offset, y: mid.y + normal.y * offset)
        guard !bounds.isNull, !bounds.isEmpty else { return preferred }
        let flipped = CGPoint(x: mid.x - normal.x * offset, y: mid.y - normal.y * offset)
        return visibleArea(of: flipped, in: bounds, labelSize: labelSize)
            > visibleArea(of: preferred, in: bounds, labelSize: labelSize) ? flipped : preferred
    }

    /// 标签底块落在 bounds 里的面积（越大越优先）
    private static func visibleArea(of center: CGPoint, in bounds: CGRect, labelSize: CGSize) -> CGFloat {
        let visible = labelRect(center: center, size: labelSize).intersection(bounds)
        guard !visible.isNull, !visible.isEmpty else { return 0 }
        return visible.width * visible.height
    }

    /// 按用户拖过的放置（沿线比例 + 垂直偏移）算标签中心
    static func labelCenter(from: CGPoint, to: CGPoint, placement: MeasureLabelPlacement) -> CGPoint {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let t = min(max(placement.along, 0), 1)
        let anchor = CGPoint(x: from.x + dx * t, y: from.y + dy * t)
        guard let normal = unitNormal(from: from, to: to) else { return anchor }
        return CGPoint(x: anchor.x + normal.x * placement.offset, y: anchor.y + normal.y * placement.offset)
    }

    /// 最终标签中心：用户拖过（`placement` 非 nil）按放置算，否则用默认位置（含边缘翻转）
    static func labelCenter(from: CGPoint, to: CGPoint, labelSize: CGSize, lineWidth: CGFloat,
                           placement: MeasureLabelPlacement?, bounds: CGRect = .null) -> CGPoint {
        if let placement {
            return labelCenter(from: from, to: to, placement: placement)
        }
        return defaultLabelCenter(from: from, to: to, labelSize: labelSize, lineWidth: lineWidth, bounds: bounds)
    }

    /// 从标签中心反算放置：投影到线得沿线比例 t（夹在 0…1），到线的有符号垂距得偏移（点）
    static func placement(forLabelCenter center: CGPoint, from: CGPoint, to: CGPoint) -> MeasureLabelPlacement {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0, lengthSquared.isFinite else {
            return MeasureLabelPlacement(along: 0.5, offset: 0)
        }
        var t = ((center.x - from.x) * dx + (center.y - from.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        let anchorX = from.x + dx * t
        let anchorY = from.y + dy * t
        let normal = CGPoint(x: -dy / lengthSquared.squareRoot(), y: dx / lengthSquared.squareRoot())
        let offset = (center.x - anchorX) * normal.x + (center.y - anchorY) * normal.y
        return MeasureLabelPlacement(along: t, offset: offset)
    }

    /// 把标签中心夹进 bounds（整块标签可见）；bounds 为空 / 非法时原样返回
    static func clampedLabelCenter(_ center: CGPoint, labelSize: CGSize, bounds: CGRect) -> CGPoint {
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return center }
        let halfWidth = min(labelSize.width / 2, bounds.width / 2)
        let halfHeight = min(labelSize.height / 2, bounds.height / 2)
        return CGPoint(x: min(max(center.x, bounds.minX + halfWidth), bounds.maxX - halfWidth),
                       y: min(max(center.y, bounds.minY + halfHeight), bounds.maxY - halfHeight))
    }

    // MARK: - 命中

    /// 标签热区（至少 20 点见方，好点中）
    static func labelHitRect(center: CGPoint, labelSize: CGSize, tolerance: CGFloat = 2) -> CGRect {
        let width = max(labelSize.width + tolerance * 2, minHitSize)
        let height = max(labelSize.height + tolerance * 2, minHitSize)
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    /// 点是否落在标签热区内
    static func hitTestLabel(at point: CGPoint, center: CGPoint, labelSize: CGSize,
                             tolerance: CGFloat = 2) -> Bool {
        labelHitRect(center: center, labelSize: labelSize, tolerance: tolerance).contains(point)
    }

    // MARK: - 标签布局（绘制 / 命中 / 拖拽共用同一份口径）

    /// 一条测量线的标签在视图坐标里的布局
    struct LabelLayout: Equatable {
        let metrics: LabelMetrics
        /// 标签底块中心（视图坐标）
        let center: CGPoint
        /// 标签底块矩形
        let rect: CGRect
        /// 可点 / 可拖热区（≥ 20 点见方）
        let hitRect: CGRect
    }

    /// 算标签布局：文字由几何现算（`pixelScale` = 当前出图口径的每点像素数），
    /// 位置按 `placement`（nil = 默认位置：贴线中点 + 法线偏移，`bounds` 里放不下就翻到另一侧）
    static func labelLayout(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat,
                            pixelScale: CGFloat, placement: MeasureLabelPlacement?,
                            bounds: CGRect = .null) -> LabelLayout {
        let metrics = labelMetrics(from: start, to: end, pixelScale: pixelScale, lineWidth: lineWidth)
        let center = labelCenter(from: start, to: end, labelSize: metrics.size, lineWidth: lineWidth,
                                 placement: placement, bounds: bounds)
        return LabelLayout(metrics: metrics,
                           center: center,
                           rect: labelRect(center: center, size: metrics.size),
                           hitRect: labelHitRect(center: center, labelSize: metrics.size))
    }

    /// 标注版标签布局（非测量线返回 nil）
    static func labelLayout(for annotation: Annotation, pixelScale: CGFloat,
                            bounds: CGRect = .null) -> LabelLayout? {
        guard annotation.isMeasureLine, case .line(let start, let end) = annotation.shape else { return nil }
        return labelLayout(from: start, to: end, lineWidth: annotation.lineWidth, pixelScale: pixelScale,
                           placement: annotation.measureLabel, bounds: bounds)
    }

    // MARK: - 文案

    /// 「标尺」开关的固定标题（属性区开关 / 无障碍 / 悬停说明共用）
    /// ——不随开 / 关变字（以前开显示「测量」、关显示「直线」，看着像个直线按钮）
    static var switchTitle: String { L10n.t("标尺", "Ruler") }
}

/// 测量线的命中需要一点场景信息（每点像素数 + 标签翻转 / 夹取的参照区）。
/// 单独成结构体，免得给 `SelectionInteraction` 的一串纯函数各加两个参数。
struct MeasureHitContext: Equatable {
    /// 当前出图口径的每点像素数（决定标签文字与尺寸）
    var pixelScale: CGFloat
    /// 标签默认位置的翻转 / 拖拽夹取参照区（画布 / 选区），`.null` = 不判断
    var labelBounds: CGRect

    /// 不做测量命中判定（默认值：老的调用方 / 单测不用改）
    static let none = MeasureHitContext(pixelScale: 1, labelBounds: .null)

    init(pixelScale: CGFloat = 1, labelBounds: CGRect = .null) {
        self.pixelScale = pixelScale
        self.labelBounds = labelBounds
    }
}
