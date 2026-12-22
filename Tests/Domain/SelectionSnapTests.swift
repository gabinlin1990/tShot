import CoreGraphics

// 吸附纯逻辑单测：窗口边 / 屏幕边吸附、阈值边界、无候选、矩形边吸附、移动夹取
private var snapFailures = 0
private var snapChecks = 0

private func sExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    snapChecks += 1
    if !condition {
        snapFailures += 1
        print("  ✗ SelectionSnapTests.swift:\(line)  \(message)")
    }
}

private func sExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    sExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runSelectionSnapTests() -> Int {
    snapFailures = 0
    snapChecks = 0

    // 屏幕 = 视图 bounds（0..1440, 0..900），两个候选窗口
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let windowA = CGRect(x: 100, y: 200, width: 600, height: 400)      // 100..700, 200..600
    let windowB = CGRect(x: 700, y: 100, width: 500, height: 300)      // 700..1200, 100..400
    let candidates = SelectionSnap.Candidates.make(fromRects: [windowA, windowB, screen])
    // 垂直候选：100 / 700 / 0 / 1440；水平候选：200 / 600 / 100 / 400 / 0 / 900

    // MARK: 1) 候选生成

    let single = SelectionSnap.Candidates.make(fromRects: [windowA])
    sExpectEqual(single.verticals, [100, 700], "窗口 → 两条垂直候选边（minX / maxX）")
    sExpectEqual(single.horizontals, [200, 600], "窗口 → 两条水平候选边（minY / maxY）")
    sExpect(SelectionSnap.Candidates.make(fromRects: [.null, .zero]).isEmpty, "无效矩形被忽略 → 空候选")
    sExpect(SelectionSnap.Candidates.make(fromRects: [screen]).verticals.count == 2, "屏幕 → 两条垂直候选边")
    sExpect(SelectionSnap.threshold == 8, "吸附阈值默认 8pt")

    // MARK: 2) 单轴吸附（阈值边界）

    sExpectEqual(SelectionSnap.nearest(104, in: [100, 700]), 100, "4pt 内 → 吸到 100")
    sExpectEqual(SelectionSnap.nearest(108, in: [100, 700]), 100, "正好 8pt（阈值边界）→ 仍然吸附")
    sExpect(SelectionSnap.nearest(108.5, in: [100, 700]) == nil, "8.5pt（超出阈值）→ 不吸")
    sExpectEqual(SelectionSnap.nearest(697, in: [100, 700]), 700, "从左边靠近右边界也能吸")
    sExpectEqual(SelectionSnap.nearest(693, in: [700, 694]), 694, "两个候选都在阈值内 → 取最近的")
    sExpectEqual(SelectionSnap.nearest(7, in: [0, 14]), 0, "等距 → 取较小者（结果确定）")
    sExpect(SelectionSnap.nearest(500, in: []) == nil, "没有候选 → nil")
    sExpectEqual(SelectionSnap.snap(500, to: []), 500, "没有候选 → 原值不变")
    sExpectEqual(SelectionSnap.snap(110, to: [100]), 110, "默认阈值 8 内没有 → 原值")
    sExpectEqual(SelectionSnap.snap(110, to: [100], threshold: 12), 100, "自定义阈值 12 → 吸过去")

    // MARK: 3) 点吸附（窗口角 / 屏幕角）

    sExpectEqual(SelectionSnap.snapPoint(CGPoint(x: 104, y: 596), candidates: candidates),
                 CGPoint(x: 100, y: 600), "点同时吸到窗口的角（x / y 各自吸附）")
    sExpectEqual(SelectionSnap.snapPoint(CGPoint(x: 1435, y: 4), candidates: candidates),
                 CGPoint(x: 1440, y: 0), "点吸到屏幕右下角")
    sExpectEqual(SelectionSnap.snapPoint(CGPoint(x: 3, y: 897), candidates: candidates),
                 CGPoint(x: 0, y: 900), "点吸到屏幕左上角")
    sExpectEqual(SelectionSnap.snapPoint(CGPoint(x: 430, y: 430), candidates: candidates),
                 CGPoint(x: 430, y: 430), "阈值外 → 点不动")
    sExpectEqual(SelectionSnap.snapPoint(CGPoint(x: 430, y: 430), candidates: .empty),
                 CGPoint(x: 430, y: 430), "无候选 → 点不动")

    // MARK: 4) 建框（起止点都吸附）

    sExpectEqual(SelectionSnap.rect(from: CGPoint(x: 98, y: 202), to: CGPoint(x: 704, y: 604), candidates: candidates),
                 CGRect(x: 100, y: 200, width: 600, height: 400), "建框 → 起止点都吸到窗口边")
    sExpectEqual(SelectionSnap.rect(from: CGPoint(x: 704, y: 604), to: CGPoint(x: 98, y: 202), candidates: candidates),
                 CGRect(x: 100, y: 200, width: 600, height: 400), "反向拖 → 同一个矩形")
    sExpectEqual(SelectionSnap.rect(from: CGPoint(x: 430, y: 430), to: CGPoint(x: 600, y: 520), candidates: candidates),
                 CGRect(x: 430, y: 430, width: 170, height: 90), "无候选命中 → 就是普通建框（走原 SelectionGeometry）")

    // MARK: 5) 矩形四边吸附

    sExpectEqual(SelectionSnap.snapRect(CGRect(x: 103, y: 197, width: 594, height: 406), candidates: candidates),
                 CGRect(x: 100, y: 200, width: 600, height: 400), "四条边各自吸到最近的窗口边")
    // 同时靠近两条候选边（100 / 700）：吸到同一个也不会算出负宽
    sExpectEqual(SelectionSnap.snapRect(CGRect(x: 302, y: 300, width: 200, height: 100), candidates: .empty),
                 CGRect(x: 302, y: 300, width: 200, height: 100), "无候选 → 矩形不变")
    let squeezed = SelectionSnap.snapRect(CGRect(x: 101, y: 301, width: 3, height: 50), candidates: candidates)
    sExpect(squeezed.width >= 0, "两条边吸到同一处时不出现负宽")
    sExpectEqual(squeezed.minX, 100, "窄框两条边都吸到 100 → 起点 100")

    // MARK: 6) 拉伸（只吸被拖的边）

    let base = CGRect(x: 100, y: 200, width: 200, height: 150)      // 100..300, 200..350
    sExpectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 696, y: 320),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 600, height: 150), "拖右边 → 右边吸到 700")
    sExpectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 696, y: 396),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 600, height: 150), "拖右边只吸 x，y 完全不参与（上边保持 350）")
    sExpectEqual(SelectionSnap.resized(base: base, handle: .top, to: CGPoint(x: 250, y: 596),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 200, height: 400), "拖上边 → 上边吸到 600")
    sExpectEqual(SelectionSnap.resized(base: base, handle: .topLeft, to: CGPoint(x: 104, y: 597),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 200, height: 400), "拖角手柄 → x / y 都吸")
    sExpectEqual(SelectionSnap.resized(base: base, handle: .right, to: CGPoint(x: 1500, y: 300),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 100, y: 200, width: 1340, height: 150), "拉伸超出屏幕 → 夹在 bounds 内")
    sExpectEqual(SelectionSnap.resized(base: base, handle: .left, to: CGPoint(x: 250, y: 300),
                                       candidates: candidates, bounds: screen),
                 CGRect(x: 250, y: 200, width: 50, height: 150), "拖过对边 → 归一化，不出现负宽")
    sExpectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 696, y: 396), handle: .bottom, candidates: candidates),
                 CGPoint(x: 696, y: 400), "上下边手柄只吸 y（396 距 400 为 4 → 吸到 400），x 不动")
    sExpectEqual(SelectionSnap.snapDraggedPoint(CGPoint(x: 102, y: 396), handle: .left, candidates: candidates),
                 CGPoint(x: 100, y: 396), "左右边手柄只吸 x，y 保持原值")

    // MARK: 7) 移动（整块吸附 + 夹取）

    sExpectEqual(SelectionSnap.moved(rect: CGRect(x: 100, y: 200, width: 200, height: 150),
                                     to: CGPoint(x: 115, y: 215), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 100, y: 200, width: 200, height: 150), "移动 5pt → 整块吸回窗口边")
    sExpectEqual(SelectionSnap.moved(rect: CGRect(x: 400, y: 400, width: 100, height: 100),
                                     to: CGPoint(x: 430, y: 430), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 420, y: 420, width: 100, height: 100), "阈值外 → 普通移动（和 SelectionGeometry.moved 一致）")
    sExpectEqual(SelectionSnap.moved(rect: CGRect(x: 300, y: 300, width: 100, height: 100),
                                     to: CGPoint(x: 1439, y: 1439), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 1340, y: 800, width: 100, height: 100), "移动超出屏幕 → 夹在 bounds 内（右 / 上边贴屏幕边）")
    sExpectEqual(SelectionSnap.moved(rect: CGRect(x: 300, y: 300, width: 100, height: 100),
                                     to: CGPoint(x: -500, y: -500), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: candidates),
                 CGRect(x: 0, y: 0, width: 100, height: 100), "往左上拖出屏幕 → 夹到 (0, 0)")
    sExpectEqual(SelectionSnap.moveDelta(forEdges: [500, 704], to: [700]), -4, "整块移动：右边贴 700 → 偏移 -4")
    sExpectEqual(SelectionSnap.moveDelta(forEdges: [693, 704], to: [700]), -4, "两条边都在阈值内 → 取更近的那条")
    sExpectEqual(SelectionSnap.moveDelta(forEdges: [500, 600], to: [700]), 0, "都不在阈值内 → 偏移 0")
    sExpectEqual(SelectionSnap.moved(rect: CGRect(x: 100, y: 200, width: 200, height: 150),
                                     to: CGPoint(x: 115, y: 215), grabOffset: CGPoint(x: 10, y: 10),
                                     bounds: screen, candidates: .empty),
                 CGRect(x: 105, y: 205, width: 200, height: 150), "无候选 → 就是普通移动")

    // MARK: 8) 夹取辅助

    sExpectEqual(SelectionSnap.clamped(CGPoint(x: -20, y: 5000), in: screen), CGPoint(x: 0, y: 900), "点夹进 bounds")
    sExpectEqual(SelectionSnap.clamped(CGRect(x: -50, y: 880, width: 200, height: 100), in: screen),
                 CGRect(x: 0, y: 800, width: 200, height: 100), "矩形整块夹进 bounds（尺寸不变）")

    // MARK: 9) 单击窗口（iShot 式：点击高亮窗口 → 整个窗口做成选区）

    let smallWindow = CGRect(x: 200, y: 250, width: 200, height: 150)   // 落在 windowA 里的小窗口
    sExpectEqual(SelectionSnap.topmostWindow(at: CGPoint(x: 300, y: 300), in: [windowA, smallWindow]),
                 smallWindow, "光标同时在两个窗口里 → 取面积最小的小窗口")
    sExpectEqual(SelectionSnap.topmostWindow(at: CGPoint(x: 650, y: 550), in: [windowA, smallWindow]),
                 windowA, "只在大窗口里 → 取大窗口")
    sExpect(SelectionSnap.topmostWindow(at: CGPoint(x: 10, y: 10), in: [windowA, smallWindow]) == nil,
            "不在任何窗口里 → nil")

    sExpect(SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100)),
            "原地松手 → 单击")
    sExpect(SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 102, y: 100)),
            "位移 2pt（容差内）→ 仍算单击")
    sExpect(!SelectionSnap.isClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 104, y: 100)),
            "位移 4pt（超出容差）→ 算拖拽")

    let clickCandidate = SelectionSnap.Candidates.make(fromRects: [windowA, windowB, screen])
    sExpectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 300, y: 400),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 windowA, "单击窗口 → 整个窗口作为选区")
    sExpectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 300, y: 400), to: CGPoint(x: 301, y: 401),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 windowA, "手抖 1pt 的单击 → 仍命中窗口整体")
    sExpect(SelectionSnap.finishedCreating(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10, y: 10),
                                           windowFrames: [windowA, windowB], candidates: clickCandidate).isNull,
            "单击空白桌面 → 没有选区（.null）")
    sExpectEqual(SelectionSnap.finishedCreating(from: CGPoint(x: 98, y: 202), to: CGPoint(x: 704, y: 604),
                                                windowFrames: [windowA, windowB], candidates: clickCandidate),
                 CGRect(x: 100, y: 200, width: 600, height: 400), "拖拽建框 → 仍走起止点吸附")

    if snapFailures == 0 {
        print("✅ SelectionSnap \(snapChecks) 项断言全部通过")
    } else {
        print("❌ SelectionSnap \(snapFailures)/\(snapChecks) 项断言失败")
    }
    return snapFailures
}
