import AppKit

/// 翻译能力接口：OCR 结果浮窗只依赖这个协议 + TranslationModels 里的纯数据。
/// 系统实现见 SystemTextTranslator（macOS 15+ 的 Translation 框架）；更老系统没有 live 实现 → 浮窗不显示翻译按钮。
@MainActor
protocol TextTranslating: AnyObject {
    /// 当前系统是否提供翻译能力
    var isSupported: Bool { get }

    /// 新建一个**独立的**透明宿主视图（macOS 15 的 TranslationSession 只能经 SwiftUI translationTask 取得）。
    ///
    /// 每次调用都返回**新实例**，绝不给多个浮窗发同一个视图：AppKit 里 `addSubview` 会把视图从旧父视图摘走，
    /// 主面板（OCR 结果浮窗）与译文浮窗共用一个宿主的话，浮窗一开主面板那边的宿主就被摘没了。
    /// 调用方把自己这一份加进浮窗内容视图并铺满即可，宿主不拦截鼠标事件。
    func makeHostView() -> NSView

    /// 某个方向在给定文本上的可用状态
    func availability(of direction: TranslationDirection, text: String) async -> TranslationAvailability

    /// 翻译整段文本（按行批量翻译），失败抛 TranslationFailure。
    /// `host` 传**本浮窗自己的**宿主视图（由 `makeHostView()` 得到、已经加进窗口）：
    /// 系统会话要挂在窗口里的视图上才会跑起来。
    func translate(_ text: String, direction: TranslationDirection, in host: NSView) async throws -> String
}
