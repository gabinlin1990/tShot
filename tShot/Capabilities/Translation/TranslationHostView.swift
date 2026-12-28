import AppKit

/// 译文浮窗的翻译宿主视图工厂。
///
/// **每次调用都新建一个实例，绝不返回共享的那一个**：AppKit 的 `addSubview` 会把视图从旧父视图摘走，
/// 主面板（OCR 结果浮窗）与译文浮窗共用一个宿主的话，译文浮窗一开，主面板那边的宿主就没了
/// （系统下载语言包的提示会跟着跑到错误的位置 / 直接消失）。
/// 纯 AppKit、不依赖 Translation 框架，所以能进命令行单测（`TranslationTests` 里断言两次调用不是同一实例）。
enum TranslationHostViews {
    /// 新建一个不拦截鼠标事件的透明宿主容器
    static func make() -> NSView {
        TranslationHostContainerView()
    }
}

/// 宿主容器：不拦截鼠标事件（浮窗里的按钮 / 文本选择照常工作）
final class TranslationHostContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
