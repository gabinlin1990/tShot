import Cocoa

/// 历史截图编辑窗口：用普通可缩放窗口承载 `SelectionView`，画布尺寸 = 文档画布（点），
/// 通过 `NSScrollView` 的 magnification 适配屏幕大小。
///
/// 与截图遮罩共用同一套标注交互 / 撤销 / 渲染（`SelectionView` 的文档编辑模式）：
/// - 背景是未标注源图（`ScreenSnapshot(image:)`），不是烧录过的成品 PNG；
/// - 恢复原选区 / 标注对象 / 整图变换，标注可继续选中、拖动、改色、删除；
/// - 改裁剪框不清空标注（标注锚在画布坐标上，导出时按选区裁切）。
final class DocumentEditorWindowController: NSWindowController, NSWindowDelegate {
    let entryID: String
    let captureDocument: CaptureDocument
    let sourceSnapshot: ScreenSnapshot
    let selectionView: SelectionView
    private let scrollView = NSScrollView()

    /// 回车 / ✓：更新历史条目后按「确认动作」输出并关窗
    var onConfirm: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// 工具栏保存：保存到用户选的位置（取消则留在编辑器继续改）
    var onSave: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// 工具栏贴图
    var onPin: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// ⌘C 强制复制
    var onCopy: ((CGRect, [Annotation], OutputTransform, Watermark?) -> Void)?
    /// ESC / 右键：关窗放弃本次未保存改动
    var onCancel: (() -> Void)?
    /// 窗口关闭后通知流程层清掉强引用
    var onWindowClose: (() -> Void)?

    init(entryID: String, document: CaptureDocument, sourceSnapshot: ScreenSnapshot) {
        self.entryID = entryID
        self.captureDocument = document
        self.sourceSnapshot = sourceSnapshot
        let canvas = captureDocument.canvasSize
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size
            ?? CGSize(width: 1200, height: 800)
        let contentSize = CGSize(width: min(max(canvas.width, 480), visible.width * 0.85),
                                 height: min(max(canvas.height, 360), visible.height * 0.85))
        let view = SelectionView(frame: CGRect(origin: .zero, size: canvas),
                                 snapshot: sourceSnapshot,
                                 isDocumentEditor: true)
        selectionView = view

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: contentSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = L10n.t("编辑截图", "Edit Screenshot")
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 420, height: 300)
        window.center()
        super.init(window: window)
        window.delegate = self
        buildContent(size: contentSize)
        restoreDocument()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildContent(size: CGSize) {
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        scrollView.frame = container.bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.borderType = .noBorder
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 4
        scrollView.documentView = selectionView
        container.addSubview(scrollView)
        window?.contentView = container
    }

    private func restoreDocument() {
        selectionView.selection = captureDocument.selection
        selectionView.annotations = captureDocument.annotations
        selectionView.outputTransform = captureDocument.transform
        selectionView.watermark = captureDocument.watermark
        selectionView.history.reset()
        selectionView.session.setSelectedAnnotation(nil)
        selectionView.session.setPickerOpen(false)
        selectionView.needsDisplay = true

        selectionView.onConfirm = { [weak self] selection, annotations, transform, watermark in
            self?.onConfirm?(selection, annotations, transform, watermark)
        }
        selectionView.onSave = { [weak self] selection, annotations, transform, watermark in
            self?.onSave?(selection, annotations, transform, watermark)
        }
        selectionView.onPin = { [weak self] selection, annotations, transform, watermark in
            self?.onPin?(selection, annotations, transform, watermark)
        }
        selectionView.onCopy = { [weak self] selection, annotations, transform, watermark in
            self?.onCopy?(selection, annotations, transform, watermark)
        }
        selectionView.onCancel = { [weak self] in
            self?.onCancel?()
        }
        // 文档编辑窗口不参与跨屏 / 多窗口 / 长截图 / 全局 OCR 路径
        selectionView.onLongCapture = nil
        selectionView.onSelectionSettled = nil
        selectionView.onSelectionChanged = nil
        selectionView.onAutoOCRSelection = nil
        selectionView.onMultiWindowOCR = nil
    }

    func present() {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        showWindow(nil)
        window?.contentView?.layoutSubtreeIfNeeded()
        applyInitialZoom()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(selectionView)
    }

    /// 初始缩放：画布放不进窗口时按比例缩到整幅可见（不放大到 > 100%）
    private func applyInitialZoom() {
        let content = scrollView.contentSize
        let canvas = captureDocument.canvasSize
        guard content.width > 0, content.height > 0, canvas.width > 0, canvas.height > 0 else { return }
        let fit = min(1, content.width / canvas.width, content.height / canvas.height)
        scrollView.magnification = min(max(fit, scrollView.minMagnification), 1)
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        // OCR 结果浮窗关闭等场景把 key 还给本窗口时，确保键盘焦点回到画布（不是容器视图）
        guard let window else { return }
        let responder = window.firstResponder
        if responder === window || responder === window.contentView {
            window.makeFirstResponder(selectionView)
        }
    }

    func windowWillClose(_ notification: Notification) {
        selectionView.flushStyleSave()
        selectionView.onConfirm = nil
        selectionView.onSave = nil
        selectionView.onPin = nil
        selectionView.onCopy = nil
        selectionView.onCancel = nil
        onWindowClose?()
    }
}
