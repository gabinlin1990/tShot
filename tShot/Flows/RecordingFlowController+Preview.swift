import Cocoa
import UniformTypeIdentifiers
import os

/// 录后预览上下文：预览窗开着时非 nil（保存 / 丢弃都要用这份原始结果与本次固定的输出偏好）
struct PreviewContext {
    let result: RecordingResult
    let preferences: RecordingOutputPreferences
}

// 录后预览 + 默认保存行为（直接存目录 / 剪贴板 / 保存面板）
//
// 预览窗（AVPlayer / GIF 逐帧 / 裁剪条）在录屏 helper 子进程里（`RecordingPreviewWindowController`）：
// 主进程只留流程状态（`previewContext`）与保存逻辑（保存面板 / 裁剪导出 / 落盘），
// 经 `previewShow` / `previewSetTrimming` / `previewClose` 命令与 `previewSave` / `previewDiscard` 事件往返。
extension RecordingFlowController {
    /// 录制停止后的出口：按录屏默认保存行为分流
    /// - 自行选择保存路径：在 helper 里弹预览小窗（可看可丢弃），点「保存…」再弹 NSSavePanel
    /// - 直接保存到目录：按视频格式直接存到默认保存目录（重名自动 -2/-3）
    /// - 复制到剪贴板：按视频格式写入剪贴板并删掉临时文件（读文件 / 写剪贴板走异步，不占主线程）
    @MainActor
    func showPreview(_ result: RecordingResult, preferences: RecordingOutputPreferences? = nil) async {
        let preferences = preferences ?? RecordingOutputPreferencesStore.load()
        switch preferences.saveBehavior {
        case .chooseSaveLocation:
            presentPreviewWindow(result, preferences: preferences)
        case .saveToDirectory:
            saveDirectly(result, preferences: preferences)
        case .copyToClipboard:
            await copyToClipboard(result, preferences: preferences)
        }
    }

    /// 录后预览：先让你看一眼（临时文件 + 时长 / 尺寸 / 文件大小），可拖裁剪条去头去尾，
    /// 再决定「保存…」还是「丢弃」。预览窗由 helper 建，用户操作经事件回主进程。
    private func presentPreviewWindow(_ result: RecordingResult, preferences: RecordingOutputPreferences) {
        // 防御性兜底：正常路径由 isBusy 挡住重入，万一仍残留旧预览（不会出现第二个预览上下文）就保留旧片不动
        guard previewContext == nil else {
            recordingFlowLogger.error("已有录屏预览在显示，忽略新的预览请求")
            return
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: result.url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard let client = recorder ?? helper else { return }
        previewContext = PreviewContext(result: result, preferences: preferences)
        if !client.showPreview(result: result, fileSize: fileSize, format: preferences.videoFormat) {
            previewContext = nil
            reportRecordingErrorOnce(RecordingError.helperUnavailable(
                L10n.t("无法启动录屏子进程", "Could not start the recording process")))
        }
    }

    /// 预览窗点了「保存…」（helper 的 `previewSave` 事件）：
    /// - 没裁剪（区间 = 全程）→ 弹保存面板；只有真正落盘成功才收窗，取消 / 失败都保留原片与预览窗
    /// - 裁剪了 → 先按区间导出新临时文件（期间预览窗禁用按钮、显示「正在裁剪…」），
    ///   导出成功后再弹保存面板；裁剪产物成功落盘后才删原片并收窗；
    ///   取消 / 失败则删掉裁剪副本、保留原片并恢复预览可重试或丢弃
    func handlePreviewSave(_ trim: RecordingTrim) {
        guard let context = previewContext, let client = helper ?? recorder else { return }
        savePreviewedRecording(context.result, trim: trim, preferences: context.preferences, client: client)
    }

    private func savePreviewedRecording(_ result: RecordingResult, trim: RecordingTrim,
                                        preferences: RecordingOutputPreferences,
                                        client: RecordHelperClient) {
        guard !trim.isFull(duration: result.duration) else {
            if promptSave(result, preferences: preferences) {
                closePreview(client)
            }
            return
        }
        client.setPreviewTrimming(true)
        let format = preferences.videoFormat
        Task { @MainActor in
            do {
                // GIF / HEIC 导出搬到一次性 helper 子进程（`ExportHelper`），主进程不扛 ImageIO 整段缓冲
                let trimmed = try await RecordingExport.trimmed(result, trim: trim, format: format)
                if self.promptSave(trimmed, preferences: preferences) {
                    // 裁剪产物已成功落盘：这时才删掉原临时文件并收窗（不留两份）
                    self.closePreview(client)
                    try? FileManager.default.removeItem(at: result.url)
                    recordingFlowLogger.info("录屏已裁剪：\(trim.segmentCount) 段 / 共保留 \(trim.duration, format: .fixed(precision: 2))s（\(trim.rangeText(), privacy: .public)）")
                } else {
                    // 保存面板取消 / 落盘失败：裁剪副本丢弃，原片保持不动，预览恢复可重试或明确丢弃
                    try? FileManager.default.removeItem(at: trimmed.url)
                    client.setPreviewTrimming(false)
                }
            } catch {
                client.setPreviewTrimming(false)
                recordingFlowLogger.error("录屏裁剪失败：\(error.localizedDescription, privacy: .private)")
                self.showError(error)
            }
        }
    }

    /// 预览窗「丢弃」/ Esc / 红叉（helper 的 `previewDiscard` 事件；helper 已经把窗口关了）：删临时文件
    func handlePreviewDiscard() {
        guard let context = previewContext else { return }
        previewContext = nil
        try? FileManager.default.removeItem(at: context.result.url)
        recordingFlowLogger.info("录屏已丢弃")
    }

    /// 收掉预览窗（保存成功 / 流程收尾）：通知 helper 关窗，随后 helper 读到 EOF 退出（内存还给系统）
    private func closePreview(_ client: RecordHelperClient) {
        previewContext = nil
        client.closePreview()
        releaseHelperIfIdle(client)
    }

    /// 直接保存到默认保存目录（App Sandbox 下靠 security-scoped bookmark 授权读写）
    private func saveDirectly(_ result: RecordingResult, preferences: RecordingOutputPreferences) {
        var current = preferences
        if let refreshed = RecordingOutputPreferencesStore.refreshedPreferencesIfBookmarkStale(current) {
            RecordingOutputPreferencesStore.save(refreshed)
            current = refreshed
        }
        let directory = RecordingOutputPreferencesStore.resolvedDirectory(current)
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        do {
            let saved = try RecordingOutput.save(result.url, to: directory, format: current.videoFormat)
            recordingFlowLogger.info("录屏已保存到默认目录：\(saved.path, privacy: .private)")
            RecordingOutputToastPresenter.shared.show(
                title: L10n.t("录屏已保存", "Recording saved"),
                detail: saved.lastPathComponent,
                fileURL: saved
            )
        } catch {
            // 保存失败不删临时成品：磁盘满 / bookmark 失效 / 外置卷拔出时这份可能是唯一一份录像，
            // 删掉就彻底没了；留在临时目录里还有机会人工找回（路径见日志）
            recordingFlowLogger.error("录屏保存到默认目录失败，临时文件保留在：\(result.url.path, privacy: .private)")
            showError(error)
        }
    }

    /// 复制到剪贴板（完成后删掉临时文件）
    /// 读文件（内存映射）/ 写剪贴板走异步：`stopRecording` 的收尾 Task 在 await 期间保持 `isFinishing`，
    /// 顺序与旧同步版一致（复制成功 → 删临时文件 → 轻提示；失败保留临时文件 + 报错）
    @MainActor
    private func copyToClipboard(_ result: RecordingResult, preferences: RecordingOutputPreferences) async {
        do {
            try await RecordingOutput.copyToPasteboardAsync(result.url, format: preferences.videoFormat)
            try? FileManager.default.removeItem(at: result.url)
            recordingFlowLogger.info("录屏已复制到剪贴板：\(result.url.lastPathComponent, privacy: .public)")
            RecordingOutputToastPresenter.shared.show(
                title: L10n.t("录屏已复制到剪贴板", "Recording copied to clipboard"),
                detail: L10n.t("%@ · 可直接粘贴", "%@ · ready to paste", String(describing: (preferences.videoFormat.displayName))),
                fileURL: nil
            )
        } catch {
            // 复制失败（读盘出错 / 内存不够）同样不删临时成品，录像还能从临时目录找回
            recordingFlowLogger.error("录屏复制到剪贴板失败，临时文件保留在：\(result.url.path, privacy: .private)")
            showError(error)
        }
    }

    /// 录完弹系统保存面板：把临时文件移到用户选的位置。
    /// - Returns: true = 已成功落盘；false = 面板取消 / 落盘失败（临时文件保留、调用方保持预览窗可重试）
    /// 只有预览窗的「丢弃」按钮才删临时录像；保存面板取消 / Esc / 失败一律不删。
    @discardableResult
    func promptSave(_ result: RecordingResult, preferences: RecordingOutputPreferences) -> Bool {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存录屏", "Save Recording")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = RecordingGeometry.defaultOutputFileName(format: preferences.videoFormat)
        panel.allowedContentTypes = [preferences.videoFormat.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = RecordingOutputPreferencesStore.resolvedDirectory(preferences)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                // 覆盖用户选中的已有文件：先把旧文件备份到容器临时目录，再直接覆写目标 URL 本身
                // （不在目标同目录建临时文件，沙盒单文件授权下才可写）；写失败会还原旧文件，不先删目标
                try RecordingOutput.install(result.url, at: url)
                recordingFlowLogger.info("录屏已保存：\(url.path, privacy: .private)")
                return true
            } catch {
                // 落盘失败不删临时成品：这份录像可能是唯一一份，留在临时目录里还能人工找回 / 重试
                recordingFlowLogger.error("录屏保存失败，临时文件保留在：\(result.url.path, privacy: .private)")
                showError(error)
                return false
            }
        } else {
            // 保存面板取消 / Esc：保留临时文件与预览窗，用户仍可再保存或明确点「丢弃」
            recordingFlowLogger.info("取消保存面板，临时文件保留在：\(result.url.path, privacy: .private)")
            return false
        }
    }
}


// MARK: - 轻量提示条（直接保存 / 复制到剪贴板后的非阻塞反馈）

/// 录屏直存目录 / 复制到剪贴板后的右上角轻提示：不抢焦点、2.5s 自动消失；
/// 有文件时点一下在 Finder 中显示（风格同截图缩略通知，只是不带缩略图）。
private final class RecordingOutputToastPresenter {
    static let shared = RecordingOutputToastPresenter()

    private var current: RecordingOutputToastController?

    private init() {}

    func show(title: String, detail: String, fileURL: URL?) {
        current?.dismiss()
        let size = CGSize(width: 272, height: 56)
        let visible = Self.currentVisibleFrame()
        let frame = ThumbnailNotificationLayout.frame(index: 0, visibleFrame: visible, size: size)
        let controller = RecordingOutputToastController(frame: frame, title: title, detail: detail, fileURL: fileURL)
        controller.onDismiss = { [weak self, weak controller] in
            guard let self, let controller, self.current === controller else { return }
            self.current = nil
        }
        current = controller
        controller.present()
    }

    private static func currentVisibleFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

private final class RecordingOutputToastController: NSWindowController {
    var onDismiss: (() -> Void)?

    private let fileURL: URL?
    private let toastView: RecordingOutputToastView
    private var dismissWorkItem: DispatchWorkItem?
    private var isDismissed = false

    init(frame: CGRect, title: String, detail: String, fileURL: URL?) {
        self.fileURL = fileURL
        self.toastView = RecordingOutputToastView(frame: CGRect(origin: .zero, size: frame.size))
        super.init(window: RecordingOutputToastPanel(contentRect: frame))
        toastView.title = title
        toastView.detail = detail
        toastView.opensFile = fileURL != nil
        toastView.onClick = { [weak self] in self?.handleClick() }
        window?.contentView = toastView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        guard let window else { return }
        window.orderFrontRegardless()
        PanelStyle.fadeIn(window)
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func handleClick() {
        if let fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
        dismiss()
    }

    func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        guard let window, window.isVisible else {
            finish()
            return
        }
        PanelStyle.fadeOut(window) { [weak self] in
            self?.window?.orderOut(nil)
            self?.finish()
        }
    }

    private func finish() {
        let handler = onDismiss
        onDismiss = nil
        window?.close()
        handler?()
    }
}

private final class RecordingOutputToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        FloatingPanel.configure(self, level: .statusBar, ignoresCycle: true, floatingPanel: true)
    }
}

private final class RecordingOutputToastView: NSView {
    var title = "" {
        didSet {
            needsDisplay = true
            refreshAccessibility()
        }
    }
    var detail = "" {
        didSet {
            needsDisplay = true
            refreshAccessibility()
        }
    }
    var opensFile = false {
        didSet { refreshAccessibility() }
    }
    var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("recording.outputToast")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refreshAccessibility() {
        setAccessibilityLabel(AccessibilityLabels.recordingOutputToast(title: title, detail: detail))
        setAccessibilityHelp(AccessibilityLabels.recordingOutputToastHelp(opensFile: opensFile))
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = PanelStyle.currentPalette
        PanelStyle.fillPanel(in: bounds, palette: palette)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: palette.textPrimary,
            .paragraphStyle: paragraph
        ]
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: palette.textSecondary,
            .paragraphStyle: paragraph
        ]
        let textWidth = max(bounds.width - 24, 0)
        (title as NSString).draw(in: CGRect(x: 12, y: bounds.maxY - 12 - 18, width: textWidth, height: 18),
                                 withAttributes: titleAttributes)
        (detail as NSString).draw(in: CGRect(x: 12, y: 10, width: textWidth, height: 16),
                                  withAttributes: detailAttributes)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
