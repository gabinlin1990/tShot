import Cocoa

// 水印（按图独立）：状态 / 撤销 / 预览 / 面板。
// 水印不是标注工具的一类：它属于「这张图」的文档（`AnnotationDocument.watermark`），
// 跟着文档进撤销 / 重做快照与持久化；预览与导出共用 `WatermarkPainter`。
extension SelectionView {
    /// 预览用的图片资产加载（与导出同一个资产库）
    static let watermarkImageLoader: WatermarkPainter.ImageLoader = { assetID in
        WatermarkAssetStore().image(for: assetID)
    }

    /// 图片水印资产版本（资产文件被删 / 换过 → 水印层渲染键变化，重新取图）
    func watermarkAssetStamp() -> String {
        guard let watermark, watermark.kind == .image, !watermark.assetID.isEmpty else { return "" }
        return WatermarkAssetStore().url(for: watermark.assetID)?.lastPathComponent ?? "missing"
    }

    // MARK: - 应用 / 撤销

    /// 开「为当前图片加水印」开关时的初始配置：上次用过的那套，没有就用默认
    static func initialWatermark() -> Watermark {
        WatermarkPreferencesStore.load() ?? Watermark.default
    }

    /// 改这张图的水印。
    /// - Parameter continuous: true = 正在连续编辑（拖滑块）：先记下开始前快照、只刷新预览，
    ///   松手时由 `commitWatermarkEditIfNeeded()` 提交一次历史；false = 一次性改动，直接进撤销栈。
    func applyWatermark(_ new: Watermark?, continuous: Bool) {
        if continuous {
            if watermarkEditStartState == nil { watermarkEditStartState = currentHistoryState() }
            watermark = new
            needsDisplay = true
            return
        }
        commitWatermarkEditIfNeeded()
        performEdit { watermark = new }
        if let new { WatermarkPreferencesStore.save(new) }
        postAccessibilityLayoutChanged()
    }

    /// 结束一次连续编辑（滑块松手 / 面板关闭）：把这段改动一次性提交到撤销栈
    func commitWatermarkEditIfNeeded() {
        guard let before = watermarkEditStartState else { return }
        watermarkEditStartState = nil
        commitChange(from: before)
        postAccessibilityLayoutChanged()
    }

    // MARK: - 面板

    /// 点工具栏「水印」按钮：开 / 关水印面板
    func toggleWatermarkPanel() {
        if watermarkPanel != nil {
            closeWatermarkPanel()
        } else {
            openWatermarkPanel()
        }
    }

    /// 打开水印配置面板（显式按钮点开；不进快捷键 / 修饰键）
    func openWatermarkPanel() {
        guard !isRecordingPicker, SelectionGeometry.isValid(selection) else {
            NSSound.beep()
            return
        }
        if watermarkPanel != nil { return }
        clearHoverTooltip()
        let controller = WatermarkPanelController(watermark: watermark)
        controller.onChange = { [weak self] new, continuous in
            self?.applyWatermark(new, continuous: continuous)
        }
        controller.onClose = { [weak self] in
            self?.watermarkPanelClosed()
        }
        watermarkPanel = controller
        let anchor = toolbarLayout()?.watermarkRect
            ?? CGRect(x: selection.minX, y: selection.minY, width: 1, height: 1)
        controller.present(near: anchor, in: self)
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 关闭水印面板（等面板自己的 onClose 收尾）
    func closeWatermarkPanel() {
        watermarkPanel?.close()
    }

    /// 面板关掉后的收尾：提交未落的历史、把键盘还给遮罩
    private func watermarkPanelClosed() {
        watermarkPanel = nil
        commitWatermarkEditIfNeeded()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }
}
