import Cocoa

// 新标注工具（画笔 / 文本 / 马赛克）纯逻辑单测：画笔命中、平移夹取、文本自动换行高度、新形态 Equatable
private var toolFailures = 0
private var toolChecks = 0

private func toolExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    toolChecks += 1
    if !condition {
        toolFailures += 1
        print("  ✗ AnnotationToolsTests.swift:\(line)  \(message)")
    }
}

private func toolExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    toolExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runAnnotationToolsTests() -> Int {
    toolFailures = 0
    toolChecks = 0

    // MARK: 画笔命中测试（沿折线逐段求距离，阈值 = max(线宽/2 + 容差, 容差 + 3)）
    let path = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
    toolExpect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 0), points: path, lineWidth: 4), "横段中心命中")
    toolExpect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 6), points: path, lineWidth: 4), "线宽/2+容差内命中")
    toolExpect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 50, y: 20), points: path, lineWidth: 4), "离太远不命中")
    toolExpect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 100, y: 50), points: path, lineWidth: 4), "竖段命中")
    toolExpect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 0, y: 50), points: path, lineWidth: 4), "没画的那段不命中")
    toolExpect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 0, y: 0), points: [], lineWidth: 4), "空点集不命中")
    toolExpect(AnnotationGeometry.hitTestBrush(at: CGPoint(x: 2, y: 2), points: [CGPoint(x: 0, y: 0)], lineWidth: 6), "单点按圆判断命中")
    toolExpect(!AnnotationGeometry.hitTestBrush(at: CGPoint(x: 20, y: 20), points: [CGPoint(x: 0, y: 0)], lineWidth: 6), "单点远处不命中")

    // MARK: 画笔整体平移 + 夹在选区内
    let moved = AnnotationGeometry.movedPoints(
        [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 30)],
        delta: CGSize(width: 20, height: -5),
        within: CGRect(x: 0, y: 0, width: 100, height: 100)
    )
    toolExpectEqual(moved, [CGPoint(x: 30, y: 5), CGPoint(x: 60, y: 25)], "平移 +20,-5")

    let clampedMax = AnnotationGeometry.movedPoints(
        [CGPoint(x: 90, y: 95)],
        delta: CGSize(width: 50, height: 50),
        within: CGRect(x: 0, y: 0, width: 100, height: 100)
    )
    toolExpectEqual(clampedMax, [CGPoint(x: 100, y: 100)], "向右上越界被夹住")

    let clampedMin = AnnotationGeometry.movedPoints(
        [CGPoint(x: 5, y: 5)],
        delta: CGSize(width: -50, height: -50),
        within: CGRect(x: 10, y: 20, width: 100, height: 100)
    )
    toolExpectEqual(clampedMin, [CGPoint(x: 10, y: 20)], "向左下越界被夹住")

    // MARK: 文本（iShot 式）：不自动换行，只按显式换行（\n）分行，框随文字量向右/向下扩

    toolExpectEqual(TextBoxRenderer.lines(of: "第一行\n第二行\n").count, 3, "按 \n 拆行（末尾换行产生空行）")
    toolExpectEqual(TextBoxRenderer.lines(of: "").count, 0, "空文本没有行")
    toolExpectEqual(TextBoxRenderer.lines(of: "只有一行").count, 1, "单行 → 1 行")

    let h1 = TextBoxRenderer.size(of: "一行", family: "", size: 20).height
    let h2 = TextBoxRenderer.size(of: "一行\n两行", family: "", size: 20).height
    toolExpect(h1 > 0, "单行高度 > 0")
    toolExpect(h2 > h1, "两行比一行高（只按显式换行长高）")
    toolExpectEqual(TextBoxRenderer.size(of: "", family: "", size: 20), .zero, "空文本尺寸为零")

    let shortW = TextBoxRenderer.size(of: "短", family: "", size: 20).width
    let longTextLine = "这是一段很长很长的一行文字"
    let longW = TextBoxRenderer.size(of: longTextLine, family: "", size: 20).width
    toolExpect(longW > shortW, "文字越长越宽（不换行）")
    let multiLineW = TextBoxRenderer.size(of: "短\n\(longTextLine)", family: "", size: 20).width
    toolExpectEqual(multiLineW, longW, "多行宽度 = 最长那一行（不自动换行）")
    toolExpect(!TextBoxRenderer.lines(of: longTextLine).isEmpty && TextBoxRenderer.lines(of: longTextLine).count == 1, "很长的单行也不会被拆行")

    let anchor = CGPoint(x: 100, y: 200)
    let emptyBox = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "", family: "", size: 20)
    toolExpect(emptyBox.width > 0 && emptyBox.height > 0, "空文本也有占位框（光标可见）")
    toolExpect(abs(emptyBox.maxY - anchor.y) < 0.001 && abs(emptyBox.minX - anchor.x) < 0.001,
               "框左上角 = 锚点（从锚点向右下扩）")
    let grown = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "\(longTextLine)\n第二行", family: "", size: 20)
    toolExpect(grown.width > emptyBox.width, "文字变长 → 向右扩")
    toolExpect(grown.height > emptyBox.height, "换行 → 向下扩")
    toolExpect(abs(grown.maxY - anchor.y) < 0.001 && abs(grown.minX - anchor.x) < 0.001, "扩的时候左上角不动")

    // MARK: 新标注形态 Equatable
    let textA = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "PingFang SC"),
                           color: .red, lineWidth: 24)
    let textB = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "PingFang SC"),
                           color: .red, lineWidth: 24)
    let textC = Annotation(shape: .text(rect: CGRect(x: 1, y: 2, width: 30, height: 40), text: "你好", fontFamily: "Helvetica"),
                           color: .red, lineWidth: 24)
    toolExpect(textA == textB, "文本标注 Equatable 相等")
    toolExpect(textA != textC, "字体不同不相等")

    let brushA = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]), color: .blue, lineWidth: 6)
    let brushB = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)]), color: .blue, lineWidth: 6)
    let brushC = Annotation(shape: .brush(points: [CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 5)]), color: .blue, lineWidth: 6)
    toolExpect(brushA == brushB, "画笔标注 Equatable 相等")
    toolExpect(brushA != brushC, "点不同不相等")

    let mosaicA = Annotation(shape: .mosaic(rect: CGRect(x: 0, y: 0, width: 20, height: 20)), color: .white, lineWidth: 12)
    let mosaicB = Annotation(shape: .mosaic(rect: CGRect(x: 0, y: 0, width: 20, height: 20)), color: .white, lineWidth: 12)
    let mosaicC = Annotation(shape: .mosaic(rect: CGRect(x: 0, y: 0, width: 20, height: 20)), color: .white, lineWidth: 8)
    toolExpect(mosaicA == mosaicB, "马赛克标注 Equatable 相等")
    toolExpect(mosaicA != mosaicC, "格子大小不同不相等")

    if toolFailures == 0 {
        print("✅ AnnotationTools \(toolChecks) 项断言全部通过")
    } else {
        print("❌ AnnotationTools \(toolFailures)/\(toolChecks) 项断言失败")
    }
    return toolFailures
}
