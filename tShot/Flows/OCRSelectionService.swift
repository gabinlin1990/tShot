import Cocoa

/// 把「选区裁剪 → OCR 识别 → 结果浮窗 / 错误文案」串起来的胶水层。
/// 只在主线程调用；不直接 import Vision（引擎藏在 `OCRService.live` 里）。
@MainActor
final class OCRSelectionService {
    /// App 里用的那一份：记住「正在识别」状态和结果浮窗的强引用
    static let shared = OCRSelectionService()

    private var isRunning = false
    /// 结果浮窗的强引用（AppKit 不会替你持有 controller，浮窗关掉才放手）
    private var panelController: OCRResultPanelController?
    /// 精确档超时降级后，还在后台跑的精确档任务（点「精确识别」时复用它；失败后清掉，下次重试重新发起）
    private var pendingAccurateTask: Task<OCRResult, Error>?
    /// 降级窗口重试精确识别要用的选区图和选项
    private var fallbackCropped: CGImage?
    private var fallbackOptions: OCROptions?

    private init() {}

    /// 识别选区内的文字：
    /// - 识别期间在选区上方显示「正在识别文字…」转圈提示（`screenRect` 是选区的全局屏幕坐标）
    /// - 识别到文字 → 收提示、弹结果浮窗（只读可复制），关窗后键盘还给原来的截图遮罩
    /// - 没识别到文字 / 出图失败 / 引擎报错 → 收提示、`onError` 拿文案（主线程回调）
    /// - 上一次还在识别中 → 这次直接忽略（避免连按 O 叠多次识别）
    /// - 精确档超过 `OCRFirstResponsePolicy.fallbackDelay` 秒还没出结果 → 先出快速档结果 +
    ///   提示 + 「精确识别」按钮；精确档任务继续在后台跑，点按钮就换成精确结果
    func recognize(fullImage: CGImage,
                   viewSize: CGSize,
                   selection: CGRect,
                   screenRect: CGRect? = nil,
                   screen: NSScreen? = nil,
                   onSuccess: (() -> Void)? = nil,
                   onError: @escaping (String) -> Void) {
        guard !isRunning else { return }
        let cropped = OCRCrop.crop(from: fullImage, viewSize: viewSize, selection: selection)
        recognize(croppedImage: cropped, screenRect: screenRect, screen: screen,
                  onSuccess: onSuccess, onError: onError)
    }

    /// 直接识别已裁剪好的选区图（冻结快照按选区裁剪后传入，不必再拷整屏原图）
    func recognize(croppedImage: CGImage?,
                   screenRect: CGRect? = nil,
                   screen: NSScreen? = nil,
                   onSuccess: (() -> Void)? = nil,
                   onError: @escaping (String) -> Void) {
        guard !isRunning else { return }
        guard let cropped = croppedImage else {
            Self.deliverError(L10n.t("选区里没有可识别的画面（选区太小或超出屏幕）。", "The selection has nothing recognizable (too small or off-screen)."),
                              to: onError)
            return
        }

        isRunning = true
        // 新一轮识别开始：上一轮降级留下的整幅选区图 / 选项 / 后台精确任务先放掉
        // （选区图是整块选区，可能好几 MB；不能等下一轮降级把它覆盖）
        discardFallbackState()
        let options = OCROptionsStore.options()
        OCRProgressHUD.shared.show(selectionScreen: screenRect)
        if OCRFirstResponsePolicy.shouldDegradeOnTimeout(configuredLevel: options.level) {
            recognizeWithFallback(cropped, options: options, screen: screen,
                                  onSuccess: onSuccess, onError: onError)
        } else {
            recognizeDirectly(cropped, options: options, screen: screen,
                              onSuccess: onSuccess, onError: onError)
        }
    }

    // MARK: - 识别流程

    /// 快速档：直接识别出结果（本来就不用降级）
    private func recognizeDirectly(_ cropped: CGImage,
                                   options: OCROptions,
                                   screen: NSScreen?,
                                   onSuccess: (() -> Void)?,
                                   onError: @escaping (String) -> Void) {
        let box = OCRImageBox(cropped)
        Task { @MainActor in
            defer { self.isRunning = false }
            let outcome: Result<OCRResult, Error>
            do {
                outcome = .success(try await Self.recognize(box, options: options))
            } catch {
                outcome = .failure(error)
            }
            // 识别已结束：先把选区图放掉再往下走——下面可能弹模态错误框（runModal 阻塞主线程），
            // 不能让它攥着整屏快照的 provider（见 OCRImageBox 注释）
            box.release()
            OCRProgressHUD.shared.hide()
            switch outcome {
            case .success(let result):
                let shown = result.displayText
                if shown.isEmpty {
                    Self.deliverError(Self.noTextMessage, to: onError)
                } else {
                    self.present(text: shown, level: options.level, screen: screen,
                                 linkURL: result.openableURL,
                                 isBarcode: !result.barcodes.isEmpty,
                                 barcodeNotice: result.barcodeNotice)
                    onSuccess?()
                }
            case .failure(let error):
                Self.deliverError(Self.errorMessage(error), to: onError)
            }
        }
    }

    /// 精确档：等最多 `fallbackDelay` 秒；超时先出快速档结果 + 「精确识别」按钮，精确任务继续在后台跑
    private func recognizeWithFallback(_ cropped: CGImage,
                                       options: OCROptions,
                                       screen: NSScreen?,
                                       onSuccess: (() -> Void)?,
                                       onError: @escaping (String) -> Void) {
        let box = OCRImageBox(cropped)
        let accurateTask = Task { try await Self.recognize(box, options: options) }
        Task { @MainActor in
            defer { self.isRunning = false }
            let first = await Self.waitForFirstResponse(of: accurateTask,
                                                         timeout: OCRFirstResponsePolicy.fallbackDelay)
            switch first {
            case .completed(let result):
                // 精确档已出结果：选区图不再需要（后面可能弹模态错误框，别攥着整屏快照）
                box.release()
                OCRProgressHUD.shared.hide()
                let shown = result.displayText
                if shown.isEmpty {
                    Self.deliverError(Self.noTextMessage, to: onError)
                } else {
                    self.present(text: shown, level: .accurate, screen: screen,
                                 linkURL: result.openableURL,
                                 isBarcode: !result.barcodes.isEmpty,
                                 barcodeNotice: result.barcodeNotice)
                    onSuccess?()
                }
            case .failed(let message):
                box.release()
                OCRProgressHUD.shared.hide()
                Self.deliverError(message, to: onError)
            case .timedOut:
                // 降级：先用快速档出结果（约 0.1 秒）；精确档任务留着，点「精确识别」直接用
                var fastOptions = options
                fastOptions.level = .fast
                do {
                    let fastResult = try await Self.recognize(box, options: fastOptions)
                    OCRProgressHUD.shared.hide()
                    self.pendingAccurateTask = accurateTask
                    // 降级留下的选区图要一直留到结果浮窗关闭（用户可能开着不关）：
                    // `box.current` 是整屏冻结快照裁出来的（与整屏 IOSurface 共用 provider，4K 约 32MB），
                    // 直接存它会让整屏快照跟着浮窗一起挂着；先拷成只含选区像素的紧致位图再存
                    // （拷贝失败才退回原图，保证「精确识别」重试仍可用）
                    self.fallbackCropped = box.current.map { CGImageCompactCopy.make(from: $0) ?? $0 }
                    self.fallbackOptions = options
                    self.present(text: fastResult.displayText, level: .fast, screen: screen,
                                 canRefine: true, linkURL: fastResult.openableURL,
                                 isBarcode: !fastResult.barcodes.isEmpty,
                                 barcodeNotice: fastResult.barcodeNotice)
                    onSuccess?()
                } catch {
                    // 快速档也失败：后台精确档已没人要它的结果了 → 取消；
                    // 选区图先放掉再交付错误（错误提示是模态，别让它攥着整屏快照）
                    accurateTask.cancel()
                    box.release()
                    OCRProgressHUD.shared.hide()
                    Self.deliverError(Self.errorMessage(error), to: onError)
                }
            }
        }
    }

    /// 用盒里的选区图跑一次识别：图只在这次调用的栈帧里拿个强引用（调用返回即释放），
    /// 盒子本身不在这里放——降级路径还要靠它留住图给「精确识别」重试。
    private static func recognize(_ box: OCRImageBox, options: OCROptions) async throws -> OCRResult {
        guard let image = box.current else { throw CancellationError() }
        return try await OCRService.live.recognizeText(in: image, options: options)
    }

    /// 错误文案一律延后到下一轮主循环再交给上层：让发起识别的 Task 栈帧先退出、选区图已放掉。
    ///
    /// 为什么不能直接回调：失败时上层会弹模态 `NSAlert`（`runModal` 长时间阻塞主线程，锁屏下甚至关不掉）。
    /// 若在识别 Task 里直接 `onError`，阻塞的栈帧还攥着选区图（引用整屏冻结快照的 mmap，4K 约 32MB），
    /// 弹窗期间这 32MB 一直释放不掉。
    private static func deliverError(_ message: String, to onError: @escaping (String) -> Void) {
        DispatchQueue.main.async { onError(message) }
    }

    /// 用户点「精确识别」：复用后台还在跑的精确任务；上次已经失败/没有任务就重新发起一次
    private func refine(controller: OCRResultPanelController) {
        guard panelController === controller else { return }
        controller.beginRefining()

        let task: Task<OCRResult, Error>
        if let pending = pendingAccurateTask {
            task = pending
        } else {
            guard let cropped = fallbackCropped, let options = fallbackOptions else {
                controller.failRefining(message: L10n.t("精确识别已不可用，请重新框选识别。",
                                                         "Accurate OCR is no longer available; please capture again."))
                return
            }
            task = Task { try await OCRService.live.recognizeText(in: cropped, options: options) }
            pendingAccurateTask = task
        }

        Task { @MainActor in
            do {
                let result = try await task.value
                guard self.panelController === controller else { return }
                self.pendingAccurateTask = nil
                if result.displayText.isEmpty {
                    // 清掉这次的空结果任务，按钮已恢复可点 → 再点「精确识别」能重新发起（否则永远 await 同一个空结果）
                    self.pendingAccurateTask = nil
                    controller.failRefining(message: L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                            "Accurate OCR found no text; keeping the fast result"))
                } else {
                    controller.applyAccurateResult(result.displayText,
                                                   linkURL: result.openableURL,
                                                   isBarcode: !result.barcodes.isEmpty,
                                                   barcodeNotice: result.barcodeNotice)
                    // 精确结果已上屏：降级留下的整幅选区图不再需要
                    self.discardFallbackState()
                }
            } catch {
                guard self.panelController === controller else { return }
                self.pendingAccurateTask = nil
                let message = Self.errorMessage(error)
                controller.failRefining(message: L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", String(describing: (message))))
            }
        }
    }

    // MARK: - 首次响应等待

    private enum FirstResponse {
        case completed(OCRResult)
        case failed(String)
        case timedOut
    }

    /// 等 `task` 完成，最多 `timeout` 秒；超时返回 `.timedOut`（任务本身不取消，继续在后台跑）
    private static func waitForFirstResponse(of task: Task<OCRResult, Error>,
                                             timeout: TimeInterval) async -> FirstResponse {
        await withCheckedContinuation { (continuation: CheckedContinuation<FirstResponse, Never>) in
            let box = SingleResume(continuation)
            Task { @MainActor in
                do {
                    let result = try await task.value
                    box.resume(with: .completed(result))
                } catch {
                    box.resume(with: .failed(errorMessage(error)))
                }
            }
            Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                } catch {
                    return   // 等待被取消就不算超时
                }
                box.resume(with: .timedOut)
            }
        }
    }

    /// 只让 continuation 恢复一次的保险盒（精确任务和超时计时谁先到谁说了算）
    private final class SingleResume: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<FirstResponse, Never>?

        init(_ continuation: CheckedContinuation<FirstResponse, Never>) {
            self.continuation = continuation
        }

        func resume(with value: FirstResponse) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    // MARK: - 浮窗

    /// 放掉降级（超时先出快速档）时留下的整幅选区图与后台精确任务
    private func discardFallbackState() {
        fallbackCropped = nil
        fallbackOptions = nil
        pendingAccurateTask = nil
    }

    private func present(text: String, level: OCRRecognitionLevel, screen: NSScreen?,
                         canRefine: Bool = false, linkURL: URL? = nil, isBarcode: Bool = false,
                         barcodeNotice: String? = nil) {
        // 上一个结果浮窗还开着（用户没关就又发起了一次识别）：先收掉它，别留一个没人管的孤儿浮窗
        // （先摘掉它的回调：状态由本次识别接管，关窗也不用再把焦点还给上一轮的遮罩）
        if let previous = panelController {
            panelController = nil
            previous.onRefine = nil
            previous.onClose = nil
            previous.close()
        }
        // 记住遮罩 / 编辑窗口：浮窗关掉后要把键盘焦点还给它（Esc / 回车 / 再按 O 才能继续用）
        let maskWindow = NSApp.keyWindow
        let previousResponder = maskWindow?.firstResponder as? NSView
        let controller = OCRResultPanelController(text: text,
                                                  screen: screen ?? maskWindow?.screen ?? NSScreen.main,
                                                  level: level,
                                                  canRefine: canRefine,
                                                  linkURL: linkURL,
                                                  isBarcode: isBarcode,
                                                  barcodeNotice: barcodeNotice,
                                                  translator: TranslationService.makeTranslator())
        controller.onRefine = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.refine(controller: controller)
        }
        controller.onClose = { [weak self, weak maskWindow, weak controller] in
            Self.restoreKeyWindow(maskWindow, firstResponder: previousResponder ?? nil)
            guard let self, let controller, self.panelController === controller else { return }
            self.panelController = nil
            self.discardFallbackState()
        }
        panelController = controller
        controller.present()
    }

    /// 把键盘焦点还给打开结果浮窗前的窗口（截图遮罩的 SelectionView / 历史编辑窗口的画布）
    private static func restoreKeyWindow(_ window: NSWindow?, firstResponder: NSView? = nil) {
        guard let window, window.isVisible else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        if let firstResponder, firstResponder.window === window {
            window.makeFirstResponder(firstResponder)
        } else if let view = window.contentView {
            window.makeFirstResponder(view)
        }
    }

    private static var noTextMessage: String {
        L10n.t("没有识别到文字", "No text recognized")
    }

    private static func errorMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
