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
    // MARK: - AnnotationGeometry（方框标注 → 裁剪图像素）
    // ============================================================

    let annotationSelection = CGRect(x: 400, y: 300, width: 250, height: 200)   // 视图坐标
    let annotationImage = CGSize(width: 500, height: 400)                        // 2x 像素

    // 标注框 (450,350,50,40) → x=(450-400)*2=100，top=(500-390)*2=220，宽 100 高 80
    expectEqual(AnnotationGeometry.pixelRect(for: CGRect(x: 450, y: 350, width: 50, height: 40),
                                             selection: annotationSelection,
                                             imageSize: annotationImage),
                CGRect(x: 100, y: 220, width: 100, height: 80), "2x：标注 → 像素（翻转 Y）")

    expectEqual(AnnotationGeometry.pixelRect(for: CGRect(x: 400, y: 300, width: 250, height: 200),
                                             selection: annotationSelection,
                                             imageSize: annotationImage),
                CGRect(x: 0, y: 0, width: 500, height: 400), "铺满选区的标注 → 贴满整图")

    expect(AnnotationGeometry.pixelRect(for: CGRect(x: 0, y: 0, width: 10, height: 10),
                                        selection: .null,
                                        imageSize: annotationImage).isNull, "选区为空 → null")

    expectEqual(AnnotationGeometry.pixelLineWidth(4, selection: annotationSelection, imageSize: annotationImage),
                8, "2x：线宽 4 点 → 8 像素")
    expectEqual(AnnotationGeometry.pixelLineWidth(4, selection: .null, imageSize: annotationImage),
                4, "选区为空 → 原样返回")

    // 点换算：视图坐标（左下原点）→ 像素点（左上原点）
    expectEqual(AnnotationGeometry.pixelPoint(for: CGPoint(x: 450, y: 350),
                                              selection: annotationSelection,
                                              imageSize: annotationImage),
                CGPoint(x: 100, y: 300), "点 → 像素（翻转 Y）")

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
    // MARK: - 结果
    // ============================================================

    if failures == 0 {
        print("✅ \(checks) 项断言全部通过")
    } else {
        print("❌ \(failures)/\(checks) 项断言失败")
    }
    return failures
}
