import Foundation

/// 通用撤销 / 重做历史栈（纯 Swift，不依赖 AppKit，单测覆盖）。
/// 用法：每个可撤销操作在变更前后各取一次状态 → `commit(before:after:)`；
/// 撤销时 `undo(current:)` 返回要恢复到的状态，重做对称。
struct HistoryStack<State: Equatable> {
    private(set) var undoStack: [State] = []
    private(set) var redoStack: [State] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// 记录一次已发生的变更（变更前后状态相同则忽略，避免“点了没变”占历史）。
    /// 新操作会清空 redo 栈（和 PS 一样：撤销后再画一笔，就不能重做了）。
    mutating func commit(before: State, after: State) {
        guard before != after else { return }
        undoStack.append(before)
        redoStack.removeAll()
    }

    /// 撤销：当前状态压入 redo 栈，返回要恢复到的上一个状态；没得撤返回 nil
    mutating func undo(current: State) -> State? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    /// 重做：当前状态压回 undo 栈，返回要恢复到的下一个状态；没得重做返回 nil
    mutating func redo(current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    /// 清空全部历史（重新框选 / 新的一段截图开始时）
    mutating func reset() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
