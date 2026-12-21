import CoreGraphics
import Vision

/// Vision 引擎（VNRecognizeTextRequest）：本地离线、无需额外权限，macOS 14+ 都能用。
/// Vision 的 recognize 是同步阻塞调用，这里丢到后台队列再桥回 async；
/// 以后换成 macOS 15+ 原生 async 的 `RecognizeTextRequest` 只需改这个文件。
struct VisionOCRRecognizer: OCRRecognizing {
    let name = "vision"

    /// VNRecognizeTextRequest 从 macOS 10.15 起就有，部署目标是 macOS 14+，恒可用
    var isAvailable: Bool { true }

    func recognizeText(in image: CGImage, options: OCROptions) async throws -> OCRResult {
        try Task.checkCancellation()

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = options.level == .accurate ? .accurate : .fast
                request.usesLanguageCorrection = options.usesLanguageCorrection
                request.automaticallyDetectsLanguage = options.automaticallyDetectsLanguage
                if !options.languages.isEmpty {
                    request.recognitionLanguages = options.languages
                }
                request.minimumTextHeight = options.minimumTextHeight

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let lines: [OCRTextLine] = (request.results ?? []).compactMap { observation in
                        guard let candidate = observation.topCandidates(1).first else { return nil }
                        let box = observation.boundingBox
                        return OCRTextLine(
                            text: candidate.string,
                            confidence: candidate.confidence,
                            boundingBox: CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
                        )
                    }
                    continuation.resume(returning: OCRResult(lines: lines, engine: "vision"))
                } catch {
                    continuation.resume(throwing: OCRError.recognitionFailed(error.localizedDescription))
                }
            }
        }
    }
}
