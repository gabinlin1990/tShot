import Cocoa

/// 水印类型：文字 / 图片
enum WatermarkKind: String, CaseIterable, Codable, Equatable {
    case text
    case image

    /// 分段控件 / 无障碍用的本地化名称
    var displayName: String {
        switch self {
        case .text: return L10n.t("文字", "Text")
        case .image: return L10n.t("图片", "Image")
        }
    }
}

/// 单条水印的九宫格锚点（顺序 = 面板里 3×3 网格从左到右、从上到下）
enum WatermarkAnchor: String, CaseIterable, Codable, Equatable {
    case topLeft, topCenter, topRight
    case middleLeft, center, middleRight
    case bottomLeft, bottomCenter, bottomRight

    /// 锚点在画布里的归一化位置（0 = 左 / 下，0.5 = 中，1 = 右 / 上）
    var unitPoint: CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 1)
        case .topCenter: return CGPoint(x: 0.5, y: 1)
        case .topRight: return CGPoint(x: 1, y: 1)
        case .middleLeft: return CGPoint(x: 0, y: 0.5)
        case .center: return CGPoint(x: 0.5, y: 0.5)
        case .middleRight: return CGPoint(x: 1, y: 0.5)
        case .bottomLeft: return CGPoint(x: 0, y: 0)
        case .bottomCenter: return CGPoint(x: 0.5, y: 0)
        case .bottomRight: return CGPoint(x: 1, y: 0)
        }
    }

    var displayName: String {
        switch self {
        case .topLeft: return L10n.t("左上", "Top Left")
        case .topCenter: return L10n.t("上中", "Top Center")
        case .topRight: return L10n.t("右上", "Top Right")
        case .middleLeft: return L10n.t("左中", "Middle Left")
        case .center: return L10n.t("居中", "Center")
        case .middleRight: return L10n.t("右中", "Middle Right")
        case .bottomLeft: return L10n.t("左下", "Bottom Left")
        case .bottomCenter: return L10n.t("下中", "Bottom Center")
        case .bottomRight: return L10n.t("右下", "Bottom Right")
        }
    }
}

/// 水印排布方式
enum WatermarkPlacement: Equatable {
    /// 平铺：
    /// - `horizontalSpacing` / `verticalSpacing` = 相邻两项之间的**空隙**，单位是图片短边的百分比；
    /// - `staggered` = 相邻行整体横向错开半个水平步长（= 半个项宽 + 半个水平间距），形成砖缝式排布。
    case tile(horizontalSpacing: CGFloat, verticalSpacing: CGFloat, staggered: Bool)
    /// 单条：
    /// - `anchor` = 九宫格锚点（项完整落在画布内：锚点取「画布内缩半个项尺寸」的矩形）；
    /// - `offsetX` / `offsetY` = 额外偏移，单位是图片短边的百分比，X 向右为正、Y **向上**为正。
    case single(anchor: WatermarkAnchor, offsetX: CGFloat, offsetY: CGFloat)

    var displayName: String {
        switch self {
        case .tile: return L10n.t("平铺", "Tile")
        case .single: return L10n.t("单条", "Single")
        }
    }

    var isTile: Bool {
        if case .tile = self { return true }
        return false
    }
}

/// 水印配置（值类型）：跟着「这张图」的文档走（`AnnotationDocument.watermark` / `CaptureDocument.watermark`）。
/// 存进文档的是完整配置，只有图片水印另存 `assetID` 引用资产库里的图片（不存位图）。
struct Watermark: Equatable {
    var kind: WatermarkKind
    /// 文字水印内容（支持 `{date}` → yyyy-MM-dd、`{time}` → HH:mm 两个占位符）
    var text: String
    /// 图片水印引用的资产 id（内容哈希；见 `WatermarkAssetStore`）
    var assetID: String
    /// 文字水印字体家族（系统字体族名，找不到回退系统字体）
    var fontFamily: String
    /// 尺寸（图片**短边**百分比）：文字 = 字号，图片 = 图片宽度
    var sizePercent: CGFloat
    /// 文字颜色（图片水印忽略）
    var color: NSColor
    /// 文字描边开关（描边色自动取与文字色相反的一侧，线宽随字号）
    var stroke: Bool
    /// 整体不透明度（0.05–0.5，默认 0.12）
    var opacity: CGFloat
    /// 旋转角度（度，y 向上坐标系里逆时针为正），-90…90，默认 -30
    var angle: CGFloat
    /// 平铺 / 单条
    var placement: WatermarkPlacement

    // MARK: - 常量与夹取

    static let minOpacity: CGFloat = 0.05
    static let maxOpacity: CGFloat = 0.5
    static let defaultOpacity: CGFloat = 0.12
    static let opacityRange: ClosedRange<CGFloat> = minOpacity...maxOpacity
    /// 透明度滑块档位（5%–50%，步进 5%）
    static let opacityPercentRange: ClosedRange<Int> = 5...50

    static let defaultTextSizePercent: CGFloat = 4
    static let textSizeRange: ClosedRange<CGFloat> = 1...20
    static let defaultImageSizePercent: CGFloat = 20
    static let imageSizeRange: ClosedRange<CGFloat> = 2...80

    static let defaultAngle: CGFloat = -30
    static let angleRange: ClosedRange<CGFloat> = -90...90

    static let defaultSpacingPercent: CGFloat = 10
    static let spacingRange: ClosedRange<CGFloat> = 0...100
    static let defaultOffsetPercent: CGFloat = 0
    static let offsetRange: ClosedRange<CGFloat> = -50...50

    /// 文字描边宽度（字号百分比，随字号一起缩放）
    static let strokeWidthPercent: CGFloat = 5
    /// 平铺最多画多少项（防极端参数把一次重绘拖死）
    static let maxTileCount = 2000

    /// 默认字体家族（跟随系统语言；和文本标注一致）
    static var defaultFontFamily: String { ToolStyleStore.defaultFontFamily }

    /// 默认文字（占位符在渲染时才替换）
    static var defaultText: String { L10n.t("仅限内部使用", "Internal Use Only") }

    /// 文字水印的默认配置（新开「为当前图片加水印」开关时用这一套 / 上次用过的配置）
    static var `default`: Watermark {
        Watermark(kind: .text,
                  text: defaultText,
                  assetID: "",
                  fontFamily: defaultFontFamily,
                  sizePercent: defaultTextSizePercent,
                  color: .white,
                  stroke: true,
                  opacity: defaultOpacity,
                  angle: defaultAngle,
                  placement: .tile(horizontalSpacing: defaultSpacingPercent,
                                   verticalSpacing: defaultSpacingPercent,
                                   staggered: false))
    }

    /// 图片水印的默认配置（还没选图片时 assetID 为空 → 渲染时直接跳过）
    static var defaultImage: Watermark {
        var watermark = Watermark.default
        watermark.kind = .image
        watermark.sizePercent = defaultImageSizePercent
        return watermark
    }

    init(kind: WatermarkKind = .text,
         text: String = Watermark.defaultText,
         assetID: String = "",
         fontFamily: String = Watermark.defaultFontFamily,
         sizePercent: CGFloat = Watermark.defaultTextSizePercent,
         color: NSColor = .white,
         stroke: Bool = true,
         opacity: CGFloat = Watermark.defaultOpacity,
         angle: CGFloat = Watermark.defaultAngle,
         placement: WatermarkPlacement = .tile(horizontalSpacing: Watermark.defaultSpacingPercent,
                                               verticalSpacing: Watermark.defaultSpacingPercent,
                                               staggered: false)) {
        self.kind = kind
        self.text = text
        self.assetID = assetID
        self.fontFamily = fontFamily
        self.sizePercent = Watermark.clampedSizePercent(sizePercent, kind: kind)
        self.color = color
        self.stroke = stroke
        self.opacity = Watermark.clampedOpacity(opacity)
        self.angle = Watermark.clampedAngle(angle)
        self.placement = placement
    }

    // MARK: - 夹取函数（损坏数据一律回退默认值）

    /// 不透明度夹到 0.05–0.5（非有限值 / 缺省回退默认 0.12）
    static func clampedOpacity(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultOpacity }
        return min(max(value, minOpacity), maxOpacity)
    }

    /// 尺寸百分比按类型夹到各自范围（非有限值回退该类型默认值）
    static func clampedSizePercent(_ value: CGFloat, kind: WatermarkKind) -> CGFloat {
        let range = kind == .text ? textSizeRange : imageSizeRange
        guard value.isFinite else { return kind == .text ? defaultTextSizePercent : defaultImageSizePercent }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// 角度夹到 -90…90（非有限值回退默认 -30）
    static func clampedAngle(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultAngle }
        return min(max(value, angleRange.lowerBound), angleRange.upperBound)
    }

    /// 间距（短边百分比）夹到 0–100（非有限值回退默认 10）
    static func clampedSpacing(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultSpacingPercent }
        return min(max(value, spacingRange.lowerBound), spacingRange.upperBound)
    }

    /// 单条偏移（短边百分比）夹到 -50…50（非有限值回退 0）
    static func clampedOffset(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultOffsetPercent }
        return min(max(value, offsetRange.lowerBound), offsetRange.upperBound)
    }

    /// 不透明度 → 整数百分比（0.12 → 12）
    static func opacityPercent(_ value: CGFloat) -> Int {
        Int((clampedOpacity(value) * 100).rounded())
    }

    /// 描边色：亮字配深描边、暗字配浅描边（保证任何底色上都有对比）
    static func strokeColor(for color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .black }
        let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return luminance > 0.62 ? .black : .white
    }

    /// 有没有可画的内容（文字非空 / 图片有资产 id）
    var hasContent: Bool {
        switch kind {
        case .text: return !text.isEmpty
        case .image: return !assetID.isEmpty
        }
    }

    // MARK: - 值相等（颜色按 sRGB 分量比较，容差同 Annotation）

    static func == (lhs: Watermark, rhs: Watermark) -> Bool {
        lhs.kind == rhs.kind
            && lhs.text == rhs.text
            && lhs.assetID == rhs.assetID
            && lhs.fontFamily == rhs.fontFamily
            && abs(lhs.sizePercent - rhs.sizePercent) < 0.0001
            && colorsEqual(lhs.color, rhs.color)
            && lhs.stroke == rhs.stroke
            && abs(lhs.opacity - rhs.opacity) < 0.0001
            && abs(lhs.angle - rhs.angle) < 0.0001
            && lhs.placement == rhs.placement
    }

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

// MARK: - Codable（宽容解码：缺字段 / 类型不对 / 越界一律回退默认值，不让坏数据毁掉整份文档）

extension Watermark: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, text, assetID, fontFamily, sizePercent, color, stroke, opacity, angle, placement
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Watermark.default
        let kind = (try? container.decode(WatermarkKind.self, forKey: .kind)) ?? fallback.kind
        self.kind = kind
        text = (try? container.decode(String.self, forKey: .text)) ?? fallback.text
        assetID = (try? container.decode(String.self, forKey: .assetID)) ?? ""
        fontFamily = (try? container.decode(String.self, forKey: .fontFamily)) ?? fallback.fontFamily
        let rawSize = (try? container.decode(CGFloat.self, forKey: .sizePercent))
            ?? (kind == .text ? Watermark.defaultTextSizePercent : Watermark.defaultImageSizePercent)
        sizePercent = Watermark.clampedSizePercent(rawSize, kind: kind)
        color = (try? container.decode(WatermarkColorDTO.self, forKey: .color))?.nsColor ?? fallback.color
        stroke = (try? container.decode(Bool.self, forKey: .stroke)) ?? fallback.stroke
        opacity = Watermark.clampedOpacity((try? container.decode(CGFloat.self, forKey: .opacity)) ?? fallback.opacity)
        angle = Watermark.clampedAngle((try? container.decode(CGFloat.self, forKey: .angle)) ?? fallback.angle)
        placement = (try? container.decode(WatermarkPlacement.self, forKey: .placement)) ?? fallback.placement
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(text, forKey: .text)
        try container.encode(assetID, forKey: .assetID)
        try container.encode(fontFamily, forKey: .fontFamily)
        try container.encode(Watermark.clampedSizePercent(sizePercent, kind: kind), forKey: .sizePercent)
        try container.encode(WatermarkColorDTO(color), forKey: .color)
        try container.encode(stroke, forKey: .stroke)
        try container.encode(Watermark.clampedOpacity(opacity), forKey: .opacity)
        try container.encode(Watermark.clampedAngle(angle), forKey: .angle)
        try container.encode(placement, forKey: .placement)
    }
}

extension WatermarkPlacement: Codable {
    private enum CodingKeys: String, CodingKey {
        case mode, horizontalSpacing, verticalSpacing, staggered, anchor, offsetX, offsetY
    }

    private enum Mode: String, Codable {
        case tile, single
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = (try? container.decode(Mode.self, forKey: .mode)) ?? .tile
        switch mode {
        case .single:
            let anchor = (try? container.decode(WatermarkAnchor.self, forKey: .anchor)) ?? .bottomRight
            let offsetX = Watermark.clampedOffset((try? container.decode(CGFloat.self, forKey: .offsetX)) ?? 0)
            let offsetY = Watermark.clampedOffset((try? container.decode(CGFloat.self, forKey: .offsetY)) ?? 0)
            self = .single(anchor: anchor, offsetX: offsetX, offsetY: offsetY)
        case .tile:
            let horizontal = Watermark.clampedSpacing(
                (try? container.decode(CGFloat.self, forKey: .horizontalSpacing)) ?? Watermark.defaultSpacingPercent)
            let vertical = Watermark.clampedSpacing(
                (try? container.decode(CGFloat.self, forKey: .verticalSpacing)) ?? Watermark.defaultSpacingPercent)
            let staggered = (try? container.decode(Bool.self, forKey: .staggered)) ?? false
            self = .tile(horizontalSpacing: horizontal, verticalSpacing: vertical, staggered: staggered)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .tile(let horizontalSpacing, let verticalSpacing, let staggered):
            try container.encode(Mode.tile, forKey: .mode)
            try container.encode(Watermark.clampedSpacing(horizontalSpacing), forKey: .horizontalSpacing)
            try container.encode(Watermark.clampedSpacing(verticalSpacing), forKey: .verticalSpacing)
            try container.encode(staggered, forKey: .staggered)
        case .single(let anchor, let offsetX, let offsetY):
            try container.encode(Mode.single, forKey: .mode)
            try container.encode(anchor, forKey: .anchor)
            try container.encode(Watermark.clampedOffset(offsetX), forKey: .offsetX)
            try container.encode(Watermark.clampedOffset(offsetY), forKey: .offsetY)
        }
    }
}

/// NSColor 的 sRGB 四分量（JSON 可读、跨版本稳定；与 `Annotation` 的 ColorDTO 同一口径）
private struct WatermarkColorDTO: Codable {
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
        let container = try decoder.container(keyedBy: CodingKeys.self)
        r = try container.decode(Double.self, forKey: .r)
        g = try container.decode(Double.self, forKey: .g)
        b = try container.decode(Double.self, forKey: .b)
        a = try container.decode(Double.self, forKey: .a)
        guard [r, g, b, a].allSatisfy({ $0.isFinite }) else {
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
