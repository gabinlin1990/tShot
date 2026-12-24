import Foundation
import CoreGraphics

// 极简断言（不依赖 XCTest）
private var failures = 0
private var checks = 0

private func expect(_ condition: Bool, _ message: String = "", file: String = #file, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        let name = URL(fileURLWithPath: file).lastPathComponent
        print("  ✗ \(name):\(line)  \(message)")
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                       file: String = #file, line: Int = #line) {
    expect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", file: file, line: line)
}

private func expectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String = "",
                         tolerance: CGFloat = 0.01, file: String = #file, line: Int = #line) {
    expect(abs(actual - expected) <= tolerance, "\(message) 期望 \(expected)，实际 \(actual)", file: file, line: line)
}

/// 跑全部几何单测，返回失败断言数（0 = 全过）
func runGeometryTests() -> Int {
    failures = 0
    checks = 0

    // ============================================================
    // MARK: - SelectionGeometry（选区几何）
    // ============================================================

    // --- 建框：任意方向都归一化成同一个矩形 ---
    expectEqual(SelectionGeometry.rect(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 900, y: 700)),
                CGRect(x: 400, y: 300, width: 500, height: 400), "右下方向拖")
    expectEqual(SelectionGeometry.rect(from: CGPoint(x: 900, y: 700), to: CGPoint(x: 400, y: 300)),
                CGRect(x: 400, y: 300, width: 500, height: 400), "反方向拖")
    expectEqual(SelectionGeometry.rect(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 500, y: 500)),
                CGRect(x: 500, y: 500, width: 0, height: 0), "原地点击（零面积矩形，原点在点击处）")

    // --- 命中判定 ---
    let sel = CGRect(x: 400, y: 300, width: 500, height: 400)

    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 650, y: 500), in: sel), .inside, "中心 → 内部")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 100, y: 100), in: sel), .outside, "外面 → 外部")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 650, y: 500), in: nil), .outside, "没选区 → 外部")

    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 900, y: 700), in: sel), .handle(.topRight), "右上角")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 400, y: 300), in: sel), .handle(.bottomLeft), "左下角")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 404, y: 304), in: sel), .handle(.bottomLeft), "角落 8 点容差内仍算手柄")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 900, y: 500), in: sel), .handle(.right), "右边中点")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 400, y: 500), in: sel), .handle(.left), "左边中点")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 650, y: 300), in: sel), .handle(.bottom), "下边中点")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 650, y: 700), in: sel), .handle(.top), "上边中点")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 420, y: 500), in: sel), .inside, "离边 20 点 → 内部（不是手柄）")

    // 小 / 细长选区：手柄容差按短边缩到 1/4，内部还能拖动移动（不再整条都落在手柄带里）
    let thinBar = CGRect(x: 100, y: 100, width: 300, height: 12)        // 短边 12 → 容差 3
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 250, y: 106), in: thinBar), .inside,
                "300×12 细长条中点 → 内部（可拖动移动）")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 250, y: 101), in: thinBar), .handle(.bottom),
                "细长条离下边 1 点 → 仍可拉伸下边")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 102, y: 106), in: thinBar), .handle(.left),
                "细长条左端 2 点内 → 左端手柄")
    let tinyBox = CGRect(x: 100, y: 100, width: 12, height: 12)         // 容差 3
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 106, y: 106), in: tinyBox), .inside,
                "12×12 小方块中心 → 内部（可拖动移动）")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 101, y: 101), in: tinyBox), .handle(.bottomLeft),
                "12×12 角落 1 点内 → 角手柄")
    let mediumBox = CGRect(x: 100, y: 100, width: 20, height: 20)       // 容差 5
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 110, y: 110), in: mediumBox), .inside,
                "20×20 中心 → 内部（容差从 8 收到 5）")
    expectEqual(SelectionGeometry.hitTest(CGPoint(x: 104, y: 104), in: mediumBox), .handle(.bottomLeft),
                "20×20 角落 4 点内 → 角手柄")

    // --- 严格内部判定（选区手柄只吃外侧 / 边框线，内侧按下不拉伸） ---
    expect(SelectionGeometry.isStrictlyInside(CGPoint(x: 650, y: 500), in: sel), "中心 → 严格内部")
    expect(SelectionGeometry.isStrictlyInside(CGPoint(x: 401, y: 301), in: sel), "离左下角 1 点（内侧）→ 严格内部")
    expect(SelectionGeometry.isStrictlyInside(CGPoint(x: 894, y: 694), in: sel), "离右上角 6 点（内侧容差带内）→ 严格内部")
    // 四条边线上都算外侧
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 400, y: 500), in: sel), "左边线上 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 900, y: 500), in: sel), "右边线上 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 650, y: 300), in: sel), "下边线上 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 650, y: 700), in: sel), "上边线上 → 外侧（false）")
    // 四个角上也算外侧
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 400, y: 300), in: sel), "左下角 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 900, y: 300), in: sel), "右下角 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 400, y: 700), in: sel), "左上角 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 900, y: 700), in: sel), "右上角 → 外侧（false）")
    // 外侧
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 100, y: 100), in: sel), "矩形外 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 399, y: 500), in: sel), "左边外 1 点 → 外侧（false）")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 901, y: 500), in: sel), "右边外 1 点 → 外侧（false）")
    // 退化矩形
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 650, y: 500), in: .null), "没有选区（.null）→ false")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 400, y: 300), in: CGRect(x: 400, y: 300, width: 0, height: 0)),
           "零尺寸矩形 → false")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 650, y: 300), in: CGRect(x: 400, y: 300, width: 500, height: 0)),
           "零高矩形 → false")
    expect(!SelectionGeometry.isStrictlyInside(CGPoint(x: 400, y: 500), in: CGRect(x: 400, y: 300, width: 0, height: 400)),
           "零宽矩形 → false")

    // --- 移动：尺寸不变、坐标平移、夹在 bounds 内 ---
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    expectEqual(SelectionGeometry.moved(rect: sel, to: CGPoint(x: 600, y: 450),
                                        grabOffset: CGPoint(x: 100, y: 100), bounds: bounds),
                CGRect(x: 500, y: 350, width: 500, height: 400), "普通移动")
    expectEqual(SelectionGeometry.moved(rect: sel, to: CGPoint(x: 0, y: 0),
                                        grabOffset: CGPoint(x: 100, y: 100), bounds: bounds),
                CGRect(x: 0, y: 0, width: 500, height: 400), "拖到左下角被夹住")
    expectEqual(SelectionGeometry.moved(rect: sel, to: CGPoint(x: 5000, y: 5000),
                                        grabOffset: .zero, bounds: bounds),
                CGRect(x: 1420, y: 680, width: 500, height: 400), "拖到右上角被夹住")

    // --- 拉伸：只改对应边；拖过对边自动翻转 ---
    expectEqual(SelectionGeometry.resized(base: sel, handle: .topRight, to: CGPoint(x: 1000, y: 800)),
                CGRect(x: 400, y: 300, width: 600, height: 500), "右上角拉大")
    expectEqual(SelectionGeometry.resized(base: sel, handle: .left, to: CGPoint(x: 300, y: 999)),
                CGRect(x: 300, y: 300, width: 600, height: 400), "拖左边只改 minX")
    expectEqual(SelectionGeometry.resized(base: sel, handle: .right, to: CGPoint(x: 300, y: 0)),
                CGRect(x: 300, y: 300, width: 100, height: 400), "右边拖过左边 → 翻转")
    expectEqual(SelectionGeometry.resized(base: sel, handle: .bottom, to: CGPoint(x: 0, y: 650)),
                CGRect(x: 400, y: 650, width: 500, height: 50), "下边往上拖到 650（还在顶边 700 之下）")
    expectEqual(SelectionGeometry.resized(base: sel, handle: .bottom, to: CGPoint(x: 0, y: 800)),
                CGRect(x: 400, y: 700, width: 500, height: 100), "下边往上拖过顶边 → 翻转")

    // --- 有效选区 ---
    expect(SelectionGeometry.isValid(sel), "正常选区有效")
    expect(SelectionGeometry.isValid(CGRect(x: 0, y: 0, width: 4, height: 4)), "正好 4×4 有效")
    expect(!SelectionGeometry.isValid(CGRect(x: 0, y: 0, width: 3, height: 400)), "宽 < 4 无效")
    expect(!SelectionGeometry.isValid(CGRect(x: 0, y: 0, width: 400, height: 3)), "高 < 4 无效")
    expect(!SelectionGeometry.isValid(.null), "空选区无效")

    // --- 手柄点位 ---
    let points = SelectionGeometry.handlePoints(for: sel)
    expectEqual(points.count, 8, "八个手柄")
    expectEqual(points[3], CGPoint(x: 900, y: 700), "第 4 个是右上角")
    expectEqual(points[4], CGPoint(x: 650, y: 300), "第 5 个是下边中点")

    // ============================================================
    // MARK: - CaptureGeometry（屏幕坐标 → 像素矩形）
    // ============================================================

    // 第二块屏（x 从 1920 起）、2x：屏内 (600,300) 处 500×400 点 → 像素 (1200,760,1000,800)
    expectEqual(CaptureGeometry.pixelRect(for: CGRect(x: 2520, y: 300, width: 500, height: 400),
                                          screenFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                                          imageSize: CGSize(width: 3840, height: 2160)),
                CGRect(x: 1200, y: 760, width: 1000, height: 800), "2x + 第二块屏")

    // 主屏 1x
    expectEqual(CaptureGeometry.pixelRect(for: CGRect(x: 600, y: 300, width: 500, height: 400),
                                          screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                          imageSize: CGSize(width: 1920, height: 1080)),
                CGRect(x: 600, y: 380, width: 500, height: 400), "1x 主屏（y 翻转：1080-700=380）")

    // 主屏 2x（Retina）
    expectEqual(CaptureGeometry.pixelRect(for: CGRect(x: 600, y: 300, width: 500, height: 400),
                                          screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                          imageSize: CGSize(width: 3840, height: 2160)),
                CGRect(x: 1200, y: 760, width: 1000, height: 800), "2x 主屏")

    // 选区超出屏幕边界 → 夹在图片内
    expectEqual(CaptureGeometry.pixelRect(for: CGRect(x: 1800, y: 1000, width: 500, height: 400),
                                          screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                          imageSize: CGSize(width: 3840, height: 2160)),
                CGRect(x: 3600, y: 0, width: 240, height: 160), "越界被裁剪")

    // 非法输入 → nil
    expect(CaptureGeometry.pixelRect(for: CGRect(x: 0, y: 0, width: 10, height: 10),
                                     screenFrame: .zero,
                                     imageSize: CGSize(width: 100, height: 100)) == nil, "屏幕尺寸为 0 → nil")
    expect(CaptureGeometry.pixelRect(for: CGRect(x: 5000, y: 5000, width: 10, height: 10),
                                     screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                     imageSize: CGSize(width: 1920, height: 1080)) == nil, "完全在屏幕外 → nil")

    // ============================================================
    // MARK: - AnnotationGeometry（箭头头部 / 手柄 / 命中 / 取色）
    // ============================================================

    // 箭头头部几何：tail (0,0) → tip (100,0)，线宽 4 → 头长 14、±25°
    if let head = AnnotationGeometry.arrowHeadPoints(from: CGPoint(x: 0, y: 0),
                                                     to: CGPoint(x: 100, y: 0), lineWidth: 4) {
        let headLength: CGFloat = 14
        let angle: CGFloat = 25 * .pi / 180
        expectClose(head.left.x, 100 - headLength * cos(angle), "左头 x")
        expectClose(head.left.y, -headLength * sin(angle), "左头 y")
        expectClose(head.right.x, 100 - headLength * cos(angle), "右头 x")
        expectClose(head.right.y, headLength * sin(angle), "右头 y")
    } else {
        expect(false, "箭头头部应有值")
    }

    // 短箭头：头长被限制在箭身 60% 内（10 × 0.6 = 6，而不是 8×3.5=28）
    if let head = AnnotationGeometry.arrowHeadPoints(from: CGPoint(x: 0, y: 0),
                                                     to: CGPoint(x: 10, y: 0), lineWidth: 8) {
        expectClose(head.left.x, 10 - 6 * cos(25 * .pi / 180), "短箭头头长被夹住")
        expectClose(head.right.y, 6 * sin(25 * .pi / 180), "短箭头右头 y")
    } else {
        expect(false, "短箭头头部应有值")
    }

    // 零长度箭头 → nil
    expect(AnnotationGeometry.arrowHeadPoints(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5), lineWidth: 4) == nil,
           "零长度箭头 → nil")

    // ============================================================
    // MARK: - 标注编辑几何（手柄 / 命中 / 平移）+ HSV 取色
    // ============================================================

    let editRect = CGRect(x: 450, y: 350, width: 170, height: 120)

    // 方框四角手柄
    expectEqual(AnnotationGeometry.rectHandle(at: CGPoint(x: 620, y: 470), in: editRect), .rectTopRight, "右上角命中")
    expectEqual(AnnotationGeometry.rectHandle(at: CGPoint(x: 454, y: 354), in: editRect), .rectBottomLeft, "角 8 点容差内")
    expectEqual(AnnotationGeometry.rectHandle(at: CGPoint(x: 535, y: 350), in: editRect), nil, "边中点不算手柄")
    let smallBox = CGRect(x: 100, y: 100, width: 12, height: 12)        // 容差收到 3
    expectEqual(AnnotationGeometry.rectHandle(at: CGPoint(x: 106, y: 106), in: smallBox), nil,
                "12×12 小框中心不算手柄（留出拖动主体的区域）")
    expectEqual(AnnotationGeometry.rectHandle(at: CGPoint(x: 102, y: 102), in: smallBox), .rectBottomLeft,
                "12×12 小框角落 2 点内仍是角手柄")
    expectEqual(AnnotationGeometry.resizedRect(editRect, handle: .rectTopRight, to: CGPoint(x: 700, y: 500)),
                CGRect(x: 450, y: 350, width: 250, height: 150), "拖右上角拉大")
    expectEqual(AnnotationGeometry.resizedRect(editRect, handle: .rectBottomLeft, to: CGPoint(x: 500, y: 400)),
                CGRect(x: 500, y: 400, width: 120, height: 70), "拖左下角缩小")
    expectEqual(AnnotationGeometry.resizedRect(editRect, handle: .rectTopRight, to: CGPoint(x: 100, y: 100)),
                CGRect(x: 100, y: 100, width: 350, height: 250), "拖过对边 → 翻转")
    expectEqual(AnnotationGeometry.resizedRect(editRect, handle: .arrowTip, to: .zero), editRect, "非方框角手柄原样返回")

    // 箭头手柄 / 命中
    let arrowTail = CGPoint(x: 450, y: 350)
    let arrowTipPoint = CGPoint(x: 620, y: 470)
    expectEqual(AnnotationGeometry.arrowHandle(at: CGPoint(x: 621, y: 472), from: arrowTail, to: arrowTipPoint),
                .arrowTip, "尖端手柄（钟针头）")
    expectEqual(AnnotationGeometry.arrowHandle(at: CGPoint(x: 452, y: 348), from: arrowTail, to: arrowTipPoint),
                .arrowTail, "尾端手柄")
    expectEqual(AnnotationGeometry.arrowHandle(at: CGPoint(x: 535, y: 410), from: arrowTail, to: arrowTipPoint),
                nil, "箭身中间不算手柄")

    expectClose(AnnotationGeometry.distanceToSegment(CGPoint(x: 480, y: 380),
                                                     from: CGPoint(x: 450, y: 350), to: CGPoint(x: 450, y: 450)),
                30, "点到线段距离（垂直距离）")
    expectClose(AnnotationGeometry.distanceToSegment(CGPoint(x: 460, y: 390),
                                                     from: .zero, to: .zero),
                hypot(460, 390), "零长线段退化为点到点")
    expect(AnnotationGeometry.hitTestArrow(at: CGPoint(x: 500, y: 404),
                                           from: CGPoint(x: 400, y: 300), to: CGPoint(x: 600, y: 500),
                                           lineWidth: 4), "箭身附近命中")
    expect(!AnnotationGeometry.hitTestArrow(at: CGPoint(x: 400, y: 500),
                                            from: CGPoint(x: 400, y: 300), to: CGPoint(x: 600, y: 500),
                                            lineWidth: 4), "远离箭身不命中")
    expect(AnnotationGeometry.hitTestRect(at: CGPoint(x: 452, y: 352), in: editRect, tolerance: 4), "方框内（含容差）命中")
    expect(!AnnotationGeometry.hitTestRect(at: CGPoint(x: 440, y: 340), in: editRect, tolerance: 4), "方框外不命中")

    // 椭圆（外接矩形内描边）：内部命中 / 轮廓角落不算 / 描边带命中
    let ellipseRect = CGRect(x: 450, y: 350, width: 100, height: 60)
    expect(AnnotationGeometry.hitTestEllipse(at: CGPoint(x: 500, y: 380), in: ellipseRect), "椭圆中心算在内部")
    expect(!AnnotationGeometry.hitTestEllipse(at: CGPoint(x: 452, y: 352), in: ellipseRect),
           "外接矩形角落不在椭圆内（椭圆 ≠ 方框）")
    expect(AnnotationGeometry.hitTestEllipseBorder(at: CGPoint(x: 450, y: 380), in: ellipseRect, tolerance: 4),
           "椭圆左边界落在描边带内")
    expect(!AnnotationGeometry.hitTestEllipseBorder(at: CGPoint(x: 500, y: 380), in: ellipseRect, tolerance: 4),
           "椭圆中心不算描边")
    expect(!AnnotationGeometry.hitTestEllipseBorder(at: CGPoint(x: 440, y: 380), in: ellipseRect, tolerance: 4),
           "离椭圆边界 10 点不算描边")
    expect(!AnnotationGeometry.hitTestEllipseBorder(at: CGPoint(x: 450, y: 380), in: .null, tolerance: 4),
           "空矩形不命中椭圆描边")

    // 直线：线身命中（与箭头同规则，没有箭头头部）
    expect(AnnotationGeometry.hitTestLine(at: CGPoint(x: 500, y: 400),
                                          from: CGPoint(x: 450, y: 350), to: CGPoint(x: 550, y: 450),
                                          lineWidth: 4), "直线中点命中")
    expect(AnnotationGeometry.hitTestLine(at: CGPoint(x: 501, y: 404),
                                          from: CGPoint(x: 450, y: 350), to: CGPoint(x: 550, y: 450),
                                          lineWidth: 4), "直线线宽/容差带内命中")
    expect(!AnnotationGeometry.hitTestLine(at: CGPoint(x: 500, y: 420),
                                           from: CGPoint(x: 450, y: 350), to: CGPoint(x: 550, y: 450),
                                           lineWidth: 4), "离直线太远不命中")

    // 箭头整体平移 + 夹在 bounds 内
    let movedArrow = AnnotationGeometry.movedArrow(tail: CGPoint(x: 450, y: 350), tip: CGPoint(x: 620, y: 470),
                                                   delta: CGSize(width: 100, height: -20),
                                                   within: CGRect(x: 0, y: 0, width: 2000, height: 2000))
    expectEqual(movedArrow.tail, CGPoint(x: 550, y: 330), "平移后尾")
    expectEqual(movedArrow.tip, CGPoint(x: 720, y: 450), "平移后尖")
    let clampedArrow = AnnotationGeometry.movedArrow(tail: CGPoint(x: 450, y: 350), tip: CGPoint(x: 620, y: 470),
                                                     delta: CGSize(width: 1000, height: 0),
                                                     within: CGRect(x: 400, y: 300, width: 250, height: 200))
    expectEqual(clampedArrow.tip.x, 650, "右端被夹在选区右边界")
    expectEqual(clampedArrow.tail.x, 480, "整支箭头一起被夹（相对位置不变）")

    // HSV → RGB
    let hsvRed = AnnotationGeometry.rgbFromHSV(h: 0, s: 1, v: 1)
    expectClose(hsvRed.r, 1); expectClose(hsvRed.g, 0); expectClose(hsvRed.b, 0)
    let hsvGreen = AnnotationGeometry.rgbFromHSV(h: 1.0 / 3, s: 1, v: 1)
    expectClose(hsvGreen.r, 0); expectClose(hsvGreen.g, 1); expectClose(hsvGreen.b, 0)
    let hsvBlue = AnnotationGeometry.rgbFromHSV(h: 2.0 / 3, s: 1, v: 1)
    expectClose(hsvBlue.r, 0); expectClose(hsvBlue.g, 0); expectClose(hsvBlue.b, 1)
    let hsvOrange = AnnotationGeometry.rgbFromHSV(h: 1.0 / 12, s: 1, v: 1)
    expectClose(hsvOrange.r, 1); expectClose(hsvOrange.g, 0.5); expectClose(hsvOrange.b, 0)
    let hsvGray = AnnotationGeometry.rgbFromHSV(h: 0.42, s: 0, v: 0.5)
    expectClose(hsvGray.r, 0.5); expectClose(hsvGray.g, 0.5); expectClose(hsvGray.b, 0.5)
    let hsvBlack = AnnotationGeometry.rgbFromHSV(h: 0.42, s: 1, v: 0)
    expectClose(hsvBlack.r, 0); expectClose(hsvBlack.g, 0); expectClose(hsvBlack.b, 0)
    let hsvWrap = AnnotationGeometry.rgbFromHSV(h: 1.0, s: 1, v: 1)   // 1.0 等同 0（绕一圈）
    expectClose(hsvWrap.r, 1); expectClose(hsvWrap.g, 0); expectClose(hsvWrap.b, 0)

    // 方向键 → 平移量（点）；Shift 倍率由调用方乘
    expectEqual(AnnotationGeometry.nudgeDelta(keyCode: 123), CGSize(width: -1, height: 0), "← 左")
    expectEqual(AnnotationGeometry.nudgeDelta(keyCode: 124), CGSize(width: 1, height: 0), "→ 右")
    expectEqual(AnnotationGeometry.nudgeDelta(keyCode: 125), CGSize(width: 0, height: -1), "↓ 下")
    expectEqual(AnnotationGeometry.nudgeDelta(keyCode: 126), CGSize(width: 0, height: 1), "↑ 上")
    expect(AnnotationGeometry.nudgeDelta(keyCode: 36) == nil, "回车不是方向键")
    expect(AnnotationGeometry.nudgeDelta(keyCode: 53) == nil, "ESC 不是方向键")

    // 色盘圆盘坐标 → (色相, 饱和度)
    let wheelCenter = CGPoint(x: 460, y: 358)
    let wheelRadius: CGFloat = 50

    let hsRight = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 510, y: 358), center: wheelCenter, radius: wheelRadius)
    expectClose(hsRight.hue, 0, "右边 → 色相 0"); expectClose(hsRight.saturation, 1, "圆周一圈 → 饱和 1")

    let hsTop = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 460, y: 408), center: wheelCenter, radius: wheelRadius)
    expectClose(hsTop.hue, 0.25, "上边 → 色相 0.25"); expectClose(hsTop.saturation, 1)

    let hsLeft = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 410, y: 358), center: wheelCenter, radius: wheelRadius)
    expectClose(hsLeft.hue, 0.5, "左边 → 色相 0.5"); expectClose(hsLeft.saturation, 1)

    let hsBottom = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 460, y: 308), center: wheelCenter, radius: wheelRadius)
    expectClose(hsBottom.hue, 0.75, "下边 → 色相 0.75"); expectClose(hsBottom.saturation, 1)

    let hsMidLeft = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 435, y: 358), center: wheelCenter, radius: wheelRadius)
    expectClose(hsMidLeft.hue, 0.5, "左半半径 → 色相 0.5"); expectClose(hsMidLeft.saturation, 0.5, "半半径 → 饱和 0.5")

    let hsCenter = AnnotationGeometry.hueSaturation(inWheelAt: wheelCenter, center: wheelCenter, radius: wheelRadius)
    expectClose(hsCenter.saturation, 0, "圆心 → 饱和 0")

    let hsOutside = AnnotationGeometry.hueSaturation(inWheelAt: CGPoint(x: 610, y: 358), center: wheelCenter, radius: wheelRadius)
    expectClose(hsOutside.hue, 0, "圆外仍按角度 → 色相 0"); expectClose(hsOutside.saturation, 1, "圆外饱和被夹到 1")

    // 明度条：底部 0，顶部 1，超出夹紧
    let bar = CGRect(x: 520, y: 308, width: 14, height: 100)
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 308), rect: bar), 0, "条底 → 0")
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 358), rect: bar), 0.5, "条中 → 0.5")
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 408), rect: bar), 1, "条顶 → 1")
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 500), rect: bar), 1, "超出上方 → 夹到 1")
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 0), rect: bar), 0, "超出下方 → 夹到 0")
    expectClose(AnnotationGeometry.brightness(inValueBarAt: CGPoint(x: 527, y: 50), rect: .zero), 0, "零高度 → 0")

    // ============================================================
    // MARK: - Shift 约束正方形 / 序号标注辅助
    // ============================================================

    expectEqual(SelectionGeometry.squarePoint(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 180, y: 140)),
                CGPoint(x: 180, y: 180), "Shift 正方形：右下拖按长边 80 拉正（y 也用 80）")
    expectEqual(SelectionGeometry.squarePoint(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 80, y: 140)),
                CGPoint(x: 60, y: 140), "Shift 正方形：左下拖 dx=-20、dy=-40 → x 跟 y 一样 40")
    expectEqual(SelectionGeometry.squarePoint(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100)),
                CGPoint(x: 100, y: 100), "原地不动 → 还是原点")

    let stepOne = Annotation(shape: .step(center: CGPoint(x: 50, y: 60), number: 1), color: .red, lineWidth: 40)
    let stepThree = Annotation(shape: .step(center: CGPoint(x: 70, y: 80), number: 3), color: .red, lineWidth: 40)
    expectClose(AnnotationGeometry.stepRadius(lineWidth: 40), 20, "序号半径 = 直径 / 2")
    expectClose(AnnotationGeometry.stepRadius(lineWidth: 4), 6, "序号半径最小 6")
    expectEqual(AnnotationGeometry.nextStepNumber(in: []), 1, "没有序号 → 下一个 1")
    expectEqual(AnnotationGeometry.nextStepNumber(in: [stepOne, stepThree]), 4, "已有 1、3 → 下一个 4")
    expect(AnnotationGeometry.hitTestStep(at: CGPoint(x: 58, y: 60), center: CGPoint(x: 50, y: 60), lineWidth: 40),
           "序号圆内命中")
    expect(!AnnotationGeometry.hitTestStep(at: CGPoint(x: 90, y: 60), center: CGPoint(x: 50, y: 60), lineWidth: 40),
           "序号圆外不命中")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if failures == 0 {
        print("✅ \(checks) 项断言全部通过")
    } else {
        print("❌ \(failures)/\(checks) 项断言失败")
    }
    return failures
}
