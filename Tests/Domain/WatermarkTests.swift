import Cocoa

private let tb = TestBed("WatermarkTests.swift")

// 水印（按图独立）：模型 / 纯布局算法 / 渲染 / 水印库 + 图片资产

// MARK: - 像素辅助（与 AnnotationPainterTests 同一口径）

/// 生成一张纯色位图
private func wmMakeImage(width: Int, height: Int, color: CGColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                         draw: (CGContext) -> Void = { _ in }) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(color)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(ctx)
    return ctx.makeImage()!
}

/// 把 CGImage 重新画进自己的缓冲区再取像素（CGImage 不保证是 RGBA 布局）
private func wmPixels(of image: CGImage) -> [UInt8] {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    data.withUnsafeMutableBytes { raw in
        let ctx = CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return data
}

/// 取像素（y 从下往上，与 CGContext 用户坐标一致）
private func wmPixel(_ data: [UInt8], width: Int, height: Int, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    let row = height - 1 - y
    let index = (row * width + x) * 4
    return (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]))
}

/// 两张图有多少个像素不同
private func wmDiffCount(_ a: [UInt8], _ b: [UInt8]) -> Int {
    guard a.count == b.count, a.count % 4 == 0 else { return -1 }
    var count = 0
    for index in stride(from: 0, to: a.count, by: 4) {
        if a[index] != b[index] || a[index + 1] != b[index + 1] || a[index + 2] != b[index + 2] {
            count += 1
        }
    }
    return count
}

/// 固定时间：2024-03-05 09:07 UTC
private let wmFixedDate = Date(timeIntervalSince1970: 1_709_629_620)

private func wmTextWatermark(text: String = "ACME") -> Watermark {
    var watermark = Watermark.default
    watermark.text = text
    watermark.opacity = 0.5
    return watermark
}

/// 平铺铺满性检查：画布上任意一点都落在某一项「旋转后外接矩形」里
private func wmIsCovered(canvas: CGRect, centers: [CGPoint], itemSize: CGSize,
                         angle: CGFloat, point: CGPoint) -> Bool {
    let half = WatermarkLayout.rotatedHalfExtents(itemSize: itemSize, angleDegrees: angle)
    return centers.contains { center in
        abs(point.x - center.x) <= half.width + 0.001 && abs(point.y - center.y) <= half.height + 0.001
    }
}

func runWatermarkTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 默认配置 / 夹取
    // ============================================================

    let fallback = Watermark.default
    tb.expectEqual(fallback.kind, .text, "默认是文字水印")
    tb.expectClose(fallback.opacity, 0.12, "默认透明度 0.12")
    tb.expectClose(fallback.angle, -30, "默认角度 -30°")
    tb.expectClose(fallback.sizePercent, 4, "默认字号 = 短边 4%")
    tb.expectEqual(fallback.stroke, true, "默认开描边")
    tb.expectEqual(fallback.color.usingColorSpace(.sRGB)?.redComponent, 1, "默认白色")
    tb.expect(fallback.placement.isTile, "默认平铺")
    tb.expect(fallback.hasContent, "默认文字非空")
    tb.expectEqual(Watermark.defaultImage.kind, .image, "图片水印默认类型")
    tb.expectClose(Watermark.defaultImage.sizePercent, 20, "图片水印默认宽度 = 短边 20%")
    tb.expect(!Watermark.defaultImage.hasContent, "图片水印没选图时没有可画内容")

    tb.expectClose(Watermark.clampedOpacity(0.01), 0.05, "透明度下限 0.05")
    tb.expectClose(Watermark.clampedOpacity(0.9), 0.5, "透明度上限 0.5")
    tb.expectClose(Watermark.clampedOpacity(.nan), 0.12, "NaN 透明度回退默认")
    tb.expectClose(Watermark.clampedOpacity(-.infinity), 0.12, "无穷透明度回退默认")
    tb.expectClose(Watermark.clampedAngle(-500), -90, "角度下限 -90")
    tb.expectClose(Watermark.clampedAngle(500), 90, "角度上限 90")
    tb.expectClose(Watermark.clampedAngle(.nan), -30, "NaN 角度回退默认")
    tb.expectClose(Watermark.clampedSizePercent(100, kind: .text), 20, "字号上限 20%")
    tb.expectClose(Watermark.clampedSizePercent(0, kind: .text), 1, "字号下限 1%")
    tb.expectClose(Watermark.clampedSizePercent(1, kind: .image), 2, "图片宽度下限 2%")
    tb.expectClose(Watermark.clampedSizePercent(500, kind: .image), 80, "图片宽度上限 80%")
    tb.expectClose(Watermark.clampedSizePercent(.nan, kind: .image), 20, "NaN 图片宽度回退默认")
    tb.expectClose(Watermark.clampedSpacing(-5), 0, "间距下限 0")
    tb.expectClose(Watermark.clampedSpacing(500), 100, "间距上限 100")
    tb.expectClose(Watermark.clampedOffset(-500), -50, "偏移下限 -50")
    tb.expectClose(Watermark.clampedOffset(500), 50, "偏移上限 50")
    tb.expectClose(Watermark.clampedOffset(.nan), 0, "NaN 偏移回退 0")

    let clampedInit = Watermark(sizePercent: 99, opacity: 5, angle: -500)
    tb.expectClose(clampedInit.opacity, 0.5, "init 夹 opacity")
    tb.expectClose(clampedInit.angle, -90, "init 夹 angle")
    tb.expectClose(clampedInit.sizePercent, 20, "init 夹 sizePercent")

    tb.expectEqual(Watermark.opacityPercent(0.12), 12, "透明度 → 百分比")
    tb.expectEqual(Watermark.opacityPercent(9), 50, "透明度百分比夹取")

    // 描边色自动反色：亮字配深描边、暗字配浅描边
    let lightStroke = Watermark.strokeColor(for: .white).usingColorSpace(.sRGB)
    let darkStroke = Watermark.strokeColor(for: .black).usingColorSpace(.sRGB)
    tb.expect((lightStroke?.redComponent ?? 1) < 0.2, "白字 → 深描边")
    tb.expect((darkStroke?.redComponent ?? 0) > 0.8, "黑字 → 浅描边")

    // ============================================================
    // MARK: - 2) 占位符替换（固定时间）
    // ============================================================

    let utc = TimeZone(secondsFromGMT: 0)!
    tb.expectEqual(WatermarkLayout.resolvedText("© {date}", now: wmFixedDate, timeZone: utc),
                   "© 2024-03-05", "{date} → yyyy-MM-dd")
    tb.expectEqual(WatermarkLayout.resolvedText("{date} {time}", now: wmFixedDate, timeZone: utc),
                   "2024-03-05 09:07", "{date} {time} 同时替换")
    tb.expectEqual(WatermarkLayout.resolvedText("仅限内部使用", now: wmFixedDate, timeZone: utc),
                   "仅限内部使用", "没有占位符原样返回")
    tb.expectEqual(WatermarkLayout.resolvedText("{foo} {date}", now: wmFixedDate, timeZone: utc),
                   "{foo} 2024-03-05", "不认识的占位符原样保留")
    let tokyo = TimeZone(secondsFromGMT: 9 * 3600)!
    tb.expectEqual(WatermarkLayout.resolvedText("{time}", now: wmFixedDate, timeZone: tokyo),
                   "18:07", "占位符按注入时区算")
    tb.expectEqual(WatermarkLayout.singleLine("a\nb\r\nc"), "a b c", "换行折成空格（水印只画单行）")

    // ============================================================
    // MARK: - 3) Codable：往返 + 损坏数据回退默认
    // ============================================================

    var coded = Watermark.default
    coded.text = "机密 {date}"
    coded.fontFamily = "PingFang SC"
    coded.sizePercent = 7.5
    coded.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
    coded.stroke = false
    coded.opacity = 0.3
    coded.angle = 45
    coded.placement = .single(anchor: .topRight, offsetX: 8, offsetY: -4)
    if let data = try? JSONEncoder().encode(coded),
       let decoded = try? JSONDecoder().decode(Watermark.self, from: data) {
        tb.expectEqual(decoded, coded, "水印 JSON 往返相等")
        tb.expectEqual(decoded.placement, .single(anchor: .topRight, offsetX: 8, offsetY: -4), "单条布局往返")
    } else {
        tb.expect(false, "水印 JSON 编码 / 解码失败")
    }

    var tiled = Watermark.default
    tiled.placement = .tile(horizontalSpacing: 12, verticalSpacing: 20, staggered: true)
    if let data = try? JSONEncoder().encode(tiled),
       let decoded = try? JSONDecoder().decode(Watermark.self, from: data) {
        tb.expectEqual(decoded.placement, .tile(horizontalSpacing: 12, verticalSpacing: 20, staggered: true),
                       "平铺布局往返（含交错）")
    } else {
        tb.expect(false, "平铺布局 JSON 往返失败")
    }

    tb.expectEqual((try? JSONDecoder().decode(Watermark.self, from: Data("{}".utf8)))?.text,
                   Watermark.defaultText, "空 JSON → 全默认（不抛错）")
    let garbage = Data(#"{"kind":"nope","text":123,"opacity":"x","angle":[],"placement":{"mode":"weird"}}"#.utf8)
    if let decoded = try? JSONDecoder().decode(Watermark.self, from: garbage) {
        tb.expectEqual(decoded.kind, .text, "损坏 kind → 默认文字")
        tb.expectClose(decoded.opacity, 0.12, "损坏 opacity → 默认 0.12")
        tb.expectClose(decoded.angle, -30, "损坏 angle → 默认 -30")
        tb.expect(decoded.placement.isTile, "损坏 placement → 默认平铺")
    } else {
        tb.expect(false, "损坏水印 JSON 应回退默认值而不是抛错")
    }
    let extreme = Data(#"{"opacity":9,"angle":900,"sizePercent":999}"#.utf8)
    if let decoded = try? JSONDecoder().decode(Watermark.self, from: extreme) {
        tb.expectClose(decoded.opacity, 0.5, "越界 opacity 夹到 0.5")
        tb.expectClose(decoded.angle, 90, "越界 angle 夹到 90")
        tb.expectClose(decoded.sizePercent, 20, "越界 sizePercent 夹到 20")
    } else {
        tb.expect(false, "越界水印 JSON 应夹取而不是抛错")
    }

    // 文档集成：老文档缺 watermark 字段 → 解码为 nil
    let legacyDoc = """
    {"version":1,"sourceFileName":"abc.png","sourcePixelWidth":200,"sourcePixelHeight":100,
     "canvasWidth":100,"canvasHeight":50,"selection":[[0,0],[100,50]],"annotations":[],
     "transform":{"rotation":0,"flipHorizontal":false,"flipVertical":false}}
    """
    if let doc = CaptureDocument.decode(from: Data(legacyDoc.utf8)) {
        tb.expect(doc.watermark == nil, "老文档缺 watermark → nil（兼容存量）")
    } else {
        tb.expect(false, "老文档（没有 watermark 字段）应仍能解码")
    }
    var docWithWatermark = CaptureDocument(sourceFileName: "abc.png", sourcePixelWidth: 200, sourcePixelHeight: 100,
                                           canvasSize: CGSize(width: 100, height: 50),
                                           selection: CGRect(x: 0, y: 0, width: 100, height: 50),
                                           annotations: [], transform: .identity, watermark: coded)
    tb.expectEqual(docWithWatermark.watermark, coded, "文档带水印")
    if let encoded = CaptureDocument.encode(docWithWatermark),
       let decoded = CaptureDocument.decode(from: encoded) {
        tb.expectEqual(decoded.watermark, coded, "文档水印 JSON 往返")
    } else {
        tb.expect(false, "带水印的文档编码 / 解码失败")
    }
    docWithWatermark.watermark = nil
    var draft = CaptureDocumentDraft(canvasSize: CGSize(width: 100, height: 50),
                                     selection: CGRect(x: 0, y: 0, width: 100, height: 50),
                                     annotations: [], transform: .identity)
    tb.expect(draft.isPristineFullCanvas, "全画布无标注无水印 → 干净草稿")
    draft.watermark = coded
    tb.expect(!draft.isPristineFullCanvas, "有水印 → 不再是干净草稿（源图不能引用成品）")

    // 撤销 / 重做快照：水印属于文档内容
    var plainDoc = AnnotationDocument(selection: CGRect(x: 0, y: 0, width: 100, height: 100), annotations: [])
    tb.expect(plainDoc.watermark == nil, "新文档默认没有水印")
    var history = HistoryStack<AnnotationDocument>()
    let beforeWatermark = plainDoc
    plainDoc.watermark = coded
    history.commit(before: beforeWatermark, after: plainDoc)
    tb.expectEqual(history.undo(current: plainDoc)?.watermark, nil, "撤销 → 水印回到没有")
    tb.expectEqual(history.redo(current: beforeWatermark)?.watermark, coded, "重做 → 水印回来")

    // ============================================================
    // MARK: - 4) 尺寸（短边百分比）
    // ============================================================

    tb.expectClose(WatermarkLayout.shortSide(canvasSize: CGSize(width: 400, height: 300)), 300, "短边取较小者")
    tb.expectClose(WatermarkLayout.fontSize(for: fallback, canvasSize: CGSize(width: 400, height: 300)),
                   12, "字号 = 短边 300 × 4%")
    let measured = WatermarkLayout.textSize("ACME", fontFamily: "Helvetica", fontSize: 40)
    tb.expect(measured.width > 10 && measured.height > 10, "文字墨迹尺寸为正")
    tb.expectEqual(WatermarkLayout.textSize("", fontFamily: "Helvetica", fontSize: 40), .zero, "空文字尺寸为零")
    tb.expectEqual(WatermarkLayout.textSize("   ", fontFamily: "Helvetica", fontSize: 40), .zero,
                   "只有空白 → 没有墨迹（不当水印画）")

    var imageWatermark = Watermark.defaultImage
    imageWatermark.assetID = "asset-a"
    let imageSize = WatermarkLayout.itemSize(for: imageWatermark,
                                             canvasSize: CGSize(width: 500, height: 400),
                                             imagePixelSize: { _ in CGSize(width: 200, height: 100) })
    tb.expectClose(imageSize?.width ?? -1, 80, "图片宽度 = 短边 400 × 20%")
    tb.expectClose(imageSize?.height ?? -1, 40, "高度按原图宽高比")
    tb.expect(WatermarkLayout.itemSize(for: imageWatermark, canvasSize: CGSize(width: 500, height: 400),
                                       imagePixelSize: { _ in nil }) == nil, "资产缺失 → 该项不画")
    imageWatermark.assetID = ""
    tb.expect(WatermarkLayout.itemSize(for: imageWatermark, canvasSize: CGSize(width: 500, height: 400),
                                       imagePixelSize: { _ in CGSize(width: 10, height: 10) }) == nil,
              "没选图片 → 不画")
    tb.expect(WatermarkLayout.itemSize(for: Watermark.default, canvasSize: CGSize(width: 500, height: 400),
                                       now: wmFixedDate, imagePixelSize: { _ in nil }) != nil, "文字水印有尺寸")
    var emptyText = Watermark.default
    emptyText.text = ""
    tb.expect(WatermarkLayout.itemSize(for: emptyText, canvasSize: CGSize(width: 500, height: 400),
                                       now: wmFixedDate, imagePixelSize: { _ in nil }) == nil,
              "空文字 → 不画")

    // ============================================================
    // MARK: - 5) 平铺：铺满整张画布（含旋转后边缘覆盖）
    // ============================================================

    let item = CGSize(width: 60, height: 24)
    for angle in [CGFloat(0), -30, 30, 45, -90, 90] {
        for canvas in [CGRect(x: 0, y: 0, width: 400, height: 300),
                       CGRect(x: 0, y: 0, width: 300, height: 400),
                       CGRect(x: 20, y: -10, width: 640, height: 180)] {
            let centers = WatermarkLayout.tileCenters(canvas: canvas, itemSize: item,
                                                      horizontalSpacing: 0, verticalSpacing: 0,
                                                      staggered: false, angleDegrees: angle)
            tb.expect(!centers.isEmpty, "平铺至少有一项（角度 \(angle)）")
            var allCovered = true
            let stepsX = 24
            let stepsY = 16
            for ix in 0...stepsX {
                for iy in 0...stepsY {
                    let point = CGPoint(x: canvas.minX + canvas.width * CGFloat(ix) / CGFloat(stepsX),
                                        y: canvas.minY + canvas.height * CGFloat(iy) / CGFloat(stepsY))
                    if !wmIsCovered(canvas: canvas, centers: centers, itemSize: item,
                                    angle: angle, point: point) {
                        allCovered = false
                    }
                }
            }
            tb.expect(allCovered,
                      "间距 0 时按旋转后外接矩形铺满整张画布（角度 \(angle)，画布 \(canvas.size)）")
        }
    }

    // 间距 > 0：最外圈项仍越过画布边缘（边缘不留空白带），相邻项中心距 = 步长
    let spacedCenters = WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 400, height: 300),
                                                    itemSize: item, horizontalSpacing: 20, verticalSpacing: 10,
                                                    staggered: false, angleDegrees: 0)
    let halfW = item.width / 2
    let halfH = item.height / 2
    tb.expect((spacedCenters.map { $0.x }.min() ?? 0) - halfW <= 0.001, "最左一项越过画布左缘")
    tb.expect((spacedCenters.map { $0.x }.max() ?? 0) + halfW >= 400 - 0.001, "最右一项越过画布右缘")
    tb.expect((spacedCenters.map { $0.y }.min() ?? 0) - halfH <= 0.001, "最下一项越过画布下缘")
    tb.expect((spacedCenters.map { $0.y }.max() ?? 0) + halfH >= 300 - 0.001, "最上一项越过画布上缘")
    let row0 = spacedCenters.filter { abs($0.y - spacedCenters[0].y) < 0.001 }.map(\.x).sorted()
    tb.expectClose(row0[1] - row0[0], 60 + 20, "同一行相邻中心距 = 项宽 + 水平间距")
    tb.expectClose(abs(spacedCenters[0].y - spacedCenters[row0.count].y), 24 + 10, "相邻行中心距 = 项高 + 垂直间距")

    // 交错：奇数行整体右移半个水平步长，行数 / 列数不变
    let staggeredCenters = WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 400, height: 300),
                                                       itemSize: item, horizontalSpacing: 20, verticalSpacing: 10,
                                                       staggered: true, angleDegrees: 0)
    tb.expectEqual(staggeredCenters.count, spacedCenters.count, "交错不改变项数")
    let staggeredRow0 = staggeredCenters.filter { abs($0.y - spacedCenters[0].y) < 0.001 }.map(\.x).sorted()
    let staggeredRow1 = staggeredCenters
        .filter { abs($0.y - (spacedCenters[0].y + 34)) < 0.001 }.map(\.x).sorted()
    tb.expectClose(staggeredRow0[0], row0[0], "交错：第 0 行位置不变")
    tb.expectClose(staggeredRow1[0] - row0[0], 40, "交错：第 1 行右移半个水平步长（(60+20)/2）")
    let unStaggeredRow1 = spacedCenters.filter { abs($0.y - (spacedCenters[0].y + 34)) < 0.001 }.map(\.x).sorted()
    tb.expectClose(staggeredRow0[0], unStaggeredRow0(spacedCenters), "交错：偶数行与未交错一致")
    tb.expectClose(unStaggeredRow1[0], row0[0], "未交错：各行左端对齐")

    // 角度越大外接矩形越大 → 同样间距下步长变大（项数变少），不丢覆盖
    let rotated = WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 400, height: 300),
                                              itemSize: item, horizontalSpacing: 0, verticalSpacing: 0,
                                              staggered: false, angleDegrees: 90)
    let flat = WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 400, height: 300),
                                           itemSize: item, horizontalSpacing: 0, verticalSpacing: 0,
                                           staggered: false, angleDegrees: 0)
    tb.expect(rotated.count < flat.count, "旋转 90° 后外接矩形互换 → 行数变少")
    tb.expectEqual(WatermarkLayout.tileCenters(canvas: .zero, itemSize: item, horizontalSpacing: 0,
                                               verticalSpacing: 0, staggered: false, angleDegrees: 0).count,
                   0, "空画布 → 没有平铺项")
    tb.expectEqual(WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 100, height: 100),
                                               itemSize: .zero, horizontalSpacing: 0, verticalSpacing: 0,
                                               staggered: false, angleDegrees: 0).count,
                   0, "零尺寸项 → 没有平铺项")

    // 极端参数：字号极小 + 间距 0 也要有上限，不能算出几万个格子
    let tiny = WatermarkLayout.tileCenters(canvas: CGRect(x: 0, y: 0, width: 4000, height: 4000),
                                           itemSize: CGSize(width: 1, height: 1), horizontalSpacing: 0,
                                           verticalSpacing: 0, staggered: false, angleDegrees: 0)
    tb.expect(tiny.count <= Watermark.maxTileCount, "极小项超大画布：项数被压到上限内（\(tiny.count)）")
    tb.expect(!tiny.isEmpty, "极小项超大画布：仍然画满（不是空集）")

    // ============================================================
    // MARK: - 6) 单条：九宫格锚点 + 偏移
    // ============================================================

    let singleCanvas = CGRect(x: 0, y: 0, width: 200, height: 100)
    let singleItem = CGSize(width: 40, height: 20)
    let anchors = WatermarkAnchor.allCases
    tb.expectEqual(anchors.count, 9, "九宫格 9 个锚点")
    var singleCenters: [CGPoint] = []
    for anchor in anchors {
        singleCenters.append(WatermarkLayout.singleCenter(canvas: singleCanvas, itemSize: singleItem,
                                                          anchor: anchor, offsetX: 0, offsetY: 0))
    }
    // 不用 Set<CGPoint>（CGPoint: Hashable 是 macOS 15+）；按坐标字符串去重，断言语义不变
    tb.expectEqual(Set(singleCenters.map { "\($0.x),\($0.y)" }).count, 9, "9 个锚点位置互不相同")
    func center(_ anchor: WatermarkAnchor) -> CGPoint {
        let index = anchors.firstIndex(of: anchor)!
        return singleCenters[index]
    }
    tb.expectEqual(center(.topLeft), CGPoint(x: 20, y: 90), "左上：项紧贴画布左上角")
    tb.expectEqual(center(.topCenter), CGPoint(x: 100, y: 90), "上中：水平居中、贴顶")
    tb.expectEqual(center(.topRight), CGPoint(x: 180, y: 90), "右上：贴右上角")
    tb.expectEqual(center(.middleLeft), CGPoint(x: 20, y: 50), "左中：垂直居中、贴左")
    tb.expectEqual(center(.center), CGPoint(x: 100, y: 50), "正中：画布中心")
    tb.expectEqual(center(.middleRight), CGPoint(x: 180, y: 50), "右中：贴右、垂直居中")
    tb.expectEqual(center(.bottomLeft), CGPoint(x: 20, y: 10), "左下：贴左下角")
    tb.expectEqual(center(.bottomCenter), CGPoint(x: 100, y: 10), "下中：水平居中、贴底")
    tb.expectEqual(center(.bottomRight), CGPoint(x: 180, y: 10), "右下：贴右下角")
    var allInside = true
    for point in singleCenters {
        let rect = CGRect(x: point.x - singleItem.width / 2, y: point.y - singleItem.height / 2,
                          width: singleItem.width, height: singleItem.height)
        if !singleCanvas.contains(rect) { allInside = false }
    }
    tb.expect(allInside, "单条的项完整落在画布内")

    let offsetCenter = WatermarkLayout.singleCenter(canvas: singleCanvas, itemSize: singleItem,
                                                    anchor: .center, offsetX: 25, offsetY: -10)
    tb.expectEqual(offsetCenter, CGPoint(x: 125, y: 40), "偏移：X 右移、Y 上移")

    // 项比画布还大：退回画布中心，不越出中心线
    let hugeItem = CGSize(width: 400, height: 300)
    tb.expectEqual(WatermarkLayout.singleCenter(canvas: singleCanvas, itemSize: hugeItem,
                                                anchor: .topLeft, offsetX: 0, offsetY: 0),
                   CGPoint(x: 100, y: 50), "项比画布大 → 落在画布中心")

    // 百分比换算：偏移是短边百分比（画布 200×100 → 短边 100）
    var single = Watermark.default
    single.placement = .single(anchor: .center, offsetX: 10, offsetY: -5)
    let percentCenters = WatermarkLayout.centers(for: single, canvas: singleCanvas, itemSize: singleItem,
                                                 now: wmFixedDate)
    tb.expectEqual(percentCenters.count, 1, "单条只有一个中心点")
    tb.expectEqual(percentCenters.first ?? .zero, CGPoint(x: 110, y: 45), "偏移按短边百分比换算")

    // 平铺入口：百分比间距
    var tile = Watermark.default
    tile.placement = .tile(horizontalSpacing: 10, verticalSpacing: 0, staggered: false)
    tile.angle = 0
    let tileCenters = WatermarkLayout.centers(for: tile,
                                              canvas: CGRect(x: 0, y: 0, width: 200, height: 100),
                                              itemSize: CGSize(width: 40, height: 20), now: wmFixedDate)
    let firstRow = tileCenters.filter { abs($0.y - tileCenters[0].y) < 0.001 }.map(\.x).sorted()
    tb.expectClose(firstRow[1] - firstRow[0], 40 + 10, "平铺间距按短边百分比换算（100 × 10% = 10）")

    // ============================================================
    // MARK: - 7) 渲染：像素级验证
    // ============================================================

    let base = wmMakeImage(width: 200, height: 200)
    let basePixels = wmPixels(of: base)
    let plainRender = AnnotationRenderer.render(on: base, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
                                                annotations: [])
    tb.expect(plainRender === base, "没有标注也没有水印 → 原样返回底图（不进离屏绘制）")
    tb.expectEqual(wmDiffCount(basePixels, wmPixels(of: plainRender)), 0, "原样返回逐像素一致")

    var centerText = wmTextWatermark(text: "WATERMARK")
    centerText.placement = .single(anchor: .center, offsetX: 0, offsetY: 0)
    centerText.opacity = 0.5
    centerText.color = .black
    centerText.stroke = false
    centerText.angle = 0
    centerText.sizePercent = 8
    let textRendered = AnnotationRenderer.render(on: base, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
                                                 annotations: [], watermark: centerText, now: wmFixedDate)
    let textPixels = wmPixels(of: textRendered)
    let textDiff = wmDiffCount(basePixels, textPixels)
    tb.expect(textDiff > 0, "加了文字水印 → 画面确实变了（\(textDiff) 个像素）")
    let cornerAfterText = wmPixel(textPixels, width: 200, height: 200, x: 2, y: 2)
    tb.expect(cornerAfterText.r > 250 && cornerAfterText.g > 250 && cornerAfterText.b > 250,
              "单条水印不会染到画布角落")
    // 中间一圈应该有变暗的像素（黑字 50% 透明度）
    var darkPixels = 0
    for x in 40..<160 {
        for y in 80..<120 {
            let pixel = wmPixel(textPixels, width: 200, height: 200, x: x, y: y)
            if pixel.r < 200 { darkPixels += 1 }
        }
    }
    tb.expect(darkPixels > 20, "单条文字水印落在画布中间（\(darkPixels) 个像素变暗）")

    // 水印永远画在所有标注之上：整幅红色块 + 中间一块白色图片水印 → 中心变成浅色
    let redBlock = Annotation(shape: .redaction(rect: CGRect(x: 0, y: 0, width: 200, height: 200), style: .solidFill),
                              color: .red, lineWidth: 4)
    let whiteTile = wmMakeImage(width: 40, height: 40,
                                color: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    var imageMark = Watermark.defaultImage
    imageMark.assetID = "white-tile"
    imageMark.placement = .single(anchor: .center, offsetX: 0, offsetY: 0)
    imageMark.opacity = 0.5
    imageMark.angle = 0
    imageMark.sizePercent = 40
    let loader: WatermarkPainter.ImageLoader = { _ in whiteTile }
    let withAnnotationOnly = AnnotationRenderer.render(
        on: base, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
        annotations: [redBlock], watermark: nil, watermarkImages: loader)
    let covered = AnnotationRenderer.render(
        on: base, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
        annotations: [redBlock], watermark: imageMark, watermarkImages: loader)
    let annotationCenter = wmPixel(wmPixels(of: withAnnotationOnly), width: 200, height: 200, x: 100, y: 100)
    tb.expect(annotationCenter.r > 180 && annotationCenter.g < 110, "只有标注时中心是红色块")
    let coveredCenter = wmPixel(wmPixels(of: covered), width: 200, height: 200, x: 100, y: 100)
    tb.expect(coveredCenter.g > 60 && coveredCenter.b > 60,
              "图片水印盖在标注之上（中心混进白色：\(coveredCenter)）")
    tb.expect(coveredCenter.r > 180, "混合后仍是红底（白色 50% 透明度）")

    // 2x 导出：百分比按输出短边算 → 与 1x 的相对位置一致（用实心图片水印验证，位置确定）
    let bigBase = wmMakeImage(width: 400, height: 400)
    var density = Watermark.defaultImage
    density.assetID = "white-tile"
    density.placement = .single(anchor: .bottomRight, offsetX: 0, offsetY: 0)
    density.opacity = 0.5
    density.angle = 0
    density.sizePercent = 20
    // 深色块（白底上才看得出变化）
    let darkTile = wmMakeImage(width: 40, height: 40,
                               color: CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    let darkLoader: WatermarkPainter.ImageLoader = { _ in darkTile }
    let at1x = AnnotationRenderer.render(on: base, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
                                         annotations: [], watermark: density, watermarkImages: darkLoader)
    let at2x = AnnotationRenderer.render(on: bigBase, selection: CGRect(x: 0, y: 0, width: 200, height: 200),
                                         annotations: [], watermark: density, watermarkImages: darkLoader)
    tb.expectEqual(at2x.width, 400, "2x 输出尺寸")
    // 右下角块（1x 落在 x 185 / y 15；2x 同相对位置是 x 370 / y 30）
    let smallCorner = wmPixel(wmPixels(of: at1x), width: 200, height: 200, x: 185, y: 15)
    let bigCorner = wmPixel(wmPixels(of: at2x), width: 400, height: 400, x: 370, y: 30)
    tb.expect(smallCorner.r < 250, "1x：右下角有水印")
    tb.expect(bigCorner.r < 250, "2x：右下角（同相对位置）也有水印")
    // 左上角两块都不该被染（单条右下角）
    let smallTopLeft = wmPixel(wmPixels(of: at1x), width: 200, height: 200, x: 10, y: 190)
    let bigTopLeft = wmPixel(wmPixels(of: at2x), width: 400, height: 400, x: 20, y: 380)
    tb.expect(smallTopLeft.r > 250 && bigTopLeft.r > 250, "1x / 2x 的左上角都没被单条水印碰到")

    // ============================================================
    // MARK: - 8) 图片资产库：去重 / 往返 / 清理
    // ============================================================

    let sandbox = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-watermark-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: sandbox) }
    let assets = WatermarkAssetStore(directory: sandbox)

    let pngData = NSBitmapImageRep(cgImage: whiteTile).representation(using: .png, properties: [:])!
    let firstID = assets.store(data: pngData, fileExtension: "png")
    tb.expect(firstID != nil, "导入图片数据成功")
    tb.expectEqual(WatermarkAssetStore.contentID(for: pngData), firstID, "assetID = 内容 SHA-256")
    tb.expectEqual(firstID?.count, 64, "assetID 是 64 位十六进制")
    tb.expectEqual(assets.store(data: pngData, fileExtension: "png"), firstID, "同内容重复导入 → 同一个 id")
    tb.expectEqual(assets.storedFileNames().count, 1, "内容寻址去重：只落一个文件")
    tb.expectEqual(assets.storedFileNames().first, "\(firstID ?? "").png", "文件名 = <sha256>.png")
    tb.expect(assets.image(for: firstID ?? "") != nil, "能从资产库读回图片")
    tb.expectEqual(assets.pixelSize(for: firstID ?? ""), CGSize(width: 40, height: 40), "读回资产像素尺寸")
    tb.expect(assets.url(for: firstID ?? "")?.path.hasPrefix(sandbox.path) == true, "资产文件落在注入目录内")

    tb.expect(assets.store(data: Data("not an image".utf8), fileExtension: "png") == nil, "坏数据不入库")
    tb.expectEqual(assets.storedFileNames().count, 1, "坏数据不落文件")
    tb.expect(assets.image(for: "不存在的 id") == nil, "找不到资产 → nil")

    // 文件名判定：索引等非资产文件不会被当资产（清理时不能误删）
    tb.expect(WatermarkAssetStore.assetID(fromFileName: "library.json") == nil, "library.json 不是资产")
    tb.expect(WatermarkAssetStore.assetID(fromFileName: "index.corrupt-1.json") == nil, "备份索引不是资产")
    tb.expect(WatermarkAssetStore.assetID(fromFileName: "\(String(repeating: "a", count: 64)).txt") == nil,
              "非图片扩展名不是资产")
    tb.expect(WatermarkAssetStore.assetID(fromFileName: "\(String(repeating: "A", count: 64)).png") == nil,
              "大写十六进制不算（资产 id 一律小写）")
    tb.expectEqual(WatermarkAssetStore.assetID(fromFileName: "\(String(repeating: "b", count: 64)).jpg"),
                   String(repeating: "b", count: 64), "正常资产文件名能解析出 id")
    tb.expectEqual(WatermarkAssetStore.safeExtension(".JPG"), "jpg", "扩展名归一（小写去点）")
    tb.expectEqual(WatermarkAssetStore.safeExtension("exe"), "png", "不认识的扩展名回退 png")

    // 第二个资产：另一张图
    let otherImage = wmMakeImage(width: 20, height: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    let otherData = NSBitmapImageRep(cgImage: otherImage).representation(using: .png, properties: [:])!
    let secondID = assets.store(data: otherData, fileExtension: "png")
    tb.expect(secondID != nil && secondID != firstID, "不同内容 → 不同 id")
    tb.expectEqual(assets.storedFileNames().count, 2, "两条资产")

    // 清理：只删没人引用的
    var libraryEntry = WatermarkLibraryEntry(name: "库条目", watermark: imageMark)
    libraryEntry.watermark.assetID = secondID ?? ""
    let keptCount = assets.pruneUnreferenced(referenced: [firstID ?? ""]).count
    tb.expectEqual(keptCount, 1, "清掉 1 个没人引用的资产")
    tb.expect(assets.url(for: firstID ?? "") != nil, "被引用的资产保留")
    tb.expect(assets.url(for: secondID ?? "") == nil, "没人引用的资产被删")

    // 合并引用来源：库条目 + 文档
    let thirdData = NSBitmapImageRep(cgImage: wmMakeImage(width: 8, height: 8)).representation(using: .png, properties: [:])!
    let thirdID = assets.store(data: thirdData, fileExtension: "png") ?? ""
    let fourthData = NSBitmapImageRep(cgImage: wmMakeImage(width: 9, height: 9)).representation(using: .png, properties: [:])!
    let fourthID = assets.store(data: fourthData, fileExtension: "png") ?? ""
    libraryEntry.watermark.assetID = thirdID
    var docWatermark = Watermark.defaultImage
    docWatermark.assetID = fourthID
    let removed = assets.pruneUnreferenced(entries: [libraryEntry], documents: [docWatermark, nil])
    tb.expect(!removed.contains("\(thirdID).png"), "库条目引用到的资产不删")
    tb.expect(!removed.contains("\(fourthID).png"), "文档引用到的资产不删")
    tb.expect(removed.contains("\(firstID ?? "").png"), "早先的孤儿资产被清掉（\(removed)）")
    tb.expect(WatermarkReferences.assetIDs(in: [libraryEntry]).contains(thirdID), "库条目引用被识别")
    tb.expect(WatermarkReferences.assetIDs(in: [docWatermark, nil]).contains(fourthID), "文档引用被识别")
    var textEntry = WatermarkLibraryEntry(name: "文字条目", watermark: Watermark.default)
    textEntry.watermark.assetID = "ignored"
    tb.expect(WatermarkReferences.assetIDs(in: [textEntry]).isEmpty, "文字水印不占图片资产")
    // 只留库条目引用、文档不再引用 → 原来被文档引用的那份会被清掉
    let removedAfterDocumentGone = assets.pruneUnreferenced(entries: [libraryEntry], documents: [nil])
    tb.expectEqual(removedAfterDocumentGone, ["\(fourthID).png"], "文档不再引用 → 对应的资产被清掉")
    tb.expect(assets.url(for: thirdID) != nil, "库条目还引用着的资产保留")
    tb.expectEqual(assets.pruneUnreferenced(entries: [libraryEntry], documents: [nil]).count, 0,
                   "再清一次无事可做（没有对应文件的引用不报错）")

    // ============================================================
    // MARK: - 9) 水印库：存取 / 排序 / 损坏容错
    // ============================================================

    let library = WatermarkLibrary(directory: sandbox)
    tb.expect(library.entries().isEmpty, "新库没有条目")
    let added1 = library.add(name: "  内部资料  ", watermark: coded)
    tb.expectEqual(added1?.name, "内部资料", "条目名称去首尾空白")
    let added2 = library.add(name: "   ", watermark: Watermark.default)
    tb.expectEqual(added2?.name, "未命名水印", "空名称回退默认名")
    tb.expectEqual(library.entries().map(\.name), ["未命名水印", "内部资料"], "最新条目排最前")
    tb.expectEqual(library.entries().first?.watermark, Watermark.default, "条目里的水印原样存回")
    tb.expect(FileManager.default.fileExists(atPath: library.indexURL.path), "库索引落在目录里")
    tb.expect(!WatermarkAssetStore.isAssetFileName(library.indexURL.lastPathComponent), "库索引不算图片资产")

    if let first = added1 {
        var renamed = first
        renamed.name = "改过名"
        tb.expect(library.update(renamed), "改条目成功")
        tb.expectEqual(library.entries().first(where: { $0.id == first.id })?.name, "改过名", "名称更新成功")
    }
    tb.expect(!library.update(WatermarkLibraryEntry(name: "不存在", watermark: Watermark.default)),
              "更新不存在的条目 → false")
    let remaining = library.remove(id: added2?.id ?? UUID())
    tb.expectEqual(remaining.count, 1, "删掉一条后只剩一条")
    tb.expect(library.clear(), "清空库")
    tb.expect(library.entries().isEmpty, "清空后没有条目")

    // 损坏的库文件 → 空（不崩）
    try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    try? Data("{ not json".utf8).write(to: library.indexURL)
    tb.expect(library.entries().isEmpty, "损坏的库文件 → 空列表")
    // 未来版本 → 不认（空）
    try? Data(##"{"version":99,"entries":[]}"##.utf8).write(to: library.indexURL)
    tb.expect(library.entries().isEmpty, "未知版本 → 空列表")
    // 单条坏数据只丢它自己
    let mixed = """
    {"version":1,"entries":[
      {"name":"好条目","watermark":{"kind":"text","text":"OK"}},
      {"name":123}
    ]}
    """
    try? Data(mixed.utf8).write(to: library.indexURL)
    tb.expectEqual(library.entries().count, 1, "单条坏数据只跳过它自己")
    tb.expectEqual(library.entries().first?.name, "好条目", "好条目照常读回")
    tb.expect(library.remove(id: UUID()).count == 1, "删不存在的 id 不改动列表")

    // 值语义：把库条目应用到图上之后再改图上的水印，不影响库条目
    let entry = WatermarkLibraryEntry(name: "A", watermark: coded)
    var applied = entry.watermark
    applied.text = "改过了"
    tb.expectEqual(entry.watermark.text, "机密 {date}", "应用水印 = 值拷贝（改文档不影响库条目）")
    var entryCopy = entry
    entryCopy.watermark.text = "库条目自己改"
    tb.expectEqual(entry.watermark.text, "机密 {date}", "库条目是值类型")

    // ============================================================
    // MARK: - 9b) 资产位图缓存：按像素字节预算 LRU 淘汰
    // ============================================================

    // 16×16 RGBA = 1024 字节/张；预算 2048 = 只装得下 2 张
    let bitmapCache = WatermarkAssetCache(byteBudget: 2048)
    let tile16 = wmMakeImage(width: 16, height: 16)
    bitmapCache.store(tile16, forKey: "a")
    bitmapCache.store(tile16, forKey: "b")
    tb.expectEqual(bitmapCache.count, 2, "两张都在预算内")
    tb.expectEqual(bitmapCache.currentBytes, 2048, "字节数按 宽×高×4 累计")
    // 读一下 a：它变成最近使用，再存 c 时就该淘汰 b
    tb.expect(bitmapCache.image(forKey: "a") != nil, "a 命中")
    bitmapCache.store(tile16, forKey: "c")
    tb.expect(bitmapCache.image(forKey: "b") == nil, "超预算时淘汰最久没用的 b")
    tb.expect(bitmapCache.image(forKey: "a") != nil, "刚读过（最近使用）的 a 保留")
    tb.expect(bitmapCache.image(forKey: "c") != nil, "新存进来的 c 保留")
    tb.expectEqual(bitmapCache.count, 2, "淘汰后张数回到预算内")
    tb.expectEqual(bitmapCache.currentBytes, 2048, "淘汰后字节数不超预算")
    // 同 key 重复存：不重复计费、不涨张数
    bitmapCache.store(tile16, forKey: "c")
    tb.expectEqual(bitmapCache.count, 2, "重复存同一个 key 不涨张数")
    tb.expectEqual(bitmapCache.currentBytes, 2048, "重复存同一个 key 不重复计费")
    // 单张就超预算：仍然留着刚存的那张（否则同一张大图每次都要重解码）
    let bigTile = wmMakeImage(width: 64, height: 64)
    bitmapCache.store(bigTile, forKey: "big")
    tb.expectEqual(bitmapCache.count, 1, "单张就超预算 → 其它全淘汰，只留刚存的那张")
    tb.expect(bitmapCache.image(forKey: "big") != nil, "刚存的大图读得到")
    tb.expectEqual(bitmapCache.currentBytes, 64 * 64 * 4, "字节数只算留下来的那张")
    // remove / removeAll 同步扣掉字节数
    bitmapCache.remove(forKey: "big")
    tb.expectEqual(bitmapCache.count, 0, "remove 后没有了")
    tb.expectEqual(bitmapCache.currentBytes, 0, "remove 后字节归零")
    bitmapCache.store(tile16, forKey: "x")
    tb.expect(bitmapCache.image(forKey: "x") != nil, "removeAll 之前能读到")
    bitmapCache.removeAll()
    tb.expect(bitmapCache.image(forKey: "x") == nil, "removeAll 后读不到")
    tb.expectEqual(bitmapCache.currentBytes, 0, "removeAll 后字节归零")
    // 共享缓存的接口与语义不变（默认 24MB 预算）
    tb.expectEqual(WatermarkAssetCache.defaultByteBudget, 24 * 1024 * 1024, "共享缓存预算 24MB")
    tb.expect(WatermarkAssetCache.shared.image(forKey: "没有这个 key") == nil, "共享缓存查不到 → nil")
    WatermarkAssetCache.shared.store(tile16, forKey: "tshot-watermark-test")
    tb.expect(WatermarkAssetCache.shared.image(forKey: "tshot-watermark-test") != nil, "共享缓存能存能读")
    WatermarkAssetCache.shared.remove(forKey: "tshot-watermark-test")
    tb.expect(WatermarkAssetCache.shared.image(forKey: "tshot-watermark-test") == nil, "共享缓存 remove 后读不到")

    // ============================================================
    // MARK: - 10) 上次用过的水印参数（新图默认没有水印）
    // ============================================================

    let suiteName = "tShot.tests.watermark.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        tb.expect(WatermarkPreferencesStore.load(defaults: defaults) == nil, "没存过 → nil（回退默认配置）")
        var remembered = Watermark.default
        remembered.text = "{date} 内部资料"
        remembered.angle = -45
        tb.expect(WatermarkPreferencesStore.save(remembered, defaults: defaults), "保存上次用过的水印")
        tb.expectEqual(WatermarkPreferencesStore.load(defaults: defaults), remembered, "读回上次用过的水印")
        tb.expect(WatermarkPreferencesStore.save(nil, defaults: defaults), "清掉记忆")
        tb.expect(WatermarkPreferencesStore.load(defaults: defaults) == nil, "清掉后读到 nil")
    } else {
        tb.expect(false, "无法创建测试用 UserDefaults suite")
    }
    // 记住上次参数 ≠ 给新图加水印：新文档的水印仍然是 nil
    tb.expect(AnnotationDocument(selection: .zero, annotations: []).watermark == nil,
              "新图默认没有水印（记忆只用来预填开关打开后的配置）")

    // ============================================================
    // MARK: - 11) 文案 / 无障碍（新增控件的标签与悬停说明）
    // ============================================================

    let oldLanguage = L10n.language
    L10n.language = .simplifiedChinese
    tb.expectEqual(SelectionToolbarTooltip.label(for: .watermark), "水印", "中文：水印按钮标签")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .watermark), "水印", "中文：水印按钮悬停说明")
    tb.expectEqual(WatermarkKind.text.displayName, "文字", "中文：文字水印")
    tb.expectEqual(WatermarkKind.image.displayName, "图片", "中文：图片水印")
    tb.expectEqual(WatermarkPlacement.tile(horizontalSpacing: 1, verticalSpacing: 1, staggered: false).displayName,
                   "平铺", "中文：平铺布局")
    tb.expectEqual(WatermarkPlacement.single(anchor: .center, offsetX: 0, offsetY: 0).displayName,
                   "单条", "中文：单条布局")
    tb.expectEqual(WatermarkAnchor.bottomRight.displayName, "右下", "中文：右下锚点")
    L10n.language = .english
    tb.expectEqual(SelectionToolbarTooltip.label(for: .watermark), "Watermark", "英文：水印按钮标签")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .watermark), "Watermark", "英文：水印按钮悬停说明")
    tb.expectEqual(WatermarkAnchor.topLeft.displayName, "Top Left", "英文：左上锚点")
    L10n.language = .simplifiedChinese
    // 新文案在 9 份译文表里都有译文（不是回退英文）
    let watermarkKeys = [
        "水印\u{1F}Watermark",
        "水印（点击设置文字 / 图片水印）\u{1F}Watermark (set a text / image watermark)",
        "为当前图片加水印\u{1F}Add a watermark to this image",
        "水印库\u{1F}Watermark Library",
        "存为库条目…\u{1F}Save to Library…",
        "删除条目\u{1F}Delete Entry",
        "选择图片…\u{1F}Choose Image…",
        "透明度 %@%%\u{1F}Opacity %@%%",
        "角度 %@°\u{1F}Angle %@°",
        "描边（自动反色）\u{1F}Outline (auto contrast)",
        "锚点\u{1F}Anchor",
        "平铺\u{1F}Tile"
    ]
    var allTranslated = true
    for lang in L10nCatalog.languages {
        for key in watermarkKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                allTranslated = false
                break
            }
        }
    }
    tb.expect(allTranslated, "水印新增文案 9 种语言都有译文")
    L10n.language = oldLanguage

    if tb.failures == 0 {
        print("✅ 水印 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 水印 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

/// 未交错布局里同一行的最左端 x（辅助断言用）
private func unStaggeredRow0(_ centers: [CGPoint]) -> CGFloat {
    centers.filter { abs($0.y - centers[0].y) < 0.001 }.map(\.x).min() ?? .nan
}
