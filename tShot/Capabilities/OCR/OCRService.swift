import CoreGraphics
import Foundation

/// OCR 能力层入口：App 里只碰它，不直接 import Vision。
/// 默认用 Vision 本地引擎；写单测或以后换引擎时注入别的 OCRRecognizing 即可。
struct OCRService: Sendable {
    var recognizer: any OCRRecognizing
    /// 平台依赖检查（默认按当前 macOS 版本判断；单测可注入不满足的情况）
    var dependencyFailure: @Sendable () -> String? = { OCRDependency.unsupportedMessage() }

    /// App 里用的那一份（本地离线 Vision）
    static let live = OCRService(recognizer: VisionOCRRecognizer())

    /// 依赖是否满足且引擎可用（调用入口可先看它，提前给提示）
    var isAvailable: Bool {
        dependencyFailure() == nil && recognizer.isAvailable
    }

    /// 识别一张图里的文字。调用方通常传的是「裁剪后的选区图」。
    /// - 依赖库 / 系统版本不满足 → 抛 OCRError.dependencyRequirementUnmet（带升级提示）
    /// - 没识别到文字 → 返回 lines 为空的结果（text == ""）
    /// - 图不合法 / 引擎不可用 / 识别失败 → 抛 OCRError
    /// - 任务被取消 → 抛 CancellationError
    func recognizeText(in image: CGImage, options: OCROptions = .default) async throws -> OCRResult {
        guard !Task.isCancelled else { throw CancellationError() }
        if let message = dependencyFailure() {
            throw OCRError.dependencyRequirementUnmet(message)
        }
        guard image.width > 0, image.height > 0 else { throw OCRError.invalidImage }
        guard recognizer.isAvailable else {
            throw OCRError.engineUnavailable(recognizer.name)
        }
        return try await recognizer.recognizeText(in: image, options: options)
    }
}
