import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("OCRStagedTests.swift")

// 两段式 OCR 纯逻辑单测：
// - 主进程侧状态机 OCRStagedFlow（快速先出 → 精确后到；取消 / 关窗后丢弃后到结果）
// - 面板侧草稿保护 OCRPanelStageState（用户已选中 / 复制 / 翻译时不覆盖快速结果）
// - 协议（两段请求 / 两行阶段响应 / 取消控制行 / 增量切行）
// - 合并 perform 的映射与计划（文字 + 条码一次 perform 的结果映射与旧实现等价）
// - helper 两段流程 runTwoPhase（注入假识别：顺序 / 失败隔离 / 退出码）
// - 两段式 helper 进程管理（用 /bin/sh 假 helper：逐行流 / 取消 / 超时 / 提前退出 / 清理工作目录）

private func sLine(_ text: String, confidence: Float = 0.9) -> OCRTextLine {
    OCRTextLine(text: text, confidence: confidence,
                boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1))
}

private func sResult(_ texts: [String], barcodes: [OCRBarcode] = []) -> OCRResult {
    OCRResult(lines: texts.map { sLine($0) }, engine: "mock", barcodes: barcodes)
}

private func sBarcode(_ payload: String, symbology: String = "VNBarcodeSymbologyQR") -> OCRBarcode {
    OCRBarcode(payload: payload, symbology: symbology, boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
}

private func sDecoded(_ texts: [String], barcodes: [OCRBarcode] = []) -> OCRHelper.Decoded {
    OCRHelper.Decoded(lines: texts.map { sLine($0) }, barcodes: barcodes)
}

private func sMakeImage(width: Int = 8, height: Int = 8) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

/// 只实现一次性 `recognizeText` 的 OCR 引擎（走 `OCRRecognizing.recognizeStages` 默认降级实现）
private struct StagedOneShotMock: OCRRecognizing {
    var name = "mock"
    var isAvailable = true
    func recognizeText(in image: CGImage, options: OCROptions) async throws -> OCRResult {
        sResult(["mock"])
    }
}

/// 收集阶段响应并等待流结束（可中途取消消费任务）
private final class StageSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _messages: [OCRHelper.StageMessage] = []
    private var _updates: [OCRStageUpdate] = []
    private var _failure: Error?
    private var _done = false

    func addMessage(_ message: OCRHelper.StageMessage) {
        lock.lock(); _messages.append(message); lock.unlock()
    }

    func addUpdate(_ update: OCRStageUpdate) {
        lock.lock(); _updates.append(update); lock.unlock()
    }

    func setFailure(_ error: Error) {
        lock.lock(); _failure = error; lock.unlock()
    }

    func markDone() {
        lock.lock(); _done = true; lock.unlock()
    }

    func snapshot() -> (messages: [OCRHelper.StageMessage], updates: [OCRStageUpdate], failure: Error?, done: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (_messages, _updates, _failure, _done)
    }
}

/// 消费阶段消息流直到结束；`cancelAfterFirst` 时收到第一条消息就取消消费任务
private func sConsumeMessages(_ stream: AsyncThrowingStream<OCRHelper.StageMessage, Error>,
                              cancelAfterFirst: Bool = false,
                              within seconds: TimeInterval = 5)
    -> (messages: [OCRHelper.StageMessage], failure: Error?, done: Bool, elapsed: TimeInterval) {
    let sink = StageSink()
    let finished = DispatchSemaphore(value: 0)
    let started = Date()
    let task = Task.detached {
        do {
            for try await message in stream {
                sink.addMessage(message)
                if cancelAfterFirst {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        } catch {
            sink.setFailure(error)
        }
        sink.markDone()
        finished.signal()
    }
    _ = finished.wait(timeout: .now() + seconds)
    _ = task
    let snap = sink.snapshot()
    return (snap.messages, snap.failure, snap.done, Date().timeIntervalSince(started))
}

private func sConsumeUpdates(_ stream: AsyncThrowingStream<OCRStageUpdate, Error>,
                             within seconds: TimeInterval = 5)
    -> (updates: [OCRStageUpdate], failure: Error?, done: Bool) {
    let sink = StageSink()
    let finished = DispatchSemaphore(value: 0)
    let task = Task.detached {
        do {
            for try await update in stream {
                sink.addUpdate(update)
            }
        } catch {
            sink.setFailure(error)
        }
        sink.markDone()
        finished.signal()
    }
    _ = finished.wait(timeout: .now() + seconds)
    _ = task
    let snap = sink.snapshot()
    return (snap.updates, snap.failure, snap.done)
}

/// 先异步开流、再消费完（用于测 `OCRService.recognizeStages` 的异步开流入口）
private func sConsumeUpdatesRaw(_ open: @escaping @Sendable () async throws -> AsyncThrowingStream<OCRStageUpdate, Error>,
                                within seconds: TimeInterval = 3)
    -> (updates: [OCRStageUpdate], failure: Error?, done: Bool) {
    let sink = StageSink()
    let finished = DispatchSemaphore(value: 0)
    let task = Task.detached {
        do {
            let stream = try await open()
            for try await update in stream {
                sink.addUpdate(update)
            }
        } catch {
            sink.setFailure(error)
        }
        sink.markDone()
        finished.signal()
    }
    _ = finished.wait(timeout: .now() + seconds)
    _ = task
    let snap = sink.snapshot()
    return (snap.updates, snap.failure, snap.done)
}

private func sLineJSON(_ stage: String, ok: Bool = true, text: String = "x", error: String? = nil) -> String {
    var payload: [String: Any] = ["ok": ok, "stage": stage]
    if ok {
        payload["lines"] = [["text": text, "confidence": 0.9, "x": 0.1, "y": 0.2, "w": 0.3, "h": 0.1]]
    } else if let error {
        payload["error"] = error
    }
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return String(decoding: data, as: UTF8.self)
}

private func sWaitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return condition()
}

private func sPIDAlive(_ pid: Int32) -> Bool {
    errno = 0
    return kill(pid, 0) == 0 || errno == EPERM
}

/// 跑 OCR 两段式相关纯逻辑单测，返回失败断言数（0 = 全过）
func runOCRStagedTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 1) 主进程侧状态机 OCRStagedFlow：两段顺序 / 结果交付
    // ============================================================

    // 正常路径：快速先出 → 弹面板（带「正在精确识别…」）；精确后到 → 交给面板替换
    var flow = OCRStagedFlow()
    tb.expectEqual(flow.phase, .waitingFast, "初始等快速档")
    let fast = sResult(["helo"])
    let exact = sResult(["hello"])
    let fastActions = flow.fastArrived(fast)
    tb.expectEqual(fastActions, [.hideHUD, .presentFast(fast)], "快速档到达 → 收 HUD + 立刻弹快速结果面板")
    tb.expectEqual(flow.phase, .showingFast, "快速结果上屏后进入等精确档")
    let accurateActions = flow.accurateArrived(exact)
    tb.expectEqual(accurateActions, [.upgradeToAccurate(exact)], "精确档到达 → 结果交给面板")
    tb.expectEqual(flow.phase, .finished, "交付后终态")
    tb.expect(flow.accurateArrived(sResult(["again"])).isEmpty, "终态后重复/迟到的精确结果丢弃")

    // 重复的快速档只认第一条
    var dupFlow = OCRStagedFlow()
    tb.expectEqual(dupFlow.fastArrived(sResult(["first"])).count, 2, "第一条快速档上屏")
    tb.expect(dupFlow.fastArrived(sResult(["second"])).isEmpty, "重复的快速档忽略")

    // 快速档没认出内容：不弹面板，等精确档直接作为最终结果
    var emptyFastFlow = OCRStagedFlow()
    tb.expect(emptyFastFlow.fastArrived(sResult([])).isEmpty, "快速档没认出东西 → 先不弹面板")
    tb.expectEqual(emptyFastFlow.phase, .waitingFast, "仍等精确档（HUD 不收）")
    tb.expectEqual(emptyFastFlow.accurateArrived(exact), [.hideHUD, .presentAccurate(exact)],
                   "精确档认出文字 → 直接作为最终结果弹面板")
    tb.expectEqual(emptyFastFlow.phase, .finished, "终态")

    // 快速档成功、精确档返回空（没文字）→ 保留快速结果 + 提示，可重试
    var emptyAccurateFlow = OCRStagedFlow()
    _ = emptyAccurateFlow.fastArrived(fast)
    tb.expectEqual(emptyAccurateFlow.accurateArrived(sResult([])),
                   [.keepFastWithNotice(L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                               "Accurate OCR found no text; keeping the fast result"))],
                   "精确档没文字 → 保留快速结果 + 提示")
    tb.expectEqual(emptyAccurateFlow.phase, .fastOnly, "进入仅快速结果（可重试）")
    tb.expect(emptyAccurateFlow.accurateArrived(exact).isEmpty, "fastOnly 后迟到的精确结果忽略")

    // 两段都没结果 → 交付「没有识别到文字」错误
    var allEmptyFlow = OCRStagedFlow()
    tb.expect(allEmptyFlow.fastArrived(sResult([])).isEmpty, "快速档空不弹面板")
    tb.expectEqual(allEmptyFlow.accurateArrived(sResult([])),
                   [.hideHUD, .presentFinalError(L10n.t("没有识别到文字", "No text recognized"))],
                   "两段都没认出东西 → 最终错误「没有识别到文字」")

    // ============================================================
    // MARK: - 2) OCRStagedFlow：快速档失败 / 精确档失败
    // ============================================================

    // 快速档失败：不单独提示，精确档成功照样出结果
    var fastFailFlow = OCRStagedFlow()
    tb.expect(fastFailFlow.fastFailed().isEmpty, "快速档失败不单独提示")
    tb.expectEqual(fastFailFlow.phase, .waitingFast, "继续等精确档")
    tb.expectEqual(fastFailFlow.accurateArrived(exact), [.hideHUD, .presentAccurate(exact)],
                   "快速档失败后精确档成功 → 仍出结果")

    // 精确档失败（已显示快速结果）→ 保留快速结果 + 「精确识别失败：原因」提示
    var accurateFailFlow = OCRStagedFlow()
    _ = accurateFailFlow.fastArrived(fast)
    tb.expectEqual(accurateFailFlow.accurateFailed("超时"),
                   [.keepFastWithNotice(L10n.t("精确识别失败：%@", "Accurate OCR failed: %@", "超时"))],
                   "精确档失败 → 保留快速结果 + 失败提示（带原因）")
    tb.expectEqual(accurateFailFlow.phase, .fastOnly, "失败后进入仅快速结果（可重试）")
    tb.expect(accurateFailFlow.accurateFailed("again").isEmpty, "重复失败不重复提示")
    tb.expect(accurateFailFlow.accurateArrived(exact).isEmpty, "失败后迟到的精确结果忽略")

    // 精确档失败（快速档还没出结果）→ 直接把错误交给上层
    var earlyFailFlow = OCRStagedFlow()
    tb.expectEqual(earlyFailFlow.accurateFailed("子进程被终止"), [.hideHUD, .presentFinalError("子进程被终止")],
                   "两段都没进度时精确档失败 → 最终错误")
    tb.expectEqual(earlyFailFlow.phase, .finished, "终态")

    // ============================================================
    // MARK: - 3) OCRStagedFlow：取消 / 关窗 / 被顶掉（竞态：后到结果丢弃）
    // ============================================================

    // 用户点「取消」（快速结果已上屏）：终止 helper；之后与取消并发的精确结果必须丢弃
    var cancelFlow = OCRStagedFlow()
    _ = cancelFlow.fastArrived(fast)
    tb.expectEqual(cancelFlow.userCancelled(), [.cancelHelper], "取消 → 终止 helper")
    tb.expectEqual(cancelFlow.phase, .fastOnly, "取消后仍是仅快速结果（可重试）")
    tb.expectEqual(cancelFlow.accurateArrived(exact), [], "取消后迟到的精确结果丢弃（不覆盖）")
    tb.expectEqual(cancelFlow.accurateFailed("晚了"), [], "取消后迟到的精确失败也丢弃")
    tb.expect(cancelFlow.userCancelled().isEmpty, "重复取消无副作用")
    tb.expectEqual(cancelFlow.closePanel(), [.discardRetryState], "取消后再关窗 → 丢弃重试状态（不再有 helper 可杀）")
    tb.expect(cancelFlow.closePanel().isEmpty, "重复关窗无副作用")

    // 还没出快速结果就取消
    var cancelEarlyFlow = OCRStagedFlow()
    tb.expectEqual(cancelEarlyFlow.userCancelled(), [.cancelHelper], "快速结果未出时取消 → 终止 helper")
    tb.expectEqual(cancelEarlyFlow.phase, .finished, "未出结果取消 → 终态")
    tb.expectEqual(cancelEarlyFlow.fastArrived(fast), [], "取消后迟到的快速结果也丢弃")
    tb.expectEqual(cancelEarlyFlow.accurateArrived(exact), [], "取消后迟到的精确结果丢弃")

    // 结果面板关闭（精确档还在跑）：终止 helper + 丢弃重试状态；之后到的结果全部丢弃
    var closeFlow = OCRStagedFlow()
    _ = closeFlow.fastArrived(fast)
    tb.expectEqual(closeFlow.closePanel(), [.cancelHelper, .discardRetryState], "关窗 → 杀 helper + 丢重试状态")
    tb.expectEqual(closeFlow.accurateArrived(exact), [], "关窗后精确结果丢弃")
    tb.expect(closeFlow.closePanel().isEmpty, "关窗幂等")
    tb.expect(closeFlow.userCancelled().isEmpty, "关窗后取消无副作用")

    // 精确结果已交付后关窗：只需丢弃重试状态
    var doneFlow = OCRStagedFlow()
    _ = doneFlow.fastArrived(fast)
    _ = doneFlow.accurateArrived(exact)
    tb.expectEqual(doneFlow.closePanel(), [.discardRetryState], "精确结果已交付后关窗 → 只丢重试状态")

    // 还没出结果就关窗
    var closeEarlyFlow = OCRStagedFlow()
    tb.expectEqual(closeEarlyFlow.closePanel(), [.cancelHelper, .discardRetryState], "结果未出时关窗 → 杀 helper")

    // ============================================================
    // MARK: - 4) 面板侧草稿保护 OCRPanelStageState
    // ============================================================

    let payload = OCRPanelStageState.AccuratePayload(text: "Hello, world", linkURL: URL(string: "https://a.example"),
                                                     isBarcode: true, barcodeNotice: "识别到二维码（QR）")

    // 一次性结果（旧的单段路径 / 快速档模式）：任何精确结果 / 点击都不处理
    var single = OCRPanelStageState(twoPhase: false)
    tb.expectEqual(single.mode, .finalResult, "一次性结果初始为终态")
    tb.expectEqual(single.accurateArrived(payload), .ignore, "一次性结果不接晚到的精确结果")
    tb.expectEqual(single.accurateFailed("x"), .ignore, "一次性结果忽略失败通知")
    single.userDidEngage(.selectionChanged)
    tb.expect(!single.userEngaged, "终态下不动草稿标记")
    tb.expectEqual(single.refineTapped(), .none, "终态下「精确识别」无动作")
    tb.expect(!single.userCancelled(), "终态下取消无副作用")

    // 两段式：用户没动过 → 精确结果直接替换
    var panel = OCRPanelStageState(twoPhase: true)
    tb.expectEqual(panel.mode, .awaitingAccurate, "两段式初始等精确档")
    tb.expectEqual(panel.accurateArrived(payload), .apply(payload), "没动过 → 精确结果直接替换")
    tb.expectEqual(panel.mode, .finalResult, "替换后终态")
    tb.expectEqual(panel.accurateArrived(payload), .ignore, "重复精确结果忽略")

    // 三种「用户已经在用快速结果」的交互都触发草稿保护
    for engagement in [OCRPanelStageState.Engagement.selectionChanged, .copied, .translationToggled] {
        var drafted = OCRPanelStageState(twoPhase: true)
        drafted.userDidEngage(engagement)
        tb.expect(drafted.userEngaged, "交互 \(engagement) 记为已动过")
        tb.expectEqual(drafted.accurateArrived(payload), .hold(payload), "\(engagement) 后精确结果先压着不覆盖")
        tb.expectEqual(drafted.mode, .heldAccurate, "\(engagement)：进入「精确结果已就绪待应用」")
        tb.expectEqual(drafted.held, payload, "压着的精确结果保留")
        tb.expectEqual(drafted.accurateArrived(OCRPanelStageState.AccuratePayload(text: "second")), .ignore,
                       "\(engagement)：已压着后不再接新的精确结果")
        tb.expectEqual(drafted.refineTapped(), .applyHeld(payload), "\(engagement)：点「精确识别」应用压着的精确结果")
        tb.expectEqual(drafted.mode, .finalResult, "\(engagement)：应用后终态")
        tb.expectEqual(drafted.refineTapped(), .none, "\(engagement)：已应用后「精确识别」无动作")
    }

    // 动过但精确档没认出文字：不压着（没必要），走「保留快速结果 + 提示」
    var engagedEmpty = OCRPanelStageState(twoPhase: true)
    engagedEmpty.userDidEngage(.copied)
    let emptyDecision = engagedEmpty.accurateArrived(OCRPanelStageState.AccuratePayload(text: ""))
    tb.expectEqual(emptyDecision,
                   .showFastOnly(message: L10n.t("精确识别没有识别到文字，仍显示快速结果",
                                                  "Accurate OCR found no text; keeping the fast result")),
                   "动过但精确结果为空 → 只提示不压着")
    tb.expectEqual(engagedEmpty.mode, .fastOnly, "进入仅快速结果")

    // 精确档失败 → 仅快速结果 + 提示；重试期间用户又动过 → 再压着
    var failed = OCRPanelStageState(twoPhase: true)
    tb.expectEqual(failed.accurateFailed("超时"), .showFastOnly(message: "超时"), "失败 → 保留快速结果 + 提示")
    tb.expectEqual(failed.mode, .fastOnly, "失败后仅快速结果")
    tb.expectEqual(failed.accurateArrived(payload), .ignore, "失败后迟到的精确结果忽略")
    tb.expectEqual(failed.refineTapped(), .requestRetry, "点「精确识别」→ 请求重试")
    tb.expectEqual(failed.mode, .awaitingAccurate, "重试进入等待态")
    tb.expectEqual(failed.refineTapped(), .none, "等待中再点「精确识别」无动作")
    failed.userDidEngage(.selectionChanged)
    tb.expectEqual(failed.accurateArrived(payload), .hold(payload), "重试等待期间用户又选中文字 → 仍先压着")

    // 失败前动过：点重试会清掉「动过」标记（用户明确要求替换），重试结果直接应用
    var retryReset = OCRPanelStageState(twoPhase: true)
    retryReset.userDidEngage(.selectionChanged)
    tb.expectEqual(retryReset.accurateFailed("失败"), .showFastOnly(message: "失败"), "失败仍然只提示")
    tb.expectEqual(retryReset.refineTapped(), .requestRetry, "点「精确识别」重试")
    tb.expectEqual(retryReset.accurateArrived(payload), .apply(payload), "重试前点过重试 → 重试结果直接应用")

    // 用户取消：停止等待，保留快速结果；之后迟到的精确结果忽略；可重试
    var cancelled = OCRPanelStageState(twoPhase: true)
    tb.expect(cancelled.userCancelled(), "等待中取消生效")
    tb.expectEqual(cancelled.mode, .fastOnly, "取消后仅快速结果")
    tb.expect(!cancelled.userCancelled(), "重复取消无效")
    tb.expectEqual(cancelled.accurateArrived(payload), .ignore, "取消后迟到的精确结果忽略")
    tb.expectEqual(cancelled.refineTapped(), .requestRetry, "取消后点「精确识别」→ 重试")

    // 取消后重试成功但为空 → 仍提示
    var retryEmpty = OCRPanelStageState(twoPhase: true)
    _ = retryEmpty.userCancelled()
    _ = retryEmpty.refineTapped()
    if case .showFastOnly = retryEmpty.accurateArrived(OCRPanelStageState.AccuratePayload(text: "")) {
        tb.expect(true, "重试后精确结果仍为空 → 提示")
    } else {
        tb.expect(false, "重试后精确结果为空应提示")
    }

    // ============================================================
    // MARK: - 5) 两段式协议：请求 / 阶段响应 / 取消控制 / 增量切行
    // ============================================================

    let stageOptions = OCROptions(languages: ["zh-Hans", "en-US"], level: .accurate,
                                  usesLanguageCorrection: false, automaticallyDetectsLanguage: true,
                                  minimumTextHeight: 0.02)
    let oneShot = OCRHelper.makeRequest(inputPath: "/tmp/a.png", options: stageOptions)
    tb.expect(oneShot.twoPhase == nil, "一次性请求不带 twoPhase（旧 JSON 形状不变）")
    let rawOneShot = try! JSONEncoder().encode(oneShot)
    tb.expect(!String(decoding: rawOneShot, as: UTF8.self).contains("twoPhase"), "一次性请求 JSON 里没有 twoPhase 键")
    tb.expect(!String(decoding: rawOneShot, as: UTF8.self).contains("stage"), "一次性请求 JSON 里没有 stage 键")

    let stagedRequest = OCRHelper.makeRequest(inputPath: "/tmp/a.png", options: stageOptions, twoPhase: true)
    tb.expectEqual(stagedRequest.twoPhase, true, "两段式请求带 twoPhase = true")
    let stagedRaw = OCRHelper.makeRawRequest(inputPath: "/tmp/a.rgba", options: stageOptions,
                                             width: 2, height: 2, bytesPerRow: 8, twoPhase: true)
    tb.expectEqual(stagedRaw.twoPhase, true, "两段式原始 RGBA 请求也带 twoPhase")
    tb.expectEqual(OCRHelper.options(from: stagedRequest).level, .accurate, "两段式请求选项仍是精确档（helper 自己降级第一段）")

    // 旧请求（没有 twoPhase 字段）照样能解码（向后兼容）
    let legacyJSON = Data(#"{"inputPath":"/tmp/a.png","level":"accurate","usesLanguageCorrection":true,"automaticallyDetectsLanguage":true,"languages":["en-US"],"minimumTextHeight":0,"detectBarcodes":true}"#.utf8)
    if let legacyRequest = try? JSONDecoder().decode(OCRHelper.Request.self, from: legacyJSON) {
        tb.expect(legacyRequest.twoPhase == nil, "旧请求缺 twoPhase → nil（一次性）")
    } else {
        tb.expect(false, "旧请求 JSON 应能解码（缺 twoPhase）")
    }
    if let stagedDecoded = try? JSONDecoder().decode(OCRHelper.Request.self, from: JSONEncoder().encode(stagedRequest)) {
        tb.expectEqual(stagedDecoded.twoPhase, true, "两段式请求 JSON 往返")
    } else {
        tb.expect(false, "两段式请求 JSON 往返失败")
    }

    // 阶段响应：一行一条（换行结尾），解码后 stage / ok / lines / barcodes / error 都对
    let fastLines = [sLine("快速")]
    let fastBarcodes = [sBarcode("https://example.com/qr")]
    let fastLineData = OCRHelper.encodeStageResponse(stage: .fast, lines: fastLines, barcodes: fastBarcodes)
    tb.expectEqual(fastLineData.last, 0x0A, "阶段响应以换行结尾（JSON Lines）")
    let fastDecoded = OCRHelper.decodeStageLine(fastLineData)
    tb.expectEqual(fastDecoded?.stage, .fast, "解码出 fast 阶段")
    tb.expectEqual(fastDecoded?.ok, true, "成功响应 ok")
    tb.expectEqual(fastDecoded?.lines.count, 1, "行数")
    tb.expectEqual(fastDecoded?.lines.first?.text, "快速", "行文本")
    tb.expectEqual(fastDecoded?.barcodes.first?.payload, "https://example.com/qr", "条码内容")

    let accurateLineData = OCRHelper.encodeStageResponse(stage: .accurate, lines: [sLine("精确")])
    let accurateDecoded = OCRHelper.decodeStageLine(accurateLineData)
    tb.expectEqual(accurateDecoded?.stage, .accurate, "解码出 accurate 阶段")
    tb.expectEqual(accurateDecoded?.lines.first?.text, "精确", "精确阶段文本")
    tb.expectEqual(accurateDecoded?.barcodes.count, 0, "精确阶段没有条码")

    let fastFailData = OCRHelper.encodeStageFailure(stage: .fast, message: "快速档炸了")
    let fastFailDecoded = OCRHelper.decodeStageLine(fastFailData)
    tb.expectEqual(fastFailDecoded?.stage, .fast, "失败响应仍带阶段")
    tb.expectEqual(fastFailDecoded?.ok, false, "失败响应 ok = false")
    tb.expectEqual(fastFailDecoded?.error, "快速档炸了", "失败响应带原因")

    // 旧式一次性响应（无 stage）：解码按精确档（向后兼容）
    let legacyResponse = OCRHelper.encodeResponse(lines: [sLine("旧")])
    let legacyDecoded = OCRHelper.decodeStageLine(legacyResponse)
    tb.expectEqual(legacyDecoded?.stage, .accurate, "无 stage 的旧响应按精确档")
    tb.expectEqual(legacyDecoded?.lines.first?.text, "旧", "旧响应文本")

    tb.expect(OCRHelper.decodeStageLine(Data()) == nil, "空行 → nil")
    tb.expect(OCRHelper.decodeStageLine(Data("not json".utf8)) == nil, "坏行 → nil")

    // 阶段消息 → 客户端阶段更新（纯映射）
    let mappedFast = VisionOCRRecognizer.stageUpdate(from: OCRHelper.StageMessage(
        stage: .fast, ok: true, lines: [sLine("a")], barcodes: [], error: nil))
    tb.expectEqual(mappedFast.stage, .fast, "映射保留 fast 阶段")
    tb.expectEqual(mappedFast.result?.lines.first?.text, "a", "映射保留文本")
    tb.expect(!mappedFast.isFailure, "成功映射不算失败")
    let mappedFail = VisionOCRRecognizer.stageUpdate(from: OCRHelper.StageMessage(
        stage: .accurate, ok: false, lines: [], barcodes: [], error: "坏了"))
    tb.expectEqual(mappedFail.stage, .accurate, "映射保留 accurate 阶段")
    tb.expect(mappedFail.result == nil && mappedFail.failureMessage == "坏了", "失败映射带原因")
    tb.expect(mappedFail.isFailure, "失败映射 isFailure")
    let mappedNoError = VisionOCRRecognizer.stageUpdate(from: OCRHelper.StageMessage(
        stage: .fast, ok: false, lines: [], barcodes: [], error: nil))
    tb.expect(mappedNoError.failureMessage == L10n.t("未知错误", "Unknown error"), "缺原因时回退「未知错误」")

    // 增量切行：一条拆三段 / 一次多条 / 无换行残留 flush
    var buffer = OCRHelper.LineBuffer()
    let fastCut = fastLineData.count / 2
    buffer.append(fastLineData.prefix(fastCut))
    tb.expect(buffer.nextLine() == nil, "半行不吐")
    buffer.append(fastLineData.dropFirst(fastCut))
    tb.expectEqual(OCRHelper.decodeStageLine(buffer.nextLine() ?? Data())?.stage, .fast, "前两段凑出第一行")
    tb.expect(buffer.nextLine() == nil, "第一行取完没剩")
    let accurateCut = accurateLineData.count / 2
    buffer.append(accurateLineData.prefix(accurateCut))
    tb.expect(buffer.nextLine() == nil, "第二行还差一截")
    buffer.append(accurateLineData.dropFirst(accurateCut))
    tb.expectEqual(OCRHelper.decodeStageLine(buffer.nextLine() ?? Data())?.stage, .accurate, "第三段凑齐第二行")
    tb.expect(buffer.nextLine() == nil, "取完没剩")
    // 一次喂多行：按顺序逐条吐出
    buffer.append(fastLineData + accurateLineData)
    tb.expectEqual(OCRHelper.decodeStageLine(buffer.nextLine() ?? Data())?.stage, .fast, "一次喂多行：先吐 fast")
    tb.expectEqual(OCRHelper.decodeStageLine(buffer.nextLine() ?? Data())?.stage, .accurate, "一次喂多行：再吐 accurate")
    tb.expect(buffer.nextLine() == nil, "多行取完没剩")

    var flushBuffer = OCRHelper.LineBuffer()
    flushBuffer.append(Data("tail-no-newline".utf8))
    tb.expect(flushBuffer.nextLine() == nil, "没有换行时 nextLine 不出")
    tb.expectEqual(flushBuffer.flush().map { String(decoding: $0, as: UTF8.self) }, "tail-no-newline",
                   "EOF 时 flush 吐出没有换行结尾的残留")
    tb.expect(flushBuffer.flush() == nil, "flush 后清空")

    // 取消控制行：只认 {"cancel":true}；其它行 / 坏行不算
    tb.expectEqual(OCRHelper.cancelControlLine.last, 0x0A, "取消控制行以换行结尾")
    tb.expect(OCRHelper.isCancelControl(line: Data("{\"cancel\":true}".utf8)), "识别取消控制行")
    tb.expect(OCRHelper.isCancelControl(line: OCRHelper.cancelControlLine.dropLast()), "去掉换行也认")
    tb.expect(!OCRHelper.isCancelControl(line: Data("{\"cancel\":false}".utf8)), "cancel=false 不算取消")
    tb.expect(!OCRHelper.isCancelControl(line: Data("garbage".utf8)), "坏行不算取消")
    tb.expect(!OCRHelper.isCancelControl(line: Data()), "空行不算取消")

    // 子进程侧 stdin 取消监视（真实管道）：取消行 / 拆包取消行 / 其它行忽略 / EOF
    func pipePair() -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        pipe(&fds)
        return (fds[0], fds[1])
    }
    do {
        let p = pipePair()
        let payload = OCRHelper.cancelControlLine
        payload.withUnsafeBytes { _ = write(p.write, $0.baseAddress, $0.count) }
        close(p.write)
        tb.expectEqual(OCRHelper.watchStdinForCancel(fd: p.read), .cancelled, "stdin 收到取消控制行 → cancelled")
        close(p.read)
    }
    do {
        let p = pipePair()
        let line = OCRHelper.cancelControlLine
        let payload = Data("{\"hello\":1}\n".utf8) + line.prefix(4)
        payload.withUnsafeBytes { _ = write(p.write, $0.baseAddress, $0.count) }
        let rest = line.dropFirst(4)
        rest.withUnsafeBytes { _ = write(p.write, $0.baseAddress, $0.count) }
        close(p.write)
        tb.expectEqual(OCRHelper.watchStdinForCancel(fd: p.read), .cancelled, "无关行忽略 + 取消行拆两段写出仍识别")
        close(p.read)
    }
    do {
        let p = pipePair()
        let payload = Data("{\"hello\":1}\n".utf8)
        payload.withUnsafeBytes { _ = write(p.write, $0.baseAddress, $0.count) }
        close(p.write)
        tb.expectEqual(OCRHelper.watchStdinForCancel(fd: p.read), .eof, "stdin 关闭（EOF）→ eof（也按取消收尾）")
        close(p.read)
    }

    // ============================================================
    // MARK: - 6) 合并 perform：计划 + 条码映射与旧实现等价
    // ============================================================

    tb.expectEqual(OCRHelper.recognitionKind(detectBarcodes: true), .textAndBarcodeCombined,
                   "要检测条码 → 文字与条码合并在同一次 perform")
    tb.expectEqual(OCRHelper.recognitionKind(detectBarcodes: false), .textOnly, "不检测条码 → 只跑文字")
    tb.expectEqual(OCRHelper.combinedFallbackSteps, [.textOnly, .barcodeOnly],
                   "合并 perform 失败时回退顺序：先文字单独跑，再条码单独跑")

    // 条码映射：按检测顺序，跳过空 payload，按 payload 去重（保留首次出现），坐标 / 码制原样带入
    let box1 = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
    let box2 = CGRect(x: 0.5, y: 0.6, width: 0.1, height: 0.1)
    let raw = [
        OCRHelper.RawBarcode(payload: nil, symbology: "VNBarcodeSymbologyQR", boundingBox: box1),
        OCRHelper.RawBarcode(payload: "", symbology: "VNBarcodeSymbologyQR", boundingBox: box1),
        OCRHelper.RawBarcode(payload: "https://a.example", symbology: "VNBarcodeSymbologyQR", boundingBox: box1),
        OCRHelper.RawBarcode(payload: "6901234567892", symbology: "VNBarcodeSymbologyEAN13", boundingBox: box2),
        OCRHelper.RawBarcode(payload: "https://a.example", symbology: "VNBarcodeSymbologyQR", boundingBox: box2)
    ]
    let mapped = OCRHelper.barcodes(fromRaw: raw)
    tb.expectEqual(mapped.count, 2, "条码去重后剩 2 个")
    tb.expectEqual(mapped[0].payload, "https://a.example", "第一个条码按出现顺序")
    tb.expectEqual(mapped[0].symbology, "VNBarcodeSymbologyQR", "码制原样带入")
    tb.expectEqual(mapped[0].boundingBox, box1, "坐标取首次出现的框")
    tb.expectEqual(mapped[1].payload, "6901234567892", "第二个条码不同 payload")
    tb.expectEqual(mapped[1].symbology, "VNBarcodeSymbologyEAN13", "第二个码制原样带入")
    // 与旧实现（逐个 append + seen 去重）逐条等价
    var legacySeen = Set<String>()
    var legacyOut: [OCRBarcode] = []
    for item in raw {
        guard let payload = item.payload, !payload.isEmpty, legacySeen.insert(payload).inserted else { continue }
        legacyOut.append(OCRBarcode(payload: payload, symbology: item.symbology, boundingBox: item.boundingBox))
    }
    tb.expectEqual(mapped, legacyOut, "合并路径的条码映射与旧串行实现逐条一致（顺序 / 去重 / 框 / 码制）")
    tb.expectEqual(OCRHelper.barcodes(fromRaw: []).count, 0, "没有条码 → 空")

    // ============================================================
    // MARK: - 7) helper 两段流程 runTwoPhase（注入假识别）
    // ============================================================

    let workDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-staged-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    let inputURL = workDir.appendingPathComponent("input.rgba")
    let rgbaBytes = Data([UInt8](repeating: 128, count: 2 * 2 * 4))
    try? rgbaBytes.write(to: inputURL)
    let stagedInputRequest = OCRHelper.makeRawRequest(inputPath: inputURL.path, options: stageOptions,
                                                      width: 2, height: 2, bytesPerRow: 8, twoPhase: true)

    // 两段都成功：先 fast 后 accurate 各一行；两段才返回；选项分别 fast / accurate；返回 0
    var emitted: [Data] = []
    var seenLevels: [OCRRecognitionLevel] = []
    var seenLanguages: [[String]] = []
    let bothOK = OCRHelper.runTwoPhase(request: stagedInputRequest, emit: { emitted.append($0) }, recognize: { _, options in
        seenLevels.append(options.level)
        seenLanguages.append(options.languages)
        return options.level == .fast ? sDecoded(["快"]) : sDecoded(["精"], barcodes: [sBarcode("p")])
    })
    tb.expectEqual(bothOK, 0, "两段都成功 → 返回 0")
    tb.expectEqual(emitted.count, 2, "两段各写一行（不会第一段吐完就退）")
    tb.expectEqual(seenLevels, [.fast, .accurate], "先快速档再精确档")
    tb.expectEqual(seenLanguages, [["zh-Hans", "en-US"], ["zh-Hans", "en-US"]], "两段都带请求里的语言")
    let firstEmitted = OCRHelper.decodeStageLine(emitted[0])
    let secondEmitted = OCRHelper.decodeStageLine(emitted[1])
    tb.expectEqual(firstEmitted?.stage, .fast, "第一行是 fast")
    tb.expectEqual(firstEmitted?.lines.first?.text, "快", "第一行是快速结果")
    tb.expectEqual(secondEmitted?.stage, .accurate, "第二行是 accurate")
    tb.expectEqual(secondEmitted?.lines.first?.text, "精", "第二行是精确结果")
    tb.expectEqual(secondEmitted?.barcodes.first?.payload, "p", "第二行带条码")

    // 快速档失败：仍写 fast 失败行，接着照常跑精确档并成功（返回 0）
    var fastFailEmitted: [Data] = []
    let fastFailStatus = OCRHelper.runTwoPhase(request: stagedInputRequest, emit: { fastFailEmitted.append($0) }, recognize: { _, options in
        if options.level == .fast { throw OCRError.recognitionFailed("快速档失败原因") }
        return sDecoded(["精"])
    })
    tb.expectEqual(fastFailStatus, 0, "快速档失败但精确档成功 → 返回 0")
    tb.expectEqual(fastFailEmitted.count, 2, "快速档失败也写一行（失败原因给主进程）、精确档继续写")
    let fastFailStage = OCRHelper.decodeStageLine(fastFailEmitted[0])
    tb.expectEqual(fastFailStage?.stage, .fast, "第一行标 fast")
    tb.expectEqual(fastFailStage?.ok, false, "快速档失败行 ok = false")
    tb.expectEqual(fastFailStage?.error, OCRError.recognitionFailed("快速档失败原因").errorDescription,
                   "快速档失败行带原因（与旧的一次性失败文案同形）")
    tb.expectEqual(OCRHelper.decodeStageLine(fastFailEmitted[1])?.ok, true, "第二行精确档照常成功")

    // 精确档失败：先写 fast 成功行，再写 accurate 失败行（返回 1）——第一段结果不丢
    var accurateFailEmitted: [Data] = []
    let accurateFailStatus = OCRHelper.runTwoPhase(request: stagedInputRequest, emit: { accurateFailEmitted.append($0) }, recognize: { _, options in
        if options.level == .accurate { throw OCRError.recognitionFailed("精确档失败原因") }
        return sDecoded(["快"])
    })
    tb.expectEqual(accurateFailStatus, 1, "精确档失败 → 返回 1")
    tb.expectEqual(accurateFailEmitted.count, 2, "两行都写出")
    tb.expectEqual(OCRHelper.decodeStageLine(accurateFailEmitted[0])?.ok, true, "第一行快速档结果已写出")
    let accurateFailLine = OCRHelper.decodeStageLine(accurateFailEmitted[1])
    tb.expectEqual(accurateFailLine?.stage, .accurate, "第二行标 accurate")
    tb.expectEqual(accurateFailLine?.ok, false, "第二行 ok = false")
    tb.expectEqual(accurateFailLine?.error, OCRError.recognitionFailed("精确档失败原因").errorDescription,
                   "第二行带原因（与旧的一次性失败文案同形）")

    // 输入图读不出来：只写一条 accurate 失败行，返回 1，不调识别
    var badImageEmitted: [Data] = []
    var badImageCalls = 0
    var badRequest = stagedInputRequest
    badRequest.inputPath = workDir.appendingPathComponent("missing.rgba").path
    let badImageStatus = OCRHelper.runTwoPhase(request: badRequest, emit: { badImageEmitted.append($0) }, recognize: { _, _ in
        badImageCalls += 1
        return sDecoded(["x"])
    })
    tb.expectEqual(badImageStatus, 1, "输入图加载失败 → 返回 1")
    tb.expectEqual(badImageEmitted.count, 1, "只写一条失败响应")
    tb.expectEqual(OCRHelper.decodeStageLine(badImageEmitted[0])?.stage, .accurate, "失败行标 accurate")
    tb.expectEqual(badImageCalls, 0, "输入图失败不调识别")
    try? FileManager.default.removeItem(at: workDir)

    // ============================================================
    // MARK: - 8) 两段式 helper 进程管理（/bin/sh 假 helper）
    // ============================================================

    // 逐行流：两行按顺序到达、全部读完流正常结束（两段都跑完才退）
    do {
        let script = "printf '%s\\n' '\(sLineJSON("fast", text: "F"))'; sleep 0.05; printf '%s\\n' '\(sLineJSON("accurate", text: "A"))'"
        let stream = VisionOCRRecognizer.runStagedHelper(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                          arguments: ["-c", script], timeout: 5)
        let out = sConsumeMessages(stream)
        tb.expect(out.done, "两行流正常结束")
        tb.expect(out.failure == nil, "两行流不报错")
        tb.expectEqual(out.messages.map(\.stage), [.fast, .accurate], "按写出顺序收到 fast → accurate")
        tb.expectEqual(out.messages.first?.lines.first?.text, "F", "第一条文本")
        tb.expectEqual(out.messages.last?.lines.first?.text, "A", "第二条文本")
    }

    // 假 helper：一行坏 JSON 混在中间 → 跳过坏行，后面的好行照常收到
    do {
        let script = "printf 'garbage\\n%s\\n%s\\n' '\(sLineJSON("fast", text: "F"))' '\(sLineJSON("accurate", text: "A"))'"
        let stream = VisionOCRRecognizer.runStagedHelper(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                          arguments: ["-c", script], timeout: 5)
        let out = sConsumeMessages(stream)
        tb.expect(out.failure == nil, "坏行跳过不报错")
        tb.expectEqual(out.messages.count, 2, "坏行不影响后面两行")
        tb.expectEqual(out.messages.map(\.stage), [.fast, .accurate], "坏行后阶段顺序不变")
    }

    // 只回了快速档就退出（缺精确档）→ 流报错（终止文案）
    do {
        let script = "printf '%s\\n' '\(sLineJSON("fast", text: "F"))'"
        let stream = VisionOCRRecognizer.runStagedHelper(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                          arguments: ["-c", script], timeout: 5)
        let out = sConsumeMessages(stream)
        tb.expectEqual(out.messages.count, 1, "只收到快速档一条")
        if case OCRError.recognitionFailed(let message)? = out.failure as? OCRError {
            tb.expectEqual(message, L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."),
                           "缺精确档退出 → 终止文案失败")
        } else {
            tb.expect(false, "缺精确档退出应抛 OCRError")
        }
    }

    // 什么都没输出就退出 → 报「没有输出（状态 7）」
    do {
        let stream = VisionOCRRecognizer.runStagedHelper(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                          arguments: ["-c", "exit 7"], timeout: 5)
        let out = sConsumeMessages(stream)
        tb.expectEqual(out.messages.count, 0, "没有消息")
        if case OCRError.recognitionFailed(let message)? = out.failure as? OCRError {
            tb.expect(message.contains("7"), "无输出失败带退出状态：\(message)")
        } else {
            tb.expect(false, "无输出应抛 recognitionFailed")
        }
    }

    // 超时：到点杀 helper（带终止文案），不挂死
    do {
        let stream = VisionOCRRecognizer.runStagedHelper(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                          arguments: ["-c", "sleep 10"], timeout: 0.2)
        let out = sConsumeMessages(stream, within: 4)
        tb.expect(out.done, "超时后流结束（不挂死）")
        if case OCRError.recognitionFailed(let message)? = out.failure as? OCRError {
            tb.expectEqual(message, L10n.t("文字识别子进程被终止。", "The OCR helper was terminated."),
                           "超时报终止文案")
        } else {
            tb.expect(false, "超时应抛 OCRError")
        }
        tb.expect(out.elapsed < 2.5, "超时及时返回（\(out.elapsed)s）")
    }

    // 取消（消费任务在收到快速档后取消）：流快速结束，helper 子进程被杀掉（不等它自己睡完）
    let cancelPIDFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("tshot-ocr-staged-pid-\(UUID().uuidString).txt")
    do {
        let script = "echo $$ > \"$1\"; printf '%s\\n' '\(sLineJSON("fast", text: "F"))'; sleep 20"
        let stream = VisionOCRRecognizer.runStagedHelper(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script, "sh", cancelPIDFile.path], timeout: 30)
        let out = sConsumeMessages(stream, cancelAfterFirst: true, within: 4)
        tb.expect(out.done, "取消后消费端及时结束")
        tb.expectEqual(out.messages.count, 1, "取消前收到快速档一条")
        tb.expect(out.elapsed < 2.5, "取消及时返回（\(out.elapsed)s）")
        let pid = (try? String(contentsOf: cancelPIDFile, encoding: .utf8))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { Int32($0) }
        if let pid {
            tb.expect(sWaitUntil(2) { !sPIDAlive(pid) }, "取消后 helper 子进程被终止（pid \(pid)）")
        } else {
            tb.expect(false, "未拿到假 helper 的 pid")
        }
        try? FileManager.default.removeItem(at: cancelPIDFile)
    }

    // stagedUpdates：阶段消息映射成 OCRStageUpdate，结束后清掉工作目录（取消路径也清）
    do {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-ocr-staged-work-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = "printf '%s\\n%s\\n' '\(sLineJSON("fast", text: "F"))' '\(sLineJSON("accurate", text: "A"))'"
        let updates = VisionOCRRecognizer.stagedUpdates(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                        arguments: ["-c", script], timeout: 5, workDir: dir)
        let out = sConsumeUpdates(updates)
        tb.expect(out.failure == nil, "stagedUpdates 正常结束")
        tb.expectEqual(out.updates.map(\.stage), [.fast, .accurate], "stagedUpdates 保留阶段顺序")
        tb.expectEqual(out.updates.last?.result?.lines.first?.text, "A", "stagedUpdates 带文本")
        tb.expect(sWaitUntil(2) { !FileManager.default.fileExists(atPath: dir.path) },
                  "流结束后清掉工作目录")
    }
    do {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tshot-ocr-staged-work-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = "printf '%s\\n' '\(sLineJSON("fast", text: "F"))'; sleep 20"
        do {
            // 拿到流但不消费、直接放手：流的 termination 取消 helper 并清理目录
            let updates = VisionOCRRecognizer.stagedUpdates(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                                            arguments: ["-c", script], timeout: 30, workDir: dir)
            _ = updates
        }
        tb.expect(sWaitUntil(3) { !FileManager.default.fileExists(atPath: dir.path) },
                  "流被丢弃 / 取消时也清掉工作目录")
    }

    // ============================================================
    // MARK: - 9) OCRService / OCRRecognizing：两段入口与降级实现
    // ============================================================

    do {
        // 默认实现：只实现 recognizeText → recognizeStages 只产出一条 accurate 更新
        let service = OCRService(recognizer: StagedOneShotMock())
        let image = sMakeImage()
        let stages = sConsumeUpdatesRaw {
            try await service.recognizeStages(in: image)
        }
        tb.expect(stages.failure == nil, "默认两段实现（只有 recognizeText）不报错")
        tb.expectEqual(stages.updates.map(\.stage), [.accurate], "默认实现降级为一条 accurate 更新")
        tb.expectEqual(stages.updates.first?.result?.lines.first?.text, "mock", "默认实现带上一次性结果")

        // 校验：依赖不满足 / 引擎不可用 → 开流前就抛（不开流）
        let blocked = OCRService(recognizer: StagedOneShotMock(), dependencyFailure: { "请先升级 macOS" })
        switch oAwaitStaged({ try await blocked.recognizeStages(in: image) }) {
        case .success:
            tb.expect(false, "依赖不满足不该开流")
        case .failure(let error):
            tb.expectEqual(error as? OCRError, .dependencyRequirementUnmet("请先升级 macOS"),
                           "依赖不满足抛 dependencyRequirementUnmet")
        }
        let unavailable = OCRService(recognizer: StagedOneShotMock(isAvailable: false))
        switch oAwaitStaged({ try await unavailable.recognizeStages(in: image) }) {
        case .success:
            tb.expect(false, "引擎不可用不该开流")
        case .failure(let error):
            tb.expectEqual(error as? OCRError, .engineUnavailable("mock"), "引擎不可用抛 engineUnavailable")
        }
    }

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if tb.failures == 0 {
        print("✅ OCR 两段式（OCRStagedTests） \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCR 两段式（OCRStagedTests） \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}

/// 同步桥接一个 async throws 闭包（测试用）
private func oAwaitStaged<T>(_ operation: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<T, Error>!
    Task.detached {
        do { result = .success(try await operation()) }
        catch { result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return result
}
