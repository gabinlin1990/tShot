import Cocoa

private let tb = TestBed("ToolbarLayoutTests.swift")

// 三期：工具栏布局（ SelectionToolbarLayout / SelectionPickerLayout ）纯几何单测

func runToolbarLayoutTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let tools: [AnnotationTool] = [.rectangle, .arrow, .brush, .text, .mosaic]
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let selection = CGRect(x: 300, y: 300, width: 200, height: 150)

    // MARK: 1) 选区无效 → nil
    tb.expect(SelectionToolbarLayout.make(selection: .null, bounds: bounds, showsAttributes: false,
                                        styleKind: .rectangle, toolCount: 5, colorCount: 5) == nil, "空选区 → nil")
    tb.expect(SelectionToolbarLayout.make(selection: CGRect(x: 0, y: 0, width: 1, height: 1), bounds: bounds,
                                        showsAttributes: false, styleKind: .rectangle, toolCount: 5, colorCount: 5) == nil,
            "太小的选区 → nil")

    // MARK: 2) 基本布局（属性区收起，方框）

    let base = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: false,
                                           styleKind: .rectangle, toolCount: 5, colorCount: 5)
    guard let layout = base else {
        tb.expect(false, "有效选区应能算出布局")
        return tb.failures
    }
    tb.expectEqual(layout.toolRects.count, 5, "5 个工具按钮")
    tb.expectClose(layout.frame.maxY, selection.minY - 8, "默认贴在选区下方 8 点")
    tb.expectClose(layout.frame.minX, selection.minX, "默认左对齐选区")
    // toolsWidth=5*30+4*4=166; rightWidth=30*9+4*8=302（水印+贴图+OCR+选字+长截图+撤销+重做+保存+确认）; content=166+16+302=484; +padding*2=500
    tb.expectClose(layout.frame.width, 500, "属性区收起时宽 500")
    tb.expectClose(layout.frame.height, 36, "单行高 6+24+6=36")
    tb.expect(layout.colorRects.isEmpty && layout.customColorRect == nil, "属性区收起 → 没有颜色区")
    tb.expect(layout.fontButtonRect == nil && layout.typeButtonRect == nil, "属性区收起 → 没有字体/类型按钮")
    tb.expect(layout.sliderTrackRect == nil && layout.sliderValueRect == nil, "属性区收起 → 没有滑块")
    // 工具按钮同一行、等距
    tb.expectEqual(layout.toolRects[0].midY, layout.toolRects[4].midY, "工具按钮同一行")
    tb.expectClose(layout.toolRects[1].minX - layout.toolRects[0].maxX, 4, "工具按钮间距 4")
    // 右侧按钮次序：… [longCapture][undo][redo] … [save][confirm]
    tb.expectClose(layout.confirmRect.maxX, layout.frame.maxX - 8, "✓ 贴右内边距")
    tb.expectClose(layout.saveRect.maxX, layout.confirmRect.minX - 4, "保存紧挨 ✓ 左边（间隔 4）")
    tb.expectClose(layout.redoRect.maxX, layout.saveRect.minX - 4, "重做在保存左边")
    tb.expectClose(layout.undoRect.maxX, layout.redoRect.minX - 4, "撤销在重做左边")
    tb.expectClose(layout.longCaptureRect.maxX, layout.undoRect.minX - 4, "长截图按钮在撤销左边（间隔 4）")
    tb.expectClose(layout.liveTextRect.maxX, layout.longCaptureRect.minX - 4, "选字按钮在长截图左边（间隔 4）")
    tb.expectClose(layout.ocrRect.maxX, layout.liveTextRect.minX - 4, "OCR 按钮在选字左边（间隔 4）")
    tb.expectClose(layout.pinRect.maxX, layout.ocrRect.minX - 4, "贴图按钮在 OCR 左边（间隔 4）")
    tb.expectClose(layout.watermarkRect.maxX, layout.pinRect.minX - 4, "水印按钮在贴图左边（间隔 4）")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.watermarkRect.midX, y: layout.watermarkRect.midY), tools: tools),
                   .watermark, "点水印按钮 → watermark")
    tb.expectEqual(layout.rect(for: .watermark, tools: tools), layout.watermarkRect, "watermark rect 走命中矩形")
    tb.expect(layout.undoRect.minX > layout.toolRects[4].maxX, "工具区与右侧按钮不重叠")

    // MARK: 3) 贴边：下方放不下 → 翻到选区上方；右侧放不下 → 夹回视图内

    let nearBottom = SelectionToolbarLayout.make(
        selection: CGRect(x: 300, y: 20, width: 200, height: 100), bounds: bounds,
        showsAttributes: false, styleKind: .rectangle, toolCount: 5, colorCount: 5
    )
    tb.expect(nearBottom != nil, "底部选区也能布局")
    tb.expectClose(nearBottom!.frame.minY, 128, "下方放不下 → 翻到选区上方 8 点（120+8）")

    let nearRight = SelectionToolbarLayout.make(
        selection: CGRect(x: 950, y: 300, width: 40, height: 100), bounds: bounds,
        showsAttributes: false, styleKind: .rectangle, toolCount: 5, colorCount: 5
    )
    tb.expect(nearRight != nil, "贴右选区也能布局")
    tb.expectClose(nearRight!.frame.maxX, bounds.width - 8, "右侧放不下 → 夹到视图内（右边距 8）")
    tb.expect(nearRight!.frame.minX >= 8, "左边距不小于 8")

    // MARK: 4) 属性区展开：双行、高度、各工具专属按钮

    let textLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                 styleKind: .text, toolCount: 5, colorCount: 5)
    guard let t = textLayout else { tb.expect(false, "文本工具应能布局"); return tb.failures }
    tb.expectClose(t.frame.height, 64, "属性区展开 → 高 6+24+4+24+6=64")
    tb.expectEqual(t.colorRects.count, 5, "5 个预设色点")
    tb.expect(t.customColorRect != nil, "有「＋」色盘按钮")
    tb.expect(t.fontButtonRect != nil, "文本工具显示字体按钮")
    tb.expect(t.typeButtonRect == nil, "文本工具不显示马赛克类型按钮")
    tb.expect(t.opacityButtonRect != nil, "文本工具显示不透明度按钮")
    tb.expect(t.textBackgroundRect != nil && t.textBorderRect != nil && t.textShadowRect != nil,
              "文本工具显示背景 / 边框 / 阴影三个开关")
    tb.expect(t.sliderTrackRect != nil && t.sliderValueRect != nil, "有大小滑块与数值")
    tb.expect(t.toolRects[0].midY > t.colorRects[0].midY, "工具行在上、属性行在下")
    tb.expect(t.fontButtonRect!.midX > t.customColorRect!.midX, "字体按钮在色盘按钮右边")
    tb.expect(t.opacityButtonRect!.midX > t.fontButtonRect!.midX, "不透明度按钮在字体按钮右边")
    tb.expect(t.textBackgroundRect!.midX > t.opacityButtonRect!.midX, "背景开关在不透明度右边")
    tb.expect(t.textBorderRect!.minX > t.textBackgroundRect!.maxX, "边框开关在背景开关右边")
    tb.expect(t.textShadowRect!.minX > t.textBorderRect!.maxX, "阴影开关在边框开关右边")
    tb.expect(t.sliderTrackRect!.midX > t.textShadowRect!.midX, "滑块在文本装饰开关右边")
    tb.expectEqual(t.item(at: CGPoint(x: t.opacityButtonRect!.midX, y: t.opacityButtonRect!.midY), tools: tools),
                   .opacity, "点不透明度按钮 → opacity")
    tb.expectEqual(t.item(at: CGPoint(x: t.textBackgroundRect!.midX, y: t.textBackgroundRect!.midY), tools: tools),
                   .textBackground, "点背景开关 → textBackground")
    tb.expectEqual(t.item(at: CGPoint(x: t.textBorderRect!.midX, y: t.textBorderRect!.midY), tools: tools),
                   .textBorder, "点边框开关 → textBorder")
    tb.expectEqual(t.item(at: CGPoint(x: t.textShadowRect!.midX, y: t.textShadowRect!.midY), tools: tools),
                   .textShadow, "点阴影开关 → textShadow")
    tb.expectEqual(t.rect(for: .opacity, tools: tools), t.opacityButtonRect, "opacity rect 走命中矩形")
    tb.expectEqual(t.rect(for: .textBackground, tools: tools), t.textBackgroundRect, "textBackground rect")
    tb.expectEqual(t.rect(for: .textBorder, tools: tools), t.textBorderRect, "textBorder rect")
    tb.expectEqual(t.rect(for: .textShadow, tools: tools), t.textShadowRect, "textShadow rect")
    // attrsWidth=146+94+(6+50)+(6+26*3+4*2)+160=548；比 500 的工具行宽更大 → width=8+548+8=564
    tb.expectClose(t.frame.width, 564, "文本属性区宽 564（含不透明度 + 三个文本装饰开关）")

    let mosaicLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                   styleKind: .mosaic, toolCount: 5, colorCount: 5)
    guard let m = mosaicLayout else { tb.expect(false, "马赛克工具应能布局"); return tb.failures }
    tb.expect(m.colorRects.isEmpty && m.customColorRect == nil, "马赛克不显示颜色区（颜色对它无意义）")
    tb.expect(m.opacityButtonRect == nil, "马赛克不显示不透明度按钮（避免淡开暴露内容）")
    tb.expect(m.textBackgroundRect == nil && m.textBorderRect == nil && m.textShadowRect == nil,
              "马赛克不显示文本装饰开关")
    tb.expect(m.fontButtonRect == nil, "马赛克不显示字体按钮")
    tb.expect(m.typeButtonRect != nil, "马赛克显示类型按钮")
    tb.expect(m.sliderTrackRect != nil, "马赛克有格子大小滑块")
    tb.expectClose(m.frame.width, 500, "马赛克属性区宽 500（toolsRowWidth 更大）")

    // 高斯模糊：同属打码工具，保留类型按钮与滑块，不显示颜色圆点
    let blurLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                  styleKind: .mosaic, toolCount: 5, colorCount: 5,
                                                  redactionStyle: .gaussianBlur)
    guard let blur = blurLayout else { tb.expect(false, "高斯模糊应能布局"); return tb.failures }
    tb.expect(blur.colorRects.isEmpty && blur.customColorRect == nil, "高斯模糊不显示颜色区")
    tb.expect(blur.typeButtonRect != nil && blur.sliderTrackRect != nil, "高斯模糊显示类型按钮与滑块")

    // 纯色色块：显示颜色区（默认色点 + 色盘），不显示大小滑块，类型按钮仍在
    let solidLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                   styleKind: .mosaic, toolCount: 5, colorCount: 5,
                                                   redactionStyle: .solidFill)
    guard let solid = solidLayout else { tb.expect(false, "纯色色块应能布局"); return tb.failures }
    tb.expectEqual(solid.colorRects.count, 5, "纯色色块显示 5 个颜色圆点")
    tb.expect(solid.customColorRect != nil, "纯色色块有色盘按钮")
    tb.expect(solid.typeButtonRect != nil, "纯色色块显示类型按钮")
    tb.expect(solid.sliderTrackRect == nil && solid.sliderValueRect == nil && solid.sliderHitRect() == nil,
              "纯色色块不显示大小滑块与命中区")
    tb.expect(!solid.colorRects.isEmpty && solid.typeButtonRect!.minX > solid.customColorRect!.maxX,
              "纯色色块：类型按钮在颜色区右侧")
    tb.expectClose(solid.frame.width, 500, "纯色色块属性区宽 500（toolsRowWidth 更大）")

    let rectLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                  styleKind: .rectangle, toolCount: 5, colorCount: 5)
    guard let r = rectLayout else { tb.expect(false, "方框工具应能布局"); return tb.failures }
    tb.expectEqual(r.colorRects.count, 5, "方框显示 5 个色点")
    tb.expect(r.fontButtonRect == nil && r.typeButtonRect == nil, "方框不显示字体/类型按钮")
    tb.expect(r.opacityButtonRect != nil, "方框显示不透明度按钮")
    tb.expect(r.textBackgroundRect == nil && r.textBorderRect == nil && r.textShadowRect == nil,
              "方框不显示文本装饰开关")
    tb.expect(r.sliderTrackRect != nil, "方框有线宽滑块")
    tb.expectEqual(r.item(at: CGPoint(x: r.opacityButtonRect!.midX, y: r.opacityButtonRect!.midY), tools: tools),
                   .opacity, "方框点不透明度按钮 → opacity")

    // 箭头：不透明度 + 线型 + 箭头端数 + 滑块；直线只有线型（没有箭头端数）
    let arrowLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                  styleKind: .arrow, toolCount: 5, colorCount: 5)
    guard let arrow = arrowLayout else { tb.expect(false, "箭头工具应能布局"); return tb.failures }
    tb.expect(arrow.opacityButtonRect != nil && arrow.lineDashButtonRect != nil && arrow.arrowHeadButtonRect != nil,
              "箭头显示不透明度 / 线型 / 箭头端数按钮")
    tb.expect(arrow.fontButtonRect == nil && arrow.typeButtonRect == nil && arrow.textBackgroundRect == nil,
              "箭头不显示文本装饰 / 字体 / 类型按钮")
    tb.expect(arrow.opacityButtonRect!.midX > arrow.customColorRect!.midX, "箭头不透明度在色盘右边")
    tb.expect(arrow.lineDashButtonRect!.midX > arrow.opacityButtonRect!.midX, "线型按钮在不透明度右边")
    tb.expect(arrow.arrowHeadButtonRect!.midX > arrow.lineDashButtonRect!.midX, "箭头端数按钮在线型右边")
    tb.expect(arrow.sliderTrackRect!.midX > arrow.arrowHeadButtonRect!.midX, "滑块在箭头端数右边")
    tb.expectEqual(arrow.item(at: CGPoint(x: arrow.lineDashButtonRect!.midX, y: arrow.lineDashButtonRect!.midY),
                              tools: tools), .lineDash, "点线型按钮 → lineDash")
    tb.expectEqual(arrow.item(at: CGPoint(x: arrow.arrowHeadButtonRect!.midX, y: arrow.arrowHeadButtonRect!.midY),
                              tools: tools), .arrowHead, "点箭头端数按钮 → arrowHead")
    tb.expectEqual(arrow.rect(for: .lineDash, tools: tools), arrow.lineDashButtonRect, "lineDash rect")
    tb.expectEqual(arrow.rect(for: .arrowHead, tools: tools), arrow.arrowHeadButtonRect, "arrowHead rect")
    // attrsWidth=146+56+60+54+160=476 > toolsRowWidth 416 → width=8+476+8=492
    tb.expectClose(arrow.frame.width, 500, "箭头属性区宽 500（工具行宽 484 压过属性区 476）")

    let lineLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                 styleKind: .line, toolCount: 5, colorCount: 5)
    guard let lineL = lineLayout else { tb.expect(false, "直线工具应能布局"); return tb.failures }
    tb.expect(lineL.lineDashButtonRect != nil, "直线显示线型按钮")
    tb.expect(lineL.arrowHeadButtonRect == nil, "直线不显示箭头端数按钮")
    tb.expect(lineL.measureButtonRect != nil, "直线显示「标尺」开关")
    tb.expect(arrow.measureButtonRect == nil, "箭头不显示「标尺」开关")
    tb.expect(lineL.measureButtonRect!.midX > lineL.lineDashButtonRect!.midX, "标尺开关在线型右边")
    tb.expect(lineL.sliderTrackRect!.midX > lineL.measureButtonRect!.midX, "滑块在标尺开关右边")
    tb.expectEqual(lineL.item(at: CGPoint(x: lineL.measureButtonRect!.midX, y: lineL.measureButtonRect!.midY),
                              tools: tools), .measureToggle, "点标尺开关 → measureToggle")
    tb.expectEqual(lineL.rect(for: .measureToggle, tools: tools), lineL.measureButtonRect,
                   "measureToggle rect")
    tb.expect(lineL.opacityButtonRect != nil && lineL.sliderTrackRect != nil, "直线显示不透明度与滑块")
    // attrsWidth=146（色点）+56（不透明度）+60（线型 6+54）+90（标尺开关 6+84）+160（滑块）=512，
    // 比工具行宽（5 工具 + 右侧 8 按钮 = 450）更大 → width = 8 + 512 + 8 = 528
    tb.expectClose(lineL.frame.width, 528, "直线属性区宽 528（多出「标尺」开关）")
    tb.expect(layout.lineDashButtonRect == nil && layout.arrowHeadButtonRect == nil, "方框不显示线型 / 箭头端数")

    // MARK: 5) 命中：各按钮 / 色点 / 滑块加宽区

    tb.expectEqual(layout.item(at: CGPoint(x: layout.confirmRect.midX, y: layout.confirmRect.midY), tools: tools), .confirm, "点 ✓ → confirm")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.saveRect.midX, y: layout.saveRect.midY), tools: tools), .save, "点保存 → save")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.undoRect.midX, y: layout.undoRect.midY), tools: tools), .undo, "点撤销 → undo")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.longCaptureRect.midX, y: layout.longCaptureRect.midY), tools: tools), .longCapture, "点长截图 → longCapture")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.pinRect.midX, y: layout.pinRect.midY), tools: tools), .pin, "点贴图 → pin")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.ocrRect.midX, y: layout.ocrRect.midY), tools: tools), .ocr, "点 OCR → ocr")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.liveTextRect.midX, y: layout.liveTextRect.midY), tools: tools), .liveText, "点选字 → liveText")
    tb.expectEqual(layout.rect(for: .liveText, tools: tools), layout.liveTextRect, "liveText rect 走命中矩形")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.redoRect.midX, y: layout.redoRect.midY), tools: tools), .redo, "点重做 → redo")
    tb.expectEqual(layout.item(at: CGPoint(x: layout.toolRects[2].midX, y: layout.toolRects[2].midY), tools: tools), .tool(.brush),
                 "点第 3 个工具 → brush")
    let gapPoint = CGPoint(x: layout.toolRects[4].maxX + 8, y: layout.toolRects[0].midY)
    tb.expect(layout.item(at: gapPoint, tools: tools) == nil, "点在工具区与右侧按钮之间的空白 → nil")
    tb.expect(layout.item(at: CGPoint(x: 5, y: 5), tools: tools) == nil, "点在外面 → nil")

    tb.expectEqual(t.item(at: CGPoint(x: t.colorRects[1].midX, y: t.colorRects[1].midY), tools: tools), .color(1), "点第 2 个色点 → color(1)")
    tb.expectEqual(t.item(at: CGPoint(x: t.customColorRect!.midX, y: t.customColorRect!.midY), tools: tools), .customColor, "点＋ → customColor")
    tb.expectEqual(t.item(at: CGPoint(x: t.fontButtonRect!.midX, y: t.fontButtonRect!.midY), tools: tools), .font, "点字体按钮 → font")
    tb.expectEqual(m.item(at: CGPoint(x: m.typeButtonRect!.midX, y: m.typeButtonRect!.midY), tools: tools), .mosaicType, "点类型按钮 → mosaicType")

    tb.expect(t.sliderHitRect() != nil, "有滑块 → 有加宽命中区")
    let track = t.sliderTrackRect!
    tb.expect(t.sliderHitRect()!.contains(CGPoint(x: track.midX, y: track.midY + 10)), "滑块轨道上方 10 点仍可点中（加宽容差）")
    tb.expect(!t.sliderHitRect()!.contains(CGPoint(x: track.midX, y: track.midY + 20)), "离轨道太远（20 点）不算命中")
    tb.expect(layout.sliderHitRect() == nil, "没有滑块 → 没有命中区")

    // MARK: 5.5) 交互项 → 命中矩形（悬停说明气泡定位用）

    tb.expectEqual(layout.rect(for: .tool(.brush), tools: tools), layout.toolRects[2],
                 "第 3 个工具命中矩形 = toolRects[2]")
    tb.expectEqual(layout.rect(for: .confirm, tools: tools), layout.confirmRect, "确认按钮命中矩形")
    tb.expect(layout.rect(for: .font, tools: tools) == nil, "属性区收起时字体按钮没有矩形")
    tb.expectEqual(t.rect(for: .font, tools: tools), t.fontButtonRect, "文本工具：字体按钮矩形")
    tb.expectEqual(t.rect(for: .color(1), tools: tools), t.colorRects[1], "预设色点命中矩形")
    tb.expect(t.rect(for: .color(99), tools: tools) == nil, "越界色点 → nil")
    tb.expectEqual(m.rect(for: .mosaicType, tools: tools), m.typeButtonRect, "马赛克工具：类型按钮矩形")

    // MARK: 6) 色盘布局：贴在工具栏下方；放不下翻到上方

    let picker = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40), bounds: bounds)
    tb.expectEqual(picker.frame.size, CGSize(width: 144, height: 120), "色盘面板 144×120")
    tb.expectClose(picker.frame.minX, 100, "色盘左对齐工具栏")
    tb.expectClose(picker.frame.minY, 146, "色盘贴在工具栏上方 6 点（100+40+6）")
    tb.expectClose(picker.wheelRadius, 50, "色轮半径 50")
    tb.expectClose(picker.wheelCenter.x, picker.frame.minX + 60, "色轮中心 x")
    tb.expect(picker.valueRect.minX > picker.wheelRect.maxX, "明度条在色轮右边")

    let pickerNearBottom = SelectionPickerLayout.make(
        toolbarFrame: CGRect(x: 900, y: 760, width: 190, height: 30), bounds: bounds
    )
    tb.expectClose(pickerNearBottom.frame.maxX, bounds.width - 8, "色盘贴右被夹回视图内")
    tb.expect(pickerNearBottom.frame.maxY <= 760 - 6, "下方放不下 → 色盘翻到工具栏上方")

    // MARK: 6.5) 色盘底部的最近用色色块行

    let pickerRecent = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                  bounds: bounds, recentCount: 3)
    tb.expectEqual(pickerRecent.frame.size, CGSize(width: 144, height: 142),
                   "有最近用色：色盘面板加高到 144×142")
    tb.expectEqual(pickerRecent.recentSwatchRects.count, 3, "3 条最近用色 → 3 个色块")
    tb.expectClose(pickerRecent.wheelRect.maxY, pickerRecent.frame.maxY - 10, "色轮仍贴面板顶部 10pt")
    tb.expect(pickerRecent.recentSwatchRects.allSatisfy { $0.maxY < pickerRecent.wheelRect.minY },
              "色块行在色轮下方")
    tb.expect(pickerRecent.recentSwatchRects.allSatisfy { pickerRecent.frame.contains($0) },
              "色块都在面板内")
    tb.expectClose(pickerRecent.recentSwatchRects[0].midX,
                   pickerRecent.frame.midX - (SelectionPickerLayout.recentSwatchSize
                                               + SelectionPickerLayout.recentSwatchSpacing),
                   "3 个色块整行居中")
    let pickerClamped = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                   bounds: bounds, recentCount: 99)
    tb.expectEqual(pickerClamped.recentSwatchRects.count, UsageRankingLimits.maxVisible,
                   "常用色色块最多 6 个")
    let pickerNoRecent = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                    bounds: bounds, recentCount: 0)
    tb.expectEqual(pickerNoRecent.recentSwatchRects.count, 0, "没有最近用色时不摆色块行")
    tb.expectEqual(pickerNoRecent.frame.size, CGSize(width: 144, height: 120),
                   "没有最近用色时面板仍是 144×120")

    // MARK: 6.6) 色盘里的本工具常用样式胶囊行

    let pickerCombos = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                  bounds: bounds, recentCount: 0, comboCount: 2)
    tb.expectEqual(pickerCombos.frame.size, CGSize(width: 144, height: 144),
                   "只有常用样式：色盘面板 144×144")
    tb.expectEqual(pickerCombos.styleComboRects.count, 2, "2 个常用样式 → 2 个胶囊")
    tb.expect(pickerCombos.recentSwatchRects.isEmpty, "没有常用色时不摆色块行")
    tb.expect(pickerCombos.styleComboRects.allSatisfy {
        $0.size == CGSize(width: SelectionPickerLayout.styleComboWidth, height: SelectionPickerLayout.styleComboHeight)
    }, "胶囊尺寸 = 38×18")
    tb.expect(pickerCombos.styleComboRects.allSatisfy { pickerCombos.frame.contains($0) }, "胶囊都在面板内")
    tb.expect(pickerCombos.styleComboRects.allSatisfy { $0.maxY < pickerCombos.wheelRect.minY },
              "胶囊在色轮下方")
    tb.expectClose(pickerCombos.styleComboRects[0].midX,
                   pickerCombos.frame.midX - (SelectionPickerLayout.styleComboWidth
                                              + SelectionPickerLayout.styleComboSpacing) / 2,
                   "2 个胶囊整行居中")
    let pickerBoth = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                bounds: bounds, recentCount: 2, comboCount: 3)
    tb.expectEqual(pickerBoth.frame.size, CGSize(width: 144, height: 166),
                   "常用色 + 常用样式两行：色盘面板 144×166")
    tb.expect(pickerBoth.recentSwatchRects.allSatisfy { $0.maxY < pickerBoth.styleComboRects[0].minY },
              "常用色行在常用样式胶囊下方")
    tb.expect(pickerBoth.styleComboRects.allSatisfy { $0.maxY < pickerBoth.wheelRect.minY },
              "常用样式胶囊在色轮下方")
    tb.expect(pickerBoth.styleComboRects.allSatisfy { pickerBoth.frame.contains($0) },
              "两行内容都在面板内")
    let pickerComboClamp = SelectionPickerLayout.make(toolbarFrame: CGRect(x: 100, y: 100, width: 400, height: 40),
                                                      bounds: bounds, recentCount: 0, comboCount: 99)
    tb.expectEqual(pickerComboClamp.styleComboRects.count, UsageHistory.maxDisplayedStyleCombos,
                   "常用样式胶囊最多 3 个")
    tb.expectEqual(PickerComboSwatch(key: StyleComboKey(color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
                                                        lineWidth: 4)).size, 4,
                   "PickerComboSwatch 从组合 key 取大小")

    // MARK: 7) 9 个工具（椭圆 / 直线加入）：整行宽度 + 窄屏不溢出屏幕

    let allTools: [AnnotationTool] = [.rectangle, .ellipse, .arrow, .line,
                                      .brush, .highlighter, .eraser, .text, .step, .mosaic]
    let ten = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: false,
                                          styleKind: .rectangle, toolCount: allTools.count, colorCount: 5)
    guard let tenLayout = ten else { tb.expect(false, "10 个工具应能布局"); return tb.failures }
    tb.expectEqual(tenLayout.toolRects.count, 10, "10 个工具按钮")
    // toolsWidth = 10*30 + 9*4 = 336；+16 + rightWidth 268 = 620；+padding 16 = 636（1000 宽屏放得下）
    tb.expectClose(tenLayout.frame.width, 670, "10 个工具行宽 670（宽屏不收窄）")
    tb.expectClose(tenLayout.toolRects[0].width, SelectionToolbarMetrics.toolWidth, "宽屏下工具宽度保持 30（与右侧按钮同宽）")
    tb.expectClose(tenLayout.toolRects[1].minX - tenLayout.toolRects[0].maxX, 4, "椭圆按钮紧挨方框（间距 4）")
    tb.expect(tenLayout.toolRects[9].maxX < tenLayout.pinRect.minX, "第 10 个工具（马赛克）不与右侧按钮重叠")
    tb.expectEqual(tenLayout.item(at: CGPoint(x: tenLayout.toolRects[1].midX, y: tenLayout.toolRects[1].midY),
                                 tools: allTools), .tool(.ellipse), "点第 2 个工具 → 椭圆")
    tb.expectEqual(tenLayout.item(at: CGPoint(x: tenLayout.toolRects[3].midX, y: tenLayout.toolRects[3].midY),
                                 tools: allTools), .tool(.line), "点第 4 个工具 → 直线")
    tb.expectEqual(tenLayout.item(at: CGPoint(x: tenLayout.toolRects[6].midX, y: tenLayout.toolRects[6].midY),
                                 tools: allTools), .tool(.eraser), "点第 7 个工具 → 橡皮擦")

    // 窄屏（放不下 670 + 两侧 8；19 个按钮收到最小 26 + 右侧 29 共 621）：工具按钮收窄，整行不溢出屏幕
    let narrowBounds = CGRect(x: 0, y: 0, width: 640, height: 800)
    let narrow = SelectionToolbarLayout.make(selection: CGRect(x: 100, y: 300, width: 80, height: 60),
                                             bounds: narrowBounds, showsAttributes: false,
                                             styleKind: .rectangle, toolCount: allTools.count, colorCount: 5)
    guard let narrowLayout = narrow else { tb.expect(false, "窄屏也能布局"); return tb.failures }
    tb.expectEqual(narrowLayout.toolRects.count, 10, "窄屏下 10 个工具都在（不丢工具）")
    tb.expect(narrowLayout.toolRects[0].width < SelectionToolbarMetrics.toolWidth, "窄屏：工具按钮收窄")
    tb.expect(narrowLayout.toolRects[0].width >= SelectionToolbarMetrics.minToolWidth, "窄屏：工具按钮不低于最小宽度")
    tb.expect(narrowLayout.frame.minX >= 8, "窄屏：左边距不小于 8（不溢出屏幕左侧）")
    tb.expect(narrowLayout.frame.maxX <= narrowBounds.width - 8, "窄屏：右边不溢出屏幕")
    tb.expect(narrowLayout.toolRects[9].maxX < narrowLayout.pinRect.minX, "窄屏：工具仍不与右侧按钮重叠")

    // 橡皮擦属性区：不显示颜色圆点 / 字体 / 类型，只留橡皮大小滑块
    let eraserLayout = SelectionToolbarLayout.make(selection: selection, bounds: bounds, showsAttributes: true,
                                                   styleKind: .eraser, toolCount: allTools.count, colorCount: 5)
    guard let eraser = eraserLayout else { tb.expect(false, "橡皮擦应能布局"); return tb.failures }
    tb.expect(eraser.colorRects.isEmpty && eraser.customColorRect == nil, "橡皮擦不显示颜色区")
    tb.expect(eraser.fontButtonRect == nil && eraser.typeButtonRect == nil, "橡皮擦不显示字体 / 类型按钮")
    tb.expect(eraser.opacityButtonRect == nil, "橡皮擦不显示不透明度按钮")
    tb.expect(eraser.textBackgroundRect == nil, "橡皮擦不显示文本装饰开关")
    tb.expect(eraser.sliderTrackRect != nil && eraser.sliderValueRect != nil, "橡皮擦保留大小滑块")

    // 极窄屏：工具按钮收到最小宽度，至少不溢出屏幕左侧
    let tinyBounds = CGRect(x: 0, y: 0, width: 300, height: 800)
    if let tiny = SelectionToolbarLayout.make(selection: CGRect(x: 20, y: 300, width: 60, height: 60),
                                               bounds: tinyBounds, showsAttributes: false,
                                               styleKind: .rectangle, toolCount: allTools.count, colorCount: 5) {
        tb.expectClose(tiny.toolRects[0].width, SelectionToolbarMetrics.minToolWidth, "极窄屏：工具按钮收到最小宽度 26")
        tb.expect(tiny.frame.minX >= 8, "极窄屏：左边距不小于 8")
    } else {
        tb.expect(false, "极窄屏也应能布局")
    }

    if tb.failures == 0 {
        print("✅ ToolbarLayout \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ToolbarLayout \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
