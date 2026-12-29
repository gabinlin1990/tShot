import CoreGraphics

/// OCR 能力接口：App 的业务/UI 只依赖这个协议 + OCRModels 里的纯数据。
/// 具体引擎（Vision 等）藏在实现里；以后换引擎（macOS 15+ 的 RecognizeTextRequest、
/// VisionKit、在线 OCR、单测 mock）只需要换一个实现文件，调用方不用动。
protocol OCRRecognizing: Sendable {
    /// 引擎名（会写进 OCRResult.engine，便于调试和排查）
    var name: String { get }

    /// 当前系统/这台机器上是否可用
    var isAvailable: Bool { get }

    /// 识别整张图里的文字。
    /// 约定：没识别到文字时返回 `lines` 为空的结果，不抛错；真正失败才抛 `OCRError`。
    func recognizeText(in image: CGImage, options: OCROptions) async throws -> OCRResult

    /// 两段式识别（先快速档 `.fast`、再精确档 `.accurate`，各产出一条 `OCRStageUpdate`）。
    /// - 约定：每个阶段最多一条更新；某段失败只体现在那一条 `failureMessage` 上（另一段照常）；
    ///   整体失败（引擎起不来 / 依赖不满足 / 被取消）才让流抛出。
    /// - 取消消费任务 / 中止迭代 → 引擎应尽快终止底层工作（Vision 引擎会立刻结束 helper 子进程）。
    /// - 默认实现退化为一次性 `recognizeText`：只产出一条 `.accurate`（或抛出），给 mock / 简单引擎用。
    func recognizeStages(in image: CGImage, options: OCROptions) async throws -> AsyncThrowingStream<OCRStageUpdate, Error>
}

extension OCRRecognizing {
    func recognizeStages(in image: CGImage, options: OCROptions) async throws -> AsyncThrowingStream<OCRStageUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await recognizeText(in: image, options: options)
                    continuation.yield(OCRStageUpdate(stage: .accurate, result: result, failureMessage: nil))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
