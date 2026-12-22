import Foundation

// AnnotationSession 状态机单测（纯 Swift，不需要 AppKit）——选中按稳定 id
private var sessionFailures = 0
private var sessionChecks = 0

private func sExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    sessionChecks += 1
    if !condition {
        sessionFailures += 1
        print("  ✗ AnnotationSessionTests.swift:\(line)  \(message)")
    }
}

private func sExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    sExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 跑标注交互状态机单测，返回失败断言数（0 = 全过）
func runAnnotationSessionTests() -> Int {
    sessionFailures = 0
    sessionChecks = 0

    let idA = UUID()
    let idB = UUID()
    let idC = UUID()

    // 初始：什么都没有，属性区隐藏
    var s = AnnotationSession()
    sExpectEqual(s.showsAttributes, false, "初始不显示属性区")
    sExpect(s.activeTool == nil && s.selectedAnnotationID == nil && !s.isPickerOpen, "初始状态干净")

    // 点「方框」→ 工具激活，属性区出现
    s.clickTool(.rectangle)
    sExpectEqual(s.activeTool, .rectangle, "点方框 → 方框工具")
    sExpectEqual(s.showsAttributes, true, "点工具后显示属性区")

    // 同一个再点一次 → 取消；没选中标注 → 属性区因粘性仍展开
    s.clickTool(.rectangle)
    sExpect(s.activeTool == nil, "再点方框 → 取消")
    sExpectEqual(s.showsAttributes, true, "点过工具后属性区保持展开（粘性；取消工具不收）")

    // 切到箭头工具
    s.clickTool(.arrow)
    sExpectEqual(s.activeTool, .arrow, "点箭头 → 箭头工具")
    sExpectEqual(s.showsAttributes, true, "箭头工具 → 属性区显示")

    // 画完新标注（idA）：工具保持选中（不因画图退出）、焦点留在刚画的标注上、属性区保持
    s.didAddAnnotation(id: idA)
    sExpectEqual(s.activeTool, .arrow, "画完工具保持选中（不退出）")
    sExpectEqual(s.selectedAnnotationID, idA, "焦点留在刚画的标注上（按 id）")
    sExpectEqual(s.showsAttributes, true, "选中标注 → 属性区显示")

    // 点空白：取消选中 → 属性区仍展开（粘性）
    s.deselectAnnotation()
    sExpect(s.selectedAnnotationID == nil, "点空白取消选中")
    sExpectEqual(s.showsAttributes, true, "点空白取消选中后属性区仍展开（已点过工具）")

    // 重新选中已有标注（按 id，不涉及数组下标）
    s.selectAnnotation(id: idB)
    sExpectEqual(s.selectedAnnotationID, idB, "重新选中 idB")
    sExpectEqual(s.showsAttributes, true, "选中 → 属性区显示")

    // 同一个 id 重复点：保持选中（幂等）
    s.selectAnnotation(id: idB)
    sExpectEqual(s.selectedAnnotationID, idB, "重复点同一个标注 → 仍是它")

    // 选中 A：直接换到另一个 id（不依赖顺序、不存在「越界」）
    s.selectAnnotation(id: idA)
    sExpectEqual(s.selectedAnnotationID, idA, "换选 idA")

    // 选中标注时换工具：切换工具并清掉选中；属性区仍显示
    s.clickTool(.rectangle)
    sExpectEqual(s.activeTool, .rectangle, "选中标注时点方框 → 切换工具")
    sExpect(s.selectedAnnotationID == nil, "换工具清掉选中")
    sExpectEqual(s.showsAttributes, true, "工具激活 → 属性区仍显示")

    // 同一工具再点 → 取消；再点箭头 → 激活
    s.clickTool(.rectangle)
    sExpect(s.activeTool == nil, "再点方框取消")
    s.clickTool(.arrow)
    sExpectEqual(s.activeTool, .arrow, "点箭头 → 箭头工具")

    // 色盘开关
    s.togglePicker()
    sExpectEqual(s.isPickerOpen, true, "togglePicker → 打开")
    s.togglePicker()
    sExpectEqual(s.isPickerOpen, false, "再 toggle → 收起")

    // 换工具会收起色盘
    s.togglePicker()
    s.clickTool(.rectangle)
    sExpectEqual(s.activeTool, .rectangle, "切到方框")
    sExpectEqual(s.isPickerOpen, false, "切工具收起色盘")

    // 选预设色/粗细 → 色盘收起
    s.togglePicker()
    s.didPickPreset()
    sExpectEqual(s.isPickerOpen, false, "选预设色/粗细后色盘收起")

    // 关键回归：色盘开着点「＋」→ 只收起并消耗这次点击（否则会收起又被 toggle 打开）
    s.togglePicker()
    sExpectEqual(s.isPickerOpen, true, "色盘已开")
    let consumed = s.consumeOutsideClickWhilePickerOpen(onCustomColorButton: true)
    sExpectEqual(consumed, true, "点＋ 消耗这次点击")
    sExpectEqual(s.isPickerOpen, false, "色盘收起且保持关闭")

    // 色盘开着点别处 → 收起，但点击继续交给后续流程
    s.togglePicker()
    let consumedElsewhere = s.consumeOutsideClickWhilePickerOpen(onCustomColorButton: false)
    sExpectEqual(consumedElsewhere, false, "点别处不消耗")
    sExpectEqual(s.isPickerOpen, false, "点别处也收起色盘")

    // 色盘没开时 consume 不动状态、不消耗
    let noop = s.consumeOutsideClickWhilePickerOpen(onCustomColorButton: true)
    sExpectEqual(noop, false, "色盘没开 → 不消耗")
    sExpectEqual(s.isPickerOpen, false, "色盘没开 → 保持关闭")

    // 画完标注也会收起色盘，且工具保持选中
    s.clickTool(.arrow)
    s.togglePicker()
    s.didAddAnnotation(id: idC)
    sExpectEqual(s.isPickerOpen, false, "画完标注收起色盘")
    sExpectEqual(s.selectedAnnotationID, idC, "画完选中新标注 idC")
    sExpectEqual(s.activeTool, .arrow, "画完工具保持选中")

    // setPickerOpen 直接设值
    s.setPickerOpen(true)
    sExpectEqual(s.isPickerOpen, true, "setPickerOpen(true)")
    s.setPickerOpen(false)
    sExpectEqual(s.isPickerOpen, false, "setPickerOpen(false)")

    // setSelectedAnnotation：撤销/重做恢复快照时直接设选中
    s.setSelectedAnnotation(idA)
    sExpectEqual(s.selectedAnnotationID, idA, "setSelectedAnnotation(idA)")
    sExpectEqual(s.showsAttributes, true, "恢复选中后属性区显示")
    s.setSelectedAnnotation(nil)
    sExpect(s.selectedAnnotationID == nil, "setSelectedAnnotation(nil) 清空选中")

    // resetAll：清空一切，属性区隐藏
    s.togglePicker()
    s.resetAll()
    sExpect(s.activeTool == nil && s.selectedAnnotationID == nil && !s.isPickerOpen, "resetAll 全清")
    sExpectEqual(s.showsAttributes, false, "resetAll 后属性区隐藏")

    // 粘性展开：点过工具后，撤销/重做/取消选中/取消工具都不会把属性区收起；只有 resetAll 重置
    s.clickTool(.rectangle)
    sExpectEqual(s.attributesRevealed, true, "点工具 → 进入粘性展开")
    s.deselectAnnotation()
    sExpectEqual(s.showsAttributes, true, "无工具无选中仍展开")
    s.clickTool(.arrow)
    s.clickTool(.arrow)
    sExpect(s.activeTool == nil, "取消箭头工具")
    sExpectEqual(s.showsAttributes, true, "取消工具后属性区仍展开（粘性）")
    s.didAddAnnotation(id: idA)
    s.deselectAnnotation()
    sExpectEqual(s.showsAttributes, true, "画完再取消选中仍展开")
    s.resetAll()
    sExpectEqual(s.attributesRevealed, false, "resetAll 清掉粘性展开")
    sExpectEqual(s.showsAttributes, false, "resetAll 后属性区隐藏")

    if sessionFailures == 0 {
        print("✅ AnnotationSession \(sessionChecks) 项断言全部通过")
    } else {
        print("❌ AnnotationSession \(sessionFailures)/\(sessionChecks) 项断言失败")
    }
    return sessionFailures
}
