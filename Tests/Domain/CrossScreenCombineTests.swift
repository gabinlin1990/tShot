import CoreGraphics
import Foundation

private let tb = TestBed("CrossScreenCombineTests.swift")

// 跨屏截图（两块屏各一个选区）拼接几何 / 拼图 / 偏好单测

private func xscImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255,
                             blue: CGFloat(blue) / 255, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func xscPixel(_ image: CGImage, col: Int, row: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let offset = row * image.bytesPerRow + col * 4
    guard offset + 3 < data.count else { return (-1, -1, -1, -1) }
    return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]), Int(data[offset + 3]))
}

private func xscIsRed(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.r > 200 && p.g < 60 && p.b < 60 && p.a > 200 }
private func xscIsBlue(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.b > 200 && p.r < 60 && p.g < 60 && p.a > 200 }
private func xscIsClear(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Bool { p.a == 0 }

/// 画进统一 RGBA8（显式 bytesPerRow = width*4）逐字节取像素：跨布局 / 行对齐比较输出
private func xscNormalizedRGBA(_ image: CGImage) -> [UInt8] {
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

func runCrossScreenCombineTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let leftScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let rightScreen = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    let topScreen = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
    let bottomScreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    // ============================================================
    // MARK: - 1) 水平并排：按屏幕位置（默认）vs 按选择顺序
    // ============================================================

    // images[0] = 右屏蓝块，images[1] = 左屏红块；pieces 故意乱序传入
    let rightPiece = CrossScreenCombine.Piece(
        imageIndex: 0, pointSize: CGSize(width: 150, height: 120),
        pixelSize: CGSize(width: 300, height: 240), screenFrame: rightScreen, selectionOrder: 0)
    let leftPiece = CrossScreenCombine.Piece(
        imageIndex: 1, pointSize: CGSize(width: 200, height: 100),
        pixelSize: CGSize(width: 400, height: 200), screenFrame: leftScreen, selectionOrder: 1)

    let byPosition = CrossScreenCombine.plan(pieces: [rightPiece, leftPiece], order: .screenPosition)
    tb.expect(byPosition != nil, "水平按屏幕位置：有方案")
    tb.expectEqual(byPosition?.canvasSize, CGSize(width: 700, height: 240), "画布 700×240（顶对齐取最大高）")
    tb.expectEqual(byPosition?.scale, 2, "像素比 2")
    tb.expectEqual(byPosition?.placed.count, 2, "两块")
    tb.expectEqual(byPosition?.placed.first?.imageIndex, 1, "按屏幕位置：左屏在前")
    tb.expectEqual(byPosition?.placed.first?.placement, CGRect(x: 0, y: 0, width: 400, height: 200),
                   "左屏块贴左、顶对齐")
    tb.expectEqual(byPosition?.placed.last?.imageIndex, 0, "右屏在后")
    tb.expectEqual(byPosition?.placed.last?.placement, CGRect(x: 400, y: 0, width: 300, height: 240),
                   "右屏块紧接左屏块右侧、顶对齐")

    let bySelection = CrossScreenCombine.plan(pieces: [rightPiece, leftPiece], order: .selectionOrder)
    tb.expectEqual(bySelection?.canvasSize, CGSize(width: 700, height: 240), "按选择顺序：画布尺寸不变")
    tb.expectEqual(bySelection?.placed.first?.imageIndex, 0, "按选择顺序：先选的右屏在前")
    tb.expectEqual(bySelection?.placed.first?.placement, CGRect(x: 0, y: 0, width: 300, height: 240),
                   "先选块贴左")
    tb.expectEqual(bySelection?.placed.last?.imageIndex, 1, "后选的左屏在后")
    tb.expectEqual(bySelection?.placed.last?.placement, CGRect(x: 300, y: 0, width: 400, height: 200),
                   "后选块紧接右侧")

    // ============================================================
    // MARK: - 2) 垂直上下：按屏幕位置（上 → 下，左对齐）
    // ============================================================

    let topPiece = CrossScreenCombine.Piece(
        imageIndex: 0, pointSize: CGSize(width: 300, height: 100),
        pixelSize: CGSize(width: 600, height: 200), screenFrame: topScreen, selectionOrder: 1)
    let bottomPiece = CrossScreenCombine.Piece(
        imageIndex: 1, pointSize: CGSize(width: 200, height: 150),
        pixelSize: CGSize(width: 400, height: 300), screenFrame: bottomScreen, selectionOrder: 0)
    let vertical = CrossScreenCombine.plan(pieces: [bottomPiece, topPiece], order: .screenPosition)
    tb.expectEqual(vertical?.canvasSize, CGSize(width: 600, height: 500), "上下拼画布 600×500（最大宽 × 高之和）")
    tb.expectEqual(vertical?.placed.first?.imageIndex, 0, "按屏幕位置：上面的屏在前")
    tb.expectEqual(vertical?.placed.first?.placement, CGRect(x: 0, y: 0, width: 600, height: 200),
                   "上屏块贴顶、左对齐")
    tb.expectEqual(vertical?.placed.last?.imageIndex, 1, "下屏在后")
    tb.expectEqual(vertical?.placed.last?.placement, CGRect(x: 0, y: 200, width: 400, height: 300),
                   "下屏块紧接其下、左对齐")
    let verticalBySelection = CrossScreenCombine.plan(pieces: [bottomPiece, topPiece], order: .selectionOrder)
    tb.expectEqual(verticalBySelection?.placed.first?.imageIndex, 1, "按选择顺序：先选的下屏在前")
    tb.expectEqual(verticalBySelection?.placed.first?.placement, CGRect(x: 0, y: 0, width: 400, height: 300),
                   "先选块贴顶")

    // ============================================================
    // MARK: - 3) 1x + 2x 混合：按最大像素比归一（1x 块放大）
    // ============================================================

    let screen1x = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let screen2x = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    let piece1x = CrossScreenCombine.Piece(
        imageIndex: 0, pointSize: CGSize(width: 100, height: 50),
        pixelSize: CGSize(width: 100, height: 50), screenFrame: screen1x, selectionOrder: 0)
    let piece2x = CrossScreenCombine.Piece(
        imageIndex: 1, pointSize: CGSize(width: 100, height: 50),
        pixelSize: CGSize(width: 200, height: 100), screenFrame: screen2x, selectionOrder: 1)
    let mixed = CrossScreenCombine.plan(pieces: [piece1x, piece2x], order: .screenPosition)
    tb.expectEqual(mixed?.scale, 2, "混合像素比：取最大 2")
    tb.expectEqual(mixed?.canvasSize, CGSize(width: 400, height: 100), "1x 块放大到 2x 尺寸后并排 400×100")
    tb.expectEqual(mixed?.placed.first?.targetPixelSize, CGSize(width: 200, height: 100), "1x 块目标 200×100")
    tb.expectEqual(mixed?.placed.last?.targetPixelSize, CGSize(width: 200, height: 100), "2x 块目标 200×100")

    // ============================================================
    // MARK: - 4) compose：真拼图、读像素（横/竖、顶/左对齐、角落透明、y 不颠倒）
    // ============================================================

    let red = xscImage(width: 400, height: 200, red: 255, green: 0, blue: 0)
    let blue = xscImage(width: 300, height: 240, red: 0, green: 0, blue: 255)
    if let plan = byPosition, let composed = CrossScreenCombine.compose(plan: plan, images: [blue, red]) {
        tb.expectEqual(composed.width, 700, "水平拼图画布宽 700px")
        tb.expectEqual(composed.height, 240, "水平拼图画布高 240px")
        tb.expect(xscIsRed(xscPixel(composed, col: 5, row: 5)), "左上角是左屏红块（没上下颠倒）")
        tb.expect(xscIsRed(xscPixel(composed, col: 395, row: 195)), "左屏红块右下角仍红")
        tb.expect(xscIsBlue(xscPixel(composed, col: 405, row: 5)), "右屏蓝块紧接右侧、顶对齐")
        tb.expect(xscIsBlue(xscPixel(composed, col: 695, row: 235)), "右屏蓝块右下角仍蓝")
        tb.expect(xscIsClear(xscPixel(composed, col: 50, row: 220)), "左屏块较矮，下方空白透明")
    } else {
        tb.expect(false, "水平拼图应成功")
    }

    // mmap 输出等值：与旧堆上 CGContext 写法逐字节一致（输出不变）
    if let plan = byPosition,
       let composed = CrossScreenCombine.compose(plan: plan, images: [blue, red]),
       let reference = CGContext(data: nil, width: 700, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        let sourceImages = [blue, red]
        reference.interpolationQuality = .high
        reference.clear(CGRect(x: 0, y: 0, width: 700, height: 240))
        for item in plan.placed {
            guard sourceImages.indices.contains(item.imageIndex) else { continue }
            reference.draw(sourceImages[item.imageIndex],
                           in: CGRect(x: item.placement.minX, y: 240 - item.placement.maxY,
                                      width: item.placement.width, height: item.placement.height))
        }
        if let referenceImage = reference.makeImage() {
            tb.expectEqual(xscNormalizedRGBA(composed), xscNormalizedRGBA(referenceImage),
                           "CrossScreenCombine.compose 输出与旧堆上 context 逐字节一致")
        } else {
            tb.expect(false, "参照拼图应能导出")
        }
    } else {
        tb.expect(false, "CrossScreenCombine.compose 参照对比应成功")
    }

    let redTop = xscImage(width: 600, height: 200, red: 255, green: 0, blue: 0)
    let blueBottom = xscImage(width: 400, height: 300, red: 0, green: 0, blue: 255)
    if let plan = vertical, let composed = CrossScreenCombine.compose(plan: plan, images: [redTop, blueBottom]) {
        tb.expectEqual(composed.width, 600, "垂直拼图画布宽 600px")
        tb.expectEqual(composed.height, 500, "垂直拼图画布高 500px")
        tb.expect(xscIsRed(xscPixel(composed, col: 5, row: 5)), "左上角是上屏红块")
        tb.expect(xscIsRed(xscPixel(composed, col: 595, row: 195)), "上屏红块右下角仍红")
        tb.expect(xscIsBlue(xscPixel(composed, col: 5, row: 205)), "上屏下方紧接下屏蓝块、左对齐")
        tb.expect(xscIsBlue(xscPixel(composed, col: 395, row: 495)), "下屏蓝块右下角仍蓝")
        tb.expect(xscIsClear(xscPixel(composed, col: 500, row: 300)), "下屏块较窄，右侧空白透明")
    } else {
        tb.expect(false, "垂直拼图应成功")
    }

    // 无效输入
    tb.expectEqual(CrossScreenCombine.plan(pieces: [], order: .screenPosition), nil, "空输入 → nil")
    let zeroPiece = CrossScreenCombine.Piece(imageIndex: 0, pointSize: .zero, pixelSize: .zero,
                                             screenFrame: leftScreen, selectionOrder: 0)
    tb.expectEqual(CrossScreenCombine.plan(pieces: [zeroPiece], order: .screenPosition), nil, "零尺寸 → nil")

    // ============================================================
    // MARK: - 5) 偏好：默认值 / 往返 / 老快照缺字段 / 未知枚举回退
    // ============================================================

    let suiteName = "tShot.tests.crossScreenCombine"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let store = OutputPreferencesStore.self

    let initial = store.load(defaults: defaults)
    tb.expectEqual(initial.crossScreenCaptureEnabled, false, "跨屏截图默认关")
    tb.expectEqual(initial.crossScreenOutputMode, .combined, "默认拼成一张图")
    tb.expectEqual(initial.crossScreenOrderMode, .screenPosition, "默认按屏幕位置")

    var prefs = OutputPreferences.default
    prefs.crossScreenCaptureEnabled = true
    prefs.crossScreenOutputMode = .separate
    prefs.crossScreenOrderMode = .selectionOrder
    store.save(prefs, defaults: defaults)
    tb.expectEqual(store.load(defaults: defaults), prefs, "跨屏偏好往返一致")

    // 老快照（没有跨屏字段）→ 默认关 / 拼成一张 / 按屏幕位置
    let legacy = Data(#"{"version":1,"confirmAction":"pin","autoSaveEnabled":true}"#.utf8)
    defaults.set(legacy, forKey: store.defaultPersistenceKey)
    let legacyLoaded = store.load(defaults: defaults)
    tb.expectEqual(legacyLoaded.confirmAction, .pin, "老快照原有字段照常生效")
    tb.expectEqual(legacyLoaded.crossScreenCaptureEnabled, false, "老快照缺字段 → 跨屏关")
    tb.expectEqual(legacyLoaded.crossScreenOutputMode, .combined, "老快照缺字段 → 拼成一张")
    tb.expectEqual(legacyLoaded.crossScreenOrderMode, .screenPosition, "老快照缺字段 → 按屏幕位置")

    // 未知枚举值 → 回退默认
    let unknownEnums = Data(#"{"version":1,"confirmAction":"copy","autoSaveEnabled":false,"crossScreenCaptureEnabled":true,"crossScreenOutputMode":"grid","crossScreenOrderMode":"random"}"#.utf8)
    defaults.set(unknownEnums, forKey: store.defaultPersistenceKey)
    let unknownLoaded = store.load(defaults: defaults)
    tb.expectEqual(unknownLoaded.crossScreenCaptureEnabled, true, "合法布尔保留")
    tb.expectEqual(unknownLoaded.crossScreenOutputMode, .combined, "未知输出方式 → 拼成一张")
    tb.expectEqual(unknownLoaded.crossScreenOrderMode, .screenPosition, "未知顺序 → 按屏幕位置")

    // 跨屏双选区记录：第二块往返 / 单屏不覆盖 / 第二块非法只记第一块
    let lastSuite = "tShot.tests.crossScreenLastSelection"
    let lastDefaults = UserDefaults(suiteName: lastSuite)!
    lastDefaults.removePersistentDomain(forName: lastSuite)
    let primaryRect = CGRect(x: 10, y: 20, width: 300, height: 200)
    let secondaryRect = CGRect(x: 2000, y: 50, width: 400, height: 150)
    LastCaptureSelectionStore.save(displayID: 1, rect: primaryRect,
                                   secondaryDisplayID: 2, secondaryRect: secondaryRect,
                                   defaults: lastDefaults)
    let dual = LastCaptureSelectionStore.load(defaults: lastDefaults)
    tb.expectEqual(dual?.displayID, 1, "双选区：主屏号")
    tb.expectEqual(dual?.rect, primaryRect, "双选区：主选区往返")
    tb.expectEqual(dual?.secondaryDisplayID, 2, "双选区：第二屏号")
    tb.expectEqual(dual?.secondaryRect, secondaryRect, "双选区：第二选区往返")
    // 单屏保存会清掉旧的第二块
    LastCaptureSelectionStore.save(displayID: 1, rect: primaryRect, defaults: lastDefaults)
    let single = LastCaptureSelectionStore.load(defaults: lastDefaults)
    tb.expectEqual(single?.secondaryDisplayID, nil, "单屏保存清掉旧的第二屏号")
    tb.expectEqual(single?.secondaryRect, nil, "单屏保存清掉旧的第二选区")
    // 第二块非法 → 只记第一块
    LastCaptureSelectionStore.save(displayID: 1, rect: primaryRect,
                                   secondaryDisplayID: 2,
                                   secondaryRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                   defaults: lastDefaults)
    let partial = LastCaptureSelectionStore.load(defaults: lastDefaults)
    tb.expectEqual(partial?.rect, primaryRect, "第二块非法：主选区仍保存")
    tb.expectEqual(partial?.secondaryRect, nil, "第二块非法：丢弃第二选区")
    // 老快照没有第二块字段 → 单屏记录
    let oldRecord = Data(#"{"version":1,"displayID":7,"x":1,"y":2,"width":40,"height":50}"#.utf8)
    lastDefaults.set(oldRecord, forKey: LastCaptureSelectionStore.persistenceKey)
    let oldLoaded = LastCaptureSelectionStore.load(defaults: lastDefaults)
    tb.expectEqual(oldLoaded?.displayID, 7, "老记录主屏号")
    tb.expectEqual(oldLoaded?.secondaryRect, nil, "老记录没有第二选区")
    lastDefaults.removePersistentDomain(forName: lastSuite)

    // 标题中英互不相同
    tb.expectEqual(CrossScreenOutputMode.allCases.count, 2, "两种输出方式")
    tb.expectEqual(Set(CrossScreenOutputMode.allCases.map(\.title)).count, 2, "输出方式标题互不相同")
    tb.expectEqual(CrossScreenOrderMode.allCases.count, 2, "两种拼接顺序")
    tb.expectEqual(Set(CrossScreenOrderMode.allCases.map(\.title)).count, 2, "拼接顺序标题互不相同")

    defaults.removePersistentDomain(forName: suiteName)

    if tb.failures == 0 {
        print("✅ CrossScreenCombine \(tb.checks) 项断言全部通过")
    } else {
        print("❌ CrossScreenCombine \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
