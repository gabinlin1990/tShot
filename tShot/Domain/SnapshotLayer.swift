import CoreGraphics
import QuartzCore

/// 遮罩底图图层：在 `draw(in:)` 里直接画冻结屏快照，而不是把 CGImage 赋给 `CALayer.contents`。
///
/// 为什么不用 `contents`：给 `contents` 赋整屏 CGImage 时，CoreAnimation 提交事务会在
/// `CA::Render::copy_image` 里再复制一份整屏位图（4K 屏约 36 MB/屏），并且这份副本释放后
/// 仍会以「空闲但常驻」的大块留在 malloc zone 里按脏页计入 footprint（实测两屏 68 MB），
/// 要等系统内存紧张才回收。换成图层自绘：CA 直接在图层 backing 上绘制，不再产生整屏副本，
/// 遮罩打开时少一份峰值、关掉后 footprint 直接回落。
///
/// **朝向**：`CGContext.draw(image:in:)` 把图像第一行像素画在目标矩形顶部（前提是 context 的
/// y 轴向上），而图层交给 `draw(in:)` 的 context 朝向取决于图层自身——macOS 上非
/// `isGeometryFlipped` 的图层是 y 轴向上（左下原点，CTM 的 `d > 0`），直接画就是正的；
/// 一旦图层被标成翻转（或挪到 UIKit 那种 y 轴向下的 context，`d < 0`），直接画出来就是
/// 上下颠倒的。这里按 CTM 的 y 轴方向判断，必要时先把坐标系翻回 y 轴向上再画，
/// 两种约定下都是正的（`Tests/Domain/SnapshotLayerTests.swift` 逐像素验了两种方向）。
final class SnapshotLayer: CALayer {
    /// 要显示的冻结屏快照：按图层 bounds 铺满（等价于原来 `contents` + `contentsGravity = .resize`）
    var snapshotImage: CGImage?

    override func draw(in ctx: CGContext) {
        guard let image = snapshotImage else { return }
        // 底图是原始像素 1:1 显示，不要插值（2x 屏上按 1x 光栅化再放大就会发虚）
        ctx.interpolationQuality = .none
        guard ctx.ctm.d < 0 else {
            ctx.draw(image, in: bounds)
            return
        }
        // y 轴向下的 context：翻回 y 轴向上再画，否则底图上下颠倒
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.minY + bounds.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }
}
