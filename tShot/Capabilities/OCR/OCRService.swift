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

    /// 预热引擎（同步阻塞）：交给调用方的后台队列执行
    func warmUp(options: OCROptions = .default, queue: DispatchQueue = .global(qos: .utility)) {
        guard isAvailable else { return }
        let recognizer = recognizer
        queue.async {
            recognizer.warmUp(options: options)
        }
    }

    /// 启动时调用：当前系统 build 还没预热过 → 后台低优先级预热一次，完成后落标记。
    /// 预热失败不重试、不影响正常 OCR（下次启动会再试）。
    static func warmUpIfNeeded(options: OCROptions = OCROptionsStore.options(),
                               defaults: UserDefaults = .standard,
                               osBuild: String = OCRWarmUpPolicy.currentOSBuild(),
                               queue: DispatchQueue = .global(qos: .utility)) {
        let service = OCRService.live
        guard service.isAvailable,
              OCRWarmUpPolicy.shouldWarmUp(defaults: defaults, osBuild: osBuild) else { return }
        let recognizer = service.recognizer
        queue.async {
            recognizer.warmUp(options: options)
            OCRWarmUpPolicy.markWarmedUp(defaults: defaults, osBuild: osBuild)
        }
    }
}

/// OCR 引擎预热策略（纯逻辑）：按系统 build 只预热一次。
/// 一次性的模型编译缓存由系统管理、按系统 build 区分，换系统版本才需要重新预热。
enum OCRWarmUpPolicy {
    /// UserDefaults key：已经预热过的系统 build
    static let persistenceKey = "tShot.ocr.warmUpBuild"

    /// 当前系统 build 标识（含版本号和 build 号，如 "Version 27.3 (Build 26C62)"）
    static func currentOSBuild() -> String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }

    /// 当前系统 build 还没预热过 → true
    static func shouldWarmUp(defaults: UserDefaults = .standard, osBuild: String = currentOSBuild()) -> Bool {
        defaults.string(forKey: persistenceKey) != osBuild
    }

    /// 记下这个系统 build 已经预热过
    static func markWarmedUp(defaults: UserDefaults = .standard, osBuild: String = currentOSBuild()) {
        defaults.set(osBuild, forKey: persistenceKey)
    }
}
