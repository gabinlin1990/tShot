import Foundation

/// 长截图会话的 Esc 取消策略（纯逻辑，可单测）。
///
/// 背景：进入长截图后遮罩退场、键盘焦点还给进入前的原 App（这样用户能用滚轮 / 键盘翻页原页面），
/// 长截图的浮窗（选区边框遮罩 / 左侧预览面板）都不是 key window，本地的 `keyDown` 收不到 Esc。
/// 会话期间由 `LongCaptureEscapeMonitor` 把 Esc 收进来，本文件只决定「这一下 Esc 该不该取消会话」：
/// - 启动等待首帧 / 滚动拼接中 / 导出画布中（完成 / 贴图 / 保存… 取图期间）：Esc = 取消整个长截图会话；
/// - 保存面板（`NSSavePanel` 模态）打开时：Esc 归保存面板自己（取消保存、回到长截图），不能取消会话；
/// - 已经收尾：不再受理（幂等；控制器 `finish()` 本身也幂等）。
///
/// 阶段统一由 `stage(hasCanvas:isExporting:isPaused:isFinished:)` 从控制器状态映射，
/// 避免「监听层一套口径、控制器一套口径」漂移。
enum LongCaptureEscapePolicy {
    /// 判定 Esc 时会话所处的阶段
    enum Stage: Equatable {
        /// 浮层已上屏 / 等 helper 首帧（还没有任何画布快照；也包括 helper 还没回包 / 卡住）
        case waitingForFirstFrame
        /// 已有 helper 快照，滚动拼接中
        case capturing
        /// 正在导出画布（完成 / 贴图 / 保存… 向 helper 要成品图期间）
        case exporting
        /// 保存面板（NSSavePanel）开着：Esc 留给保存面板
        case savePanel
        /// 已收尾（完成 / 取消 / helper 出错）
        case finished
    }

    enum Action: Equatable {
        /// 取消整个长截图会话（走 `finish()`：关浮窗、停监听、停 helper、删工作目录）
        case cancelSession
        /// 不处理（让事件照常走保存面板 / 忽略）
        case ignore
    }

    /// Esc 的虚拟键码（`kVK_Escape` = 0x35 = 53），与键盘布局 / 输入法无关
    static let escapeKeyCode: UInt16 = 53

    static func isEscapeKey(keyCode: UInt16) -> Bool {
        keyCode == escapeKeyCode
    }

    /// 从控制器状态映射阶段（已收尾 > 保存面板暂停 > 导出 > 有画布捕获中 > 等首帧）
    static func stage(hasCanvas: Bool, isExporting: Bool, isPaused: Bool, isFinished: Bool) -> Stage {
        if isFinished { return .finished }
        if isPaused { return .savePanel }
        if isExporting { return .exporting }
        return hasCanvas ? .capturing : .waitingForFirstFrame
    }

    static func action(for stage: Stage) -> Action {
        switch stage {
        case .waitingForFirstFrame, .capturing, .exporting:
            return .cancelSession
        case .savePanel, .finished:
            return .ignore
        }
    }

    /// 一次按键（按 keyCode 判定）在该阶段该做什么
    static func action(keyCode: UInt16, stage: Stage) -> Action {
        guard isEscapeKey(keyCode: keyCode) else { return .ignore }
        return action(for: stage)
    }

    /// 预览面板自己成为 key window 时（用户点过面板）的按键路由：
    /// Esc → 取消长截图；其余按键不处理（`ignore` = 放行给 `super.keyDown` / 系统）。
    /// 与 `LongCapturePreviewView.keyDown` / `cancelOperation` 共用同一判定。
    static func previewKeyAction(keyCode: UInt16) -> Action {
        isEscapeKey(keyCode: keyCode) ? .cancelSession : .ignore
    }
}
