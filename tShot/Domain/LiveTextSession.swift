import Foundation

/// 选字面板里提示条显示的内容（helper 按它选 L10n 文案）
enum LiveTextHint: Equatable {
    case analyzing      // 正在识别文字…
    case ready          // 拖选文字 · ⌘C 复制 · Esc 退出
    case selected       // 已选中 · ⌘C 复制 · Esc 退出
    case noText         // 没有识别到文字 · Esc 退出
    case copied         // 已复制
    case failed(String) // 识别失败：… · Esc 退出
}

/// 选字会话结束的原因（helper 退出前写进 closed 事件，便于日志 / 测试）
enum LiveTextExitReason: Equatable {
    case escape
    case clickOutside
    case copied
    case idleTimeout
}

/// 状态机吐给 helper 界面侧的动作
enum LiveTextAction: Equatable {
    /// 更新提示条文案
    case updateHint(LiveTextHint)
    /// 把当前选中的文字写入剪贴板
    case copySelectionToPasteboard
    /// 没有选中文字时按 ⌘C 的轻提示
    case beep
    /// 排一个 0.3s 后自动退出（复制后取字即走，内存马上回收）
    case scheduleAutoExit
    /// 退出 helper 进程
    case exit(LiveTextExitReason)
}

/// 选字会话状态机（纯逻辑，可单测，不碰 AppKit / VisionKit）。
///
/// 生命周期：`analyzing` →（分析完成）→ `ready` ⇄ 有选区；按 ⌘C 且已选中 → `copied`
/// →（0.3s）→ 退出。任何阶段 Esc / 点击选区外 / 空闲 30s 都直接退出；一旦退出，后到的
/// 分析结果 / 选区变化一律丢弃（返回空动作）。
struct LiveTextSessionState: Equatable {
    enum Phase: Equatable {
        case analyzing
        case ready
        /// 分析完成但没识别到任何文字（不接选区，只能 Esc / 超时退出）
        case noText
        case copied
        case failed(String)
    }

    /// 空闲超时（秒）：进入可交互（分析完成）后开始计时，期间任何选区变化会重置
    static let idleTimeout: TimeInterval = 30
    /// 复制后自动退出延时（秒）：取字即走，helper 立刻退出把 VisionKit 内存整块还给系统
    static let autoExitDelay: TimeInterval = 0.3

    private(set) var phase: Phase = .analyzing
    private(set) var hasSelection = false
    /// 已结束（退出）的原因；nil = 还在运行
    private(set) var ended: LiveTextExitReason?

    /// 提示条当前应显示的提示
    var hint: LiveTextHint {
        switch phase {
        case .analyzing: return .analyzing
        case .ready: return hasSelection ? .selected : .ready
        case .noText: return .noText
        case .copied: return .copied
        case .failed(let message): return .failed(message)
        }
    }

    /// 是否还在接受用户操作（没退出、还没进入复制后的退场）
    var isActive: Bool { ended == nil && phase != .copied }

    /// 分析完成：进入可拖选状态；没识别到任何文字时提示「没有识别到文字」（仍可 Esc / 超时退出）
    mutating func analysisFinished(hasText: Bool) -> [LiveTextAction] {
        guard ended == nil, phase == .analyzing else { return [] }
        phase = hasText ? .ready : .noText
        hasSelection = false
        return [.updateHint(hasText ? .ready : .noText)]
    }

    /// 分析失败：提示原因，仍保留退出路径
    mutating func analysisFailed(_ message: String) -> [LiveTextAction] {
        guard ended == nil, phase == .analyzing else { return [] }
        phase = .failed(message)
        return [.updateHint(.failed(message))]
    }

    /// 拖选 / 清空选区
    mutating func selectionChanged(hasSelection: Bool) -> [LiveTextAction] {
        guard ended == nil, phase == .ready else { return [] }
        guard self.hasSelection != hasSelection else { return [] }
        self.hasSelection = hasSelection
        return [.updateHint(hasSelection ? .selected : .ready)]
    }

    /// 按 ⌘C：有选中文字 → 复制 + 提示「已复制」+ 0.3s 后自动退出；没选中 → 轻提示不退出
    mutating func copyRequested() -> [LiveTextAction] {
        guard ended == nil else { return [] }
        switch phase {
        case .ready where hasSelection:
            phase = .copied
            return [.copySelectionToPasteboard, .updateHint(.copied), .scheduleAutoExit]
        case .copied:
            return []
        default:
            return [.beep]
        }
    }

    /// 按 Esc：立刻退出
    mutating func escape() -> [LiveTextAction] {
        guard ended == nil else { return [] }
        ended = .escape
        return [.exit(.escape)]
    }

    /// 点击选区外（面板失去键盘焦点）：立刻退出
    mutating func clickOutside() -> [LiveTextAction] {
        guard ended == nil else { return [] }
        ended = .clickOutside
        return [.exit(.clickOutside)]
    }

    /// 空闲超时：立刻退出
    mutating func idleTimeoutFired() -> [LiveTextAction] {
        guard ended == nil else { return [] }
        ended = .idleTimeout
        return [.exit(.idleTimeout)]
    }

    /// 复制后的自动退出定时器到点
    mutating func autoExitFired() -> [LiveTextAction] {
        guard ended == nil, phase == .copied else { return [] }
        ended = .copied
        return [.exit(.copied)]
    }
}
