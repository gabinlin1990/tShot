import Foundation
import CoreGraphics

// 跨屏选区 / 跨屏拼接几何单测（纯函数，不依赖 AppKit 窗口）
private var csFailures = 0
private var csChecks = 0

private func csExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    csChecks += 1
    if !condition {
        csFailures += 1
        print("  ✗ CrossScreenComposeTests.swift:\(line)  \(message)")
    }
}

private func csExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    csChecks += 1
    if actual != expected {
        csFailures += 1
        print("  ✗ CrossScreenComposeTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

private func csExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String,
                           tolerance: CGFloat = 0.001, line: Int = #line) {
    csChecks += 1
    if abs(actual - expected) > tolerance {
        csFailures += 1
        print("  ✗ CrossScreenComposeTests.swift:\(line)  \(message) 期望 \(expected)，实际 \(actual)")
    }
}

/// 2x 屏（1920×1080 点 → 3840×2160 像素）
private func csScreen(x: CGFloat, y: CGFloat, width: CGFloat = 1920, height: CGFloat = 1080,
                      scale: CGFloat = 2) -> CrossScreenCompose.ScreenSpec {
    CrossScreenCompose.ScreenSpec(
        frame: CGRect(x: x, y: y, width: width, height: height),
        pixelSize: CGSize(width: width * scale, height: height * scale)
    )
}

func runCrossScreenComposeTests() -> Int {
    csFailures = 0
    csChecks = 0

    let main2x = csScreen(x: 0, y: 0)                 // 主屏，2x
    let right2x = csScreen(x: 1920, y: 0)             // 右侧副屏，2x
    let left2x = csScreen(x: -1920, y: 0)             // 左侧副屏（负坐标），2x
    let above2x = csScreen(x: 0, y: 1080)             // 上方副屏（垂直并排），2x
    let right1x = CrossScreenCompose.ScreenSpec(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                                                pixelSize: CGSize(width: 1920, height: 1080))

    // ============================================================
    // MARK: - 单屏：输出与改跨屏之前完全一致
    // ============================================================

    let single = CrossScreenCompose.plan(selection: CGRect(x: 100, y: 100, width: 400, height: 300),
                                        screens: [main2x])
    csExpect(single != nil, "单屏：有方案")
    csExpectEqual(single?.pieces.count, 1, "单屏：只有一块")
    csExpectEqual(single?.isMultiScreen, false, "单屏：不算跨屏")
    csExpectEqual(single?.pieces.first?.screenIndex, 0, "单屏：取第 0 块屏")
    // 100,100 400×300 @2x → 像素 (200, 1360, 800, 600)（y 从屏顶算）
    csExpectEqual(single?.pieces.first?.crop, CGRect(x: 200, y: 1360, width: 800, height: 600), "单屏：裁剪像素矩形")
    csExpectEqual(single?.canvasSize, CGSize(width: 800, height: 600), "单屏：画布 = 裁剪尺寸")
    csExpectEqual(single?.pieces.first?.placement, CGRect(x: 0, y: 0, width: 800, height: 600), "单屏：贴到画布原点")
    csExpectEqual(single?.scale, 2, "单屏：像素比 2")
    csExpectEqual(single?.selection, CGRect(x: 100, y: 100, width: 400, height: 300), "单屏：有效选区不变")

    // ============================================================
    // MARK: - 选区完全落在一块副屏上
    // ============================================================

    let onSecondary = CrossScreenCompose.plan(selection: CGRect(x: 2000, y: 100, width: 400, height: 300),
                                              screens: [main2x, right2x])
    csExpectEqual(onSecondary?.pieces.count, 1, "只在副屏：一块")
    csExpectEqual(onSecondary?.pieces.first?.screenIndex, 1, "只在副屏：取第 1 块屏")
    csExpectEqual(onSecondary?.pieces.first?.crop, CGRect(x: 160, y: 1360, width: 800, height: 600), "只在副屏：裁剪（局部 x = 2000-1920）")
    csExpectEqual(onSecondary?.canvasSize, CGSize(width: 800, height: 600), "只在副屏：画布尺寸")
    csExpectEqual(onSecondary?.selection, CGRect(x: 2000, y: 100, width: 400, height: 300), "只在副屏：有效选区")

    // ============================================================
    // MARK: - 两屏水平并排
    // ============================================================

    let horizontal = CrossScreenCompose.plan(selection: CGRect(x: 1820, y: 100, width: 200, height: 300),
                                             screens: [main2x, right2x])
    csExpectEqual(horizontal?.pieces.count, 2, "水平跨屏：两块")
    csExpectEqual(horizontal?.isMultiScreen, true, "水平跨屏：算跨屏")
    csExpectEqual(horizontal?.scale, 2, "水平跨屏：像素比 2")
    csExpectEqual(horizontal?.selection, CGRect(x: 1820, y: 100, width: 200, height: 300), "水平跨屏：有效选区不变")
    csExpectEqual(horizontal?.canvasSize, CGSize(width: 400, height: 600), "水平跨屏：画布 200×300 点 @2x")
    csExpectEqual(horizontal?.pieces[0].screenIndex, 0, "水平跨屏：第一块来自主屏")
    csExpectEqual(horizontal?.pieces[1].screenIndex, 1, "水平跨屏：第二块来自右屏")
    csExpectEqual(horizontal?.pieces[0].crop, CGRect(x: 3640, y: 1360, width: 200, height: 600), "水平跨屏：主屏裁右侧 100 点")
    csExpectEqual(horizontal?.pieces[1].crop, CGRect(x: 0, y: 1360, width: 200, height: 600), "水平跨屏：右屏裁左侧 100 点")
    csExpectEqual(horizontal?.pieces[0].placement, CGRect(x: 0, y: 0, width: 200, height: 600), "水平跨屏：主屏块放最左")
    csExpectEqual(horizontal?.pieces[1].placement, CGRect(x: 200, y: 0, width: 200, height: 600), "水平跨屏：右屏块紧接其后")
    // 两块严丝合缝：左块的右边 == 右块的左边，拼起来正好铺满画布
    csExpectEqual(horizontal?.pieces[0].placement.maxX, horizontal?.pieces[1].placement.minX, "水平跨屏：拼接处无缝隙")
    csExpectEqual(horizontal?.pieces[1].placement.maxX, horizontal?.canvasSize.width, "水平跨屏：拼完正好到画布右边缘")

    // ============================================================
    // MARK: - 两屏垂直并排
    // ============================================================

    let vertical = CrossScreenCompose.plan(selection: CGRect(x: 100, y: 1000, width: 400, height: 200),
                                           screens: [main2x, above2x])
    csExpectEqual(vertical?.pieces.count, 2, "垂直跨屏：两块")
    csExpectEqual(vertical?.canvasSize, CGSize(width: 800, height: 400), "垂直跨屏：画布 400×200 点 @2x")
    csExpectEqual(vertical?.pieces[0].crop, CGRect(x: 200, y: 0, width: 800, height: 160), "垂直跨屏：主屏裁 80 点高（顶边）")
    csExpectEqual(vertical?.pieces[1].crop, CGRect(x: 200, y: 1920, width: 800, height: 240), "垂直跨屏：上屏裁 120 点高（底边）")
    csExpectEqual(vertical?.pieces[0].placement, CGRect(x: 0, y: 240, width: 800, height: 160), "垂直跨屏：主屏块在下")
    csExpectEqual(vertical?.pieces[1].placement, CGRect(x: 0, y: 0, width: 800, height: 240), "垂直跨屏：上屏块在上")
    csExpectEqual(vertical?.pieces[0].placement.minY, vertical?.pieces[1].placement.maxY, "垂直跨屏：上下无缝")
    csExpectEqual(vertical?.pieces[0].placement.maxY, vertical?.canvasSize.height, "垂直跨屏：拼完到画布底边")
    csExpectEqual(vertical?.selection, CGRect(x: 100, y: 1000, width: 400, height: 200), "垂直跨屏：有效选区不变")

    // ============================================================
    // MARK: - 负坐标副屏（副屏在主屏左边）
    // ============================================================

    let negativeSide = CrossScreenCompose.plan(selection: CGRect(x: -100, y: 100, width: 400, height: 300),
                                               screens: [main2x, left2x])
    csExpectEqual(negativeSide?.pieces.count, 2, "负坐标跨屏：两块")
    csExpectEqual(negativeSide?.pieces[0].screenIndex, 0, "负坐标跨屏：第 0 块仍是主屏")
    csExpectEqual(negativeSide?.pieces[1].screenIndex, 1, "负坐标跨屏：第 1 块是左屏")
    csExpectEqual(negativeSide?.selection, CGRect(x: -100, y: 100, width: 400, height: 300), "负坐标跨屏：有效选区（含负数）")
    csExpectEqual(negativeSide?.canvasSize, CGSize(width: 800, height: 600), "负坐标跨屏：画布尺寸")
    csExpectEqual(negativeSide?.pieces[0].crop, CGRect(x: 0, y: 1360, width: 600, height: 600), "负坐标跨屏：主屏裁 300 点宽")
    csExpectEqual(negativeSide?.pieces[1].crop, CGRect(x: 3640, y: 1360, width: 200, height: 600), "负坐标跨屏：左屏裁靠右的 100 点")
    csExpectEqual(negativeSide?.pieces[0].placement, CGRect(x: 200, y: 0, width: 600, height: 600), "负坐标跨屏：主屏块在右")
    csExpectEqual(negativeSide?.pieces[1].placement, CGRect(x: 0, y: 0, width: 200, height: 600), "负坐标跨屏：左屏块在最左")

    // ============================================================
    // MARK: - 1x + 2x 混合屏
    // ============================================================

    let mixed = CrossScreenCompose.plan(selection: CGRect(x: 1800, y: 100, width: 300, height: 200),
                                        screens: [main2x, right1x])
    csExpectEqual(mixed?.pieces.count, 2, "1x+2x：两块")
    csExpectEqual(mixed?.scale, 2, "1x+2x：画布按最大的像素比（2x）出图")
    csExpectEqual(mixed?.canvasSize, CGSize(width: 600, height: 400), "1x+2x：画布 = 300×200 点 @2x")
    csExpectEqual(mixed?.pieces[0].crop, CGRect(x: 3600, y: 1560, width: 240, height: 400), "1x+2x：2x 屏按 2 倍裁")
    csExpectEqual(mixed?.pieces[1].crop, CGRect(x: 0, y: 780, width: 180, height: 200), "1x+2x：1x 屏按 1 倍裁")
    csExpectEqual(mixed?.pieces[0].placement, CGRect(x: 0, y: 0, width: 240, height: 400), "1x+2x：2x 块原位")
    csExpectEqual(mixed?.pieces[1].placement, CGRect(x: 240, y: 0, width: 360, height: 400), "1x+2x：1x 块放大 2 倍放进 2x 画布")
    csExpectEqual(mixed?.pieces[1].placement.maxX, mixed?.canvasSize.width, "1x+2x：放大后仍严丝合缝到画布右边")

    // 反过来：1x 主屏 + 2x 副屏，画布依然按 2x
    let mixedReversed = CrossScreenCompose.plan(
        selection: CGRect(x: 1900, y: 0, width: 100, height: 100),
        screens: [CrossScreenCompose.ScreenSpec(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                                pixelSize: CGSize(width: 1920, height: 1080)),
                  right2x]
    )
    csExpectEqual(mixedReversed?.scale, 2, "1x 主屏 + 2x 副屏：画布仍按 2x")
    csExpectEqual(mixedReversed?.canvasSize, CGSize(width: 200, height: 200), "1x 主屏 + 2x 副屏：画布 100×100 点 @2x")
    csExpectEqual(mixedReversed?.pieces[0].crop, CGRect(x: 1900, y: 980, width: 20, height: 100), "1x 主屏按 1 倍裁")
    csExpectEqual(mixedReversed?.pieces[0].placement, CGRect(x: 0, y: 0, width: 40, height: 200), "1x 主屏块被放大 2 倍")
    csExpectEqual(mixedReversed?.pieces[1].placement, CGRect(x: 40, y: 0, width: 160, height: 200), "2x 副屏块原位贴右")

    // ============================================================
    // MARK: - 四块屏（2×2 网格）同时相交
    // ============================================================

    let gridScreens = [
        csScreen(x: 0, y: 0, width: 1000, height: 800),
        csScreen(x: 1000, y: 0, width: 1000, height: 800),
        csScreen(x: 0, y: 800, width: 1000, height: 800),
        csScreen(x: 1000, y: 800, width: 1000, height: 800)
    ]
    let fourWay = CrossScreenCompose.plan(selection: CGRect(x: 900, y: 700, width: 200, height: 200),
                                          screens: gridScreens)
    csExpectEqual(fourWay?.pieces.count, 4, "四屏相交：四块")
    csExpectEqual(fourWay?.canvasSize, CGSize(width: 400, height: 400), "四屏相交：画布 200×200 点 @2x")
    csExpectEqual(fourWay?.pieces.map { $0.screenIndex }, [0, 1, 2, 3], "四屏相交：屏下标按传入顺序")
    csExpectEqual(fourWay?.pieces[0].placement, CGRect(x: 0, y: 200, width: 200, height: 200), "左下块在画布左下")
    csExpectEqual(fourWay?.pieces[1].placement, CGRect(x: 200, y: 200, width: 200, height: 200), "右下块在右下")
    csExpectEqual(fourWay?.pieces[2].placement, CGRect(x: 0, y: 0, width: 200, height: 200), "左上块在左上")
    csExpectEqual(fourWay?.pieces[3].placement, CGRect(x: 200, y: 0, width: 200, height: 200), "右上块在右上")
    csExpectEqual(fourWay?.pieces[0].crop, CGRect(x: 1800, y: 0, width: 200, height: 200), "左下块裁右下角")
    csExpectEqual(fourWay?.pieces[3].crop, CGRect(x: 0, y: 1400, width: 200, height: 200), "右上块裁左上角")

    // ============================================================
    // MARK: - 带偏移的副屏 / 缺角（屏幕没铺满画布）
    // ============================================================

    let offsetScreen = csScreen(x: 1920, y: 300, width: 1920, height: 780)
    let withOffset = CrossScreenCompose.plan(selection: CGRect(x: 1800, y: 0, width: 500, height: 1080),
                                             screens: [main2x, offsetScreen])
    csExpectEqual(withOffset?.pieces.count, 2, "偏移副屏：两块")
    csExpectEqual(withOffset?.selection, CGRect(x: 1800, y: 0, width: 500, height: 1080), "偏移副屏：有效选区 = 并集")
    csExpectEqual(withOffset?.canvasSize, CGSize(width: 1000, height: 2160), "偏移副屏：画布 500×1080 点 @2x")
    csExpectEqual(withOffset?.pieces[0].placement, CGRect(x: 0, y: 0, width: 240, height: 2160), "偏移副屏：主屏块占满高度")
    csExpectEqual(withOffset?.pieces[1].placement, CGRect(x: 240, y: 0, width: 760, height: 1560), "偏移副屏：副屏块只占上部（下方留空）")
    csExpectEqual(withOffset?.pieces[1].crop, CGRect(x: 0, y: 0, width: 760, height: 1560), "偏移副屏：副屏裁自己整块")

    // ============================================================
    // MARK: - 选区只部分相交 / 拖到屏幕外
    // ============================================================

    let pastEdge = CrossScreenCompose.plan(selection: CGRect(x: 1800, y: 900, width: 500, height: 500),
                                           screens: [main2x])
    csExpectEqual(pastEdge?.pieces.count, 1, "拖出屏幕：仍是一块")
    csExpectEqual(pastEdge?.selection, CGRect(x: 1800, y: 900, width: 120, height: 180), "拖出屏幕：有效选区被裁到屏幕内")
    csExpectEqual(pastEdge?.canvasSize, CGSize(width: 240, height: 360), "拖出屏幕：画布 = 裁到屏幕内的部分")
    csExpectEqual(pastEdge?.pieces[0].crop, CGRect(x: 3600, y: 0, width: 240, height: 360), "拖出屏幕：裁剪贴屏顶")

    // 只会"擦过"屏幕 0.5 点的那块屏不算参与（交集要至少 1 点）
    let sliver = CrossScreenCompose.plan(selection: CGRect(x: 1919.5, y: 100, width: 100, height: 100),
                                         screens: [main2x, right2x])
    csExpectEqual(sliver?.pieces.count, 1, "0.5 点擦边不参与拼接")
    csExpectEqual(sliver?.pieces.first?.screenIndex, 1, "0.5 点擦边：只算右屏")
    csExpectEqual(sliver?.selection, CGRect(x: 1920, y: 100, width: 99.5, height: 100), "0.5 点擦边：有效选区只留右屏那段")

    // ============================================================
    // MARK: - 非法输入
    // ============================================================

    csExpect(CrossScreenCompose.plan(selection: .zero, screens: [main2x]) == nil, "零面积选区 → nil")
    csExpect(CrossScreenCompose.plan(selection: CGRect(x: 5000, y: 5000, width: 100, height: 100),
                                     screens: [main2x]) == nil, "完全不与任何屏相交 → nil")
    csExpect(CrossScreenCompose.plan(selection: CGRect(x: 100, y: 100, width: 100, height: 100),
                                     screens: []) == nil, "没有屏幕 → nil")
    csExpect(CrossScreenCompose.plan(selection: CGRect(x: 100, y: 100, width: 100, height: 100),
                                     screens: [CrossScreenCompose.ScreenSpec(frame: main2x.frame, pixelSize: .zero)]) == nil,
             "屏幕没有像素尺寸 → nil")

    // 反方向拖出来的选区（负宽高）也按标准矩形处理
    let reversed = CrossScreenCompose.plan(selection: CGRect(x: 2020, y: 400, width: -200, height: -300),
                                           screens: [main2x, right2x])
    csExpectEqual(reversed?.canvasSize, CGSize(width: 400, height: 600), "反向拖出的选区同样能跨屏合成")
    csExpectEqual(reversed?.pieces.count, 2, "反向拖出的选区：两块")

    // ============================================================
    // MARK: - 标注坐标映射（起始屏视图坐标 → 画布坐标）
    // ============================================================

    if let plan = horizontal {
        let owner = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: main2x.frame)
        csExpectClose(owner.a, 2, "标注变换：缩放 2")
        csExpectClose(owner.d, 2, "标注变换：缩放 2（y）")
        csExpectClose(owner.tx, -3640, "标注变换：x 平移")
        csExpectClose(owner.ty, -200, "标注变换：y 平移")
        // 选区左下角（主屏视图里 1820,100）→ 画布左下角
        let bottomLeft = CGPoint(x: 1820, y: 100).applying(owner)
        csExpectClose(bottomLeft.x, 0, "标注变换：选区左下 → 画布 (0,0) 的 x")
        csExpectClose(bottomLeft.y, 0, "标注变换：选区左下 → 画布 (0,0) 的 y")
        // 主屏上选区右上角（1920,400）→ 画布上主屏那块的上边界（画布高 600）
        let topRight = CGPoint(x: 1920, y: 400).applying(owner)
        csExpectClose(topRight.x, 200, "标注变换：主屏右边界 → 画布 x=200")
        csExpectClose(topRight.y, 600, "标注变换：画布顶边")

        // 若起始屏换成右屏：它的视图原点对应画布 x=200
        let secondary = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: right2x.frame)
        csExpectClose(secondary.tx, 200, "标注变换（右屏为起始屏）：x 平移 200")
        let secondaryOrigin = CGPoint(x: 0, y: 100).applying(secondary)
        csExpectClose(secondaryOrigin.x, 200, "标注变换（右屏为起始屏）：视图原点落在画布 x=200")
    }

    // 垂直跨屏的标注变换：主屏在下，视图 y=1080（屏顶）应落在画布 y=160
    if let plan = vertical {
        let owner = CrossScreenCompose.annotationTransform(plan: plan, screenFrame: main2x.frame)
        csExpectClose(owner.ty, -2000, "垂直标注变换：y 平移 = (0-1000)×2")
        let screenTop = CGPoint(x: 100, y: 1080).applying(owner)
        csExpectClose(screenTop.y, 160, "垂直标注变换：主屏屏顶 → 画布 y=160（主屏那块的上边界）")
    }

    // ============================================================
    // MARK: - 跨屏选区下的选区移动（选区比本屏还宽时不乱跳）
    // ============================================================

    let screenBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let oversize = CGRect(x: 0, y: 0, width: 2500, height: 400)
    let centered = SelectionGeometry.moved(rect: oversize, to: CGPoint(x: 100, y: 0),
                                          grabOffset: .zero, bounds: screenBounds)
    csExpectClose(centered.minX, -290, "超宽选区移动：水平方向居中（不会跳到负无穷）")
    csExpectClose(centered.minY, 0, "超宽选区移动：高度仍正常夹在屏幕内")
    csExpectEqual(centered.size, oversize.size, "超宽选区移动：尺寸不变")
    // 普通（比屏幕小）的选区仍然是原来的夹边行为
    let normal = SelectionGeometry.moved(rect: CGRect(x: 400, y: 300, width: 500, height: 400),
                                         to: CGPoint(x: 0, y: 0), grabOffset: .zero, bounds: screenBounds)
    csExpectEqual(normal, CGRect(x: 0, y: 0, width: 500, height: 400), "普通选区移动：仍按老规矩夹在屏幕里")

    if csFailures == 0 {
        print("✅ CrossScreenCompose \(csChecks) 项断言全部通过")
    } else {
        print("❌ CrossScreenCompose \(csFailures)/\(csChecks) 项断言失败")
    }
    return csFailures
}
