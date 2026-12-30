import CoreGraphics

/// 工具栏的交互项（点击命中的结果）
enum SelectionToolbarItem: Equatable {
    case tool(AnnotationTool)       // 方框/椭圆/箭头/直线/画笔/高亮笔/文本/序号/马赛克 开关
    case font                       // 文本字体（弹系统字体菜单）
    case mosaicType                 // 打码类型（弹菜单：马赛克 / 高斯模糊 / 纯色色块）
    case opacity                    // 整体不透明度（弹菜单：100/75/50/25%）
    case textBackground             // 文本背景开关
    case textBorder                 // 文本边框开关
    case textShadow                 // 文本阴影开关
    case lineDash                   // 线型（实线 / 虚线 / 点线，点击弹菜单）
    case arrowHead                  // 箭头端数（单向 / 双向，点击切换）
    case measureToggle              // 标尺开关（直线工具：开 = 拉出来就是测量线 + 实时像素长度）
    case color(Int)                 // 预设颜色圆点
    case customColor                // 打开/关闭色盘
    case undo                       // 撤销
    case redo                       // 重做
    case pin                        // 贴图（把选区钉在屏幕上）
    case ocr                        // 识别选区文字（本地 Vision）
    case liveText                   // 选字（系统 Live Text，短命 helper 子进程）
    case watermark                  // 水印（按图独立：文字 / 图片，平铺或单条）
    case longCapture                // 长截图（进入滚动监测 + 实时拼接预览）
    case save                       // 保存 PNG 到本地
    case confirm                    // ✓ 确认（同回车）
}

/// 工具栏 / 色盘的尺寸常量（纯布局与绘制用，集中一处改）
enum SelectionToolbarMetrics {
    static let padding: CGFloat = 8
    static let paddingV: CGFloat = 6
    static let rowHeight: CGFloat = 24
    static let rowGap: CGFloat = 4
    /// 工具按钮与右侧动作按钮同宽（30×24），避免左侧 9 个工具按钮看起来被横向拉伸
    static let toolWidth: CGFloat = 30
    /// 屏幕太窄放不下整行时，工具按钮最多收窄到这里（保证工具栏不溢出屏幕）
    static let minToolWidth: CGFloat = 26
    static let toolSpacing: CGFloat = 4
    static let colorDotSize: CGFloat = 22
    static let colorDotSpacing: CGFloat = 2
    static let sliderTrackWidth: CGFloat = 110
    static let sliderTrackHeight: CGFloat = 4
    static let sliderValueWidth: CGFloat = 34
    /// 右侧按钮（水印 / 贴图 / OCR / 选字 / 长截图 / 撤销 / 重做 / 保存 / 确认）统一宽度；窄屏时收到 `minToolWidth`
    static let rightButtonWidth: CGFloat = 30
    static let rightButtonCount = 9
    static let rightButtonsGap: CGFloat = 4
    static let rightBlockLeftGap: CGFloat = 16
    static let fontButtonWidth: CGFloat = 88
    static let mosaicTypeButtonWidth: CGFloat = 64
    static let opacityButtonWidth: CGFloat = 50
    static let lineDashButtonWidth: CGFloat = 54
    static let arrowHeadButtonWidth: CGFloat = 48
    static let measureButtonWidth: CGFloat = 84
    static let decorationButtonWidth: CGFloat = 26
    static let decorationButtonSpacing: CGFloat = 4
    static let pickerSize = CGSize(width: 144, height: 120)
    /// 贴边时与视图边缘保持的最小距离
    static let edge: CGFloat = 8
}

/// 工具栏布局（纯几何计算，不依赖 AppKit / 视图状态，可单测）。
/// 输入：选区、视图 bounds、属性区是否展开、当前属性归属的工具、工具数、预设颜色数。
struct SelectionToolbarLayout {
    let frame: CGRect
    let toolRects: [CGRect]         // 第一行：顺序与 tools 一致
    let colorRects: [CGRect]        // 第二行（属性区）：未点工具/未选中标注时为空
    let customColorRect: CGRect?
    let fontButtonRect: CGRect?     // 文本工具：字体按钮
    let typeButtonRect: CGRect?     // 马赛克工具：类型按钮
    let opacityButtonRect: CGRect?  // 不透明度按钮（打码 / 橡皮擦不显示）
    let textBackgroundRect: CGRect? // 文本工具：背景开关
    let textBorderRect: CGRect?     // 文本工具：边框开关
    let textShadowRect: CGRect?     // 文本工具：阴影开关
    let lineDashButtonRect: CGRect? // 箭头 / 直线：线型按钮
    let arrowHeadButtonRect: CGRect? // 箭头：端数按钮（单向 / 双向）
    let measureButtonRect: CGRect?  // 直线：标尺开关（固定标题「标尺」+ 拨动开关；测量线没有箭头，所以和端数按钮互斥）
    let sliderTrackRect: CGRect?    // 粗细/字号/打码大小 滑块轨道
    let sliderValueRect: CGRect?    // 滑块右侧数值文字
    let watermarkRect: CGRect       // 第一行右侧：水印（打开水印配置面板）
    let pinRect: CGRect             // 第一行右侧：贴图（钉在屏幕上）
    let ocrRect: CGRect             // 第一行右侧：文字识别（OCR）
    let liveTextRect: CGRect        // 第一行右侧：选字（系统 Live Text）
    let longCaptureRect: CGRect     // 第一行右侧：长截图
    let undoRect: CGRect            // 第一行右侧：撤销
    let redoRect: CGRect            // 第一行右侧：重做
    let saveRect: CGRect            // 第一行右侧：保存
    let confirmRect: CGRect         // 第一行最右：✓ 确认

    /// 选区无效（没有选东西）时返回 nil
    static func make(selection: CGRect,
                     bounds: CGRect,
                     showsAttributes: Bool,
                     styleKind: AnnotationTool,
                     toolCount: Int,
                     colorCount: Int,
                     redactionStyle: RedactionStyle = .mosaic) -> SelectionToolbarLayout? {
        guard SelectionGeometry.isValid(selection) else { return nil }

        // 马赛克工具里只有「纯色色块」需要选颜色；纯色色块用不到大小滑块（其余两种用颜色圆点挡位换大小滑块）
        // 橡皮擦不吃颜色（只调大小），不显示颜色圆点 / 色盘按钮
        let showsColors = (styleKind != .mosaic || redactionStyle == .solidFill) && styleKind != .eraser
        let showsFont = styleKind == .text
        let showsType = styleKind == .mosaic
        let showsOpacity = styleKind != .mosaic && styleKind != .eraser
        let showsTextDecoration = styleKind == .text
        let showsLineDash = styleKind == .arrow || styleKind == .line
        // 箭头端数只对箭头有意义；测量线（`styleKind == .line` 且开了标尺）在属性区看的是「标尺」开关，
        // 箭头方向按钮本来就不出现（等于对测量线隐藏）
        let showsArrowHead = styleKind == .arrow
        let showsMeasure = styleKind == .line
        let showsSlider = !(styleKind == .mosaic && redactionStyle == .solidFill)
        let edge = SelectionToolbarMetrics.edge

        // 右侧 9 个按钮（水印 / 贴图 / OCR / 选字 / 长截图 / 撤销 / 重做 / 保存 / 确认）统一同宽：
        // 默认 30，屏幕实在放不下时和工具按钮一起收窄到 minToolWidth
        let rightButtonCount = SelectionToolbarMetrics.rightButtonCount
        func rightBlockWidth(buttonWidth: CGFloat) -> CGFloat {
            buttonWidth * CGFloat(rightButtonCount)
                + SelectionToolbarMetrics.rightButtonsGap * CGFloat(rightButtonCount - 1)
        }
        var rightButtonWidth = SelectionToolbarMetrics.rightButtonWidth
        func fixedRowWidth(buttonWidth: CGFloat) -> CGFloat {
            SelectionToolbarMetrics.rightBlockLeftGap + rightBlockWidth(buttonWidth: buttonWidth)
        }
        let spacingWidth = CGFloat(max(toolCount - 1, 0)) * SelectionToolbarMetrics.toolSpacing

        let colorsWidth = showsColors
            ? CGFloat(colorCount) * (SelectionToolbarMetrics.colorDotSize + SelectionToolbarMetrics.colorDotSpacing)
                - SelectionToolbarMetrics.colorDotSpacing + 6 + SelectionToolbarMetrics.colorDotSize
            : 0
        let fontBlockWidth = showsFont ? 6 + SelectionToolbarMetrics.fontButtonWidth : 0
        let typeGap: CGFloat = (showsType && showsColors) ? 6 : 0
        let typeBlockWidth = showsType ? typeGap + SelectionToolbarMetrics.mosaicTypeButtonWidth : 0
        let opacityBlockWidth = showsOpacity ? 6 + SelectionToolbarMetrics.opacityButtonWidth : 0
        let decorationBlockWidth = showsTextDecoration
            ? 6 + SelectionToolbarMetrics.decorationButtonWidth * 3
                + SelectionToolbarMetrics.decorationButtonSpacing * 2
            : 0
        let lineDashBlockWidth = showsLineDash ? 6 + SelectionToolbarMetrics.lineDashButtonWidth : 0
        let arrowHeadBlockWidth = showsArrowHead ? 6 + SelectionToolbarMetrics.arrowHeadButtonWidth : 0
        let measureBlockWidth = showsMeasure ? 6 + SelectionToolbarMetrics.measureButtonWidth : 0
        let sliderBlockWidth = showsSlider
            ? 10 + SelectionToolbarMetrics.sliderTrackWidth + 6 + SelectionToolbarMetrics.sliderValueWidth
            : 0
        let attrsWidth = colorsWidth + fontBlockWidth + typeBlockWidth
            + opacityBlockWidth + decorationBlockWidth + lineDashBlockWidth + arrowHeadBlockWidth
            + measureBlockWidth + sliderBlockWidth

        // 工具按钮宽度：屏幕放不下整行（工具从 7 个增加到 9 个后更容易发生）时按可用宽度收窄，
        // 不低于 minToolWidth，保证工具栏不溢出屏幕
        let maxContentWidth = max(bounds.width - edge * 2 - SelectionToolbarMetrics.padding * 2, 0)
        func toolsWidth(toolWidth: CGFloat) -> CGFloat {
            CGFloat(toolCount) * toolWidth + spacingWidth
        }
        var toolWidth = SelectionToolbarMetrics.toolWidth
        let naturalRowWidth = toolsWidth(toolWidth: toolWidth) + fixedRowWidth(buttonWidth: rightButtonWidth)
        let naturalContentWidth = showsAttributes ? max(attrsWidth, naturalRowWidth) : naturalRowWidth
        if naturalContentWidth > maxContentWidth, toolCount > 0 {
            let available = maxContentWidth - fixedRowWidth(buttonWidth: rightButtonWidth) - spacingWidth
            let fitted = (available / CGFloat(toolCount)).rounded(.down)
            toolWidth = max(SelectionToolbarMetrics.minToolWidth, min(toolWidth, fitted))
        }
        // 工具按钮已经收到底还放不下（窄屏 + 工具多）：右侧按钮也按同一档位收窄，保证整行不溢出屏幕
        let rowWidthWithMinTools = toolsWidth(toolWidth: toolWidth) + fixedRowWidth(buttonWidth: rightButtonWidth)
        if rowWidthWithMinTools > maxContentWidth {
            let available = maxContentWidth - toolsWidth(toolWidth: toolWidth)
                - SelectionToolbarMetrics.rightBlockLeftGap
                - SelectionToolbarMetrics.rightButtonsGap * CGFloat(rightButtonCount - 1)
            let fitted = (available / CGFloat(rightButtonCount)).rounded(.down)
            rightButtonWidth = max(SelectionToolbarMetrics.minToolWidth,
                                   min(SelectionToolbarMetrics.rightButtonWidth, fitted))
        }
        let toolsRowWidth = toolsWidth(toolWidth: toolWidth) + fixedRowWidth(buttonWidth: rightButtonWidth)
        let contentWidth = showsAttributes ? max(attrsWidth, toolsRowWidth) : toolsRowWidth
        let totalWidth = SelectionToolbarMetrics.padding + contentWidth + SelectionToolbarMetrics.padding

        let rowHeight = SelectionToolbarMetrics.rowHeight
        let contentHeight = showsAttributes ? (rowHeight + SelectionToolbarMetrics.rowGap + rowHeight) : rowHeight
        let height = SelectionToolbarMetrics.paddingV + contentHeight + SelectionToolbarMetrics.paddingV

        // 默认贴选区下方；放不下放上方；再不行夹在屏幕里（左右至少留 edge，不溢出屏幕左侧）
        var y = selection.minY - edge - height
        if y < edge {
            y = selection.maxY + edge
        }
        if y + height > bounds.height - edge {
            y = bounds.height - height - edge
        }
        var x = selection.minX
        x = min(max(x, edge), max(bounds.width - totalWidth - edge, edge))

        let frame = CGRect(x: x, y: y, width: totalWidth, height: height)

        // 第一行（上）：工具按钮
        let topMidY = frame.maxY - SelectionToolbarMetrics.paddingV - rowHeight / 2
        var toolRects: [CGRect] = []
        var cursorX = frame.minX + SelectionToolbarMetrics.padding
        for _ in 0..<toolCount {
            toolRects.append(CGRect(x: cursorX, y: topMidY - rowHeight / 2,
                                    width: toolWidth, height: rowHeight))
            cursorX += toolWidth + SelectionToolbarMetrics.toolSpacing
        }

        // 第一行右侧：✓ 确认在最右，保存是它左边（从右数第二个），再往左是重做、撤销、长截图、选字、OCR、贴图、水印
        let rightButtonWidthHere = rightButtonWidth
        func rightRect(after rightEdge: CGFloat) -> CGRect {
            CGRect(x: rightEdge - SelectionToolbarMetrics.rightButtonsGap - rightButtonWidthHere,
                   y: topMidY - rowHeight / 2,
                   width: rightButtonWidthHere, height: rowHeight)
        }
        let confirmRect = CGRect(x: frame.maxX - SelectionToolbarMetrics.padding - rightButtonWidthHere,
                                 y: topMidY - rowHeight / 2,
                                 width: rightButtonWidthHere, height: rowHeight)
        let saveRect = rightRect(after: confirmRect.minX)
        let redoRect = rightRect(after: saveRect.minX)
        let undoRect = rightRect(after: redoRect.minX)
        let longCaptureRect = rightRect(after: undoRect.minX)
        let liveTextRect = rightRect(after: longCaptureRect.minX)
        let ocrRect = rightRect(after: liveTextRect.minX)
        let pinRect = rightRect(after: ocrRect.minX)
        let watermarkRect = rightRect(after: pinRect.minX)

        // 第二行（下）：属性区 —— 颜色圆点 / 色盘按钮 / 字体按钮（文本）/ 类型按钮（马赛克）/ 大小滑块
        var colorRects: [CGRect] = []
        var customColorRect: CGRect?
        var fontButtonRect: CGRect?
        var typeButtonRect: CGRect?
        var opacityButtonRect: CGRect?
        var textBackgroundRect: CGRect?
        var textBorderRect: CGRect?
        var textShadowRect: CGRect?
        var lineDashButtonRect: CGRect?
        var arrowHeadButtonRect: CGRect?
        var measureButtonRect: CGRect?
        var sliderTrackRect: CGRect?
        var sliderValueRect: CGRect?
        if showsAttributes {
            let bottomMidY = frame.minY + SelectionToolbarMetrics.paddingV + rowHeight / 2
            var cx = frame.minX + SelectionToolbarMetrics.padding
            if showsColors {
                for _ in 0..<colorCount {
                    colorRects.append(CGRect(x: cx, y: bottomMidY - SelectionToolbarMetrics.colorDotSize / 2,
                                             width: SelectionToolbarMetrics.colorDotSize,
                                             height: SelectionToolbarMetrics.colorDotSize))
                    cx += SelectionToolbarMetrics.colorDotSize + SelectionToolbarMetrics.colorDotSpacing
                }
                cx -= SelectionToolbarMetrics.colorDotSpacing

                cx += 6
                customColorRect = CGRect(x: cx, y: bottomMidY - SelectionToolbarMetrics.colorDotSize / 2,
                                         width: SelectionToolbarMetrics.colorDotSize,
                                         height: SelectionToolbarMetrics.colorDotSize)
                cx += SelectionToolbarMetrics.colorDotSize
            }
            if showsFont {
                cx += 6
                fontButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                        width: SelectionToolbarMetrics.fontButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.fontButtonWidth
            }
            if showsType {
                cx += typeGap
                typeButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                        width: SelectionToolbarMetrics.mosaicTypeButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.mosaicTypeButtonWidth
            }
            if showsOpacity {
                cx += 6
                opacityButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                           width: SelectionToolbarMetrics.opacityButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.opacityButtonWidth
            }
            if showsTextDecoration {
                cx += 6
                let buttonTop = bottomMidY - 11
                let buttonWidth = SelectionToolbarMetrics.decorationButtonWidth
                let spacing = SelectionToolbarMetrics.decorationButtonSpacing
                textBackgroundRect = CGRect(x: cx, y: buttonTop, width: buttonWidth, height: 22)
                cx += buttonWidth + spacing
                textBorderRect = CGRect(x: cx, y: buttonTop, width: buttonWidth, height: 22)
                cx += buttonWidth + spacing
                textShadowRect = CGRect(x: cx, y: buttonTop, width: buttonWidth, height: 22)
                cx += buttonWidth
            }
            if showsLineDash {
                cx += 6
                lineDashButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                            width: SelectionToolbarMetrics.lineDashButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.lineDashButtonWidth
            }
            if showsArrowHead {
                cx += 6
                arrowHeadButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                             width: SelectionToolbarMetrics.arrowHeadButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.arrowHeadButtonWidth
            }
            if showsMeasure {
                cx += 6
                measureButtonRect = CGRect(x: cx, y: bottomMidY - 11,
                                           width: SelectionToolbarMetrics.measureButtonWidth, height: 22)
                cx += SelectionToolbarMetrics.measureButtonWidth
            }
            if showsSlider {
                cx += 10
                sliderTrackRect = CGRect(x: cx, y: bottomMidY - SelectionToolbarMetrics.sliderTrackHeight / 2,
                                         width: SelectionToolbarMetrics.sliderTrackWidth,
                                         height: SelectionToolbarMetrics.sliderTrackHeight)
                cx += SelectionToolbarMetrics.sliderTrackWidth + 6
                sliderValueRect = CGRect(x: cx, y: bottomMidY - 10,
                                         width: SelectionToolbarMetrics.sliderValueWidth, height: 20)
            }
        }

        return SelectionToolbarLayout(
            frame: frame,
            toolRects: toolRects,
            colorRects: colorRects,
            customColorRect: customColorRect,
            fontButtonRect: fontButtonRect,
            typeButtonRect: typeButtonRect,
            opacityButtonRect: opacityButtonRect,
            textBackgroundRect: textBackgroundRect,
            textBorderRect: textBorderRect,
            textShadowRect: textShadowRect,
            lineDashButtonRect: lineDashButtonRect,
            arrowHeadButtonRect: arrowHeadButtonRect,
            measureButtonRect: measureButtonRect,
            sliderTrackRect: sliderTrackRect,
            sliderValueRect: sliderValueRect,
            watermarkRect: watermarkRect,
            pinRect: pinRect,
            ocrRect: ocrRect,
            liveTextRect: liveTextRect,
            longCaptureRect: longCaptureRect,
            undoRect: undoRect,
            redoRect: redoRect,
            saveRect: saveRect,
            confirmRect: confirmRect
        )
    }

    /// 点击命中：返回命中的交互项（tools 用于把 toolRects 下标映射回工具）
    func item(at point: CGPoint, tools: [AnnotationTool]) -> SelectionToolbarItem? {
        if confirmRect.contains(point) { return .confirm }
        if saveRect.contains(point) { return .save }
        if undoRect.contains(point) { return .undo }
        if redoRect.contains(point) { return .redo }
        if pinRect.contains(point) { return .pin }
        if watermarkRect.contains(point) { return .watermark }
        if ocrRect.contains(point) { return .ocr }
        if liveTextRect.contains(point) { return .liveText }
        if longCaptureRect.contains(point) { return .longCapture }
        for (index, rect) in toolRects.enumerated() where rect.contains(point) {
            guard tools.indices.contains(index) else { continue }
            return .tool(tools[index])
        }
        for (index, rect) in colorRects.enumerated() where rect.contains(point) {
            return .color(index)
        }
        if let rect = customColorRect, rect.contains(point) {
            return .customColor
        }
        if let rect = fontButtonRect, rect.contains(point) {
            return .font
        }
        if let rect = typeButtonRect, rect.contains(point) {
            return .mosaicType
        }
        if let rect = opacityButtonRect, rect.contains(point) {
            return .opacity
        }
        if let rect = textBackgroundRect, rect.contains(point) {
            return .textBackground
        }
        if let rect = textBorderRect, rect.contains(point) {
            return .textBorder
        }
        if let rect = textShadowRect, rect.contains(point) {
            return .textShadow
        }
        if let rect = lineDashButtonRect, rect.contains(point) {
            return .lineDash
        }
        if let rect = arrowHeadButtonRect, rect.contains(point) {
            return .arrowHead
        }
        if let rect = measureButtonRect, rect.contains(point) {
            return .measureToggle
        }
        return nil
    }

    /// 交互项对应的命中矩形（悬停说明气泡定位用；越界下标 / 当前未显示项返回 nil）
    func rect(for item: SelectionToolbarItem, tools: [AnnotationTool]) -> CGRect? {
        switch item {
        case .tool(let tool):
            guard let index = tools.firstIndex(of: tool), toolRects.indices.contains(index) else { return nil }
            return toolRects[index]
        case .font: return fontButtonRect
        case .mosaicType: return typeButtonRect
        case .opacity: return opacityButtonRect
        case .textBackground: return textBackgroundRect
        case .textBorder: return textBorderRect
        case .textShadow: return textShadowRect
        case .lineDash: return lineDashButtonRect
        case .arrowHead: return arrowHeadButtonRect
        case .measureToggle: return measureButtonRect
        case .color(let index): return colorRects.indices.contains(index) ? colorRects[index] : nil
        case .customColor: return customColorRect
        case .undo: return undoRect
        case .redo: return redoRect
        case .pin: return pinRect
        case .watermark: return watermarkRect
        case .ocr: return ocrRect
        case .liveText: return liveTextRect
        case .longCapture: return longCaptureRect
        case .save: return saveRect
        case .confirm: return confirmRect
        }
    }

    /// 粗细滑块的命中区（轨道加宽，好拖）
    func sliderHitRect() -> CGRect? {
        sliderTrackRect?.insetBy(dx: -6, dy: -12)
    }
}

/// 色盘面板布局（挂在工具栏上方或下方，夹在视图内）
struct SelectionPickerLayout {
    /// 常用色色块的边长 / 间距（色盘底部一行，最多 `UsageRankingLimits.maxVisible` 个）
    static let recentSwatchSize: CGFloat = 16
    static let recentSwatchSpacing: CGFloat = 4
    /// 常用样式胶囊的尺寸 / 间距（色盘里最多 `UsageHistory.maxDisplayedStyleCombos` 个）
    static let styleComboWidth: CGFloat = 38
    static let styleComboHeight: CGFloat = 18
    static let styleComboSpacing: CGFloat = 4
    /// 多彩预设色块尺寸 / 间距（色盘里固定一排 12 个；圆点 + 选中圈都画在这个 12×12 槽位里）
    static let presetSwatchSize: CGFloat = 12
    static let presetSwatchSpacing: CGFloat = 3
    static let presetRowHeight: CGFloat = 12

    let frame: CGRect
    let wheelRect: CGRect
    let valueRect: CGRect
    /// 常用色色块（色盘底部一行；空 = 不显示那一行）
    let recentSwatchRects: [CGRect]
    /// 本工具常用样式胶囊（在色块行上方、色轮下方；空 = 不显示那一行）
    let styleComboRects: [CGRect]
    /// 多彩预设色块（色轮下方最近的一行；`presetCount == 0` 时为空）
    let presetSwatchRects: [CGRect]

    var wheelCenter: CGPoint { CGPoint(x: wheelRect.midX, y: wheelRect.midY) }
    var wheelRadius: CGFloat { wheelRect.width / 2 }

    /// 预设色块命中（外扩 2pt：12pt 小色块也好点；相邻色块间距 3，重叠区归左边那个）
    func presetIndex(at point: CGPoint) -> Int? {
        for (index, rect) in presetSwatchRects.enumerated()
        where rect.insetBy(dx: -2, dy: -2).contains(point) {
            return index
        }
        return nil
    }

    /// 色盘面板宽度：至少 `pickerSize.width`（144）；预设色排 12 个放不下时按它撑宽（12×12 + 11×3 + 两侧 10 = 197）
    static func panelWidth(presetCount: Int) -> CGFloat {
        let base = SelectionToolbarMetrics.pickerSize.width
        guard presetCount > 0 else { return base }
        let rowWidth = CGFloat(presetCount) * presetSwatchSize
            + CGFloat(presetCount - 1) * presetSwatchSpacing
        return max(base, rowWidth + 20)
    }

    static func make(toolbarFrame: CGRect, bounds: CGRect, recentCount: Int = 0,
                     comboCount: Int = 0, presetCount: Int = 0) -> SelectionPickerLayout {
        let baseSize = SelectionToolbarMetrics.pickerSize
        let edge = SelectionToolbarMetrics.edge
        let swatchCount = min(max(recentCount, 0), UsageRankingLimits.maxVisible)
        let combosCount = min(max(comboCount, 0), UsageHistory.maxDisplayedStyleCombos)
        let presetsCount = max(presetCount, 0)
        // 底部附加行（从下往上：常用色一行、间距 6、常用样式一行、间距 6、预设色一行）；
        // 与色轮间距 8，底边留 8；原底边距是 10 → 净增高 = 行高合计 - 10 + 8 + 8
        var rowsHeight: CGFloat = 0
        if swatchCount > 0 { rowsHeight += recentSwatchSize }
        if combosCount > 0 {
            if rowsHeight > 0 { rowsHeight += 6 }
            rowsHeight += styleComboHeight
        }
        if presetsCount > 0 {
            if rowsHeight > 0 { rowsHeight += 6 }
            rowsHeight += presetRowHeight
        }
        let extraHeight: CGFloat = rowsHeight > 0 ? rowsHeight + 8 + 8 - 10 : 0
        let width = panelWidth(presetCount: presetsCount)
        let size = CGSize(width: width, height: baseSize.height + extraHeight)

        var x = toolbarFrame.minX
        x = min(max(x, edge), bounds.width - size.width - edge)
        var y = toolbarFrame.maxY + 6
        if y + size.height > bounds.height - edge {
            y = toolbarFrame.minY - 6 - size.height
        }
        if y < edge { y = edge }

        let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        // 色轮 + 明度条贴面板顶部并在面板里水平居中：基准宽 144 时左边距仍是 10，撑宽后两侧留白对称
        let wheelBlockWidth: CGFloat = 100 + 10 + 14
        let wheelX = frame.minX + (frame.width - wheelBlockWidth) / 2
        let wheelRect = CGRect(x: wheelX, y: frame.maxY - 10 - 100, width: 100, height: 100)
        let valueRect = CGRect(x: wheelRect.maxX + 10, y: wheelRect.minY, width: 14, height: 100)

        // 常用色色块行（最底下一行）
        var recentSwatchRects: [CGRect] = []
        var cursorY = frame.minY + 8
        if swatchCount > 0 {
            let totalWidth = CGFloat(swatchCount) * recentSwatchSize
                + CGFloat(swatchCount - 1) * recentSwatchSpacing
            let startX = frame.midX - totalWidth / 2
            for index in 0..<swatchCount {
                recentSwatchRects.append(CGRect(
                    x: startX + CGFloat(index) * (recentSwatchSize + recentSwatchSpacing),
                    y: cursorY, width: recentSwatchSize, height: recentSwatchSize
                ))
            }
            cursorY += recentSwatchSize + 6
        }
        // 常用样式胶囊行（色块行上方）
        var styleComboRects: [CGRect] = []
        if combosCount > 0 {
            let totalWidth = CGFloat(combosCount) * styleComboWidth
                + CGFloat(combosCount - 1) * styleComboSpacing
            let startX = frame.midX - totalWidth / 2
            for index in 0..<combosCount {
                styleComboRects.append(CGRect(
                    x: startX + CGFloat(index) * (styleComboWidth + styleComboSpacing),
                    y: cursorY, width: styleComboWidth, height: styleComboHeight
                ))
            }
            cursorY += styleComboHeight + 6
        }
        // 多彩预设色行（紧贴色轮下方，最靠上的一行附加行）
        var presetSwatchRects: [CGRect] = []
        if presetsCount > 0 {
            let totalWidth = CGFloat(presetsCount) * presetSwatchSize
                + CGFloat(presetsCount - 1) * presetSwatchSpacing
            let startX = frame.midX - totalWidth / 2
            for index in 0..<presetsCount {
                presetSwatchRects.append(CGRect(
                    x: startX + CGFloat(index) * (presetSwatchSize + presetSwatchSpacing),
                    y: cursorY, width: presetSwatchSize, height: presetSwatchSize
                ))
            }
        }
        return SelectionPickerLayout(frame: frame, wheelRect: wheelRect, valueRect: valueRect,
                                     recentSwatchRects: recentSwatchRects,
                                     styleComboRects: styleComboRects,
                                     presetSwatchRects: presetSwatchRects)
    }
}
