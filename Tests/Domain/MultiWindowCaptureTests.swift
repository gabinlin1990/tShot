import CoreGraphics
import Foundation

private let tb = TestBed("MultiWindowCaptureTests.swift")

// 多窗口截图（iShot 式）纯逻辑单测：选择模型 / 合成方案几何 / 逐窗抓图拼画布与像素级验证

private func mwTarget(_ id: UInt32, full: CGRect, frame: CGRect? = nil) -> MultiWindowTarget {
    MultiWindowTarget(windowID: id, fullFrame: full, frame: frame ?? full)
}

private func mwSolidImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8,
                          alpha: UInt8 = 255) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255,
                             blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// 读像素（左上原点：col 从左数、row 从上数），(r, g, b, a) 0…255（premultiplied）
private func mwPixel(_ image: CGImage, col: Int, row: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let offset = row * image.bytesPerRow + col * 4
    guard offset + 3 < data.count else { return (-1, -1, -1, -1) }
    return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]), Int(data[offset + 3]))
}

private func mwIsRed(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.r > 200 && p.g < 60 && p.b < 60 && p.a > 200 }
private func mwIsBlue(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.b > 200 && p.r < 60 && p.g < 60 && p.a > 200 }
private func mwIsGreen(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.g > 200 && p.r < 60 && p.b < 60 && p.a > 200 }
private func mwIsClear(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.a == 0 }

func runMultiWindowCaptureTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    // 前 → 后顺序：A 在前（上），B 在后（下）
    let frontA = mwTarget(1, full: CGRect(x: 100, y: 600, width: 400, height: 300))
    let backB = mwTarget(2, full: CGRect(x: 600, y: 200, width: 500, height: 350))
    let candidates = [frontA, backB]

    // ============================================================
    // MARK: - 1) MultiWindowSelection：切换 / 层级顺序 / 画布
    // ============================================================

    var selection = MultiWindowSelection(screenFrame: screen)
    tb.expect(selection.isEmpty, "初始选择为空")
    tb.expectEqual(selection.canvasRect, nil, "空选择没有画布")

    // 点选顺序与层级无关：先点后面的 B、再点前面的 A → 仍按前 → 后保存
    selection.toggle(windowID: 2, candidates: candidates)
    selection.toggle(windowID: 1, candidates: candidates)
    tb.expectEqual(selection.windows, [frontA, backB], "选中窗口按前 → 后顺序保存")
    tb.expectEqual(selection.canvasRect, CGRect(x: 100, y: 200, width: 1000, height: 700),
                   "没选桌面：画布 = 所选窗口 frame 并集")

    // 再点一次 A → 取消选中 A
    selection.toggle(windowID: 1, candidates: candidates)
    tb.expectEqual(selection.windows, [backB], "再点一次取消选中该窗口")
    tb.expectEqual(selection.canvasRect, backB.frame, "只剩一个窗口：画布 = 该窗口 frame")

    // 桌面壁纸当底板 → 画布 = 整屏
    selection.toggleDesktop()
    tb.expect(selection.includesDesktop, "点桌面 → 桌面底板打开")
    tb.expectEqual(selection.canvasRect, screen, "选了桌面：画布 = 整块屏")
    selection.toggleDesktop()
    tb.expect(!selection.includesDesktop, "再点桌面 → 桌面底板关闭")
    tb.expectEqual(selection.canvasRect, backB.frame, "关闭桌面底板：画布回到窗口并集")

    // 只选桌面（没选任何窗口）也成立
    var desktopOnly = MultiWindowSelection(screenFrame: screen)
    desktopOnly.toggleDesktop()
    tb.expect(!desktopOnly.isEmpty, "只选桌面不算空")
    tb.expectEqual(desktopOnly.canvasRect, screen, "只选桌面：画布 = 整屏")

    // 取消全部窗口
    selection.toggle(windowID: 2, candidates: candidates)
    tb.expect(selection.isEmpty, "全部取消后为空")
    tb.expectEqual(selection.canvasRect, nil, "全部取消后没有画布")

    // 点选命中：前 → 后取第一个包含点的窗口
    let overlapFront = mwTarget(3, full: CGRect(x: 0, y: 0, width: 100, height: 100))
    let overlapBack = mwTarget(4, full: CGRect(x: 50, y: 0, width: 100, height: 100))
    tb.expectEqual(MultiWindowSelection.topmostTarget(at: CGPoint(x: 75, y: 50),
                                                      in: [overlapFront, overlapBack])?.windowID, 3,
                   "重叠处命中前面的窗口")
    tb.expectEqual(MultiWindowSelection.topmostTarget(at: CGPoint(x: 120, y: 50),
                                                      in: [overlapFront, overlapBack])?.windowID, 4,
                   "只落在后窗可见部分 → 命中后窗")
    tb.expectEqual(MultiWindowSelection.topmostTarget(at: CGPoint(x: 10, y: 200),
                                                      in: [overlapFront, overlapBack])?.windowID, nil,
                   "没命中任何窗口 → nil（桌面）")

    // ============================================================
    // MARK: - 2) MultiWindowCompose.plan：画布像素 / 摆放 / 绘制顺序
    // ============================================================

    var two = MultiWindowSelection(screenFrame: screen)
    two.toggle(windowID: 1, candidates: candidates)
    two.toggle(windowID: 2, candidates: candidates)
    let plan = MultiWindowCompose.plan(selection: two, scale: 2)
    tb.expect(plan != nil, "两窗口 @2x：有方案")
    tb.expectEqual(plan?.canvasSize, CGSize(width: 2000, height: 1400), "画布 = 并集 1000×700 点 × 2")
    tb.expectEqual(plan?.scale, 2, "像素比 2")
    tb.expectEqual(plan?.fillsDesktopBackground, false, "没选桌面：不铺底板")
    tb.expectEqual(plan?.pieces.count, 2, "两块窗口")
    // 绘制顺序：后 → 前（B 先画、A 后画盖上去）
    tb.expectEqual(plan?.pieces.first?.windowID, 2, "第一块画后面的 B")
    tb.expectEqual(plan?.pieces.first?.placement, CGRect(x: 1000, y: 700, width: 1000, height: 700),
                   "B 摆到画布右下（左上原点像素）")
    tb.expectEqual(plan?.pieces.last?.windowID, 1, "最后画前面的 A")
    tb.expectEqual(plan?.pieces.last?.placement, CGRect(x: 0, y: 0, width: 800, height: 600),
                   "A 摆到画布左上")
    tb.expectEqual(plan?.pieces.first?.sourceUnitRect, CGRect(x: 0, y: 0, width: 1, height: 1),
                   "完整窗口：取整张抓图")

    // 选了桌面：画布 = 整屏 3840×2160，壁纸铺底
    var withDesktop = two
    withDesktop.toggleDesktop()
    let desktopPlan = MultiWindowCompose.plan(selection: withDesktop, scale: 2)
    tb.expectEqual(desktopPlan?.canvasSize, CGSize(width: 3840, height: 2160), "选了桌面：画布 = 整屏像素")
    tb.expectEqual(desktopPlan?.fillsDesktopBackground, true, "选了桌面：铺壁纸底板")
    tb.expectEqual(desktopPlan?.pieces.first?.placement, CGRect(x: 1200, y: 1060, width: 1000, height: 700),
                   "桌面画布下 B 仍在原桌面位置（y 从屏顶算）")
    tb.expectEqual(desktopPlan?.pieces.last?.placement, CGRect(x: 200, y: 360, width: 800, height: 600),
                   "桌面画布下 A 仍在原桌面位置")

    // 窗口伸出屏幕左缘：只取屏内可见部分，画布 = 可见 frame；抓图按单位矩形裁掉屏外部分
    let offscreenFull = CGRect(x: -100, y: 500, width: 400, height: 300)
    let offscreenVisible = CGRect(x: 0, y: 500, width: 300, height: 300)
    let offscreen = mwTarget(5, full: offscreenFull, frame: offscreenVisible)
    let offscreenSelection = MultiWindowSelection(screenFrame: screen, windows: [offscreen])
    let offscreenPlan = MultiWindowCompose.plan(selection: offscreenSelection, scale: 2)
    tb.expectEqual(offscreenPlan?.canvasSize, CGSize(width: 600, height: 600), "屏外部分不算画布")
    tb.expectEqual(offscreenPlan?.pieces.first?.placement, CGRect(x: 0, y: 0, width: 600, height: 600),
                   "可见部分占满画布")
    tb.expectEqual(offscreenPlan?.pieces.first?.sourceUnitRect, CGRect(x: 0.25, y: 0, width: 0.75, height: 1),
                   "只取完整窗口抓图右边的 3/4")

    // 无效输入
    tb.expectEqual(MultiWindowCompose.plan(selection: MultiWindowSelection(screenFrame: screen), scale: 2), nil,
                   "空选择 → 没有方案")
    tb.expectEqual(MultiWindowCompose.plan(selection: two, scale: 0), nil, "像素比无效 → 没有方案")
    let zero = mwTarget(6, full: .zero)
    tb.expectEqual(MultiWindowCompose.plan(selection: MultiWindowSelection(screenFrame: screen, windows: [zero]),
                                           scale: 2), nil,
                   "窗口 frame 无效 → 没有方案")

    // ============================================================
    // MARK: - 3) sourcePixelRect：单位矩形 → 实际抓图像素裁剪
    // ============================================================

    let imageSize = CGSize(width: 800, height: 600)
    tb.expectEqual(MultiWindowCompose.sourcePixelRect(unit: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                      imageSize: imageSize),
                   CGRect(x: 0, y: 0, width: 800, height: 600), "整张抓图原样取")
    tb.expectEqual(MultiWindowCompose.sourcePixelRect(unit: CGRect(x: 0.25, y: 0, width: 0.75, height: 1),
                                                      imageSize: imageSize),
                   CGRect(x: 200, y: 0, width: 600, height: 600), "左 1/4 裁掉")
    tb.expectEqual(MultiWindowCompose.sourcePixelRect(unit: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01),
                                                      imageSize: imageSize),
                   CGRect(x: 400, y: 300, width: 8, height: 6), "极小区域按 ceil 取到至少覆盖像素")

    // ============================================================
    // MARK: - 4) compose：真拼图、读像素（透明空白 / 原位摆放 / 前后遮挡 / 壁纸底板 / 取图裁剪）
    // ============================================================

    // 小画布 100×100 屏：后窗 B 蓝 (20,10,50,50)，前窗 A 红 (40,30,40,40)
    let smallScreen = CGRect(x: 0, y: 0, width: 100, height: 100)
    let backBlue = mwTarget(11, full: CGRect(x: 20, y: 10, width: 50, height: 50))
    let frontRed = mwTarget(12, full: CGRect(x: 40, y: 30, width: 40, height: 40))
    let smallSelection = MultiWindowSelection(screenFrame: smallScreen,
                                               windows: [frontRed, backBlue])
    let smallPlan = MultiWindowCompose.plan(selection: smallSelection, scale: 1)
    tb.expectEqual(smallPlan?.canvasSize, CGSize(width: 60, height: 60), "小画布 60×60")
    let blueImage = mwSolidImage(width: 50, height: 50, red: 0, green: 0, blue: 255)
    let redImage = mwSolidImage(width: 40, height: 40, red: 255, green: 0, blue: 0)
    if let plan = smallPlan,
       let composed = MultiWindowCompose.compose(plan: plan,
                                                 windowImages: [11: blueImage, 12: redImage],
                                                 background: nil) {
        tb.expectEqual(composed.width, 60, "合成画布宽 60px")
        tb.expectEqual(composed.height, 60, "合成画布高 60px")
        // 画布左上角区域（x 20..40 / y 60..70）没窗口 → 透明
        tb.expect(mwIsClear(mwPixel(composed, col: 5, row: 5)), "空白处透明（没选桌面）")
        // B 独占区（画布 col 5, row 20 = 屏幕 x 25, y 50）
        tb.expect(mwIsBlue(mwPixel(composed, col: 5, row: 20)), "B 蓝窗摆到原位（y 没上下颠倒）")
        // A 独占区（画布 col 55, row 5 = 屏幕 x 75, y 65）
        tb.expect(mwIsRed(mwPixel(composed, col: 55, row: 5)), "A 红窗摆到原位")
        // 重叠区（画布 col 30, row 20 = 屏幕 x 50, y 50）：前面的 A 盖住 B
        tb.expect(mwIsRed(mwPixel(composed, col: 30, row: 20)), "重叠处前面的窗口在上层（红盖蓝）")
        // 只有 B 的下半段（画布 col 30, row 50 = 屏幕 x 50, y 20）
        tb.expect(mwIsBlue(mwPixel(composed, col: 30, row: 50)), "A 下方露出后面的 B")
    } else {
        tb.expect(false, "小画布：应该拼出图")
    }

    // 选了桌面：壁纸铺空白处，窗口仍盖在壁纸上面
    var desktopSmall = smallSelection
    desktopSmall.toggleDesktop()
    if let plan = MultiWindowCompose.plan(selection: desktopSmall, scale: 1),
       let composed = MultiWindowCompose.compose(plan: plan,
                                                 windowImages: [11: blueImage, 12: redImage],
                                                 background: mwSolidImage(width: 100, height: 100,
                                                                          red: 0, green: 255, blue: 0)) {
        tb.expectEqual(composed.width, 100, "选桌面：画布 = 整屏宽 100px")
        tb.expectEqual(composed.height, 100, "选桌面：画布 = 整屏高 100px")
        tb.expect(mwIsGreen(mwPixel(composed, col: 5, row: 5)), "空白处露出壁纸底板（绿）")
        tb.expect(mwIsRed(mwPixel(composed, col: 75, row: 65)), "A 红窗仍在桌面原位")
        tb.expect(mwIsBlue(mwPixel(composed, col: 30, row: 80)), "B 蓝窗仍在桌面原位")
        tb.expect(mwIsGreen(mwPixel(composed, col: 90, row: 5)), "窗口外的桌面是壁纸")
    } else {
        tb.expect(false, "桌面底板：应该拼出图")
    }

    // 屏外裁剪：完整窗口抓图左边 1/4 是红色（应被裁掉），右边 3/4 是蓝色
    let wideFull = CGRect(x: -100, y: 500, width: 400, height: 300)
    let wideVisible = CGRect(x: 0, y: 500, width: 300, height: 300)
    let wideTarget = mwTarget(13, full: wideFull, frame: wideVisible)
    let wideSelection = MultiWindowSelection(screenFrame: screen, windows: [wideTarget])
    let mixed = mwSolidImage(width: 80, height: 60, red: 0, green: 0, blue: 255)
    let mixedCtx = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    mixedCtx.draw(mixed, in: CGRect(x: 0, y: 0, width: 80, height: 60))
    mixedCtx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    mixedCtx.fill(CGRect(x: 0, y: 0, width: 20, height: 60))
    let mixedImage = mixedCtx.makeImage()!
    if let plan = MultiWindowCompose.plan(selection: wideSelection, scale: 1),
       let composed = MultiWindowCompose.compose(plan: plan, windowImages: [13: mixedImage], background: nil) {
        tb.expectEqual(composed.width, 300, "屏外裁剪：画布只含可见 300 点")
        tb.expectEqual(composed.height, 300, "屏外裁剪：画布高 300")
        tb.expect(mwIsBlue(mwPixel(composed, col: 5, row: 150)), "屏外裁剪：抓图左侧红色部分被裁掉")
        tb.expect(mwIsBlue(mwPixel(composed, col: 295, row: 150)), "屏外裁剪：可见部分都是蓝色")
    } else {
        tb.expect(false, "屏外裁剪：应该拼出图")
    }

    // 缺窗口抓图：该位置留空，不崩
    if let plan = smallPlan,
       let composed = MultiWindowCompose.compose(plan: plan, windowImages: [12: redImage], background: nil) {
        tb.expect(mwIsRed(mwPixel(composed, col: 55, row: 5)), "缺抓图的窗口不影响其它窗口")
        tb.expect(mwIsClear(mwPixel(composed, col: 5, row: 20)), "缺抓图的窗口位置留空（透明）")
    } else {
        tb.expect(false, "缺抓图：应该仍能拼出图")
    }

    // ============================================================
    // MARK: - 5) 按实际遮罩出图：只保留选中窗口矩形内的冻结屏像素，其余透明
    // ============================================================

    let greenCanvas = mwSolidImage(width: 60, height: 60, red: 0, green: 255, blue: 0)
    if let masked = MultiWindowCompose.maskedImage(selection: smallSelection, croppedCanvas: greenCanvas) {
        tb.expectEqual(masked.width, 60, "按遮罩出图：画布宽 60px")
        tb.expectEqual(masked.height, 60, "按遮罩出图：画布高 60px")
        tb.expect(mwIsGreen(mwPixel(masked, col: 5, row: 30)), "窗口 B 独占区内保留实际画面")
        tb.expect(mwIsGreen(mwPixel(masked, col: 55, row: 30)), "窗口 A 独占区内保留实际画面")
        tb.expect(mwIsGreen(mwPixel(masked, col: 30, row: 20)), "两窗口重叠区保留实际画面")
        tb.expect(mwIsClear(mwPixel(masked, col: 55, row: 50)), "窗口外的空缺处透明")
        tb.expect(mwIsClear(mwPixel(masked, col: 0, row: 0)), "画布角落窗口外透明")
    } else {
        tb.expect(false, "按实际遮罩出图：应成功")
    }

    // 选了桌面壁纸底板：整屏都在遮罩内 → 整屏冻结画面原样保留（不按窗口矩形透明）
    var desktopSmallSelection = smallSelection
    desktopSmallSelection.toggleDesktop()
    let screenGreen = mwSolidImage(width: 100, height: 100, red: 0, green: 255, blue: 0)
    if let maskedDesktop = MultiWindowCompose.maskedImage(selection: desktopSmallSelection,
                                                          croppedCanvas: screenGreen) {
        tb.expectEqual(maskedDesktop.width, 100, "桌面底板按遮罩：整屏宽 100px")
        tb.expect(mwIsGreen(mwPixel(maskedDesktop, col: 5, row: 5)), "桌面底板按遮罩：窗口外也保留实际屏幕画面")
    } else {
        tb.expect(false, "桌面底板按实际遮罩：应成功")
    }

    tb.expectEqual(MultiWindowCompose.maskedImage(selection: MultiWindowSelection(screenFrame: smallScreen),
                                                  croppedCanvas: greenCanvas), nil,
                   "空选择按遮罩出图 → nil")

    // ============================================================
    // MARK: - 6) 出图方式选择条布局（顶部居中两段按钮）
    // ============================================================

    let controlBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let control = MultiWindowModeControlLayout.make(in: controlBounds)
    tb.expectEqual(control.frame.width, 234, "选择条宽 = 2×112 + 2×4 + 2")
    tb.expectEqual(control.frame.height, 32, "选择条高 = 24 + 2×4")
    tb.expectEqual(control.frame.midX, controlBounds.midX, "水平居中")
    tb.expectEqual(control.frame.maxY, controlBounds.maxY - 44, "贴顶留 44pt（避开菜单栏 / 刘海）")
    tb.expectEqual(control.buttons.map(\.mode), [.independent, .masked], "两个按钮顺序固定：独立截图 / 按实际遮罩")
    if control.buttons.count == 2 {
        let independent = control.buttons[0].rect
        let masked = control.buttons[1].rect
        tb.expect(control.frame.contains(independent), "独立截图按钮在选择条内")
        tb.expect(control.frame.contains(masked), "按遮罩按钮在选择条内")
        tb.expectEqual(masked.minX - independent.maxX, 2, "两段按钮间距 2pt")
        tb.expectEqual(independent.width, 112, "按钮宽 112pt")
        tb.expectEqual(independent.height, 24, "按钮高 24pt")
        tb.expectEqual(control.hitTest(CGPoint(x: independent.midX, y: independent.midY)), .independent,
                       "点独立截图按钮命中 .independent")
        tb.expectEqual(control.hitTest(CGPoint(x: masked.midX, y: masked.midY)), .masked,
                       "点按遮罩按钮命中 .masked")
        tb.expectEqual(control.hitTest(CGPoint(x: masked.minX - 1, y: masked.midY)), nil,
                       "按钮间隙不算命中")
        tb.expectEqual(control.hitTest(CGPoint(x: control.frame.midX, y: control.frame.minY - 5)), nil,
                       "选择条外不算命中")
    }
    let narrow = MultiWindowModeControlLayout.make(in: CGRect(x: 0, y: 0, width: 400, height: 300))
    tb.expectEqual(narrow.frame.midX, 200, "窄屏同样居中")
    tb.expectEqual(Set([MultiWindowOutputMode.independent.title, MultiWindowOutputMode.masked.title]).count, 2,
                   "两种出图方式标题互不相同")

    if tb.failures == 0 {
        print("✅ MultiWindowCapture \(tb.checks) 项断言全部通过")
    } else {
        print("❌ MultiWindowCapture \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
