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

    /// 预热引擎：提前加载模型、触发系统一次性的模型编译（同步阻塞，调用方负责放到后台队列）。
    /// 默认什么都不做（单测 mock / 不支持的引擎不用实现）；失败吞掉，不影响正常识别。
    func warmUp(options: OCROptions)
}

extension OCRRecognizing {
    /// 默认预热 = 空操作
    func warmUp(options: OCROptions) {}
}
