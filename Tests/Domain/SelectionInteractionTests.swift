import Cocoa

private let tb = TestBed("SelectionInteractionTests.swift")

// 交互 reducer 单测：SelectionInteraction.press 的判定优先级

func runSelectionInteractionTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let selection = CGRect(x: 100, y: 100, width: 200, height: 150)   // (100..300, 100..250)
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let rectAnn = Annotation(shape: .rectangle(CGRect(x: 140, y: 140, width: 60, height: 40)), color: red, lineWidth: 4)
    let arrowAnn = Annotation(shape: .arrow(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)), color: red, lineWidth: 4)
    let brushAnn = Annotation(shape: .brush(points: [CGPoint(x: 110, y: 110), CGPoint(x: 160, y: 110)]), color: red, lineWidth: 4)
    let textAnn = Annotation(shape: .text(rect: CGRect(x: 200, y: 200, width: 60, height: 24), text: "hi", fontFamily: ""),
                             color: red, lineWidth: 20)
    let mosaicAnn = Annotation(shape: .redaction(rect: CGRect(x: 110, y: 210, width: 40, height: 30), style: .mosaic),
                               color: .white, lineWidth: 10)

    // MARK: 1) 无标注、无工具：选区内部移动 / 手柄拉伸 / 外部重新框选

    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .movingSelection, "点在选区内部 → 移动选区")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .right), "点在右边中点手柄 → 拉伸")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 100, y: 250), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .topLeft), "点在左上角手柄 → 拉伸")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 50, y: 60), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .creatingSelection, "点在选区外 → 重新框选")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: .null,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .creatingSelection, "没有选区 → 重新框选")

    // MARK: 1.5) 多选命中辅助 + 橡皮擦优先级

    let overlapTop = Annotation(shape: .rectangle(CGRect(x: 150, y: 150, width: 40, height: 30)), color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.annotationIndex(at: CGPoint(x: 170, y: 160), annotations: [rectAnn, overlapTop]),
                   1, "annotationIndex 倒序命中最上层重叠标注")
    tb.expectEqual(SelectionInteraction.annotationIndex(at: CGPoint(x: 160, y: 160), annotations: [rectAnn]),
                   0, "annotationIndex 命中框内主体")
    tb.expect(SelectionInteraction.annotationIndex(at: CGPoint(x: 250, y: 220), annotations: [rectAnn]) == nil,
              "annotationIndex 空白处 → nil")
    let brushStroke = Annotation(shape: .brush(points: [CGPoint(x: 110, y: 110), CGPoint(x: 160, y: 110)]),
                                 color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 110), selection: selection,
                                            annotations: [brushStroke], selectedAnnotationIndex: nil,
                                            activeTool: .eraser),
                   .drawNew(tool: .eraser), "橡皮擦激活 + 点在画笔笔迹上 → 擦除（不移动画笔）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 140), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil,
                                            activeTool: .eraser),
                   .drawNew(tool: .eraser), "橡皮擦激活 + 点在方框边框上 → 仍走擦除（不移动方框）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil,
                                            activeTool: .eraser),
                   .resizingSelection(handle: .right), "橡皮擦激活 + 拖选区外侧手柄 → 仍拉伸选区")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 50, y: 60), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil,
                                            activeTool: .eraser),
                   .lockedSelection, "橡皮擦激活 + 点在选区外且有标注 → 锁定选区")

    // MARK: 2) 有标注（无工具）：点中主体 → 移动标注；空白 → 锁定选区

    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中方框主体 → 移动它")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 120), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .lockedSelection, "有标注时点选区空白 → 锁定选区")

    // 叠放：后画的在上层
    let overlap = Annotation(shape: .rectangle(CGRect(x: 150, y: 150, width: 40, height: 30)), color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn, overlap], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 1), "重叠处命中后画的标注（下标 1）")

    // 各类形态的主体命中
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 150, y: 140), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中箭身 → 移动箭头")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 135, y: 112), selection: selection,
                                            annotations: [brushAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中画笔折线附近 → 移动画笔")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 230, y: 212), selection: selection,
                                            annotations: [textAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中文本框 → 移动文本")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 130, y: 225), selection: selection,
                                            annotations: [mosaicAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中马赛克 → 移动马赛克")

    // MARK: 3) 工具激活（iShot 式）：描边命中才选中/拖动，框内/空白 → 继续画新的（可叠加）

    // rectAnn = (140,140,60,40)、线宽 4 → 边框带容差 max(4, 2+2)=4；(140,160) 在左边框带，(170,160) 是框内部
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "方框工具激活 + 点在旧方框内部 → 叠加画新方框")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .brush),
                 .drawNew(tool: .brush), "画笔工具激活 + 点在旧方框内部 → drawNew(.brush)")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .moveAnnotation(index: 0), "方框工具激活 + 点在旧方框边框上 → 选中/拖动旧方框")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 142), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .arrow),
                 .moveAnnotation(index: 0), "箭头工具激活 + 点方框下边框 → 选中/拖动旧方框")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 130, y: 225), selection: selection,
                                            annotations: [mosaicAnn], selectedAnnotationIndex: nil, activeTool: .text),
                 .drawNew(tool: .text), "文本工具激活 + 点在马赛克内部 → 叠加写文本")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 110, y: 225), selection: selection,
                                            annotations: [mosaicAnn], selectedAnnotationIndex: nil, activeTool: .text),
                 .moveAnnotation(index: 0), "文本工具激活 + 点马赛克边框 → 选中/拖动马赛克")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 230, y: 212), selection: selection,
                                            annotations: [textAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "方框工具激活 + 点旧文本框内部 → 叠加画方框")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 212), selection: selection,
                                            annotations: [textAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .moveAnnotation(index: 0), "方框工具激活 + 点旧文本框边框 → 选中/拖动旧文本")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "工具激活 + 点在选区内空白 → 画新标注（方框）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .brush),
                 .drawNew(tool: .brush), "画笔工具 + 空白处 → drawNew(.brush)")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 50, y: 60), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .arrow),
                 .lockedSelection, "工具有但点在选区外、且有标注 → 锁定选区")

    // 用户场景：箭头工具一直激活，可以直接点选切换不同的箭头（箭头整条线都算"边"）
    let arrowA = Annotation(shape: .arrow(from: CGPoint(x: 110, y: 110), to: CGPoint(x: 150, y: 120)), color: red, lineWidth: 4)
    let arrowB = Annotation(shape: .arrow(from: CGPoint(x: 220, y: 200), to: CGPoint(x: 280, y: 230)), color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 215), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: .arrow),
                 .moveAnnotation(index: 1), "箭头工具激活 + 已选中箭头 A，点箭头 B 线身 → 切到 B（index 1）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 215), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: nil),
                 .moveAnnotation(index: 1), "没工具时点箭头 B → 同样切到 B")
    // 但选中箭头 A 的手柄仍然最优先（即使工具激活）
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 150, y: 120), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: .arrow),
                 .resizeSelectedAnnotation(handle: .arrowTip), "箭头工具激活 + 拖箭头 A 尖端 → 仍是改指向（手柄优先）")

    // MARK: 4) 选中标注的手柄：最高优先级（压过工具激活）

    let handlePoint = CGPoint(x: 140, y: 180)   // rectAnn 左边中点不是手柄（手柄只在四角）；用左上角 (140,180)
    tb.expectEqual(SelectionInteraction.press(at: handlePoint, selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeSelectedAnnotation(handle: .rectTopLeft), "选中方框四角手柄 → 改大小（优先于画新标注）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 "选中但不按手柄 → 与未选中同结果（走主体/锁定）")

    // 箭头两端手柄
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 180, y: 160), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTip), "选中箭头尖端 → 转指向")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 120, y: 120), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTail), "选中箭头尾端 → 改起点")

    // 画笔没有手柄：选中时不受手柄分支影响（点主体仍是移动）
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 135, y: 110), selection: selection,
                                            annotations: [brushAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .moveAnnotation(index: 0), "选中画笔没有手柄 → 仍走主体移动")
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 110, y: 110), for: brushAnn) == nil, "画笔无手柄")
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 140, y: 140), for: rectAnn) == .rectBottomLeft, "方框左下角手柄")
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 260, y: 224), for: textAnn) == nil, "文本自动尺寸，没有手柄")
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 150, y: 240), for: mosaicAnn) == .rectTopRight, "马赛克四角手柄")
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 170, y: 160), for: rectAnn) == nil, "主体中间不是手柄")

    // 选中下标越界 → 忽略（不崩、不误判成手柄）
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: 9, activeTool: nil),
                 .movingSelection, "越界选中下标被忽略")

    // MARK: 5) 双击文本标注的命中（textAnnotationIndex：只认文本，重叠取上层）

    let textA = Annotation(shape: .text(rect: CGRect(x: 150, y: 150, width: 80, height: 20), text: "A", fontFamily: ""),
                           color: red, lineWidth: 20)
    let textB = Annotation(shape: .text(rect: CGRect(x: 170, y: 150, width: 80, height: 20), text: "B", fontFamily: ""),
                           color: red, lineWidth: 20)
    tb.expectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: [rectAnn, textA]),
                 1, "只认文本标注（同区域的方框不算）")
    tb.expectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 180, y: 160), annotations: [textA, textB]),
                 1, "重叠文本取上层（后画的 B）")
    tb.expectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: [textA, textB]),
                 0, "没被 B 盖住的地方命中 A")
    tb.expectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 154, y: 152), annotations: [textA]),
                 0, "贴近框边（容差 4 内）也能双击到")
    tb.expect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 170, y: 160), annotations: [rectAnn]) == nil,
            "只有方框（没有文本）→ nil")
    tb.expect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 290, y: 120), annotations: [textA, textB]) == nil,
            "文本框外 → nil")
    tb.expect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: []) == nil,
            "没有标注 → nil")

    // MARK: 6) edgeHit：方框/文本/马赛克=边框带；箭头/画笔=整条线

    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 140, y: 160), annotation: rectAnn), "方框左边框带命中")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 136, y: 160), annotation: rectAnn), "方框边框外缘容差 4 内命中")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 170, y: 160), annotation: rectAnn), "方框内部不算边")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 130, y: 160), annotation: rectAnn), "离方框 10 点不算边")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 150, y: 140), annotation: arrowAnn), "箭头线身上命中边")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 150, y: 150), annotation: arrowAnn), "箭头线外 ~8 点不算边")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 135, y: 112), annotation: brushAnn), "画笔笔画上命中边")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 135, y: 125), annotation: brushAnn), "画笔笔画外不算边")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 200, y: 212), annotation: textAnn), "文本框边框带命中")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 230, y: 212), annotation: textAnn), "文本框内部不算边")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 110, y: 225), annotation: mosaicAnn), "马赛克边框带命中")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 130, y: 225), annotation: mosaicAnn), "马赛克内部不算边")

    // MARK: 7) 悬停光标：边缘/线身/没工具时的框内 → 抓手；其余箭头

    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 140, y: 160), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .grab, "方框工具激活 + 悬停在旧方框边框带 → 抓手")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 170, y: 160), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .arrow, "方框工具激活 + 悬停在方框内部 → 箭头（这里按下是画新的）")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 170, y: 160), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .grab, "没工具 + 悬停在方框内部 → 抓手（可选中拖动）")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 150, y: 140), selection: selection,
                                                  annotations: [arrowAnn], selectedAnnotationIndex: nil, activeTool: .arrow),
                 .grab, "箭头工具激活 + 悬停在箭头线身 → 抓手")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 140, y: 180), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .grab, "悬停在选中标注的手柄上 → 抓手")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 250, y: 220), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .arrow, "选区内空白 → 箭头")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 50, y: 60), selection: selection,
                                                  annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .arrow, "选区外 → 箭头")
    tb.expectEqual(SelectionInteraction.hoverCursor(at: CGPoint(x: 135, y: 110), selection: selection,
                                                  annotations: [brushAnn], selectedAnnotationIndex: nil, activeTool: .brush),
                 .grab, "画笔工具激活 + 悬停在画笔线身 → 抓手")

    // MARK: 高亮笔 / 序号标注的命中与工具派发
    let highlightAnn = Annotation(shape: .highlighter(points: [CGPoint(x: 110, y: 110), CGPoint(x: 200, y: 110)]),
                                  color: red, lineWidth: 16)
    let stepAnn = Annotation(shape: .step(center: CGPoint(x: 250, y: 220), number: 1), color: red, lineWidth: 32)
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 150, y: 112), annotation: highlightAnn), "高亮笔线身命中")
    tb.expect(SelectionInteraction.bodyHit(at: CGPoint(x: 150, y: 112), annotation: highlightAnn), "高亮笔主体命中")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 258, y: 228), annotation: stepAnn), "序号圆内命中")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 250, y: 150), annotation: stepAnn), "序号圆外不命中")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 150, y: 112), selection: selection,
                                            annotations: [highlightAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "高亮笔点中 → 拖动移动")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 170), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .highlighter),
                 .drawNew(tool: .highlighter), "高亮笔工具激活、选区内按下 → 画新高亮")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 170), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .step),
                 .drawNew(tool: .step), "序号工具激活、选区内按下 → 放序号")

    // MARK: 椭圆 / 直线标注的命中、手柄与工具派发
    let ellipseAnn = Annotation(shape: .ellipse(rect: CGRect(x: 140, y: 140, width: 60, height: 40)),
                                color: red, lineWidth: 4)
    let lineAnn = Annotation(shape: .line(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)),
                             color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 140, y: 140), for: ellipseAnn), .rectBottomLeft,
                 "椭圆四角手柄（复用方框四角）")
    tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 170, y: 160), for: ellipseAnn), nil,
                 "椭圆中心不是手柄")
    tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 180, y: 160), for: lineAnn), .arrowTip,
                 "直线终点手柄")
    tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 120, y: 120), for: lineAnn), .arrowTail,
                 "直线起点手柄")
    tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 150, y: 140), for: lineAnn), nil,
                 "直线中点不是手柄")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 140, y: 160), annotation: ellipseAnn),
            "椭圆左边缘命中描边带")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 170, y: 160), annotation: ellipseAnn),
            "椭圆内部不算边（工具激活时可在里面叠加画）")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 143, y: 143), annotation: ellipseAnn),
            "椭圆外接矩形角落不算边（椭圆 ≠ 方框）")
    tb.expect(SelectionInteraction.edgeHit(at: CGPoint(x: 150, y: 140), annotation: lineAnn), "直线线身命中边")
    tb.expect(!SelectionInteraction.edgeHit(at: CGPoint(x: 150, y: 170), annotation: lineAnn), "离直线远不算边")
    tb.expect(SelectionInteraction.bodyHit(at: CGPoint(x: 170, y: 160), annotation: ellipseAnn), "椭圆内部算主体命中")
    tb.expect(!SelectionInteraction.bodyHit(at: CGPoint(x: 143, y: 143), annotation: ellipseAnn),
            "椭圆外接矩形角落不算主体")
    tb.expect(SelectionInteraction.bodyHit(at: CGPoint(x: 150, y: 140), annotation: lineAnn), "直线线身算主体")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [ellipseAnn], selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "椭圆内部 + 工具激活 → 叠加画新标注")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [ellipseAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "没工具点椭圆边缘 → 选中/拖动")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 180, y: 160), selection: selection,
                                            annotations: [lineAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTip), "选中直线终点 → 拖端点")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 120, y: 120), selection: selection,
                                            annotations: [lineAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTail), "选中直线起点 → 拖端点")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .ellipse),
                 .drawNew(tool: .ellipse), "椭圆工具激活、选区内按下 → 画新椭圆")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .line),
                 .drawNew(tool: .line), "直线工具激活、选区内按下 → 画新直线")

    // MARK: 8) 有标注后仍可拖选区手柄，但**只吃外侧 / 边框线**
    //（选区手柄排在「工具激活 + 选区内画新标注」之前；严格在选区内侧按下不拉伸，归画标注 / 锁定 / 移动）

    // 已有标注、没工具：点选区手柄 → 拉伸（不再被 lockedSelection 拦住）
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .right), "有标注 + 无工具 + 点右边中点手柄 → 拉伸选区")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 100, y: 250), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .topLeft), "有标注 + 无工具 + 点左上角手柄 → 拉伸选区")

    // 工具还激活（画完不退出）也照样是拉伸，不是画新标注
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .resizingSelection(handle: .right), "有标注 + 工具激活 + 点右边中点手柄 → 拉伸（压过 drawNew）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "有标注 + 工具激活 + 选区内非手柄空白 → 仍是画新标注")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 120), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .lockedSelection, "有标注 + 无工具 + 选区内空白 → 仍是锁定选区")

    // 无标注 + 工具激活：外侧手柄（含边框线上）仍是拉伸，只有更靠里才是画新标注
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .resizingSelection(handle: .right), "无标注 + 工具激活 + 手柄点 → 拉伸选区")
    // 严格在选区内侧、离角 4 点（在 hitTest 的 8pt 手柄容差带里）：不算手柄 → 工具激活时是画新标注
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 104, y: 246), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle),
                 "工具激活 + 点在选区**内侧**近角（容差带内）→ 画新标注，不拉伸选区")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 120, y: 180), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "工具激活 + 离选区边框够远（非手柄带）→ 画新标注")

    // --- 选区手柄只吃外侧 / 边框线 ---

    // 外侧点：仍是拉伸
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 303, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .right), "选区外侧 3 点（右边手柄带）→ 拉伸右边")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 303, y: 180), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .resizingSelection(handle: .right),
                 "有标注 + 工具激活 + 选区外侧手柄点 → 仍是拉伸（外侧优先于 drawNew）")

    // 边框线上（边界线算外侧）：照样能拉伸
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .right), "边框线上（右边）→ 拉伸")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 100, y: 250), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .topLeft), "边框线上（左上角）→ 拉伸")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 100), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .bottom), "边框线上（下边中点）→ 拉伸")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 100, y: 175), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .left), "边框线上（左边中点）→ 拉伸")

    // 内侧近角点 (104,246)：hitTest 仍返回 .handle(.topLeft)，但不拉伸
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 104, y: 246), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .movingSelection, "无标注 + 无工具 + 内侧近角点 → 移动选区（不是拉伸、也不重新框选）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 104, y: 246), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .lockedSelection, "有标注 + 无工具 + 内侧近角点 → 锁定选区（不是拉伸）")
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 104, y: 246), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "无标注 + 工具激活 + 内侧近角点 → 画新标注（不是拉伸）")

    // 选中标注的手柄仍然排在选区手柄前面（两处重合时先改标注大小）
    let cornerAnn = Annotation(shape: .rectangle(CGRect(x: 240, y: 190, width: 60, height: 60)),
                               color: red, lineWidth: 4)
    tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 250), selection: selection,
                                            annotations: [cornerAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .rectTopRight),
                 "标注手柄与选区手柄重合 → 仍先认选中标注的手柄")

    // MARK: 9) 测量线：命中优先级 = 标签手柄 > 端点 > 线身

    let measureAnn = Annotation(shape: .line(from: CGPoint(x: 120, y: 130), to: CGPoint(x: 260, y: 130)),
                                color: red, lineWidth: 2, isMeasure: true)
    let measureContext = MeasureHitContext(pixelScale: 2, labelBounds: selection)
    let measureLabel = MeasureAnnotation.labelLayout(for: measureAnn, pixelScale: 2, bounds: selection)
    tb.expect(measureLabel != nil, "测量线有标签布局（判命中要用）")
    if let label = measureLabel {
        // 选中态：点标签 → 拖标签（不是拖端点、也不是拖整条线）
        tb.expectEqual(SelectionInteraction.press(at: label.center, selection: selection,
                                                annotations: [measureAnn], selectedAnnotationIndex: 0,
                                                activeTool: nil, measure: measureContext),
                       .resizeSelectedAnnotation(handle: .measureLabel),
                       "选中测量线 + 点在标签上 → 拖标签")
        tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 120, y: 130), selection: selection,
                                                annotations: [measureAnn], selectedAnnotationIndex: 0,
                                                activeTool: nil, measure: measureContext),
                       .resizeSelectedAnnotation(handle: .arrowTail),
                       "选中测量线 + 点在端点 → 拖端点（标签让位）")
        tb.expectEqual(SelectionInteraction.press(at: CGPoint(x: 190, y: 130), selection: selection,
                                                annotations: [measureAnn], selectedAnnotationIndex: 0,
                                                activeTool: nil, measure: measureContext),
                       .moveAnnotation(index: 0), "选中测量线 + 点在线上 → 拖整条线（几何平移）")
        // 标签贴在端点附近时优先认标签（热区 ≥ 20 点）
        let nearLabel = CGPoint(x: label.hitRect.maxX - 2, y: label.hitRect.midY)
        tb.expectEqual(SelectionInteraction.press(at: nearLabel, selection: selection,
                                                annotations: [measureAnn], selectedAnnotationIndex: 0,
                                                activeTool: nil, measure: measureContext),
                       .resizeSelectedAnnotation(handle: .measureLabel),
                       "标签热区边缘（≥ 20 点）也能抓住标签")
        // 未选中：点标签 = 命中这条标注（选中后可再拖标签）
        tb.expectEqual(SelectionInteraction.press(at: label.center, selection: selection,
                                                annotations: [measureAnn], selectedAnnotationIndex: nil,
                                                activeTool: nil, measure: measureContext),
                       .moveAnnotation(index: 0), "未选中 + 点标签 → 先选中并拖动这条测量线")
        tb.expectEqual(SelectionInteraction.annotationIndex(at: label.center, annotations: [measureAnn],
                                                           measure: measureContext), 0,
                       "⌘ 多选点标签也算命中这条测量线")
        // 线身中段（离标签远）不是手柄；端点仍是手柄
        tb.expect(SelectionInteraction.handle(at: CGPoint(x: 190, y: 130), for: measureAnn,
                                              measure: measureContext) == nil,
                  "测量线中段不是手柄（拖整条线）")
        tb.expectEqual(SelectionInteraction.handle(at: CGPoint(x: 260, y: 130), for: measureAnn,
                                                   measure: measureContext), .arrowTip,
                       "测量线终点仍是端点手柄")
        tb.expectEqual(SelectionInteraction.handle(at: label.center, for: measureAnn,
                                                   measure: measureContext), .measureLabel,
                       "给了测量上下文时标签命中标签手柄")
    }
    // 普通直线（没开测量）不受影响：点线上方不会命中标签
    let plainAnn = Annotation(shape: .line(from: CGPoint(x: 120, y: 130), to: CGPoint(x: 260, y: 130)),
                              color: red, lineWidth: 2)
    tb.expect(SelectionInteraction.handle(at: CGPoint(x: 190, y: 150), for: plainAnn,
                                          measure: measureContext) == nil,
              "普通直线没有标签手柄")
    tb.expectEqual(SelectionCursor.shape(for: .measureLabel), .openHand,
                   "测量标签手柄的光标是张开抓手")
    if let label = measureLabel {
        tb.expectEqual(SelectionInteraction.hoverCursor(at: label.center, selection: selection,
                                                        annotations: [measureAnn], selectedAnnotationIndex: 0,
                                                        activeTool: nil, measure: measureContext),
                       .grab, "悬停在测量标签上 → 可抓（抓手）")
    }

    if tb.failures == 0 {
        print("✅ SelectionInteraction \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionInteraction \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
