import CoreGraphics

private let tb = TestBed("SelectionSnapTests.swift")

// 吸附纯逻辑单测：窗口边 / 屏幕边吸附（带垂向有效范围）、阈值边界、建框起点不吸、遮挡剔除

func runSelectionSnapTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 屏幕 = 视图 bounds（0..1440, 0..900），两个候选窗口
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let windowA = CGRect(x: 100, y: 200, width: 600, height: 400)      // 100..700, 200..600
    let windowB = CGRect(x: 700, y: 100, width: 500, height: 300)      // 700..1200, 100..400
    let candidates = SelectionSnap.Candidates.make(fromRects: [windowA, windowB, screen])
    let aVerticalLines = SelectionSnap.Candidates.make(fromRects: [windowA]).verticals

    // MARK: 1) 候选生成（每条边带自己的有效范围）

    let single = SelectionSnap.Candidates.make(fromRects: [windowA])
    tb.expectEqual(single.verticals, [SelectionSnap.Line(coordinate: 100, span: 200...600),
                                    SelectionSnap.Line(coordinate: 700, span: 200...600)],
                 "窗口 → 两条垂直候选边（带 y 范围）")
    tb.expectEqual(single.horizontals, [SelectionSnap.Line(coordinate: 200, span: 100...700),
                                      SelectionSnap.Line(coordinate: 600, span: 100...700)],
                 "窗口 → 两条水平候选边（带 x 范围）")
    tb.expect(SelectionSnap.Candidates.make(fromRects: [.null, .zero]).isEmpty, "无效矩形被忽略 → 空候选")
    tb.expect(SelectionSnap.Candidates.make(fromRects: [screen]).verticals.count == 2, "屏幕 → 两条垂直候选边")
    tb.expect(SelectionSnap.threshold == 6, "吸附阈值默认 6pt")

    // MARK: 2) 单轴吸附（阈值边界 + 垂向范围过滤）

    tb.expectEqual(SelectionSnap.nearest(104, in: aVerticalLines, span: 300...300), 100, "4pt 内 → 吸到 100")
    tb.expectEqual(SelectionSnap.nearest(106, in: aVerticalLines, span: 300...300), 100,
                 "正好 6pt（阈值边界）→ 仍然吸附")
    tb.expect(SelectionSnap.nearest(106.5, in: aVerticalLines, span: 300...300) == nil,
            "6.5pt（超出阈值）→ 不吸")
    tb.expectEqual(SelectionSnap.nearest(697, in: aVerticalLines, span: 300...300), 700, "从左边靠近右边界也能吸")
    let nearby = [SelectionSnap.Line(coordinate: 700, span: 0...900),
                  SelectionSnap.Line(coordinate: 694, span: 0...900)]
    tb.expectEqual(SelectionSnap.nearest(693, in: nearby, span: 300...300), 694, "两个候选都在阈值内 → 取最近的")
    tb.expectEqual(SelectionSnap.nearest(3, in: [SelectionSnap.Line(coordinate: 0, span: 0...100),
                                               SelectionSnap.Line(coordinate: 6, span: 0...100)],
                                       span: 50...50), 0, "等距 → 取较小者（结果确定）")
    tb.expect(SelectionSnap.nearest(104, in: aVerticalLines, span: 0...50) == nil,
            "垂向范围够不着（窗口 y 200..600，光标 y 50）→ 不吸这条边")
    tb.expectEqual(SelectionSnap.nearest(104, in: aVerticalLines, span: 195...195), 100,
                 "垂向范围差 5pt（阈值内挨着窗口底边）→ 算够得着")
    tb.expect(SelectionSnap.nearest(500, in: [], span: 0...900) == nil, "没有候选 → nil")
    tb.expectEqual(SelectionSnap.snap(500, to: [], span: 0...900), 500, "没有候选 → 原值不变")
    tb.expectEqual(SelectionSnap.snap(110, to: aVerticalLines, span: 300...300), 110, "默认阈值 6 内没有 → 原值")
    tb.expectEqual(SelectionSnap.snap(110, to: aVerticalLines, span: 300...300, threshold: 12), 100,
                 "自定义阈值 12 → 吸过去")

    // MARK: 3) 点吸附（窗口角 / 屏幕角 / 远处窗口不吸）

    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 104, y: 596), candidates: candidates),
                 CGPoint(x: 100, y: 600), "点同时吸到窗口的角（x / y 各自吸附）")
    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 1435, y: 4), candidates: candidates),
                 CGPoint(x: 1440, y: 0), "点吸到屏幕右下角")
    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 3, y: 897), candidates: candidates),
                 CGPoint(x: 0, y: 900), "点吸到屏幕左上角")
    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 430, y: 430), candidates: candidates),
                 CGPoint(x: 430, y: 430), "阈值外 → 点不动")
    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 104, y: 50), candidates: candidates),
                 CGPoint(x: 104, y: 50),
                 "窗口 A 在 y 200..600，光标 y 50 远离它 → x 不再被窗口 A 的左边（100）吸走")
    tb.expectEqual(SelectionSnap.snapPoint(CGPoint(x: 430, y: 430), candidates: .empty),
                 CGPoint(x: 430, y: 430), "无候选 → 点不动")

    // MARK: 4) 建框（只吸拖动点，起点保持按下位置）

    let dragRect = SelectionSnap.rect(from: CGPoint(x: 98, y: 202), to: CGPoint(x: 704, y: 604),
                                      candidates: candidates)
    tb.expectEqual(dragRect, CGRect(x: 98, y: 202, width: 602, height: 398),
                 "建框：起点 (98,202) 不被吸走，只吸拖动点到 (700,600)")
    tb.expectEqual(dragRect.minX, 98, "起点就在窗口边外 2pt 按下 → 保持 98（不会被拽到 100）")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 704, y: 604), to: CGPoint(x: 98, y: 202),
                                    candidates: candidates),
                 CGRect(x: 100, y: 200, width: 604, height: 404),
                 "反向拖：起点 (704,604) 保持，拖动点吸到 (100,200)")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 430, y: 430), to: CGPoint(x: 600, y: 520),
                                    candidates: candidates),
                 CGRect(x: 430, y: 430, width: 170, height: 90),
                 "无候选命中 → 就是普通建框（走原 SelectionGeometry）")

    // MARK: 5) 矩形四边吸附

    tb.expectEqual(SelectionSnap.snapRect(CGRect(x: 103, y: 197, width: 594, height: 406), candidates: candidates),
                 CGRect(x: 100, y: 200, width: 600, height: 400), "四条边各自吸到最近的窗口边")
    tb.expectEqual(SelectionSnap.snapRect(CGRect(x: 302, y: 300, width: 200, height: 100), candidates: .empty),
                 CGRect(x: 302, y: 300, width: 200, height: 100), "无候选 → 矩形不变")
    let squeezed = SelectionSnap.snapRect(CGRect(x: 101, y: 301, width: 3, height: 50), candidates: candidates)
    tb.expect(squeezed.width >= 0, "两条边吸到同一处时不出现负宽")
    tb.expectEqual(squeezed.minX, 100, "窄框两条边都吸到 100 → 起点 100")
    tb.expectEqual(SelectionSnap.snapRect(CGRect(x: 302, y: 700, width: 200, height: 100), candidates: candidates),
                 CGRect(x: 302, y: 700, width: 200, height: 100),
                 "矩形在 y 700..800：上面两个窗口都够不着 → x 不被它们的边吸走")

    // MARK: 6) 拉伸（只吸被拖的边，跨度按 base 算）

    let base = CGRect(x: 100, y: 200, width: 200, height: 150)      // 100..300, 200..350
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 696, y: 320),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 600, height: 150), "拖右边 → 右边吸到 700")
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 696, y: 396),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 600, height: 150), "拖右边只吸 x，y 完全不参与（上边保持 350）")
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .top, to: CGPoint(x: 250, y: 596),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 200, height: 400), "拖上边 → 上边吸到 600")
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .topLeft, to: CGPoint(x: 104, y: 597),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 200, height: 400), "拖角手柄 → x / y 都吸")
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 1500, y: 300),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 1340, height: 150), "拉伸超出屏幕 → 夹在 bounds 内")
    tb.expectEqual(SelectionSnap.resized(base: base, handle: .left, to: CGPoint(x: 250, y: 300),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 250, y: 200, width: 50, height: 150), "拖过对边 → 归一化，不出现负宽")
    tb.expectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 696, y: 396), handle: .bottom, candidates: candidates),
                 CGPoint(x: 696, y: 400), "上下边手柄只吸 y（396 距 400 为 4 → 吸到 400），x 不动")
    tb.expectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 102, y: 396), handle: .left, candidates: candidates),
                 CGPoint(x: 100, y: 396), "左右边手柄只吸 x，y 保持原值")
    tb.expectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 104, y: 50), handle: .right, candidates: candidates,
                                                base: CGRect(x: 200, y: 100, width: 100, height: 50)),
                 CGPoint(x: 104, y: 50),
                 "选区在 y 100..150：windowA 左边（100）的 y 范围 200..600 够不着 → 不吸")
    tb.expectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 104, y: 50), handle: .right, candidates: candidates,
                                                base: CGRect(x: 200, y: 250, width: 100, height: 50)),
                 CGPoint(x: 100, y: 50),
                 "同一鼠标点，选区在 y 250..300（windowA 跨度内）→ 左边 100 正常吸")

    // MARK: 7) 移动（整块吸附 + 夹取）

    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 100, y: 200, width: 200, height: 150),
                                     to: CGPoint(x: 115, y: 215), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 100, y: 200, width: 200, height: 150), "移动 5pt → 整块吸回窗口边")
    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 400, y: 400, width: 100, height: 100),
                                     to: CGPoint(x: 430, y: 430), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 420, y: 420, width: 100, height: 100), "阈值外 → 普通移动（和 SelectionGeometry.moved 一致）")
    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 400, y: 700, width: 100, height: 100),
                                     to: CGPoint(x: 414, y: 714), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 404, y: 704, width: 100, height: 100),
                 "选区在屏幕下方 y 700+：上方窗口的 y 边够不着，不误吸")
    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 300, y: 300, width: 100, height: 100),
                                     to: CGPoint(x: 1439, y: 1439), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 1340, y: 800, width: 100, height: 100), "移动超出屏幕 → 夹在 bounds 内（右 / 上边贴屏幕边）")
    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 300, y: 300, width: 100, height: 100),
                                     to: CGPoint(x: -500, y: -500), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 0, y: 0, width: 100, height: 100), "往左上拖出屏幕 → 夹到 (0, 0)")
    let line700 = SelectionSnap.Line(coordinate: 700, span: 0...900)
    tb.expectEqual(SelectionSnap.moveDelta(forEdges: [500, 704], to: [line700], span: 0...900), -4,
                 "整块移动：右边贴 700 → 偏移 -4")
    tb.expectEqual(SelectionSnap.moveDelta(forEdges: [693, 704], to: [line700], span: 0...900), -4,
                 "两条边里只有更近的 704 在阈值内 → 偏移 -4")
    tb.expectEqual(SelectionSnap.moveDelta(forEdges: [500, 600], to: [line700], span: 0...900), 0,
                 "都不在阈值内 → 偏移 0")
    tb.expectEqual(SelectionSnap.moved(rect: CGRect(x: 100, y: 200, width: 200, height: 150),
                                     to: CGPoint(x: 115, y: 215), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: .empty),
                 CGRect(x: 105, y: 205, width: 200, height: 150), "无候选 → 就是普通移动")

    // MARK: 8) 遮挡剔除（前 → 后顺序，扣掉被完全盖住的窗口）

    let backA = SelectionSnap.OrderedWindow(frame: CGRect(x: 100, y: 100, width: 300, height: 300), obscures: true)
    let front = SelectionSnap.OrderedWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 600), obscures: true)
    tb.expectEqual(SelectionSnap.visibleWindows(from: [front, backA]), [front.frame],
                 "后面的小窗口被前面的不透明大窗口完全盖住 → 剔除（同 bounds 叠层只留最前面）")
    tb.expectEqual(SelectionSnap.visibleWindows(from: [backA, front]), [backA.frame, front.frame],
                 "顺序反过来（小窗在前）→ 两个都在")
    let partial = SelectionSnap.OrderedWindow(frame: CGRect(x: 500, y: 500, width: 300, height: 300), obscures: true)
    tb.expectEqual(SelectionSnap.visibleWindows(from: [front, partial]), [front.frame, partial.frame],
                 "只盖住一部分 → 保留")
    let translucent = SelectionSnap.OrderedWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 600), obscures: false)
    tb.expectEqual(SelectionSnap.visibleWindows(from: [translucent, backA]), [translucent.frame, backA.frame],
                 "半透明 / 淡出中的窗口不算遮挡")
    let leftHalf = SelectionSnap.OrderedWindow(frame: CGRect(x: 100, y: 100, width: 150, height: 300), obscures: true)
    let rightHalf = SelectionSnap.OrderedWindow(frame: CGRect(x: 250, y: 100, width: 150, height: 300), obscures: true)
    tb.expectEqual(SelectionSnap.visibleWindows(from: [leftHalf, rightHalf, backA]),
                 [leftHalf.frame, rightHalf.frame],
                 "两个不透明窗口拼起来盖满后面窗口 → 剔除")
    let frameHole = SelectionSnap.OrderedWindow(frame: CGRect(x: 200, y: 200, width: 100, height: 100), obscures: true)
    tb.expectEqual(SelectionSnap.visibleWindows(from: [frameHole, backA]), [frameHole.frame, backA.frame],
                 "中间挖掉一块（四周还露着）→ 保留")

    // MARK: 9) 夹取辅助

    tb.expectEqual(SelectionSnap.clamped(CGPoint(x: -20, y: 5000), in: screen), CGPoint(x: 0, y: 900), "点夹进 bounds")
    tb.expectEqual(SelectionSnap.clamped(CGRect(x: -50, y: 880, width: 200, height: 100), in: screen),
                 CGRect(x: 0, y: 800, width: 200, height: 100), "矩形整块夹进 bounds（尺寸不变）")

    // MARK: 10) 单击窗口（iShot 式：点击高亮窗口 → 整个窗口做成选区）

    let smallWindow = CGRect(x: 200, y: 250, width: 200, height: 150)   // 落在 windowA 里的小窗口
    // 输入按前后顺序（front → back，就是 visibleWindows 的输出顺序）
    tb.expectEqual(SelectionSnap.topmostWindow(at: CGPoint(x: 300, y: 300), in: [smallWindow, windowA]),
                 smallWindow, "小窗在前（大窗在后）→ 取前面的小窗口")
    tb.expectEqual(SelectionSnap.topmostWindow(at: CGPoint(x: 300, y: 300), in: [windowA, smallWindow]),
                 windowA, "大窗在前盖住小窗 → 取前面的大窗（不再按面积最小越级选到后面的小窗）")
    tb.expectEqual(SelectionSnap.topmostWindow(at: CGPoint(x: 650, y: 550), in: [windowA, smallWindow]),
                 windowA, "只在大窗口里 → 取大窗口")
    tb.expect(SelectionSnap.topmostWindow(at: CGPoint(x: 10, y: 10), in: [windowA, smallWindow]) == nil,
            "不在任何窗口里 → nil")

    tb.expect(SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100)),
            "原地松手 → 单击")
    tb.expect(SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 102, y: 100)),
            "位移 2pt（容差内）→ 仍算单击")
    tb.expect(!SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 104, y: 100)),
            "位移 4pt（超出容差）→ 算拖拽")

    let clickCandidate = SelectionSnap.Candidates.make(fromRects: [windowA, windowB, screen])
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 300, y: 400),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 windowA, "单击窗口 → 整个窗口作为选区")
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 301, y: 401),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 windowA, "手抖 1pt 的单击 → 仍命中窗口整体")
    tb.expect(SelectionSnap.finishedCreating(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10, y: 10),
                                           windowFrames: [windowA, windowB], candidates: clickCandidate).isNull,
            "单击空白桌面 → 没有选区（.null）")
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 98, y: 202), to: CGPoint(x: 704, y: 604),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 CGRect(x: 98, y: 202, width: 602, height: 398),
                 "拖拽建框 → 起点保持，拖动点吸附后建框")

    // MARK: 11) Shift 约束正方形（吸附之后按长边拉正）

    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140),
                                    candidates: .empty, constrainSquare: true),
                 CGRect(x: 100, y: 100, width: 80, height: 80), "Shift 建框 → 80×80 正方形")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 80, y: 140),
                                    candidates: .empty, constrainSquare: true),
                 CGRect(x: 60, y: 100, width: 40, height: 40), "Shift 向左上拖 → 40×40 正方形")
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140),
                                                windowFrames: [], candidates: .empty, constrainSquare: true),
                 CGRect(x: 100, y: 100, width: 80, height: 80), "finishedCreating 拖拽也支持 Shift 正方形")

    // MARK: 12) 按住 Control 从中心缩放（centered）：对称矩形 + 与 Shift / 吸附 / Option 叠加

    // 纯几何：以按下点为圆心向两侧等量扩展（半宽 / 半高 = 拖动点到按下点的距离）
    tb.expectEqual(SelectionGeometry.centeredRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140)),
                 CGRect(x: 20, y: 60, width: 160, height: 80),
                 "中心缩放：半宽 80 / 半高 40 的对称矩形")
    tb.expectEqual(SelectionGeometry.centeredRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 60, y: 80)),
                 CGRect(x: 60, y: 80, width: 80, height: 40),
                 "反向拖（左下）结果同样以按下点为中心")
    tb.expectEqual(SelectionGeometry.centeredRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100)),
                 CGRect(x: 100, y: 100, width: 0, height: 0), "原地不动 → 零面积")
    // 等价定义：「点 = anchor + (p - anchor) * 2」= 从镜像点到拖动点拉框
    tb.expectEqual(SelectionGeometry.rect(from: CGPoint(x: 20, y: 60), to: CGPoint(x: 180, y: 140)),
                 SelectionGeometry.centeredRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140)),
                 "中心对称矩形 = 从 anchor 的镜像点到拖动点的矩形")

    // SelectionSnap.rect：吸附后再中心展开
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140),
                                    candidates: .empty, centered: true),
                 CGRect(x: 20, y: 60, width: 160, height: 80), "centered 建框（无候选）")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 698, y: 400),
                                    candidates: candidates, centered: true),
                 CGRect(x: -100, y: 200, width: 800, height: 200),
                 "吸附（698 → 700）后按半宽 400 / 半高 100 中心展开")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 698, y: 400),
                                    candidates: .empty, centered: true),
                 CGRect(x: -98, y: 200, width: 796, height: 200),
                 "按住 Option 关吸附：按原始拖动点 698 中心展开（不吸到 700）")

    // Control + Shift：中心对称正方形（边长 = 2 × 长边距离），两种叠加顺序结果一致
    let centeredSquare = SelectionSnap.rect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140),
                                            candidates: .empty, constrainSquare: true, centered: true)
    tb.expectEqual(centeredSquare, CGRect(x: 20, y: 20, width: 160, height: 160),
                 "Control + Shift → 中心对称正方形")
    let centerFirst = SelectionGeometry.centeredRect(from: CGPoint(x: 100, y: 100),
                                                     to: CGPoint(x: 180, y: 140))
    let halfSide = max(centerFirst.width, centerFirst.height) / 2
    tb.expectEqual(CGRect(x: 100 - halfSide, y: 100 - halfSide, width: halfSide * 2, height: halfSide * 2),
                 centeredSquare, "先中心再正方形 与 先正方形再中心 结果一致")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 698, y: 340),
                                    candidates: candidates, constrainSquare: true, centered: true),
                 CGRect(x: -100, y: -100, width: 800, height: 800),
                 "中心 + Shift + 吸附：拖动点先吸到 700 → 边长 800 的中心正方形")
    tb.expectEqual(SelectionSnap.rect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 60, y: 80),
                                    candidates: .empty, constrainSquare: true, centered: true),
                 CGRect(x: 60, y: 60, width: 80, height: 80),
                 "反向拖 + Shift：边长 80 的中心正方形")

    // finishedCreating：拖拽按中心建框；单击选窗口不受影响
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 380, y: 340),
                                                windowFrames: [windowA, windowB], candidates: .empty,
                                                centered: true),
                 CGRect(x: 220, y: 260, width: 160, height: 80), "finishedCreating 支持 centered")
    tb.expectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 300, y: 400),
                                                windowFrames: [windowA, windowB], candidates: .empty,
                                                centered: true),
                 windowA, "centered 不改变单击选窗口")

    // MARK: 13) 拉伸按住 Shift（proportional）：吸附后锁宽高比，结果仍夹在 bounds 内

    let aspectBase = CGRect(x: 100, y: 200, width: 200, height: 150)   // 4:3，x 100..300 y 200..350
    tb.expectEqual(SelectionSnap.resized(base: aspectBase, handle: .right, to: CGPoint(x: 696, y: 320),
                                        candidates: candidates, bounds: screen, proportional: true),
                   CGRect(x: 100, y: 50, width: 600, height: 450),
                   "Shift 右边：吸附到 700 后按 4:3 放大，高度以中线为中心伸缩")
    tb.expectEqual(SelectionSnap.resized(base: CGRect(x: 100, y: 700, width: 200, height: 100),
                                        handle: .topRight, to: CGPoint(x: 696, y: 896),
                                        candidates: candidates, bounds: screen, proportional: true),
                   CGRect(x: 100, y: 700, width: 400, height: 200),
                   "Shift 四角等比 + 吸附 + bounds：宽方向要 3x、顶边只够 2x → 按顶边夹回 400×200")
    tb.expectEqual(SelectionSnap.resized(base: aspectBase, handle: .right, to: CGPoint(x: 696, y: 320),
                                        candidates: candidates, bounds: screen),
                   CGRect(x: 100, y: 200, width: 600, height: 150),
                   "不按 Shift 仍走原自由拉伸")

    if tb.failures == 0 {
        print("✅ SelectionSnap \(tb.checks) 项断言全部通过")
    } else {
        print("❌ SelectionSnap \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
