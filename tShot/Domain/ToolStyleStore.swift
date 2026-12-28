import Cocoa

/// 一种标注工具自己的属性（各工具独立，不共用）。
/// lineWidth 的含义随工具：方框/椭圆/箭头/直线/画笔 = 线宽；文本 = 字号；打码 = 格子大小 / 模糊半径；橡皮擦 = 橡皮直径。
struct ToolStyle: Equatable {
    var color: NSColor
    var lineWidth: CGFloat
    /// 新标注默认不透明度（0.2–1；打码工具固定 1）
    var opacity: CGFloat = 1
    /// 文本工具默认装饰（背景 / 边框 / 阴影；其它工具忽略）
    var textDecoration: TextDecoration = .none
    /// 箭头 / 直线默认样式（线型 + 箭头端数；其它工具忽略）
    var lineStyle: LineStyle = .plain
    /// 直线工具的「直线 / 测量」模式（true = 拖出来就是测量线；**模式不是样式**，跟线型互不干扰；其它工具忽略）
    var isMeasure: Bool = false
}

/// 每种工具各自的属性 + 文本字体家族 + 「上次用的工具」。
/// 纯状态：不碰标注数组、不碰视图；SelectionView 只做「改选中标注 + 调这里」的编排。
struct ToolStyleStore: Equatable {
    static let defaultColor = NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    static let minLineWidth: CGFloat = 1
    static let maxLineWidth: CGFloat = 20
    /// 默认文本字体家族：按系统语言挑对应的中文字体（中文→苹方，日文→Hiragino Sans，韩文→Apple SD Gothic Neo，其它→系统字体）
    static let defaultFontFamily: String = systemDefaultFontFamily()

    /// 按首选语言列表挑默认字体（单测可注入；中文简繁分开）
    static func systemDefaultFontFamily(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let lang = (preferredLanguages.first ?? "en").lowercased()
        if lang.hasPrefix("zh") {
            let isTraditional = lang.contains("hant") || lang.contains("tw") || lang.contains("hk") || lang.contains("mo")
            return isTraditional ? "PingFang TC" : "PingFang SC"
        }
        if lang.hasPrefix("ja") { return "Hiragino Sans" }
        if lang.hasPrefix("ko") { return "Apple SD Gothic Neo" }
        if let system = NSFont.systemFont(ofSize: 24).familyName, !system.hasPrefix(".") { return system }
        return "Helvetica Neue"
    }

    static let defaultStyles: [AnnotationTool: ToolStyle] = [
        .rectangle: ToolStyle(color: defaultColor, lineWidth: 4),
        .ellipse: ToolStyle(color: defaultColor, lineWidth: 4),
        .arrow: ToolStyle(color: defaultColor, lineWidth: 4),
        .line: ToolStyle(color: defaultColor, lineWidth: 4),
        .brush: ToolStyle(color: defaultColor, lineWidth: 6),
        .highlighter: ToolStyle(color: NSColor(srgbRed: 1.0, green: 0.86, blue: 0.12, alpha: 1), lineWidth: 16),
        .text: ToolStyle(color: defaultColor, lineWidth: 24),
        .step: ToolStyle(color: defaultColor, lineWidth: 32),
        .mosaic: ToolStyle(color: .white, lineWidth: 12),
        .eraser: ToolStyle(color: defaultColor, lineWidth: 24)
    ]

    private(set) var styles: [AnnotationTool: ToolStyle]
    private(set) var textFontFamily: String
    /// 上次用的工具（属性区粘性展开但无工具无选中时，显示/编辑它那套属性）
    private(set) var lastTool: AnnotationTool
    /// 打码工具当前选的样式（马赛克 / 高斯模糊 / 纯色色块），持久化到样式快照
    private(set) var redactionStyle: RedactionStyle
    /// 一个颜色的使用记录（色盘常用色排行用）
    struct ColorUsage: Equatable {
        var color: NSColor
        /// 总使用次数（「常用优先」主排序键；超出时间窗口后仍保留）
        var totalCount: Int
        /// 最近一次使用时间
        var lastUsedAt: Date
        /// 近 `maxUsageWindowDays` 天内的使用时间点（「近期趋势」窗口次数由它现算）
        var useTimestamps: [Date]
    }

    /// 色盘底部最多显示几个常用色
    static let maxRecentColors = 6
    /// 内部最多跟踪几条颜色使用记录（超出按 LRU 淘汰最久没用的）
    static let maxTrackedColors = 16
    /// 使用时间戳最多保留多少天（= 最大统计窗口 90 天）
    static let maxUsageWindowDays = 90
    /// 单个颜色最多留多少个时间戳（防止异常高频把快照撑大）
    static let maxUseTimestampsPerColor = 400

    /// 颜色使用记录（最新在前无关，按插入/首次使用顺序存；排行时现排）
    private(set) var colorUsages: [ColorUsage]
    /// 每种工具上一次的颜色（内存态）：点当前色点再点一次 → 换回上一色
    private(set) var previousColors: [AnnotationTool: NSColor]

    init(styles: [AnnotationTool: ToolStyle] = ToolStyleStore.defaultStyles,
         textFontFamily: String = ToolStyleStore.defaultFontFamily,
         lastTool: AnnotationTool = .rectangle,
         redactionStyle: RedactionStyle = .mosaic,
         colorUsages: [ColorUsage] = [],
         previousColors: [AnnotationTool: NSColor] = [:]) {
        self.styles = styles
        self.textFontFamily = textFontFamily
        self.lastTool = lastTool
        self.redactionStyle = redactionStyle
        self.colorUsages = Self.normalizedColorUsages(colorUsages)
        self.previousColors = previousColors
    }

    /// 纯默认值（不读持久化）。显式无参 init 让 `ToolStyleStore()` 永远落到这里，
    /// 不会被带全部默认参数的 `init(persistingTo:key:)` 抢占。
    init() {
        self.init(styles: ToolStyleStore.defaultStyles,
                  textFontFamily: ToolStyleStore.defaultFontFamily,
                  lastTool: .rectangle,
                  redactionStyle: .mosaic)
    }

    // MARK: - 纯规则

    /// 颜色比较：统一转 sRGB 后按分量容差比；转换失败退回 isEqual
    static func colorsEqual(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
        guard let a = lhs.usingColorSpace(.sRGB), let b = rhs.usingColorSpace(.sRGB) else {
            return lhs.isEqual(rhs)
        }
        return abs(a.redComponent - b.redComponent) < 0.0005
            && abs(a.greenComponent - b.greenComponent) < 0.0005
            && abs(a.blueComponent - b.blueComponent) < 0.0005
            && abs(a.alphaComponent - b.alphaComponent) < 0.0005
    }

    /// 规整颜色使用记录：丢弃非正次数、同色合并（次数相加、时间戳合并排序、最近使用取较新）、
    /// 时间戳限制 / 去重、按最近使用时间保留最多 `maxTrackedColors` 条；输入顺序作为打平时的稳定兜底。
    static func normalizedColorUsages(_ usages: [ColorUsage]) -> [ColorUsage] {
        var result: [ColorUsage] = []
        for usage in usages where usage.totalCount > 0 {
            var copy = usage
            copy.color = usage.color.usingColorSpace(.sRGB) ?? usage.color
            copy.useTimestamps = usage.useTimestamps
                .filter { $0.timeIntervalSince1970.isFinite }
                .sorted()
            if copy.useTimestamps.count > maxUseTimestampsPerColor {
                copy.useTimestamps.removeFirst(copy.useTimestamps.count - maxUseTimestampsPerColor)
            }
            if let index = result.firstIndex(where: { colorsEqual($0.color, copy.color) }) {
                result[index].totalCount += copy.totalCount
                result[index].lastUsedAt = max(result[index].lastUsedAt, copy.lastUsedAt)
                result[index].useTimestamps = Array((result[index].useTimestamps + copy.useTimestamps).sorted().suffix(maxUseTimestampsPerColor))
            } else {
                result.append(copy)
            }
        }
        if result.count > maxTrackedColors {
            let keep = result.enumerated().sorted { lhs, rhs in
                if lhs.element.lastUsedAt != rhs.element.lastUsedAt {
                    return lhs.element.lastUsedAt > rhs.element.lastUsedAt
                }
                return lhs.offset < rhs.offset
            }.prefix(maxTrackedColors)
            let keepOffsets = Set(keep.map(\.offset))
            result = result.enumerated().compactMap { keepOffsets.contains($0.offset) ? $0.element : nil }
        }
        return result
    }

    /// 旧快照的 `recentColors`（最新在前）迁移成使用记录：每条 count = 1、保留原顺序
    /// （时间戳用一个固定递减基准，不依赖当前时钟；窗口次数为 0，三张排序下先后顺序都按原顺序）。
    static func migratedColorUsages(fromRecentColors colors: [NSColor]) -> [ColorUsage] {
        let normalized = colors.enumerated().compactMap { index, color -> ColorUsage? in
            let srgb = color.usingColorSpace(.sRGB) ?? color
            let stamp = Date(timeIntervalSince1970: Double(colors.count - index))
            return ColorUsage(color: srgb, totalCount: 1, lastUsedAt: stamp, useTimestamps: [])
        }
        return normalizedColorUsages(normalized)
    }

    /// 该工具滑块的取值范围：方框/椭圆/箭头/直线/画笔 1–20（线宽），文本 8–72（字号），打码 4–40（格子大小 / 模糊半径），橡皮 8–48（直径）
    static func sliderRange(for tool: AnnotationTool) -> ClosedRange<CGFloat> {
        switch tool {
        case .text: return 8...72
        case .mosaic: return 4...40
        case .highlighter: return 6...36
        case .step: return 16...72
        case .eraser: return 8...48
        default: return minLineWidth...maxLineWidth
        }
    }

    /// 标注形态 → 所属工具
    static func kind(of shape: Annotation.Shape) -> AnnotationTool {
        switch shape {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .brush: return .brush
        case .highlighter: return .highlighter
        case .text: return .text
        case .step: return .step
        case .redaction: return .mosaic
        }
    }

    // MARK: - 读

    /// 某工具当前的属性（没有记录则回退默认）
    func style(for tool: AnnotationTool) -> ToolStyle {
        styles[tool] ?? ToolStyle(color: Self.defaultColor, lineWidth: 4)
    }

    /// 属性区展示/编辑哪套属性：选中标注的类型优先，其次激活的工具，都没有就回退到「上次用的工具」
    func styleKind(selectedKind: AnnotationTool?, activeTool: AnnotationTool?) -> AnnotationTool {
        if let selectedKind { return selectedKind }
        if let activeTool { return activeTool }
        return lastTool
    }

    // MARK: - 写

    /// 记一次「使用了某工具」（点工具按钮 / 开始画）
    mutating func noteUsed(_ tool: AnnotationTool) {
        lastTool = tool
    }

    /// 换文本字体家族
    mutating func setTextFontFamily(_ family: String) {
        textFontFamily = family
    }

    /// 换打码样式（马赛克 / 高斯模糊 / 纯色色块）
    mutating func setRedactionStyle(_ style: RedactionStyle) {
        redactionStyle = style
    }

    /// 改某工具默认不透明度：夹到 0.2–1，返回夹完的值
    @discardableResult
    mutating func setOpacity(_ opacity: CGFloat, for tool: AnnotationTool) -> CGFloat {
        let clamped = Annotation.clampedOpacity(opacity)
        var style = style(for: tool)
        style.opacity = clamped
        styles[tool] = style
        return clamped
    }

    /// 改文本工具默认装饰（背景 / 边框 / 阴影）
    mutating func setTextDecoration(_ decoration: TextDecoration, for tool: AnnotationTool = .text) {
        var style = style(for: tool)
        style.textDecoration = decoration
        styles[tool] = style
    }

    /// 改箭头 / 直线线型（实线 / 虚线 / 点线）
    mutating func setLineDash(_ dash: LineDashStyle, for tool: AnnotationTool) {
        var style = style(for: tool)
        style.lineStyle.dash = dash
        styles[tool] = style
    }

    /// 改箭头端数（单向 / 双向）
    mutating func setArrowHead(_ arrowHead: ArrowHeadStyle, for tool: AnnotationTool) {
        var style = style(for: tool)
        style.lineStyle.arrowHead = arrowHead
        styles[tool] = style
    }

    /// 改直线工具的「直线 / 测量」默认模式（下次用直线工具拖出来就是测量线）
    mutating func setMeasure(_ isMeasure: Bool, for tool: AnnotationTool = .line) {
        var style = style(for: tool)
        style.isMeasure = isMeasure
        styles[tool] = style
    }

    /// 把选中/刚画的标注的属性记为该类型的当前属性（并记下「上次用的工具」）
    mutating func adopt(_ annotation: Annotation) {
        let kind = Self.kind(of: annotation.shape)
        lastTool = kind
        styles[kind] = ToolStyle(color: annotation.color, lineWidth: annotation.lineWidth,
                                 opacity: kind == .mosaic ? 1 : Annotation.clampedOpacity(annotation.opacity),
                                 textDecoration: annotation.textDecoration,
                                 lineStyle: annotation.lineStyle,
                                 isMeasure: kind == .line ? annotation.isMeasure : false)
        if case .text(_, _, let family) = annotation.shape {
            textFontFamily = family
        }
        if case .redaction(_, let style) = annotation.shape {
            redactionStyle = style
        }
    }

    /// 改某工具的颜色（默认把旧色记为「上一色」；色盘连续拖动传 recordingPrevious: false）
    mutating func setColor(_ color: NSColor, for tool: AnnotationTool, recordingPrevious: Bool = true) {
        var style = style(for: tool)
        if recordingPrevious, !Self.colorsEqual(style.color, color) {
            previousColors[tool] = style.color
        }
        style.color = color
        styles[tool] = style
    }

    /// 记一次颜色使用（色盘调完松手时调用）：对应颜色总次数 +1、写时间戳、按 LRU 控制跟踪条数
    mutating func recordColorUse(_ color: NSColor, at now: Date = Date()) {
        let normalized = color.usingColorSpace(.sRGB) ?? color
        let horizon = now.addingTimeInterval(-Double(Self.maxUsageWindowDays) * 86400)
        var list = colorUsages.map { usage -> ColorUsage in
            var copy = usage
            copy.useTimestamps = copy.useTimestamps.filter { $0 >= horizon }
            return copy
        }
        if let index = list.firstIndex(where: { Self.colorsEqual($0.color, normalized) }) {
            list[index].totalCount += 1
            list[index].lastUsedAt = max(list[index].lastUsedAt, now)
            list[index].useTimestamps.append(now)
            if list[index].useTimestamps.count > Self.maxUseTimestampsPerColor {
                list[index].useTimestamps.removeFirst(list[index].useTimestamps.count - Self.maxUseTimestampsPerColor)
            }
        } else {
            list.append(ColorUsage(color: normalized, totalCount: 1, lastUsedAt: now, useTimestamps: [now]))
        }
        // 超出跟踪容量 → 按 LRU 淘汰最久没用的（最近使用时间最早的）
        if list.count > Self.maxTrackedColors {
            let overflow = list.count - Self.maxTrackedColors
            let evictOrder = list.indices.sorted { lhs, rhs in
                if list[lhs].lastUsedAt != list[rhs].lastUsedAt {
                    return list[lhs].lastUsedAt < list[rhs].lastUsedAt
                }
                return lhs < rhs
            }
            let evicted = Set(evictOrder.prefix(overflow))
            list = list.enumerated().compactMap { evicted.contains($0.offset) ? nil : $0.element }
        }
        colorUsages = list
    }

    /// 按排序偏好排出色盘底部要显示的常用色（最多 `maxRecentColors` 个）
    /// - frequent：总次数降序 → 最近使用降序
    /// - recent：最近使用降序 → 总次数降序
    /// - trend：窗口内次数降序 → 总次数降序 → 最近使用降序
    /// 打平再按记录插入顺序（稳定，不抖）。`now` 可注入，便于单测窗口边界。
    func rankedRecentColors(now: Date = Date(),
                            preferences: ColorRankingPreferences = .default) -> [NSColor] {
        let windowStart = now.addingTimeInterval(-Double(preferences.trendWindowDays) * 86400)
        let entries: [(usage: ColorUsage, index: Int, windowCount: Int)] = colorUsages.enumerated().map { index, usage in
            let windowCount = usage.useTimestamps.reduce(0) { count, stamp in
                count + ((stamp >= windowStart && stamp <= now) ? 1 : 0)
            }
            return (usage, index, windowCount)
        }
        let sorted: [(usage: ColorUsage, index: Int, windowCount: Int)]
        switch preferences.mode {
        case .frequent:
            sorted = entries.sorted { lhs, rhs in
                if lhs.usage.totalCount != rhs.usage.totalCount { return lhs.usage.totalCount > rhs.usage.totalCount }
                if lhs.usage.lastUsedAt != rhs.usage.lastUsedAt { return lhs.usage.lastUsedAt > rhs.usage.lastUsedAt }
                return lhs.index < rhs.index
            }
        case .recent:
            sorted = entries.sorted { lhs, rhs in
                if lhs.usage.lastUsedAt != rhs.usage.lastUsedAt { return lhs.usage.lastUsedAt > rhs.usage.lastUsedAt }
                if lhs.usage.totalCount != rhs.usage.totalCount { return lhs.usage.totalCount > rhs.usage.totalCount }
                return lhs.index < rhs.index
            }
        case .trend:
            sorted = entries.sorted { lhs, rhs in
                if lhs.windowCount != rhs.windowCount { return lhs.windowCount > rhs.windowCount }
                if lhs.usage.totalCount != rhs.usage.totalCount { return lhs.usage.totalCount > rhs.usage.totalCount }
                if lhs.usage.lastUsedAt != rhs.usage.lastUsedAt { return lhs.usage.lastUsedAt > rhs.usage.lastUsedAt }
                return lhs.index < rhs.index
            }
        }
        return sorted.prefix(Self.maxRecentColors).map(\.usage.color)
    }

    /// 记下某工具的「上一色」（与当前色相同时不覆盖）
    mutating func rememberPreviousColor(_ color: NSColor, for tool: AnnotationTool) {
        guard !Self.colorsEqual(style(for: tool).color, color) else { return }
        previousColors[tool] = color
    }

    /// 点色点会用的颜色：点的就是当前色且记着上一色 → 换回上一色，否则用点的颜色
    func colorAfterTapping(_ candidate: NSColor, for tool: AnnotationTool) -> NSColor {
        let current = style(for: tool).color
        if Self.colorsEqual(candidate, current),
           let previous = previousColors[tool], !Self.colorsEqual(previous, candidate) {
            return previous
        }
        return candidate
    }

    /// 改某工具的线宽/字号/格子大小：夹在该工具自己的滑块范围内，返回夹完的值
    @discardableResult
    mutating func setLineWidth(_ width: CGFloat, for tool: AnnotationTool) -> CGFloat {
        let range = Self.sliderRange(for: tool)
        let clamped = min(max(width, range.lowerBound), range.upperBound)
        var style = style(for: tool)
        style.lineWidth = clamped
        styles[tool] = style
        return clamped
    }
}

// MARK: - 持久化（UserDefaults + 版本化 Codable 快照）

extension AnnotationTool {
    /// 持久化用的稳定字符串键：写进 JSON 快照，跨版本/跨启动都不变。
    /// 不用 hashValue（不稳定）也不用反射（改字段名就悄悄换键）。
    var persistenceKey: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "ellipse"
        case .arrow: return "arrow"
        case .line: return "line"
        case .brush: return "brush"
        case .highlighter: return "highlighter"
        case .text: return "text"
        case .step: return "step"
        case .mosaic: return "mosaic"
        case .eraser: return "eraser"
        }
    }

    init?(persistenceKey: String) {
        switch persistenceKey {
        case "rectangle": self = .rectangle
        case "ellipse": self = .ellipse
        case "arrow": self = .arrow
        case "line": self = .line
        case "brush": self = .brush
        case "highlighter": self = .highlighter
        case "text": self = .text
        case "step": self = .step
        case "mosaic": self = .mosaic
        case "eraser": self = .eraser
        default: return nil
        }
    }
}

extension ToolStyleStore {
    /// 默认 UserDefaults 键（带版本号，后续格式变更可换新键）
    static let defaultPersistenceKey = "tShot.toolStyleStore.v1"
    /// 当前快照格式版本
    static let currentSnapshotVersion = 1

    /// 单种工具的样式记录：颜色存 sRGB 分量（r,g,b,a），线宽原样存；
    /// opacity / 文本装饰为 v1 可选字段（老快照缺失 → 1 / 全关）；直线测量模式同为可选（缺失 → 普通直线）。
    private struct StyleRecord: Codable {
        var r: Double
        var g: Double
        var b: Double
        var a: Double
        var lineWidth: Double
        var opacity: Double?
        var textBackground: Bool?
        var textBorder: Bool?
        var textShadow: Bool?
        var lineDash: String?
        var arrowHead: String?
        var isMeasure: Bool?
    }

    /// 只存颜色的记录（旧版「最近用色」字段兼容读取用）：r/g/b/a 四个 sRGB 分量
    private struct ColorRecord: Codable {
        var r: Double
        var g: Double
        var b: Double
        var a: Double
    }

    /// 色盘常用色使用记录（v1 快照的 colorUsages 字段）
    private struct ColorUsageRecord: Codable {
        var r: Double
        var g: Double
        var b: Double
        var a: Double
        var count: Int
        var lastUsedAt: Double
        var uses: [Double]?
    }

    /// 整份持久化快照（version = 1）
    private struct Snapshot: Codable, VersionedSnapshot {
        static let currentVersion = ToolStyleStore.currentSnapshotVersion
        var version: Int
        var styles: [String: StyleRecord]
        var textFontFamily: String
        var lastTool: String
        /// 打码样式（老快照没有这个字段 → 回退 .mosaic；不认识的字符串同样回退）
        var redactionStyle: String?
        /// 色盘常用色使用记录（当前格式；缺失时尝试从 legacy recentColors 迁移）
        var colorUsages: [ColorUsageRecord]?
        /// 旧版「最近用色」（只读兼容迁移，新快照不再写）
        var recentColors: [ColorRecord]?

        private enum CodingKeys: String, CodingKey {
            case version, styles, textFontFamily, lastTool, redactionStyle, colorUsages, recentColors
        }

        init(version: Int, styles: [String: StyleRecord], textFontFamily: String,
             lastTool: String, redactionStyle: String?,
             colorUsages: [ColorUsageRecord]? = nil, recentColors: [ColorRecord]? = nil) {
            self.version = version
            self.styles = styles
            self.textFontFamily = textFontFamily
            self.lastTool = lastTool
            self.redactionStyle = redactionStyle
            self.colorUsages = colorUsages
            self.recentColors = recentColors
        }

        /// 动态工具键（styles 的 key 是工具持久化键，不能预先枚举）
        private struct ToolKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        /// 自定义解码：styles 里单条工具记录坏掉（字段类型不对等）只跳过那一条，
        /// 不让整份快照解码失败而全部回退默认；顶层 lastTool / redactionStyle 异常也局部回退。
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            textFontFamily = try container.decode(String.self, forKey: .textFontFamily)
            // lastTool 缺失或类型不对时给空串，由 load 回退默认工具；未知字符串同样在 load 回退
            lastTool = (try? container.decode(String.self, forKey: .lastTool)) ?? ""
            if let rawStyle = try? container.decode(String.self, forKey: .redactionStyle) {
                redactionStyle = rawStyle
            } else {
                redactionStyle = nil
            }
            colorUsages = (try? container.decodeIfPresent([ColorUsageRecord].self, forKey: .colorUsages)) ?? nil
            recentColors = (try? container.decodeIfPresent([ColorRecord].self, forKey: .recentColors)) ?? nil
            let stylesContainer = try container.nestedContainer(keyedBy: ToolKey.self, forKey: .styles)
            var decodedStyles: [String: StyleRecord] = [:]
            for key in stylesContainer.allKeys {
                if let record = try? stylesContainer.decode(StyleRecord.self, forKey: key) {
                    decodedStyles[key.stringValue] = record
                }
            }
            styles = decodedStyles
        }
    }

    /// 从 UserDefaults 载入；数据缺失 / 损坏 / 版本不识别一律回退默认值（不崩）。
    init(persistingTo defaults: UserDefaults = .standard,
         key: String = ToolStyleStore.defaultPersistenceKey) {
        if let loaded = Self.load(from: defaults, key: key) {
            self = loaded
        } else {
            self = ToolStyleStore(styles: ToolStyleStore.defaultStyles,
                                  textFontFamily: ToolStyleStore.defaultFontFamily,
                                  lastTool: .rectangle)
        }
    }

    /// 编码当前样式为版本化 JSON Data（纯值：颜色是 NSColor.usingColorSpace(.sRGB) 的 r,g,b,a）。
    /// 某个颜色无法转 sRGB（例如图案色）时跳过该工具，该工具载入时回退默认。
    func snapshotData() -> Data? {
        VersionedSnapshotStore.encode(snapshot())
    }

    private func snapshot() -> Snapshot {
        var records: [String: StyleRecord] = [:]
        for (tool, style) in styles {
            guard let record = Self.record(for: style) else { continue }
            records[tool.persistenceKey] = record
        }
        let usageRecords: [ColorUsageRecord] = colorUsages.compactMap { usage in
            guard let record = Self.colorRecord(for: usage.color), usage.totalCount > 0 else { return nil }
            let last = usage.lastUsedAt.timeIntervalSince1970
            guard last.isFinite else { return nil }
            return ColorUsageRecord(
                r: record.r, g: record.g, b: record.b, a: record.a,
                count: usage.totalCount,
                lastUsedAt: last,
                uses: usage.useTimestamps.map(\.timeIntervalSince1970).filter(\.isFinite)
            )
        }
        return Snapshot(
            version: Self.currentSnapshotVersion,
            styles: records,
            textFontFamily: textFontFamily,
            lastTool: lastTool.persistenceKey,
            redactionStyle: redactionStyle.rawValue,
            colorUsages: usageRecords
        )
    }

    /// 写入 UserDefaults；失败静默（持久化不该影响编辑）。返回是否写入成功。
    @discardableResult
    func save(to defaults: UserDefaults = .standard,
              key: String = ToolStyleStore.defaultPersistenceKey) -> Bool {
        VersionedSnapshotStore.save(snapshot(), to: defaults, key: key)
    }

    /// 清除持久化快照（恢复默认工具样式时调用；下次启动读到缺失 → 默认值）。
    static func clearPersistence(defaults: UserDefaults = .standard,
                                 key: String = ToolStyleStore.defaultPersistenceKey) {
        VersionedSnapshotStore.clear(in: defaults, key: key)
    }

    // MARK: 私有编解码

    /// 颜色 → sRGB 分量记录（无法转换 / 非有限值 → nil，该条跳过）
    private static func colorRecord(for color: NSColor) -> ColorRecord? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Double(srgb.redComponent), g = Double(srgb.greenComponent)
        let b = Double(srgb.blueComponent), a = Double(srgb.alphaComponent)
        guard r.isFinite, g.isFinite, b.isFinite, a.isFinite else { return nil }
        return ColorRecord(r: r, g: g, b: b, a: a)
    }

    private static func color(from record: ColorRecord) -> NSColor? {
        guard record.r.isFinite, record.g.isFinite, record.b.isFinite, record.a.isFinite else { return nil }
        return NSColor(
            srgbRed: CGFloat(min(max(record.r, 0), 1)),
            green: CGFloat(min(max(record.g, 0), 1)),
            blue: CGFloat(min(max(record.b, 0), 1)),
            alpha: CGFloat(min(max(record.a, 0), 1))
        )
    }

    /// 快照记录 → 使用记录：颜色/时间非法、次数非正 → nil（该条跳过）
    private static func usage(from record: ColorUsageRecord) -> ColorUsage? {
        guard record.count > 0, record.count < Int.max,
              record.lastUsedAt.isFinite,
              let color = color(from: ColorRecord(r: record.r, g: record.g, b: record.b, a: record.a)) else {
            return nil
        }
        let stamps = (record.uses ?? []).filter(\.isFinite).map { Date(timeIntervalSince1970: $0) }
        return ColorUsage(color: color, totalCount: record.count,
                          lastUsedAt: Date(timeIntervalSince1970: record.lastUsedAt),
                          useTimestamps: stamps)
    }

    private static func record(for style: ToolStyle) -> StyleRecord? {
        guard let srgb = style.color.usingColorSpace(.sRGB) else { return nil }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        let opacity = Double(Annotation.clampedOpacity(style.opacity))
        guard r.isFinite, g.isFinite, b.isFinite, a.isFinite, style.lineWidth.isFinite, opacity.isFinite else { return nil }
        return StyleRecord(r: Double(r), g: Double(g), b: Double(b), a: Double(a),
                           lineWidth: Double(style.lineWidth),
                           opacity: opacity,
                           textBackground: style.textDecoration.background,
                           textBorder: style.textDecoration.border,
                           textShadow: style.textDecoration.shadow,
                           lineDash: style.lineStyle.dash.rawValue,
                           arrowHead: style.lineStyle.arrowHead.rawValue,
                           isMeasure: style.isMeasure ? true : nil)
    }

    private static func load(from defaults: UserDefaults, key: String) -> ToolStyleStore? {
        guard let snapshot = VersionedSnapshotStore.load(Snapshot.self, from: defaults, key: key) else {
            return nil
        }

        // 先铺默认值：快照里缺某个工具 / 有不认识的键时，缺的回退默认、多出来的忽略
        var styles = ToolStyleStore.defaultStyles
        for (rawKey, record) in snapshot.styles {
            guard let tool = AnnotationTool(persistenceKey: rawKey) else { continue }
            // 单条记录数值损坏：只跳过该工具（回退默认样式），其余工具照常载入
            if let rawOpacity = record.opacity, !rawOpacity.isFinite {
                continue
            }
            guard record.r.isFinite, record.g.isFinite, record.b.isFinite,
                  record.a.isFinite, record.lineWidth.isFinite else {
                continue
            }
            let range = sliderRange(for: tool)
            let lineWidth = min(max(CGFloat(record.lineWidth), range.lowerBound), range.upperBound)
            let opacity = record.opacity.map { Annotation.clampedOpacity(CGFloat($0)) } ?? 1
            let decoration = TextDecoration(background: record.textBackground ?? false,
                                            border: record.textBorder ?? false,
                                            shadow: record.textShadow ?? false)
            let lineStyle = LineStyle(
                dash: record.lineDash.flatMap(LineDashStyle.init(rawValue:)) ?? .solid,
                arrowHead: record.arrowHead.flatMap(ArrowHeadStyle.init(rawValue:)) ?? .single
            )
            let color = NSColor(
                srgbRed: CGFloat(min(max(record.r, 0), 1)),
                green: CGFloat(min(max(record.g, 0), 1)),
                blue: CGFloat(min(max(record.b, 0), 1)),
                alpha: CGFloat(min(max(record.a, 0), 1))
            )
            styles[tool] = ToolStyle(color: color, lineWidth: lineWidth,
                                     opacity: opacity, textDecoration: decoration,
                                     lineStyle: lineStyle,
                                     isMeasure: record.isMeasure ?? false)
        }

        // 不认识的 lastTool 回退默认工具（矩形），其余样式 / 字体照常载入
        let lastTool = AnnotationTool(persistenceKey: snapshot.lastTool) ?? .rectangle
        let family = snapshot.textFontFamily.isEmpty
            ? ToolStyleStore.defaultFontFamily
            : snapshot.textFontFamily
        let redactionStyle = snapshot.redactionStyle.flatMap(RedactionStyle.init(rawValue:)) ?? .mosaic
        // 色盘常用色：优先读新格式 colorUsages（坏条目跳过）；没有该字段时从旧 recentColors 迁移
        let usages: [ColorUsage]
        if let decoded = snapshot.colorUsages {
            usages = decoded.compactMap { usage(from: $0) }
        } else if let legacy = snapshot.recentColors {
            usages = ToolStyleStore.migratedColorUsages(fromRecentColors: legacy.compactMap { color(from: $0) })
        } else {
            usages = []
        }
        return ToolStyleStore(styles: styles, textFontFamily: family, lastTool: lastTool,
                              redactionStyle: redactionStyle,
                              colorUsages: ToolStyleStore.normalizedColorUsages(usages))
    }
}
