import AppKit

/// 翻译能力入口：按系统版本给每个 OCR 结果浮窗造一份翻译器。
/// - macOS 15+：系统 Translation 框架（设备端模型，首次可能需要系统下载语言包，之后离线可用）
/// - macOS 14：返回 nil → 浮窗不显示翻译控件
@MainActor
enum TranslationService {
    static func makeTranslator() -> (any TextTranslating)? {
        if #available(macOS 15.0, *) {
            return SystemTextTranslator()
        }
        return nil
    }
}
