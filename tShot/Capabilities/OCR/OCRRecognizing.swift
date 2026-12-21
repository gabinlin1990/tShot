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
}
