import Cocoa

/// 无边框浮窗（悬浮控制条 / HUD / 通知 / 进度 / 预览）的统一配置入口。
/// 收口这批重复设置与顺序坑：
/// - 无底色不透明（内容视图自绘）、`hidesOnDeactivate = false`（切到别的 App 也不消失）、
///   `isReleasedWhenClosed = false`（关掉不释放，可复用）；
/// - 跨 Space 跟随、全屏 App 的 Space 里也显示、Mission Control 不跟着飘（`stationary`）；
/// - **`isFloatingPanel = true` 必须在设 `level` 之前**（它会改写 level 为 floating），
///   否则会被降回 floating(3)、掉到遮罩（screenSaver = 1000）下面看不见。
///
/// 各浮窗只声明自己的差异：层级、是否吃鼠标、是否参与窗口循环、是否浮动面板。
/// 需要覆盖 `canBecomeKey` 等行为的面板子类，在自己的 `init` 里 `super.init(...)` 后调用 `configure(self, ...)`。
enum FloatingPanel {
    /// 截图遮罩（screenSaver = 1000）之上再抬一档：选区时也要盖在遮罩上面
    static let aboveMaskLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

    /// 给面板套上统一的浮窗外观与行为（不碰 `styleMask` / `contentView`）。
    @discardableResult
    static func configure(_ panel: NSPanel,
                          level: NSWindow.Level = aboveMaskLevel,
                          ignoresMouseEvents: Bool = false,
                          ignoresCycle: Bool = false,
                          hasShadow: Bool = true,
                          floatingPanel: Bool = false) -> NSPanel {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = hasShadow
        // isFloatingPanel 会改写 level（设为 floating）→ 必须先设它、后设 level
        panel.isFloatingPanel = floatingPanel
        panel.level = level
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = ignoresCycle
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    /// 创建并配置普通无边框非激活 `NSPanel`（默认层级 = 遮罩之上）。
    static func make(contentRect: CGRect,
                     level: NSWindow.Level = aboveMaskLevel,
                     ignoresMouseEvents: Bool = false,
                     ignoresCycle: Bool = false,
                     hasShadow: Bool = true,
                     floatingPanel: Bool = false,
                     contentView: NSView? = nil) -> NSPanel {
        let panel = NSPanel(contentRect: contentRect,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        configure(panel,
                  level: level,
                  ignoresMouseEvents: ignoresMouseEvents,
                  ignoresCycle: ignoresCycle,
                  hasShadow: hasShadow,
                  floatingPanel: floatingPanel)
        panel.contentView = contentView
        return panel
    }
}
