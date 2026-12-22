import Foundation

// HistoryStack 撤销/重做栈单测（纯 Swift）
private var historyFailures = 0
private var historyChecks = 0

private func hExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    historyChecks += 1
    if !condition {
        historyFailures += 1
        print("  ✗ HistoryTests.swift:\(line)  \(message)")
    }
}

private func hExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    hExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

/// 跑撤销/重做栈单测，返回失败断言数（0 = 全过）
func runHistoryTests() -> Int {
    historyFailures = 0
    historyChecks = 0

    var h = HistoryStack<Int>()
    hExpect(!h.canUndo && !h.canRedo, "初始无可撤销/重做")
    hExpect(h.undo(current: 0) == nil, "空栈 undo → nil")
    hExpect(h.redo(current: 0) == nil, "空栈 redo → nil")

    // 记录一步
    h.commit(before: 1, after: 2)
    hExpect(h.canUndo, "有一步可撤销")
    hExpect(!h.canRedo, "无重做")

    // 前后相同不记历史
    h.commit(before: 2, after: 2)
    hExpectEqual(h.undoStack.count, 1, "相同状态不记历史")

    // 多步
    h.commit(before: 2, after: 3)
    h.commit(before: 3, after: 4)          // 历史 [1,2,3]，当前 4
    hExpectEqual(h.undoStack.count, 3, "三步历史")

    // 撤销 4→3→2
    hExpectEqual(h.undo(current: 4), 3, "undo → 3")
    hExpectEqual(h.undo(current: 3), 2, "再 undo → 2")
    hExpectEqual(h.redoStack.count, 2, "redo 栈两步")

    // 重做 2→3
    hExpectEqual(h.redo(current: 2), 3, "redo → 3")
    hExpectEqual(h.undoStack.count, 2, "redo 后 undo 栈 2 步")

    // 撤销后做新操作 → redo 栈清空（PS 同款）
    h.commit(before: 3, after: 9)
    hExpect(!h.canRedo, "新操作清空 redo")
    hExpectEqual(h.undo(current: 9), 3, "新步骤可撤销")

    // 一路撤到底
    hExpectEqual(h.undo(current: 3), 2, "← 2")
    hExpectEqual(h.undo(current: 2), 1, "← 1")
    hExpect(!h.canUndo, "撤到底")
    hExpect(h.undo(current: 1) == nil, "撤到底后 undo → nil")

    // 重做到底
    hExpectEqual(h.redo(current: 1), 2, "→ 2")
    hExpectEqual(h.redo(current: 2), 3, "→ 3")
    hExpectEqual(h.redo(current: 3), 9, "→ 9")
    hExpect(!h.canRedo, "重做到顶")
    hExpect(h.redo(current: 9) == nil, "重做到顶后 redo → nil")

    // reset 清空双方
    h.reset()
    hExpect(!h.canUndo && !h.canRedo, "reset 清空撤销/重做")

    // 结构化状态（模拟选区+标注快照）同样适用
    struct Doc: Equatable { var note: String; var count: Int }
    var d = HistoryStack<Doc>()
    let d0 = Doc(note: "初始", count: 0)
    let d1 = Doc(note: "画了个框", count: 1)
    d.commit(before: d0, after: d1)
    hExpectEqual(d.undo(current: d1), d0, "文档状态撤销")
    hExpectEqual(d.redo(current: d0), d1, "文档状态重做")

    d.reset()
    d.commit(before: d1, after: d0)
    hExpectEqual(d.undo(current: d0), d1, "reset 后可重新记录")

    if historyFailures == 0 {
        print("✅ HistoryStack \(historyChecks) 项断言全部通过")
    } else {
        print("❌ HistoryStack \(historyFailures)/\(historyChecks) 项断言失败")
    }
    return historyFailures
}
