import CoreGraphics

/// 选区图的保管盒：OCR 任务在识别期间经它持图，识别一结束（不论成败）先 `release()` 再走回调。
///
/// 为什么单独包一层：OCR 失败时上层要弹模态 `NSAlert`（`runModal` 会长时间阻塞主线程，锁屏下甚至关不掉）。
/// 选区图 `cropped` 是 `CGImage.cropping(to:)` 产出的——它和整屏冻结快照共用同一个 provider
/// （`ScreenSnapshot` 的 mmap，4K 约 32MB）。如果识别 Task 的栈帧 / 闭包在弹窗期间还持有 `cropped`，
/// 这 32MB 一直到弹窗关掉才释放。放进盒子里后，所有失败路径都能在回调前显式 `release()` 掉图，
/// 不依赖编译器「最后一次使用后立刻释放」的优化时机。
///
/// 纯 CoreGraphics，不依赖 AppKit，可单测。
final class OCRImageBox {
    private var image: CGImage?

    init(_ image: CGImage?) {
        self.image = image
    }

    /// 当前持有的选区图（`nil` = 已放掉）
    var current: CGImage? { image }

    /// 放掉选区图（可重复调用）：不再需要的路径提前调用，别让图跟着闭包 / 栈帧活着
    func release() {
        image = nil
    }
}
