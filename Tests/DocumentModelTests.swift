import Cocoa

// 二期数据模型单测：Annotation 稳定 id、AnnotationDocument 按 id 查找、ToolStyleStore 纯规则
private var docFailures = 0
private var docChecks = 0

private func dExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    docChecks += 1
    if !condition {
        docFailures += 1
        print("  ✗ DocumentModelTests.swift:\(line)  \(message)")
    }
}

private func dExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    dExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func dExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String, line: Int = #line) {
    dExpect(abs(actual - expected) < 0.0001, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runDocumentModelTests() -> Int {
    docFailures = 0
    docChecks = 0

    let red = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
    let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    let green = NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)

    // MARK: 1) Annotation 稳定 id

    let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
    let a = Annotation(shape: .rectangle(rect), color: red, lineWidth: 2)
    let copy = a
    dExpectEqual(copy.id, a.id, "值拷贝保留同一个 id")

    var edited = a
    edited.lineWidth = 3
    edited.color = blue
    dExpectEqual(edited.id, a.id, "改属性后仍是同一个标注（id 不变）")
    dExpect(edited != a, "改了内容 != 原标注")

    let twin = Annotation(shape: .rectangle(rect), color: red, lineWidth: 2)
    dExpect(twin.id != a.id, "新建的同内容标注 id 不同")
    dExpect(a == twin, "== 只比内容，不比 id（历史栈前后相同判断照常工作）")

    // MARK: 2) AnnotationDocument 按 id 查找（内容相同的两个标注也能分清）

    var doc = AnnotationDocument(selection: CGRect(x: 0, y: 0, width: 100, height: 100), annotations: [a, twin])
    dExpectEqual(doc.index(of: a.id), 0, "按 id 找到 a（下标 0）")
    dExpectEqual(doc.index(of: twin.id), 1, "按 id 找到内容相同的 twin（下标 1，不混淆）")
    dExpect(doc.annotation(with: twin.id)?.id == twin.id, "annotation(with:) 返回对应标注")
    dExpect(doc.contains(id: a.id), "contains 存在的 id")
    dExpect(!doc.contains(id: UUID()), "contains 不存在的 id → false")
    dExpect(doc.annotation(with: UUID()) == nil, "查不存在的 id → nil")

    // 删掉第一个后下标变了，但按 id 依然能找到 twin
    var docWithoutA = doc
    docWithoutA.annotations.removeFirst()
    dExpectEqual(docWithoutA.index(of: twin.id), 0, "删除前面的标注后按 id 仍找到 twin（下标变 0）")
    dExpect(!docWithoutA.contains(id: a.id), "被删掉的标注按 id 查不到了")

    // 文档快照进 HistoryStack：撤销 → 选中的标注不在文档里；重做 → 又在
    var history = HistoryStack<AnnotationDocument>()
    let before = doc
    doc.annotations.append(Annotation(shape: .arrow(from: .zero, to: CGPoint(x: 20, y: 20)), color: green, lineWidth: 2))
    let addedID = doc.annotations.last!.id
    history.commit(before: before, after: doc)
    let undoDoc = history.undo(current: doc)!
    dExpect(!undoDoc.contains(id: addedID), "撤销后新加的标注不在文档里 → 视图据此清掉选中")
    let redoDoc = history.redo(current: undoDoc)!
    dExpect(redoDoc.contains(id: addedID), "重做后新加的标注回来（同一 id）")

    // MARK: 3) ToolStyleStore：各工具独立属性

    var store = ToolStyleStore()
    dExpectClose(store.style(for: .rectangle).lineWidth, 4, "方框默认线宽 4")
    dExpectClose(store.style(for: .arrow).lineWidth, 4, "箭头默认线宽 4")
    dExpectClose(store.style(for: .brush).lineWidth, 6, "画笔默认线宽 6")
    dExpectClose(store.style(for: .text).lineWidth, 24, "文本默认字号 24")
    dExpectClose(store.style(for: .mosaic).lineWidth, 12, "马赛克默认格子 12")
    dExpect(store.style(for: .mosaic).color.isEqual(NSColor.white), "马赛克默认白色")
    dExpect(store.style(for: .rectangle).color.isEqual(ToolStyleStore.defaultColor), "方框默认主题红")

    store.setColor(blue, for: .rectangle)
    dExpect(store.style(for: .rectangle).color.isEqual(blue), "改方框颜色")
    dExpect(store.style(for: .arrow).color.isEqual(ToolStyleStore.defaultColor), "改方框颜色不影响箭头（互不共用）")
    store.setColor(blue, for: .rectangle)
    dExpect(store.style(for: .arrow).color.isEqual(ToolStyleStore.defaultColor), "再改一次仍不影响箭头")

    // 滑块范围按工具夹取：方框/箭头/画笔 1–20，文本 8–72，马赛克 4–40
    dExpectEqual(store.setLineWidth(999, for: .rectangle), 20, "方框线宽夹在上限 20")
    dExpectEqual(store.setLineWidth(0, for: .arrow), 1, "箭头线宽夹在下限 1")
    dExpectEqual(store.setLineWidth(999, for: .brush), 20, "画笔线宽夹在上限 20")
    dExpectEqual(store.setLineWidth(999, for: .text), 72, "文本字号夹在上限 72")
    dExpectEqual(store.setLineWidth(0, for: .text), 8, "文本字号夹在下限 8")
    dExpectEqual(store.setLineWidth(999, for: .mosaic), 40, "马赛克格子夹在上限 40")
    dExpectEqual(store.setLineWidth(0, for: .mosaic), 4, "马赛克格子夹在下限 4")
    dExpectClose(store.style(for: .text).lineWidth, 8, "夹取后的值写回该工具")

    // MARK: 4) styleKind：选中标注 > 激活工具 > 上次用的工具

    var s = ToolStyleStore()
    dExpectEqual(s.styleKind(selectedKind: nil, activeTool: nil), .rectangle, "都没有 → 默认上次工具（方框）")
    dExpectEqual(s.styleKind(selectedKind: .text, activeTool: .arrow), .text, "选中标注的类型优先")
    dExpectEqual(s.styleKind(selectedKind: nil, activeTool: .arrow), .arrow, "其次激活的工具")
    s.noteUsed(.brush)
    dExpectEqual(s.styleKind(selectedKind: nil, activeTool: nil), .brush, "记过使用后，兜底回退到上次用的工具")
    dExpectEqual(s.styleKind(selectedKind: .mosaic, activeTool: nil), .mosaic, "选中马赛克 → 马赛克优先于上次工具")

    // MARK: 5) adopt：把选中/刚画的标注属性记为该类型当前属性

    var st = ToolStyleStore()
    let textAnn = Annotation(
        shape: .text(rect: CGRect(x: 0, y: 0, width: 80, height: 24), text: "你好", fontFamily: "PingFang SC"),
        color: green,
        lineWidth: 30
    )
    st.adopt(textAnn)
    dExpectEqual(st.lastTool, .text, "adopt 文本 → 上次工具 = 文本")
    dExpectClose(st.style(for: .text).lineWidth, 30, "adopt 文本 → 字号 30 成为文本默认")
    dExpect(st.style(for: .text).color.isEqual(green), "adopt 文本 → 颜色记入文本")
    dExpectEqual(st.textFontFamily, "PingFang SC", "adopt 文本 → 字体家族跟随")
    dExpectClose(st.style(for: .rectangle).lineWidth, 4, "adopt 文本不动方框的属性")

    let brushAnn = Annotation(shape: .brush(points: [.zero, CGPoint(x: 5, y: 5)]), color: blue, lineWidth: 9)
    st.adopt(brushAnn)
    dExpectEqual(st.lastTool, .brush, "adopt 画笔 → 上次工具 = 画笔")
    dExpectClose(st.style(for: .brush).lineWidth, 9, "adopt 画笔 → 线宽 9 记入画笔")
    dExpectEqual(st.textFontFamily, "PingFang SC", "adopt 非文本不动字体家族")

    // 手动换字体
    st.setTextFontFamily("Menlo")
    dExpectEqual(st.textFontFamily, "Menlo", "setTextFontFamily 生效")

    // kind(of:) 映射
    dExpectEqual(ToolStyleStore.kind(of: a.shape), .rectangle, "rectangle → .rectangle")
    dExpectEqual(ToolStyleStore.kind(of: .arrow(from: .zero, to: .zero)), .arrow, "arrow → .arrow")
    dExpectEqual(ToolStyleStore.kind(of: .brush(points: [])), .brush, "brush → .brush")
    dExpectEqual(ToolStyleStore.kind(of: textAnn.shape), .text, "text → .text")
    dExpectEqual(ToolStyleStore.kind(of: .mosaic(rect: rect)), .mosaic, "mosaic → .mosaic")

    // MARK: 6) 默认文本字体：按系统语言挑（中文简/繁分开）
    dExpectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-Hans-CN"]), "PingFang SC", "简体中文 → 苹方-简")
    dExpectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-Hant-TW"]), "PingFang TC", "繁体中文（台湾）→ 苹方-繁")
    dExpectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["zh-HK"]), "PingFang TC", "繁体中文（香港）→ 苹方-繁")
    dExpectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["ja-JP"]), "Hiragino Sans", "日文 → Hiragino Sans")
    dExpectEqual(ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["ko-KR"]), "Apple SD Gothic Neo", "韩文 → Apple SD Gothic Neo")
    let enFamily = ToolStyleStore.systemDefaultFontFamily(preferredLanguages: ["en-US"])
    dExpect(!enFamily.isEmpty && !enFamily.hasPrefix("."), "英文环境 → 可用的系统字体家族（\(enFamily)）")
    dExpectEqual(ToolStyleStore.defaultFontFamily, ToolStyleStore.systemDefaultFontFamily(), "defaultFontFamily 跟随本机系统语言")

    // sliderRange 边界
    dExpectEqual(ToolStyleStore.sliderRange(for: .rectangle).upperBound, 20, "方框范围上限 20")
    dExpectEqual(ToolStyleStore.sliderRange(for: .text).lowerBound, 8, "文本范围下限 8")
    dExpectEqual(ToolStyleStore.sliderRange(for: .mosaic).upperBound, 40, "马赛克范围上限 40")

    if docFailures == 0 {
        print("✅ DocumentModel \(docChecks) 项断言全部通过")
    } else {
        print("❌ DocumentModel \(docFailures)/\(docChecks) 项断言失败")
    }
    return docFailures
}
