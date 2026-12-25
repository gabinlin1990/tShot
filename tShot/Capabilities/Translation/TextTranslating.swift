import AppKit

/// 翻译能力接口：OCR 结果浮窗只依赖这个协议 + TranslationModels 里的纯数据。
/// 系统实现见 SystemTextTranslator（macOS 15+ 的 Translation 框架）；更老系统没有 live 实现 → 浮窗不显示翻译按钮。
@MainActor
protocol TextTranslating: AnyObject {
    /// 当前系统是否提供翻译能力
    var isSupported: Bool { get }

    /// 承载系统翻译会话的透明宿主视图（macOS 15 的 TranslationSession 只能经 SwiftUI translationTask 取得）；
    /// 调用方把它加进浮窗内容视图并铺满即可，不拦截鼠标事件。
    var hostView: NSView { get }

    /// 某个方向在给定文本上的可用状态
    func availability(of direction: TranslationDirection, text: String) async -> TranslationAvailability

    /// 翻译整段文本（按行批量翻译），失败抛 TranslationFailure
    func translate(_ text: String, direction: TranslationDirection) async throws -> String
}
