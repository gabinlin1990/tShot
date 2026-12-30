import Cocoa

/// 把「选区裁剪 → OCR 识别 → 结果浮窗 / 错误文案」串起来的胶水层。
/// 只在主线程调用；不直接 import Vision（引擎藏在 `OCRService.live` 里）。
///
/// 两条路径：
/// - **单次识别**（默认）：精确档默认走两段式——同一个 OCR helper 先算快速档、立刻回传第一版
///   （面板先出快速结果并标「正在精确识别…」+「取消」），接着算精确档、回传第二版
///   （面板按草稿策略直接替换或先压着）。状态机在 `OCRStagedFlow` / `OCRPanelStageState`。
/// - **连续识别（结果追加）**：每次选区一个 segment，多段追加到同一份结果里；两段式按段处理，
///   精确档结果只替换它自己那一段（`OCRDocumentFlow`）。多个选区的识别任务排成**串行队列**：
///   同一时间只有一个 OCR helper 在跑（先快速后精确），跑完再开下一段，避免并发多个 helper。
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
    /// 精确档失败 / 取消后点「精确识别」重试的任务（单次模式）
    private var refineTask: Task<OCRResult, Error>?
    /// 重试用的选区图（只含选区像素的紧致拷贝，别拖住整屏快照）与选项
    private var fallbackCropped: CGImage?
    private var fallbackOptions: OCROptions?
    /// 连续识别 / 重选区域：请 App 重新进入 OCR 选区模式（由 AppDelegate 接到 CaptureFlowController）
    var onContinue: (() -> Void)?
    /// 固定区域重抓在飞（防止连按 R 并发多次抓屏）
    private var recaptureTask: Task<Void, Never>?

    // MARK: - 单次识别：两段式状态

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

    // MARK: - 连续识别（结果追加）文档状态

    private var document = OCRDocumentFlow()
    /// 当前处于连续识别文档模式（面板展示的是追加文档 / 连续会话已开始）
    private var documentActive = false
    private var documentScreen: NSScreen?
    private var documentJob: DocumentJob?
    private var documentQueue: [DocumentJob] = []
    private var documentTask: Task<Void, Never>?
    private var documentRetryTask: Task<Void, Never>?
    private var documentRunID = 0
    private var documentNextJobID = 1
    /// 失败 / 取消段的紧致裁剪图（留给「精确识别」重试；成功 / 关闭 / 清空即 release）
    private var documentRetryImages: [Int: CGImage] = [:]
    private var documentRetryOptions: [Int: OCROptions] = [:]
    /// 单次识别最近一次展示的快照（面板已开后再勾「连续识别」时提升成第 0 段）
    private struct PresentedSnapshot {
        let result: OCRResult
        let rawText: String
        let mergedText: String
        let level: OCRRecognitionLevel
    }
    private var lastPresented: PresentedSnapshot?

    /// 一次连续识别任务（选区已裁剪成紧致小图；识别完成后只在需要重试时保留图）
    private final class DocumentJob {
        let id: Int
        let image: CGImage
        let options: OCROptions
        let screenRect: CGRect?
        let screen: NSScreen?
        let onSuccess: (() -> Void)?
        let onError: (String) -> Void
        /// 对应的文档段 id（快速档结果上屏后才有；快速档为空时精确结果直接建新段）
        var segmentID: Int?

        init(id: Int, image: CGImage, options: OCROptions, screenRect: CGRect?, screen: NSScreen?,
             onSuccess: (() -> Void)?, onError: @escaping (String) -> Void) {
            self.id = id
            self.image = image
            self.options = options
            self.screenRect = screenRect
            self.screen = screen
            self.onSuccess = onSuccess
            self.onError = onError
        }
    }

    private init() {}

    // MARK: - 识别入口

    /// 识别选区内的文字（单次或连续识别文档模式由开关决定）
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
    /// - Parameter source: 调用来源：选区类入口在文档会话存活时可追加；贴图 / 历史窗口的
    ///   「识别文字」永远单次独立、不并入正在进行的 OCR 文档（#86）
    func recognize(croppedImage: CGImage?,
                   screenRect: CGRect? = nil,
                   screen: NSScreen? = nil,
                   rememberAsFixedRegion: Bool = false,
                   source: OCRRecognitionSource = .selection,
                   onSuccess: (() -> Void)? = nil,
                   onError: @escaping (String) -> Void) {
        guard let cropped = croppedImage else {
            Self.deliverError(L10n.t("选区里没有可识别的画面（选区太小或超出屏幕）。", "The selection has nothing recognizable (too small or off-screen)."),
                              to: onError)
            return
        }
        // 屏幕选区：记住这次区域（「重识上次区域」用）
        if rememberAsFixedRegion, let screenRect, let displayID = screen?.displayID {
            OCRFixedRegionStore.save(OCRFixedRegion(displayID: displayID, rect: screenRect))
        }
        let options = OCROptionsStore.options()
        let hasDocument = documentActive || !document.isEmpty
        // 连续识别（结果追加）：不拦「已有识别在跑」——新选区进串行队列
        if OCRDocumentPolicy.appendsToDocument(source: source, documentActive: hasDocument) {
            ensureDocumentPromotedForNewRecognition()
            recognizeInDocument(cropped: cropped, options: options, screenRect: screenRect,
                                screen: screen, onSuccess: onSuccess, onError: onError)
            return
        }
        // 单次独立识别（pin / shelf 即使有活跃文档也不并入）：先作废进行中的文档会话
        if hasDocument { resetDocumentState() }
        guard !isRunning else { return }
        isRunning = true
        // 新一轮识别开始：上一轮两段式（还在跑着的 helper）/ 留下的选区图与重试任务先收掉
        supersedeStaged()
        discardFallbackState()
        OCRProgressHUD.shared.show(selectionScreen: screenRect)
        if options.level == .accurate {
            recognizeStaged(cropped, options: options, screen: screen,
                            onSuccess: onSuccess, onError: onError)
        } else {
            recognizeDirectly(cropped, options: options, screen: screen,
                              onSuccess: onSuccess, onError: onError)
        }
    }

    // MARK: - 单次识别流程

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
                    self.present(text: shown, mergedText: Self.mergedText(for: result), result: result,
                                 level: options.level, screen: screen,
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

    // MARK: - 单次识别：阶段结果 → 状态机 → 动作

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
                present(text: result.displayText, mergedText: Self.mergedText(for: result), result: result,
                        level: .fast, screen: stagedScreen, accuratePending: true,
                        linkURL: result.openableURL, isBarcode: !result.barcodes.isEmpty,
                        barcodeNotice: result.barcodeNotice)
                stagedOnSuccess?()
            case .upgradeToAccurate(let result):
                isRunning = false
                releaseStagedBox()
                if let session = presentedSession {
                    sendRefineState(.done, session: session,
                                    text: result.displayText,
                                    mergedText: Self.mergedText(for: result),
                                    linkURL: result.openableURL,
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
                present(text: result.displayText, mergedText: Self.mergedText(for: result), result: result,
                        level: .accurate, screen: stagedScreen,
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

    /// 面板已开后切到连续识别文档模式：把单次会话的当前结果提升成第 0 段，停掉单次两段式（精确结果不再回来）
    private func cancelSingleStagedForPromotion() {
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
        discardFallbackState()
        isRunning = false
        OCRProgressHUD.shared.hide()
    }

    /// 错误文案一律延后到下一轮主循环再交给上层：让发起识别的 Task 栈帧先退出、选区图已放掉。
    ///
    /// 为什么不能直接回调：失败时上层会弹模态 `NSAlert`（`runModal` 长时间阻塞主线程，锁屏下甚至关不掉）。
    /// 若在识别 Task 里直接 `onError`，阻塞的栈帧还攥着选区图（引用整屏冻结快照的 mmap，4K 约 32MB），
    /// 弹窗期间这 32MB 一直释放不掉。
    private static func deliverError(_ message: String, to onError: @escaping (String) -> Void) {
        DispatchQueue.main.async { onError(message) }
    }

    // MARK: - 连续识别（结果追加）

    /// 进入文档模式前：必要时把单次面板当前结果提升为第 0 段（点「继续框选」/「重识上次区域」）
    private func ensureDocumentPromotedForNewRecognition() {
        documentActive = true
        guard document.isEmpty else { return }
        if presentedSession != nil, let snapshot = lastPresented {
            document.promote(result: snapshot.result, rawText: snapshot.rawText, mergedText: snapshot.mergedText)
            cancelSingleStagedForPromotion()
        }
    }

    /// 连续识别入口：裁剪图立即拷成紧致小图（不拖整屏快照），进串行队列
    private func recognizeInDocument(cropped: CGImage,
                                     options: OCROptions,
                                     screenRect: CGRect?,
                                     screen: NSScreen?,
                                     onSuccess: (() -> Void)?,
                                     onError: @escaping (String) -> Void) {
        documentActive = true
        if let screen { documentScreen = screen }
        let compact = CGImageCompactCopy.make(from: cropped) ?? cropped
        documentNextJobID += 1
        let job = DocumentJob(id: documentNextJobID, image: compact, options: options,
                              screenRect: screenRect, screen: screen,
                              onSuccess: onSuccess, onError: onError)
        if documentJob == nil && documentRetryTask == nil {
            startDocumentJob(job)
        } else {
            documentQueue.append(job)
        }
    }

    private func startDocumentJob(_ job: DocumentJob) {
        documentJob = job
        documentRunID += 1
        let runID = documentRunID
        isRunning = true
        OCRProgressHUD.shared.show(selectionScreen: job.screenRect)
        if job.options.level == .accurate {
            documentTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let stream = try await OCRService.live.recognizeStages(in: job.image, options: job.options)
                    for try await update in stream {
                        if Task.isCancelled { break }
                        guard self.documentRunID == runID, self.documentJob === job else { return }
                        self.acceptDocumentStage(update, job: job)
                        if self.documentJob !== job { return }
                    }
                    guard self.documentRunID == runID, self.documentJob === job else { return }
                    if !Task.isCancelled {
                        self.documentStreamEnded(job: job)
                    }
                } catch is CancellationError {
                    // 被取消 / 被重置：状态由取消方收尾
                } catch {
                    guard self.documentRunID == runID, self.documentJob === job else { return }
                    self.failDocumentJob(job: job, message: Self.errorMessage(error))
                }
            }
        } else {
            documentTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let result = try await OCRService.live.recognizeText(in: job.image, options: job.options)
                    guard self.documentRunID == runID, self.documentJob === job else { return }
                    if result.displayText.isEmpty {
                        self.completeDocumentJob(job)
                        Self.deliverError(Self.noTextMessage, to: job.onError)
                        self.startNextDocumentJobIfNeeded()
                    } else {
                        let merged = Self.mergedText(for: result)
                        self.document.beginSegment(result: result, mergedText: merged, pendingAccurate: false)
                        self.completeDocumentJob(job)
                        OCRProgressHUD.shared.hide()
                        self.showOrUpdateDocumentPanel()
                        job.onSuccess?()
                        self.startNextDocumentJobIfNeeded()
                    }
                } catch {
                    guard self.documentRunID == runID, self.documentJob === job else { return }
                    self.failDocumentJob(job: job, message: Self.errorMessage(error))
                }
            }
        }
    }

    private func acceptDocumentStage(_ update: OCRStageUpdate, job: DocumentJob) {
        switch update.stage {
        case .fast:
            guard let result = update.result else { return }     // 快速档失败：继续等精确档
            guard result.displayText.isEmpty == false else { return }
            guard job.segmentID == nil else { return }
            let merged = Self.mergedText(for: result)
            job.segmentID = document.beginSegment(result: result, mergedText: merged, pendingAccurate: true)
            OCRProgressHUD.shared.hide()
            showOrUpdateDocumentPanel()
            job.onSuccess?()
        case .accurate:
            if let result = update.result {
                handleDocumentAccurate(job: job, result: result)
            } else {
                let reason = update.failureMessage ?? L10n.t("未知错误", "Unknown error")
                failDocumentJob(job: job, message: reason)
            }
        }
    }

    private func handleDocumentAccurate(job: DocumentJob, result: OCRResult) {
        let merged = Self.mergedText(for: result)
        if let segID = job.segmentID {
            if result.displayText.isEmpty {
                let notice = L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                    "Accurate OCR found no text; keeping the fast result")
                document.accurateFailed(segmentID: segID, message: notice)
                keepRetryImage(job: job, segmentID: segID)
                completeDocumentJob(job)
                pushDocumentUpdate()
            } else {
                _ = document.accurateArrived(segmentID: segID, result: result, mergedText: merged)
                documentRetryImages.removeValue(forKey: segID)
                documentRetryOptions.removeValue(forKey: segID)
                completeDocumentJob(job)
                pushDocumentUpdate()
            }
            startNextDocumentJobIfNeeded()
        } else if result.displayText.isEmpty {
            completeDocumentJob(job)
            Self.deliverError(Self.noTextMessage, to: job.onError)
            startNextDocumentJobIfNeeded()
        } else {
            // 快速档为空：精确结果直接作为新段
            document.beginSegment(result: result, mergedText: merged, pendingAccurate: false)
            completeDocumentJob(job)
            OCRProgressHUD.shared.hide()
            showOrUpdateDocumentPanel()
            job.onSuccess?()
            startNextDocumentJobIfNeeded()
        }
    }

    /// helper 流意外结束（精确档还没到）→ 按精确档失败处理
    private func documentStreamEnded(job: DocumentJob) {
        failDocumentJob(job: job, message: L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."))
    }

    private func failDocumentJob(job: DocumentJob, message: String) {
        if let segID = job.segmentID {
            let notice = L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", message)
            document.accurateFailed(segmentID: segID, message: notice)
            keepRetryImage(job: job, segmentID: segID)
            completeDocumentJob(job)
            pushDocumentUpdate()
        } else {
            completeDocumentJob(job)
            Self.deliverError(message, to: job.onError)
        }
        startNextDocumentJobIfNeeded()
    }

    private func keepRetryImage(job: DocumentJob, segmentID: Int) {
        documentRetryImages[segmentID] = job.image
        documentRetryOptions[segmentID] = job.options
    }

    private func completeDocumentJob(_ job: DocumentJob) {
        documentTask = nil
        if documentJob === job { documentJob = nil }
    }

    private func startNextDocumentJobIfNeeded() {
        guard documentJob == nil, documentRetryTask == nil else { return }
        guard !documentQueue.isEmpty else {
            isRunning = false
            return
        }
        let next = documentQueue.removeFirst()
        startDocumentJob(next)
    }

    /// 把整份文档推给当前打开的面板（面板没开就什么都不做——等下次结果出来一起显示）
    private func pushDocumentUpdate(noticeOverride: String? = nil) {
        guard documentActive, let session = presentedSession else { return }
        UIHelperClient.shared.send(UIHelperMessage(
            command: .ocrDocumentUpdate,
            session: session,
            text: document.combinedRawText,
            mergedText: document.combinedMergedText,
            accuratePending: document.isAwaitingAccurate,
            hasHeldAccurate: document.hasHeldAccurate,
            linkURL: document.latestLinkURL?.absoluteString,
            isBarcode: document.latestIsBarcode,
            barcodeNotice: document.latestBarcodeNotice,
            message: noticeOverride ?? document.panelNotice
        ))
    }

    /// 面板没开 → 用整份文档（多段合并结果）弹一个新会话；面板已开 → 原地更新
    private func showOrUpdateDocumentPanel() {
        if presentedSession != nil {
            pushDocumentUpdate()
            return
        }
        let pending = document.isAwaitingAccurate
        let latest = document.segments.last?.result
        present(text: document.combinedRawText, mergedText: document.combinedMergedText,
                result: latest, level: pending ? .fast : .accurate,
                screen: documentScreen, accuratePending: pending, documentMode: true,
                hasHeldAccurate: document.hasHeldAccurate, notice: document.panelNotice,
                linkURL: document.latestLinkURL, isBarcode: document.latestIsBarcode,
                barcodeNotice: document.latestBarcodeNotice)
    }

    /// 清空连续识别文档与在飞任务（退出连续识别 / 重选区域 / 取消）
    private func resetDocumentState() {
        documentTask?.cancel()
        documentTask = nil
        documentRetryTask?.cancel()
        documentRetryTask = nil
        documentRunID += 1
        documentJob = nil
        documentQueue.removeAll()
        documentRetryImages.removeAll()
        documentRetryOptions.removeAll()
        document.clear()
        documentActive = false
        isRunning = false
        OCRProgressHUD.shared.hide()
        if presentedSession == nil { lastPresented = nil }
    }

    // MARK: - 固定区域

    /// 按固定区域抓屏 + 裁剪（走现有 ScreenCapturer 路径；排除自家窗口，结果面板不会拍进去）
    private func captureFixedRegion(_ region: OCRFixedRegion) async throws -> (cropped: CGImage, screen: NSScreen) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID }) else {
            throw CaptureError.displayNotFound
        }
        let full = try await ScreenCapturer.captureFullScreen(screen, includesOwnWindows: false)
        let cropped = try ScreenCapturer.crop(full, screen: screen, globalRect: region.rect)
        return (cropped, screen)
    }

    /// 固定区域快捷键：不显示选区遮罩，直接用上次选区抓屏 + OCR（面板弹出 / 更新 / 追加）
    func recognizeFixedRegionFromShortcut(_ region: OCRFixedRegion) {
        guard OCRFixedRegionPolicy.validate(region, screens: Self.screenGeometries()) == .valid else { return }
        recaptureTask?.cancel()
        OCRProgressHUD.shared.show(selectionScreen: region.rect)
        recaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let captured = try await self.captureFixedRegion(region)
                guard !Task.isCancelled else { return }
                OCRProgressHUD.shared.hide()
                let hasDocument = self.documentActive || !self.document.isEmpty
                let useDocument = OCRDocumentPolicy.appendsToDocument(source: .fixedRegion,
                                                                      documentActive: hasDocument)
                let onError: (String) -> Void = { message in
                    UIHelperClient.shared.send(UIHelperMessage(command: .ocrError, message: message))
                }
                if useDocument {
                    self.ensureDocumentPromotedForNewRecognition()
                    self.recognizeInDocument(cropped: captured.cropped, options: OCROptionsStore.options(),
                                             screenRect: region.rect, screen: captured.screen,
                                             onSuccess: nil, onError: onError)
                } else {
                    self.recognize(croppedImage: captured.cropped, screenRect: region.rect,
                                   screen: captured.screen, source: .fixedRegion,
                                   onSuccess: nil, onError: onError)
                }
            } catch {
                guard !Task.isCancelled else { return }
                OCRProgressHUD.shared.hide()
                UIHelperClient.shared.send(UIHelperMessage(command: .ocrError,
                                                           message: Self.errorMessage(error)))
            }
        }
    }

    /// 固定区域「重新识别」（单次模式：面板不关，新结果替换面板）
    private func recaptureFixedRegionSingle(_ region: OCRFixedRegion?) {
        switch OCRFixedRegionPolicy.validate(region, screens: Self.screenGeometries()) {
        case .valid:
            guard let region else { return }
            recaptureTask?.cancel()
            supersedeStaged()
            discardFallbackState()
            isRunning = false
            OCRProgressHUD.shared.hide()
            recaptureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    OCRProgressHUD.shared.show(selectionScreen: region.rect)
                    let captured = try await self.captureFixedRegion(region)
                    guard !Task.isCancelled else { return }
                    OCRProgressHUD.shared.hide()
                    self.recognize(croppedImage: captured.cropped, screenRect: region.rect,
                                   screen: captured.screen, source: .fixedRegion, onSuccess: nil,
                                   onError: { message in
                                       UIHelperClient.shared.send(UIHelperMessage(command: .ocrError, message: message))
                                   })
                } catch {
                    guard !Task.isCancelled else { return }
                    OCRProgressHUD.shared.hide()
                    UIHelperClient.shared.send(UIHelperMessage(command: .ocrError,
                                                               message: Self.errorMessage(error)))
                }
            }
        case .noRegion, .displayDisconnected, .outOfScreen, .tooSmall:
            UIHelperClient.shared.send(UIHelperMessage(command: .ocrFixedRegionLost,
                                                       session: presentedSession,
                                                       message: AccessibilityLabels.ocrFixedRegionLostMessage()))
        }
    }

    /// 固定区域「重新识别」在连续识别文档模式下：抓同一块区域，新结果追加成新的一段
    private func recaptureFixedRegionForDocument(_ region: OCRFixedRegion?) {
        switch OCRFixedRegionPolicy.validate(region, screens: Self.screenGeometries()) {
        case .valid:
            guard let region else { return }
            recaptureTask?.cancel()
            recaptureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    OCRProgressHUD.shared.show(selectionScreen: region.rect)
                    let captured = try await self.captureFixedRegion(region)
                    guard !Task.isCancelled else { return }
                    OCRProgressHUD.shared.hide()
                    self.recognizeInDocument(cropped: captured.cropped, options: OCROptionsStore.options(),
                                             screenRect: region.rect, screen: captured.screen,
                                             onSuccess: nil,
                                             onError: { message in
                                                 UIHelperClient.shared.send(UIHelperMessage(command: .ocrError,
                                                                                            message: message))
                                             })
                } catch {
                    guard !Task.isCancelled else { return }
                    OCRProgressHUD.shared.hide()
                    UIHelperClient.shared.send(UIHelperMessage(command: .ocrError,
                                                               message: Self.errorMessage(error)))
                }
            }
        case .noRegion, .displayDisconnected, .outOfScreen, .tooSmall:
            UIHelperClient.shared.send(UIHelperMessage(command: .ocrFixedRegionLost,
                                                       session: presentedSession,
                                                       message: AccessibilityLabels.ocrFixedRegionLostMessage()))
        }
    }

    /// 当前所有屏幕的（displayID，frame）几何（固定区域有效性判定用）
    private static func screenGeometries() -> [OCRScreenGeometry] {
        NSScreen.screens.compactMap { screen in
            screen.displayID.map { OCRScreenGeometry(displayID: $0, frame: screen.frame) }
        }
    }

    // MARK: - helper 事件（浮窗在 ui-helper 子进程里）

    /// 用户点「精确识别」（helper 转回的 `ocrRefine` 事件）
    func handleRefineRequest(session: Int) {
        guard presentedSession == session else { return }
        if documentActive && !document.isEmpty {
            if document.hasHeldAccurate {
                let applied = document.applyHeldAccurate()
                if applied > 0 { pushDocumentUpdate() }
                return
            }
            if documentJob == nil, documentRetryTask == nil,
               let segID = document.failedSegmentIDs.first(where: { documentRetryImages[$0] != nil }),
               let image = documentRetryImages[segID] {
                let options = documentRetryOptions[segID] ?? OCROptionsStore.options()
                if document.markRetry(segmentID: segID) {
                    isRunning = true
                    pushDocumentUpdate()
                    startDocumentRetry(segmentID: segID, image: image, options: options)
                    return
                }
            }
            pushDocumentUpdate(noticeOverride: L10n.t("精确识别已不可用，请重新框选识别。",
                                                       "Accurate OCR is no longer available; please capture again."))
            return
        }
        // 单次模式：用精确档重跑一次（失败 / 取消后的重试）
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
                    self.sendRefineState(.failed, session: session,
                                         message: L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                         "Accurate OCR found no text; keeping the fast result"))
                } else {
                    self.sendRefineState(.done, session: session,
                                         text: result.displayText,
                                         mergedText: Self.mergedText(for: result),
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

    /// 连续识别文档模式下重试某一段的精确档（单段 accurate helper）
    private func startDocumentRetry(segmentID: Int, image: CGImage, options: OCROptions) {
        documentRetryTask?.cancel()
        documentRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await OCRService.live.recognizeText(in: image, options: options)
                guard self.document.segment(segmentID)?.status == .pendingAccurate else { return }
                if result.displayText.isEmpty {
                    let notice = L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                        "Accurate OCR found no text; keeping the fast result")
                    self.document.accurateFailed(segmentID: segmentID, message: notice)
                    self.documentRetryImages[segmentID] = image
                    self.documentRetryOptions[segmentID] = options
                } else {
                    let merged = Self.mergedText(for: result)
                    _ = self.document.accurateArrived(segmentID: segmentID, result: result, mergedText: merged)
                    self.documentRetryImages.removeValue(forKey: segmentID)
                    self.documentRetryOptions.removeValue(forKey: segmentID)
                }
                self.pushDocumentUpdate()
            } catch {
                guard self.document.segment(segmentID)?.status == .pendingAccurate else { return }
                let message = L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", Self.errorMessage(error))
                self.document.accurateFailed(segmentID: segmentID, message: message)
                self.documentRetryImages[segmentID] = image
                self.documentRetryOptions[segmentID] = options
                self.pushDocumentUpdate()
            }
            self.documentRetryTask = nil
            self.startNextDocumentJobIfNeeded()
        }
    }

    /// 用户点「取消」（helper 转回的 `ocrCancel` 事件）：丢弃后到的精确结果、让 helper 尽快退出
    func handleCancelRequest(session: Int) {
        guard presentedSession == session else { return }
        if documentActive && !document.isEmpty {
            let activeID = document.activeSegmentID
            if let job = documentJob, let segID = activeID, document.isAwaitingAccurate {
                documentTask?.cancel()
                documentTask = nil
                documentRunID += 1
                if let jobSeg = job.segmentID { keepRetryImage(job: job, segmentID: jobSeg) } else { _ = segID }
                completeDocumentJob(job)
                document.userCancelled(segmentID: segID)
                pushDocumentUpdate()
                startNextDocumentJobIfNeeded()
            } else if documentRetryTask != nil, let segID = activeID {
                documentRetryTask?.cancel()
                documentRetryTask = nil
                document.userCancelled(segmentID: segID)
                pushDocumentUpdate()
                startNextDocumentJobIfNeeded()
            }
            return
        }
        let actions = stagedFlow?.userCancelled() ?? []
        apply(actions: actions, runID: stagedRunID)
        // 取消的也可能是「精确识别」重试（单段 accurate helper）：一并取消，让 helper 尽快退出；
        // 重试用的紧致选区图保留（还能再点重试）
        discardRefineTask()
    }

    /// 连续识别文档：用户动了界面（选中 / 复制 / 翻译）→ 草稿保护只作用于当前等精确档的那一段
    func handleEngageRequest(session: Int, engagement: String?) {
        guard presentedSession == session, documentActive, !document.isEmpty else { return }
        document.userDidEngage()
    }

    /// 结果浮窗已在 helper 里关掉（`ocrPanelClosed` 事件）：终止还在跑的 helper、放掉重试状态、
    /// 把键盘还给原来的主进程窗口
    func handlePanelClosed(session: Int) {
        guard presentedSession == session else { return }
        teardownSession(restoreKey: true)
        resetDocumentState()
    }

    /// 「继续框选」（helper 的 `ocrContinue` 事件）：把当前结果提升成文档第 0 段（单次会话）/ 保留已有文档，
    /// 收起当前面板、回到 OCR 选区继续框选下一块（下一块结果追加到同一份文档）。
    func handleContinueRequest(session: Int) {
        guard presentedSession == session else { return }
        ensureDocumentPromotedForNewRecognition()
        discardFallbackState()
        // 关掉当前面板会话（文档与在飞任务保留）
        presentedSession = nil
        presentedMaskWindow = nil
        presentedResponder = nil
        switch OCRPanelFlowPolicy.afterContinue() {
        case .exit:
            resetDocumentState()
        case .continueSelection:
            onContinue?()
        }
    }

    /// 「重选区域」/ 固定区域失效提示后（helper 的 `ocrReselect` 事件）：收起当前结果，重新进入 OCR 选区
    func handleReselectRequest(session: Int?) {
        teardownSession(restoreKey: false)
        resetDocumentState()
        onContinue?()
    }

    /// 「重识上次区域」（helper 的 `ocrRecapture` 事件：面板溢出菜单 / 按 R）：对上次区域重新抓屏 + OCR（面板不关）。
    /// - 有记录且有效：单次会话替换面板、文档会话追加一段；
    /// - 首次没有记录：收起面板、回正常选区（这次选区会被记住）；
    /// - 区域失效（屏断开 / 出屏 / 太小）：提示重选（原 `ocrFixedRegionLost` 逻辑）。
    func handleRecaptureRequest(session: Int) {
        guard presentedSession == session else { return }
        let region = OCRFixedRegionStore.load()
        switch OCRFixedRegionPolicy.validate(region, screens: Self.screenGeometries()) {
        case .valid:
            guard let region else { return }
            if documentActive || !document.isEmpty {
                recaptureFixedRegionForDocument(region)
            } else {
                recaptureFixedRegionSingle(region)
            }
        case .noRegion:
            UIHelperClient.shared.send(UIHelperMessage(command: .ocrDismissPanel, session: session))
            teardownSession(restoreKey: false)
            resetDocumentState()
            onContinue?()
        case .displayDisconnected, .outOfScreen, .tooSmall:
            UIHelperClient.shared.send(UIHelperMessage(command: .ocrFixedRegionLost, session: session,
                                                       message: AccessibilityLabels.ocrFixedRegionLostMessage()))
        }
    }

    /// 连续识别选下一块时用户按 Esc 取消遮罩：结束这次连续识别文档
    func handleSelectionCancelled() {
        guard documentActive || !document.isEmpty else { return }
        resetDocumentState()
    }

    /// 结束单次会话（关窗 / 重选共用）：停 helper、放选区图与重试状态、清会话号
    private func teardownSession(restoreKey: Bool) {
        presentedSession = nil
        if restoreKey {
            Self.restoreKeyWindow(presentedMaskWindow, firstResponder: presentedResponder)
        }
        presentedMaskWindow = nil
        presentedResponder = nil
        recaptureTask?.cancel()
        recaptureTask = nil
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
        isRunning = false
        OCRProgressHUD.shared.hide()
    }

    private func sendRefineState(_ state: UIHelperRefineState, session: Int,
                                 text: String? = nil, mergedText: String? = nil,
                                 linkURL: URL? = nil, isBarcode: Bool? = nil,
                                 barcodeNotice: String? = nil, message: String? = nil) {
        UIHelperClient.shared.send(UIHelperMessage(command: .ocrRefineState, session: session,
                                                   text: text, mergedText: mergedText,
                                                   linkURL: linkURL?.absoluteString,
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

    private func present(text: String, mergedText: String? = nil, result: OCRResult? = nil,
                         level: OCRRecognitionLevel, screen: NSScreen?,
                         accuratePending: Bool = false, documentMode: Bool = false,
                         hasHeldAccurate: Bool = false, notice: String? = nil,
                         linkURL: URL? = nil, isBarcode: Bool = false,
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
        let resolvedMerged = mergedText ?? text
        if let result {
            lastPresented = PresentedSnapshot(result: result, rawText: text,
                                              mergedText: resolvedMerged, level: level)
        }
        if let screen { documentScreen = screen }
        let displayID = (screen ?? maskWindow?.screen ?? NSScreen.main)?.displayID
        let screenFrame = (screen ?? maskWindow?.screen ?? NSScreen.main)?.frame
        UIHelperClient.shared.send(UIHelperMessage(
            command: .showOCRResult,
            session: session,
            text: text,
            mergedText: resolvedMerged,
            documentMode: documentMode,
            level: UIHelperOCRLevel.wire(level),
            accuratePending: accuratePending,
            hasHeldAccurate: hasHeldAccurate,
            linkURL: linkURL?.absoluteString,
            isBarcode: isBarcode,
            barcodeNotice: barcodeNotice,
            displayID: displayID,
            frame: screenFrame.map { UIHelperMessage.array(from: $0) },
            message: notice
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

    /// 结果文本的智能合段版本（带每行的归一化外框几何：行宽 / 竖直空隙）
    static func mergedText(for result: OCRResult) -> String {
        let lines = result.linesInReadingOrder.map {
            OCRTextBoxLine(text: $0.text, frame: $0.boundingBox)
        }
        let body = OCRTextFormatter.mergeParagraphs(lines: lines)
        let barcodeText = result.barcodes.map(\.payload).joined(separator: "\n")
        if barcodeText.isEmpty { return body.isEmpty ? result.text : body }
        if body.isEmpty { return barcodeText }
        return barcodeText + "\n\n" + body
    }

    private static var noTextMessage: String {
        L10n.t("没有识别到文字", "No text recognized")
    }

    private static func errorMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
