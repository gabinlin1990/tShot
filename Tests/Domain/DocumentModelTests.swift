import Cocoa

private let tb = TestBed("DocumentModelTests.swift")

// 二期数据模型单测：Annotation 稳定 id、AnnotationDocument 按 id 查找、ToolStyleStore 纯规则

func runDocumentModelTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let red = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    let green = NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)

    // MARK: 1) Annotation 稳定 id

    let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
    let a = Annotation(shape: .rectangle(rect), color: red, lineWidth: 2)
    let copy = a
    tb.expectEqual(copy.id, a.id, "值拷贝保留同一个 id")

    var edited = a
    edited.lineWidth = 3
    edited.color = blue
    tb.expectEqual(edited.id, a.id, "改属性后仍是同一个标注（id 不变）")
    tb.expect(edited != a, "改了内容 != 原标注")

    let twin = Annotation(shape: .rectangle(rect), color: red, lineWidth: 2)
    tb.expect(twin.id != a.id, "新建的同内容标注 id 不同")
    tb.expect(a == twin, "== 只比内容，不比 id（历史栈前后相同判断照常工作）")

    // 不透明度 / 文本装饰进入值相等；默认 1 / 全关保持旧行为
    tb.expectEqual(a.opacity, 1, "默认不透明度 = 1")
    tb.expectEqual(a.textDecoration, .none, "默认文本装饰 = 全关")
    var translucent = a
    translucent.opacity = 0.5
    tb.expect(translucent != a, "不透明度不同 → 值不等")
    var decorated = a
    decorated.textDecoration.background = true
    tb.expect(decorated != a, "文本装饰不同 → 值不等")
    var styled = a
    styled.lineStyle.dash = .dashed
    tb.expect(styled != a, "线型不同 → 值不等")
    tb.expectEqual(LineDashStyle.allCases, [.solid, .dashed, .dotted], "线型枚举顺序：实线 / 虚线 / 点线")
    tb.expectEqual(ArrowHeadStyle.allCases, [.single, .double], "箭头端数枚举顺序：单向 / 双向")
    tb.expectEqual(LineStyle.plain, LineStyle(dash: .solid, arrowHead: .single), "默认线型 = 实线 + 单向")
    tb.expectEqual(Annotation.clampedOpacity(0.1), 0.2, "不透明度下限夹到 0.2")
    tb.expectEqual(Annotation.clampedOpacity(5), 1, "不透明度上限夹到 1")
    tb.expectEqual(Annotation.clampedOpacity(.nan), 1, "非有限不透明度回退 1")
    tb.expectEqual(Annotation.opacityPresets, [1, 0.75, 0.5, 0.25], "不透明度档位 100/75/50/25%")
    tb.expectEqual(Annotation.opacityPercent(0.75), 75, "不透明度转显示百分比")
    tb.expectEqual(Annotation.opacityPercent(2), 100, "越界百分比按夹取后算")

    // MARK: 2) AnnotationDocument 按 id 查找（内容相同的两个标注也能分清）

    var doc = AnnotationDocument(selection: CGRect(x: 0, y: 0, width: 100, height: 100), annotations: [a, twin])
    tb.expectEqual(doc.index(of: a.id), 0, "按 id 找到 a（下标 0）")
    tb.expectEqual(doc.index(of: twin.id), 1, "按 id 找到内容相同的 twin（下标 1，不混淆）")
    tb.expect(doc.annotation(with: twin.id)?.id == twin.id, "annotation(with:) 返回对应标注")
    tb.expect(doc.contains(id: a.id), "contains 存在的 id")
    tb.expect(!doc.contains(id: UUID()), "contains 不存在的 id → false")
    tb.expect(doc.annotation(with: UUID()) == nil, "查不存在的 id → nil")

    // 删掉第一个后下标变了，但按 id 依然能找到 twin
    var docWithoutA = doc
    docWithoutA.annotations.removeFirst()
    tb.expectEqual(docWithoutA.index(of: twin.id), 0, "删除前面的标注后按 id 仍找到 twin（下标变 0）")
    tb.expect(!docWithoutA.contains(id: a.id), "被删掉的标注按 id 查不到了")

    // 文档快照进 HistoryStack：撤销 → 选中的标注不在文档里；重做 → 又在
    var history = HistoryStack<AnnotationDocument>()
    let before = doc
    doc.annotations.append(Annotation(shape: .arrow(from: .zero, to: CGPoint(x: 20, y: 20)), color: green, lineWidth: 2))
    let addedID = doc.annotations.last!.id
    history.commit(before: before, after: doc)
    let undoDoc = history.undo(current: doc)!
    tb.expect(!undoDoc.contains(id: addedID), "撤销后新加的标注不在文档里 → 视图据此清掉选中")
    let redoDoc = history.redo(current: undoDoc)!
    tb.expect(redoDoc.contains(id: addedID), "重做后新加的标注回来（同一 id）")

    // 整图变换也在文档快照里：重新框选 / 旋转翻转后撤销能把选区、标注与变换一起找回来
    var transformed = doc
    transformed.outputTransform.rotateClockwise()
    tb.expect(transformed != doc, "整图变换不同 → 文档快照不等")
    let reframed = AnnotationDocument(selection: CGRect(x: 1, y: 2, width: 30, height: 40),
                                      annotations: [], outputTransform: .identity)
    var reframeHistory = HistoryStack<AnnotationDocument>()
    reframeHistory.commit(before: transformed, after: reframed)
    let undoReframe = reframeHistory.undo(current: reframed)!
    tb.expectEqual(undoReframe.selection, transformed.selection, "撤销重新框选：选区恢复")
    tb.expect(undoReframe.contains(id: addedID), "撤销重新框选：旧标注恢复")
    tb.expect(undoReframe.outputTransform.quarterTurns == 1, "撤销重新框选：整图变换恢复")
    tb.expectEqual(undoReframe, transformed, "撤销重新框选：整份文档快照完全还原")

    // MARK: 2.5) 图层顺序（上移 / 下移一层）：单个 / 连续多选 / 不连续多选 / 边界不动

    func makeLayer(_ name: String) -> Annotation {
        Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)), color: red, lineWidth: 2)
    }
    let layerA = makeLayer("A"), layerB = makeLayer("B"), layerC = makeLayer("C"), layerD = makeLayer("D")
    let layers = [layerA, layerB, layerC, layerD]
    func names(_ list: [Annotation]) -> [String] {
        list.map { item in
            if item.id == layerA.id { return "A" }
            if item.id == layerB.id { return "B" }
            if item.id == layerC.id { return "C" }
            if item.id == layerD.id { return "D" }
            return "?"
        }
    }
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerA.id], move: .forward)),
                   ["B", "A", "C", "D"], "A 上移一层")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerD.id], move: .forward)),
                   ["A", "B", "C", "D"], "最顶层再上移不动")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerA.id], move: .backward)),
                   ["A", "B", "C", "D"], "最底层再下移不动")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerD.id], move: .backward)),
                   ["A", "B", "D", "C"], "D 下移一层")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerA.id, layerB.id], move: .forward)),
                   ["C", "A", "B", "D"], "连续多选 A+B 整体上移越过 C")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerC.id, layerD.id], move: .backward)),
                   ["A", "C", "D", "B"], "连续多选 C+D 整体下移越过 B")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [layerA.id, layerC.id], move: .forward)),
                   ["B", "A", "D", "C"], "不连续多选 A+C 各自上移一层（保持相对顺序）")
    tb.expectEqual(names(AnnotationDocument.reordered(layers, selectedIDs: [], move: .forward)),
                   ["A", "B", "C", "D"], "没选中任何标注 → 原样返回")

    // MARK: 3) ToolStyleStore：各工具独立属性

    var store = ToolStyleStore()
    tb.expectClose(store.style(for: .rectangle).lineWidth, 4, "方框默认线宽 4")
    tb.expectClose(store.style(for: .ellipse).lineWidth, 4, "椭圆默认线宽 4")
    tb.expectClose(store.style(for: .arrow).lineWidth, 4, "箭头默认线宽 4")
    tb.expectClose(store.style(for: .line).lineWidth, 4, "直线默认线宽 4")
    tb.expectClose(store.style(for: .brush).lineWidth, 6, "画笔默认线宽 6")
    tb.expectClose(store.style(for: .text).lineWidth, 24, "文本默认字号 24")
    tb.expectClose(store.style(for: .mosaic).lineWidth, 12, "马赛克默认格子 12")
    tb.expect(store.style(for: .mosaic).color.isEqual(NSColor.white), "马赛克默认白色")
    tb.expect(store.style(for: .rectangle).color.isEqual(ToolStyleStore.defaultColor), "方框默认主题红")
    tb.expect(store.style(for: .ellipse).color.isEqual(ToolStyleStore.defaultColor), "椭圆默认主题红")
    tb.expect(store.style(for: .line).color.isEqual(ToolStyleStore.defaultColor), "直线默认主题红")
    tb.expectEqual(ToolStyleStore.defaultStyles.count, 10, "10 种工具都有默认样式")
    tb.expectClose(store.style(for: .eraser).lineWidth, 24, "橡皮擦默认直径 24")
    tb.expectEqual(store.style(for: .text).opacity, 1, "文本默认不透明度 1")
    tb.expectEqual(store.style(for: .text).textDecoration, .none, "文本默认装饰全关")

    // 不透明度 / 文本装饰独立按工具记录
    tb.expectEqual(store.setOpacity(0.1, for: .rectangle), 0.2, "不透明度下限夹到 0.2")
    tb.expectEqual(store.setOpacity(9, for: .arrow), 1, "不透明度上限夹到 1")
    tb.expectEqual(store.setOpacity(0.5, for: .brush), 0.5, "不透明度 0.5 写回")
    tb.expectEqual(store.style(for: .brush).opacity, 0.5, "画笔记录了不透明度")
    tb.expectEqual(store.style(for: .rectangle).opacity, 0.2, "方框记录自己的不透明度")
    tb.expectEqual(store.style(for: .arrow).opacity, 1, "箭头记录自己的不透明度")
    let decorationAll = TextDecoration(background: true, border: true, shadow: true)
    store.setTextDecoration(decorationAll)
    tb.expectEqual(store.style(for: .text).textDecoration, decorationAll, "文本装饰写回文本工具")
    tb.expectEqual(store.style(for: .rectangle).textDecoration, .none, "文本装饰不影响方框工具")
    let adopted = Annotation(shape: .text(rect: rect, text: "x", fontFamily: "PingFang SC"),
                             color: blue, lineWidth: 30, opacity: 0.6,
                             textDecoration: TextDecoration(background: true, border: false, shadow: true))
    store.adopt(adopted)
    tb.expectEqual(store.style(for: .text).opacity, 0.6, "adopt 文本标注带走不透明度")
    tb.expectEqual(store.style(for: .text).textDecoration,
                   TextDecoration(background: true, border: false, shadow: true),
                   "adopt 文本标注带走文本装饰")
    store.setLineDash(.dashed, for: .arrow)
    store.setArrowHead(.double, for: .arrow)
    tb.expectEqual(store.style(for: .arrow).lineStyle, LineStyle(dash: .dashed, arrowHead: .double),
                   "箭头工具记录虚线 + 双向")
    tb.expectEqual(store.style(for: .line).lineStyle, .plain, "改箭头样式不影响直线工具")
    let adoptedArrow = Annotation(shape: .arrow(from: .zero, to: CGPoint(x: 20, y: 20)),
                                  color: red, lineWidth: 4,
                                  lineStyle: LineStyle(dash: .dotted, arrowHead: .double))
    store.adopt(adoptedArrow)
    tb.expectEqual(store.style(for: .arrow).lineStyle, LineStyle(dash: .dotted, arrowHead: .double),
                   "adopt 箭头标注带走线型与箭头端数")

    store.setColor(blue, for: .rectangle)
    tb.expect(store.style(for: .rectangle).color.isEqual(blue), "改方框颜色")
    tb.expect(store.style(for: .arrow).color.isEqual(ToolStyleStore.defaultColor), "改方框颜色不影响箭头（互不共用）")
    store.setColor(blue, for: .rectangle)
    tb.expect(store.style(for: .arrow).color.isEqual(ToolStyleStore.defaultColor), "再改一次仍不影响箭头")

    // 滑块范围按工具夹取：方框/箭头/画笔 1–20，文本 8–72，马赛克 4–40
    tb.expectEqual(store.setLineWidth(999, for: .rectangle), 20, "方框线宽夹在上限 20")
    tb.expectEqual(store.setLineWidth(0, for: .arrow), 1, "箭头线宽夹在下限 1")
    tb.expectEqual(store.setLineWidth(999, for: .brush), 20, "画笔线宽夹在上限 20")
    tb.expectEqual(store.setLineWidth(999, for: .text), 72, "文本字号夹在上限 72")
    tb.expectEqual(store.setLineWidth(0, for: .text), 8, "文本字号夹在下限 8")
    tb.expectEqual(store.setLineWidth(999, for: .mosaic), 40, "马赛克格子夹在上限 40")
    tb.expectEqual(store.setLineWidth(0, for: .mosaic), 4, "马赛克格子夹在下限 4")
    tb.expectEqual(store.setLineWidth(999, for: .ellipse), 20, "椭圆线宽夹在上限 20")
    tb.expectEqual(store.setLineWidth(0, for: .line), 1, "直线线宽夹在下限 1")
    tb.expectClose(store.style(for: .text).lineWidth, 8, "夹取后的值写回该工具")

    // MARK: 4) styleKind：选中标注 > 激活工具 > 上次用的工具

    var s = ToolStyleStore()
    tb.expectEqual(s.styleKind(selectedKind: nil, activeTool: nil), .rectangle, "都没有 → 默认上次工具（方框）")
    tb.expectEqual(s.styleKind(selectedKind: .text, activeTool: .arrow), .text, "选中标注的类型优先")
    tb.expectEqual(s.styleKind(selectedKind: nil, activeTool: .arrow), .arrow, "其次激活的工具")
    s.noteUsed(.brush)
    tb.expectEqual(s.styleKind(selectedKind: nil, activeTool: nil), .brush, "记过使用后，兜底回退到上次用的工具")
    tb.expectEqual(s.styleKind(selectedKind: .mosaic, activeTool: nil), .mosaic, "选中马赛克 → 马赛克优先于上次工具")

    // MARK: 5) adopt：把选中/刚画的标注属性记为该类型当前属性

    var st = ToolStyleStore()
    let textAnn = Annotation(
        shape: .text(rect: CGRect(x: 0, y: 0, width: 80, height: 24), text: "你好", fontFamily: "PingFang SC"),
        color: green,
        lineWidth: 30
    )
    st.adopt(textAnn)
    tb.expectEqual(st.lastTool, .text, "adopt 文本 → 上次工具 = 文本")
    tb.expectClose(st.style(for: .text).lineWidth, 30, "adopt 文本 → 字号 30 成为文本默认")
    tb.expect(st.style(for: .text).color.isEqual(green), "adopt 文本 → 颜色记入文本")
    tb.expectEqual(st.textFontFamily, "PingFang SC", "adopt 文本 → 字体家族跟随")
    tb.expectClose(st.style(for: .rectangle).lineWidth, 4, "adopt 文本不动方框的属性")

    let brushAnn = Annotation(shape: .brush(points: [.zero, CGPoint(x: 5, y: 5)]), color: blue, lineWidth: 9)
    st.adopt(brushAnn)
    tb.expectEqual(st.lastTool, .brush, "adopt 画笔 → 上次工具 = 画笔")
    tb.expectClose(st.style(for: .brush).lineWidth, 9, "adopt 画笔 → 线宽 9 记入画笔")
    tb.expectEqual(st.textFontFamily, "PingFang SC", "adopt 非文本不动字体家族")

    // 打码样式：默认马赛克；set 后切换；adopt 选中标注时跟随它的样式
    tb.expectEqual(st.redactionStyle, .mosaic, "打码样式默认马赛克")
    st.setRedactionStyle(.solidFill)
    tb.expectEqual(st.redactionStyle, .solidFill, "setRedactionStyle 生效")
    st.adopt(Annotation(shape: .redaction(rect: rect, style: .gaussianBlur), color: .white, lineWidth: 10))
    tb.expectEqual(st.redactionStyle, .gaussianBlur, "adopt 打码标注 → 样式跟随为高斯模糊")
    tb.expectEqual(st.lastTool, .mosaic, "adopt 打码标注 → 上次工具 = 打码")

    // 手动换字体
    st.setTextFontFamily("Menlo")
    tb.expectEqual(st.textFontFamily, "Menlo", "setTextFontFamily 生效")

    // kind(of:) 映射
    tb.expectEqual(ToolStyleStore.kind(of: a.shape), .rectangle, "rectangle → .rectangle")
    tb.expectEqual(ToolStyleStore.kind(of: .ellipse(rect: rect)), .ellipse, "ellipse → .ellipse")
    tb.expectEqual(ToolStyleStore.kind(of: .arrow(from: .zero, to: .zero)), .arrow, "arrow → .arrow")
    tb.expectEqual(ToolStyleStore.kind(of: .line(from: .zero, to: CGPoint(x: 10, y: 10))), .line, "line → .line")
    tb.expectEqual(ToolStyleStore.kind(of: .brush(points: [])), .brush, "brush → .brush")
    tb.expectEqual(ToolStyleStore.kind(of: textAnn.shape), .text, "text → .text")
    tb.expectEqual(ToolStyleStore.kind(of: .redaction(rect: rect, style: .mosaic)), .mosaic, "redaction(mosaic) → .mosaic")
    tb.expectEqual(ToolStyleStore.kind(of: .redaction(rect: rect, style: .gaussianBlur)), .mosaic,
                   "redaction(gaussianBlur) 同属马赛克工具")
    tb.expectEqual(ToolStyleStore.kind(of: .redaction(rect: rect, style: .solidFill)), .mosaic,
                   "redaction(solidFill) 同属马赛克工具")

    // 椭圆 / 直线的样式互相独立，也各自与方框 / 箭头独立
    let ellipseAnn = Annotation(shape: .ellipse(rect: rect), color: green, lineWidth: 6)
    st.adopt(ellipseAnn)
    tb.expectEqual(st.lastTool, .ellipse, "adopt 椭圆 → 上次工具 = 椭圆")
    tb.expectClose(st.style(for: .ellipse).lineWidth, 6, "adopt 椭圆 → 线宽 6 记入椭圆")
    tb.expect(st.style(for: .ellipse).color.isEqual(green), "adopt 椭圆 → 颜色记入椭圆")
    tb.expectClose(st.style(for: .rectangle).lineWidth, 4, "adopt 椭圆不动方框的属性")
    let lineAnn = Annotation(shape: .line(from: .zero, to: CGPoint(x: 10, y: 10)), color: blue, lineWidth: 8)
    st.adopt(lineAnn)
    tb.expectEqual(st.lastTool, .line, "adopt 直线 → 上次工具 = 直线")
    tb.expectClose(st.style(for: .line).lineWidth, 8, "adopt 直线 → 线宽 8 记入直线")
    tb.expectClose(st.style(for: .arrow).lineWidth, 4, "adopt 直线不动箭头的属性")
    tb.expectClose(ToolStyleStore.sliderRange(for: .ellipse).upperBound, 20, "椭圆滑块上限 20")
    tb.expectEqual(ToolStyleStore.sliderRange(for: .line).lowerBound, 1, "直线滑块下限 1")

    // MARK: 6) 默认文本字体：按系统语言挑（中文简/繁分开）
    tb.expectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-Hans-CN"]), "PingFang SC", "简体中文 → 苹方-简")
    tb.expectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-Hant-TW"]), "PingFang TC", "繁体中文（台湾）→ 苹方-繁")
    tb.expectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-HK"]), "PingFang TC", "繁体中文（香港）→ 苹方-繁")
    tb.expectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["ja-JP"]), "Hiragino Sans", "日文 → Hiragino Sans")
    tb.expectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["ko-KR"]), "Apple SD Gothic Neo", "韩文 → Apple SD Gothic Neo")
    let enFamily = ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["en-US"])
    tb.expect(!enFamily.isEmpty && !enFamily.hasPrefix("."), "英文环境 → 可用的系统字体家族（\(enFamily)）")
    tb.expectEqual(ToolStyleStore.defaultFontFamily, ToolStyleStore.systemDefaultFontFamily(), "defaultFontFamily 跟随本机系统语言")

    // sliderRange 边界
    tb.expectEqual(ToolStyleStore.sliderRange(for: .rectangle).upperBound, 20, "方框范围上限 20")
    tb.expectEqual(ToolStyleStore.sliderRange(for: .text).lowerBound, 8, "文本范围下限 8")
    tb.expectEqual(ToolStyleStore.sliderRange(for: .mosaic).upperBound, 40, "马赛克范围上限 40")

    // MARK: 7) CaptureDocument / Annotation Codable / OutputTransform Codable（历史可编辑文档）

    let gold = NSColor(srgbRed: 1.0, green: 0.8, blue: 0.0, alpha: 0.35)
    let textColor = NSColor(srgbRed: 0.1, green: 0.5, blue: 0.9, alpha: 1)
    let allShapes: [Annotation] = [
        Annotation(shape: .rectangle(CGRect(x: 1, y: 2, width: 30, height: 40)), color: red, lineWidth: 4),
        Annotation(shape: .ellipse(rect: CGRect(x: 3, y: 4, width: 20, height: 10)), color: blue, lineWidth: 5),
        Annotation(shape: .arrow(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 50, y: 60)), color: green, lineWidth: 3),
        Annotation(shape: .line(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 9, y: 9)), color: red, lineWidth: 2),
        Annotation(shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 6), CGPoint(x: 9, y: 2)]),
                   color: blue, lineWidth: 7),
        Annotation(shape: .highlighter(points: [CGPoint(x: 1, y: 5), CGPoint(x: 20, y: 5)]),
                   color: gold, lineWidth: 16),
        Annotation(shape: .text(rect: CGRect(x: 5, y: 6, width: 80, height: 30), text: "你好 tShot",
                                fontFamily: "PingFang SC"), color: textColor, lineWidth: 24),
        Annotation(shape: .step(center: CGPoint(x: 15, y: 15), number: 7), color: red, lineWidth: 32),
        Annotation(shape: .redaction(rect: CGRect(x: 10, y: 20, width: 40, height: 30), style: .mosaic), color: .white, lineWidth: 12)
    ]
    if let data = try? JSONEncoder().encode(allShapes),
       let decoded = try? JSONDecoder().decode([Annotation].self, from: data) {
        tb.expectEqual(decoded.count, allShapes.count, "标注 Codable 往返条数一致")
        tb.expect(decoded.map(\.id) == allShapes.map(\.id), "标注 Codable 保留稳定 id")
        for index in allShapes.indices {
            tb.expectEqual(decoded[index].shape, allShapes[index].shape, "标注形态 \(index) 往返一致")
            tb.expectClose(decoded[index].lineWidth, allShapes[index].lineWidth, "标注线宽 \(index) 往返一致")
            let a = decoded[index].color.usingColorSpace(.sRGB)
            let b = allShapes[index].color.usingColorSpace(.sRGB)
            tb.expect(a != nil && b != nil
                        && abs((a?.redComponent ?? 0) - (b?.redComponent ?? 0)) < 0.001
                        && abs((a?.greenComponent ?? 0) - (b?.greenComponent ?? 0)) < 0.001
                        && abs((a?.blueComponent ?? 0) - (b?.blueComponent ?? 0)) < 0.001
                        && abs((a?.alphaComponent ?? 0) - (b?.alphaComponent ?? 0)) < 0.001,
                      "标注颜色 \(index) 往返一致（sRGB 分量）")
        }
    } else {
        tb.expect(false, "标注 Codable 往返编码 / 解码失败")
    }
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data("{}".utf8))) == nil,
              "标注缺字段 → 解码失败（不崩）")
    tb.expect((try? JSONDecoder().decode(Annotation.self,
                                        from: Data(#"{"shape":{"kind":"arrow"},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":2}"#.utf8))) == nil,
              "标注形态缺必要关联值 → 解码失败（不崩）")

    // Annotation 形态 / 尺寸 / 标量校验：负值、越界、非有限、坏序号一律拒绝解码；构造处收口标量
    let badLineWidthAnnotation = #"{"shape":{"kind":"rectangle","rect":[[0,0],[10,10]]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":%@"}"#
    for badWidth in ["-4", "0", "9999"] {
        let json = String(format: badLineWidthAnnotation, badWidth)
        tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(json.utf8))) == nil,
                  "非法 lineWidth \(badWidth) → 解码失败")
    }
    let negativeRectJSON = #"{"shape":{"kind":"rectangle","rect":[[0,0],[-10,10]]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":4}"#
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(negativeRectJSON.utf8))) == nil,
              "rect 负宽 → 解码失败")
    let negativeTextRectJSON = #"{"shape":{"kind":"text","rect":[[0,0],[10,-2]],"text":"x","fontFamily":"Menlo"},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":24}"#
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(negativeTextRectJSON.utf8))) == nil,
              "文本 rect 负高 → 解码失败")
    let negativeRedactionJSON = #"{"shape":{"kind":"redaction","rect":[[0,0],[10,10]],"style":"mosaic"},"color":{"r":1,"g":1,"b":1,"a":1},"lineWidth":-12}"#
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(negativeRedactionJSON.utf8))) == nil,
              "打码负 lineWidth → 解码失败")
    let badStepNumberJSON = #"{"shape":{"kind":"step","center":[5,5],"number":0},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":32}"#
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(badStepNumberJSON.utf8))) == nil,
              "序号 0 → 解码失败")
    let badStepCenterJSON = #"{"shape":{"kind":"step","center":[5],"number":1},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":32}"#
    tb.expect((try? JSONDecoder().decode(Annotation.self, from: Data(badStepCenterJSON.utf8))) == nil,
              "序号中心点缺分量 → 解码失败")
    let clampedOpacityJSON = #"{"shape":{"kind":"rectangle","rect":[[0,0],[10,10]]},"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":4,"opacity":-5}"#
    let clampedOpacityAnnotation = try? JSONDecoder().decode(Annotation.self, from: Data(clampedOpacityJSON.utf8))
    tb.expectEqual(clampedOpacityAnnotation?.opacity, 0.2, "负 opacity 解码夹到下限 0.2")

    let nanWidthAnnotation = Annotation(shape: .rectangle(rect), color: red, lineWidth: .nan)
    tb.expectEqual(nanWidthAnnotation.lineWidth, Annotation.minLineWidth, "构造 lineWidth NaN → 回退下限 1")
    tb.expectEqual(Annotation(shape: .rectangle(rect), color: red, lineWidth: -3).lineWidth,
                   Annotation.minLineWidth, "构造负 lineWidth → 钳到下限 1")
    tb.expectEqual(Annotation(shape: .rectangle(rect), color: red, lineWidth: 9999).lineWidth,
                   Annotation.maxLineWidth, "构造超大 lineWidth → 钳到上限 512")
    tb.expectEqual(Annotation(shape: .rectangle(rect), color: red, lineWidth: 4, opacity: .nan).opacity,
                   1, "构造 opacity NaN → 回退 1")
    tb.expectEqual(Annotation(shape: .rectangle(rect), color: red, lineWidth: 4, opacity: -2).opacity,
                   0.2, "构造负 opacity → 钳到下限 0.2")
    tb.expect(nanWidthAnnotation.isValid, "构造后标量已收口，isValid = true")
    let nanPointAnnotation = Annotation(
        shape: .brush(points: [CGPoint(x: CGFloat.nan, y: 0)]), color: red, lineWidth: 6
    )
    tb.expect(!nanPointAnnotation.isValid, "画笔点 NaN → isValid = false")
    tb.expect((try? JSONEncoder().encode(nanPointAnnotation)) == nil, "含 NaN 点的标注编码失败（不写入坏数据）")
    let badStepAnnotation = Annotation(shape: .step(center: .zero, number: 0), color: red, lineWidth: 32)
    tb.expect(!badStepAnnotation.isValid, "序号 0 → isValid = false")
    tb.expect((try? JSONEncoder().encode(badStepAnnotation)) == nil, "坏序号标注编码失败")
    let negativeRectAnnotation = Annotation(
        shape: .rectangle(CGRect(x: 0, y: 0, width: -10, height: 10)), color: red, lineWidth: 4
    )
    tb.expect(!negativeRectAnnotation.isValid, "负宽 rect → isValid = false")
    tb.expect((try? JSONEncoder().encode(negativeRectAnnotation)) == nil, "负宽 rect 标注编码失败")
    let emptyTextAnnotation = Annotation(
        shape: .text(rect: rect, text: "", fontFamily: ""), color: red, lineWidth: 24
    )
    tb.expect(emptyTextAnnotation.isValid, "空文本 / 空字体标注仍合法（历史空文本占位兼容）")

    // OutputTransform Codable：8 个状态往返 + 越界归一化 + 缺字段默认 identity
    var transformList: [OutputTransform] = []
    for turns in 0..<4 {
        for flipped in [false, true] {
            transformList.append(OutputTransform(quarterTurns: turns, flippedHorizontally: flipped))
        }
    }
    if let data = try? JSONEncoder().encode(transformList),
       let decoded = try? JSONDecoder().decode([OutputTransform].self, from: data) {
        tb.expectEqual(decoded, transformList, "OutputTransform 8 个状态 Codable 往返一致")
    } else {
        tb.expect(false, "OutputTransform Codable 往返失败")
    }
    let badTransform = try? JSONDecoder().decode(OutputTransform.self,
                                                 from: Data(#"{"quarterTurns":7,"flippedHorizontally":true}"#.utf8))
    tb.expectEqual(badTransform, OutputTransform(quarterTurns: 3, flippedHorizontally: true),
                   "OutputTransform 解码越界圈数 → 归一化到 0...3")
    let emptyTransform = try? JSONDecoder().decode(OutputTransform.self, from: Data("{}".utf8))
    tb.expectEqual(emptyTransform, .identity, "OutputTransform 缺字段 → identity")

    // CaptureDocument：合法文档编码 / 解码往返；非法几何 / 版本 / 源文件名拒绝
    let captureDoc = CaptureDocument(sourceFileName: "abc.source.png",
                              sourcePixelWidth: 300, sourcePixelHeight: 200,
                              canvasSize: CGSize(width: 150, height: 100),
                              selection: CGRect(x: 10, y: 12, width: 80, height: 60),
                              annotations: allShapes,
                              transform: OutputTransform(quarterTurns: 1, flippedHorizontally: true))
    if let data = CaptureDocument.encode(captureDoc), let decoded = CaptureDocument.decode(from: data) {
        tb.expectEqual(decoded, captureDoc, "CaptureDocument 编码 / 解码往返一致")
        tb.expectEqual(decoded.annotations.map(\.id), allShapes.map(\.id), "文档标注 id 稳定往返")
        tb.expectEqual(decoded.canvasSize, CGSize(width: 150, height: 100), "文档画布尺寸往返")
    } else {
        tb.expect(false, "CaptureDocument 编解码失败")
    }
    var badVersion = captureDoc
    badVersion.version = 2
    tb.expect(CaptureDocument.encode(badVersion) == nil, "未知版本文档不能编码")
    if let raw = try? JSONEncoder().encode(badVersion) {
        tb.expect(CaptureDocument.decode(from: raw) == nil, "未知版本文档解码 → nil")
    }
    var badSelection = captureDoc
    badSelection.selection = CGRect(x: -500, y: -500, width: 10, height: 10)
    tb.expect(CaptureDocument.encode(badSelection) == nil, "选区完全在画布外 → 非法")
    var zeroCanvas = captureDoc
    zeroCanvas.canvasWidth = 0
    tb.expect(CaptureDocument.encode(zeroCanvas) == nil, "画布尺寸为 0 → 非法")
    var badSourceName = captureDoc
    badSourceName.sourceFileName = "../escape.png"
    tb.expect(CaptureDocument.encode(badSourceName) == nil, "源图文件名带路径 → 非法")
    tb.expect(CaptureDocument.decode(from: Data("not json".utf8)) == nil, "非 JSON → 文档解码 nil")
    tb.expect(CaptureDocument.decode(from: nil) == nil, "空数据 → 文档解码 nil")

    // CaptureDocumentDraft：是否干净全画布（决定源图可否引用成品）
    let fullDraft = CaptureDocumentDraft(canvasSize: CGSize(width: 100, height: 80),
                                         selection: CGRect(x: 0, y: 0, width: 100, height: 80),
                                         annotations: [], transform: .identity)
    tb.expect(fullDraft.isPristineFullCanvas, "全画布 + 无标注 + 无变换 → 干净")
        var croppedDraft = fullDraft
    croppedDraft.selection = CGRect(x: 5, y: 5, width: 50, height: 40)
    tb.expect(!croppedDraft.isPristineFullCanvas, "裁剪过的草稿不算干净")
    // 整屏源图裁一块的草稿 / 全局点 → 屏幕视图坐标
    let local = CaptureDocumentDraft.screenLocalSelection(
        globalRect: CGRect(x: 1512, y: -100, width: 40, height: 30),
        screenFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    tb.expectEqual(local, CGRect(x: 72, y: -100, width: 40, height: 30), "第二块屏选区换算到本屏视图坐标")
    let regionDraft = CaptureDocumentDraft.fullScreenRegion(canvasSize: CGSize(width: 200, height: 100),
                                                            selection: CGRect(x: 10, y: 10, width: 50, height: 40))
    tb.expectEqual(regionDraft.annotations, [], "整屏裁块草稿无标注")
    tb.expectEqual(regionDraft.transform, .identity, "整屏裁块草稿无变换")
    tb.expect(!regionDraft.isPristineFullCanvas, "整屏裁块草稿不是全画布")
    tb.expectEqual(CaptureDocumentDraft.fullScreenRegion(canvasSize: CGSize(width: 30, height: 18),
                                                         selection: CGRect(x: 0, y: 0, width: 30, height: 18))
                    .isPristineFullCanvas, true, "全屏裁全画布草稿仍是干净全画布")
    var annotatedDraft = fullDraft
    annotatedDraft.annotations = [allShapes[0]]
    tb.expect(!annotatedDraft.isPristineFullCanvas, "有标注的草稿不算干净")
    var rotatedDraft = fullDraft
    rotatedDraft.transform = OutputTransform(quarterTurns: 1)
    tb.expect(!rotatedDraft.isPristineFullCanvas, "有变换的草稿不算干净")

    // MARK: 8) 标注几何映射 / 跨屏拼接画布坐标换算（合成底图可编辑文档用）

    let move = CGAffineTransform(translationX: 10, y: -4)
    let scaleBy2 = CGAffineTransform(scaleX: 2, y: 2)
    let rectAnnotation = Annotation(shape: .rectangle(CGRect(x: 1, y: 2, width: 10, height: 20)),
                                    color: red, lineWidth: 5)
    let scaledRect = rectAnnotation.mapped(by: scaleBy2)
    tb.expectEqual(scaledRect.id, rectAnnotation.id, "mapped 保留稳定 id")
    tb.expectEqual(scaledRect.shape, .rectangle(CGRect(x: 2, y: 4, width: 20, height: 40)),
                   "mapped 缩放几何")
    tb.expectEqual(scaledRect.lineWidth, 5, "mapped 不缩线宽（画布点与视图点同尺度）")
    tb.expect(scaledRect.color.isEqual(red), "mapped 保留颜色")

    let mapCases: [(Annotation, Annotation.Shape)] = [
        (Annotation(shape: .rectangle(CGRect(x: 1, y: 2, width: 10, height: 20)), color: red, lineWidth: 4),
         .rectangle(CGRect(x: 11, y: -2, width: 10, height: 20))),
        (Annotation(shape: .ellipse(rect: CGRect(x: 3, y: 4, width: 20, height: 10)), color: blue, lineWidth: 5),
         .ellipse(rect: CGRect(x: 13, y: 0, width: 20, height: 10))),
        (Annotation(shape: .arrow(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 50, y: 60)), color: green, lineWidth: 3),
         .arrow(from: CGPoint(x: 11, y: -3), to: CGPoint(x: 60, y: 56))),
        (Annotation(shape: .line(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 9, y: 9)), color: red, lineWidth: 2),
         .line(from: CGPoint(x: 12, y: -2), to: CGPoint(x: 19, y: 5))),
        (Annotation(shape: .brush(points: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 6)]), color: blue, lineWidth: 7),
         .brush(points: [CGPoint(x: 10, y: -4), CGPoint(x: 14, y: 2)])),
        (Annotation(shape: .highlighter(points: [CGPoint(x: 1, y: 5), CGPoint(x: 20, y: 5)]),
                    color: gold, lineWidth: 16),
         .highlighter(points: [CGPoint(x: 11, y: 1), CGPoint(x: 30, y: 1)])),
        (Annotation(shape: .text(rect: CGRect(x: 5, y: 6, width: 80, height: 30), text: "你好",
                                 fontFamily: "PingFang SC"), color: textColor, lineWidth: 24),
         .text(rect: CGRect(x: 15, y: 2, width: 80, height: 30), text: "你好", fontFamily: "PingFang SC")),
        (Annotation(shape: .step(center: CGPoint(x: 15, y: 15), number: 7), color: red, lineWidth: 32),
         .step(center: CGPoint(x: 25, y: 11), number: 7)),
        (Annotation(shape: .redaction(rect: CGRect(x: 10, y: 20, width: 40, height: 30), style: .mosaic),
                    color: .white, lineWidth: 12),
         .redaction(rect: CGRect(x: 20, y: 16, width: 40, height: 30), style: .mosaic))
    ]
    for (index, item) in mapCases.enumerated() {
        let mapped = item.0.mapped(by: move)
        tb.expectEqual(mapped.shape, item.1, "mapped 平移形态 \(index)")
        tb.expectEqual(mapped.id, item.0.id, "mapped 平移保留 id \(index)")
        tb.expectEqual(mapped.lineWidth, item.0.lineWidth, "mapped 平移保留 lineWidth \(index)")
        tb.expect(mapped.color.isEqual(item.0.color), "mapped 平移保留颜色 \(index)")
    }

    // 跨屏拼接：视图点 → 拼接画布点（水平 2x 两块 / 垂直排列 / 未知块 / 零选区 / 零 scale）
    let horizontalPlan = CrossScreenCombine.Plan(
        canvasSize: CGSize(width: 800, height: 400), scale: 2,
        placed: [
            CrossScreenCombine.Placed(imageIndex: 0,
                                      placement: CGRect(x: 0, y: 0, width: 400, height: 200),
                                      targetPixelSize: CGSize(width: 400, height: 200)),
            CrossScreenCombine.Placed(imageIndex: 1,
                                      placement: CGRect(x: 400, y: 0, width: 400, height: 200),
                                      targetPixelSize: CGSize(width: 400, height: 200))
        ]
    )
    tb.expectEqual(CrossScreenCombine.canvasPointSize(of: horizontalPlan), CGSize(width: 400, height: 200),
                   "拼接画布点尺寸 = 像素 ÷ scale")
    tb.expectEqual(CrossScreenCombine.canvasPointSize(
        of: CrossScreenCombine.Plan(canvasSize: CGSize(width: 10, height: 10), scale: 0, placed: [])),
                   .zero, "scale 0 → 画布点尺寸 .zero")
    if let leftTf = CrossScreenCombine.viewToCanvasTransform(
        plan: horizontalPlan, imageIndex: 0, viewRect: CGRect(x: 10, y: 20, width: 100, height: 50)
    ),
       let rightTf = CrossScreenCombine.viewToCanvasTransform(
        plan: horizontalPlan, imageIndex: 1, viewRect: CGRect(x: 5, y: 6, width: 80, height: 40)
    ) {
        tb.expectEqual(CGPoint(x: 10, y: 20).applying(leftTf), CGPoint(x: 0, y: 100),
                       "左块选区左下 → 画布 (0,100)")
        tb.expectEqual(CGPoint(x: 110, y: 70).applying(leftTf), CGPoint(x: 200, y: 200),
                       "左块选区右上 → 画布 (200,200)")
        tb.expectEqual(CGPoint(x: 5, y: 6).applying(rightTf), CGPoint(x: 200, y: 100),
                       "右块选区左下 → 画布 (200,100)")
        tb.expectEqual(CGPoint(x: 85, y: 46).applying(rightTf), CGPoint(x: 400, y: 200),
                       "右块选区右上 → 画布 (400,200)")
        let mapped = CrossScreenCombine.canvasAnnotations(
            [Annotation(shape: .rectangle(CGRect(x: 10, y: 20, width: 100, height: 50)),
                        color: red, lineWidth: 4)],
            plan: horizontalPlan, imageIndex: 0, viewRect: CGRect(x: 10, y: 20, width: 100, height: 50)
        )
        tb.expectEqual(mapped?.first?.shape, .rectangle(CGRect(x: 0, y: 100, width: 200, height: 100)),
                       "跨屏标注换算到画布选区（线宽保持 4）")
        tb.expectEqual(mapped?.first?.lineWidth, 4, "跨屏标注换算线宽不变")
    } else {
        tb.expect(false, "水平拼接画布变换生成失败")
    }
    tb.expect(CrossScreenCombine.viewToCanvasTransform(
        plan: horizontalPlan, imageIndex: 9, viewRect: CGRect(x: 0, y: 0, width: 10, height: 10)) == nil,
              "未知块下标 → 变换 nil")
    tb.expect(CrossScreenCombine.viewToCanvasTransform(
        plan: horizontalPlan, imageIndex: 0, viewRect: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil,
              "零宽选区 → 变换 nil")

    let verticalPlan = CrossScreenCombine.Plan(
        canvasSize: CGSize(width: 400, height: 800), scale: 2,
        placed: [
            CrossScreenCombine.Placed(imageIndex: 0,
                                      placement: CGRect(x: 0, y: 0, width: 400, height: 400),
                                      targetPixelSize: CGSize(width: 400, height: 400)),
            CrossScreenCombine.Placed(imageIndex: 1,
                                      placement: CGRect(x: 0, y: 400, width: 400, height: 400),
                                      targetPixelSize: CGSize(width: 400, height: 400))
        ]
    )
    if let topTf = CrossScreenCombine.viewToCanvasTransform(
        plan: verticalPlan, imageIndex: 0, viewRect: CGRect(x: 10, y: 20, width: 100, height: 80)
    ),
       let bottomTf = CrossScreenCombine.viewToCanvasTransform(
        plan: verticalPlan, imageIndex: 1, viewRect: CGRect(x: 10, y: 20, width: 100, height: 80)
    ) {
        tb.expectEqual(CGPoint(x: 10, y: 20).applying(topTf), CGPoint(x: 0, y: 200),
                       "垂直上块选区左下 → 画布上半 (0,200)")
        tb.expectEqual(CGPoint(x: 110, y: 100).applying(topTf), CGPoint(x: 200, y: 400),
                       "垂直上块选区右上 → 画布顶 (200,400)")
        tb.expectEqual(CGPoint(x: 10, y: 20).applying(bottomTf), CGPoint(x: 0, y: 0),
                       "垂直下块选区左下 → 画布原点 (0,0)")
        tb.expectEqual(CGPoint(x: 110, y: 100).applying(bottomTf), CGPoint(x: 200, y: 200),
                       "垂直下块选区右上 → 画布中缝 (200,200)")
    } else {
        tb.expect(false, "垂直拼接画布变换生成失败")
    }

    if tb.failures == 0 {
        print("✅ DocumentModel \(tb.checks) 项断言全部通过")
    } else {
        print("❌ DocumentModel \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
