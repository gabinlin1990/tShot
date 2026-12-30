import Cocoa
import UniformTypeIdentifiers
import os

private let documentEditLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "DocumentEdit")

/// 历史截图重新编辑的流程编排：
/// 从 `ShelfStore` 读文档 + 未标注源图 → 打开 `DocumentEditorWindowController` →
/// 确认 / 保存 / 贴图 / 复制时重新渲染、原地更新暂存条目（保留源图）、再执行对应确认动作。
///
/// 同一时间只开一个编辑窗口；输出语义沿用截图确认动作（复制 / 保存到目录 / 保存面板 / 贴图）。
final class DocumentEditFlowController {
    /// App 内共用一份：同一时间只开一个历史编辑窗口（历史窗口 / 菜单入口都走它）
    static let shared = DocumentEditFlowController()

    private var editor: DocumentEditorWindowController?
    /// 当前编辑条目的命名上下文（`{app}` / `{title}` / `{seq}`）：从暂存条目还原，重编辑保存时沿用
    private var naming: FileNameContext = .empty
    /// 贴图标注会话：非 nil = 这次编辑的是当前钉图（不读写暂存库，确认后把结果图交回调用方写回贴图）
    private struct PinEditSession {
        let onCommit: (CGImage, CGSize) -> Void
    }
    private var pinSession: PinEditSession?

    private init() {}

    /// 当前是否有编辑窗口打开（供外部判断互斥 / 菜单状态）
    var isEditing: Bool { editor != nil }

    /// 从确认通知上的「编辑」进入：源图在后台异步编码落盘，通知刚弹出时文档可能还差几百毫秒就绪；
    /// 未就绪则短轮询等待（约 1.5 秒），成功即打开，最终仍没有文档再走正常提示
    func openEntryFromNotification(entryID: String) {
        retryOpenFromNotification(entryID: entryID, attemptsLeft: 10)
    }

    private func retryOpenFromNotification(entryID: String, attemptsLeft: Int) {
        if let editor {
            editor.window?.makeKeyAndOrderFront(nil)
            return
        }
        let store = ShelfStore()
        guard let entry = store.entries().first(where: { $0.id == entryID }) else {
            NSSound.beep()
            return
        }
        if store.hasDocument(id: entryID) {
            _ = openEditor(for: entry)
            return
        }
        guard attemptsLeft > 0 else {
            _ = openEditor(for: entry)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.retryOpenFromNotification(entryID: entryID, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// 贴图标注（右键「标注」/ 空格）：复用标注编辑器编辑当前钉图。
    /// 不读写暂存库；确认（回车 / ✓）后用渲染结果回调 `onCommit`（位置不动地写回这张钉图），Esc 取消不改图。
    @discardableResult
    func openEditorForPin(image: CGImage, pointSize: CGSize, onCommit: @escaping (CGImage, CGSize) -> Void) -> Bool {
        if let editor {
            editor.window?.makeKeyAndOrderFront(nil)
            return true
        }
        guard CaptureEditorPolicy.canEdit(width: image.width, height: image.height) else {
            showAlert(title: L10n.t("无法编辑", "Can't Edit"),
                      message: L10n.t("图片过大，暂不支持在编辑器中重新标注。",
                                      "This image is too large to annotate in the editor."))
            return false
        }
        guard let snapshot = ScreenSnapshot(image: image) else {
            showAlert(title: L10n.t("无法编辑", "Can't Edit"),
                      message: L10n.t("无法读取贴图图像，请重试。",
                                      "Could not read the pinned image; please try again."))
            return false
        }
        var canvas = pointSize
        if !(canvas.width > 0 && canvas.height > 0) || !canvas.width.isFinite || !canvas.height.isFinite {
            canvas = CGSize(width: max(CGFloat(image.width) / 2, 1), height: max(CGFloat(image.height) / 2, 1))
        }
        canvas = CGSize(width: max(canvas.width, 1), height: max(canvas.height, 1))
        let document = CaptureDocument(sourceFileName: "pin.png",
                                       sourcePixelWidth: image.width,
                                       sourcePixelHeight: image.height,
                                       canvasSize: canvas,
                                       selection: CGRect(origin: .zero, size: canvas),
                                       annotations: [],
                                       transform: .identity,
                                       watermark: nil)
        let controller = DocumentEditorWindowController(entryID: "pin-editing",
                                                         document: document,
                                                         sourceSnapshot: snapshot)
        controller.onConfirm = { [weak self] selection, annotations, transform, watermark in
            self?.handlePinConfirm(selection: selection, annotations: annotations, transform: transform,
                                   watermark: watermark)
        }
        controller.onSave = { [weak self] selection, annotations, transform, watermark in
            self?.handlePinSave(selection: selection, annotations: annotations, transform: transform,
                                watermark: watermark)
        }
        controller.onPin = { [weak self] selection, annotations, transform, watermark in
            self?.handlePinPinNew(selection: selection, annotations: annotations, transform: transform,
                                  watermark: watermark)
        }
        controller.onCopy = { [weak self] selection, annotations, transform, watermark in
            self?.handlePinCopy(selection: selection, annotations: annotations, transform: transform,
                                watermark: watermark)
        }
        controller.onCancel = { [weak self] in
            self?.closeEditor()
        }
        controller.onWindowClose = { [weak self] in
            self?.editor = nil
            self?.naming = .empty
            self?.pinSession = nil
        }
        pinSession = PinEditSession(onCommit: onCommit)
        editor = controller
        naming = .empty
        controller.present()
        return true
    }

    // MARK: - 贴图标注会话的输出（不碰暂存库）

    private func handlePinConfirm(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                                  watermark: Watermark?) {
        guard let editor, let session = pinSession,
              let composed = compose(editor: editor, selection: selection, annotations: annotations,
                                     transform: transform, watermark: watermark) else { return }
        closeEditor()
        session.onCommit(composed.image, composed.pointSize)
    }

    private func handlePinSave(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                               watermark: Watermark?) {
        guard let editor, let session = pinSession,
              let composed = compose(editor: editor, selection: selection, annotations: annotations,
                                     transform: transform, watermark: watermark) else { return }
        let preferences = OutputPreferencesStore.load()
        let panel = NSSavePanel()
        panel.title = L10n.t("保存贴图", "Save Pinned Image")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(
            template: preferences.fileNameTemplate
        )
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let output = ExportDecorator.decorate(composed.image, preferences: preferences)
            try ScreenshotOutput.writePNG(output, to: url)
        } catch {
            showAlert(title: L10n.t("保存失败", "Save failed"),
                      message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        closeEditor()
        session.onCommit(composed.image, composed.pointSize)
    }

    private func handlePinPinNew(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                                 watermark: Watermark?) {
        guard let editor, pinSession != nil,
              let composed = compose(editor: editor, selection: selection, annotations: annotations,
                                     transform: transform, watermark: watermark) else { return }
        PinManager.shared.pin(image: composed.image, pointSize: composed.pointSize, near: nil, origin: .file)
        closeEditor()
    }

    private func handlePinCopy(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                               watermark: Watermark?) {
        guard let editor, pinSession != nil,
              let composed = compose(editor: editor, selection: selection, annotations: annotations,
                                     transform: transform, watermark: watermark) else { return }
        Task { @MainActor [weak self] in
            do {
                _ = try await ScreenshotOutput.copyToPasteboardAsync(composed.image)
                self?.closeEditor()
            } catch {
                self?.showAlert(title: L10n.t("复制失败", "Copy failed"),
                                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    /// 打开某条暂存的可编辑窗口；文档或源图缺失返回 false（不崩、给出提示）
    @discardableResult
    func openEditor(for entry: ShelfEntry) -> Bool {
        if let editor {
            editor.window?.makeKeyAndOrderFront(nil)
            return true
        }
        let store = ShelfStore()
        guard let document = store.document(for: entry) else {
            showAlert(title: L10n.t("无法编辑", "Can't Edit"),
                      message: L10n.t("这条截图缺少可编辑源图或文档（可能已被清理）。仍可复制 / 贴图 / 识别文字。",
                                      "This screenshot has no editable source or document (it may have been cleaned up). Copy, pin, or recognize text instead."))
            return false
        }
        guard CaptureEditorPolicy.canEdit(width: document.sourcePixelWidth,
                                         height: document.sourcePixelHeight) else {
            showAlert(title: L10n.t("无法编辑", "Can't Edit"),
                      message: L10n.t("图片过大，暂不支持在编辑器中重新编辑。仍可复制 / 贴图 / 识别文字。",
                                      "This image is too large to re-edit in the editor. Copy, pin, or recognize text instead."))
            return false
        }
        guard let source = store.sourceImage(for: document),
              let snapshot = ScreenSnapshot(image: source) else {
            showAlert(title: L10n.t("无法编辑", "Can't Edit"),
                      message: L10n.t("这条截图缺少可编辑源图或文档（可能已被清理）。仍可复制 / 贴图 / 识别文字。",
                                      "This screenshot has no editable source or document (it may have been cleaned up). Copy, pin, or recognize text instead."))
            return false
        }
        let controller = DocumentEditorWindowController(entryID: entry.id,
                                                         document: document,
                                                         sourceSnapshot: snapshot)
        controller.onConfirm = { [weak self] selection, annotations, transform, watermark in
            self?.handleConfirm(selection: selection, annotations: annotations, transform: transform,
                                watermark: watermark)
        }
        controller.onSave = { [weak self] selection, annotations, transform, watermark in
            self?.handleSave(selection: selection, annotations: annotations, transform: transform,
                             watermark: watermark)
        }
        controller.onPin = { [weak self] selection, annotations, transform, watermark in
            self?.handlePin(selection: selection, annotations: annotations, transform: transform,
                            watermark: watermark)
        }
        controller.onCopy = { [weak self] selection, annotations, transform, watermark in
            self?.handleCopy(selection: selection, annotations: annotations, transform: transform,
                             watermark: watermark)
        }
        controller.onCancel = { [weak self] in
            self?.closeEditor()
        }
        controller.onWindowClose = { [weak self] in
            self?.editor = nil
            self?.naming = .empty
        }
        editor = controller
        naming = entry.namingContext
        controller.present()
        return true
    }

    private func closeEditor() {
        let current = editor
        editor = nil
        pinSession = nil
        naming = .empty
        current?.close()
    }

    // MARK: - 渲染 / 更新暂存

    private struct Composed {
        let draft: CaptureDocumentDraft
        let image: CGImage
        let pointSize: CGSize
    }

    /// 用文档 + 当前选区 / 标注 / 变换重新渲染最终图（与截图出图同一套 `AnnotationRenderer`）
    private func compose(editor: DocumentEditorWindowController,
                         selection: CGRect,
                         annotations: [Annotation],
                         transform: OutputTransform,
                         watermark: Watermark?) -> Composed? {
        let document = editor.captureDocument
        guard SelectionGeometry.isValid(selection) else {
            showAlert(title: L10n.t("无法出图", "Can't Render"),
                      message: L10n.t("选区太小或无效，请调整裁剪框后再试。",
                                      "The selection is too small or invalid. Adjust the crop and try again."))
            return nil
        }
        guard let output = CaptureDocumentRenderer.render(document: document,
                                                          source: editor.sourceSnapshot.previewImage,
                                                          selection: selection,
                                                          annotations: annotations,
                                                          transform: transform,
                                                          watermark: watermark) else {
            showAlert(title: L10n.t("无法出图", "Can't Render"),
                      message: L10n.t("无法从源图裁出当前选区，请调整裁剪框后再试。",
                                      "Could not crop the selection from the source image. Adjust the crop and try again."))
            return nil
        }
        let draft = CaptureDocumentDraft(canvasSize: document.canvasSize,
                                         selection: selection,
                                         annotations: annotations,
                                         transform: transform,
                                         watermark: watermark)
        return Composed(draft: draft, image: output.image, pointSize: output.pointSize)
    }

    /// 渲染并原地更新历史条目（成品 PNG + 文档，revision +1，保留未标注源图）
    private func saveComposed(_ composed: Composed, entryID: String) -> Bool {
        let updated = ShelfStore().updateDocument(composed.draft,
                                                 image: composed.image,
                                                 pointSize: composed.pointSize,
                                                 for: entryID)
        guard updated != nil else {
            showAlert(title: L10n.t("保存失败", "Save failed"),
                      message: L10n.t("无法更新这条历史截图（条目可能已被删除，或磁盘写入失败）。",
                                      "Could not update this saved screenshot (the item may have been deleted, or the disk write failed)."))
            return false
        }
        documentEditLogger.info("历史截图已更新: \(composed.image.width, privacy: .public)×\(composed.image.height, privacy: .public)（标注 \(composed.draft.annotations.count) 个）")
        return true
    }

    // MARK: - 确认动作

    private func handleConfirm(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                               watermark: Watermark?) {
        guard let editor else { return }
        let preferences = OutputPreferencesStore.load()
        if preferences.confirmAction == .save {
            handleSave(selection: selection, annotations: annotations, transform: transform, watermark: watermark)
            return
        }
        guard let composed = compose(editor: editor, selection: selection,
                                     annotations: annotations, transform: transform, watermark: watermark),
              saveComposed(composed, entryID: editor.entryID) else { return }
        let entryID = editor.entryID
        switch preferences.confirmAction {
        case .copy:
            Task { @MainActor [weak self] in
                await self?.performCopyOutput(composed, preferences: preferences, entryID: entryID)
                self?.closeEditor()
            }
        case .pin:
            performPinOutput(composed, preferences: preferences, entryID: entryID)
            closeEditor()
        case .saveToDirectory:
            if performSaveToDirectoryOutput(composed, preferences: preferences, entryID: entryID) {
                closeEditor()
            }
        case .save:
            break   // 上面已提前走 handleSave
        }
    }

    private func handleCopy(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                            watermark: Watermark?) {
        guard let editor,
              let composed = compose(editor: editor, selection: selection,
                                     annotations: annotations, transform: transform, watermark: watermark),
              saveComposed(composed, entryID: editor.entryID) else { return }
        let preferences = OutputPreferencesStore.load()
        Task { @MainActor [weak self] in
            await self?.performCopyOutput(composed, preferences: preferences, entryID: editor.entryID)
            self?.closeEditor()
        }
    }

    private func handlePin(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                           watermark: Watermark?) {
        guard let editor,
              let composed = compose(editor: editor, selection: selection,
                                     annotations: annotations, transform: transform, watermark: watermark),
              saveComposed(composed, entryID: editor.entryID) else { return }
        let preferences = OutputPreferencesStore.load()
        performPinOutput(composed, preferences: preferences, entryID: editor.entryID)
        closeEditor()
    }

    /// 工具栏保存：选位置写出；取消则留在编辑器继续改（不更新暂存）
    private func handleSave(selection: CGRect, annotations: [Annotation], transform: OutputTransform,
                            watermark: Watermark?) {
        guard let editor,
              let composed = compose(editor: editor, selection: selection,
                                     annotations: annotations, transform: transform, watermark: watermark) else { return }
        let preferences = OutputPreferencesStore.load()
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.saveName(preferences: preferences, context: naming)
        panel.allowedContentTypes = [preferences.imageFormat.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        do {
            let output = ExportDecorator.decorate(composed.image, preferences: preferences)
            try ScreenshotOutput.write(output, to: url,
                                       format: preferences.imageFormat,
                                       quality: preferences.imageQuality)
        } catch {
            showAlert(title: L10n.t("保存失败", "Save failed"),
                      message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        guard saveComposed(composed, entryID: editor.entryID) else { return }
        notify(image: composed.image, action: .save, savedURL: url, editEntryID: editor.entryID)
        closeEditor()
    }

    // MARK: - 输出动作（与截图确认动作同语义）

    private func performCopyOutput(_ composed: Composed, preferences: OutputPreferences,
                                   entryID: String) async {
        do {
            _ = try await ScreenshotOutput.copyToPasteboardAsync(composed.image)
        } catch {
            showAlert(title: L10n.t("复制失败", "Copy failed"),
                      message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        let autoSaved = autoSave(image: composed.image, preferences: preferences)
        notify(image: composed.image, action: .copy, autoSavedURL: autoSaved, editEntryID: entryID)
    }

    private func performPinOutput(_ composed: Composed, preferences: OutputPreferences, entryID: String) {
        PinManager.shared.pin(image: composed.image, pointSize: composed.pointSize, near: nil)
        let autoSaved = autoSave(image: composed.image, preferences: preferences)
        notify(image: composed.image, action: .pin, autoSavedURL: autoSaved, editEntryID: entryID)
    }

    private func performSaveToDirectoryOutput(_ composed: Composed, preferences: OutputPreferences,
                                             entryID: String) -> Bool {
        let current = refreshedPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        do {
            let output = ExportDecorator.decorate(composed.image, preferences: current)
            let url = try ScreenshotOutput.autoSave(output, in: directory,
                                                    format: current.imageFormat,
                                                    quality: current.imageQuality,
                                                    template: current.fileNameTemplate,
                                                    context: naming)
            notify(image: composed.image, action: .saveToDirectory, savedURL: url, editEntryID: entryID)
            return true
        } catch {
            showAlert(title: L10n.t("保存失败", "Save failed"),
                      message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }

    private func autoSave(image: CGImage, preferences: OutputPreferences) -> URL? {
        guard preferences.autoSaveEnabled else { return nil }
        let current = refreshedPreferences(preferences)
        let directory = OutputPreferencesStore.resolvedAutoSaveDirectory(current)
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        do {
            let output = ExportDecorator.decorate(image, preferences: current)
            return try ScreenshotOutput.autoSave(output, in: directory,
                                                 format: current.imageFormat,
                                                 quality: current.imageQuality,
                                                 template: current.fileNameTemplate,
                                                 context: naming)
        } catch {
            documentEditLogger.error("自动保存失败: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    private func refreshedPreferences(_ preferences: OutputPreferences) -> OutputPreferences {
        if let refreshed = OutputPreferencesStore.refreshedPreferencesIfBookmarkStale(preferences) {
            OutputPreferencesStore.save(refreshed)
            return refreshed
        }
        return preferences
    }

    private func notify(image: CGImage, action: ConfirmAction,
                        savedURL: URL? = nil, autoSavedURL: URL? = nil,
                        editEntryID: String? = nil) {
        let notice = OutputNotice.make(action: action,
                                       pixelWidth: image.width, pixelHeight: image.height,
                                       savedFileName: savedURL?.lastPathComponent,
                                       autoSavedFileName: autoSavedURL?.lastPathComponent)
        ThumbnailNotificationPresenter.shared.show(image: image, notice: notice,
                                                   fileURL: savedURL ?? autoSavedURL,
                                                   editEntryID: editEntryID)
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
