import Cocoa
import ImageIO
import Quartz

/// 历史窗口里删除暂存失败（`ShelfStore.remove` 返回 false：索引写失败或文件删不掉，细节已写日志）
private enum ShelfDeleteError: LocalizedError {
    case failed

    var errorDescription: String? {
        switch self {
        case .failed:
            return L10n.t("暂存索引或相关文件无法删除，请稍后重试。",
                          "The shelf index or its files couldn't be removed. Try again later.")
        }
    }
}

/// 历史截图窗口：网格展示截图暂存（`ShelfStore`）里的截图，选中后复制到剪贴板或贴到屏幕。
/// 每次打开都重新读暂存并自动选中最新一张；关窗后控制器整只释放（`onClose` 让 AppDelegate 置 nil），
/// 下次打开重新建——离屏窗口 + 视图树 + 缩略图缓存不再常驻。
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
    /// 窗口关闭后回调（AppDelegate 据此把强引用置 nil，让整个控制器释放）
    var onClose: (() -> Void)?
    private let store = ShelfStore()
    private var entries: [ShelfEntry] = []
    private var thumbnails: [String: NSImage] = [:]
    /// 缩略图对应的条目修订号（历史重编辑原地更新同 id 后据此失效缓存）
    private var thumbnailRevisions: [String: Int] = [:]
    private var selectedID: String?
    /// 历史重编辑流程（同一时间只开一个编辑窗口）
    private let editFlow = DocumentEditFlowController.shared
    /// 缩略图后台解码队列（串行，避免打开窗口时主线程一次性解码几十张卡住）
    private let thumbnailQueue = DispatchQueue(label: "tShot.history.thumbnails", qos: .userInitiated)
    /// 每次 reload / 关窗递增：旧的异步解码结果回来时直接丢弃
    private var thumbnailLoadToken = 0
    /// 暂存变化通知（新截图入库 / 删除 / 清空）→ 窗口打开时实时刷新网格
    private var shelfObserver: NSObjectProtocol?
    /// Increase Contrast / Reduce Transparency 等辅助功能显示选项变化 → 刷新卡片描边与配色
    private var displayOptionsObserver: NSObjectProtocol?

    /// 网格（collection + scroll）延后到第一次真有截图要显示时才建：
    /// 空历史开窗只显示空态，不必先为看不见的网格创建 NSCollectionView / NSScrollView
    /// （#19 克隆实测空态省 ≈0.47MB）
    private var collectionView: HistoryCollectionView?
    private var scrollView: NSScrollView?
    private let emptyContainer = NSView()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let editButton = NSButton(title: "", target: nil, action: nil)
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private let pinButton = NSButton(title: "", target: nil, action: nil)
    private let ocrButton = NSButton(title: "", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)

    static let windowSize = CGSize(width: 760, height: 540)
    private static let bottomBarHeight: CGFloat = 56
    private static let horizontalMargin: CGFloat = 16
    private static let itemIdentifier = NSUserInterfaceItemIdentifier("HistoryThumbnailItem")

    init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.t("历史截图", "Screenshot History")
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 640, height: 400)
        window.center()

        super.init(window: window)
        window.delegate = self
        buildContent()
        localize()
        shelfObserver = NotificationCenter.default.addObserver(
            forName: ShelfStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.shelfDidChange()
        }
        displayOptionsObserver = NotificationCenter.default.addObserver(
            forName: PanelStyle.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshForDisplayOptionsChange()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let shelfObserver {
            NotificationCenter.default.removeObserver(shelfObserver)
        }
        if let displayOptionsObserver {
            NotificationCenter.default.removeObserver(displayOptionsObserver)
        }
    }

    // MARK: - 界面

    private func buildContent() {
        guard let content = window?.contentView else { return }
        let bounds = content.bounds

        // 空态：暂无历史截图（图标 + 标题 + 提示）
        emptyContainer.frame = NSRect(x: 0, y: Self.bottomBarHeight, width: bounds.width,
                                      height: bounds.height - Self.bottomBarHeight)
        emptyContainer.autoresizingMask = [.width, .height]
        emptyContainer.isHidden = true
        emptyIcon.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
        emptyIcon.symbolConfiguration = .init(pointSize: 42, weight: .regular)
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyIcon.setAccessibilityElement(false)
        emptyContainer.addSubview(emptyIcon)
        emptyTitle.alignment = .center
        emptyTitle.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        emptyTitle.textColor = .labelColor
        emptyContainer.addSubview(emptyTitle)
        emptyHint.alignment = .center
        emptyHint.font = NSFont.systemFont(ofSize: 11)
        emptyHint.textColor = .secondaryLabelColor
        emptyHint.maximumNumberOfLines = 2
        emptyHint.lineBreakMode = .byWordWrapping
        emptyContainer.addSubview(emptyHint)
        content.addSubview(emptyContainer)

        // 底部统计标签（最左）+ 分隔线 + 操作栏
        summaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(summaryLabel)

        let separator = NSBox(frame: NSRect(x: 0, y: Self.bottomBarHeight, width: bounds.width, height: 1))
        separator.boxType = .custom
        separator.borderWidth = 0
        separator.fillColor = .separatorColor
        separator.contentViewMargins = .zero
        separator.autoresizingMask = [.width, .minYMargin]
        content.addSubview(separator)

        editButton.bezelStyle = .rounded
        editButton.target = self
        editButton.action = #selector(editSelected)
        content.addSubview(editButton)

        copyButton.bezelStyle = .rounded
        copyButton.target = self
        copyButton.action = #selector(copySelected)
        copyButton.keyEquivalent = "\r"
        content.addSubview(copyButton)

        pinButton.bezelStyle = .rounded
        pinButton.target = self
        pinButton.action = #selector(pinSelected)
        content.addSubview(pinButton)

        ocrButton.bezelStyle = .rounded
        ocrButton.target = self
        ocrButton.action = #selector(recognizeSelected)
        content.addSubview(ocrButton)

        closeButton.bezelStyle = .rounded
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        closeButton.keyEquivalent = "\u{1b}"
        content.addSubview(closeButton)

        // 显式键盘焦点顺序：底栏按钮 → 关闭 → 回到网格（网格建出来时再接上首尾）
        copyButton.nextKeyView = pinButton
        pinButton.nextKeyView = closeButton

        layoutChrome(in: content.bounds)
    }

    /// 首次要显示网格时才创建 collection + scroll（空历史不开窗只走空态，这两样就不建）。
    @discardableResult
    private func installGridIfNeeded() -> HistoryCollectionView? {
        if let existing = collectionView { return existing }
        guard let content = window?.contentView else { return nil }
        let bounds = content.bounds
        let grid = HistoryCollectionView()
        // 网格：3 列缩略图（每项 220×150），可单选
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 220, height: 150)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.backgroundColors = [.clear]
        grid.register(HistoryThumbnailItem.self, forItemWithIdentifier: Self.itemIdentifier)
        grid.dataSource = self
        grid.delegate = self
        // 可把缩略图拖到 Finder / 其它 App（拖出的是暂存里的原 PNG 文件）
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setAccessibilityLabel(AccessibilityLabels.historyGrid())
        grid.setAccessibilityHelp(AccessibilityLabels.historyGridHelp())
        grid.onMenuForEvent = { [weak self] event in self?.contextMenu(for: event) }
        grid.onDoubleClick = { [weak self] indexPath in self?.doubleClicked(indexPath) }
        grid.onMove = { [weak self] move in self?.moveSelection(move) }
        grid.onDeleteSelection = { [weak self] in self?.deleteSelected() }
        grid.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        grid.onEditSelection = { [weak self] in self?.editSelected() }
        grid.onOCRSelection = { [weak self] in self?.recognizeSelected() }

        let scroll = NSScrollView()
        scroll.frame = NSRect(x: 0, y: Self.bottomBarHeight, width: bounds.width,
                              height: bounds.height - Self.bottomBarHeight)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        grid.frame = scroll.bounds
        grid.autoresizingMask = [.width]
        scroll.documentView = grid
        // 放在最底层（空态容器在上面；有截图时空态隐藏）；底栏按钮始终在滚动区之上
        content.addSubview(scroll, positioned: .below, relativeTo: nil)

        // 显式键盘焦点顺序：网格 → 复制 → 贴图 → 关闭 → 回到网格（Tab / Shift+Tab）
        grid.nextKeyView = copyButton
        closeButton.nextKeyView = grid
        collectionView = grid
        scrollView = scroll
        return grid
    }

    /// 底栏按钮 / 空态文案布局（窗口尺寸变化时重算）
    private func layoutChrome(in bounds: CGRect) {
        let gap: CGFloat = 8
        let buttonY: CGFloat = 14
        let buttonHeight: CGFloat = 28
        closeButton.frame = NSRect(x: bounds.width - Self.horizontalMargin - 64, y: buttonY, width: 64, height: buttonHeight)
        ocrButton.frame = NSRect(x: closeButton.frame.minX - gap - 92, y: buttonY, width: 92, height: buttonHeight)
        pinButton.frame = NSRect(x: ocrButton.frame.minX - gap - 92, y: buttonY, width: 92, height: buttonHeight)
        copyButton.frame = NSRect(x: pinButton.frame.minX - gap - 128, y: buttonY, width: 128, height: buttonHeight)
        editButton.frame = NSRect(x: copyButton.frame.minX - gap - 68, y: buttonY, width: 68, height: buttonHeight)

        summaryLabel.frame = NSRect(x: Self.horizontalMargin, y: buttonY + 6,
                                    width: max(editButton.frame.minX - Self.horizontalMargin - 12, 40), height: 16)

        let emptyHeight = bounds.height - Self.bottomBarHeight
        let centerY = emptyHeight / 2
        emptyIcon.frame = NSRect(x: (bounds.width - 48) / 2, y: centerY + 26, width: 48, height: 44)
        let labelWidth = max(bounds.width - 80, 200)
        let labelX = (bounds.width - labelWidth) / 2
        emptyTitle.frame = NSRect(x: labelX, y: centerY + 4, width: labelWidth, height: 20)
        emptyHint.frame = NSRect(x: labelX, y: centerY - 38, width: labelWidth, height: 36)
    }

    private func localize() {
        window?.title = L10n.t("历史截图", "Screenshot History")
        editButton.title = L10n.t("编辑", "Edit")
        editButton.toolTip = L10n.t("重新编辑标注 / 裁剪（E）", "Re-edit annotations / crop (E)")
        copyButton.title = L10n.t("复制到剪贴板", "Copy to Clipboard")
        copyButton.toolTip = L10n.t("复制当前截图（回车）", "Copy this screenshot (Return)")
        pinButton.title = L10n.t("贴到屏幕", "Pin to Screen")
        pinButton.toolTip = L10n.t("把这张图钉在屏幕上", "Pin this image to the screen")
        ocrButton.title = L10n.t("文字 / 二维码", "Text / QR")
        ocrButton.toolTip = L10n.t("识别这张图里的文字（O）", "Recognize text in this image (O)")
        closeButton.title = L10n.t("关闭", "Close")
        emptyTitle.stringValue = L10n.t("暂无历史截图", "No screenshot history yet")
        emptyHint.stringValue = L10n.t("截图成功后会自动存入这里（最多 %@ 张，可在 设置 → 截图 里调整）。", "Successful captures are stored here automatically (up to %@; adjust in Settings → Capture).", String(describing: (ShelfStore.loadMaxCount())))
    }

    // MARK: - 数据

    /// 暂存数据变化：窗口可见时实时刷新；保留仍然存在的选中项，否则选中最新一张
    private func shelfDidChange() {
        guard window?.isVisible == true else { return }
        reload(preservingSelection: true)
    }

    /// 重读暂存并刷新网格。
    /// - `preservingSelection == false`：打开窗口时用，始终选中最新一张
    /// - `preservingSelection == true`：新截图入库时用，尽量保留用户当前选中项（失效则回退最新）
    private func reload(preservingSelection: Bool = false) {
        let previousID = preservingSelection ? selectedID : nil
        let all = store.entries()
        entries = all
        // 同一 id 且 revision 未变的缩略图缓存复用；已删除 / 被重编辑过的失效重解。
        // 用 uniquingKeysWith 而不是 uniqueKeysWithValues：索引万一出现重复 id 也不会 trap 崩掉窗口（保留先出现的）
        let revisionsByID = Dictionary(all.map { ($0.id, $0.revision) }, uniquingKeysWith: { first, _ in first })
        thumbnails = thumbnails.filter { id, _ in revisionsByID[id] == thumbnailRevisions[id] }
        thumbnailRevisions = thumbnailRevisions.filter { revisionsByID[$0.key] != nil }
        thumbnailLoadToken &+= 1
        let token = thumbnailLoadToken

        // 空历史且网格还没建过：只更新空态，不为了空列表创建 collection / scroll
        if all.isEmpty && collectionView == nil {
            selectedID = nil
            updateEmptyState()
            updateActionButtons()
            return
        }
        let grid = installGridIfNeeded()
        grid?.reloadData()
        grid?.layoutSubtreeIfNeeded()
        let targetID = previousID.flatMap { id in
            entries.contains(where: { $0.id == id }) ? id : nil
        } ?? entries.first?.id
        grid?.selectionIndexPaths = []
        if let targetID, let index = entries.firstIndex(where: { $0.id == targetID }) {
            grid?.selectItems(at: [IndexPath(item: index, section: 0)], scrollPosition: [])
        }
        selectedID = targetID
        updateEmptyState()
        updateActionButtons()

        // 缺缩略图的条目后台渐进解码（新截图 / 首次打开只解码新增的那些）；先显示占位图标。
        // 窗口不可见时就别排了：解码结果回主线程也会被丢弃，白占解码时间与内存
        guard window?.isVisible == true else { return }
        let store = self.store
        for entry in all where thumbnails[entry.id] == nil {
            let revision = entry.revision
            thumbnailQueue.async { [weak self] in
                guard let cgImage = store.thumbnail(for: entry, maxPixel: 480) else { return }
                let image = NSImage(cgImage: cgImage,
                                    size: CGSize(width: cgImage.width, height: cgImage.height))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.thumbnailLoadToken == token, self.window?.isVisible == true else { return }
                    guard let index = self.entries.firstIndex(where: { $0.id == entry.id }),
                          self.entries[index].revision == revision else { return }
                    self.thumbnails[entry.id] = image
                    self.thumbnailRevisions[entry.id] = revision
                    if let item = self.collectionView?.item(at: IndexPath(item: index, section: 0)) as? HistoryThumbnailItem {
                        item.configure(entry: entry, thumbnail: image)
                    }
                }
            }
        }
    }

    private var selectedEntry: ShelfEntry? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    private func updateEmptyState() {
        let isEmpty = entries.isEmpty
        scrollView?.isHidden = isEmpty
        emptyContainer.isHidden = !isEmpty
        summaryLabel.stringValue = isEmpty
            ? ""
            : L10n.t("共 %@ 张 · 双击编辑 · 空格预览 · Delete 删除", "%@ stored · double-click edits · Space previews · Delete removes", String(describing: (entries.count)))
        if isEmpty {
            summaryLabel.setAccessibilityElement(false)
        } else {
            summaryLabel.setAccessibilityElement(true)
            summaryLabel.setAccessibilityLabel(L10n.t("共 %@ 张历史截图", "%@ screenshots stored", String(describing: (entries.count))))
        }
        updateEmptyStateAccessibility()
        if let content = window?.contentView {
            layoutChrome(in: content.bounds)
        }
        refreshQuickLookIfVisible()
    }

    private func updateActionButtons() {
        let hasSelection = selectedEntry != nil
        let editable = selectedEntry.map { store.canEditDocument(id: $0.id) } ?? false
        editButton.isEnabled = editable
        copyButton.isEnabled = hasSelection
        pinButton.isEnabled = hasSelection
        ocrButton.isEnabled = hasSelection
    }

    // MARK: - 展示

    func present() {
        localize()
        NSApp.activate(ignoringOtherApps: true)
        // 先上屏再 reload：缩略图后台解码要求窗口可见（同一轮 runloop 内完成，画面上不会闪一下空态）
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        reload()
        if let grid = collectionView { window?.makeFirstResponder(grid) }
    }

    /// 打开时空网格也要让 VoiceOver 读到「暂无历史截图」而不是一个空列表
    private func updateEmptyStateAccessibility() {
        emptyContainer.setAccessibilityElement(true)
        emptyContainer.setAccessibilityRole(.group)
        emptyContainer.setAccessibilityLabel(L10n.t("暂无历史截图", "No screenshot history yet"))
        emptyContainer.setAccessibilityHelp(emptyHint.stringValue)
    }

    /// 设置里切换语言时刷新窗口文案
    func refreshForLanguage() {
        localize()
        updateEmptyState()
        updateActionButtons()
    }

    /// Increase Contrast / Reduce Transparency 变化：重画网格卡片与空态
    private func refreshForDisplayOptionsChange() {
        if let grid = collectionView {
            for indexPath in grid.indexPathsForVisibleItems() {
                (grid.item(at: indexPath) as? HistoryThumbnailItem)?.refreshAppearance()
            }
            grid.needsDisplay = true
        }
        window?.contentView?.needsDisplay = true
    }

    // MARK: - 操作

    @objc private func copySelected() {
        guard let entry = selectedEntry, let image = store.image(for: entry) else {
            NSSound.beep()
            reload()
            return
        }
        Task { @MainActor [weak self] in
            do {
                _ = try await ScreenshotOutput.copyToPasteboardAsync(image)
            } catch {
                self?.showError(error)
            }
        }
    }

    /// 编辑选中的历史截图：打开文档编辑器（只有带可编辑文档 / 源图的条目可点）
    @objc private func editSelected() {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        guard store.canEditDocument(id: entry.id) else {
            NSSound.beep()
            updateActionButtons()
            return
        }
        _ = editFlow.openEditor(for: entry)
    }

    /// 直接识别选中历史截图里的文字（不需要进编辑器；结果浮窗复用 OCR 那一套）
    @objc private func recognizeSelected() {
        guard let entry = selectedEntry, let image = store.image(for: entry) else {
            NSSound.beep()
            reload()
            return
        }
        let screen = window?.screen ?? NSScreen.main
        OCRSelectionService.shared.recognize(
            croppedImage: image,
            screenRect: window?.frame,
            screen: screen,
            onSuccess: nil,
            onError: { [weak self] message in
                self?.showOCRError(message)
            }
        )
    }

    private func showOCRError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.t("文字识别失败", "Text recognition failed")
        alert.informativeText = message
        alert.runModal()
    }

    @objc private func pinSelected() {
        // 直接把暂存文件路径交给贴图 helper 解码，主进程不再先把整幅解进内存
        guard let entry = selectedEntry, let url = store.fileURL(for: entry) else {
            NSSound.beep()
            reload()
            return
        }
        PinManager.shared.pin(fileURL: url,
                             pixelSize: CGSize(width: entry.pixelWidth, height: entry.pixelHeight),
                             pointSize: entry.pointSize)
    }

    /// 右键菜单：在 Finder 中显示暂存文件
    @objc private func revealSelected() {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        let url = store.directory.appendingPathComponent(entry.fileName)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 右键菜单：删除选中的暂存（`ShelfStore.remove` 会发变更通知刷新列表）；
    /// 索引写失败 / 文件删不掉时不再静默丢弃返回值，弹错误提示
    @objc private func deleteSelected() {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        guard store.remove(id: entry.id) else {
            showError(ShelfDeleteError.failed)
            return
        }
    }

    /// 右键点到某张缩略图：先选中它再弹菜单（菜单动作作用于选中项）
    private func contextMenu(for event: NSEvent) -> NSMenu? {
        guard let grid = collectionView else { return nil }
        let point = grid.convert(event.locationInWindow, from: nil)
        guard let indexPath = grid.indexPathForItem(at: point),
              entries.indices.contains(indexPath.item) else { return nil }
        if !grid.selectionIndexPaths.contains(indexPath) {
            grid.selectItems(at: [indexPath], scrollPosition: [])
            selectedID = entries[indexPath.item].id
            updateActionButtons()
        }
        let editable = store.canEditDocument(id: entries[indexPath.item].id)
        let menu = NSMenu()
        let editItem = NSMenuItem(title: L10n.t("编辑…", "Edit…"), action: #selector(editSelected), keyEquivalent: "")
        editItem.target = self
        editItem.isEnabled = editable
        menu.addItem(editItem)
        let ocrItem = NSMenuItem(title: L10n.t("文字 / 二维码识别", "Text / QR Recognition"), action: #selector(recognizeSelected), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)
        menu.addItem(.separator())

        let items: [(String, Selector)] = [
            (L10n.t("快速预览（空格）", "Quick Look (Space)"), #selector(quickLookSelected)),
            (L10n.t("复制到剪贴板", "Copy to Clipboard"), #selector(copySelected)),
            (L10n.t("贴到屏幕", "Pin to Screen"), #selector(pinSelected)),
            (L10n.t("在 Finder 中显示", "Reveal in Finder"), #selector(revealSelected)),
            (L10n.t("删除", "Delete"), #selector(deleteSelected))
        ]
        for (index, item) in items.enumerated() {
            if index == items.count - 1 { menu.addItem(.separator()) }
            let menuItem = NSMenuItem(title: item.0, action: item.1, keyEquivalent: "")
            menuItem.target = self
            menu.addItem(menuItem)
        }
        return menu
    }

    /// 方向键 / PageUp / PageDown / Home / End 切换选中，选中项滚进可见区
    private func moveSelection(_ move: HistoryGridNavigation.Move) {
        guard !entries.isEmpty else { return }
        let current = selectedID.flatMap { id in entries.firstIndex(where: { $0.id == id }) } ?? 0
        guard let next = HistoryGridNavigation.destination(from: current, count: entries.count, move: move) else { return }
        let indexPath = IndexPath(item: next, section: 0)
        collectionView?.selectItems(at: [indexPath], scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge])
        selectedID = entries[next].id
        updateActionButtons()
        refreshQuickLookIfVisible()
    }


    /// 双击缩略图：有可编辑文档 → 进编辑器；否则复制到剪贴板（窗口不关）
    private func doubleClicked(_ indexPath: IndexPath) {
        guard entries.indices.contains(indexPath.item) else { return }
        collectionView?.selectItems(at: [indexPath], scrollPosition: [])
        selectedID = entries[indexPath.item].id
        updateActionButtons()
        if store.canEditDocument(id: entries[indexPath.item].id) {
            editSelected()
        } else {
            copySelected()
        }
    }

    // MARK: - Quick Look（空格预览原图，系统 QLPreviewPanel 按需读取 PNG）

    private func selectedFileURL() -> URL? {
        guard let entry = selectedEntry else { return nil }
        return store.directory.appendingPathComponent(entry.fileName)
    }

    /// 空格 / 右键「快速预览」：弹出或收起系统 Quick Look 预览面板
    private func toggleQuickLook() {
        guard selectedFileURL() != nil else {
            NSSound.beep()
            return
        }
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func quickLookSelected() {
        toggleQuickLook()
    }

    /// 选中项变了 / 缓存刷新时，若预览面板正开着就同步刷新或收起
    private func refreshQuickLookIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        if selectedEntry == nil {
            panel.orderOut(nil)
        } else {
            panel.currentPreviewItemIndex = 0
            panel.reloadData()
        }
    }

    private func closeQuickLookIfNeeded() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) }
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    @objc private func closeWindow() {
        closeQuickLookIfNeeded()
        close()
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("操作失败", "Action failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        if let content = window?.contentView {
            layoutChrome(in: content.bounds)
        }
    }

    /// 关窗：收起 Quick Look、放掉缩略图与条目，然后通知 AppDelegate 把控制器整只释放
    /// （下次打开重新建；离屏窗口 + 视图树不再常驻）
    func windowWillClose(_ notification: Notification) {
        closeQuickLookIfNeeded()
        // 先摘掉可见项的缩略图：不等 AppKit 回收集合视图 / item，大图（整屏像素）这一刻就没人引用
        if let grid = collectionView {
            for item in grid.visibleItems() {
                (item as? HistoryThumbnailItem)?.clearThumbnail()
            }
            grid.reloadData()
        }
        thumbnailLoadToken &+= 1   // 丢弃还在路上的解码结果
        thumbnails.removeAll()
        thumbnailRevisions.removeAll()
        entries.removeAll()
        selectedID = nil
        // 自己的状态清完再放手；异步回调，避免在 AppKit 正在收尾的调用栈里把 self（含窗口）释放掉
        let handler = onClose
        onClose = nil
        DispatchQueue.main.async {
            handler?()
        }
    }

    // MARK: - NSCollectionViewDataSource / Delegate

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        entries.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.itemIdentifier, for: indexPath)
        guard let thumbnailItem = item as? HistoryThumbnailItem,
              entries.indices.contains(indexPath.item) else { return item }
        let entry = entries[indexPath.item]
        thumbnailItem.configure(entry: entry, thumbnail: thumbnails[entry.id])
        return thumbnailItem
    }

    /// 拖出缩略图：把暂存里的原 PNG 文件 URL 交给拖拽会话
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard entries.indices.contains(indexPath.item) else { return nil }
        let url = store.directory.appendingPathComponent(entries[indexPath.item].fileName)
        return url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let indexPath = indexPaths.first, entries.indices.contains(indexPath.item) {
            selectedID = entries[indexPath.item].id
        }
        updateActionButtons()
        refreshQuickLookIfVisible()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        if collectionView.selectionIndexPaths.isEmpty {
            selectedID = nil
        }
        updateActionButtons()
    }
}

extension HistoryWindowController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int {
        selectedEntry == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        guard let url = selectedFileURL() else {
            return NSURL(fileURLWithPath: store.directory.path)
        }
        return url as NSURL
    }
}

/// 历史网格：接管右键菜单（按点击位置选中）、双击、键盘导航与焦点切换
private final class HistoryCollectionView: NSCollectionView {
    var onMenuForEvent: ((NSEvent) -> NSMenu?)?
    var onDoubleClick: ((IndexPath) -> Void)?
    var onMove: ((HistoryGridNavigation.Move) -> Void)?
    var onDeleteSelection: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onEditSelection: (() -> Void)?
    var onOCRSelection: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48:                                 // Tab / Shift+Tab：在网格与底部按钮之间切换焦点
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
            return
        case 123: onMove?(.left); return         // ←
        case 124: onMove?(.right); return        // →
        case 125: onMove?(.down); return         // ↓（3 列网格）
        case 126: onMove?(.up); return           // ↑
        case 116: onMove?(.pageUp); return       // Page Up
        case 121: onMove?(.pageDown); return     // Page Down
        case 115: onMove?(.first); return        // Home
        case 119: onMove?(.last); return         // End
        case 51, 117:                            // Delete / Backspace / 前向删除
            onDeleteSelection?()
            return
        case 49:                                 // 空格：Quick Look 预览原图
            onQuickLook?()
            return
        default:
            // E = 编辑，O = 识别文字（不带 ⌘/⌥/⌃ 修饰键时）
            let modifiers = event.modifierFlags.intersection([.command, .option, .control])
            if modifiers.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased() {
                if key == "e" { onEditSelection?(); return }
                if key == "o" { onOCRSelection?(); return }
            }
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenuForEvent?(event) ?? super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if let indexPath = indexPathForItem(at: point) {
                onDoubleClick?(indexPath)
                return
            }
        }
        super.mouseDown(with: event)
    }
}

/// 历史截图网格里的单项：缩略图 + 一行时间 / 像素尺寸，选中时用强调色描边。
private final class HistoryThumbnailItem: NSCollectionViewItem {
    private let thumbView = NSImageView()
    private let placeholderView = NSImageView()
    private let captionLabel = NSTextField(labelWithString: "")

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    override func loadView() {
        let root = HistoryThumbnailRootView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        root.onAppearanceChange = { [weak self] in self?.updateAppearance() }
        root.onHoverChange = { [weak self] hovered in
            self?.isHovered = hovered
            self?.updateAppearance()
        }
        view = root

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.imageAlignment = .alignCenter
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(thumbView)

        placeholderView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        placeholderView.symbolConfiguration = .init(pointSize: 28, weight: .regular)
        placeholderView.contentTintColor = .tertiaryLabelColor
        placeholderView.imageScaling = .scaleProportionallyUpOrDown
        placeholderView.setAccessibilityElement(false)
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(placeholderView)

        captionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.alignment = .center
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.setAccessibilityElement(false)
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(captionLabel)

        thumbView.setAccessibilityElement(false)
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityHelp(AccessibilityLabels.historyEntryHelp())

        NSLayoutConstraint.activate([
            thumbView.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            thumbView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            thumbView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            thumbView.bottomAnchor.constraint(equalTo: captionLabel.topAnchor, constant: -4),
            captionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            captionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            captionLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            captionLabel.heightAnchor.constraint(equalToConstant: 16),
            placeholderView.centerXAnchor.constraint(equalTo: thumbView.centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: thumbView.centerYAnchor),
            placeholderView.widthAnchor.constraint(equalToConstant: 34),
            placeholderView.heightAnchor.constraint(equalToConstant: 30)
        ])
        updateAppearance()
    }

    override var isSelected: Bool {
        didSet { updateAppearance() }
    }

    /// 关窗前摘掉缩略图：立刻放掉大图，不等 AppKit 回收视图
    func clearThumbnail() {
        thumbView.image = nil
        thumbView.isHidden = true
        placeholderView.isHidden = false
    }

    func configure(entry: ShelfEntry, thumbnail: NSImage?) {
        thumbView.image = thumbnail
        thumbView.isHidden = thumbnail == nil
        placeholderView.isHidden = thumbnail != nil
        let time = Self.timeFormatter.string(from: entry.createdAt)
        captionLabel.stringValue = "\(time) · \(entry.pixelWidth)×\(entry.pixelHeight)"
        view.setAccessibilityLabel(AccessibilityLabels.historyEntry(time: time,
                                                                     pixelWidth: entry.pixelWidth,
                                                                     pixelHeight: entry.pixelHeight))
        view.setAccessibilityHelp(AccessibilityLabels.historyEntryHelp())
        view.setAccessibilityIdentifier("history.item.\(entry.id)")
    }

    private var isHovered = false

    /// 辅助功能显示选项变化时由窗口控制器调用
    func refreshAppearance() {
        updateAppearance()
    }

    private func updateAppearance() {
        let increaseContrast = PanelStyle.currentPalette.options.increaseContrast
        let reduceTransparency = PanelStyle.currentPalette.options.reduceTransparency
        view.layer?.cornerRadius = 8
        if isSelected {
            view.layer?.borderWidth = increaseContrast ? 3 : 2
            view.layer?.borderColor = NSColor.controlAccentColor.cgColor
            view.layer?.backgroundColor = NSColor.controlAccentColor
                .withAlphaComponent(increaseContrast ? 0.22 : (reduceTransparency ? 0.14 : 0.10)).cgColor
        } else if isHovered {
            view.layer?.borderWidth = increaseContrast ? 2 : 1
            view.layer?.borderColor = NSColor.controlAccentColor
                .withAlphaComponent(increaseContrast ? 0.80 : 0.45).cgColor
            view.layer?.backgroundColor = NSColor.labelColor
                .withAlphaComponent(increaseContrast ? 0.10 : 0.035).cgColor
        } else {
            view.layer?.borderWidth = increaseContrast ? 2 : 1
            view.layer?.borderColor = increaseContrast
                ? NSColor.labelColor.withAlphaComponent(0.55).cgColor
                : NSColor.separatorColor.cgColor
            view.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
    }

}

/// 缩略图根视图：系统深浅色切换 / 鼠标悬停时通知父 item 刷新 layer 颜色
private final class HistoryThumbnailRootView: NSView {
    var onAppearanceChange: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildHoverTrackingArea(&hoverTrackingArea)
    }

    override func mouseEntered(with event: NSEvent) {
        if !isHovered {
            isHovered = true
            onHoverChange?(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered {
            isHovered = false
            onHoverChange?(false)
        }
    }
}
