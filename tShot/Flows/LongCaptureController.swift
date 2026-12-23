import Cocoa
import CoreMedia
import UniformTypeIdentifiers
import os

private let longCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图模式的 AppKit 侧编排：
/// 遮罩退场、把屏幕还给原 App → 用「录屏流」(SCStream) 持续采选区画面 →
/// 采样判定（dHash 抖掉静止帧 + 模板匹配晋升基准；没中的 pending 临时帧接画布尾部可被替换）→
/// 定时 0.8s 把保留的采样图拼进画布 →
/// 选区边框 + 左侧悬浮面板实时预览 → 完成（剪贴板）/ 贴图 / 保存（NSSavePanel）/ 取消。
/// 所有退出路径都走 `finish()`：停掉采样流、关掉悬浮窗、回调 `onFinish`。
///
/// 线程分工（主线程不能卡）：
/// - 录屏流的帧回调（ScreenCaptureKitStream 的私有串行队列）：按 `sampleEveryFrames` 隔帧挑一帧，
///   丢给 workQueue（那一帧以外的帧连图像都不转，省 CPU）；
/// - `workQueue`（串行）：CMampleBuffer → PixelBuffer、采样判定（dHash / 模板匹配）、定时拼接，全在这里；
/// - 主线程：只收「画布快照」刷预览，不参与任何像素运算。
/// - `@unchecked Sendable` 是「有纪律的跨线程访问」的声明 —— 开关走 `stateLock`，
///   采样 / 拼接状态只在 `workQueue` 上读写，其余（窗口 / 预览图片 / 快照）只在主线程碰。
final class LongCaptureController: @unchecked Sendable {
    private let screen: NSScreen
    /// 选区（全局屏幕坐标，点）
    private let selectionScreenRect: CGRect
    /// 进入长截图前前台的那个 App（退出遮罩后把焦点还给它，滚轮才会滚它）
    private let previousApp: NSRunningApplication?
    /// 采样 / 拼接的调参
    private let tuning: LongCaptureTuning

    /// 采样判定状态（只在 workQueue 上读写）
    private var sampler: LongCaptureSampler
    /// 定时拼接状态（只在 workQueue 上读写）
    private var assembler: LongCaptureAssembler
    /// 录屏采样流（ScreenCaptureKit SCStream）
    private let stream = ScreenCaptureKitStream()
    /// 采样帧计数（只在录屏流的回调队列上读写）
    private var streamFrameCount = 0
    /// 把 CVPixelBuffer 转 CGImage 用（只在 workQueue 上用）
    private let ciContext = CIContext()
    private var overlayWindow: NSWindow?
    private var previewPanel: LongCapturePreviewPanel?
    /// 自家浮窗（选区边框遮罩 + 左侧预览面板）的窗口号：直接取 `NSWindow.windowNumber`，
    /// 不依赖有同步延迟的 CGWindowList；采集时作为显式排除列表传给录屏流。
    private var overlayWindowNumbers: Set<CGWindowID> = []
    /// 画布版本号：每拼进一帧 +1，用来避免同一张画布反复生成 CGImage
    private var canvasVersion = 0
    /// 最近一次画布快照（主线程读，刷新预览用）
    private var snapshot = CanvasSnapshot()
    /// 预览用 CGImage 缓存（版本号没变就不重新生成）
    private var previewImage: (version: Int, image: CGImage)?
    private var captureErrorText: String?

    /// 采样 / 窗口事件（主线程）之间共享的开关
    private let stateLock = NSLock()
    private var pausedFlag = false
    private var finishedFlag = false
    /// 采样判定 + 拼接的串行工作队列
    private let workQueue = DispatchQueue(label: "tShot.longcapture.work", qos: .userInitiated)

    /// 结束（完成 / 保存成功 / 取消）后回调，让上层清掉引用
    var onFinish: (() -> Void)?

    /// 画布快照：工作队列产出、主线程消费（值类型，跨线程安全）
    private struct CanvasSnapshot {
        var canvas: PixelBuffer?
        var direction: ScrollDirection?
        var isAtLimit = false
        var consecutiveFailures = 0
        var version = 0
    }

    private var isPaused: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return pausedFlag }
        set { stateLock.lock(); pausedFlag = newValue; stateLock.unlock() }
    }

    private var isFinished: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return finishedFlag }
        set { stateLock.lock(); finishedFlag = newValue; stateLock.unlock() }
    }

    init(screen: NSScreen, selectionScreenRect: CGRect,
         previousApp: NSRunningApplication?, tuning: LongCaptureTuning = LongCaptureTuning()) {
        self.screen = screen
        self.selectionScreenRect = selectionScreenRect
        self.previousApp = previousApp
        self.tuning = tuning
        self.sampler = LongCaptureSampler(tuning: tuning)
        self.assembler = LongCaptureAssembler(tuning: tuning)
    }

    func start() {
        presentOverlays()
        restorePreviousApp()
        startMonitoring()
    }

    // MARK: - 悬浮层（选区边框 + 左侧预览面板）

    private func presentOverlays() {
        // 1. 选区边框 + 选区外压暗：整窗不接收任何鼠标/滚轮事件（全部穿透给底下的 App）
        let localRect = CGRect(
            x: selectionScreenRect.minX - screen.frame.minX,
            y: selectionScreenRect.minY - screen.frame.minY,
            width: selectionScreenRect.width,
            height: selectionScreenRect.height
        )
        let borderView = LongCaptureBorderView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            selectionRect: localRect
        )
        let overlay = LongCaptureOverlayWindow(screen: screen, contentView: borderView)
        overlay.orderFrontRegardless()
        overlay.displayIfNeeded()
        overlayWindow = overlay

        // 2. 左侧预览面板（非激活面板，点按钮不抢焦点）
        let panelFrame = LongCapturePreviewLayout.panelFrame(
            selectionScreen: selectionScreenRect,
            screen: screen.frame
        )
        let previewView = LongCapturePreviewView(frame: CGRect(origin: .zero, size: panelFrame.size))
        previewView.onFinish = { [weak self] in self?.complete() }
        previewView.onPin = { [weak self] in self?.pinToScreen() }
        previewView.onSave = { [weak self] in self?.promptSave() }
        previewView.onCancel = { [weak self] in self?.cancel() }
        let panel = LongCapturePreviewPanel(frame: panelFrame, view: previewView)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        previewPanel = panel
        refreshPreview()

        // 记录浮窗的可靠窗口号：之后建 SCStream 时显式排除，不靠 bundleID 猜测 / 等 CGWindowList 同步
        var numbers = Set<CGWindowID>()
        for number in [overlay.windowNumber, panel.windowNumber] where number > 0 {
            numbers.insert(CGWindowID(number))
        }
        overlayWindowNumbers = numbers
    }

    /// 把焦点还给进入截图前的前台 App：滚动事件才会作用到它。
    /// macOS 14+ 用 yieldActivation 主动让出激活（旧的 activateIgnoringOtherApps 已失效）
    private func restorePreviousApp() {
        guard let previousApp,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !previousApp.isActive else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: previousApp)
        } else {
            previousApp.activate(options: [])
        }
    }

    // MARK: - 画面监测（录屏流采样 + 定时拼接）

    /// 等自家浮窗真正上屏（CGWindowList 能看到）后再启动采集。
    /// CGWindowList / 窗口服务器同步有几十毫秒延迟：必须等遮罩和预览面板都已登记，
    /// 才能保证 SCStream 的排除过滤器和首帧基准是在「同一套遮罩」状态下建立的，
    /// 不会出现首帧不带边、后续帧带边的状态差异。
    private func waitUntilOverlaysOnScreen(_ ids: Set<CGWindowID>, timeout: TimeInterval = 1.0) async -> Bool {
        guard !ids.isEmpty else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled {
            if ids.isSubset(of: OwnWindowListing.onScreenWindowIDs()) { return true }
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return false
    }

    private func startMonitoring() {
        guard let displayID = screen.displayID else {
            reportCaptureError(L10n.t("找不到这块屏幕的显示器", "Display not found"))
            return
        }
        let region = RecordingRegion(displayID: displayID,
                                     selection: selectionScreenRect,
                                     screenFrame: screen.frame,
                                     scale: screen.backingScaleFactor)
        var options = RecordingOptions()
        options.frameRate = tuning.streamFrameRate
        options.showsCursor = false
        options.capturesSystemAudio = false
        options.capturesMicrophone = false
        options.quality = .ultra
        let overlayIDs = overlayWindowNumbers

        Task { [weak self] in
            guard let self else { return }
            let ready = await self.waitUntilOverlaysOnScreen(overlayIDs)
            if self.isFinished { return }
            if !ready {
                longCaptureLogger.info("长图启动：等待浮窗上屏超时（ids=\(overlayIDs.count)），继续用显式窗口号排除")
            }
            do {
                // 整个长截图只建这一条 SCStream（同一份配置），首帧基准和后续帧都来自这条流；
                // 启动前确保遮罩/预览浮窗已上屏并把它们的窗口号显式排除
                try await self.stream.start(region: region, options: options,
                                            excludingWindowNumbers: overlayIDs,
                                            onFrame: { [weak self] sampleBuffer in
                                                self?.handleStreamFrame(sampleBuffer)
                                            },
                                            onAudio: { _ in })
            } catch {
                let message = L10n.t("录屏采样启动失败：\(error.localizedDescription)",
                                     "Screen sampling failed: \(error.localizedDescription)")
                DispatchQueue.main.async { self.reportCaptureError(message) }
                return
            }
            self.scheduleStitchTick()
        }
    }

    /// 录屏流每来一帧（在 ScreenCaptureKitStream 的私有串行队列上）：
    /// 按 `sampleEveryFrames` 隔帧取一帧送去分析；其它帧连图像都不转
    private func handleStreamFrame(_ sampleBuffer: CMSampleBuffer) {
        guard !isPaused, !isFinished else { return }
        streamFrameCount += 1
        let every = max(1, tuning.sampleEveryFrames)
        guard streamFrameCount % every == 0 else { return }
        workQueue.async { [weak self] in
            self?.processSampledFrame(sampleBuffer)
        }
    }

    /// 工作队列上：CMSampleBuffer → PixelBuffer → 采样判定（dHash / 模板匹配晋升基准）
    private func processSampledFrame(_ sampleBuffer: CMSampleBuffer) {
        guard !isPaused, !isFinished else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent),
              let buffer = PixelBuffer(cgImage: cgImage) else { return }

        switch sampler.analyze(buffer) {
        case .baseline:
            longCaptureLogger.info("长图采样：第一帧基准")
        case .promoted(let shiftY):
            longCaptureLogger.info("长图采样：晋升新基准 shiftY=\(shiftY) samples=\(self.sampler.samples.count)")
        case .unchanged, .rejected, .skipped:
            break
        }
    }

    /// 定时拼接：每 `stitchInterval` 秒（默认 0.8s）读一次「被保留下来的采样图」和 pending 临时帧，
    /// 只把新晋升的样本接进画布（模板匹配坐标有缓存，同一样本对不重复匹配；没变化就不动；
    /// pending 临时帧会替换旧 pending / 被晋升帧替换）
    private func scheduleStitchTick() {
        workQueue.asyncAfter(deadline: .now() + max(0.05, tuning.stitchInterval)) { [weak self] in
            guard let self, !self.isFinished else { return }
            self.stitchTick()
            self.scheduleStitchTick()
        }
    }

    private func stitchTick() {
        guard !isPaused, !isFinished else { return }
        switch assembler.tick(samples: sampler.samples,
                              shifts: sampler.sampleShifts,
                              pending: sampler.pendingSample,
                              pendingHash: sampler.pendingHash) {
        case .unchanged:
            break
        case .started:
            publishSnapshot()
        case .replaced:
            longCaptureLogger.info("长图拼接：pending 临时帧更新，画布高 \(self.assembler.canvas?.height ?? 0)")
            publishSnapshot()
        case .appended(let lines):
            longCaptureLogger.info("长图拼接：+\(lines) 行，画布高 \(self.assembler.canvas?.height ?? 0)")
            publishSnapshot()
        case .limitReached:
            publishSnapshot()
        }
    }

    /// 工作队列上：把当前画布状态打成快照丢到主线程刷新预览
    private func publishSnapshot() {
        canvasVersion += 1
        let snapshot = CanvasSnapshot(canvas: assembler.canvas,
                                      direction: assembler.canvas == nil ? nil : .down,
                                      isAtLimit: assembler.hitLimit,
                                      consecutiveFailures: 0,
                                      version: canvasVersion)
        DispatchQueue.main.async { [weak self] in
            self?.applySnapshot(snapshot)
        }
    }

    /// 主线程：更新快照、清掉上一次的错误、刷新预览
    private func applySnapshot(_ newSnapshot: CanvasSnapshot) {
        guard !isFinished else { return }
        if captureErrorText != nil { captureErrorText = nil }
        snapshot = newSnapshot
        refreshPreview()
    }

    private func reportCaptureError(_ message: String) {
        captureErrorText = message
        refreshPreview()
    }

    /// 把会话状态同步到左侧预览面板（调用方负责在主线程调）
    private func refreshPreview() {
        guard let view = previewPanel?.contentView as? LongCapturePreviewView else { return }
        let canvas = snapshot.canvas
        let image = previewCGImage(for: canvas)

        let status: String
        if let canvas {
            status = L10n.t("已拼接 \(canvas.width) × \(canvas.height) px", "Stitched \(canvas.width) × \(canvas.height) px")
        } else {
            status = L10n.t("等待画面…", "Waiting for frames…")
        }

        let warning: String?
        if let captureErrorText {
            warning = captureErrorText
        } else if snapshot.isAtLimit {
            warning = L10n.t("已达最大长度上限，可以完成或保存了", "Reached the maximum length — you can finish or save now")
        } else if snapshot.consecutiveFailures >= 2 {
            warning = L10n.t("这一下没拼上：滚慢一点试试", "This step didn't stitch — try scrolling a bit slower")
        } else {
            warning = nil
        }

        view.state = LongCapturePreviewView.State(
            canvas: image,
            direction: snapshot.direction,
            statusText: status,
            warningText: warning,
            canFinish: canvas != nil
        )
    }

    /// 预览用的 CGImage：画布没变（版本号相同）就复用上一张，不重复拷几 MB 像素
    private func previewCGImage(for canvas: PixelBuffer?) -> CGImage? {
        guard let canvas else { return nil }
        if let previewImage, previewImage.version == snapshot.version { return previewImage.image }
        guard let image = canvas.makeCGImage() else { return nil }
        previewImage = (snapshot.version, image)
        return image
    }

    /// 当前画布图片（导出用）：从工作队列取一份最新快照，避免和抓帧线程抢会话状态
    private func currentCanvasImage() -> CGImage? {
        let buffer = workQueue.sync { assembler.canvas }
        guard let buffer else { return nil }
        return buffer.makeCGImage()
    }


    // MARK: - 出口（和普通截图同一套口径：剪贴板 / NSSavePanel / 取消）

    /// 「完成」：长图写剪贴板（PNG + TIFF），同普通截图的 ✓ / 回车
    private func complete() {
        guard let image = currentCanvasImage() else { return }
        finish()
        do {
            try ScreenshotOutput.copyToPasteboard(image)
            longCaptureLogger.info("长图已复制到剪贴板: \(image.width)×\(image.height)")
            addToShelf(image: image)
        } catch {
            showError(error)
        }
    }

    /// 「贴图」：把当前长图贴到屏幕上（原地贴出，按屏幕缩放比换算点尺寸），然后结束长截图模式
    private func pinToScreen() {
        guard let image = currentCanvasImage() else { return }
        finish()
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        PinManager.shared.pin(image: image, pointSize: pointSize)
        longCaptureLogger.info("长图已贴图: \(image.width)×\(image.height)")
    }

    /// 「保存…」：同普通截图的保存（NSSavePanel → PNG）；取消则恢复预览、继续拼接
    private func promptSave() {
        guard let image = currentCanvasImage() else { return }

        isPaused = true
        overlayWindow?.orderOut(nil)
        previewPanel?.orderOut(nil)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let preferences = OutputPreferencesStore.load()
        let panel = NSSavePanel()
        panel.title = L10n.t("保存长截图", "Save Long Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(format: preferences.imageFormat)
        panel.allowedContentTypes = [preferences.imageFormat.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.write(image, to: url,
                                           format: preferences.imageFormat,
                                           quality: preferences.imageQuality)
                longCaptureLogger.info("长图已保存到: \(url.path, privacy: .public)（\(image.width)×\(image.height)）")
                addToShelf(image: image)
                finish()
            } catch {
                resumeAfterSavePanel()
                showError(error)
            }
        } else {
            resumeAfterSavePanel()
        }
    }

    /// 长图完成 / 保存成功 → 存入截图暂存（点尺寸按屏幕缩放比换算）
    private func addToShelf(image: CGImage) {
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        _ = ShelfStore().add(image: image, pointSize: pointSize)
    }

    private func resumeAfterSavePanel() {
        guard !isFinished else { return }
        overlayWindow?.orderFrontRegardless()
        previewPanel?.orderFrontRegardless()
        overlayWindow?.displayIfNeeded()
        previewPanel?.displayIfNeeded()
        restorePreviousApp()
        refreshPreview()
        // 保存面板关闭后同样等浮窗重新上屏再恢复采样，避免恢复瞬间的帧和暂停前状态不一致
        let ids = overlayWindowNumbers
        Task { [weak self] in
            guard let self else { return }
            _ = await self.waitUntilOverlaysOnScreen(ids)
            guard !self.isFinished else { return }
            self.isPaused = false
        }
    }

    private func cancel() {
        finish()
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        let stream = self.stream
        Task { await stream.stop() }
        // 与截图遮罩一致：close() + 断开 contentView，立刻释放视图 / 快照引用（不等 AppKit 回收窗口）
        overlayWindow?.close()
        overlayWindow?.contentView = nil
        overlayWindow = nil
        previewPanel?.close()
        previewPanel?.contentView = nil
        previewPanel = nil
        onFinish?()
    }

    private func showError(_ error: Error) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("长截图失败", "Long screenshot failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}

// MARK: - 选区边框遮罩

/// 选区外压暗 + 选区边框 + 顶部提示；窗口整体 ignoresMouseEvents，不拦底层 App 的滚动
private final class LongCaptureBorderView: NSView {
    let selectionRect: CGRect

    init(frame: NSRect, selectionRect: CGRect) {
        self.selectionRect = selectionRect
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // 选区外压暗（偶奇规则：大矩形 + 略外扩的镂空 → 选区内部保持原亮度，抗锯齿也不进选区）
        let dim = NSBezierPath(rect: bounds)
        dim.appendRect(LongCaptureOverlayGeometry.dimHoleRect(for: selectionRect))
        dim.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.32).setFill()
        dim.fill()

        // 选区边框：整圈画在选区外（内沿与选区留 1 点间隙），绝不被长截图采样进选区画面
        NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: 1).setStroke()
        let border = NSBezierPath(rect: LongCaptureOverlayGeometry.borderPathRect(for: selectionRect))
        border.lineWidth = LongCaptureOverlayGeometry.borderLineWidth
        border.stroke()

        // 提示文字：选区上方，放不下放下面；带深色小底板，什么背景上都看得清
        let text = L10n.t("滚动页面自动拼接 · 左侧实时预览", "Scroll the page to auto-stitch · live preview on the left")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var origin = CGPoint(x: selectionRect.minX, y: selectionRect.maxY + 10)
        if origin.y + size.height > bounds.maxY - 4 {
            origin.y = selectionRect.minY - 12 - size.height
        }
        let plate = CGRect(x: origin.x - 8, y: origin.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor(calibratedWhite: 0.1, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}

/// 透明无边窗口：滚轮/点击全穿透，只负责显示边框和压暗
private final class LongCaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, contentView: NSView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        // 兜底：即使 ScreenCaptureKit 的排除窗口没生效，窗口内容也不允许被其他进程/录屏读取
        sharingType = .none
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: true)
        self.contentView = contentView
    }
}
