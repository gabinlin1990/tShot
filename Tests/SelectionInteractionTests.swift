import Cocoa

// 交互 reducer 单测：SelectionInteraction.press 的判定优先级
private var interFailures = 0
private var interChecks = 0

private func iExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    interChecks += 1
    if !condition {
        interFailures += 1
        print("  ✗ SelectionInteractionTests.swift:\(line)  \(message)")
    }
}

private func iExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    iExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runSelectionInteractionTests() -> Int {
    interFailures = 0
    interChecks = 0

    let selection = CGRect(x: 100, y: 100, width: 200, height: 150)   // (100..300, 100..250)
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let rectAnn = Annotation(shape: .rectangle(CGRect(x: 140, y: 140, width: 60, height: 40)), color: red, lineWidth: 4)
    let arrowAnn = Annotation(shape: .arrow(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)), color: red, lineWidth: 4)
    let brushAnn = Annotation(shape: .brush(points: [CGPoint(x: 110, y: 110), CGPoint(x: 160, y: 110)]), color: red, lineWidth: 4)
    let textAnn = Annotation(shape: .text(rect: CGRect(x: 200, y: 200, width: 60, height: 24), text: "hi", fontFamily: ""),
                             color: red, lineWidth: 20)
    let mosaicAnn = Annotation(shape: .mosaic(rect: CGRect(x: 110, y: 210, width: 40, height: 30)), color: .white, lineWidth: 10)

    // MARK: 1) 无标注、无工具：选区内部移动 / 手柄拉伸 / 外部重新框选

    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .movingSelection, "点在选区内部 → 移动选区")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 300, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .right), "点在右边中点手柄 → 拉伸")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 100, y: 250), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .resizingSelection(handle: .topLeft), "点在左上角手柄 → 拉伸")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 50, y: 60), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .creatingSelection, "点在选区外 → 重新框选")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: .null,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: nil),
                 .creatingSelection, "没有选区 → 重新框选")

    // MARK: 2) 有标注（无工具）：点中主体 → 移动标注；空白 → 锁定选区

    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中方框主体 → 移动它")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 120), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .lockedSelection, "有标注时点选区空白 → 锁定选区")

    // 叠放：后画的在上层
    let overlap = Annotation(shape: .rectangle(CGRect(x: 150, y: 150, width: 40, height: 30)), color: red, lineWidth: 4)
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn, overlap], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 1), "重叠处命中后画的标注（下标 1）")

    // 各类形态的主体命中
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 150, y: 140), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中箭身 → 移动箭头")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 135, y: 112), selection: selection,
                                            annotations: [brushAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中画笔折线附近 → 移动画笔")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 230, y: 212), selection: selection,
                                            annotations: [textAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中文本框 → 移动文本")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 130, y: 225), selection: selection,
                                            annotations: [mosaicAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 .moveAnnotation(index: 0), "点中马赛克 → 移动马赛克")

    // MARK: 3) 工具激活：点旧标注主体 → 仍先选中/拖动它；点选区内空白 → 才画新的

    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .moveAnnotation(index: 0), "方框工具激活 + 点在旧方框上 → 选中/拖动旧标注（不抢画新标注）")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 170, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .brush),
                 .moveAnnotation(index: 0), "画笔工具激活 + 点在旧标注上 → 也是选中/拖动旧标注")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .drawNew(tool: .rectangle), "工具激活 + 点在选区内空白 → 画新标注（方框）")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 220), selection: selection,
                                            annotations: [], selectedAnnotationIndex: nil, activeTool: .brush),
                 .drawNew(tool: .brush), "画笔工具 + 空白处 → drawNew(.brush)")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 50, y: 60), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: .arrow),
                 .lockedSelection, "工具有但点在选区外、且有标注 → 锁定选区")

    // 用户场景：箭头工具一直激活，可以直接点选切换不同的箭头
    let arrowA = Annotation(shape: .arrow(from: CGPoint(x: 110, y: 110), to: CGPoint(x: 150, y: 120)), color: red, lineWidth: 4)
    let arrowB = Annotation(shape: .arrow(from: CGPoint(x: 220, y: 200), to: CGPoint(x: 280, y: 230)), color: red, lineWidth: 4)
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 215), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: .arrow),
                 .moveAnnotation(index: 1), "箭头工具激活 + 已选中箭头 A，点箭头 B 主体 → 切到 B（index 1）")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 250, y: 215), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: nil),
                 .moveAnnotation(index: 1), "没工具时点箭头 B → 同样切到 B")
    // 但选中箭头 A 的手柄仍然最优先（即使工具激活）
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 150, y: 120), selection: selection,
                                            annotations: [arrowA, arrowB], selectedAnnotationIndex: 0, activeTool: .arrow),
                 .resizeSelectedAnnotation(handle: .arrowTip), "箭头工具激活 + 拖箭头 A 尖端 → 仍是改指向（手柄优先）")

    // MARK: 4) 选中标注的手柄：最高优先级（压过工具激活）

    let handlePoint = CGPoint(x: 140, y: 180)   // rectAnn 左边中点不是手柄（手柄只在四角）；用左上角 (140,180)
    iExpectEqual(SelectionInteraction.press(at: handlePoint, selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeSelectedAnnotation(handle: .rectTopLeft), "选中方框四角手柄 → 改大小（优先于画新标注）")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 SelectionInteraction.press(at: CGPoint(x: 140, y: 160), selection: selection,
                                            annotations: [rectAnn], selectedAnnotationIndex: nil, activeTool: nil),
                 "选中但不按手柄 → 与未选中同结果（走主体/锁定）")

    // 箭头两端手柄
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 180, y: 160), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTip), "选中箭头尖端 → 转指向")
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 120, y: 120), selection: selection,
                                            annotations: [arrowAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .resizeSelectedAnnotation(handle: .arrowTail), "选中箭头尾端 → 改起点")

    // 画笔没有手柄：选中时不受手柄分支影响（点主体仍是移动）
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 135, y: 110), selection: selection,
                                            annotations: [brushAnn], selectedAnnotationIndex: 0, activeTool: nil),
                 .moveAnnotation(index: 0), "选中画笔没有手柄 → 仍走主体移动")
    iExpect(SelectionInteraction.handle(at: CGPoint(x: 110, y: 110), for: brushAnn) == nil, "画笔无手柄")
    iExpect(SelectionInteraction.handle(at: CGPoint(x: 140, y: 140), for: rectAnn) == .rectBottomLeft, "方框左下角手柄")
    iExpect(SelectionInteraction.handle(at: CGPoint(x: 260, y: 224), for: textAnn) == .rectTopRight, "文本框四角也可抓手柄")
    iExpect(SelectionInteraction.handle(at: CGPoint(x: 150, y: 240), for: mosaicAnn) == .rectTopRight, "马赛克四角手柄")
    iExpect(SelectionInteraction.handle(at: CGPoint(x: 170, y: 160), for: rectAnn) == nil, "主体中间不是手柄")

    // 选中下标越界 → 忽略（不崩、不误判成手柄）
    iExpectEqual(SelectionInteraction.press(at: CGPoint(x: 200, y: 180), selection: selection,
                                            annotations: [], selectedAnnotationIndex: 9, activeTool: nil),
                 .movingSelection, "越界选中下标被忽略")

    // MARK: 5) 双击文本标注的命中（textAnnotationIndex：只认文本，重叠取上层）

    let textA = Annotation(shape: .text(rect: CGRect(x: 150, y: 150, width: 80, height: 20), text: "A", fontFamily: ""),
                           color: red, lineWidth: 20)
    let textB = Annotation(shape: .text(rect: CGRect(x: 170, y: 150, width: 80, height: 20), text: "B", fontFamily: ""),
                           color: red, lineWidth: 20)
    iExpectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: [rectAnn, textA]),
                 1, "只认文本标注（同区域的方框不算）")
    iExpectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 180, y: 160), annotations: [textA, textB]),
                 1, "重叠文本取上层（后画的 B）")
    iExpectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: [textA, textB]),
                 0, "没被 B 盖住的地方命中 A")
    iExpectEqual(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 154, y: 152), annotations: [textA]),
                 0, "贴近框边（容差 4 内）也能双击到")
    iExpect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 170, y: 160), annotations: [rectAnn]) == nil,
            "只有方框（没有文本）→ nil")
    iExpect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 290, y: 120), annotations: [textA, textB]) == nil,
            "文本框外 → nil")
    iExpect(SelectionInteraction.textAnnotationIndex(at: CGPoint(x: 160, y: 160), annotations: []) == nil,
            "没有标注 → nil")

    if interFailures == 0 {
        print("✅ SelectionInteraction \(interChecks) 项断言全部通过")
    } else {
        print("❌ SelectionInteraction \(interFailures)/\(interChecks) 项断言失败")
    }
    return interFailures
}
