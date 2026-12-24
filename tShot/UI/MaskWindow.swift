import Cocoa
import QuartzCore

/// 一块屏的截图遮罩：整屏不透明、画的是一张冻结的屏幕截图。
/// 多屏时**每块屏一个**（各自盖住自己那块 `screen.frame`，1x / 2x 混用也各按自己的 backingScale 画，
/// 所以缩放不同的屏不会互相拉伸）；跨屏选区的选区只在起始屏那个视图里维护，
/// 相邻屏的遮罩只做高亮显示（见 `SelectionView.crossScreenHighlight` / `CrossScreenCompose`）。
class MaskWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    /// - Parameters:
    ///   - screen: 这块遮罩盖哪块屏
    ///   - snapshot: 触发时抓到的"冻结画面"快照（原始分辨率遮罩底图）
    init(screen: NSScreen, snapshot: ScreenSnapshot) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        // 透明窗口 + CALayer 分层合成（底图 CALayer.contents + 矢量遮罩/选区层）：
        // 窗口本身不再分配整屏 4K 位图 backing（原来 32 MB/4K 屏），画面由底图铺满仍完全遮住底下窗口
        isOpaque = false
        backgroundColor = .clear
        colorSpace = .sRGB
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // canJoinAllSpaces + fullScreenAuxiliary：全屏 App 的 Space 里也能截（否则那块屏上没有遮罩）；
        // stationary：切 Space / 进 Mission Control 时遮罩不跟着动画位移，
        // 多屏遮罩始终严丝合缝地贴着各自的屏幕，跨屏选区的坐标换算才不会对不上
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        setFrame(screen.frame, display: true)
        contentView = SelectionView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            snapshot: snapshot
        )
        // 上屏前先把首帧排好版、画完并提交到窗口服务器：orderFront 时整屏内容已经就绪，
        // 不会出现「先空窗、画面再从中间一块块铺到边角」的可见分帧。
        contentView?.layoutSubtreeIfNeeded()
        contentView?.displayIfNeeded()
        CATransaction.flush()
    }
}
