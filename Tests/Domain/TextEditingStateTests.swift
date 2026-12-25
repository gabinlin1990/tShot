import Cocoa

private let tb = TestBed("TextEditingStateTests.swift")

// 文本框原位编辑的值状态（TextEditingState）单测：
// 默认值 / 按内容算自动尺寸框 / 选区夹取 / 结束编辑复位范围 / 进入编辑的属性解析 / 值语义。
// 期望值都直接对 TextBoxRenderer 与重构前 `SelectionView` 的算法求，保证行为逐条一致。

/// 跑文本编辑状态单测，返回失败断言数（0 = 全过）
func runTextEditingStateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let red = NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1)
    let green = NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)

    // MARK: 默认值（= 重构前 SelectionView 六个字段的初值）

    let fresh = TextEditingState()
    tb.expectEqual(fresh.rect, .null, "默认 rect = .null")
    tb.expect(fresh.editingAnnotationID == nil, "默认没有正在重编辑的标注")
    tb.expectEqual(fresh.topLeft, .zero, "默认锚点 = .zero")
    tb.expectEqual(fresh.fontFamily, "", "默认字体家族为空串")
    tb.expectEqual(fresh.fontSize, 24, "默认字号 = 24")
    tb.expect(fresh.color.isEqual(NSColor.white), "默认颜色 = 白")
    tb.expectEqual(fresh.opacity, 1, "默认不透明度 = 1")
    tb.expectEqual(fresh.textDecoration, .none, "默认文本装饰全关")
    tb.expectEqual(TextEditingState(), fresh, "默认构造出来的两份相等（Equatable）")

    // MARK: 按内容算自动尺寸框（等价 textEditorDidChange 里那行 TextBoxRenderer.boundingRect）

    let anchor = CGPoint(x: 120, y: 400)
    var state = TextEditingState(rect: .null, editingAnnotationID: nil, topLeft: anchor,
                                 fontFamily: "", fontSize: 24, color: .white)
    let lineHeight = TextBoxRenderer.lineHeight(family: "", size: 24)

    // 空文本：最小宽度（4 + 两侧 padding），高度 = 一行行高 + 两侧 padding，锚点是框的左上角
    let emptyRect = state.fitRect(toText: "")
    tb.expectEqual(emptyRect, TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "",
                                                          family: "", size: 24),
                   "空文本的框 = TextBoxRenderer.boundingRect")
    tb.expectEqual(state.rect, emptyRect, "fitRect 把新框写回自己的 rect")
    tb.expectClose(emptyRect.minX, anchor.x, "框左边 = 锚点 x")
    tb.expectClose(emptyRect.maxY, anchor.y, "框顶边 = 锚点 y（从左上角往下长）")
    tb.expectClose(emptyRect.width, 8, "空文本留最小宽度 4 + 两侧 padding")
    tb.expectClose(emptyRect.height, lineHeight + TextBoxRenderer.padding * 2, "空文本高度 = 一行 + padding")

    // 单行变长：只向右扩，高度与顶边不动
    let singleRect = state.fitRect(toText: "截屏标注 Hello")
    tb.expectEqual(singleRect, TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "截屏标注 Hello",
                                                            family: "", size: 24),
                   "单行文本的框 = TextBoxRenderer.boundingRect")
    tb.expect(singleRect.width > emptyRect.width, "单行文本变长 → 框变宽")
    tb.expectClose(singleRect.height, emptyRect.height, "单行文本变长 → 高度不变")
    tb.expectClose(singleRect.maxY, anchor.y, "单行文本变长 → 顶边（锚点）不动")
    tb.expectClose(singleRect.minX, anchor.x, "单行文本变长 → 左边不动")

    // 带换行多行：按显式 \n 分行，向下扩（高度 = 行数 × 行高 + 行间距）
    let multiRect = state.fitRect(toText: "第一行\n第二行\n第三行")
    tb.expectEqual(multiRect, TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "第一行\n第二行\n第三行",
                                                           family: "", size: 24),
                   "多行文本的框 = TextBoxRenderer.boundingRect")
    tb.expectClose(multiRect.height, lineHeight * 3 + TextBoxRenderer.lineSpacing * 2 + TextBoxRenderer.padding * 2,
                   "三行高度 = 3 行高 + 2 行距 + padding")
    tb.expect(multiRect.height > singleRect.height, "换行 → 框向下长高")
    tb.expectClose(multiRect.maxY, anchor.y, "多行文本 → 顶边（锚点）仍不动")
    tb.expect(multiRect.width < singleRect.width, "三行短文本比一行长文本窄（宽度按最长行算）")

    // 删除文字回到空：框跟着缩回去（不是只增不减）
    tb.expectEqual(state.fitRect(toText: ""), emptyRect, "删空后框缩回占位大小")

    // 字体家族 / 字号来自状态本身（换字号算出来的框更大）
    var big = TextEditingState(topLeft: anchor, fontFamily: "PingFang SC", fontSize: 48, color: .white)
    let bigRect = big.fitRect(toText: "截屏标注 Hello")
    tb.expectEqual(bigRect, TextBoxRenderer.boundingRect(originTopLeft: anchor, text: "截屏标注 Hello",
                                                        family: "PingFang SC", size: 48),
                   "48 号苹方的框 = TextBoxRenderer.boundingRect")
    tb.expect(bigRect.height > singleRect.height, "字号变大 → 框变高")
    tb.expect(bigRect.width > singleRect.width, "字号变大 → 框变宽")

    // MARK: 夹取（等价重构前的 clampedTextRect：右边/下边超出往左/往上推）

    let selection = CGRect(x: 100, y: 100, width: 300, height: 200)   // minX 100 maxX 400 minY 100 maxY 300

    // 选区内：原样返回
    let inside = CGRect(x: 120, y: 120, width: 50, height: 40)
    tb.expectEqual(TextEditingState.clamped(inside, within: selection), inside, "选区内不越界 → 原样返回")

    // 右边越界 → 往左推（贴住 selection.maxX），y 不动
    let overRight = CGRect(x: 380, y: 120, width: 50, height: 40)
    tb.expectEqual(TextEditingState.clamped(overRight, within: selection),
                   CGRect(x: 350, y: 120, width: 50, height: 40), "右边越界 → 往左推到 selection.maxX")

    // 底下越界（minY < selection.minY）→ 往上推到 selection.minY
    let underBottom = CGRect(x: 120, y: 50, width: 50, height: 40)
    tb.expectEqual(TextEditingState.clamped(underBottom, within: selection),
                   CGRect(x: 120, y: 100, width: 50, height: 40), "底下越界 → 往上推到 selection.minY")

    // 顶边越界（maxY > selection.maxY）→ 往下推（贴住 selection.maxY）
    let overTop = CGRect(x: 120, y: 280, width: 50, height: 40)
    tb.expectEqual(TextEditingState.clamped(overTop, within: selection),
                   CGRect(x: 120, y: 260, width: 50, height: 40), "顶边越界 → 往下推到 selection.maxY")

    // 右边 + 底下都越界
    tb.expectEqual(TextEditingState.clamped(CGRect(x: 380, y: 50, width: 50, height: 40), within: selection),
                   CGRect(x: 350, y: 100, width: 50, height: 40), "右 + 下都越界 → 同时往左、往上推")

    // 右边 + 顶边都越界
    tb.expectEqual(TextEditingState.clamped(CGRect(x: 380, y: 280, width: 50, height: 40), within: selection),
                   CGRect(x: 350, y: 260, width: 50, height: 40), "右 + 顶都越界 → 同时往左、往下推")

    // 选区为 .null（还没框选）：原样返回，不夹
    let farAway = CGRect(x: 5000, y: 5000, width: 50, height: 40)
    tb.expectEqual(TextEditingState.clamped(farAway, within: .null), farAway, "选区为 .null → 原样返回")

    // 注意：`rect` 为 `.null` 的调用不存在（没在编辑时 textEditor 为 nil，视图直接 return），
    // 这里也不去「修」原有分支顺序（`.null` 的 inf 坐标会一路走完三个分支），保持与重构前逐行一致。

    // 比选区还大的框：x 夹到 selection.minX（max(selection.minX, maxX - width)）
    tb.expectEqual(TextEditingState.clamped(CGRect(x: 50, y: 120, width: 400, height: 40), within: selection),
                   CGRect(x: 100, y: 120, width: 400, height: 40), "比选区宽 → x 夹到 selection.minX")

    // 比选区还高（下边越界、顶边不越）→ y 夹到 selection.minY
    tb.expectEqual(TextEditingState.clamped(CGRect(x: 120, y: 40, width: 50, height: 200), within: selection),
                   CGRect(x: 120, y: 100, width: 50, height: 200), "同高且下边越界 → y 夹到 selection.minY")

    // 同时超出右边与顶边、且宽高都超过选区：沿用重构前的分支顺序（先 minY 再 maxY，后者胜出）
    tb.expectEqual(TextEditingState.clamped(CGRect(x: 50, y: 50, width: 400, height: 300), within: selection),
                   CGRect(x: 100, y: 0, width: 400, height: 300),
                   "宽高都超过选区时沿用原分支顺序（maxY 分支胜出）")

    // MARK: 结束编辑复位：只清 rect 与 editingAnnotationID（锚点/字体/字号/颜色保留）

    let editingID = UUID()
    var ending = TextEditingState(rect: CGRect(x: 150, y: 200, width: 80, height: 30),
                                  editingAnnotationID: editingID,
                                  topLeft: CGPoint(x: 150, y: 230),
                                  fontFamily: "PingFang SC",
                                  fontSize: 32,
                                  color: red)
    ending.endEditing()
    tb.expectEqual(ending.rect, .null, "结束编辑清空 rect")
    tb.expect(ending.editingAnnotationID == nil, "结束编辑清空 editingAnnotationID")
    tb.expectEqual(ending.topLeft, CGPoint(x: 150, y: 230), "结束编辑不动锚点（与重构前一致）")
    tb.expectEqual(ending.fontFamily, "PingFang SC", "结束编辑不动字体家族（与重构前一致）")
    tb.expectEqual(ending.fontSize, 32, "结束编辑不动字号（与重构前一致）")
    tb.expect(ending.color.isEqual(red), "结束编辑不动颜色（与重构前一致）")

    // 再清一次也不炸（幂等）
    ending.endEditing()
    tb.expectEqual(ending.rect, .null, "重复复位仍为 .null")
    tb.expectEqual(ending.fontSize, 32, "重复复位仍不动字号")

    // MARK: 值语义：拷贝互不影响

    let original = TextEditingState(rect: CGRect(x: 10, y: 10, width: 20, height: 20),
                                    editingAnnotationID: editingID,
                                    topLeft: CGPoint(x: 10, y: 30),
                                    fontFamily: "PingFang SC", fontSize: 24, color: red)
    var copy = original
    tb.expectEqual(original, copy, "拷贝与原值相等")
    copy.fitRect(toText: "改拷贝\n两行")
    tb.expectEqual(original.rect, CGRect(x: 10, y: 10, width: 20, height: 20), "改拷贝的框不影响原件")
    tb.expectEqual(original.fontSize, 24, "改拷贝的字号不影响原件")
    tb.expect(original != copy, "拷贝改完与原值不等")

    var endingCopy = original
    endingCopy.endEditing()
    tb.expectEqual(original.rect, CGRect(x: 10, y: 10, width: 20, height: 20), "拷贝复位不影响原件 rect")
    tb.expect(original.editingAnnotationID == editingID, "拷贝复位不影响原件 editingAnnotationID")
    tb.expect(original != endingCopy, "复位后的拷贝与原值不等")

    var recolored = original
    recolored.color = green
    tb.expect(recolored != original, "改颜色后与原值不等")
    tb.expect(original.color.isEqual(red), "改拷贝的颜色不影响原件")

    // MARK: 进入编辑的属性解析（等价 beginTextEditing 里的那段纯值计算）

    let toolStyle = ToolStyle(color: green, lineWidth: 30)
    let startRect = CGRect(x: 200, y: 100, width: 60, height: 80)   // 左上角锚点 = (200, 180)

    // 新建文本（点文本工具）：用文本工具的当前属性 + 当前字体家族，没有正在重编辑的标注
    let created = TextEditingState.begin(rect: startRect, initialText: "", existing: nil,
                                         textFontFamily: "PingFang SC", textToolStyle: toolStyle)
    tb.expectEqual(created.fontFamily, "PingFang SC", "新建文本 → 字体 = 文本工具当前家族")
    tb.expectEqual(created.fontSize, 30, "新建文本 → 字号 = 文本工具 lineWidth")
    tb.expect(created.color.isEqual(green), "新建文本 → 颜色 = 文本工具当前颜色")
    tb.expect(created.editingAnnotationID == nil, "新建文本 → 没有正在重编辑的标注")
    tb.expectEqual(created.topLeft, CGPoint(x: 200, y: 180), "锚点 = 传入 rect 的左上角（minX, maxY）")
    tb.expectEqual(created.rect, TextBoxRenderer.boundingRect(originTopLeft: CGPoint(x: 200, y: 180),
                                                             text: "", family: "PingFang SC", size: 30),
                   "新建文本 → 框按初始文字量出来（空文本即占位框）")

    // 已有标注（双击重编辑）：用自己的字号/颜色，字体优先用传给它的 familyOverride
    let existing = Annotation(shape: .text(rect: CGRect(x: 200, y: 80, width: 120, height: 30),
                                          text: "旧文字", fontFamily: "Songti SC"),
                              color: red, lineWidth: 36)
    let reopened = TextEditingState.begin(rect: CGRect(x: 200, y: 100, width: 60, height: 80),
                                         initialText: "旧文字", existing: existing,
                                         familyOverride: "Songti SC",
                                         textFontFamily: "PingFang SC", textToolStyle: toolStyle)
    tb.expectEqual(reopened.fontFamily, "Songti SC", "已有标注 → familyOverride 优先")
    tb.expectEqual(reopened.fontSize, 36, "已有标注 → 字号用标注自己的 lineWidth")
    tb.expect(reopened.color.isEqual(red), "已有标注 → 颜色用标注自己的颜色")
    tb.expect(reopened.editingAnnotationID == existing.id, "已有标注 → 记下正在重编辑的标注 id")
    tb.expectEqual(reopened.rect, TextBoxRenderer.boundingRect(originTopLeft: CGPoint(x: 200, y: 180),
                                                              text: "旧文字", family: "Songti SC", size: 36),
                   "已有标注 → 框按预填文字量出来")

    // 已有标注但没给 familyOverride：字体回落到文本工具的当前家族（字号/颜色仍是标注自己的）
    let reopenedNoOverride = TextEditingState.begin(rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                                   initialText: "旧文字", existing: existing,
                                                   textFontFamily: "PingFang SC", textToolStyle: toolStyle)
    tb.expectEqual(reopenedNoOverride.fontFamily, "PingFang SC", "已有标注 + 无 familyOverride → 回落到文本工具家族")
    tb.expectEqual(reopenedNoOverride.fontSize, 36, "已有标注 + 无 familyOverride → 字号仍是标注自己的")
    tb.expect(reopenedNoOverride.color.isEqual(red), "已有标注 + 无 familyOverride → 颜色仍是标注自己的")

    // 空 initialText 的已有标注：框仍是占位框（不因为重编辑就没有光标位）
    let reopenedEmpty = TextEditingState.begin(rect: startRect, initialText: "", existing: existing,
                                               familyOverride: "Songti SC",
                                               textFontFamily: "PingFang SC", textToolStyle: toolStyle)
    tb.expectEqual(reopenedEmpty.topLeft, CGPoint(x: 200, y: 180), "已有标注清空文字 → 锚点仍按传入 rect")

    // 纯函数不碰入参（Annotation / ToolStyle 都是值类型，借用一份回来没被改）
    tb.expect(existing.color.isEqual(red), "begin 不改动传入的标注颜色")
    tb.expectEqual(existing.lineWidth, 36, "begin 不改动传入的标注线宽")

    // 不透明度 / 文本装饰：新建用文本工具当前值，重编辑沿用原标注
    let styledToolStyle = ToolStyle(color: green, lineWidth: 30, opacity: 0.6,
                                    textDecoration: TextDecoration(background: true, border: false, shadow: true))
    let createdStyled = TextEditingState.begin(rect: startRect, initialText: "", existing: nil,
                                               textFontFamily: "PingFang SC", textToolStyle: styledToolStyle)
    tb.expectEqual(createdStyled.opacity, 0.6, "新建文本带文本工具当前不透明度")
    tb.expectEqual(createdStyled.textDecoration, TextDecoration(background: true, border: false, shadow: true),
                   "新建文本带文本工具当前装饰")
    let existingStyled = Annotation(shape: .text(rect: CGRect(x: 10, y: 20, width: 80, height: 24),
                                                text: "旧", fontFamily: "PingFang SC"),
                                    color: red, lineWidth: 24, opacity: 0.4,
                                    textDecoration: TextDecoration(background: false, border: true, shadow: false))
    let reopenedStyled = TextEditingState.begin(rect: CGRect(x: 10, y: 20, width: 80, height: 24),
                                                initialText: "旧", existing: existingStyled,
                                                textFontFamily: "PingFang SC", textToolStyle: styledToolStyle)
    tb.expectEqual(reopenedStyled.opacity, 0.4, "重编辑沿用它自己的不透明度")
    tb.expectEqual(reopenedStyled.textDecoration, TextDecoration(background: false, border: true, shadow: false),
                   "重编辑沿用它自己的文本装饰")

    // begin 之后接着 fitRect：改文字就重算框，属性（字号/颜色/锚点/重编辑 id）保持不变
    var editing = TextEditingState.begin(rect: startRect, initialText: "旧文字", existing: existing,
                                         familyOverride: "Songti SC",
                                         textFontFamily: "PingFang SC", textToolStyle: toolStyle)
    let beginRect = editing.rect
    editing.fitRect(toText: "旧文字改长了一些")
    tb.expect(editing.rect.width > beginRect.width, "重编辑时文字变长 → 框变宽")
    tb.expectEqual(editing.fontSize, 36, "重算框不动字号")
    tb.expect(editing.color.isEqual(red), "重算框不动颜色")
    tb.expectEqual(editing.topLeft, CGPoint(x: 200, y: 180), "重算框不动锚点")
    tb.expect(editing.editingAnnotationID == existing.id, "重算框不动正在重编辑的标注 id")

    // 结束时落成标注的那条链：夹回选区内（选区为 .null 就原样），再复位
    let finalRect = TextEditingState.clamped(editing.rect, within: .null)
    tb.expectEqual(finalRect, editing.rect, "选区为 .null → 最终框原样")
    editing.endEditing()
    tb.expectEqual(editing.rect, .null, "收尾复位清掉框")
    tb.expect(editing.editingAnnotationID == nil, "收尾复位清掉重编辑 id")

    if tb.failures == 0 {
        print("✅ TextEditingState \(tb.checks) 项断言全部通过")
    } else {
        print("❌ TextEditingState \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
