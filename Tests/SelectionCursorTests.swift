import Cocoa

// 光标形状提示单测：选区外十字准星 / 选区内抓手 / 八向手柄 / 标注手柄 / 工具栏箭头
private var cursorFailures = 0
private var cursorChecks = 0

private func cExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    cursorChecks += 1
    if actual != expected {
        cursorFailures += 1
        print("  ✗ SelectionCursorTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

func runSelectionCursorTests() -> Int {
    cursorFailures = 0
    cursorChecks = 0

    let selection = CGRect(x: 100, y: 100, width: 200, height: 150)      // 100..300, 100..250
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let rectAnn = Annotation(shape: .rectangle(CGRect(x: 140, y: 140, width: 60, height: 40)), color: red, lineWidth: 4)
    let arrowAnn = Annotation(shape: .arrow(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)), color: red, lineWidth: 4)

    // MARK: 1) 无标注无工具：选区外十字 / 选区内抓手 / 手柄对应方向

    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 50, y: 60), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .crosshair, "选区外 → 十字准星")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .openHand, "选区内部 → 张开抓手（可移动）")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeHorizontal, "右边中点 → 左右拉伸光标")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeVertical, "上边中点 → 上下拉伸光标")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 100, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalDownRight, "左上角 → ＼ 对角拉伸")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalUpRight, "右上角 → ／ 对角拉伸")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 100, y: 100), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalUpRight, "左下角 → ／ 对角拉伸")

    // MARK: 2) 工具激活 / 标注命中

    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .crosshair, "选了工具 + 在选区内 → 十字准星（马上要画新标注）")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 140, y: 160), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .openHand, "工具激活 + 悬停在旧方框边框带 → 抓手（可拖它）")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 150, y: 140), selection: selection, annotations: [arrowAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .openHand, "没工具 + 悬停在箭头线身 → 抓手")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 250, y: 120), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .arrow, "已有标注 + 选区内空白 → 箭头（大选区锁定，拖不动）")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 140, y: 180), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeDiagonalDownRight, "选中方框的左上角手柄 → ＼ 对角拉伸")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 140), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeDiagonalDownRight, "选中方框的右下角手柄 → ＼ 对角拉伸")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 180, y: 160), selection: selection, annotations: [arrowAnn],
                                       selectedAnnotationIndex: 0, activeTool: .arrow),
                 .openHand, "选中箭头的尖端手柄 → 抓手")
    cExpectEqual(SelectionCursor.shape(at: CGPoint(x: 50, y: 60), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil, isOverToolbar: true),
                 .arrow, "工具栏上 → 永远是箭头（那里是按钮）")

    // MARK: 3) 手柄 → 光标方向（八向 + 标注手柄）

    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.left), .resizeHorizontal, "左 → ↔")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.right), .resizeHorizontal, "右 → ↔")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.top), .resizeVertical, "上 → ↕")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottom), .resizeVertical, "下 → ↕")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.topLeft), .resizeDiagonalDownRight, "左上 → ＼")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottomRight), .resizeDiagonalDownRight, "右下 → ＼")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.topRight), .resizeDiagonalUpRight, "右上 → ／")
    cExpectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottomLeft), .resizeDiagonalUpRight, "左下 → ／")
    cExpectEqual(SelectionCursor.shape(for: AnnotationHandle.rectTopRight), .resizeDiagonalUpRight, "标注右上角 → ／")
    cExpectEqual(SelectionCursor.shape(for: AnnotationHandle.rectBottomLeft), .resizeDiagonalUpRight, "标注左下角 → ／")
    cExpectEqual(SelectionCursor.shape(for: AnnotationHandle.arrowTail), .openHand, "箭头尾端 → 抓手")
    cExpectEqual(SelectionCursor.shape(for: AnnotationHandle.arrowTip), .openHand, "箭头尖端 → 抓手")

    if cursorFailures == 0 {
        print("✅ SelectionCursor \(cursorChecks) 项断言全部通过")
    } else {
        print("❌ SelectionCursor \(cursorFailures)/\(cursorChecks) 项断言失败")
    }
    return cursorFailures
}
