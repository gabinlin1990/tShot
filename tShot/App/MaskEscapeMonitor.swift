import Cocoa

/// 遮罩显示期间的 Esc 兜底（已收紧：不再注册全局裸 Esc 热键）：
///
/// 遮罩窗口（截图 / 录屏选区 / 取色）铺上时都是 tShot 的 key window；App 在前台时 Esc 由各遮罩视图的
/// 本地键盘事件处理（`SelectionView.keyDown / cancelOperation`、`ColorPickerOverlayView.keyDown / cancelOperation`、
/// `RecordingControlPanel.keyDown / cancelOperation`），文本编辑 / 数值输入 / 速查浮层仍按各自优先级消费。
///
/// 以前 App 失活（`didResignActive`，例如弹出系统权限弹窗或用户切去其它 App）时这里会注册一个无修饰的
/// Carbon 全局 Esc 热键：虽然能让失焦遮罩按 Esc 退出，但会吞掉系统权限弹窗与其它 App 自己的 Esc
/// （用户按 Esc 关不掉系统弹窗 / 误触取消）。所以现在**失焦时不注册任何全局热键，只保留本地监听**，
/// 把 Esc 完整还给系统和其它 App；遮罩失焦时仍可点击操作，或切回 tShot 后按 Esc。
/// 保留 `start / stop` 生命周期与 `isFallbackRegistered`（恒为 false）兼容现有调用点与自检。
final class MaskEscapeMonitor {
    static let shared = MaskEscapeMonitor()

    /// 兼容自检：全局 Esc 兜底热键已移除，始终为 false
    private(set) var isFallbackRegistered = false
    /// 当前是否有遮罩登记了 Esc 取消回调（仅诊断用，不再经由全局热键转发）
    private(set) var hasActiveCallback = false
    private var onEscape: (() -> Void)?

    private init() {}

    /// 遮罩上屏时调用：记录取消回调（接口不变）；不再监听 didResignActive 注册全局 Esc
    func start(onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
        hasActiveCallback = true
        // 清掉可能残留的旧状态（全局热键已彻底移除，这里恒为 false）
        isFallbackRegistered = false
    }

    /// 遮罩退场（或临时隐藏去弹保存面板）时调用：清回调并确保没有全局热键残留
    func stop() {
        onEscape = nil
        hasActiveCallback = false
        isFallbackRegistered = false
    }
}
