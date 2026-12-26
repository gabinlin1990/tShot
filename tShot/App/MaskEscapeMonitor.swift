import Cocoa

/// 遮罩显示期间的 Esc 处理已完全落回各遮罩视图的本地键盘事件
/// （`SelectionView.keyDown / cancelOperation`、`ColorPickerOverlayView.keyDown / cancelOperation`、
/// `RecordingControlPanel.keyDown / cancelOperation`）：不再注册任何全局 Esc 热键，也不再监听 `didResignActive`
/// （以前失焦时会抢注册全局裸 Esc，吞掉系统权限弹窗与其它 App 自己的 Esc）。
///
/// 原来的 `onEscape` 存储回调与 `isFallbackRegistered` / `hasActiveCallback` 状态位从未被任何地方读取，已删除。
/// `start(onEscape:)` / `stop()` 只剩空实现占位：调用点还在 `CaptureFlowController` / `ColorPickerFlowController` /
/// `RecordingFlowController`（后者由其它改动持有，暂不能动）；等这些调用点一并删掉后整个类型即可移除。
final class MaskEscapeMonitor {
    static let shared = MaskEscapeMonitor()

    private init() {}

    /// 空实现占位（Esc 由遮罩视图本地键盘事件处理）：保留签名兼容尚未清理的调用点，不持有回调
    func start(onEscape: () -> Void) {}

    /// 空实现占位：没有全局热键 / 回调需要清理
    func stop() {}
}
