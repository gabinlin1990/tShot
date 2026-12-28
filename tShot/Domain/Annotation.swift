import Cocoa

/// 隐私打码样式（工具栏「打码类型」菜单）：同一个马赛克工具下拖出的区域可按样式渲染。
/// 数值语义：马赛克 lineWidth = 格子大小；高斯模糊 lineWidth = 模糊半径；纯色色块用 color 填充。
enum RedactionStyle: String, CaseIterable, Equatable {
    case mosaic
    case gaussianBlur
    case solidFill

    /// 菜单 / 类型按钮 / 无障碍用的本地化名称
    var displayName: String {
        switch self {
        case .mosaic: return L10n.t("马赛克", "Mosaic")
        case .gaussianBlur: return L10n.t("高斯模糊", "Gaussian Blur")
        case .solidFill: return L10n.t("纯色色块", "Solid Fill")
        }
    }
}

/// 文本装饰（只对文本标注生效）：背景色块 / 描边 / 投影，可独立打开。
struct TextDecoration: Equatable, Codable {
    var background: Bool = false
    var border: Bool = false
    var shadow: Bool = false

    static let none = TextDecoration()
    var isNone: Bool { !background && !border && !shadow }
}

/// 线条线型（箭头 / 直线）
enum LineDashStyle: String, CaseIterable, Codable, Equatable {
    case solid
    case dashed
    case dotted

    var displayName: String {
        switch self {
        case .solid: return L10n.t("实线", "Solid")
        case .dashed: return L10n.t("虚线", "Dashed")
        case .dotted: return L10n.t("点线", "Dotted")
        }
    }
}

/// 箭头两端（单向 = 只有尖端有头；双向 = 尾端也有头）
enum ArrowHeadStyle: String, CaseIterable, Codable, Equatable {
    case single
    case double

    var displayName: String {
        switch self {
        case .single: return L10n.t("单向", "Single")
        case .double: return L10n.t("双向", "Double")
        }
    }
}

/// 箭头 / 直线的样式（线型 + 箭头端数；其它标注忽略）
struct LineStyle: Equatable, Codable {
    var dash: LineDashStyle = .solid
    var arrowHead: ArrowHeadStyle = .single

    static let plain = LineStyle()
}

/// 测量标签的自定义位置（**只有用户拖过标签才存**，默认态存 nil 不写进文档）：
/// `along` = 沿线比例（0…1，随线长等比跟随）、`offset` = 沿线的法线方向的垂直偏移（点，正 = 线左侧）。
struct MeasureLabelPlacement: Equatable, Codable {
    var along: CGFloat
    var offset: CGFloat

    /// 垂直偏移的合法上界（拦住损坏 JSON 里的荒谬值）
    static let maxOffset: CGFloat = 100_000

    /// 夹到合法范围（非有限值回退「中点 + 不偏移」）
    init(along: CGFloat, offset: CGFloat) {
        self.along = along.isFinite ? min(max(along, 0), 1) : 0.5
        self.offset = offset.isFinite ? min(max(offset, -Self.maxOffset), Self.maxOffset) : 0
    }

    private enum CodingKeys: String, CodingKey {
        case along, offset
    }

    /// 解码：缺字段回退默认，越界 / 非有限夹进合法范围（不抛错，坏值只影响这一个字段）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawAlong = try container.decodeIfPresent(CGFloat.self, forKey: .along) ?? 0.5
        let rawOffset = try container.decodeIfPresent(CGFloat.self, forKey: .offset) ?? 0
        self.init(along: rawAlong, offset: rawOffset)
    }

    /// 是否可信（夹取后恒为真；留作 Annotation.isValid 的显式校验位）
    var isValid: Bool {
        along.isFinite && along >= 0 && along <= 1
            && offset.isFinite && abs(offset) <= Self.maxOffset
    }
}

/// 一个标注（坐标使用与选区相同的视图坐标系，左下原点，单位点）
/// lineWidth 的含义随形态而定：方框/椭圆/箭头/直线/画笔 = 线宽；文本 = 字号；打码 = 格子大小 / 模糊半径；橡皮擦 = 直径。
/// opacity 是整体不透明度（0.2–1）；打码区域固定不透明（避免露出被遮挡内容）。
struct Annotation: Equatable {
    /// 稳定身份：选中/拖动/撤销恢复都按 id 找，不依赖数组下标。
    typealias ID = UUID

    enum Shape: Equatable {
        case rectangle(CGRect)                                    // 方框
        case ellipse(rect: CGRect)                                // 椭圆：外接矩形内描边
        case arrow(from: CGPoint, to: CGPoint)                   // 箭头：尾 → 尖
        case line(from: CGPoint, to: CGPoint)                    // 直线段：起 → 止（两端可拖）
        case brush(points: [CGPoint])                            // 画笔：一串折线点
        case highlighter(points: [CGPoint])                      // 高亮笔：半透明粗折线
        case text(rect: CGRect, text: String, fontFamily: String) // 文本框（字号用 lineWidth）
        case step(center: CGPoint, number: Int)                   // 序号：圆形数字标记（直径用 lineWidth）
        case redaction(rect: CGRect, style: RedactionStyle)       // 隐私打码区域（马赛克 / 高斯模糊 / 纯色色块）
    }

    /// 创建时生成；拷贝/改形状/进历史快照都保持同一个 id
    let id: ID
    var shape: Shape
    var color: NSColor
    var lineWidth: CGFloat
    /// 整体不透明度（0.2–1，默认 1 = 完全不透明）；绘制时统一乘到整条标注上
    var opacity: CGFloat = 1
    /// 文本装饰（背景 / 边框 / 阴影；非文本标注忽略）
    var textDecoration: TextDecoration = .none
    /// 箭头 / 直线样式（线型 + 箭头端数；其它形态忽略）
    var lineStyle: LineStyle = .plain
    /// 「直线 / 测量」模式开关：**只对 `.line` 有意义**（true = 测量线：两端刻度 + 实时像素数值标签；
    /// 数值永远从几何现算，不存进文档）。其它形态忽略此字段
    var isMeasure: Bool = false
    /// 测量标签的自定义位置（只有用户拖过标签才有值；nil = 默认位置「贴线中点 + 法线偏移」）
    var measureLabel: MeasureLabelPlacement?

    /// 不透明度可调范围（下限保证淡淡一笔仍可见；打码区域不开放透明度）
    static let opacityRange: ClosedRange<CGFloat> = 0.2...1
    /// 属性区菜单可选的不透明度档位（从高到低）
    static let opacityPresets: [CGFloat] = [1, 0.75, 0.5, 0.25]
    /// 线宽 / 字号 / 打码格子等数值的合法上界（实际工具滑块范围更窄；这里拦住损坏 JSON 里的荒谬值）
    static let minLineWidth: CGFloat = 1
    static let maxLineWidth: CGFloat = 512
    /// 序号上界（防损坏 JSON 里的超大序号让 nextStepNumber +1 溢出）
    static let maxStepNumber = 999_999
    /// 单条画笔 / 高亮笔最多点数（防异常文档里的超大数组）
    static let maxPointCount = 200_000

    /// 夹到合法范围（非有限值回退 1）
    static func clampedOpacity(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(max(value, opacityRange.lowerBound), opacityRange.upperBound)
    }

    /// 夹到合法线宽范围（非有限值回退下限 1）
    static func snappedLineWidth(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return minLineWidth }
        return min(max(value, minLineWidth), maxLineWidth)
    }

    /// 不透明度 → 显示用整数百分比（0.75 → 75）
    static func opacityPercent(_ value: CGFloat) -> Int {
        Int((clampedOpacity(value) * 100).rounded())
    }

    /// 常规创建（id 自动生成）；解码文档时传回原 id。
    /// 标量字段在构造处收口：lineWidth 夹到合法范围、opacity 夹到 0.2–1（非有限值回退默认）。
    init(id: ID = ID(), shape: Shape, color: NSColor, lineWidth: CGFloat,
         opacity: CGFloat = 1, textDecoration: TextDecoration = .none, lineStyle: LineStyle = .plain,
         isMeasure: Bool = false, measureLabel: MeasureLabelPlacement? = nil) {
        self.id = id
        self.shape = shape
        self.color = color
        self.lineWidth = Self.snappedLineWidth(lineWidth)
        self.opacity = Self.clampedOpacity(opacity)
        self.textDecoration = textDecoration
        self.lineStyle = lineStyle
        self.isMeasure = isMeasure
        self.measureLabel = measureLabel
    }

    /// 是不是测量线（`.line` + isMeasure；其它形态一律不算）
    var isMeasureLine: Bool {
        if case .line = shape { return isMeasure }
        return false
    }

    /// 几何 / 标量是否可信（有限、非负尺寸、合理范围）：解码与编码前都校验，防止坏 JSON / NaN 流进渲染
    var isValid: Bool {
        guard lineWidth.isFinite, lineWidth >= Self.minLineWidth, lineWidth <= Self.maxLineWidth,
              opacity.isFinite,
              opacity >= Self.opacityRange.lowerBound, opacity <= Self.opacityRange.upperBound else {
            return false
        }
        if let measureLabel, !measureLabel.isValid { return false }
        if let rgb = color.usingColorSpace(.sRGB) {
            let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
            guard components.allSatisfy({ $0.isFinite }) else { return false }
        }
        return Self.isValid(shape: shape)
    }

    private static func isFinitePoint(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite
    }

    private static func isValidRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
            && rect.size.width >= 0 && rect.size.height >= 0
    }

    private static func isValid(shape: Shape) -> Bool {
        switch shape {
        case .rectangle(let rect):
            return isValidRect(rect)
        case .ellipse(let rect):
            return isValidRect(rect)
        case .arrow(let from, let to):
            return isFinitePoint(from) && isFinitePoint(to)
        case .line(let from, let to):
            return isFinitePoint(from) && isFinitePoint(to)
        case .brush(let points):
            return points.count <= Self.maxPointCount && points.allSatisfy(isFinitePoint)
        case .highlighter(let points):
            return points.count <= Self.maxPointCount && points.allSatisfy(isFinitePoint)
        case .text(let rect, _, _):
            return isValidRect(rect)
        case .step(let center, let number):
            return isFinitePoint(center) && number >= 1 && number <= Self.maxStepNumber
        case .redaction(let rect, _):
            return isValidRect(rect)
        }
    }

    /// 值相等：比较内容（形状 / 颜色 / 线宽 / 不透明度 / 文本装饰 / 线型 / 测量模式与标签位置），**不比较 id**。
    /// 这样历史栈的「前后相同则忽略」和单测里按内容比较都照常工作，身份另由 id 承担。
    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.shape == rhs.shape
            && lhs.lineWidth == rhs.lineWidth
            && colorsEqual(lhs.color, rhs.color)
            && lhs.opacity == rhs.opacity
            && lhs.textDecoration == rhs.textDecoration
            && lhs.lineStyle == rhs.lineStyle
            && lhs.isMeasure == rhs.isMeasure
            && lhs.measureLabel == rhs.measureLabel
    }

    /// 颜色按 sRGB 分量比较（`.white` 这类灰度色与 sRGB 白视为同色：
    /// 文档 JSON 往返会把颜色统一成 sRGB，比较不能因色彩空间不同误判不等）
    private static func colorsEqual(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
        let a = lhs.usingColorSpace(.sRGB)
        let b = rhs.usingColorSpace(.sRGB)
        guard let a, let b else { return lhs.isEqual(rhs) }
        return abs(a.redComponent - b.redComponent) < 0.0001
            && abs(a.greenComponent - b.greenComponent) < 0.0001
            && abs(a.blueComponent - b.blueComponent) < 0.0001
            && abs(a.alphaComponent - b.alphaComponent) < 0.0001
    }
}

// MARK: - Codable（可编辑截图文档持久化用）

extension Annotation: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, shape, color, lineWidth, opacity, textDecoration, lineStyle, isMeasure, measureLabel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(ID.self, forKey: .id) ?? ID()
        let shapeDTO = try container.decode(ShapeDTO.self, forKey: .shape)
        let shape = try shapeDTO.decodedShape()
        let color = try container.decode(ColorDTO.self, forKey: .color).nsColor
        let lineWidth = try container.decode(CGFloat.self, forKey: .lineWidth)
        guard lineWidth.isFinite, lineWidth >= Self.minLineWidth, lineWidth <= Self.maxLineWidth else {
            throw DecodingError.dataCorruptedError(forKey: .lineWidth, in: container,
                                                   debugDescription: "lineWidth must be finite and in 1...512")
        }
        let rawOpacity = try container.decodeIfPresent(CGFloat.self, forKey: .opacity) ?? 1
        guard rawOpacity.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: .opacity, in: container,
                                                   debugDescription: "opacity must be finite")
        }
        let opacity = Self.clampedOpacity(rawOpacity)
        let textDecoration = try container.decodeIfPresent(TextDecoration.self, forKey: .textDecoration) ?? .none
        let lineStyle = try container.decodeIfPresent(LineStyle.self, forKey: .lineStyle) ?? .plain
        // 老文档没有这两个字段 → 普通直线（isMeasure=false）+ 默认标签位置（nil）；
        // 类型不对的标签位置只丢这一个字段（回退默认位置），不让整条标注解码失败
        let isMeasure = try container.decodeIfPresent(Bool.self, forKey: .isMeasure) ?? false
        let measureLabel: MeasureLabelPlacement? =
            (try? container.decodeIfPresent(MeasureLabelPlacement.self, forKey: .measureLabel)) ?? nil
        guard Self.isValid(shape: shape) else {
            throw DecodingError.dataCorruptedError(forKey: .shape, in: container,
                                                   debugDescription: "invalid annotation geometry")
        }
        self.init(id: id, shape: shape, color: color, lineWidth: lineWidth,
                  opacity: opacity, textDecoration: textDecoration, lineStyle: lineStyle,
                  isMeasure: isMeasure, measureLabel: measureLabel ?? nil)
    }

    func encode(to encoder: Encoder) throws {
        guard isValid else {
            throw EncodingError.invalidValue(
                self, EncodingError.Context(codingPath: encoder.codingPath,
                                            debugDescription: "annotation geometry / scalar invalid")
            )
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(ShapeDTO(shape), forKey: .shape)
        try container.encode(ColorDTO(color), forKey: .color)
        try container.encode(lineWidth, forKey: .lineWidth)
        if opacity != 1 { try container.encode(opacity, forKey: .opacity) }
        if textDecoration != .none { try container.encode(textDecoration, forKey: .textDecoration) }
        if lineStyle != .plain { try container.encode(lineStyle, forKey: .lineStyle) }
        if isMeasure { try container.encode(isMeasure, forKey: .isMeasure) }
        if let measureLabel { try container.encode(measureLabel, forKey: .measureLabel) }
    }
}

/// 标注形态的稳定 JSON 表示（枚举带关联值不能直接跨版本持久化，用带 kind 的扁平结构）。
private struct ShapeDTO: Codable {
    enum Kind: String, Codable {
        case rectangle, ellipse, arrow, line, brush, highlighter, text, step, redaction, mosaic
    }

    var kind: Kind
    var rect: CGRect?
    var from: CGPoint?
    var to: CGPoint?
    var points: [CGPoint]?
    var text: String?
    var fontFamily: String?
    var center: CGPoint?
    var number: Int?
    var style: String?

    init(_ shape: Annotation.Shape) {
        switch shape {
        case .rectangle(let rect):
            kind = .rectangle; self.rect = rect
        case .ellipse(let rect):
            kind = .ellipse; self.rect = rect
        case .arrow(let from, let to):
            kind = .arrow; self.from = from; self.to = to
        case .line(let from, let to):
            kind = .line; self.from = from; self.to = to
        case .brush(let points):
            kind = .brush; self.points = points
        case .highlighter(let points):
            kind = .highlighter; self.points = points
        case .text(let rect, let text, let fontFamily):
            kind = .text; self.rect = rect; self.text = text; self.fontFamily = fontFamily
        case .step(let center, let number):
            kind = .step; self.center = center; self.number = number
        case .redaction(let rect, let style):
            kind = .redaction; self.rect = rect; self.style = style.rawValue
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        rect = try container.decodeIfPresent(CGRect.self, forKey: .rect)
        from = try container.decodeIfPresent(CGPoint.self, forKey: .from)
        to = try container.decodeIfPresent(CGPoint.self, forKey: .to)
        points = try container.decodeIfPresent([CGPoint].self, forKey: .points)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        fontFamily = try container.decodeIfPresent(String.self, forKey: .fontFamily)
        center = try container.decodeIfPresent(CGPoint.self, forKey: .center)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        style = try container.decodeIfPresent(String.self, forKey: .style)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, rect, from, to, points, text, fontFamily, center, number, style
    }

    /// 解码为标注形态；缺字段 / 数值非法抛 `DecodingError`（不崩）。
    func decodedShape() throws -> Annotation.Shape {
        func require<T>(_ value: T?, _ name: String) throws -> T {
            guard let value else {
                throw DecodingError.dataCorrupted(.init(codingPath: [],
                                                        debugDescription: "missing \(name) for \(kind.rawValue)"))
            }
            return value
        }
        func requirePoint(_ value: CGPoint?, _ name: String) throws -> CGPoint {
            let point = try require(value, name)
            guard point.x.isFinite, point.y.isFinite else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "non-finite \(name)"))
            }
            return point
        }
        func requirePoints(_ value: [CGPoint]?, _ name: String) throws -> [CGPoint] {
            let points = try require(value, name)
            guard points.count <= Annotation.maxPointCount,
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid \(name)"))
            }
            return points
        }
        func requireRect(_ value: CGRect?, _ name: String) throws -> CGRect {
            let rect = try require(value, name)
            guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.width.isFinite, rect.size.height.isFinite,
                  rect.size.width >= 0, rect.size.height >= 0 else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid \(name)"))
            }
            return rect
        }
        switch kind {
        case .rectangle:
            return .rectangle(try requireRect(rect, "rect"))
        case .ellipse:
            return .ellipse(rect: try requireRect(rect, "rect"))
        case .arrow:
            return .arrow(from: try requirePoint(from, "from"), to: try requirePoint(to, "to"))
        case .line:
            return .line(from: try requirePoint(from, "from"), to: try requirePoint(to, "to"))
        case .brush:
            return .brush(points: try requirePoints(points, "points"))
        case .highlighter:
            return .highlighter(points: try requirePoints(points, "points"))
        case .text:
            return .text(rect: try requireRect(rect, "rect"),
                         text: try require(text, "text"),
                         fontFamily: try require(fontFamily, "fontFamily"))
        case .step:
            let center = try requirePoint(self.center, "center")
            let number = try require(self.number, "number")
            guard number >= 1, number <= Annotation.maxStepNumber else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid step number"))
            }
            return .step(center: center, number: number)
        case .redaction:
            let rect = try requireRect(rect, "rect")
            let redactionStyle = RedactionStyle(rawValue: try require(style, "style")) ?? .mosaic
            return .redaction(rect: rect, style: redactionStyle)
        case .mosaic:
            // 兼容旧文档（马赛克独立形态）→ 隐私打码 .mosaic
            return .redaction(rect: try requireRect(rect, "rect"), style: .mosaic)
        }
    }
}

// MARK: - 几何映射（合成画布换坐标系：跨屏拼图 / 多窗口合成）

extension Annotation {
    /// 几何按仿射变换映射到另一坐标系（框 / 点 / 折线点 / 文本与马赛克框 / 序号中心）。
    /// 颜色、稳定 id、`lineWidth`（线宽 / 字号 / 格子大小）、文字内容、字体家族、序号都保持不变：
    /// 画布点坐标与标注原视图点坐标是同一“点”尺度（跨屏 1x+2x 归一 / 多窗口平铺只改位置与点映射，
    /// 导出时由输出 CTM 统一换算到画布像素），所以线宽等不能跟着坐标变换再缩一遍。
    func mapped(by transform: CGAffineTransform) -> Annotation {
        let newShape: Shape
        switch shape {
        case .rectangle(let rect):
            newShape = .rectangle(Self.mapRect(rect, by: transform))
        case .ellipse(let rect):
            newShape = .ellipse(rect: Self.mapRect(rect, by: transform))
        case .arrow(let from, let to):
            newShape = .arrow(from: from.applying(transform), to: to.applying(transform))
        case .line(let from, let to):
            newShape = .line(from: from.applying(transform), to: to.applying(transform))
        case .brush(let points):
            newShape = .brush(points: points.map { $0.applying(transform) })
        case .highlighter(let points):
            newShape = .highlighter(points: points.map { $0.applying(transform) })
        case .text(let rect, let text, let fontFamily):
            newShape = .text(rect: Self.mapRect(rect, by: transform), text: text, fontFamily: fontFamily)
        case .step(let center, let number):
            newShape = .step(center: center.applying(transform), number: number)
        case .redaction(let rect, let style):
            newShape = .redaction(rect: Self.mapRect(rect, by: transform), style: style)
        }
        return Annotation(id: id, shape: newShape, color: color, lineWidth: lineWidth,
                          opacity: opacity, textDecoration: textDecoration, lineStyle: lineStyle,
                          isMeasure: isMeasure, measureLabel: measureLabel)
    }

    /// 矩形四角映射后的外接矩形（只用于平移 / 均匀缩放；翻转也能得到正宽高）
    private static func mapRect(_ rect: CGRect, by transform: CGAffineTransform) -> CGRect {
        let p1 = CGPoint(x: rect.minX, y: rect.minY).applying(transform)
        let p2 = CGPoint(x: rect.maxX, y: rect.minY).applying(transform)
        let p3 = CGPoint(x: rect.minX, y: rect.maxY).applying(transform)
        let p4 = CGPoint(x: rect.maxX, y: rect.maxY).applying(transform)
        let minX = min(min(p1.x, p2.x), min(p3.x, p4.x))
        let maxX = max(max(p1.x, p2.x), max(p3.x, p4.x))
        let minY = min(min(p1.y, p2.y), min(p3.y, p4.y))
        let maxY = max(max(p1.y, p2.y), max(p3.y, p4.y))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// NSColor 的 sRGB 四分量表示（不依赖 NSKeyedArchiver，JSON 可读、跨版本稳定）。
private struct ColorDTO: Codable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        r = Double(rgb.redComponent)
        g = Double(rgb.greenComponent)
        b = Double(rgb.blueComponent)
        a = Double(rgb.alphaComponent)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        r = try c.decode(Double.self, forKey: .r)
        g = try c.decode(Double.self, forKey: .g)
        b = try c.decode(Double.self, forKey: .b)
        a = try c.decode(Double.self, forKey: .a)
        guard [r, g, b, a].allSatisfy(\.isFinite) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "non-finite color component"))
        }
    }

    private enum CodingKeys: String, CodingKey { case r, g, b, a }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(min(max(r, 0), 1)),
                green: CGFloat(min(max(g, 0), 1)),
                blue: CGFloat(min(max(b, 0), 1)),
                alpha: CGFloat(min(max(a, 0), 1)))
    }
}

