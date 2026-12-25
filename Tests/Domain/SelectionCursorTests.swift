import Cocoa

private let tb = TestBed("SelectionCursorTests.swift")

// 光标形状提示单测：选区外十字准星 / 选区内抓手 / 八向手柄 / 标注手柄 / 工具栏箭头

func runSelectionCursorTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let selection = CGRect(x: 100, y: 100, width: 200, height: 150)      // 100..300, 100..250
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let rectAnn = Annotation(shape: .rectangle(CGRect(x: 140, y: 140, width: 60, height: 40)), color: red, lineWidth: 4)
    let arrowAnn = Annotation(shape: .arrow(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)), color: red, lineWidth: 4)

    // MARK: 1) 无标注无工具：选区外十字 / 选区内抓手 / 手柄对应方向

    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 50, y: 60), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .crosshair, "选区外 → 十字准星")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .openHand, "选区内部 → 张开抓手（可移动）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeHorizontal, "右边中点 → 左右拉伸光标")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeVertical, "上边中点 → 上下拉伸光标")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 100, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalDownRight, "左上角 → ＼ 对角拉伸")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 250), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalUpRight, "右上角 → ／ 对角拉伸")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 100, y: 100), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalUpRight, "左下角 → ／ 对角拉伸")

    // MARK: 2) 工具激活 / 标注命中

    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .crosshair, "选了工具 + 在选区内 → 十字准星（马上要画新标注）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 140, y: 160), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .openHand, "工具激活 + 悬停在旧方框边框带 → 抓手（可拖它）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 150, y: 140), selection: selection, annotations: [arrowAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .openHand, "没工具 + 悬停在箭头线身 → 抓手")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 250, y: 120), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .arrow, "已有标注 + 选区内空白 → 箭头（大选区锁定，拖不动）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 140, y: 180), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeDiagonalDownRight, "选中方框的左上角手柄 → ＼ 对角拉伸")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 140), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: 0, activeTool: .rectangle),
                 .resizeDiagonalDownRight, "选中方框的右下角手柄 → ＼ 对角拉伸")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 180, y: 160), selection: selection, annotations: [arrowAnn],
                                       selectedAnnotationIndex: 0, activeTool: .arrow),
                 .openHand, "选中箭头的尖端手柄 → 抓手")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 50, y: 60), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil, isOverToolbar: true),
                 .arrow, "工具栏上 → 永远是箭头（那里是按钮）")

    // 新增工具：椭圆 / 直线
    let ellipseAnn = Annotation(shape: .ellipse(rect: CGRect(x: 140, y: 140, width: 60, height: 40)),
                                color: red, lineWidth: 4)
    let lineAnn = Annotation(shape: .line(from: CGPoint(x: 120, y: 120), to: CGPoint(x: 180, y: 160)),
                             color: red, lineWidth: 4)
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .ellipse),
                 .crosshair, "椭圆工具激活 + 选区内 → 十字准星")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .line),
                 .crosshair, "直线工具激活 + 选区内 → 十字准星")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 140, y: 180), selection: selection, annotations: [ellipseAnn],
                                       selectedAnnotationIndex: 0, activeTool: .ellipse),
                 .resizeDiagonalDownRight, "选中椭圆左上角手柄 → ＼ 对角拉伸")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 180, y: 160), selection: selection, annotations: [lineAnn],
                                       selectedAnnotationIndex: 0, activeTool: .line),
                 .openHand, "选中直线端点手柄 → 抓手")

    // MARK: 2.5) 有标注后仍可拖选区手柄 → 手柄点给拉伸光标（光标跟着 press 的优先级走）

    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeHorizontal, "有标注 + 右边中点手柄 → 左右拉伸光标（可拉选区大小）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 100, y: 250), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeDiagonalDownRight, "有标注 + 左上角手柄 → ＼ 对角拉伸光标")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .resizeHorizontal, "有标注 + 工具激活 + 手柄点 → 拉伸光标（不是十字准星）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 250, y: 220), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .crosshair, "有标注 + 工具激活 + 选区内非手柄空白 → 十字准星（画新标注）")

    // MARK: 2.6) 选区手柄只吃外侧 / 边框线：内侧近角点是移动 / 画标注，不是拉伸光标

    // (104,246) 在选区内侧、离左上角 4 点（hitTest 的 8pt 手柄容差带里）
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 104, y: 246), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .openHand, "内侧近角点 + 无标注无工具 → 张开抓手（按下是移动选区）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 104, y: 246), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .crosshair, "内侧近角点 + 工具激活 → 十字准星（按下是画新标注）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 104, y: 246), selection: selection, annotations: [rectAnn],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .arrow, "内侧近角点 + 有标注无工具 → 箭头（大选区锁定）")
    // 外侧 / 边框线上仍是拉伸光标
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 303, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeHorizontal, "选区外侧（右边手柄带）→ 左右拉伸光标")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 96), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: nil),
                 .resizeVertical, "选区外侧（下边手柄带）→ 上下拉伸光标")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [],
                                       selectedAnnotationIndex: nil, activeTool: .rectangle),
                 .resizeHorizontal, "边框线上 + 工具激活 → 仍是拉伸光标（外侧优先于 drawNew）")

    // MARK: 3) 手柄 → 光标方向（八向 + 标注手柄）

    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.left), .resizeHorizontal, "左 → ↔")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.right), .resizeHorizontal, "右 → ↔")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.top), .resizeVertical, "上 → ↕")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottom), .resizeVertical, "下 → ↕")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.topLeft), .resizeDiagonalDownRight, "左上 → ＼")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottomRight), .resizeDiagonalDownRight, "右下 → ＼")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.topRight), .resizeDiagonalUpRight, "右上 → ／")
    tb.expectEqual(SelectionCursor.shape(for: SelectionGeometry.Handle.bottomLeft), .resizeDiagonalUpRight, "左下 → ／")
    tb.expectEqual(SelectionCursor.shape(for: AnnotationHandle.rectTopRight), .resizeDiagonalUpRight, "标注右上角 → ／")
    tb.expectEqual(SelectionCursor.shape(for: AnnotationHandle.rectBottomLeft), .resizeDiagonalUpRight, "标注左下角 → ／")
    tb.expectEqual(SelectionCursor.shape(for: AnnotationHandle.arrowTail), .openHand, "箭头尾端 → 抓手")
    tb.expectEqual(SelectionCursor.shape(for: AnnotationHandle.arrowTip), .openHand, "箭头尖端 → 抓手")

    // MARK: 3) 多窗口选区（几何锁定）：移动 / 拉伸 / 重框的提示都退成箭头；标注工具与标注仍可用

    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                         selectedAnnotationIndex: nil, activeTool: nil,
                                         locksSelectionGeometry: true),
                   .arrow, "多窗口选区内部 → 箭头（不能移动）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 300, y: 180), selection: selection, annotations: [],
                                         selectedAnnotationIndex: nil, activeTool: nil,
                                         locksSelectionGeometry: true),
                   .arrow, "多窗口选区手柄位 → 箭头（没有手柄）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 50, y: 60), selection: selection, annotations: [],
                                         selectedAnnotationIndex: nil, activeTool: nil,
                                         locksSelectionGeometry: true),
                   .arrow, "多窗口选区外 → 箭头（不能再框选）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 200, y: 180), selection: selection, annotations: [],
                                         selectedAnnotationIndex: nil, activeTool: .rectangle,
                                         locksSelectionGeometry: true),
                   .crosshair, "多窗口选区 + 激活工具 → 仍可画标注（十字准星）")
    tb.expectEqual(SelectionCursor.shape(at: CGPoint(x: 150, y: 140), selection: selection, annotations: [rectAnn],
                                         selectedAnnotationIndex: nil, activeTool: nil,
                                         locksSelectionGeometry: true),
                   .openHand, "多窗口选区里选中已有标注 → 仍可拖（抓手）")

    if tb.failures == 0 {
        print("✅ SelectionCursor \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionCursor \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
