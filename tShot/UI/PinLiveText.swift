import Cocoa
import VisionKit

/// 贴图「选字模式」：直接用系统 VisionKit Live Text（`ImageAnalysisOverlayView` + `ImageAnalyzer`），
/// 不自研 OCR 文本框：选中 / 高亮 / 复制 / 查词 / 右键菜单全部交给系统。
///
/// 只在 helper 进程（贴图窗口跑在 `--pin-helper` 子进程）里创建；**按需加载**：
/// 只有选字模式打开（`PinTextSelectionStore.load() == true` 或用户点面板开关）时才创建
/// overlay / imageView 并调用 `ImageAnalyzer.analyze`；关闭时取消分析任务、移除视图、释放 analysis。
///
/// 系统自带 UI 精简：
/// - `preferredInteractionTypes = [.textSelection]`（只要选字，不要数据检测 / 图像主体 / 视觉查找）；
/// - `isSupplementaryInterfaceHidden = true`（藏掉 Live Text 按钮 / 快捷操作条）；
/// - 右键菜单保持系统默认（选中文字后可复制 / 查词 / 翻译等）。
@MainActor
final class PinLiveTextController {
    /// 承载图像的真实 NSImageView（overlay 的 trackingImageView，坐标系 / 缩放跟随它）
    private let imageView = NSImageView()
    /// 系统 Live Text 覆盖视图
    private let overlay = ImageAnalysisOverlayView(frame: .zero)
    private var analysisTask: Task<Void, Never>?
    /// 分析代次：换图 / 关闭后旧任务的结果一律丢弃
    private var generation = 0
    private var currentImage: CGImage?

    /// 是否已经挂到贴图视图上（选字模式打开且已 attach）
    private(set) var isAttached = false

    init() {
        // 只为选字：不要 automatic / dataDetectors / imageSubject / visualLookUp
        overlay.preferredInteractionTypes = [.textSelection]
        // 精简系统自带 UI（Live Text 按钮 / 快捷条藏在系统浮层里，不需要）
        overlay.isSupplementaryInterfaceHidden = true
        overlay.trackingImageView = imageView
        overlay.autoresizingMask = [.width, .height]
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignCenter
        imageView.frame = CGRect(origin: .zero, size: CGSize(width: 1, height: 1))
        imageView.autoresizingMask = [.width, .height]
        imageView.isEditable = false
        imageView.setAccessibilityElement(false)
        overlay.setAccessibilityElement(false)
    }

    /// 把 imageView + overlay 挂到贴图视图上并开始分析（只在选字模式开启时调用）
    func attach(to host: NSView, image: CGImage) {
        guard !isAttached else {
            updateImage(image)
            return
        }
        isAttached = true
        currentImage = image
        imageView.image = NSImage(cgImage: image, size: host.bounds.size)
        imageView.frame = host.bounds
        overlay.frame = host.bounds
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(imageView)
        host.addSubview(overlay)
        startAnalysis(for: image)
    }

    /// 贴图图像变了（旋转 / 翻转 / 从文件替换 / 标注回写）：更新 imageView 并重新分析
    func updateImage(_ image: CGImage) {
        currentImage = image
        guard isAttached else { return }
        imageView.image = NSImage(cgImage: image, size: imageView.bounds.size)
        overlay.resetSelection()
        overlay.analysis = nil
        startAnalysis(for: image)
    }

    /// 贴图尺寸 / 位置变了（缩放 / 旋转 / 拖角）：overlay 尺寸跟随贴图视图，内容矩形重算
    func layoutChanged() {
        guard isAttached, let host = overlay.superview else { return }
        if imageView.frame != host.bounds {
            imageView.frame = host.bounds
        }
        if overlay.frame != host.bounds {
            overlay.frame = host.bounds
        }
        overlay.setContentsRectNeedsUpdate()
    }

    /// 关闭选字模式：取消分析、移走视图、释放 analysis 与图像引用
    func detach() {
        generation += 1
        analysisTask?.cancel()
        analysisTask = nil
        isAttached = false
        currentImage = nil
        overlay.analysis = nil
        overlay.removeFromSuperview()
        imageView.removeFromSuperview()
        imageView.image = nil
    }

    /// 当前是否有选中的文字（选字模式下 ⌘C 交给系统 / 覆盖层处理）
    var hasActiveTextSelection: Bool {
        isAttached && overlay.hasActiveTextSelection
    }

    /// 覆盖层文本（诊断 / 测试用；不在选字模式或没分析出文字为空）
    var selectedText: String {
        guard isAttached else { return "" }
        return overlay.selectedText
    }

    private func startAnalysis(for image: CGImage) {
        generation += 1
        let runGeneration = generation
        analysisTask?.cancel()
        // 只有选字模式才会走到这里：按需分析（不常驻、关掉即释放）
        guard ImageAnalyzer.isSupported else { return }
        let configuration = ImageAnalyzer.Configuration([.text])
        let analyzer = ImageAnalyzer()
        // 后台线程做分析（#85 实测首次 308–418ms、重复 251–297ms，放主线程会卡顿）；结果回主线程挂上
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let analysis = try? await analyzer.analyze(image, orientation: .up,
                                                             configuration: configuration) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isAttached, self.generation == runGeneration else { return }
                self.overlay.analysis = analysis
                self.overlay.setContentsRectNeedsUpdate()
            }
        }
    }
}
