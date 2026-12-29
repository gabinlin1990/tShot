import Cocoa

/// 把「选区裁剪 → OCR 识别 → 结果浮窗 / 错误文案」串起来的胶水层。
/// 只在主线程调用；不直接 import Vision（引擎藏在 `OCRService.live` 里）。
///
/// 精确档默认走**两段式**：同一个 OCR helper 先算快速档、立刻回传第一版（面板先出快速结果并标
/// 「正在精确识别…」+「取消」），接着算精确档、回传第二版（面板按草稿策略直接替换或先压着）。
/// 状态机在 `OCRStagedFlow`（主进程侧）与 `OCRPanelStageState`（面板侧），都是纯逻辑、有单测。
@MainActor
final class OCRSelectionService {
    /// App 里用的那一份：记住「正在识别」状态和结果浮窗的强引用
    static let shared = OCRSelectionService()

    private var isRunning = false
    /// 当前结果浮窗的会话编号（浮窗在 ui-helper 子进程里显示，这里只记状态；nil = 没有浮窗）
    private var presentedSession: Int?
    /// 会话编号递增器（每弹一次结果浮窗 +1，helper 的 refine / cancel / closed 事件按它配对）
    private var nextSession = 0
    /// 浮窗弹出前主进程这边哪个窗口拿着键盘（浮窗关掉后还给它，比如截图遮罩 / 编辑器）
    private weak var presentedMaskWindow: NSWindow?
    private weak var presentedResponder: NSView?
    /// 精确档失败 / 取消后点「精确识别」重试的任务
    private var refineTask: Task<OCRResult, Error>?
    /// 重试用的选区图（只含选区像素的紧致拷贝，别拖住整屏快照）与选项
    private var fallbackCropped: CGImage?
    private var fallbackOptions: OCROptions?

    // MARK: - 两段式状态（一次识别一份）

    /// 两段式主进程侧状态机（`nil` = 没有进行中的两段式流程）
    private var stagedFlow: OCRStagedFlow?
    /// 两段式消费任务（取消它 → 终止 helper、丢弃后到的阶段结果）
    private var stagedTask: Task<Void, Never>?
    /// 两段式选区图的保管盒（快速档上屏后台保留到精确档结果 / 取消，失败时拷紧致图给重试）
    private var stagedBox: OCRImageBox?
    private var stagedOptions: OCROptions?
    private var stagedScreen: NSScreen?
    private var stagedOnSuccess: (() -> Void)?
    private var stagedOnError: ((String) -> Void)?
    /// 运行编号：旧任务残留的回调对不上号就丢弃（不会误放掉新一轮的选区图 / 状态）
    private var stagedRunID = 0
    /// 重试任务编号（同 stagedRunID 的用意：被丢弃的重试不回调面板）
    private var refineRunID = 0

    private init() {}

    /// 识别选区内的文字：
    /// - 识别期间在选区上方显示「正在识别文字…」转圈提示（`screenRect` 是选区的全局屏幕坐标）
    /// - 精确档（默认）：两段式——快速结果先上屏（标「正在精确识别…」，可取消 / 可等），精确结果后到
    /// - 快速档：只跑快速档，出结果直接弹结果浮窗
    /// - 没识别到文字 / 出图失败 / 引擎报错 → 收提示、`onError` 拿文案（主线程回调）
    /// - 上一次还在识别中 → 这次直接忽略（避免连按 O 叠多次识别）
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
        // 新一轮识别开始：上一轮两段式（还在跑着的 helper）/ 留下的选区图与重试任务先收掉
        supersedeStaged()
        discardFallbackState()
        let options = OCROptionsStore.options()
        OCRProgressHUD.shared.show(selectionScreen: screenRect)
        if options.level == .accurate {
            recognizeStaged(cropped, options: options, screen: screen,
                            onSuccess: onSuccess, onError: onError)
        } else {
            recognizeDirectly(cropped, options: options, screen: screen,
                              onSuccess: onSuccess, onError: onError)
        }
    }

    // MARK: - 识别流程

    /// 快速档：直接识别出结果（一次性的单段请求）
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

    /// 精确档：两段式——先快速档（立刻弹结果面板、标「正在精确识别…」），再精确档（直接替换或先压着）
    private func recognizeStaged(_ cropped: CGImage,
                                 options: OCROptions,
                                 screen: NSScreen?,
                                 onSuccess: (() -> Void)?,
                                 onError: @escaping (String) -> Void) {
        let box = OCRImageBox(cropped)
        stagedFlow = OCRStagedFlow()
        stagedBox = box
        stagedOptions = options
        stagedScreen = screen
        stagedOnSuccess = onSuccess
        stagedOnError = onError
        stagedRunID += 1
        let runID = stagedRunID
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await OCRService.live.recognizeStages(in: cropped, options: options)
                for try await update in stream {
                    if Task.isCancelled { break }
                    guard self.stagedRunID == runID else { return }
                    self.accept(update, runID: runID)
                }
                guard self.stagedRunID == runID else { return }
                if !Task.isCancelled {
                    self.acceptStreamEnded(runID: runID)
                }
            } catch is CancellationError {
                // 用户取消 / 关窗 / 被新一轮顶掉：状态机已进终态，这里只放掉（仍是本轮持有的）选区图
                guard self.stagedRunID == runID else { return }
                self.releaseStagedBox()
            } catch {
                guard self.stagedRunID == runID else { return }
                self.acceptStreamFailure(Self.errorMessage(error), runID: runID)
            }
        }
        stagedTask = task
    }

    /// 用盒里的选区图跑一次识别：图只在这次调用的栈帧里拿个强引用（调用返回即释放）
    private static func recognize(_ box: OCRImageBox, options: OCROptions) async throws -> OCRResult {
        guard let image = box.current else { throw CancellationError() }
        return try await OCRService.live.recognizeText(in: image, options: options)
    }

    // MARK: - 两段式：阶段结果 → 状态机 → 动作

    private func accept(_ update: OCRStageUpdate, runID: Int) {
        guard stagedRunID == runID, stagedFlow != nil else { return }
        switch update.stage {
        case .fast:
            if let result = update.result {
                apply(actions: stagedFlow?.fastArrived(result) ?? [], runID: runID)
            } else {
                apply(actions: stagedFlow?.fastFailed() ?? [], runID: runID)
            }
        case .accurate:
            if let result = update.result {
                apply(actions: stagedFlow?.accurateArrived(result) ?? [], runID: runID)
            } else {
                let reason = update.failureMessage ?? L10n.t("未知错误", "Unknown error")
                apply(actions: stagedFlow?.accurateFailed(reason) ?? [], runID: runID)
            }
        }
    }

    /// helper 的流正常结束但精确档结果还没到（且没被取消）→ 按精确档失败处理
    private func acceptStreamEnded(runID: Int) {
        guard stagedRunID == runID else { return }
        let reason = L10n.t("文字识别子进程被终止。", "The OCR helper was terminated.")
        apply(actions: stagedFlow?.accurateFailed(reason) ?? [], runID: runID)
    }

    private func acceptStreamFailure(_ message: String, runID: Int) {
        guard stagedRunID == runID else { return }
        apply(actions: stagedFlow?.accurateFailed(message) ?? [], runID: runID)
    }

    private func apply(actions: [OCRStagedFlow.Action], runID: Int) {
        guard stagedRunID == runID else { return }
        let discardingRetry = actions.contains(.discardRetryState)
        for action in actions {
            switch action {
            case .hideHUD:
                OCRProgressHUD.shared.hide()
                isRunning = false
            case .presentFast(let result):
                isRunning = false
                OCRProgressHUD.shared.hide()
                present(text: result.displayText, level: .fast, screen: stagedScreen,
                        accuratePending: true, linkURL: result.openableURL,
                        isBarcode: !result.barcodes.isEmpty, barcodeNotice: result.barcodeNotice)
                stagedOnSuccess?()
            case .upgradeToAccurate(let result):
                isRunning = false
                releaseStagedBox()
                if let session = presentedSession {
                    sendRefineState(.done, session: session,
                                    text: result.displayText, linkURL: result.openableURL,
                                    isBarcode: !result.barcodes.isEmpty,
                                    barcodeNotice: result.barcodeNotice)
                }
                // 精确结果已交给面板（面板自己按草稿策略替换或压着，压着的结果也是面板本地应用）
                discardFallbackState()
            case .keepFastWithNotice(let message):
                isRunning = false
                // 精确档失败 / 没文字：快速结果留屏，选区拷成紧致图留给「精确识别」重试
                releaseStagedBox(keepingCompactCopyForRetry: true)
                if let session = presentedSession {
                    sendRefineState(.failed, session: session, message: message)
                }
            case .presentAccurate(let result):
                isRunning = false
                releaseStagedBox()
                OCRProgressHUD.shared.hide()
                present(text: result.displayText, level: .accurate, screen: stagedScreen,
                        linkURL: result.openableURL,
                        isBarcode: !result.barcodes.isEmpty, barcodeNotice: result.barcodeNotice)
                stagedOnSuccess?()
            case .presentFinalError(let message):
                isRunning = false
                releaseStagedBox()
                OCRProgressHUD.shared.hide()
                Self.deliverError(message, to: stagedOnError ?? { _ in })
            case .cancelHelper:
                stagedTask?.cancel()
                stagedTask = nil
                if discardingRetry {
                    releaseStagedBox()
                } else {
                    // 用户点「取消」（面板还在、显示快速结果 + 「精确识别」）：留紧致图给重试
                    releaseStagedBox(keepingCompactCopyForRetry: true)
                }
            case .discardRetryState:
                discardFallbackState()
            }
        }
    }

    /// 放掉本轮两段式持有的选区图；`keepingCompactCopyForRetry` 时先把选区拷成紧致位图（不拖整屏快照）
    private func releaseStagedBox(keepingCompactCopyForRetry: Bool = false) {
        defer {
            stagedBox?.release()
            stagedBox = nil
        }
        guard keepingCompactCopyForRetry, let image = stagedBox?.current else { return }
        fallbackCropped = CGImageCompactCopy.make(from: image) ?? image
        fallbackOptions = stagedOptions
    }

    /// 取消并作废当前两段式流程（新一轮识别开始 / 关窗）：终止 helper、丢弃后到结果、放掉选区图
    private func supersedeStaged() {
        if let actions = stagedFlow?.closePanel() {
            apply(actions: actions, runID: stagedRunID)
        }
        stagedFlow = nil
        stagedRunID += 1
        stagedTask?.cancel()
        stagedTask = nil
        releaseStagedBox()
        stagedOptions = nil
        stagedScreen = nil
        stagedOnSuccess = nil
        stagedOnError = nil
    }

    /// 错误文案一律延后到下一轮主循环再交给上层：让发起识别的 Task 栈帧先退出、选区图已放掉。
    ///
    /// 为什么不能直接回调：失败时上层会弹模态 `NSAlert`（`runModal` 长时间阻塞主线程，锁屏下甚至关不掉）。
    /// 若在识别 Task 里直接 `onError`，阻塞的栈帧还攥着选区图（引用整屏冻结快照的 mmap，4K 约 32MB），
    /// 弹窗期间这 32MB 一直释放不掉。
    private static func deliverError(_ message: String, to onError: @escaping (String) -> Void) {
        DispatchQueue.main.async { onError(message) }
    }

    // MARK: - helper 事件（浮窗在 ui-helper 子进程里）

    /// 用户点「精确识别」（helper 转回的 `ocrRefine` 事件）：用精确档重跑一次（失败 / 取消后的重试）。
    /// 进度与结果都以 `ocrRefineState` 命令回给 helper 显示
    func handleRefineRequest(session: Int) {
        guard presentedSession == session else { return }
        sendRefineState(.begin, session: session)
        guard let cropped = fallbackCropped, let options = fallbackOptions else {
            sendRefineState(.failed, session: session,
                            message: L10n.t("精确识别已不可用，请重新框选识别。",
                                            "Accurate OCR is no longer available; please capture again."))
            return
        }
        discardRefineTask()
        refineRunID += 1
        let runID = refineRunID
        let task = Task { try await OCRService.live.recognizeText(in: cropped, options: options) }
        refineTask = task
        Task { @MainActor in
            do {
                let result = try await task.value
                guard self.refineRunID == runID, self.presentedSession == session else { return }
                self.refineTask = nil
                if result.displayText.isEmpty {
                    // 空结果：按钮恢复可点 → 再点「精确识别」能重新发起
                    self.sendRefineState(.failed, session: session,
                                         message: L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                         "Accurate OCR found no text; keeping the fast result"))
                } else {
                    self.sendRefineState(.done, session: session,
                                         text: result.displayText,
                                         linkURL: result.openableURL,
                                         isBarcode: !result.barcodes.isEmpty,
                                         barcodeNotice: result.barcodeNotice)
                    // 精确结果已上屏：重试用的选区图不再需要
                    self.discardFallbackState()
                }
            } catch {
                guard self.refineRunID == runID, self.presentedSession == session else { return }
                self.refineTask = nil
                let message = Self.errorMessage(error)
                self.sendRefineState(.failed, session: session,
                                     message: L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", String(describing: (message))))
            }
        }
    }

    /// 用户点「取消」（helper 转回的 `ocrCancel` 事件）：丢弃后到的精确结果、让 helper 尽快退出；
    /// 快速结果留在面板上（可再点「精确识别」重试）
    func handleCancelRequest(session: Int) {
        guard presentedSession == session else { return }
        let actions = stagedFlow?.userCancelled() ?? []
        apply(actions: actions, runID: stagedRunID)
        // 取消的也可能是「精确识别」重试（单段 accurate helper）：一并取消，让 helper 尽快退出；
        // 重试用的紧致选区图保留（还能再点重试）
        discardRefineTask()
    }

    /// 结果浮窗已在 helper 里关掉（`ocrPanelClosed` 事件）：终止还在跑的 helper、放掉重试状态、
    /// 把键盘还给原来的主进程窗口
    func handlePanelClosed(session: Int) {
        guard presentedSession == session else { return }
        presentedSession = nil
        Self.restoreKeyWindow(presentedMaskWindow, firstResponder: presentedResponder)
        presentedMaskWindow = nil
        presentedResponder = nil
        let runID = stagedRunID
        let actions = stagedFlow?.closePanel() ?? []
        stagedFlow = nil
        apply(actions: actions, runID: runID)
        // 作废这轮两段式：旧任务残留的回调（含取消后的 CancellationError 分支）不再动任何状态
        stagedRunID += 1
        stagedTask?.cancel()
        stagedTask = nil
        releaseStagedBox()
        stagedOptions = nil
        stagedScreen = nil
        stagedOnSuccess = nil
        stagedOnError = nil
        discardFallbackState()
    }

    private func sendRefineState(_ state: UIHelperRefineState, session: Int,
                                 text: String? = nil, linkURL: URL? = nil,
                                 isBarcode: Bool? = nil, barcodeNotice: String? = nil,
                                 message: String? = nil) {
        UIHelperClient.shared.send(UIHelperMessage(command: .ocrRefineState, session: session,
                                                   text: text, linkURL: linkURL?.absoluteString,
                                                   isBarcode: isBarcode, barcodeNotice: barcodeNotice,
                                                   refineState: state, message: message))
    }

    // MARK: - 浮窗

    /// 放掉重试状态（选区图 / 选项 / 在飞的重试任务）
    private func discardFallbackState() {
        fallbackCropped = nil
        fallbackOptions = nil
        discardRefineTask()
    }

    private func discardRefineTask() {
        refineTask?.cancel()
        refineTask = nil
        refineRunID += 1
    }

    private func present(text: String, level: OCRRecognitionLevel, screen: NSScreen?,
                         accuratePending: Bool = false, linkURL: URL? = nil, isBarcode: Bool = false,
                         barcodeNotice: String? = nil) {
        // 记住遮罩 / 编辑窗口：浮窗关掉后要把键盘焦点还给它们（Esc / 回车 / 再按 O 才能继续用）。
        // 浮窗本身在 ui-helper 子进程里显示：新的 showOCRResult 到了 helper 会先把上一个结果面板收掉
        // （不回调 onClose，状态由本次会话接管）。
        let maskWindow = NSApp.keyWindow
        nextSession += 1
        let session = nextSession
        presentedSession = session
        presentedMaskWindow = maskWindow
        presentedResponder = maskWindow?.firstResponder as? NSView
        let displayID = (screen ?? maskWindow?.screen ?? NSScreen.main)?.displayID
        let screenFrame = (screen ?? maskWindow?.screen ?? NSScreen.main)?.frame
        UIHelperClient.shared.send(UIHelperMessage(
            command: .showOCRResult,
            session: session,
            text: text,
            level: UIHelperOCRLevel.wire(level),
            accuratePending: accuratePending,
            linkURL: linkURL?.absoluteString,
            isBarcode: isBarcode,
            barcodeNotice: barcodeNotice,
            displayID: displayID,
            frame: screenFrame.map { UIHelperMessage.array(from: $0) }
        ))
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
