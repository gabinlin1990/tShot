import Cocoa

private let tb = TestBed("MeasureAnnotationTests.swift")

/// 「直线 / 测量」纯逻辑单测：
/// 像素数值换算与取整、斜线（欧氏）距离、两端刻度、标签默认定位与贴边翻转、
/// 拖过之后的归一化位置（沿线比例 + 垂直偏移）换算与跟随、命中热区、Codable 向后兼容。
func runMeasureAnnotationTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let red = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)

    // MARK: 1) 数值换算 / 取整（数值永远从几何现算，不落文档）

    tb.expectClose(MeasureAnnotation.length(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0)), 30,
                   "水平线长度 = 30 点")
    tb.expectClose(MeasureAnnotation.length(from: CGPoint(x: 3, y: 4), to: CGPoint(x: 0, y: 0)), 5,
                   "斜线按欧氏距离（3-4-5 → 5 点）")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0),
                                                 pixelScale: 1), 30, "1x 屏：30 点 → 30 px")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0),
                                                 pixelScale: 2), 60, "2x 屏：30 点 → 60 px")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 3, y: 4),
                                                 pixelScale: 2), 10, "2x 屏斜线：5 点 → 10 px")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10.3, y: 0),
                                                 pixelScale: 2), 21, "20.6 px 四舍五入 → 21")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10.2, y: 0),
                                                 pixelScale: 2), 20, "20.4 px 四舍五入 → 20")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5),
                                                 pixelScale: 2), 0, "零长度 → 0 px")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0),
                                                 pixelScale: -2), 0, "非法（负）像素比 → 0 px（不吐负数）")
    tb.expectEqual(MeasureAnnotation.pixelLength(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0),
                                                 pixelScale: .nan), 0, "像素比 NaN → 0 px")
    tb.expectEqual(MeasureAnnotation.labelText(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 0),
                                               pixelScale: 2), "60 px", "标签文字 = 「<N> px」")

    // 斜线距离：斜边越长数值越大，且与水平分量无关（只看欧氏距离）
    let diag = MeasureAnnotation.pixelLength(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 40, y: 50),
                                             pixelScale: 2)
    tb.expectEqual(diag, 100, "30-40-50 斜线 50 点 × 2 = 100 px")

    // MARK: 2) 两端刻度（垂直于线、居中断点、长度随线宽）

    tb.expectClose(MeasureAnnotation.tickLength(lineWidth: 4), 12, "线宽 4 → 刻度长 12（3 倍）")
    tb.expectClose(MeasureAnnotation.tickLength(lineWidth: 1), MeasureAnnotation.minTickLength,
                   "细线刻度不低于下限 6 点")
    tb.expectClose(MeasureAnnotation.tickLength(lineWidth: .nan), MeasureAnnotation.minTickLength,
                   "线宽 NaN → 刻度回退下限")

    let horizontalTicks = MeasureAnnotation.tickSegments(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 0),
                                                         lineWidth: 4)
    tb.expectEqual(horizontalTicks.count, 2, "两端各一条刻度")
    if horizontalTicks.count == 2 {
        let first = horizontalTicks[0]
        tb.expectClose(first.start.x, 0, "刻度 1 过端点 x = 0（不沿线偏移）")
        tb.expectClose(first.end.x, 0, "刻度 1 与线垂直（两端 x 相同）")
        tb.expectClose(first.start.y - first.end.y, 12, "刻度 1 长度 = 线宽 × 3")
        tb.expectClose((first.start.y + first.end.y) / 2, 0, "刻度 1 以端点为中心（上下各半）")
        tb.expectClose(horizontalTicks[1].start.x, 40, "刻度 2 在另一端点上")
    }
    tb.expect(MeasureAnnotation.tickSegments(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5),
                                            lineWidth: 4).isEmpty,
              "零长度线没有刻度（也不崩）")
    let tiltedTicks = MeasureAnnotation.tickSegments(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 30, y: 40),
                                                     lineWidth: 2)
    if tiltedTicks.count == 2 {
        // 线方向 (0.6, 0.8) → 法线 (-0.8, 0.6)：刻度方向与线方向点积为 0
        let tick = tiltedTicks[0]
        let tickVector = CGPoint(x: tick.end.x - tick.start.x, y: tick.end.y - tick.start.y)
        let dot = tickVector.x * 0.6 + tickVector.y * 0.8
        tb.expectClose(dot, 0, "斜线刻度与线身垂直", tolerance: 0.001)
        tb.expectClose(hypot(tickVector.x, tickVector.y), MeasureAnnotation.tickLength(lineWidth: 2),
                       "斜线刻度长度同样随线宽")
    } else {
        tb.expect(false, "斜线应有两条刻度")
    }

    // MARK: 3) 标签度量（字号随线宽、文字宽高自洽）

    tb.expectClose(MeasureAnnotation.fontSize(lineWidth: 1), MeasureAnnotation.minFontSize,
                   "细线字号不低于下限 11")
    tb.expectClose(MeasureAnnotation.fontSize(lineWidth: 20), MeasureAnnotation.maxFontSize,
                   "粗线字号不超过上限 22")
    let small = MeasureAnnotation.labelMetrics(text: "12 px", lineWidth: 2)
    let large = MeasureAnnotation.labelMetrics(text: "12 px", lineWidth: 12)
    tb.expect(small.size.width > 0 && small.size.height > 0, "标签底块有正尺寸")
    tb.expect(large.size.width > small.size.width && large.size.height > small.size.height,
              "线越粗标签越大（字号跟随线宽）")
    tb.expect(small.fontSize <= large.fontSize, "字号随线宽单调不减")
    let wide = MeasureAnnotation.labelMetrics(text: "123456 px", lineWidth: 4)
    let narrow = MeasureAnnotation.labelMetrics(text: "1 px", lineWidth: 4)
    tb.expect(wide.size.width > narrow.size.width, "位数多 → 标签更宽")

    // MARK: 4) 标签默认位置：贴线中点 + 法线偏移（不压线）

    let labelSize = CGSize(width: 60, height: 22)
    let flatFrom = CGPoint(x: 0, y: 20), flatTo = CGPoint(x: 100, y: 20)
    let flatCenter = MeasureAnnotation.defaultLabelCenter(from: flatFrom, to: flatTo,
                                                         labelSize: labelSize, lineWidth: 4)
    tb.expectClose(flatCenter.x, 50, "默认标签贴线中点（x = 50）")
    tb.expect(flatCenter.y != 20, "默认标签沿法线偏移（不压线）")
    let flatRect = MeasureAnnotation.labelRect(center: flatCenter, size: labelSize)
    tb.expect(flatRect.minY > 20 + 2, "水平线的标签整块落在线上方（离线超过半个线宽）")

    // 斜线：整块标签也不能压到线（四个角都在线的同一侧、且离线超过半个线宽）
    let tiltFrom = CGPoint(x: 20, y: 10), tiltTo = CGPoint(x: 120, y: 110)
    let tiltCenter = MeasureAnnotation.defaultLabelCenter(from: tiltFrom, to: tiltTo,
                                                         labelSize: labelSize, lineWidth: 4)
    let tiltRect = MeasureAnnotation.labelRect(center: tiltCenter, size: labelSize)
    let tiltNormal = MeasureAnnotation.unitNormal(from: tiltFrom, to: tiltTo) ?? .zero
    let corners = [
        CGPoint(x: tiltRect.minX, y: tiltRect.minY), CGPoint(x: tiltRect.maxX, y: tiltRect.minY),
        CGPoint(x: tiltRect.minX, y: tiltRect.maxY), CGPoint(x: tiltRect.maxX, y: tiltRect.maxY)
    ]
    // 到斜线所在直线的有符号距离（法线方向为正）：最靠线的那个角也要离线超过半个线宽
    let cornerDistances = corners.map { ($0.x - tiltFrom.x) * tiltNormal.x + ($0.y - tiltFrom.y) * tiltNormal.y }
    tb.expect(cornerDistances.allSatisfy { $0 > 2 },
              "斜线标签整块落在线上方（最靠线的角也离线 > 半个线宽，不压线）")
    tb.expect((tiltCenter.x - tiltFrom.x) * tiltNormal.x + (tiltCenter.y - tiltFrom.y) * tiltNormal.y > 2,
              "斜线标签中心按法线偏移")

    // MARK: 5) 贴边自动翻到另一侧

    let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
    // 横线贴画布顶边：默认朝上会顶出去 → 翻到下面
    let topLineCenter = MeasureAnnotation.defaultLabelCenter(from: CGPoint(x: 40, y: 96), to: CGPoint(x: 140, y: 96),
                                                            labelSize: labelSize, lineWidth: 4, bounds: bounds)
    tb.expect(topLineCenter.y < 96, "贴顶边时标签翻到线的另一侧")
    tb.expect(bounds.contains(MeasureAnnotation.labelRect(center: topLineCenter, size: labelSize)),
              "翻转后标签整块在画布内")
    // 同样的线，不做翻转判断（bounds = .null）→ 保持默认朝上
    let noBoundsCenter = MeasureAnnotation.defaultLabelCenter(from: CGPoint(x: 40, y: 96), to: CGPoint(x: 140, y: 96),
                                                             labelSize: labelSize, lineWidth: 4)
    tb.expect(noBoundsCenter.y > 96, "不给参照区时保持默认法线方向")
    // 画布中间的线：不翻
    let middleCenter = MeasureAnnotation.defaultLabelCenter(from: CGPoint(x: 40, y: 50), to: CGPoint(x: 140, y: 50),
                                                           labelSize: labelSize, lineWidth: 4, bounds: bounds)
    tb.expect(middleCenter.y > 50, "画布中间的线不翻转（默认朝上）")
    tb.expect(bounds.contains(MeasureAnnotation.labelRect(center: middleCenter, size: labelSize)),
              "默认位置整块在画布内")
    // 两侧都放不下：取露出面积更大的那一侧（这里上侧整块在外、下侧还有一半 → 翻下去）
    let tightBounds = CGRect(x: 0, y: 0, width: 200, height: 20)
    let tightCenter = MeasureAnnotation.defaultLabelCenter(from: CGPoint(x: 40, y: 18), to: CGPoint(x: 140, y: 18),
                                                          labelSize: labelSize, lineWidth: 4, bounds: tightBounds)
    tb.expect(tightCenter.y < 18, "两侧都不够放时选露出更多的那侧")

    // MARK: 6) 拖过之后的归一化位置（沿线比例 + 垂直偏移）换算与跟随

    let anchorFrom = CGPoint(x: 0, y: 0), anchorTo = CGPoint(x: 100, y: 0)
    let dragged = MeasureAnnotation.placement(forLabelCenter: CGPoint(x: 25, y: 30),
                                              from: anchorFrom, to: anchorTo)
    tb.expectClose(dragged.along, 0.25, "标签在 1/4 处 → along = 0.25")
    tb.expectClose(dragged.offset, 30, "垂直偏移 = 30 点")
    let restored = MeasureAnnotation.labelCenter(from: anchorFrom, to: anchorTo, placement: dragged)
    tb.expectClose(restored.x, 25, "换算回来 x 不变")
    tb.expectClose(restored.y, 30, "换算回来 y 不变")
    // 另一侧（负偏移）
    let below = MeasureAnnotation.placement(forLabelCenter: CGPoint(x: 70, y: -12),
                                            from: anchorFrom, to: anchorTo)
    tb.expectClose(below.along, 0.7, "标签在 70% 处 → along = 0.7")
    tb.expectClose(below.offset, -12, "线另一侧 → 偏移为负")
    // 拖到线外（超出端点）：along 夹在 0…1，不会跑出线段比例
    let beyond = MeasureAnnotation.placement(forLabelCenter: CGPoint(x: -40, y: 8),
                                             from: anchorFrom, to: anchorTo)
    tb.expectClose(beyond.along, 0, "拖过起点 → along 夹到 0")
    tb.expectClose(MeasureAnnotation.labelCenter(from: anchorFrom, to: anchorTo, placement: beyond).x, 0,
                   "夹取后标签锚回起点")
    // 斜线往返
    let slantFrom = CGPoint(x: 0, y: 0), slantTo = CGPoint(x: 30, y: 40)
    let slantCenter = MeasureAnnotation.labelCenter(from: slantFrom, to: slantTo,
                                                    placement: MeasureLabelPlacement(along: 0.5, offset: 12))
    let slantPlacement = MeasureAnnotation.placement(forLabelCenter: slantCenter,
                                                    from: slantFrom, to: slantTo)
    tb.expectClose(slantPlacement.along, 0.5, "斜线往返：along 不变")
    tb.expectClose(slantPlacement.offset, 12, "斜线往返：offset 不变", tolerance: 0.001)
    // 拖两端点改线长：标签按比例跟着走，不飘走
    let stretched = MeasureAnnotation.labelCenter(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 200, y: 0),
                                                  placement: MeasureLabelPlacement(along: 0.25, offset: 30))
    tb.expectClose(stretched.x, 50, "线拉长一倍 → 标签沿线跟着到新的 1/4 处")
    tb.expectClose(stretched.y, 30, "垂直偏移不随线长变")
    // 用户拖过的位置优先于默认位置（哪怕贴边也不翻转）
    let draggedNearEdge = MeasureAnnotation.labelCenter(from: CGPoint(x: 10, y: 96), to: CGPoint(x: 110, y: 96),
                                                        labelSize: labelSize, lineWidth: 4,
                                                        placement: MeasureLabelPlacement(along: 0.5, offset: 40),
                                                        bounds: bounds)
    tb.expectClose(draggedNearEdge.y, 136, "用户拖过的位置按原样（不再自动翻转）")
    tb.expect(MeasureAnnotation.labelCenter(from: anchorFrom, to: anchorTo, labelSize: labelSize, lineWidth: 4,
                                            placement: nil, bounds: .null) ==
                MeasureAnnotation.defaultLabelCenter(from: anchorFrom, to: anchorTo, labelSize: labelSize,
                                                     lineWidth: 4),
              "placement 为 nil → 回到默认位置")

    // 夹取：整块标签留在画布内
    let clamped = MeasureAnnotation.clampedLabelCenter(CGPoint(x: -50, y: 500), labelSize: labelSize,
                                                      bounds: bounds)
    tb.expectClose(clamped.x, 30, "标签中心夹到左边界内（半宽 30）")
    tb.expectClose(clamped.y, 89, "标签中心夹到上边界内（半高 11）")
    tb.expectEqual(MeasureAnnotation.clampedLabelCenter(CGPoint(x: 5, y: 5), labelSize: labelSize,
                                                       bounds: .null),
                   CGPoint(x: 5, y: 5), "参照区非法 → 原样返回")

    // MARK: 7) 命中热区 ≥ 20 点（细线的标签也要好点中）

    let tiny = CGSize(width: 8, height: 6)
    let hitRect = MeasureAnnotation.labelHitRect(center: CGPoint(x: 100, y: 100), labelSize: tiny)
    tb.expect(hitRect.width >= MeasureAnnotation.minHitSize && hitRect.height >= MeasureAnnotation.minHitSize,
              "小标签的热区也至少 20×20 点")
    tb.expectClose(hitRect.midX, 100, "热区以标签中心对齐")
    tb.expect(MeasureAnnotation.hitTestLabel(at: CGPoint(x: 108, y: 108), center: CGPoint(x: 100, y: 100),
                                             labelSize: tiny), "热区边缘以内命中")
    tb.expect(!MeasureAnnotation.hitTestLabel(at: CGPoint(x: 130, y: 100), center: CGPoint(x: 100, y: 100),
                                              labelSize: tiny), "热区以外不命中")
    let big = MeasureAnnotation.labelHitRect(center: CGPoint(x: 0, y: 0), labelSize: CGSize(width: 80, height: 30))
    tb.expect(big.width > 80, "大标签的热区比底块还宽一点（好点中）")

    // MARK: 8) 标注级标签布局（非测量线一律 nil）

    let measureLine = Annotation(shape: .line(from: CGPoint(x: 0, y: 40), to: CGPoint(x: 100, y: 40)),
                                 color: red, lineWidth: 4, isMeasure: true)
    let plainLine = Annotation(shape: .line(from: CGPoint(x: 0, y: 40), to: CGPoint(x: 100, y: 40)),
                               color: red, lineWidth: 4)
    let flagOnRect = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 40, height: 40)),
                                color: red, lineWidth: 4, isMeasure: true)
    tb.expect(measureLine.isMeasureLine, "直线 + isMeasure → 测量线")
    tb.expect(!plainLine.isMeasureLine, "普通直线不是测量线")
    tb.expect(!flagOnRect.isMeasureLine, "其它形态带 isMeasure 也不算测量线（标志位只对直线有意义）")
    tb.expect(MeasureAnnotation.labelLayout(for: plainLine, pixelScale: 2) == nil, "普通直线没有测量标签")
    tb.expect(MeasureAnnotation.labelLayout(for: flagOnRect, pixelScale: 2) == nil, "方框没有测量标签")
    if let layout = MeasureAnnotation.labelLayout(for: measureLine, pixelScale: 2,
                                                  bounds: CGRect(x: 0, y: 0, width: 200, height: 200)) {
        tb.expectEqual(layout.metrics.text, "200 px", "100 点 × 2 → 标签写 200 px")
        tb.expect(layout.hitRect.width >= MeasureAnnotation.minHitSize, "标签热区够大")
        tb.expect(layout.center.y > 40, "默认贴线中点并按法线外移")
        tb.expectClose(layout.center.x, 50, "标签横向贴中点")
        tb.expect(layout.rect.insetBy(dx: -1, dy: -1).contains(layout.center), "标签矩形以中心对称")
    } else {
        tb.expect(false, "测量线应有标签布局")
    }

    // MARK: 9) Codable：老文档缺字段 → 普通直线；新字段往返保持；坏标签只丢字段

    let measureWithLabel = Annotation(shape: .line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 20)),
                                      color: red, lineWidth: 4, isMeasure: true,
                                      measureLabel: MeasureLabelPlacement(along: 0.25, offset: 18))
    if let data = try? JSONEncoder().encode(measureWithLabel),
       let decoded = try? JSONDecoder().decode(Annotation.self, from: data) {
        tb.expect(decoded.isMeasure, "往返保留测量标记")
        tb.expectEqual(decoded.measureLabel, MeasureLabelPlacement(along: 0.25, offset: 18),
                       "往返保留自定义标签位置")
        tb.expectEqual(decoded, measureWithLabel, "往返后整条标注相等")
    } else {
        tb.expect(false, "测量线 Codable 往返失败")
    }
    // 默认态不写进文档（省得普通直线 / 默认位置的测量线多出字段）
    let plainJSON: String = {
        guard let data = try? JSONEncoder().encode(plainLine),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }()
    tb.expect(!plainJSON.contains("isMeasure"), "普通直线不写 isMeasure 字段")
    tb.expect(!plainJSON.contains("measureLabel"), "普通直线不写 measureLabel 字段")
    let defaultLabelJSON: String = {
        let line = Annotation(shape: .line(from: .zero, to: CGPoint(x: 100, y: 0)), color: red,
                              lineWidth: 4, isMeasure: true)
        guard let data = try? JSONEncoder().encode(line),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }()
    tb.expect(defaultLabelJSON.contains("isMeasure"), "测量线写 isMeasure = true")
    tb.expect(!defaultLabelJSON.contains("measureLabel"), "默认标签位置不写进文档（只有拖过才存）")
    // 老文档（没有 isMeasure / measureLabel）→ 普通直线
    let legacyLineJSON = #"{"shape":{"kind":"line","from":[0,0],"to":[100,0]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":4}"#
    let legacyLine = try? JSONDecoder().decode(Annotation.self, from: Data(legacyLineJSON.utf8))
    tb.expect(legacyLine != nil, "老文档里的直线照常解码")
    tb.expectEqual(legacyLine?.isMeasure, false, "老文档缺 isMeasure → 默认普通直线（不是测量线）")
    tb.expect(legacyLine?.measureLabel == nil, "老文档缺 measureLabel → 默认位置")
    tb.expectEqual(legacyLine?.isMeasureLine, false, "老文档解出来不是测量线")
    // 坏 measureLabel（类型不对）只丢这一个字段，测量标记与几何照常
    let badLabelJSON = #"{"shape":{"kind":"line","from":[0,0],"to":[100,0]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":4,"isMeasure":true,"measureLabel":"oops"}"#
    let badLabel = try? JSONDecoder().decode(Annotation.self, from: Data(badLabelJSON.utf8))
    tb.expectEqual(badLabel?.isMeasure, true, "measureLabel 类型不对不影响测量标记")
    tb.expect(badLabel?.measureLabel == nil, "坏 measureLabel 回退默认位置（不让整条标注解码失败）")
    // 越界标签位置夹回合法范围
    let extremeLabelJSON = #"{"shape":{"kind":"line","from":[0,0],"to":[100,0]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":4,"isMeasure":true,"measureLabel":{"along":7,"offset":-9999999}}"#
    let extremeLabel = try? JSONDecoder().decode(Annotation.self, from: Data(extremeLabelJSON.utf8))
    tb.expectEqual(extremeLabel?.measureLabel?.along, 1, "along > 1 夹到 1")
    tb.expectEqual(extremeLabel?.measureLabel?.offset, -MeasureLabelPlacement.maxOffset, "offset 越界夹到下限")
    tb.expect(extremeLabel?.isValid == true, "夹取后标注仍然合法")

    // 值相等 / 变换：测量标记与标签位置都参与
    var toggled = plainLine
    toggled.isMeasure = true
    tb.expect(toggled != plainLine, "只差测量标记 → 值不等（撤销栈能识别这一步改动）")
    var movedLabel = measureWithLabel
    movedLabel.measureLabel = MeasureLabelPlacement(along: 0.5, offset: 18)
    tb.expect(movedLabel != measureWithLabel, "只差标签位置 → 值不等")
    let shifted = measureWithLabel.mapped(by: CGAffineTransform(translationX: 10, y: 5))
    tb.expectEqual(shifted.isMeasure, true, "几何映射保留测量标记")
    tb.expectEqual(shifted.measureLabel, measureWithLabel.measureLabel, "几何映射保留标签位置")

    // 标签位置结构体自身也收口非法值
    tb.expectEqual(MeasureLabelPlacement(along: .nan, offset: .nan), MeasureLabelPlacement(along: 0.5, offset: 0),
                   "非有限值回退「中点 + 不偏移」")
    tb.expectEqual(MeasureLabelPlacement(along: -3, offset: 0).along, 0, "along 下限夹到 0")
    tb.expect(MeasureLabelPlacement(along: 0.5, offset: 1e9).isValid, "夹取后恒合法")

    if tb.failures == 0 {
        print("✅ Measure Annotation \(tb.checks) 项断言全部通过")
    } else {
        print("❌ Measure Annotation \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
