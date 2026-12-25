import Cocoa

private let tb = TestBed("AnnotationToolsTests.swift")

// 新标注工具（画笔 / 文本 / 马赛克）纯逻辑单测：画笔命中、平移夹取、文本自动换行高度、新形态 Equatable

func runAnnotationToolsTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 画笔命中测试（沿折线逐段求距离，阈值 = max(线宽/2 + 容差, 容差 + 3)）
    let path = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
    tb.expect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 0), points: path, lineWidth: 4), "横段中心命中")
    tb.expect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 6), points: path, lineWidth: 4), "线宽/2+容差内命中")
    tb.expect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 20), points: path, lineWidth: 4), "离太远不命中")
    tb.expect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 100, y: 50), points: path, lineWidth: 4), "竖段命中")
    tb.expect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 0, y: 50), points: path, lineWidth: 4), "没画的那段不命中")
    tb.expect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 0, y: 0), points: [], lineWidth: 4), "空点集不命中")
    tb.expect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 2, y: 2), points: [CGPoint(x: 0, y: 0)], lineWidth: 6), "单点按圆判断命中")
    tb.expect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 20, y: 20), points: [CGPoint(x: 0, y: 0)], lineWidth: 6), "单点远处不命中")

    // MARK: 画笔整体平移 + 夹在选区内
    let moved = AnnotationGeometry.movedPoints(
        [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 30)],
        delta: CGSize(width: 20, height: -5),
        within: CGRect(x: 0, y: 0, width: 100, height: 100)
    )
    tb.expectEqual(moved, [CGPoint(x: 30, y: 5), CGPoint(x: 60, y: 25)], "平移 +20,-5")

    let clampedMax = AnnotationGeometry.movedPoints(
        [CGPoint(x: 90, y: 95)],
        delta: CGSize(width: 50, height: 50),
        within: CGRect(x: 0, y: 0, width: 100, height: 100)
    )
    tb.expectEqual(clampedMax, [CGPoint(x: 100, y: 100)], "向右上越界被夹住")

    let clampedMin = AnnotationGeometry.movedPoints(
        [CGPoint(x: 5, y: 5)],
        delta: CGSize(width: -50, height: -50),
        within: CGRect(x: 10, y: 20, width: 100, height: 100)
    )
    tb.expectEqual(clampedMin, [CGPoint(x: 10, y: 20)], "向左下越界被夹住")

    // MARK: 文本（iShot 式）：不自动换行，只按显式换行（\n）分行，框随文字量向右/向下扩

    tb.expectEqual(TextBoxRenderer.lines(of: "第一行\n第二行\n").count, 3, "按 \n 拆行（末尾换行产生空行）")
    tb.expectEqual(TextBoxRenderer.lines(of: "").count, 0, "空文本没有行")
    tb.expectEqual(TextBoxRenderer.lines(of: "只有一行").count, 1, "单行 → 1 行")

    let h1 = TextBoxRenderer.size(of: "一行", family: "", size: 20).height
    let h2 = TextBoxRenderer.size(of: "一行\n两行", family: "", size: 20).height
    tb.expect(h1 > 0, "单行高度 > 0")
    tb.expect(h2 > h1, "两行比一行高（只按显式换行长高）")
    tb.expectEqual(TextBoxRenderer.size(of: "", family: "", size: 20), .zero, "空文本尺寸为零")

    let shortW = TextBoxRenderer.size(of: "短", family: "", size: 20).width
    let longTextLine = "这是一段很长很长的一行文字"
    let longW = TextBoxRenderer.size(of: longTextLine, family: "", size: 20).width
    tb.expect(longW > shortW, "文字越长越宽（不换行）")
    let multiLineW = TextBoxRenderer.size(of: "短\n\(longTextLine)", family: "", size: 20).width
    tb.expectEqual(multiLineW, longW, "多行宽度 = 最长那一行（不自动换行）")
    tb.expect(!TextBoxRenderer.lines(of: longTextLine).isEmpty && TextBoxRenderer.lines(of: longTextLine).count == 1, "很长的单行也不会被拆行")

    let anchor = CGPoint(x: 100, y: 200)
    let emptyBox = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "", family: "", size: 20)
    tb.expect(emptyBox.width > 0 && emptyBox.height > 0, "空文本也有占位框（光标可见）")
    tb.expect(abs(emptyBox.maxY - anchor.y) < 0.001 && abs(emptyBox.minX - anchor.x) < 0.001,
               "框左上角 = 锚点（从锚点向右下扩）")
    let grown = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "\(longTextLine)\n第二行", family: "", size: 20)
    tb.expect(grown.width > emptyBox.width, "文字变长 → 向右扩")
    tb.expect(grown.height > emptyBox.height, "换行 → 向下扩")
    tb.expect(abs(grown.maxY - anchor.y) < 0.001 && abs(grown.minX - anchor.x) < 0.001, "扩的时候左上角不动")

    // MARK: 新标注形态 Equatable
    let textA = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "PingFang SC"),
                           color: .red, lineWidth: 24)
    let textB = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "PingFang SC"),
                           color: .red, lineWidth: 24)
    let textC = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "Helvetica"),
                           color: .red, lineWidth: 24)
    tb.expect(textA == textB, "文本标注 Equatable 相等")
    tb.expect(textA != textC, "字体不同不相等")

    let brushA = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]), color: .blue, lineWidth: 6)
    let brushB = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]), color: .blue, lineWidth: 6)
    let brushC = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 5)]), color: .blue, lineWidth: 6)
    tb.expect(brushA == brushB, "画笔标注 Equatable 相等")
    tb.expect(brushA != brushC, "点不同不相等")

    let mosaicRect = CGRect(x: 0, y: 0, width: 20, height: 20)
    let mosaicA = Annotation(shape: .redaction(rect: mosaicRect, style: .mosaic), color: .white, lineWidth: 12)
    let mosaicB = Annotation(shape: .redaction(rect: mosaicRect, style: .mosaic), color: .white, lineWidth: 12)
    let mosaicC = Annotation(shape: .redaction(rect: mosaicRect, style: .mosaic), color: .white, lineWidth: 8)
    let blurD = Annotation(shape: .redaction(rect: mosaicRect, style: .gaussianBlur), color: .white, lineWidth: 12)
    tb.expect(mosaicA == mosaicB, "马赛克标注 Equatable 相等")
    tb.expect(mosaicA != mosaicC, "格子大小不同不相等")
    tb.expect(mosaicA != blurD, "打码样式不同不相等")

    // MARK: 橡皮擦（擦除画笔 / 高亮笔笔迹：按橡皮半径剔除点并拆成多段）

    let stroke = Annotation(
        shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 0)]),
        color: .blue, lineWidth: 6
    )
    let erasedEnd = AnnotationGeometry.erasing([stroke], along: [CGPoint(x: 30, y: 0)], radius: 3)
    tb.expectEqual(erasedEnd.count, 1, "擦掉末端点后仍是一段笔迹")
    if case .brush(let remainingPoints) = erasedEnd[0].shape {
        tb.expectEqual(remainingPoints.count, 3, "擦掉末端一个点 → 剩 3 个点")
        tb.expect(remainingPoints.allSatisfy { $0.x != 30 }, "被擦到的点已移除")
    } else {
        tb.expect(false, "擦除后仍是画笔")
    }

    let longStroke = Annotation(
        shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0),
                               CGPoint(x: 30, y: 0), CGPoint(x: 40, y: 0)]),
        color: .green, lineWidth: 6
    )
    let split = AnnotationGeometry.erasing([longStroke], along: [CGPoint(x: 20, y: 0)], radius: 3)
    tb.expectEqual(split.count, 2, "擦掉中间点 → 一段笔迹拆成两段")
    if case .brush(let left) = split[0].shape, case .brush(let right) = split[1].shape {
        tb.expectEqual(left.map(\.x), [0, 10], "左段保留原顺序前两点")
        tb.expectEqual(right.map(\.x), [30, 40], "右段保留原顺序后两点")
        tb.expect(split.allSatisfy { $0.color.isEqual(NSColor.green) && $0.lineWidth == 6 },
                  "拆出的段沿用颜色 / 线宽")
    } else {
        tb.expect(false, "拆出的两段都是画笔")
    }

    let farAway = AnnotationGeometry.erasing([stroke], along: [CGPoint(x: 20, y: 100)], radius: 8)
    tb.expectEqual(farAway.count, 1, "远离笔迹擦 → 原样一段")
    tb.expectEqual(farAway[0].id, stroke.id, "没擦到 → 保留原标注身份（id 不变）")

    let wipeOut = AnnotationGeometry.erasing([stroke], along: [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0)], radius: 20)
    tb.expect(wipeOut.isEmpty, "整条都被擦掉 → 清空")

    let highlighter = Annotation(shape: .highlighter(points: [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0),
                                                               CGPoint(x: 10, y: 0), CGPoint(x: 15, y: 0),
                                                               CGPoint(x: 20, y: 0)]),
                                  color: .yellow, lineWidth: 16)
    let rectangle = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 10)), color: .red, lineWidth: 4)
    let kept = AnnotationGeometry.erasing([highlighter, rectangle], along: [CGPoint(x: 10, y: 0)], radius: 2)
    tb.expectEqual(kept.count, 3, "高亮笔拆成两段 + 方框不动")
    tb.expect(kept.contains { $0.id == rectangle.id }, "方框不参与像素擦除（原样保留）")
    tb.expect(kept.filter { if case .highlighter = $0.shape { return true } else { return false } }.count == 2,
              "高亮笔拆成两段")
    let shortStroke = Annotation(shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0)]),
                                 color: .blue, lineWidth: 4)
    let shortKept = AnnotationGeometry.erasing([shortStroke], along: [CGPoint(x: 10, y: 0)], radius: 3)
    tb.expect(shortKept.isEmpty, "只剩下单点碎段（不足 2 点画不出来）时整段丢弃")

    let diagonal = AnnotationGeometry.distanceToPolyline(CGPoint(x: 5, y: 5),
                                                         path: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)])
    tb.expectClose(diagonal, 5, "点到水平擦除路径的距离")
    tb.expectClose(AnnotationGeometry.distanceToPolyline(CGPoint(x: 3, y: 4), path: [CGPoint(x: 0, y: 0)]),
                   5, "单点擦除路径 → 点到点距离")

    // MARK: 多选整组平移夹取（按并集一起夹，保持相对位置）

    let boxA = AnnotationGeometry.shapeBounds(.rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)))
    let boxB = AnnotationGeometry.shapeBounds(.ellipse(rect: CGRect(x: 50, y: 40, width: 20, height: 20)))
    tb.expectEqual(boxA, CGRect(x: 10, y: 10, width: 20, height: 20), "方框形状包围盒")
    tb.expectEqual(boxB, CGRect(x: 50, y: 40, width: 20, height: 20), "椭圆形状包围盒")
    let bounds100 = CGRect(x: 0, y: 0, width: 100, height: 100)
    let groupShapes: [Annotation.Shape] = [.rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                           .ellipse(rect: CGRect(x: 50, y: 40, width: 20, height: 20))]
    let clampedRight = AnnotationGeometry.clampedDelta(for: groupShapes, delta: CGSize(width: 50, height: 0),
                                                       within: bounds100)
    tb.expectEqual(clampedRight, CGSize(width: 30, height: 0), "整组右移被最右的椭圆夹住（100-70=30）")
    let clampedUp = AnnotationGeometry.clampedDelta(for: groupShapes, delta: CGSize(width: 0, height: 100),
                                                    within: bounds100)
    tb.expectEqual(clampedUp, CGSize(width: 0, height: 40), "整组上移被最上面的椭圆夹住（100-60=40）")
    let clampedFree = AnnotationGeometry.clampedDelta(for: groupShapes, delta: CGSize(width: 5, height: -3),
                                                      within: bounds100)
    tb.expectEqual(clampedFree, CGSize(width: 5, height: -3), "没碰边时增量原样")
    let emptyBounds = AnnotationGeometry.shapeBounds(.brush(points: []))
    tb.expect(emptyBounds.isNull, "空画笔包围盒 = null")

    // MARK: 不透明度 / 文本装饰（模型规则 + 橡皮擦拆段保留 + 文本装饰辅助）
    let faded = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)),
                           color: .red, lineWidth: 4, opacity: 0.5)
    let solid = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)),
                           color: .red, lineWidth: 4)
    tb.expect(faded != solid, "不透明度不同 → Annotation 不等")
    let bgText = Annotation(shape: .text(rect: CGRect(x: 0, y: 0, width: 40, height: 20),
                                         text: "Hi", fontFamily: ""),
                            color: .red, lineWidth: 18,
                            textDecoration: TextDecoration(background: true))
    let plainText = Annotation(shape: .text(rect: CGRect(x: 0, y: 0, width: 40, height: 20),
                                            text: "Hi", fontFamily: ""),
                               color: .red, lineWidth: 18)
    tb.expect(bgText != plainText, "文本装饰不同 → Annotation 不等")
    tb.expect(!TextDecoration().isNone || TextDecoration().isNone, "默认 TextDecoration 可构造")
    tb.expect(TextDecoration().isNone, "默认装饰全关 isNone")
    tb.expect(!TextDecoration(background: true).isNone, "开背景 → 非 none")

    let translucentStroke = Annotation(shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0),
                                                              CGPoint(x: 10, y: 0), CGPoint(x: 15, y: 0),
                                                              CGPoint(x: 20, y: 0)]),
                                        color: .blue, lineWidth: 6, opacity: 0.35)
    let erasedTranslucent = AnnotationGeometry.erasing([translucentStroke], along: [CGPoint(x: 10, y: 0)], radius: 2)
    tb.expectEqual(erasedTranslucent.count, 2, "半透明画笔擦断拆成两段")
    tb.expect(erasedTranslucent.allSatisfy { $0.opacity == 0.35 }, "拆出的段保留原不透明度")

    tb.expect(TextBoxRenderer.contrastColor(for: .white).isEqual(NSColor.black), "白底用黑字")
    tb.expect(TextBoxRenderer.contrastColor(for: .black).isEqual(NSColor.white), "黑底用白字")
    let decoPath = TextBoxRenderer.decorationPath(for: CGRect(x: 0, y: 0, width: 40, height: 20), size: 18)
    tb.expectEqual(decoPath.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 40, height: 20),
                   "文本装饰圆角路径覆盖整框")

    // MARK: 线型 / 箭头样式（arrowHeads 单向 / 双向、dash 模式）
    let singleHeads = AnnotationGeometry.arrowHeads(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 0),
                                                    lineWidth: 4, style: .single)
    tb.expectEqual(singleHeads.count, 1, "单向箭头只有尖端一个头部")
    tb.expectEqual(singleHeads.first?.apex, CGPoint(x: 40, y: 0), "单向头部尖 = tip")
    let doubleHeads = AnnotationGeometry.arrowHeads(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 0),
                                                    lineWidth: 4, style: .double)
    tb.expectEqual(doubleHeads.count, 2, "双向箭头有首尾两个头部")
    tb.expectEqual(doubleHeads[0].apex, CGPoint(x: 40, y: 0), "第 1 个头在尖端")
    tb.expectEqual(doubleHeads[1].apex, CGPoint(x: 0, y: 0), "第 2 个头在尾端")
    tb.expect(doubleHeads[1].left.x > 0 && doubleHeads[1].right.x > 0, "尾端箭头两翼朝箭身方向展开")
    tb.expectEqual(doubleHeads[1].left, AnnotationGeometry.arrowHeadPoints(from: CGPoint(x: 40, y: 0),
                                                                          to: CGPoint(x: 0, y: 0),
                                                                          lineWidth: 4)?.left,
                   "尾端头部与反向 arrowHeadPoints 一致")
    tb.expect(AnnotationPainter.dashLengths(for: .solid, lineWidth: 4).isEmpty, "实线没有虚线模式")
    tb.expectEqual(AnnotationPainter.dashLengths(for: .dashed, lineWidth: 4).count, 2, "虚线有 2 个长度段")
    tb.expectEqual(AnnotationPainter.dashLengths(for: .dotted, lineWidth: 4).count, 2, "点线有 2 个长度段")
    tb.expect(AnnotationPainter.dashLengths(for: .dotted, lineWidth: 4)[0] < AnnotationPainter.dashLengths(for: .dashed, lineWidth: 4)[0],
              "点线的实段比虚线短")
    tb.expectEqual(LineDashStyle.solid.displayName, "实线", "线型中文显示名")
    tb.expectEqual(ArrowHeadStyle.double.displayName, "双向", "箭头端数中文显示名")
    tb.expectEqual(LineDashStyle.dashed.rawValue, "dashed", "线型持久化键稳定")
    tb.expectEqual(ArrowHeadStyle.double.rawValue, "double", "箭头端数持久化键稳定")

    if tb.failures == 0 {
        print("✅ AnnotationTools \(tb.checks) 项断言全部通过")
    } else {
        print("❌ AnnotationTools \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
