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

    // MARK: 文本按框宽自动换行（宽度越窄 → 行数越多 → 高度越大）
    let longText = String(repeating: "这是一段用来测试自动换行的长中文文本，", count: 4)
    let narrow = TextBoxRenderer.suggestedHeight(text: longText, family: "", size: 20, width: 120)
    let wide = TextBoxRenderer.suggestedHeight(text: longText, family: "", size: 20, width: 600)
    toolExpect(narrow > wide, "窄框换行更多，高度更大（\(narrow) > \(wide)）")

    let singleLine = TextBoxRenderer.suggestedHeight(text: "一行", family: "", size: 20, width: 600)
    let shortText = TextBoxRenderer.suggestedHeight(text: "短", family: "", size: 20, width: 600)
    toolExpectEqual(shortText, singleLine, "短文本任意宽度都只占一行的高度")
    toolExpect(wide >= singleLine * 2, "长文本即使在 600 宽也要换行（至少两行）")
    toolExpect(TextBoxRenderer.suggestedHeight(text: "", family: "", size: 20, width: 100) == 0, "空文本高度 0")
    toolExpect(TextBoxRenderer.suggestedHeight(text: "有字", family: "", size: 20, width: 0) == 0, "宽度 0 高度 0")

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
