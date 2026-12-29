import Cocoa

/// 色盘里的一个「本工具常用样式」胶囊（颜色 + 大小）：点一下同时套颜色和大小
struct PickerComboSwatch: Equatable {
    let color: NSColor
    let size: CGFloat

    init(color: NSColor, size: CGFloat) {
        self.color = color
        self.size = size
    }

    init(key: StyleComboKey) {
        self.color = key.nsColor
        self.size = key.size
    }
}

/// 工具栏/色盘绘制所需的只读状态快照（SelectionView 在 draw 时组装）
struct SelectionToolbarRenderState {
    let activeTool: AnnotationTool?
    let canUndo: Bool
    let canRedo: Bool
    /// 当前属性区展示/编辑的那套样式
    let style: ToolStyle
    /// 当前属性归属哪种工具（决定滑块范围）
    let styleKind: AnnotationTool
    /// 打码工具当前样式（类型按钮文字 / 纯色色块是否展示颜色圆点）
    let redactionStyle: RedactionStyle
    /// 当前「标尺」开关状态（有选中直线时跟选中项走，否则跟直线工具默认走）——开关轨道 / 圆钮
    var isMeasure: Bool = false
    let isPickerOpen: Bool
    /// 水印配置面板是否开着（开着时水印按钮高亮）
    var isWatermarkPanelOpen: Bool = false
    let textFontFamily: String
    /// 鼠标当前悬停的按钮（只影响底色高亮，不影响点击命中 / tooltip）
    var hoveredItem: SelectionToolbarItem?
}

/// 选区工具栏 + 色盘的绘制（纯绘制，不持有视图状态、不改任何东西）。
/// 全部是纯 UI 装饰：不进最终导出图（导出走 AnnotationPainter）。
enum SelectionToolbarPainter {
    static func formatLineWidth(_ width: CGFloat) -> String {
        let rounded = (width * 2).rounded() / 2
        if rounded == rounded.rounded() {
            return "\(Int(rounded))"
        }
        return String(format: "%.1f", rounded)
    }

    // MARK: - 工具栏

    static func drawToolbar(_ layout: SelectionToolbarLayout,
                            tools: [AnnotationTool],
                            colors: [NSColor],
                            state: SelectionToolbarRenderState) {
        // 底板：统一面板外观（按 Increase Contrast / Reduce Transparency 自动调底色 / 边框）
        let palette = PanelStyle.currentPalette
        PanelStyle.fillPanel(in: layout.frame, palette: palette)

        // 工具按钮（方框 / 椭圆 / 箭头 / 直线 / 画笔 / 高亮笔 / 文本 / 序号 / 马赛克）——鼠标悬停时底色变亮一档
        for (index, rect) in layout.toolRects.enumerated() where tools.indices.contains(index) {
            let isActive = state.activeTool == tools[index]
            let isHovered = state.hoveredItem == .tool(tools[index])
            if isActive {
                let toolBackground = NSBezierPath(roundedRect: rect, xRadius: PanelStyle.buttonCornerRadius,
                                                  yRadius: PanelStyle.buttonCornerRadius)
                palette.activeFillColor.setFill()
                toolBackground.fill()
            } else {
                drawIconButtonBackground(rect, isHovered: isHovered, isEnabled: true, palette: palette)
            }
            drawToolIcon(tools[index], in: rect, color: isActive ? palette.textOnActive : palette.textPrimary)
        }

        // 右侧最左两个：↶ 撤销 / ↷ 重做（不可用时变暗）
        let historyButtons: [(CGRect, String, Bool, SelectionToolbarItem)] = [
            (layout.undoRect, "arrow.uturn.backward", state.canUndo, .undo),
            (layout.redoRect, "arrow.uturn.forward", state.canRedo, .redo)
        ]
        for (rect, symbolName, enabled, item) in historyButtons {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == item, isEnabled: enabled, palette: palette)
            drawSymbol(symbolName, in: rect, color: enabled ? palette.textPrimary : palette.textDisabled)
        }

        // 右侧：水印按钮（图标 drop，打开水印配置面板；面板开着时反色高亮，和色盘按钮同一口径）
        if state.isWatermarkPanelOpen {
            let active = NSBezierPath(roundedRect: layout.watermarkRect, xRadius: PanelStyle.buttonCornerRadius,
                                      yRadius: PanelStyle.buttonCornerRadius)
            palette.activeFillColor.setFill()
            active.fill()
        } else {
            drawIconButtonBackground(layout.watermarkRect, isHovered: state.hoveredItem == .watermark, palette: palette)
        }
        drawWatermarkIcon(in: layout.watermarkRect,
                          color: state.isWatermarkPanelOpen ? palette.textOnActive : palette.textPrimary)

        // 右侧：贴图按钮（图标 pin，把选区钉在屏幕上）
        drawIconButtonBackground(layout.pinRect, isHovered: state.hoveredItem == .pin, palette: palette)
        drawSymbol("pin", in: layout.pinRect, color: palette.textPrimary)

        // 右侧：OCR 文字识别按钮（图标 text.viewfinder）
        drawIconButtonBackground(layout.ocrRect, isHovered: state.hoveredItem == .ocr, palette: palette)
        drawSymbol("text.viewfinder", in: layout.ocrRect, color: palette.textPrimary)

        // 右侧：长截图按钮（图标：竖长页面 + 向下箭头，表示「整页滚着截」）
        drawIconButtonBackground(layout.longCaptureRect, isHovered: state.hoveredItem == .longCapture, palette: palette)
        drawLongCaptureIcon(in: layout.longCaptureRect, color: palette.textPrimary)

        // 右侧：下载图标（保存，紧挨 ✓ 左边）/ ✓ 确认（最右，点完等同回车）
        drawIconButtonBackground(layout.saveRect, isHovered: state.hoveredItem == .save, palette: palette)
        drawDownloadIcon(in: layout.saveRect, color: palette.textPrimary)

        let confirmBackground = NSBezierPath(roundedRect: layout.confirmRect, xRadius: PanelStyle.buttonCornerRadius,
                                            yRadius: PanelStyle.buttonCornerRadius)
        (state.hoveredItem == .confirm ? palette.primaryHoverFillColor : palette.primaryFillColor).setFill()
        confirmBackground.fill()
        let check = NSBezierPath()
        check.move(to: CGPoint(x: layout.confirmRect.minX + 9, y: layout.confirmRect.midY + 1))
        check.line(to: CGPoint(x: layout.confirmRect.minX + 14, y: layout.confirmRect.midY - 4))
        check.line(to: CGPoint(x: layout.confirmRect.maxX - 8, y: layout.confirmRect.midY + 5))
        check.lineWidth = 2.2
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        palette.textOnPrimary.setStroke()
        check.stroke()

        let style = state.style

        // 预设颜色圆点（半透明中性描边托底：浅 / 深色面板上白点、浅色点都有边界；选中圈用主题强调色）
        for (index, rect) in layout.colorRects.enumerated() where colors.indices.contains(index) {
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            colors[index].setFill()
            dot.fill()
            let outline = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
            outline.lineWidth = SelectionAccentColor.neutralOutlineWidth
            SelectionAccentColor.neutralOutline.setStroke()
            outline.stroke()
            if colors[index].isEqual(style.color) {
                drawSelectionRing(in: rect, palette: palette)
            }
        }

        // 自定义颜色（色盘）按钮：彩虹环 + 中间当前颜色圆点 + 「＋」
        // （彩虹环按色相分段用 `rgbFromHSV` 画，不引新框架；当前颜色上的「＋」按亮度自适应深 / 白）
        if let rect = layout.customColorRect {
            drawRainbowRing(in: rect, active: state.isPickerOpen, palette: palette)
            let innerRect = rect.insetBy(dx: 5.5, dy: 5.5)
            let dot = NSBezierPath(ovalIn: innerRect)
            style.color.setFill()
            dot.fill()
            let edge = NSBezierPath(ovalIn: innerRect)
            edge.lineWidth = state.isPickerOpen ? 1.4 : 0.9
            (state.isPickerOpen ? SelectionAccentColor.accent : SelectionAccentColor.neutralOutline).setStroke()
            edge.stroke()
            drawCenteredText("+", in: rect, color: SelectionAccentColor.contrastTint(for: style.color))
        }

        // 字体按钮（文本工具）：显示当前字体家族，点了弹系统字体菜单
        if let rect = layout.fontButtonRect {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == .font, cornerRadius: 5, palette: palette)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let title = NSAttributedString(string: TextBoxRenderer.localizedFamilyName(state.textFontFamily), attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: palette.textPrimary,
                .paragraphStyle: paragraph
            ])
            title.draw(with: rect.insetBy(dx: 4, dy: max(0, (rect.height - title.size().height) / 2)),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }

        // 类型按钮（打码工具）：显示当前样式（马赛克 / 高斯模糊 / 纯色色块），点了弹类型菜单
        if let rect = layout.typeButtonRect {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == .mosaicType, cornerRadius: 5, palette: palette)
            drawCenteredText(state.redactionStyle.displayName, in: rect, color: palette.textPrimary, size: 11)
        }

        // 不透明度按钮：显示当前百分比，点击弹 100/75/50/25% 菜单
        if let rect = layout.opacityButtonRect {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == .opacity, cornerRadius: 5, palette: palette)
            let percent = Annotation.opacityPercent(style.opacity)
            drawCenteredText("\(percent)%", in: rect, color: palette.textPrimary, size: 11)
        }

        // 文本装饰开关（背景 / 边框 / 阴影）：开启时按钮反色高亮
        let decoration = style.textDecoration
        let decorationButtons: [(CGRect?, SelectionToolbarItem, Bool)] = [
            (layout.textBackgroundRect, .textBackground, decoration.background),
            (layout.textBorderRect, .textBorder, decoration.border),
            (layout.textShadowRect, .textShadow, decoration.shadow)
        ]
        for (rect, item, isOn) in decorationButtons {
            guard let rect else { continue }
            if isOn {
                let active = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
                palette.activeFillColor.setFill()
                active.fill()
            } else {
                drawIconButtonBackground(rect, isHovered: state.hoveredItem == item, cornerRadius: 5, palette: palette)
            }
            drawTextDecorationIcon(item, in: rect, color: isOn ? palette.textOnActive : palette.textPrimary)
        }

        // 线型按钮（箭头 / 直线）：显示当前线型，点击弹实线 / 虚线 / 点线菜单
        if let rect = layout.lineDashButtonRect {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == .lineDash, cornerRadius: 5, palette: palette)
            drawCenteredText(style.lineStyle.dash.displayName, in: rect, color: palette.textPrimary, size: 11)
        }

        // 箭头端数按钮（箭头）：显示单向 / 双向，点击切换
        if let rect = layout.arrowHeadButtonRect {
            drawIconButtonBackground(rect, isHovered: state.hoveredItem == .arrowHead, cornerRadius: 5, palette: palette)
            drawCenteredText(style.lineStyle.arrowHead.displayName, in: rect, color: palette.textPrimary, size: 11)
        }

        // 标尺开关（直线工具）：固定标题「标尺」+ 拨动开关（开启时轨道填实、圆钮拨到右侧），点一下开关
        if let rect = layout.measureButtonRect {
            if state.hoveredItem == .measureToggle {
                drawIconButtonBackground(rect, isHovered: true, cornerRadius: 5, palette: palette)
            }
            drawMeasureSwitch(in: rect, isOn: state.isMeasure, palette: palette)
        }

        // 大小滑块（线宽 1–20 / 字号 8–72 / 打码大小 4–40，可拖；纯色色块不显示）
        if let track = layout.sliderTrackRect {
            let trackPath = NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2)
            palette.trackFillColor.setFill()
            trackPath.fill()

            let range = ToolStyleStore.sliderRange(for: state.styleKind)
            let t = (style.lineWidth - range.lowerBound) / (range.upperBound - range.lowerBound)
            let clampedT = min(max(t, 0), 1)
            let knobX = track.minX + track.width * clampedT

            if clampedT > 0 {
                let fillRect = CGRect(x: track.minX, y: track.minY, width: knobX - track.minX, height: track.height)
                style.color.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2).fill()
            }

            let knob = NSBezierPath(ovalIn: CGRect(x: knobX - 7, y: track.midY - 7, width: 14, height: 14))
            // 圆钮统一白底 + 深描边：深浅两套面板上都立得住
            NSColor.white.setFill()
            knob.fill()
            NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
            knob.lineWidth = palette.options.increaseContrast ? 1.5 : 1
            knob.stroke()

            if let rect = layout.sliderValueRect {
                drawCenteredText(formatLineWidth(style.lineWidth), in: rect,
                                 color: palette.textSecondary, size: 11)
            }
        }
    }

    /// 标尺开关：固定标题「标尺」+ 拨动开关（轨道 26×14，开启时轨道填实、圆钮拨到右侧）。
    /// 标题不随开关变字——开关看的是圆钮位置和轨道填充，不是按钮文字。
    private static func drawMeasureSwitch(in rect: CGRect, isOn: Bool, palette: PanelStyle.Palette) {
        let title = MeasureAnnotation.switchTitle
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: palette.textPrimary
        ]
        let titleString = NSAttributedString(string: title, attributes: titleAttributes)
        let titleSize = titleString.size()
        let trackWidth: CGFloat = 26
        let trackHeight: CGFloat = 14
        let gap: CGFloat = 4
        let groupWidth = titleSize.width + gap + trackWidth
        let startX = rect.midX - groupWidth / 2

        titleString.draw(at: CGPoint(x: startX, y: rect.midY - titleSize.height / 2))

        let trackRect = CGRect(x: startX + titleSize.width + gap,
                               y: rect.midY - trackHeight / 2,
                               width: trackWidth, height: trackHeight)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2)
        if isOn {
            palette.activeFillColor.setFill()
            track.fill()
        } else {
            palette.trackFillColor.setFill()
            track.fill()
            palette.textSecondary.setStroke()
            track.lineWidth = 1
            track.stroke()
        }

        // 圆钮：开启时贴右（黑），关闭时贴左（浅灰）
        let knobInset: CGFloat = 1.5
        let knobDiameter = trackHeight - knobInset * 2
        let knobX = isOn ? trackRect.maxX - knobInset - knobDiameter : trackRect.minX + knobInset
        let knobRect = CGRect(x: knobX, y: trackRect.midY - knobDiameter / 2,
                              width: knobDiameter, height: knobDiameter)
        let knob = NSBezierPath(ovalIn: knobRect)
        (isOn ? palette.textOnActive : palette.textSecondary).setFill()
        knob.fill()
    }

    /// 文本装饰三枚小图标（背景 / 边框 / 阴影）：用 T 字形 + 装饰提示，不依赖 SF Symbols 可用性
    private static func drawTextDecorationIcon(_ item: SelectionToolbarItem, in rect: CGRect, color: NSColor) {
        let cx = rect.midX, cy = rect.midY
        func tPath(dx: CGFloat = 0, dy: CGFloat = 0, scale: CGFloat = 1) -> NSBezierPath {
            let h = 4 * scale
            let p = NSBezierPath()
            p.lineWidth = 1.6 * max(scale, 0.8)
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.move(to: CGPoint(x: cx - h + dx, y: cy + h + dy))
            p.line(to: CGPoint(x: cx + h + dx, y: cy + h + dy))
            p.move(to: CGPoint(x: cx + dx, y: cy + h + dy))
            p.line(to: CGPoint(x: cx + dx, y: cy - h - 0.5 + dy))
            return p
        }
        switch item {
        case .textBackground:
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 3, yRadius: 3)
            color.withAlphaComponent(0.28).setFill()
            box.fill()
            color.setStroke()
            tPath(scale: 0.82).stroke()
        case .textBorder:
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 3, yRadius: 3)
            box.lineWidth = 1.2
            color.setStroke()
            box.stroke()
            tPath(scale: 0.7).stroke()
        case .textShadow:
            color.withAlphaComponent(0.45).setStroke()
            tPath(dx: 1.4, dy: -1.4, scale: 0.82).stroke()
            color.setStroke()
            tPath(scale: 0.82).stroke()
        default:
            break
        }
    }

    /// 图标按钮底色：常态 0.15 / 悬停 0.32 / 不可用 0.06（只影响视觉，不改点击命中）
    private static func drawIconButtonBackground(_ rect: CGRect, isHovered: Bool, isEnabled: Bool = true,
                                                cornerRadius: CGFloat = PanelStyle.buttonCornerRadius,
                                                palette: PanelStyle.Palette = PanelStyle.currentPalette) {
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        if !isEnabled {
            palette.disabledFillColor.setFill()
        } else if isHovered {
            palette.buttonHoverFillColor.setFill()
        } else {
            palette.buttonFillColor.setFill()
        }
        path.fill()
        if palette.options.increaseContrast {
            palette.borderColor.withAlphaComponent(0.45).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    // MARK: - 选中圈 / 彩虹环（主题强调色，不依赖深 / 浅色面板）

    /// 选中圈：主题强调色、半透明深色垫底（浅 / 深面板上都立得住；Increase Contrast 加粗）
    private static func drawSelectionRing(in rect: CGRect, palette: PanelStyle.Palette) {
        // 垫底：先把深色半透明圈描在下面，浅色面板上强调色边也有对比
        let underlay = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        underlay.lineWidth = (palette.options.increaseContrast ? SelectionAccentColor.contrastRingWidth
            : SelectionAccentColor.ringWidth) + 1.6
        NSColor(calibratedWhite: 0, alpha: 0.38).setStroke()
        underlay.stroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = palette.options.increaseContrast ? SelectionAccentColor.contrastRingWidth
            : SelectionAccentColor.ringWidth
        SelectionAccentColor.accent.setStroke()
        ring.stroke()
    }

    /// 工具栏自定义颜色按钮的彩虹环：按色相分段用 `rgbFromHSV` 画（48 段），不引入新框架。
    /// 色盘打开时环更粗并外加一圈主题强调色。
    private static func drawRainbowRing(in rect: CGRect, active: Bool, palette: PanelStyle.Palette) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerRadius = min(rect.width, rect.height) / 2 - 0.5
        let thickness: CGFloat = palette.options.increaseContrast ? 2.6 : (active ? 2.6 : 1.9)
        let ringRadius = outerRadius - thickness / 2
        let segments = SelectionAccentColor.rainbowSegmentCount
        let step = 360.0 / CGFloat(segments)
        for index in 0..<segments {
            let start = CGFloat(index) * step - 90
            let end = start + step + 1.2   // 段间轻微重叠，避免接缝露底
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: ringRadius, startAngle: start, endAngle: end)
            arc.lineWidth = thickness
            arc.lineCapStyle = .butt
            SelectionAccentColor.rainbowColor(at: index).setStroke()
            arc.stroke()
        }
        if active {
            let halo = NSBezierPath(ovalIn: rect.insetBy(dx: 0.3, dy: 0.3))
            halo.lineWidth = 1.4
            SelectionAccentColor.accent.setStroke()
            halo.stroke()
        }
    }

    // MARK: - 色盘面板

    static func drawPicker(_ layout: SelectionPickerLayout, hue: CGFloat, saturation: CGFloat, value: CGFloat,
                           recentColors: [NSColor] = [], styleCombos: [PickerComboSwatch] = [],
                           presets: [NSColor] = PickerPresetPalette.colors,
                           currentColor: NSColor? = nil) {
        // 底板：与工具栏 / 通知统一的面板外观
        let palette = PanelStyle.currentPalette
        PanelStyle.fillPanel(in: layout.frame, palette: palette)

        // 多彩预设色块（一排 12 个）：点一下套用并收起色盘；当前色对应块用主题强调色圈出
        for (index, rect) in layout.presetSwatchRects.enumerated() where presets.indices.contains(index) {
            let color = presets[index]
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.setFill()
            dot.fill()
            let outline = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            outline.lineWidth = SelectionAccentColor.neutralOutlineWidth
            SelectionAccentColor.neutralOutline.setStroke()
            outline.stroke()
            if let currentColor, ToolStyleStore.colorsEqual(color, currentColor) {
                drawSelectionRing(in: rect, palette: palette)
            }
        }

        // 本工具常用样式胶囊：色点 + 大小文字，点一下同时套颜色和大小
        for (index, rect) in layout.styleComboRects.enumerated() where styleCombos.indices.contains(index) {
            let combo = styleCombos[index]
            drawIconButtonBackground(rect, isHovered: false, cornerRadius: 5, palette: palette)
            let dotSide: CGFloat = 10
            let dotRect = CGRect(x: rect.minX + 4, y: rect.midY - dotSide / 2, width: dotSide, height: dotSide)
            combo.color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            let ring = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            palette.borderColor.withAlphaComponent(0.5).setStroke()
            ring.stroke()
            let textRect = CGRect(x: dotRect.maxX + 2, y: rect.minY,
                                  width: rect.maxX - dotRect.maxX - 2 - 3, height: rect.height)
            drawCenteredText(formatLineWidth(combo.size), in: textRect, color: palette.textSecondary, size: 10)
        }

        // 常用色色块：面板底部一行，点一下套用；当前色对应块用主题强调色圈出
        for (index, rect) in layout.recentSwatchRects.enumerated() where recentColors.indices.contains(index) {
            let color = recentColors[index]
            let dot = NSBezierPath(ovalIn: rect)
            color.setFill()
            dot.fill()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            SelectionAccentColor.neutralOutline.setStroke()
            ring.stroke()
            if let currentColor, ToolStyleStore.colorsEqual(color, currentColor) {
                drawSelectionRing(in: rect, palette: palette)
            }
        }

        // 色相-饱和度圆盘
        if let image = wheelImage {
            image.draw(in: layout.wheelRect)
        }

        // 圆盘上的当前位置圈：主题强调色外圈 + 白圈（任意色相上都看得清）
        let center = layout.wheelCenter
        let radius = layout.wheelRadius
        let angle = hue * 2 * .pi
        let markerPoint = CGPoint(
            x: center.x + cos(angle) * saturation * radius,
            y: center.y + sin(angle) * saturation * radius
        )
        let marker = NSBezierPath(ovalIn: CGRect(x: markerPoint.x - 6.5, y: markerPoint.y - 6.5,
                                                 width: 13, height: 13))
        marker.lineWidth = palette.options.increaseContrast ? SelectionAccentColor.contrastRingWidth
            : SelectionAccentColor.ringWidth
        SelectionAccentColor.accent.setStroke()
        marker.stroke()
        let markerInner = NSBezierPath(ovalIn: CGRect(x: markerPoint.x - 4.5, y: markerPoint.y - 4.5,
                                                      width: 9, height: 9))
        markerInner.lineWidth = 1.5
        NSColor.white.setStroke()
        markerInner.stroke()

        // 明度条（上亮下暗）
        let valueRect = layout.valueRect
        let steps = max(1, Int(valueRect.height))
        for step in 0..<steps {
            let v = 1 - (CGFloat(step) + 0.5) / CGFloat(steps)
            let rgb = AnnotationGeometry.rgbFromHSV(h: hue, s: saturation, v: v)
            NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).setFill()
            NSBezierPath(rect: CGRect(x: valueRect.minX, y: valueRect.maxY - CGFloat(step) - 1,
                                      width: valueRect.width, height: 1)).fill()
        }
        // 明度条上的位置线
        let knobY = valueRect.minY + valueRect.height * value
        let knob = NSBezierPath()
        knob.move(to: CGPoint(x: valueRect.minX - 3, y: knobY))
        knob.line(to: CGPoint(x: valueRect.maxX + 3, y: knobY))
        knob.lineWidth = 2
        NSColor.white.setStroke()
        knob.stroke()
    }

    /// 色相-饱和度圆盘（角度 = 色相，半径 = 饱和度）；按 200×200 像素生成一次并缓存
    private static let wheelImage: NSImage? = makeWheelImage()

    private static func makeWheelImage() -> NSImage? {
        let diameter = 200
        var pixels = [UInt8](repeating: 0, count: diameter * diameter * 4)
        let center = (CGFloat(diameter) - 1) / 2
        let radius = CGFloat(diameter) / 2 - 1

        for row in 0..<diameter {
            let y = CGFloat(diameter - 1 - row) - center      // 视图坐标 y 向上
            for col in 0..<diameter {
                let x = CGFloat(col) - center
                let dist = (x * x + y * y).squareRoot()
                let offset = (row * diameter + col) * 4
                if dist <= radius {
                    var hue = atan2(y, x) / (2 * .pi)
                    if hue < 0 { hue += 1 }
                    let sat = min(dist / radius, 1)
                    let rgb = AnnotationGeometry.rgbFromHSV(h: hue, s: sat, v: 1)
                    pixels[offset] = UInt8(max(0, min(255, (rgb.r * 255).rounded())))
                    pixels[offset + 1] = UInt8(max(0, min(255, (rgb.g * 255).rounded())))
                    pixels[offset + 2] = UInt8(max(0, min(255, (rgb.b * 255).rounded())))
                    pixels[offset + 3] = 255
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                  width: diameter,
                  height: diameter,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: diameter * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: CGSize(width: 100, height: 100))
    }

    // MARK: - 图标

    /// 工具图标：方框 / 椭圆 / 箭头 / 直线 / 画笔 / 文本 T / 马赛克棋盘格，用贝塞尔画，不依赖字体符号
    private static func drawToolIcon(_ tool: AnnotationTool, in rect: CGRect, color: NSColor) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        switch tool {
        case .rectangle:
            let box = CGRect(x: center.x - 7, y: center.y - 5.5, width: 14, height: 11)
            path.appendRect(box)
        case .ellipse:
            let box = CGRect(x: center.x - 7, y: center.y - 5.5, width: 14, height: 11)
            path.appendOval(in: box)
        case .arrow:
            let tail = CGPoint(x: center.x - 7, y: center.y - 6)
            let tip = CGPoint(x: center.x + 7, y: center.y + 6)
            path.move(to: tail)
            path.line(to: tip)
            if let head = AnnotationGeometry.arrowHeadPoints(from: tail, to: tip, lineWidth: 1.6) {
                path.move(to: head.left)
                path.line(to: tip)
                path.line(to: head.right)
            }
        case .line:
            // 一条斜线 + 两端端点圆点（和箭头区分：没有箭头头部）
            let start = CGPoint(x: center.x - 7, y: center.y - 6)
            let end = CGPoint(x: center.x + 7, y: center.y + 6)
            path.move(to: start)
            path.line(to: end)
            color.setStroke()
            path.stroke()
            let dots = NSBezierPath()
            for point in [start, end] {
                dots.appendOval(in: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
            }
            color.setFill()
            dots.fill()
            return
        case .brush:
            // 一笔波浪
            path.move(to: CGPoint(x: center.x - 8, y: center.y - 3))
            path.curve(to: CGPoint(x: center.x + 1, y: center.y + 1),
                       controlPoint1: CGPoint(x: center.x - 4, y: center.y + 7),
                       controlPoint2: CGPoint(x: center.x - 2, y: center.y - 6))
            path.curve(to: CGPoint(x: center.x + 8, y: center.y + 3),
                       controlPoint1: CGPoint(x: center.x + 4, y: center.y + 6),
                       controlPoint2: CGPoint(x: center.x + 5, y: center.y + 4))
        case .highlighter:
            // 半透明斜向荧光笔粗划
            let marker = NSBezierPath()
            marker.lineWidth = 6
            marker.lineCapStyle = .round
            marker.move(to: CGPoint(x: center.x - 7, y: center.y - 3))
            marker.line(to: CGPoint(x: center.x + 7, y: center.y + 3))
            color.withAlphaComponent(0.45).setStroke()
            marker.stroke()
            return
        case .step:
            // 圆圈 + 数字 1
            let circle = NSBezierPath(ovalIn: CGRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14))
            circle.lineWidth = 1.8
            color.setStroke()
            circle.stroke()
            let one = NSBezierPath()
            one.lineWidth = 1.8
            one.lineCapStyle = .round
            one.move(to: CGPoint(x: center.x - 1.5, y: center.y + 3))
            one.line(to: CGPoint(x: center.x, y: center.y + 4.5))
            one.line(to: CGPoint(x: center.x, y: center.y - 4))
            one.move(to: CGPoint(x: center.x - 2.5, y: center.y - 4))
            one.line(to: CGPoint(x: center.x + 2.5, y: center.y - 4))
            color.setStroke()
            one.stroke()
            return
        case .text:
            // 字母 T
            path.move(to: CGPoint(x: center.x - 6, y: center.y + 5.5))
            path.line(to: CGPoint(x: center.x + 6, y: center.y + 5.5))
            path.move(to: CGPoint(x: center.x, y: center.y + 5.5))
            path.line(to: CGPoint(x: center.x, y: center.y - 6))
        case .mosaic:
            // 棋盘格小方块
            let cells: [(CGFloat, CGFloat)] = [(0, 0), (2, 0), (1, 1), (0, 2), (2, 2)]
            let cellSide: CGFloat = 4
            let originX = center.x - 7
            let originY = center.y - 7
            for (ix, iy) in cells {
                path.appendRect(CGRect(x: originX + ix * 5, y: originY + iy * 5, width: cellSide, height: cellSide))
            }
            color.setFill()
            path.fill()
            return
        case .eraser:
            // 橡皮擦「正在擦」：斜放的橡皮块（端部一道分界）+ 左侧刚被它压住的波浪笔迹 + 右侧淡出的两小段残迹
            let eraserCenter = CGPoint(x: center.x + 1.3, y: center.y + 2.2)
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.translateBy(x: eraserCenter.x, y: eraserCenter.y)
                ctx.rotate(by: 45 * CGFloat.pi / 180)
                let body = NSBezierPath(roundedRect: CGRect(x: -6.2, y: -3.4, width: 12.4, height: 6.8),
                                        xRadius: 1.8, yRadius: 1.8)
                body.lineWidth = 1.6
                body.lineJoinStyle = .round
                color.setStroke()
                body.stroke()
                let divider = NSBezierPath()
                divider.lineWidth = 1.6
                divider.lineCapStyle = .round
                divider.move(to: CGPoint(x: -2.8, y: -3.4))
                divider.line(to: CGPoint(x: -2.8, y: 3.4))
                divider.stroke()
                ctx.restoreGState()
            }
            // 波浪笔迹：橡皮左下方那一段（还没擦到的）
            let stroke = NSBezierPath()
            stroke.lineWidth = 1.7
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round
            stroke.move(to: CGPoint(x: center.x - 9, y: center.y - 4.5))
            stroke.curve(to: CGPoint(x: center.x - 3.5, y: center.y - 4.5),
                         controlPoint1: CGPoint(x: center.x - 7.5, y: center.y - 8.3),
                         controlPoint2: CGPoint(x: center.x - 5, y: center.y - 0.7))
            color.setStroke()
            stroke.stroke()
            // 被擦掉的部分：右侧两小段，越远越淡
            for (index, (x0, x1)) in [(3.5, 5.6), (7.6, 8.8)].enumerated() {
                let fade = NSBezierPath()
                fade.lineWidth = 1.7
                fade.lineCapStyle = .round
                fade.move(to: CGPoint(x: center.x + x0, y: center.y - 4.5))
                fade.line(to: CGPoint(x: center.x + x1, y: center.y - 4.5))
                color.withAlphaComponent(index == 0 ? 0.45 : 0.25).setStroke()
                fade.stroke()
            }
            return
        }
        color.setStroke()
        path.stroke()
    }

    /// 长截图图标：竖长圆角页面 + 页内向下箭头 + 右侧滚动条滑块（表示「页面还能往下滚」，区别于「保存」的箭头+托盘）
    private static func drawLongCaptureIcon(in rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let page = NSBezierPath(roundedRect: CGRect(x: cx - 7, y: cy - 8, width: 11, height: 16),
                                xRadius: 2, yRadius: 2)
        page.lineWidth = 1.7
        color.setStroke()
        page.stroke()

        // 滚动条：浅轨道 + 靠上的白色滑块
        let track = NSBezierPath(roundedRect: CGRect(x: cx + 5.6, y: cy - 4, width: 1.4, height: 8),
                                 xRadius: 0.7, yRadius: 0.7)
        color.withAlphaComponent(0.3).setFill()
        track.fill()
        let thumb = NSBezierPath(roundedRect: CGRect(x: cx + 5, y: cy - 4, width: 2.6, height: 3.6),
                                 xRadius: 1.3, yRadius: 1.3)
        color.setFill()
        thumb.fill()

        // 页内向下箭头（滚动方向）
        let arrow = NSBezierPath()
        arrow.lineWidth = 1.7
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.move(to: CGPoint(x: cx - 1.5, y: cy + 4))
        arrow.line(to: CGPoint(x: cx - 1.5, y: cy - 3.6))
        arrow.move(to: CGPoint(x: cx - 4.2, y: cy - 0.8))
        arrow.line(to: CGPoint(x: cx - 1.5, y: cy - 3.6))
        arrow.line(to: CGPoint(x: cx + 1.2, y: cy - 0.8))
        arrow.stroke()
    }

    /// 下载图标：向下箭头 + 底部托盘（保存按钮）
    private static func drawDownloadIcon(in rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        // 竖杆 + 箭头
        path.move(to: CGPoint(x: cx, y: cy + 6))
        path.line(to: CGPoint(x: cx, y: cy - 2.5))
        path.move(to: CGPoint(x: cx - 4, y: cy + 2))
        path.line(to: CGPoint(x: cx, y: cy - 2.5))
        path.line(to: CGPoint(x: cx + 4, y: cy + 2))
        // 托盘（U 形）
        path.move(to: CGPoint(x: cx - 7, y: cy - 3.5))
        path.line(to: CGPoint(x: cx - 7, y: cy - 6.5))
        path.line(to: CGPoint(x: cx + 7, y: cy - 6.5))
        path.line(to: CGPoint(x: cx + 7, y: cy - 3.5))
        color.setStroke()
        path.stroke()
    }

    /// 水印图标：水滴（SF Symbol `drop`；系统没有该符号时退回手绘一颗水滴，保证按钮不空白）
    private static func drawWatermarkIcon(in rect: CGRect, color: NSColor) {
        if NSImage(systemSymbolName: "drop", accessibilityDescription: nil) != nil {
            drawSymbol("drop", in: rect, color: color)
            return
        }
        let cx = rect.midX
        let cy = rect.midY
        let path = NSBezierPath()
        path.move(to: CGPoint(x: cx, y: cy + 7))
        path.curve(to: CGPoint(x: cx - 5.5, y: cy - 2),
                   controlPoint1: CGPoint(x: cx - 1.5, y: cy + 3),
                   controlPoint2: CGPoint(x: cx - 5.5, y: cy + 1))
        path.curve(to: CGPoint(x: cx, y: cy - 7.5),
                   controlPoint1: CGPoint(x: cx - 5.5, y: cy - 5.5),
                   controlPoint2: CGPoint(x: cx - 3, y: cy - 7.5))
        path.curve(to: CGPoint(x: cx + 5.5, y: cy - 2),
                   controlPoint1: CGPoint(x: cx + 3, y: cy - 7.5),
                   controlPoint2: CGPoint(x: cx + 5.5, y: cy - 5.5))
        path.curve(to: CGPoint(x: cx, y: cy + 7),
                   controlPoint1: CGPoint(x: cx + 5.5, y: cy + 1),
                   controlPoint2: CGPoint(x: cx + 1.5, y: cy + 3))
        path.close()
        color.setFill()
        path.fill()
    }

    /// 用 SF Symbols 画符号图标并染色（撤销 / 重做）
    private static func drawSymbol(_ name: String, in rect: CGRect, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let drawRect = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height)
        image.draw(in: drawRect)
    }

    private static func drawCenteredText(_ text: String, in rect: CGRect, color: NSColor, size: CGFloat = 12) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()
        attributed.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
    }
}
