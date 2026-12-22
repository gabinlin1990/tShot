import CoreGraphics
import CoreText
import Foundation
import Vision

/// Vision 引擎（VNRecognizeTextRequest）：本地离线、无需额外权限。
/// 依赖库：Vision.framework（系统自带）；最低系统版本：macOS 14.0（见 `OCRDependency`）。
/// 版本不够时 `OCRService` 在调用前抛 `OCRError.dependencyRequirementUnmet`，由界面提示用户升级。
/// Vision 的 recognize 是同步阻塞调用，这里丢到后台队列再桥回 async；
/// 以后换成 macOS 15+ 原生 async 的 `RecognizeTextRequest` 只需改这个文件。
struct VisionOCRRecognizer: OCRRecognizing {
    let name = "vision"

    /// VNRecognizeTextRequest 从 macOS 10.15 起就有；当前实现依赖 macOS 14.0+ 部署能力
    var isAvailable: Bool { OCRDependency.isSupported() }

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

    /// 预热：拿一张画了一行字的小图跑一次「精确」识别。
    /// Vision 的模型是懒加载的，新系统的第一次精确识别还会触发系统一次性的 ANE 模型编译
    /// （实测十几到几十秒）；提前在后台跑掉，用户第一次按 OCR 就不用等。
    /// 用带字的小图而不是空白图：空白图可能走不到完整的语言模型加载路径。
    func warmUp(options: OCROptions) {
        guard isAvailable, let image = Self.warmUpImage() else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = options.usesLanguageCorrection
        request.automaticallyDetectsLanguage = options.automaticallyDetectsLanguage
        if !options.languages.isEmpty {
            request.recognitionLanguages = options.languages
        }
        request.minimumTextHeight = options.minimumTextHeight
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
    }

    /// 预热用的小图：白底黑字，一行中英文（只走 CoreGraphics / CoreText，不依赖 AppKit）
    private static func warmUpImage() -> CGImage? {
        let width = 320, height = 96
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 30, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ]
        guard let attributed = CFAttributedStringCreate(nil, "tShot warm up 预热 123" as CFString,
                                                        attributes as CFDictionary) else { return nil }
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.textPosition = CGPoint(x: 12, y: 34)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }
}
