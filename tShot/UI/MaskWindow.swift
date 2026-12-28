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
        // 窗口色域跟随遮罩所在屏（= 该屏的显示器 ICC 色域），不再写死 sRGB：
        // - 以前写死 `.sRGB` 是 `SnapshotLayer.draw(in:)` 自绘时代的折中：宽色域窗口的图层 backing
        //   会从 8 位变成 16 位半浮点（4K 屏 32MB → 63MB）。现在底图没有图层 backing 了
        //   （`baseLayer.contents = snapshot.surface`，CA 直接把 IOSurface 交给 WindowServer 合成），
        //   这个折中不再必要。
        // - `NSScreen.colorSpace` 是该屏显示器的 ICC 色域；`NSWindow.colorSpace` 在没显式设置时
        //   默认就是窗口所在屏的色域，赋 nil 也会回退到这个默认值（实测），这里显式写 screen.colorSpace
        //   表明窗口内容按这块屏的色域解释。
        // - 快照 surface 已挂源图色域 tag（`ScreenSnapshot.colorSpace`；实测 CA/WindowServer 认
        //   `kIOSurfaceColorSpace`：P3 tag 的 surface 在 sRGB 屏上按 P3→sRGB 精确转换，sRGB tag 的
        //   surface 在 P3 屏上按 sRGB→P3 精确转换）。tag 与窗口色域/屏幕色域一致时直通、不做转换。
        // - 若 surface 的色域 tag 与窗口色域不一致（例如 SCK 返回 sRGB 而屏幕是 P3）：CA 按 surface
        //   自己的 tag 转到显示色域，颜色仍然正确（只多一次转换）；只有没有 tag 的内容才会被按
        //   窗口色域解释——窗口色域 = 屏幕色域时，无 tag 内容按屏幕色域上屏，正好是抓屏原始像素的
        //   编码色域；写死 sRGB 时无 tag 内容会被当成 sRGB 再按屏幕转换，反而偏色。
        // - `NSScreen.colorSpace` 可能为 nil（屏正在断开等）：赋 nil 让 NSWindow 回退默认值，
        //   不要退回 `.sRGB`。
        colorSpace = screen.colorSpace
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
