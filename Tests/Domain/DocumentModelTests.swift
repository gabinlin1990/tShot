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

    if tb.failures == 0 {
        print("✅ DocumentModel \(tb.checks) 项断言全部通过")
    } else {
        print("❌ DocumentModel \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
