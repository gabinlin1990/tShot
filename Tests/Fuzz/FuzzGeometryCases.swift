import Foundation
import CoreGraphics

// 坐标换算 / 选区几何 / 跨屏合成的随机 fuzz。
// 断言的都是各函数文档里写明的契约：不越界、不 NaN、不重叠、往返一致、脏输入返回 nil 而不是假结果。

enum FuzzGeometryCases {
    static let all: [FuzzCase] = [
        pixelRect, pixelRectNested, capturePixelSize, selection,
        crossScreenPlan, crossScreenHostile, combinePlan, combineHostile
    ]

    // MARK: - CaptureGeometry.pixelRect

    /// 契约：屏幕 frame 无效 / 裁完为空返回 nil；给出的矩形必须落在整屏图内且至少 1 像素。
    /// 重点是**脏输入不能返回「看着合法」的错值**（NaN 选区曾经会算出一个满宽的假矩形）。
    private static let pixelRect = FuzzCase(
        name: "geometry.pixelRect",
        summary: "CaptureGeometry.pixelRect：脏坐标 / 脏 imageSize 不越界、非有限输入必须返回 nil"
    ) { rng, report in
        let screen = rng.rect()
        let imageSize = rng.size()
        let selection = rng.rect()
        let result = CaptureGeometry.pixelRect(for: selection, screenFrame: screen, imageSize: imageSize)

        if let result {
            report.expect(isFinite(result),
                          "pixelRect 返回非有限矩形 \(result)（selection=\(selection) screen=\(screen) image=\(imageSize)）")
            report.expect(result.width >= 1 && result.height >= 1,
                          "pixelRect 结果小于 1 像素 \(result)")
            report.expect(result.minX >= 0 && result.minY >= 0,
                          "pixelRect 结果原点为负 \(result)（image=\(imageSize)）")
            report.expect(result.maxX <= imageSize.width + 1e-6 && result.maxY <= imageSize.height + 1e-6,
                          "pixelRect 结果越出整屏图 \(result)（image=\(imageSize)）")
        }

        // 输入不合法时必须是 nil，不能猜一个矩形出来
        let screenUsable = screen.width > 0 && screen.height > 0
        let inputsFinite = isFinite(screen) && isFinite(imageSize) && isFinite(selection)
        if !inputsFinite || !screenUsable {
            report.expect(result == nil,
                          "非法输入应返回 nil，实际 \(String(describing: result))（selection=\(selection) screen=\(screen) image=\(imageSize)）")
        }
    }

    // MARK: - 嵌套选区的单调性 + 整屏恒等

    /// 契约：选区 A ⊆ 选区 B ⇒ pixelRect(A) ⊆ pixelRect(B)（同一个屏与图）；
    /// 整屏选区必须换算成整张图。都是有限输入下的硬约束。
    private static let pixelRectNested = FuzzCase(
        name: "geometry.pixelRectNested",
        summary: "CaptureGeometry.pixelRect：嵌套选区内含关系单调、整屏选区 = 整张图"
    ) { rng, report in
        let screen = CGRect(x: rng.cleanCoordinate(-2000, 2000), y: rng.cleanCoordinate(-2000, 2000),
                            width: rng.cleanSide(100, 4000), height: rng.cleanSide(100, 4000))
        let scale = rng.cleanScale()
        let imageSize = CGSize(width: (screen.width * scale).rounded(), height: (screen.height * scale).rounded())

        // 整屏选区 → 整张图（imageSize 是四舍五入过的整数，所以按 scale 反推）
        let full = CaptureGeometry.pixelRect(for: screen, screenFrame: screen, imageSize: imageSize)
        report.expect(full != nil, "整屏选区不该返回 nil（screen=\(screen) image=\(imageSize)）")
        if let full {
            report.expect(abs(full.minX) < 1e-6 && abs(full.minY) < 1e-6 && abs(full.maxX - imageSize.width) < 1e-6
                              && abs(full.maxY - imageSize.height) < 1e-6,
                          "整屏选区应等于整张图：\(full) vs \(imageSize)")
        }

        // 屏内取一个大选区，再往里缩一圈得到子选区
        let outerInset = CGFloat(rng.double(0...0.25))
        let outer = screen.insetBy(dx: screen.width * outerInset, dy: screen.height * outerInset)
        let innerShrinkX = CGFloat(rng.double(0...max(0.4, Double(outer.width * 0.4 / screen.width))))
        let innerShrinkY = CGFloat(rng.double(0...max(0.4, Double(outer.height * 0.4 / screen.height))))
        let inner = outer.insetBy(dx: outer.width * innerShrinkX, dy: outer.height * innerShrinkY)

        if let outerPixels = CaptureGeometry.pixelRect(for: outer, screenFrame: screen, imageSize: imageSize),
           let innerPixels = CaptureGeometry.pixelRect(for: inner, screenFrame: screen, imageSize: imageSize) {
            let contained = innerPixels.minX >= outerPixels.minX - 1e-6
                && innerPixels.minY >= outerPixels.minY - 1e-6
                && innerPixels.maxX <= outerPixels.maxX + 1e-6
                && innerPixels.maxY <= outerPixels.maxY + 1e-6
            report.expect(contained,
                          "子选区像素矩形 \(innerPixels) 越出父选区 \(outerPixels)（inner=\(inner) outer=\(outer)）")
        }
        // 子选区可能被取整到不足 1 像素（返回 nil），这种情况跳过可比性判断
    }

    // MARK: - CaptureGeometry.capturePixelSize

    /// 契约：输出像素尺寸至少 1×1；pixelScale 非法（<=0 / 非有限）按 1 处理。
    private static let capturePixelSize = FuzzCase(
        name: "geometry.capturePixelSize",
        summary: "CaptureGeometry.capturePixelSize：脏 pointSize / pixelScale 不出 NaN、不越界"
    ) { rng, report in
        let pointSize = rng.size()
        let scale = rng.dirtyScale()
        let size = CaptureGeometry.capturePixelSize(pointSize: pointSize, pixelScale: scale)

        report.expect(size.width >= 1 && size.height >= 1,
                      "capturePixelSize 小于 1 像素：\(size)（pointSize=\(pointSize) scale=\(scale)）")

        // pixelScale 非法时按 1 处理
        if !(scale > 0 && scale.isFinite) {
            let unit = CaptureGeometry.capturePixelSize(pointSize: pointSize, pixelScale: 1)
            report.expect(size == unit,
                          "非法 pixelScale=\(scale) 应按 1 处理：\(size) vs \(unit)（pointSize=\(pointSize)）")
        }
    }

    // MARK: - SelectionGeometry

    /// 契约：rect 归一化且含两端点、centeredRect 以 anchor 为中心、squarePoint 锁正方形、
    /// hitTest 的命中关系自洽、手柄点命中自己的手柄（选区不小于 8pt 时）。
    private static let selection = FuzzCase(
        name: "geometry.selection",
        summary: "SelectionGeometry：rect / centeredRect / squarePoint / hitTest / moved / resized 不变量"
    ) { rng, report in
        // ---- rect(from:to:) ----
        let a = rng.cleanPoint()
        let b = rng.cleanPoint()
        let rect = SelectionGeometry.rect(from: a, to: b)
        report.expect(rect.width >= 0 && rect.height >= 0, "rect 出现负宽高 \(rect)")
        report.expect(rect == SelectionGeometry.rect(from: b, to: a), "rect 交换两点应等价：\(rect)")
        report.expect(rect.insetBy(dx: -1e-9, dy: -1e-9).contains(a) && rect.insetBy(dx: -1e-9, dy: -1e-9).contains(b),
                      "rect 应含两端点 \(a) / \(b)：\(rect)")

        // ---- centeredRect(from:to:) ----
        let anchor = rng.cleanPoint()
        let dragged = rng.cleanPoint()
        let centered = SelectionGeometry.centeredRect(from: anchor, to: dragged)
        report.expect(abs(centered.midX - anchor.x) < 1e-6 && abs(centered.midY - anchor.y) < 1e-6,
                      "centeredRect 应以 anchor 为中心：\(centered) anchor=\(anchor)")
        report.expect(centered.width >= 0 && centered.height >= 0, "centeredRect 负宽高 \(centered)")
        report.expect(abs(centered.width - abs(dragged.x - anchor.x) * 2) < 1e-6
                          && abs(centered.height - abs(dragged.y - anchor.y) * 2) < 1e-6,
                      "centeredRect 尺寸应为拖动距离的两倍：\(centered) dragged=\(dragged)")

        // ---- squarePoint(from:to:) ----
        let squarePoint = SelectionGeometry.squarePoint(from: anchor, to: dragged)
        let squareRect = SelectionGeometry.rect(from: anchor, to: squarePoint)
        report.expect(abs(squareRect.width - squareRect.height) < 1e-6,
                      "squarePoint 应锁成正方形：\(squareRect) anchor=\(anchor) dragged=\(dragged)")
        report.expect(squareRect.width >= max(abs(dragged.x - anchor.x), abs(dragged.y - anchor.y)) - 1e-6,
                      "squarePoint 边长应等于较长那条边：\(squareRect) dragged=\(dragged)")

        // ---- hitTest / isStrictlyInside ----
        let selectionRect = CGRect(x: rng.cleanCoordinate(-2000, 2000), y: rng.cleanCoordinate(-2000, 2000),
                                   width: rng.cleanSide(8, 2000), height: rng.cleanSide(8, 2000))
        let probe = CGPoint(x: selectionRect.minX + CGFloat(rng.double(-50...Double(selectionRect.width + 50))),
                            y: selectionRect.minY + CGFloat(rng.double(-50...Double(selectionRect.height + 50))))
        let hit = SelectionGeometry.hitTest(probe, in: selectionRect)
        switch hit {
        case .inside:
            report.expect(selectionRect.contains(probe),
                          "hitTest 报 inside 但点不在选区内：\(probe) / \(selectionRect)")
        case .outside:
            report.expect(!selectionRect.contains(probe),
                          "hitTest 报 outside 但点在选区内：\(probe) / \(selectionRect)")
        case .handle:
            let tolerance = min(SelectionGeometry.handleHitRadius,
                                min(selectionRect.width, selectionRect.height) / 4)
            report.expect(selectionRect.insetBy(dx: -tolerance - 1e-6, dy: -tolerance - 1e-6).contains(probe),
                          "hitTest 报 handle 但点离选框超过容差 \(tolerance)：\(probe) / \(selectionRect)")
        }
        if SelectionGeometry.isStrictlyInside(probe, in: selectionRect) {
            report.expect(selectionRect.contains(probe),
                          "isStrictlyInside 为真但点不在选区内：\(probe) / \(selectionRect)")
        }

        // 手柄点必须命中自己（选区足够大时角 / 边的容差不会互相吃掉）
        let handles: [SelectionGeometry.Handle] = [.bottomLeft, .bottomRight, .topLeft, .topRight,
                                                  .bottom, .top, .left, .right]
        let handlePoints = SelectionGeometry.handlePoints(for: selectionRect)
        report.expect(handlePoints.count == handles.count, "手柄点数应为 8，实际 \(handlePoints.count)")
        for (index, handle) in handles.enumerated() where index < handlePoints.count {
            let result = SelectionGeometry.hitTest(handlePoints[index], in: selectionRect)
            report.expect(result == .handle(handle),
                          "手柄点 \(handlePoints[index]) 应命中 \(handle)，实际 \(result)（rect=\(selectionRect)）")
        }

        // ---- moved ----
        let bounds = rng.cleanBounds(400, 4000)
        let rectToMove = CGRect(x: rng.cleanCoordinate(), y: rng.cleanCoordinate(),
                                width: rng.cleanSide(1, 600), height: rng.cleanSide(1, 600))
        let grabOffset = rng.cleanPoint()
        let target = rng.cleanPoint()
        let moved = SelectionGeometry.moved(rect: rectToMove, to: target, grabOffset: grabOffset, bounds: bounds)
        report.expect(moved.size == rectToMove.size, "moved 不该改尺寸：\(moved) vs \(rectToMove)")
        report.expect(isFinite(moved), "moved 结果非有限：\(moved)")
        if rectToMove.width < bounds.width && rectToMove.height < bounds.height {
            report.expect(moved.minX >= bounds.minX - 1e-6 && moved.maxX <= bounds.maxX + 1e-6
                              && moved.minY >= bounds.minY - 1e-6 && moved.maxY <= bounds.maxY + 1e-6,
                          "moved 结果越出 bounds：\(moved) / bounds=\(bounds)")
        } else {
            // 比屏还大的方向居中（跨屏选区）
            if rectToMove.width >= bounds.width {
                report.expect(abs(moved.midX - bounds.midX) < 1e-6, "超宽选区应水平居中：\(moved) / \(bounds)")
            }
            if rectToMove.height >= bounds.height {
                report.expect(abs(moved.midY - bounds.midY) < 1e-6, "超高选区应垂直居中：\(moved) / \(bounds)")
            }
        }

        // ---- resized（自由 / 等比） ----
        let base = CGRect(x: rng.cleanCoordinate(), y: rng.cleanCoordinate(),
                          width: rng.cleanSide(2, 800), height: rng.cleanSide(2, 800))
        let handle = rng.pick(handles)
        let dragPoint = rng.cleanPoint()
        let free = SelectionGeometry.resized(base: base, handle: handle, to: dragPoint)
        report.expect(free.width >= 0 && free.height >= 0 && isFinite(free),
                      "resized 出现负宽高 / 非有限值：\(free)（base=\(base) handle=\(handle)）")

        // 等比 + bounds：长宽比保持、结果不越出 bounds（base 本身在 bounds 内时）
        let baseInside = CGRect(x: bounds.minX + 10, y: bounds.minY + 10,
                                width: min(base.width, max(bounds.width - 20, 2)),
                                height: min(base.height, max(bounds.height - 20, 2)))
        let proportional = SelectionGeometry.resized(base: baseInside, handle: handle, to: dragPoint,
                                                    proportional: true, bounds: bounds)
        report.expect(proportional.width >= 0 && proportional.height >= 0 && isFinite(proportional),
                      "等比 resized 出现负宽高 / 非有限值：\(proportional)")
        if proportional.width > 1e-6 && proportional.height > 1e-6 {
            let ratioBase = baseInside.width / baseInside.height
            let ratioResult = proportional.width / proportional.height
            report.expect(abs(ratioResult - ratioBase) < max(1e-3, ratioBase * 1e-3),
                          "等比 resized 长宽比变了：\(proportional)（base=\(baseInside) handle=\(handle)）")
        }
        report.expect(proportional.minX >= bounds.minX - 1e-6 && proportional.maxX <= bounds.maxX + 1e-6
                          && proportional.minY >= bounds.minY - 1e-6 && proportional.maxY <= bounds.maxY + 1e-6,
                      "等比 resized 越出 bounds：\(proportional) / bounds=\(bounds) base=\(baseInside) handle=\(handle)")
    }

    // MARK: - CrossScreenCompose.plan

    /// 契约：各块裁剪落在自己那张整屏图内、放置矩形互不重叠且都在画布内、
    /// 单屏时画布 = 裁剪尺寸、标注变换把该屏的选区落到画布位置上。
    private static let crossScreenPlan = FuzzCase(
        name: "geometry.crossScreenPlan",
        summary: "CrossScreenCompose.plan：裁剪不越界、放置不重叠、画布尺寸够用、标注变换落在画布内"
    ) { rng, report in
        // 互不重叠的屏幕布局集中在一条横带 / 竖带里（模拟真实多屏排布）
        let count = rng.int(1...4)
        var screens: [CrossScreenCompose.ScreenSpec] = []
        var cursor = rng.cleanCoordinate(-2000, 0)
        let horizontal = rng.bool()
        for _ in 0..<count {
            let width = rng.cleanSide(200, 2000)
            let height = rng.cleanSide(200, 2000)
            let frame = horizontal
                ? CGRect(x: cursor, y: 0, width: width, height: height)
                : CGRect(x: 0, y: cursor, width: width, height: height)
            let scale = rng.cleanScale()
            let pixelSize = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
            screens.append(CrossScreenCompose.ScreenSpec(frame: frame, pixelSize: pixelSize))
            cursor += (horizontal ? frame.width : frame.height) + 40
        }

        let union = screens.dropFirst().reduce(screens[0].frame) { $0.union($1.frame) }
        // 选区：一半落在屏幕并集内，一半故意拖到并集外
        let selection = rng.chance(0.5)
            ? CGRect(x: union.minX + CGFloat(rng.double(-200...Double(union.width))),
                     y: union.minY + CGFloat(rng.double(-200...Double(union.height))),
                     width: CGFloat(rng.double(1...Double(union.width))),
                     height: CGFloat(rng.double(1...Double(union.height))))
            : CGRect(x: union.minX - 300, y: union.minY - 300, width: 100, height: 100)

        guard let plan = CrossScreenCompose.plan(selection: selection, screens: screens) else {
            // 没有任何屏与选区相交（或交集不足 1 点）才该是 nil
            let anyIntersection = screens.contains { spec in
                let portion = selection.standardized.intersection(spec.frame)
                return !portion.isNull && portion.width >= 1 && portion.height >= 1
            }
            report.expect(!anyIntersection, "有屏与选区相交却没给出方案（selection=\(selection)）")
            return
        }

        report.expect(plan.scale > 0 && plan.scale.isFinite, "scale 非法：\(plan.scale)")
        report.expect(plan.canvasSize.width >= 1 && plan.canvasSize.height >= 1 && isFinite(plan.canvasSize),
                      "画布尺寸非法：\(plan.canvasSize)")
        report.expect(!plan.pieces.isEmpty && plan.pieces.count <= screens.count,
                      "pieces 数量异常：\(plan.pieces.count) / 屏数 \(screens.count)")
        report.expect(plan.selection.width > 0 && plan.selection.height > 0 && isFinite(plan.selection),
                      "有效选区非法：\(plan.selection)")

        for piece in plan.pieces {
            guard piece.screenIndex >= 0 && piece.screenIndex < screens.count else {
                report.expect(false, "screenIndex 越界：\(piece.screenIndex)")
                continue
            }
            let spec = screens[piece.screenIndex]
            report.expect(isFinite(piece.crop) && isFinite(piece.placement),
                          "裁剪 / 放置出现非有限值：\(piece.crop) / \(piece.placement)")
            report.expect(piece.crop.minX >= 0 && piece.crop.minY >= 0
                              && piece.crop.maxX <= spec.pixelSize.width + 1e-6
                              && piece.crop.maxY <= spec.pixelSize.height + 1e-6,
                          "裁剪越出整屏图：\(piece.crop) / pixelSize=\(spec.pixelSize)")
            report.expect(piece.placement.width >= 1 && piece.placement.height >= 1,
                          "放置矩形小于 1 像素：\(piece.placement)")
            report.expect(piece.placement.minX >= 0 && piece.placement.minY >= 0
                              && piece.placement.maxX <= plan.canvasSize.width + 1e-6
                              && piece.placement.maxY <= plan.canvasSize.height + 1e-6,
                          "放置越出画布：\(piece.placement) / canvas=\(plan.canvasSize)")

            // 标注变换必须把该屏的选区落到画布范围内
            // （变换吃的是「起始屏视图局部坐标」，所以要先把全局坐标减去屏幕原点）
            let portion = selection.standardized.intersection(spec.frame)
            let transform = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: spec.frame)
            let localPortion = CGRect(x: portion.minX - spec.frame.minX, y: portion.minY - spec.frame.minY,
                                      width: portion.width, height: portion.height)
            let mapped = localPortion.applying(transform)
            report.expect(isFinite(mapped), "标注变换结果非有限：\(mapped)")
            report.expect(mapped.minX >= -1 && mapped.minY >= -1
                              && mapped.maxX <= plan.canvasSize.width + 1
                              && mapped.maxY <= plan.canvasSize.height + 1,
                          "标注变换落到画布外：\(mapped) / canvas=\(plan.canvasSize)（portion=\(portion)）")
        }

        // 屏互不重叠 → 各块放置也必须互不重叠（公共边严格相等，不留缝也不重叠）
        for i in 0..<plan.pieces.count {
            for j in (i + 1)..<plan.pieces.count {
                let overlap = plan.pieces[i].placement.intersection(plan.pieces[j].placement)
                report.expect(overlap.isNull || overlap.width <= 1e-6 || overlap.height <= 1e-6,
                              "两块放置重叠：\(plan.pieces[i].placement) vs \(plan.pieces[j].placement)")
            }
        }

        // 单屏：画布就是裁剪尺寸，放置从原点开始
        if plan.pieces.count == 1 {
            let piece = plan.pieces[0]
            report.expect(plan.canvasSize == piece.crop.size,
                          "单屏画布应等于裁剪尺寸：\(plan.canvasSize) vs \(piece.crop.size)")
            report.expect(piece.placement == CGRect(origin: .zero, size: piece.crop.size),
                          "单屏放置应从原点开始：\(piece.placement)")
        }
    }

    // MARK: - CrossScreenCompose 脏输入

    /// 契约：屏幕 frame / pixelSize 为 0、负数、NaN、±inf 时只是跳过那块屏，绝不崩。
    /// 给出的方案本身仍要满足上面的合法性约束。
    private static let crossScreenHostile = FuzzCase(
        name: "geometry.crossScreenHostile",
        summary: "CrossScreenCompose.plan：脏屏幕信息（0 / 负 / NaN / inf）不崩、方案仍合法"
    ) { rng, report in
        var screens: [CrossScreenCompose.ScreenSpec] = []
        for _ in 0..<rng.int(0...4) {
            let frame = CGRect(x: rng.coordinate(), y: rng.coordinate(),
                               width: rng.side(), height: rng.side())
            let pixelSize = CGSize(width: rng.side(), height: rng.side())
            if rng.chance(0.4) {
                // 掺一点「正常屏」进来，让方案有机会真的算出来
                screens.append(CrossScreenCompose.ScreenSpec(
                    frame: CGRect(x: rng.cleanCoordinate(), y: rng.cleanCoordinate(),
                                  width: rng.cleanSide(100, 1500), height: rng.cleanSide(100, 1500)),
                    pixelSize: CGSize(width: rng.cleanSide(100, 3000), height: rng.cleanSide(100, 3000))))
            } else {
                screens.append(CrossScreenCompose.ScreenSpec(frame: frame, pixelSize: pixelSize))
            }
        }
        let selection = rng.rect()
        let plan = CrossScreenCompose.plan(selection: selection, screens: screens)
        if let plan {
            report.expect(plan.scale > 0 && plan.scale.isFinite, "脏输入下 scale 非法：\(plan.scale)")
            report.expect(isFinite(plan.canvasSize) && plan.canvasSize.width >= 1 && plan.canvasSize.height >= 1,
                          "脏输入下画布尺寸非法：\(plan.canvasSize)")
            report.expect(isFinite(plan.selection), "脏输入下有效选区非有限：\(plan.selection)")
            report.expect(!plan.pieces.isEmpty, "脏输入下给出空 pieces")
            for piece in plan.pieces {
                report.expect(isFinite(piece.crop) && isFinite(piece.placement),
                              "脏输入下裁剪 / 放置非有限：\(piece.crop) / \(piece.placement)")
                report.expect(piece.placement.width >= 1 && piece.placement.height >= 1,
                              "脏输入下放置小于 1 像素：\(piece.placement)")
            }
        }
        if screens.isEmpty {
            report.expect(plan == nil, "没有屏幕时必须返回 nil")
        }
    }

    // MARK: - CrossScreenCombine.plan

    /// 契约：像素比归一取最大、放置按屏幕位置 / 选择顺序排、画布尺寸盖住所有放置、块之间不重叠。
    private static let combinePlan = FuzzCase(
        name: "geometry.combinePlan",
        summary: "CrossScreenCombine.plan：归一像素比、排序、画布覆盖、放置不重叠"
    ) { rng, report in
        let count = rng.int(1...2)
        let horizontal = rng.bool()
        var pieces: [CrossScreenCombine.Piece] = []
        for index in 0..<count {
            let pointSize = rng.cleanSize(10, 2000)
            let scale = rng.cleanScale()
            let screenFrame = horizontal
                ? CGRect(x: CGFloat(index) * 2000, y: 0, width: 1440, height: 900)
                : CGRect(x: 0, y: CGFloat(index) * 1200, width: 1440, height: 900)
            pieces.append(CrossScreenCombine.Piece(
                imageIndex: index,
                pointSize: pointSize,
                pixelSize: CGSize(width: (pointSize.width * scale).rounded(),
                                  height: (pointSize.height * scale).rounded()),
                screenFrame: screenFrame,
                selectionOrder: rng.int(0...1)))
        }
        let order: CrossScreenOrderMode = rng.bool() ? .screenPosition : .selectionOrder
        guard let plan = CrossScreenCombine.plan(pieces: pieces, order: order) else {
            report.expect(false, "正常输入应给出方案（pieces=\(pieces.count) order=\(order)）")
            return
        }

        report.expect(plan.scale > 0 && plan.scale.isFinite, "scale 非法：\(plan.scale)")
        report.expect(plan.placed.count == count, "placed 数量应等于输入块数：\(plan.placed.count) vs \(count)")
        report.expect(isFinite(plan.canvasSize) && plan.canvasSize.width >= 1 && plan.canvasSize.height >= 1,
                      "画布尺寸非法：\(plan.canvasSize)")
        for placed in plan.placed {
            report.expect(placed.targetPixelSize.width >= 1 && placed.targetPixelSize.height >= 1,
                          "目标像素尺寸小于 1：\(placed.targetPixelSize)")
            report.expect(isFinite(placed.placement), "放置非有限：\(placed.placement)")
            report.expect(placed.placement.minX >= 0 && placed.placement.minY >= 0
                              && placed.placement.maxX <= plan.canvasSize.width + 1e-6
                              && placed.placement.maxY <= plan.canvasSize.height + 1e-6,
                          "放置越出画布：\(placed.placement) / \(plan.canvasSize)")
        }
        for i in 0..<plan.placed.count {
            for j in (i + 1)..<plan.placed.count {
                let overlap = plan.placed[i].placement.intersection(plan.placed[j].placement)
                report.expect(overlap.isNull || overlap.width <= 1e-6 || overlap.height <= 1e-6,
                              "两块放置重叠：\(plan.placed[i].placement) vs \(plan.placed[j].placement)")
            }
        }
        // 参与的手机（块）像素比最大者应等于 plan.scale
        let expectedScale = pieces.map { max($0.pixelSize.width / $0.pointSize.width,
                                             $0.pixelSize.height / $0.pointSize.height) }.max() ?? 0
        report.expect(abs(plan.scale - expectedScale) < 1e-9, "scale 应取最大像素比：\(plan.scale) vs \(expectedScale)")
        // 画布点尺寸 = 像素尺寸 ÷ scale
        let pointSize = CrossScreenCombine.canvasPointSize(of: plan)
        report.expect(abs(pointSize.width - plan.canvasSize.width / plan.scale) < 1e-6
                          && abs(pointSize.height - plan.canvasSize.height / plan.scale) < 1e-6,
                      "canvasPointSize 换算不一致：\(pointSize) / \(plan.canvasSize)")
        // 按选择顺序排时 selectionOrder 必须非降
        if order == .selectionOrder {
            let orders = plan.placed.compactMap { placed in pieces.first { $0.imageIndex == placed.imageIndex }?.selectionOrder }
            report.expect(orders == orders.sorted(), "按选择顺序拼接却乱序：\(orders)")
        }
    }

    // MARK: - CrossScreenCombine 脏输入（含重复 imageIndex）

    /// 契约：块信息脏（重复 imageIndex、0 / 负尺寸、超过 2 块、空数组）也不能崩。
    /// 曾经会在重复 `imageIndex` + `.selectionOrder` 时 trap（`Dictionary(uniqueKeysWithValues:)`）。
    private static let combineHostile = FuzzCase(
        name: "geometry.combineHostile",
        summary: "CrossScreenCombine.plan：脏块信息（重复 imageIndex / 0 / 负尺寸 / 超 2 块）不崩"
    ) { rng, report in
        var pieces: [CrossScreenCombine.Piece] = []
        let count = rng.int(0...3)
        for index in 0..<count {
            // 故意让 imageIndex 可能重复（每个块都是「一块屏一张图」的输入，重复即非法输入）
            let imageIndex = rng.chance(0.5) ? index : rng.int(0...1)
            pieces.append(CrossScreenCombine.Piece(
                imageIndex: imageIndex,
                pointSize: CGSize(width: rng.side(), height: rng.side()),
                pixelSize: CGSize(width: rng.side(), height: rng.side()),
                screenFrame: CGRect(x: rng.coordinate(), y: rng.coordinate(),
                                    width: rng.side(), height: rng.side()),
                selectionOrder: rng.int(-5...5)))
        }
        let order: CrossScreenOrderMode = rng.bool() ? .screenPosition : .selectionOrder
        let plan = CrossScreenCombine.plan(pieces: pieces, order: order)
        if pieces.isEmpty {
            report.expect(plan == nil, "空块列表应返回 nil")
            return
        }
        if let plan {
            report.expect(isFinite(plan.canvasSize), "脏输入下画布尺寸非有限：\(plan.canvasSize)")
            report.expect(plan.scale.isFinite && plan.scale > 0, "脏输入下 scale 非法：\(plan.scale)")
            for placed in plan.placed {
                report.expect(isFinite(placed.placement), "脏输入下放置非有限：\(placed.placement)")
            }
        }
    }
}
