import AppKit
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

/// 画进统一 RGBA8（显式 bytesPerRow = width*4）逐字节取像素：跨布局 / 行对齐比较输出
private func mwNormalizedRGBA(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    out.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return out
}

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
    // MARK: - 2) MultiWindowCompose.plan：独立截图 = 完整窗口按网格平铺（互不重叠）
    // ============================================================

    var two = MultiWindowSelection(screenFrame: screen)
    two.toggle(windowID: 1, candidates: candidates)
    two.toggle(windowID: 2, candidates: candidates)
    let plan = MultiWindowCompose.plan(selection: two, scale: 2)
    tb.expect(plan != nil, "两窗口 @2x：有方案")
    // A(100,600,400,300) maxY=900 → 排第一（上→下、左→右）；B(600,200,500,350) 第二
    // 2 窗口 = 1 行 2 列：A 800×600，B 1000×700；列宽 800/1000，行高 700 → 画布 1800×700
    tb.expectEqual(plan?.canvasSize, CGSize(width: 1800, height: 700), "两窗口左右平铺画布 1800×700")
    tb.expectEqual(plan?.scale, 2, "像素比 2")
    tb.expectEqual(plan?.fillsDesktopBackground, false, "没选桌面：不铺底板")
    tb.expectEqual(plan?.pieces.count, 2, "两块窗口")
    tb.expectEqual(plan?.pieces.first?.windowID, 1, "按屏幕位置：上→下、左→右，A 排第一")
    tb.expectEqual(plan?.pieces.first?.placement, CGRect(x: 0, y: 0, width: 800, height: 600),
                   "A 放左上格（顶对齐）")
    tb.expectEqual(plan?.pieces.last?.windowID, 2, "B 排第二")
    tb.expectEqual(plan?.pieces.last?.placement, CGRect(x: 800, y: 0, width: 1000, height: 700),
                   "B 紧接 A 右侧（互不重叠）")
    tb.expect(plan!.pieces[0].placement.maxX <= plan!.pieces[1].placement.minX, "两块窗口不重叠")

    // 三个窗口：2 列网格（2 上 + 1 下），列宽 / 行高取各自最大，顶 / 左对齐
    let gridTargets = [
        mwTarget(21, full: CGRect(x: 0, y: 500, width: 100, height: 50)),    // maxY 550 → 1（100×50 → 200×100）
        mwTarget(23, full: CGRect(x: 0, y: 400, width: 120, height: 80)),    // maxY 480 → 3（120×80 → 240×160）
        mwTarget(22, full: CGRect(x: 200, y: 480, width: 150, height: 50))   // maxY 530 → 2（150×50 → 300×100）
    ]
    let three = MultiWindowSelection(screenFrame: screen, windows: gridTargets)
    let gridPlan = MultiWindowCompose.plan(selection: three, scale: 2)
    tb.expectEqual(gridPlan?.pieces.map(\.windowID), [21, 22, 23], "三窗口：按屏幕位置排序 1、2、3")
    tb.expectEqual(gridPlan?.canvasSize, CGSize(width: 540, height: 260),
                   "三窗口网格：2 列（列宽 240/300）× 2 行（行高 100/160）= 540×260")
    tb.expectEqual(gridPlan?.pieces[0].placement, CGRect(x: 0, y: 0, width: 200, height: 100),
                   "第 1 格（左上）")
    tb.expectEqual(gridPlan?.pieces[1].placement, CGRect(x: 240, y: 0, width: 300, height: 100),
                   "第 2 格（右上，列宽取 240）")
    tb.expectEqual(gridPlan?.pieces[2].placement, CGRect(x: 0, y: 100, width: 240, height: 160),
                   "第 3 格（换行到左下，行高取 100）")

    // 选了桌面：画布至少整屏 3840×2160，壁纸铺底；窗口仍按网格平铺在左上（不再按原桌面位置）
    var withDesktop = two
    withDesktop.toggleDesktop()
    let desktopPlan = MultiWindowCompose.plan(selection: withDesktop, scale: 2)
    tb.expectEqual(desktopPlan?.canvasSize, CGSize(width: 3840, height: 2160),
                   "选了桌面：画布取整屏像素（大于窗口网格）")
    tb.expectEqual(desktopPlan?.fillsDesktopBackground, true, "选了桌面：铺壁纸底板")
    tb.expectEqual(desktopPlan?.pieces.first?.placement, CGRect(x: 0, y: 0, width: 800, height: 600),
                   "桌面底板下窗口仍平铺在左上（A）")
    tb.expectEqual(desktopPlan?.pieces.last?.placement, CGRect(x: 800, y: 0, width: 1000, height: 700),
                   "桌面底板下窗口仍平铺在左上（B）")

    // 只选桌面不选窗口：整屏壁纸画布，没有窗口块
    var desktopOnlyTiled = MultiWindowSelection(screenFrame: screen)
    desktopOnlyTiled.toggleDesktop()
    let desktopOnlyPlan = MultiWindowCompose.plan(selection: desktopOnlyTiled, scale: 2)
    tb.expectEqual(desktopOnlyPlan?.canvasSize, CGSize(width: 3840, height: 2160), "只选桌面：画布 = 整屏像素")
    tb.expectEqual(desktopOnlyPlan?.pieces.count, 0, "只选桌面：没有窗口块")
    tb.expectEqual(desktopOnlyPlan?.fillsDesktopBackground, true, "只选桌面：铺壁纸底板")

    // 单个完整窗口在屏外：独立截图用完整 fullFrame（400×300 点），不是屏内可见部分（300×300）
    let offscreenFull = CGRect(x: -100, y: 500, width: 400, height: 300)
    let offscreenVisible = CGRect(x: 0, y: 500, width: 300, height: 300)
    let offscreen = mwTarget(5, full: offscreenFull, frame: offscreenVisible)
    let offscreenSelection = MultiWindowSelection(screenFrame: screen, windows: [offscreen])
    let offscreenPlan = MultiWindowCompose.plan(selection: offscreenSelection, scale: 2)
    tb.expectEqual(offscreenPlan?.canvasSize, CGSize(width: 800, height: 600),
                   "屏外窗口也按完整 frame 出图（400×300 点 @2x）")
    tb.expectEqual(offscreenPlan?.pieces.first?.placement, CGRect(x: 0, y: 0, width: 800, height: 600),
                   "完整窗口占满网格")

    // 无效输入
    tb.expectEqual(MultiWindowCompose.plan(selection: MultiWindowSelection(screenFrame: screen), scale: 2), nil,
                   "空选择 → 没有方案")
    tb.expectEqual(MultiWindowCompose.plan(selection: two, scale: 0), nil, "像素比无效 → 没有方案")
    let zero = mwTarget(6, full: .zero)
    tb.expectEqual(MultiWindowCompose.plan(selection: MultiWindowSelection(screenFrame: screen, windows: [zero]),
                                           scale: 2), nil,
                   "窗口 frame 无效 → 没有方案")

    // ============================================================
    // MARK: - 4) compose：真拼图、读像素（左右平铺 / 不重叠 / 空白透明 / 壁纸底板 / 完整窗口 / 缺图留空）
    // ============================================================

    // 小屏 100×100：蓝窗 B (20,10,50,50) maxY=60；红窗 A (40,30,40,40) maxY=70
    // 阅读顺序：红 A 先、蓝 B 后 → 左右平铺：红 40×40 在左，蓝 50×50 在右，画布 90×50
    let smallScreen = CGRect(x: 0, y: 0, width: 100, height: 100)
    let backBlue = mwTarget(11, full: CGRect(x: 20, y: 10, width: 50, height: 50))
    let frontRed = mwTarget(12, full: CGRect(x: 40, y: 30, width: 40, height: 40))
    let smallSelection = MultiWindowSelection(screenFrame: smallScreen,
                                               windows: [frontRed, backBlue])
    let smallPlan = MultiWindowCompose.plan(selection: smallSelection, scale: 1)
    tb.expectEqual(smallPlan?.canvasSize, CGSize(width: 90, height: 50), "小画布 90×50（40+50 宽 × 最高 50）")
    let blueImage = mwSolidImage(width: 50, height: 50, red: 0, green: 0, blue: 255)
    let redImage = mwSolidImage(width: 40, height: 40, red: 255, green: 0, blue: 0)
    if let plan = smallPlan,
       let composed = MultiWindowCompose.compose(plan: plan,
                                                 windowImages: [11: blueImage, 12: redImage],
                                                 background: nil) {
        tb.expectEqual(composed.width, 90, "合成画布宽 90px")
        tb.expectEqual(composed.height, 50, "合成画布高 50px")
        tb.expect(mwIsRed(mwPixel(composed, col: 5, row: 5)), "红窗在左格顶部（y 没上下颠倒）")
        tb.expect(mwIsRed(mwPixel(composed, col: 39, row: 39)), "红窗右下角仍红")
        tb.expect(mwIsBlue(mwPixel(composed, col: 45, row: 5)), "蓝窗紧接红窗右侧（互不重叠）")
        tb.expect(mwIsBlue(mwPixel(composed, col: 85, row: 45)), "蓝窗右下角仍蓝")
        tb.expect(mwIsClear(mwPixel(composed, col: 5, row: 45)), "红窗较矮，下方格子空白透明")
    } else {
        tb.expect(false, "小画布：应该拼出图")
    }

    // mmap 输出等值：compose / maskedImage 输出与旧堆上 CGContext 写法逐字节一致（输出不变）
    let smallImages: [CGWindowID: CGImage] = [11: blueImage, 12: redImage]
    if let plan = smallPlan,
       let composed = MultiWindowCompose.compose(plan: plan, windowImages: smallImages, background: nil),
       let reference = CGContext(data: nil, width: 90, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        reference.interpolationQuality = .high
        reference.clear(CGRect(x: 0, y: 0, width: 90, height: 50))
        for piece in plan.pieces {
            guard let image = smallImages[piece.windowID] else { continue }
            reference.draw(image, in: CGRect(x: piece.placement.minX, y: 50 - piece.placement.maxY,
                                             width: piece.placement.width, height: piece.placement.height))
        }
        if let referenceImage = reference.makeImage() {
            tb.expectEqual(mwNormalizedRGBA(composed), mwNormalizedRGBA(referenceImage),
                           "compose 输出与旧堆上 context 逐字节一致")
        } else {
            tb.expect(false, "compose 参照图应能导出")
        }
    } else {
        tb.expect(false, "compose 参照对比应成功")
    }

    // 选了桌面：画布 = 整屏 100×100，窗口仍平铺在左上，空白处露壁纸
    var desktopSmall = smallSelection
    desktopSmall.toggleDesktop()
    if let plan = MultiWindowCompose.plan(selection: desktopSmall, scale: 1),
       let composed = MultiWindowCompose.compose(plan: plan,
                                                 windowImages: [11: blueImage, 12: redImage],
                                                 background: mwSolidImage(width: 100, height: 100,
                                                                          red: 0, green: 255, blue: 0)) {
        tb.expectEqual(composed.width, 100, "选桌面：画布 = 整屏宽 100px")
        tb.expectEqual(composed.height, 100, "选桌面：画布 = 整屏高 100px")
        tb.expect(mwIsRed(mwPixel(composed, col: 5, row: 5)), "红窗平铺在左上")
        tb.expect(mwIsBlue(mwPixel(composed, col: 45, row: 5)), "蓝窗紧接红窗右侧")
        tb.expect(mwIsGreen(mwPixel(composed, col: 5, row: 60)), "窗口下方露出壁纸底板（绿）")
        tb.expect(mwIsGreen(mwPixel(composed, col: 90, row: 90)), "右侧空白处是壁纸")
    } else {
        tb.expect(false, "桌面底板：应该拼出图")
    }

    // 屏外窗口：完整窗口抓图整张保留（不再裁掉左侧屏外部分）
    let wideTarget = mwTarget(13, full: CGRect(x: -100, y: 500, width: 400, height: 300),
                              frame: CGRect(x: 0, y: 500, width: 300, height: 300))
    let wideSelection = MultiWindowSelection(screenFrame: screen, windows: [wideTarget])
    let wideBase = mwSolidImage(width: 400, height: 300, red: 0, green: 0, blue: 255)
    let wideCtx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    wideCtx.draw(wideBase, in: CGRect(x: 0, y: 0, width: 400, height: 300))
    wideCtx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    wideCtx.fill(CGRect(x: 0, y: 0, width: 100, height: 300))
    let wideImage = wideCtx.makeImage()!
    if let plan = MultiWindowCompose.plan(selection: wideSelection, scale: 1),
       let composed = MultiWindowCompose.compose(plan: plan, windowImages: [13: wideImage], background: nil) {
        tb.expectEqual(composed.width, 400, "屏外窗口：画布 = 完整窗口 400 点")
        tb.expectEqual(composed.height, 300, "屏外窗口：画布高 300 点")
        tb.expect(mwIsRed(mwPixel(composed, col: 5, row: 150)), "屏外部分（左侧红条）也保留")
        tb.expect(mwIsBlue(mwPixel(composed, col: 200, row: 150)), "其余部分原样")
    } else {
        tb.expect(false, "屏外窗口：应该拼出图")
    }

    // 缺窗口抓图：该格留空，不崩
    if let plan = smallPlan,
       let composed = MultiWindowCompose.compose(plan: plan, windowImages: [12: redImage], background: nil) {
        tb.expect(mwIsRed(mwPixel(composed, col: 5, row: 5)), "缺抓图的窗口不影响其它窗口")
        tb.expect(mwIsClear(mwPixel(composed, col: 45, row: 5)), "缺抓图的窗口格子留空（透明）")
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

    // 按遮罩出图的等值参照：同一裁剪 / 裁切几何用旧堆上 CGContext 画一遍，逐字节比较
    if let masked = MultiWindowCompose.maskedImage(selection: smallSelection, croppedCanvas: greenCanvas),
       let canvasRect = smallSelection.canvasRect,
       let reference = CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        let scaleX = 60 / canvasRect.width
        let scaleY = 60 / canvasRect.height
        reference.clear(CGRect(x: 0, y: 0, width: 60, height: 60))
        let clipPath = CGMutablePath()
        for target in smallSelection.windows {
            let frame = target.frame
            let left = ((frame.minX - canvasRect.minX) * scaleX).rounded()
            let right = ((frame.maxX - canvasRect.minX) * scaleX).rounded()
            let top = ((canvasRect.maxY - frame.maxY) * scaleY).rounded()
            let bottom = ((canvasRect.maxY - frame.minY) * scaleY).rounded()
            clipPath.addRect(CGRect(x: left, y: 60 - bottom,
                                    width: max(1, right - left), height: max(1, bottom - top)))
        }
        reference.addPath(clipPath)
        reference.clip()
        reference.draw(greenCanvas, in: CGRect(x: 0, y: 0, width: 60, height: 60))
        if let referenceImage = reference.makeImage() {
            tb.expectEqual(mwNormalizedRGBA(masked), mwNormalizedRGBA(referenceImage),
                           "maskedImage 输出与旧堆上 context 逐字节一致")
        } else {
            tb.expect(false, "maskedImage 参照图应能导出")
        }
    } else {
        tb.expect(false, "maskedImage 参照对比应成功")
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

    // ============================================================
    // MARK: - 独立截图画布坐标换算（可编辑文档：标注归属窗口 + 平铺画布点映射）
    // ============================================================

    var mwDocSelection = MultiWindowSelection(screenFrame: screen)
    mwDocSelection.toggle(windowID: 1, candidates: candidates)
    mwDocSelection.toggle(windowID: 2, candidates: candidates)
    if let docPlan = MultiWindowCompose.plan(selection: mwDocSelection, scale: 2) {
        tb.expectEqual(MultiWindowCompose.canvasPointSize(of: docPlan), CGSize(width: 900, height: 350),
                       "平铺画布点尺寸 = 1800×700 像素 ÷ 2")
        // 视图坐标：screen 原点 (0,0)，窗口 fullFrame 即视图坐标
        let fullA = frontA.fullFrame
        let fullB = backB.fullFrame
        let tfA = MultiWindowCompose.viewToCanvasTransform(plan: docPlan, windowID: 1, fullViewRect: fullA)
        let tfB = MultiWindowCompose.viewToCanvasTransform(plan: docPlan, windowID: 2, fullViewRect: fullB)
        tb.expect(tfA != nil && tfB != nil, "两个窗口都有视图 → 画布变换")
        if let tfA, let tfB {
            tb.expectEqual(CGPoint(x: 100, y: 600).applying(tfA), CGPoint(x: 0, y: 50),
                           "窗口 A 左下 → 画布左列底 (0,50)")
            tb.expectEqual(CGPoint(x: 500, y: 900).applying(tfA), CGPoint(x: 400, y: 350),
                           "窗口 A 右上 → 画布左列顶 (400,350)")
            tb.expectEqual(CGPoint(x: 600, y: 200).applying(tfB), CGPoint(x: 400, y: 0),
                           "窗口 B 左下 → 画布右列底 (400,0)")
            tb.expectEqual(CGPoint(x: 1100, y: 550).applying(tfB), CGPoint(x: 900, y: 350),
                           "窗口 B 右上 → 画布右列顶 (900,350)")
            let mappings = [
                MultiWindowCompose.WindowMapping(viewRect: fullA, transform: tfA),
                MultiWindowCompose.WindowMapping(viewRect: fullB, transform: tfB)
            ]
            let annotA = Annotation(shape: .rectangle(CGRect(x: 200, y: 700, width: 50, height: 40)),
                                    color: .red, lineWidth: 4)
            let annotB = Annotation(shape: .rectangle(CGRect(x: 700, y: 300, width: 40, height: 30)),
                                    color: .blue, lineWidth: 5)
            let annotStep = Annotation(shape: .step(center: CGPoint(x: 300, y: 650), number: 1),
                                       color: .red, lineWidth: 20)
            let annotArrow = Annotation(shape: .arrow(from: CGPoint(x: 200, y: 700),
                                                      to: CGPoint(x: 250, y: 720)),
                                        color: .green, lineWidth: 3)
            let annotOutside = Annotation(shape: .rectangle(CGRect(x: 520, y: 100, width: 20, height: 20)),
                                          color: .red, lineWidth: 4)
            let mapped = MultiWindowCompose.canvasAnnotations(
                [annotA, annotB, annotStep, annotArrow, annotOutside], windows: mappings
            )
            tb.expectEqual(mapped.count, 4, "窗口外标注被丢弃（原逐窗烧录也不会出现在窗口图上）")
            tb.expectEqual(mapped.first?.shape, .rectangle(CGRect(x: 100, y: 150, width: 50, height: 40)),
                           "窗口 A 标注映射到左列画布坐标")
            tb.expectEqual(mapped.first?.id, annotA.id, "窗口 A 标注保留 id")
            tb.expectEqual(mapped.first?.lineWidth, 4, "窗口 A 标注线宽不变")
            tb.expectEqual(mapped.dropFirst().first?.shape,
                           .rectangle(CGRect(x: 500, y: 100, width: 40, height: 30)),
                           "窗口 B 标注映射到右列画布坐标")
            tb.expectEqual(mapped.dropFirst(2).first?.shape,
                           .step(center: CGPoint(x: 200, y: 100), number: 1),
                           "窗口 A 序号映射到画布坐标、序号不变")
            tb.expectEqual(mapped.dropFirst(2).first?.lineWidth, 20, "序号线宽（直径）不变")
            tb.expectEqual(mapped.last?.shape,
                           .arrow(from: CGPoint(x: 100, y: 150), to: CGPoint(x: 150, y: 170)),
                           "窗口 A 箭头两端一起映射")
            tb.expectEqual(MultiWindowCompose.canvasAnnotations([annotA], windows: []).count, 0,
                           "没有窗口映射 → 标注为空")
        } else {
            tb.expect(false, "读取窗口变换失败")
        }
        tb.expect(MultiWindowCompose.viewToCanvasTransform(plan: docPlan, windowID: 99, fullViewRect: fullA) == nil,
                  "未知窗口号 → 变换 nil")
        tb.expect(MultiWindowCompose.viewToCanvasTransform(
            plan: docPlan, windowID: 1, fullViewRect: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil,
                  "零宽视图矩形 → 变换 nil")
    } else {
        tb.expect(false, "多窗口平铺方案生成失败")
    }

    if tb.failures == 0 {
        print("✅ MultiWindowCapture \(tb.checks) 项断言全部通过")
    } else {
        print("❌ MultiWindowCapture \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
