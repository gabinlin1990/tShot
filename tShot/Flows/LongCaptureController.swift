import Cocoa
import CoreGraphics
import UniformTypeIdentifiers
import os

private let longCaptureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCapture")

/// 长截图模式的 AppKit 侧编排（主进程）：
/// 遮罩退场、把屏幕还给原 App → 选区边框 + 左侧悬浮面板 + 滚轮方向提示 → 通过 `LongCaptureHelperClient`
/// 让长截图 helper 子进程做抓帧 / 配准 / 拼接（`LongCaptureEngine`）；helper 只回小字段 + 预览缩略图文件，
/// 主进程刷新预览；完成（剪贴板）/ 贴图 / 保存（NSSavePanel）/ 取消。
///
/// 为什么搬去 helper：长截图打开时 SCStream 帧环（`CVPixelBuffer`）、mmap 帧缓冲、`CanvasBuffer` 画布、
/// 重配准中间缓冲全在主进程里（打开峰值 +~85MB、取消后仍留 +~24MB）；抓帧 / 配准 / 画布挪进子进程后，
/// 会话结束 helper 退出即全部归还系统，主进程只剩遮罩 / 面板和导出时的成品图。
///
/// 协议（`LongCaptureHelperMessage` / `LongCaptureHelperWire`，JSON Lines）：
/// - 主进程 → helper：`start`（屏幕 / 选区 / 自家窗口号 / 预览尺寸 / StitchConfig / 私有工作目录）、
///   `hintDirection`、`pause` / `resume`、`export`（把画布导出 PNG 到工作目录）、`stop`；
/// - helper → 主进程：`canvas`（版本号 / 画布尺寸 / 方向 / 失败计数 / 上限 / 对齐风险 / 抓帧错误 +
///   预览缩略图文件路径）、`fatal`、`exported` / `exportFailed`。
/// 最终成品怎么传：helper 用 `ScreenshotOutput.write` 把整幅画布编码成 PNG 写到主进程给的私有工作目录路径，
/// 主进程只带回文件里的一份（`CGImageSource` + `shouldCache: false` 懒解码）——长图可能几十 MB，
/// 不走 JSON / 管道、也不在 IPC 里传整帧；预览只是面板视口大小的缩略图（~1MB RGBA 双槽文件）。
/// 所有退出路径都走 `finish()`：停滚轮监测、关浮窗、通知 helper 停止并关 stdin（它读 EOF 自己退）、
/// 删工作目录、回调 `onFinish`。helper 意外退出 → `onExit` 收尾 + 弹明确错误。
final class LongCaptureController: @unchecked Sendable {
    private let screen: NSScreen
    /// 选区（全局屏幕坐标，点）
    private let selectionScreenRect: CGRect
    /// 进入长截图前前台的那个 App（退出遮罩后把焦点还给它，滚轮才会滚它）
    private let previousApp: NSRunningApplication?
    private let config: StitchConfig

    private var overlayWindow: NSWindow?
    private var previewPanel: LongCapturePreviewPanel?
    /// 自家浮窗（选区边框遮罩 + 左侧预览面板）的窗口号：直接取 `NSWindow.windowNumber`，
    /// 不依赖有同步延迟的 CGWindowList；传给 helper 作为显式排除列表。
    private var overlayWindowNumbers: Set<CGWindowID> = []
    /// 选区内滚轮监听的 token；结束 / 取消时关掉
    private var scrollWheelMonitor: ScrollWheelDirectionMonitor?
    /// 会话期间的 Esc 取消监听（本地 + 全局旁听 / 会话级热键兜底）；结束 / 取消 / 保存面板暂停时关掉
    private var escapeMonitor: LongCaptureEscapeMonitor?
    /// 选区内滚轮事件判出来的方向提示：会话还没锁定方向时面板先显示它
    private var scrollDirectionHint: ScrollDirection?
    /// 最近一次 helper 快照（预览缩略图 + 状态字段，主线程读写）
    private var snapshot = LongCaptureEngine.Snapshot()
    /// 正在导出画布（完成 / 贴图 / 保存面板）：只在主线程读写，挡住导出期间的重复触发
    private var isExporting = false
    /// 保存面板打开期间暂停（挡住滚轮提示 / 重复触发）
    private var isPaused = false
    /// 模态错误弹窗（NSAlert）正在显示：期间暂挂 Esc 监听（别把弹窗的 Esc 抢成取消会话）
    private var isAlertPresented = false
    /// 会话是否已收尾（幂等）
    private var isFinished = false
    /// 主进程侧 helper 生命周期判定（区分正常收尾 / 意外退出）
    private var helperLifecycle = LongCaptureHelperLifecycle()
    private var helperClient: LongCaptureHelperClient?
    /// 私有工作目录（0700）：预览缩略图与导出成品都写在这里，结束时整个删掉
    private var helperWorkDirectory: URL?
    /// 导出文件序号（每次导出一个唯一路径）
    private var exportSequence = 0
    /// 预览缩略图输出尺寸：面板视口宽 × 屏幕缩放（像素）与视口高宽比（在 init 主线程先算好）
    private let previewPixelWidth: Int
    private let previewViewportAspect: CGFloat
    /// 命名上下文（`{app}` / `{title}` / `{seq}`）：进长截图那一刻的，保存面板用（`{seq}` 保留原值，不重复计数）
    private let naming: FileNameContext

    /// 结束（完成 / 保存成功 / 取消）后回调，让上层清掉引用
    var onFinish: (() -> Void)?

    init(screen: NSScreen, selectionScreenRect: CGRect,
         previousApp: NSRunningApplication?,
         naming: FileNameContext = .empty,
         config: StitchConfig = .default) {
        self.screen = screen
        self.selectionScreenRect = selectionScreenRect
        self.previousApp = previousApp
        self.naming = naming
        self.config = config
        let previewRect = LongCapturePreviewLayout.rects(
            in: CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize)
        ).preview
        let backingScale = max(1, screen.backingScaleFactor)
        self.previewPixelWidth = max(1, Int((previewRect.width * backingScale).rounded()))
        self.previewViewportAspect = previewRect.width > 0 ? previewRect.height / previewRect.width : 1
    }

    func start() {
        presentOverlays()
        startScrollWheelMonitoring()
        startEscapeMonitoring()
        restorePreviousApp()
        startHelper()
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

        // 记录浮窗可靠窗口号：之后建 SCContentFilter 时显式排除，不靠 bundleID 猜测 / 等 CGWindowList 同步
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
        guard NSApp.isActive else {
            previousApp.activate(options: [])
            return
        }
        // macOS 14+：`yieldActivation(to:)` 只是「允许对方激活」，**不会**真的把前台切过去
        // （文档原文：Calling this method will not deactivate the current app, nor will it activate
        // the other app）。只让出许可不请对方激活的话，tShot 仍是前台 App，焦点没真正还给底层 App。
        // 所以先让出许可，再请对方主动激活（`activate(from:options:)` 是新 API；失败退回老的 activate）。
        NSApp.yieldActivation(to: previousApp)
        if !previousApp.activate(from: NSRunningApplication.current, options: []) {
            previousApp.activate(options: [])
        }
    }

    // MARK: - 长截图 helper 子进程

    /// 建私有工作目录 → 拉起 helper → 等浮窗真正上屏后下发 `start`（抓帧 / 配准 / 画布都在 helper 里）
    private func startHelper() {
        guard let displayID = screen.displayID else {
            finish()
            showError(LongCaptureControllerError.helperUnavailable)
            return
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-longcapture-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            longCaptureLogger.error("创建长截图工作目录失败: \(error.localizedDescription, privacy: .public)")
            finish()
            showError(LongCaptureControllerError.helperUnavailable)
            return
        }
        helperWorkDirectory = directory

        let client = LongCaptureHelperClient()
        client.onEvent = { [weak self] message in self?.handleHelperEvent(message) }
        client.onExit = { [weak self] in self?.handleHelperExit() }
        helperClient = client
        client.run()

        let includingOwnWindowNumbers = PinManager.shared.windowNumbers
        let excludingOwnWindowNumbers = Array(overlayWindowNumbers)
        let overlayIDs = overlayWindowNumbers
        let selection = selectionScreenRect
        let previewWidth = previewPixelWidth
        let previewAspect = Double(previewViewportAspect)
        let streamEnabled = LongCaptureStreamFeature.isEnabled()
        let stitchConfig = config
        // 等自家浮窗真正上屏（CGWindowList 能看到）后再让 helper 抓第一帧：
        // 必须等遮罩和预览面板都已登记，才能保证第一帧基准和后续帧是在「同一套遮罩」状态下采到的。
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.waitUntilOverlaysOnScreen(overlayIDs)
            guard !self.isFinished, let client = self.helperClient else { return }
            client.send(LongCaptureHelperMessage(
                command: .start,
                displayID: displayID,
                selectionRect: LongCaptureHelperMessage.array(from: selection),
                includingWindowNumbers: includingOwnWindowNumbers.map { Int($0) },
                excludingWindowNumbers: excludingOwnWindowNumbers.map { Int($0) },
                streamEnabled: streamEnabled,
                previewPixelWidth: previewWidth,
                previewViewportAspect: previewAspect,
                config: stitchConfig,
                workDirectory: directory.path
            ))
        }
    }

    /// 等自家浮窗真正上屏（CGWindowList 能看到）后再抓 / 恢复第一帧。
    /// CGWindowList / 窗口服务器同步有几十毫秒延迟：必须等遮罩和预览面板都已登记。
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

    private func handleHelperEvent(_ message: LongCaptureHelperMessage) {
        guard !isFinished else { return }
        switch message.event {
        case .canvas:
            applyCanvasSnapshot(message)
        case .fatal:
            let text = message.message ?? L10n.t("无法启动长截图拼接进程，请重试。",
                                                 "Could not start the long-screenshot stitching process. Please try again.")
            finish()
            showError(LongCaptureControllerError.helperFatal(text))
        default:
            break
        }
    }

    /// helper 进程意外退出（崩溃 / 被杀 / 启动失败）：还挂着的导出请求已由客户端以 nil 结束，
    /// 这里收尾（关浮窗、清工作目录）并弹明确错误；只处理一次，正常结束后的退出事件不报错。
    private func handleHelperExit() {
        guard helperLifecycle.helperDidExit(), !isFinished else { return }
        longCaptureLogger.error("长截图 helper 意外退出")
        finish()
        showError(LongCaptureControllerError.helperExited)
    }

    private func applyCanvasSnapshot(_ message: LongCaptureHelperMessage) {
        var preview: CGImage?
        if let path = message.previewPath, let width = message.previewWidth, let height = message.previewHeight {
            preview = Self.loadPreviewImage(path: path, width: width, height: height)
        }
        snapshot = LongCaptureEngine.Snapshot(
            preview: preview,
            pixelWidth: message.pixelWidth ?? 0,
            pixelHeight: message.pixelHeight ?? 0,
            direction: message.direction?.scrollDirection,
            isAtLimit: message.isAtLimit ?? false,
            consecutiveFailures: message.consecutiveFailures ?? 0,
            hasAlignmentRisk: message.hasAlignmentRisk ?? false,
            version: message.version ?? 0,
            captureError: message.captureError
        )
        refreshPreview()
    }

    /// 读 helper 写的预览缩略图（原始 RGBA8，面板视口大小的小图）：按 `Data` 映射读，
    /// 用与生成时一致的布局（DeviceRGB / premultipliedLast）造 CGImage；文件被原子替换不会撕到已读的那份。
    private static func loadPreviewImage(path: String, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, width <= Int.max / 4 else { return nil }
        let rowBytes = width * 4
        let (expected, overflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !overflow, expected > 0,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
              data.count >= expected,
              let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// 读 helper 导出的成品 PNG（懒解码：`shouldCache: false`，不把整幅解码结果缓存住）。
    /// 先把 PNG 字节读进 `Data`（映射 / 堆都行），之后删工作目录也不影响这张图继续编码 / 绘制。
    private static func loadExportedImage(at url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        return image
    }

    // MARK: - 选区内滚轮方向提示（只读滚轮、不拦滚动；不需要任何授权）

    /// 选区在 CGEvent 坐标系里的矩形（左上原点、y 向下）：滚轮监听按它判断事件是否落在选区内
    private func selectionEventRect() -> CGRect {
        let primaryHeight = primaryScreenHeight()
        return CGRect(x: selectionScreenRect.minX,
                      y: primaryHeight - selectionScreenRect.maxY,
                      width: selectionScreenRect.width,
                      height: selectionScreenRect.height)
    }

    /// 主屏高度（Cocoa 左下原点 → Quartz 左上原点的 y 翻转基准）
    private func primaryScreenHeight() -> CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? screen.frame.height
    }

    // MARK: - Esc 取消（等首帧 / 滚动拼接 / 导出 / 保存面板 / helper 卡住都要能用）

    /// 起会话级 Esc 监听（幂等）：覆盖「等首帧 / 滚动拼接 / 导出画布」全部阶段。
    /// 长截图把焦点还给原 App，浮窗收不到本地键盘事件 → 监听器按授权情况选：本地监听 +
    /// 输入监控已授权时全局旁听（不吞键）/ 未授权时会话级 Esc 热键兜底；保存面板 / 模态弹窗期间由调用方 `stop()` 暂挂。
    private func startEscapeMonitoring() {
        guard !isFinished, !isPaused, !isAlertPresented else { return }
        if let escapeMonitor {
            escapeMonitor.start()
            return
        }
        let monitor = LongCaptureEscapeMonitor(
            shouldHandle: { [weak self] in self?.escapeShouldCancel ?? false },
            onEscape: { [weak self] in self?.cancel() }
        )
        escapeMonitor = monitor
        monitor.start()
    }

    /// 当前长截图阶段（等首帧 / 捕获中 / 导出中 / 保存面板 / 已收尾）：由控制器状态映射，Escape 策略按阶段判定
    private var escapeStage: LongCaptureEscapePolicy.Stage {
        LongCaptureEscapePolicy.stage(
            hasCanvas: snapshot.preview != nil,
            isExporting: isExporting,
            isPaused: isPaused,
            isFinished: isFinished
        )
    }

    /// 一下 Esc 是否应取消整个长截图会话（导出中取消、保存面板 / 弹窗 / 已收尾不取消）
    private var escapeShouldCancel: Bool {
        guard !isAlertPresented else { return false }
        return LongCaptureEscapePolicy.action(for: escapeStage) == .cancelSession
    }

    /// 起「选区内滚轮监听」：用户在选区里一滚就给方向提示（面板立刻显示方向、helper 的会话把它排候选最前）。
    /// 只是提示：拖滚动条 / 键盘翻页没有滚轮事件，仍由帧配准识别方向；监听不可用也不影响原有流程。
    private func startScrollWheelMonitoring() {
        let monitor = ScrollWheelDirectionMonitor(
            selectionRect: selectionEventRect(),
            isActive: { [weak self] in
                guard let self else { return false }
                return !self.isPaused && !self.isFinished
            },
            onDirection: { [weak self] direction in
                self?.applyScrollDirectionHint(direction)
            }
        )
        monitor.start()
        scrollWheelMonitor = monitor
    }

    /// 选区内滚出方向了（主线程）：立刻更新面板方向，并把提示交给 helper 的会话排候选顺序。
    /// 只改提示不锁方向：真正锁方向 / 拼画布仍由 helper 里的帧配准决定（提示不准 / 收不到事件都有兜底）
    private func applyScrollDirectionHint(_ direction: ScrollDirection) {
        guard !isFinished, !isPaused else { return }
        scrollDirectionHint = direction
        helperClient?.send(LongCaptureHelperMessage(command: .hintDirection,
                                                    direction: LongCaptureHelperDirection(direction)))
        refreshPreview()
    }

    /// 把会话状态同步到左侧预览面板（调用方负责在主线程调）
    private func refreshPreview() {
        guard let view = previewPanel?.contentView as? LongCapturePreviewView else { return }

        let status: String
        if snapshot.preview != nil {
            status = L10n.t("已拼接 %@ × %@ px", "Stitched %@ × %@ px", String(describing: (snapshot.pixelWidth)), String(describing: (snapshot.pixelHeight)))
        } else {
            status = L10n.t("等待画面…", "Waiting for frames…")
        }

        let warning: String?
        if let captureError = snapshot.captureError {
            warning = captureError
        } else if snapshot.isAtLimit {
            warning = L10n.t("已达最大长度上限，可以完成或保存了", "Reached the maximum length — you can finish or save now")
        } else if snapshot.hasAlignmentRisk {
            warning = L10n.t("对齐存在风险：已保留当前画面，滚慢一点重试",
                             "Alignment risk — current canvas kept; scroll slower and retry")
        } else if snapshot.consecutiveFailures >= 2 {
            warning = L10n.t("这一下没拼上：滚慢一点试试", "This step didn't stitch — try scrolling a bit slower")
        } else {
            warning = nil
        }

        view.state = LongCapturePreviewView.State(
            canvas: snapshot.preview,
            // 会话帧配准锁定的方向优先；还没锁定时先显示滚轮事件判出来的提示方向（不再干等「检测中」）
            direction: snapshot.direction ?? scrollDirectionHint,
            statusText: status,
            warningText: warning,
            canFinish: snapshot.preview != nil
        )
    }

    // MARK: - 出口（和普通截图同一套口径：剪贴板 / NSSavePanel / 取消）

    /// 向 helper 要当前画布的成品图（helper 编码 PNG 写到工作目录 → 主进程读回懒解码）；
    /// helper 退出 / 导出失败返回 nil
    private func fetchCanvasImage() async -> CGImage? {
        guard !isFinished, let client = helperClient, let directory = helperWorkDirectory else { return nil }
        exportSequence += 1
        let url = directory.appendingPathComponent(
            LongCaptureHelperProtocol.exportFileName(requestID: exportSequence)
        )
        guard let exported = await client.requestExport(to: url) else { return nil }
        guard !isFinished else { return nil }
        return Self.loadExportedImage(at: exported)
    }

    /// 「完成」：长图写剪贴板（PNG + TIFF），同普通截图的 ✓ / 回车。
    /// 顺序：先完成异步编码并写入剪贴板，成功后才结束会话并存暂存；
    /// 编码失败时不 finish（保留浮窗 / 画布），清掉导出标记并弹错，用户可重试，不丢未保存长图。
    private func complete() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }
            do {
                let png = try await ScreenshotOutput.copyToPasteboardAsync(image)
                // 编码期间用户可能已取消：剪贴板已写入，但不再存暂存 / 触发结束回调
                guard !self.isFinished else { return }
                longCaptureLogger.info("长图已复制到剪贴板: \(image.width)×\(image.height)")
                self.finish()
                await self.addToShelf(image: image, pngData: png)
            } catch {
                self.isExporting = false
                guard !self.isFinished else { return }
                self.showError(error)
            }
        }
    }

    /// 「贴图」：把当前长图贴到屏幕上（原地贴出，按屏幕缩放比换算点尺寸），然后结束长截图模式。
    /// 顺序：先贴图、成功后再 finish；贴图失败时保留会话并提示，不丢未保存长图。
    private func pinToScreen() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }
            let scale = self.screen.backingScaleFactor > 0 ? self.screen.backingScaleFactor : 2
            let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            guard PinManager.shared.pin(image: image, pointSize: pointSize) != nil else {
                self.isExporting = false
                self.showError(LongCaptureExportError.pinFailed)
                return
            }
            self.finish()
            longCaptureLogger.info("长图已贴图: \(image.width)×\(image.height)")
        }
    }

    /// 「保存…」：同普通截图的保存（NSSavePanel → PNG）；取消则恢复预览、继续拼接
    private func promptSave() {
        guard !isFinished, !isExporting else { return }
        isExporting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let image = await self.fetchCanvasImage(), !self.isFinished else {
                self.isExporting = false
                return
            }

            self.pauseCaptureForSavePanel()
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }

            let preferences = OutputPreferencesStore.load()
            let panel = NSSavePanel()
            panel.title = L10n.t("保存长截图", "Save Long Screenshot")
            panel.prompt = L10n.t("保存", "Save")
            panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(format: preferences.imageFormat,
                                                                         template: preferences.fileNameTemplate,
                                                                         context: self.naming)
            panel.allowedContentTypes = [preferences.imageFormat.contentType]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.directoryURL = OutputPreferencesStore.resolvedAutoSaveDirectory(preferences)

            if panel.runModal() == .OK, let url = panel.url {
                do {
                    // 整图编码 / 写盘挪后台：保存面板关掉后主线程仍能响应，失败再回主线程恢复预览 / 弹错
                    try await CaptureOutputWork.writeImage(image, to: url,
                                                           format: preferences.imageFormat,
                                                           quality: preferences.imageQuality)
                    longCaptureLogger.info("长图已保存到: \(url.path, privacy: .private)（\(image.width)×\(image.height)）")
                    await self.addToShelf(image: image)
                    self.finish()
                } catch {
                    self.resumeAfterSavePanel()
                    self.showError(error)
                }
            } else {
                self.resumeAfterSavePanel()
            }
            self.isExporting = false
        }
    }

    /// 保存面板打开前暂停：撤浮窗 + 让 helper 暂停并放掉「上一帧」与预览缩略图（画布留着，取消后还得继续拼）。
    /// 同时摘掉会话级 Esc 监听（含热键兜底）：保存面板开着时 Esc 归面板自己（取消保存、回到长截图）。
    private func pauseCaptureForSavePanel() {
        isPaused = true
        escapeMonitor?.stop()
        overlayWindow?.orderOut(nil)
        previewPanel?.orderOut(nil)
        helperClient?.send(LongCaptureHelperMessage(command: .pause, clearingPreview: true))
    }

    /// 长图完成 / 保存成功 → 存入截图暂存（点尺寸按屏幕缩放比换算）；
    /// 同时挂一份无标注可编辑文档（长图本身即源图，不额外占盘），历史里可补标注 / 重新裁剪
    /// - Parameter pngData: 已经编码好的 PNG（复制到剪贴板时顺手复用，长图重编码很贵）
    @MainActor
    private func addToShelf(image: CGImage, pngData: Data? = nil) async {
        let scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 2
        let pointSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let naming = self.naming
        let pixelWidth = image.width
        let pixelHeight = image.height
        // 暂存 PNG 编码（无 pngData 时）+ 写盘 + 索引更新走后台串行队列，不阻塞主线程
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            CaptureOutputWork.shelfQueue.async {
                let store = ShelfStore()
                let saved: ShelfEntry?
                if let pngData {
                    saved = store.add(pngData: pngData, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                      pointSize: pointSize, naming: naming)
                } else {
                    saved = store.add(image: image, pointSize: pointSize, naming: naming)
                }
                guard let saved else {
                    continuation.resume()
                    return
                }
                let draft = CaptureDocumentDraft(canvasSize: pointSize,
                                                 selection: CGRect(origin: .zero, size: pointSize),
                                                 annotations: [], transform: .identity)
                _ = store.attachDocument(draft, sourceImageData: nil, sourcePixelSize: nil, to: saved.id)
                continuation.resume()
            }
        }
    }

    private func resumeAfterSavePanel() {
        guard !isFinished else { return }
        overlayWindow?.orderFrontRegardless()
        previewPanel?.orderFrontRegardless()
        overlayWindow?.displayIfNeeded()
        previewPanel?.displayIfNeeded()
        restorePreviousApp()
        refreshPreview()
        // 保存面板关闭后同样等浮窗重新上屏再恢复抓帧，避免恢复瞬间的帧和暂停前状态不一致
        let ids = overlayWindowNumbers
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.waitUntilOverlaysOnScreen(ids)
            guard !self.isFinished else { return }
            self.isPaused = false
            self.startEscapeMonitoring()   // 保存面板关掉后恢复 Esc 取消长截图
            self.helperClient?.send(LongCaptureHelperMessage(command: .resume))
        }
    }

    private func cancel() {
        finish()
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        // Esc 监听 / 热键随会话结束立刻摘掉（正常完成、取消、出错都走这里）
        escapeMonitor?.stop()
        escapeMonitor = nil
        helperLifecycle.markFinished()
        // 滚轮监听和方向提示随会话结束一起收掉
        scrollWheelMonitor?.stop()
        scrollWheelMonitor = nil
        scrollDirectionHint = nil
        // 与截图遮罩一致：close() + 断开 contentView，立刻释放视图 / 快照引用（不等 AppKit 回收窗口）
        overlayWindow?.close()
        overlayWindow?.contentView = nil
        overlayWindow = nil
        previewPanel?.close()
        previewPanel?.contentView = nil
        previewPanel = nil
        snapshot = LongCaptureEngine.Snapshot()
        // 让 helper 停会话并关 stdin（它读到 EOF 自己退出）；还没回包的导出请求在 stop() 里以 nil 结束
        if let client = helperClient {
            client.send(LongCaptureHelperMessage(command: .stop))
            client.stop()
            helperClient = nil
        }
        // 删掉私有工作目录（预览文件 + 导出 PNG）。已经读回的成品图持有自己的 PNG 字节 / 映射，删除不影响使用
        if let directory = helperWorkDirectory {
            try? FileManager.default.removeItem(at: directory)
            helperWorkDirectory = nil
        }
        let callback = onFinish
        onFinish = nil
        callback?()
    }

    private func showError(_ error: Error) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("长截图失败", "Long screenshot failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        // 弹窗是模态：期间暂挂 Esc 监听（别把弹窗自己的 Esc 抢成「取消长截图」）；弹窗关掉后仍要继续拼就恢复
        isAlertPresented = true
        escapeMonitor?.stop()
        alert.runModal()
        isAlertPresented = false
        if !isFinished, !isPaused {
            startEscapeMonitoring()
        }
    }

    /// 长截图出口错误（贴图 / helper 子进程）
    private enum LongCaptureExportError: LocalizedError {
        case pinFailed

        var errorDescription: String? {
            switch self {
            case .pinFailed:
                return L10n.t("无法把长图贴到屏幕上，请重试或改用保存。",
                              "Could not pin the long screenshot — try again or use Save.")
            }
        }
    }

    private enum LongCaptureControllerError: LocalizedError {
        /// helper 进程意外退出（崩溃 / 被杀 / 启动失败）
        case helperExited
        /// 工作目录建不了 / 拿不到屏幕号，helper 起不来
        case helperUnavailable
        /// helper 报上来的致命错误（文案由 helper 给，已本地化）
        case helperFatal(String)

        var errorDescription: String? {
            switch self {
            case .helperExited:
                return L10n.t("长截图拼接进程意外退出，请重试。",
                              "The long-screenshot stitching process exited unexpectedly. Please try again.")
            case .helperUnavailable:
                return L10n.t("无法启动长截图拼接进程，请重试。",
                              "Could not start the long-screenshot stitching process. Please try again.")
            case .helperFatal(let message):
                return message
            }
        }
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
        let text = L10n.t("滚动页面自动拼接（支持上下 / 左右）· 左侧实时预览",
                          "Scroll to auto-stitch (any direction) · live preview on the left")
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
