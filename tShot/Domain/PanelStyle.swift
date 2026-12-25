import Cocoa

/// 浮层面板的统一外观：工具栏 / 色盘 / 长截图预览 / 贴图 / 通知 / 提示 都用同一套。
/// 底色固定中性深色（压在半透明截图之上，深色/浅色系统外观下都读得清），
/// 只统一圆角、底色、边框与淡入时长，不改任何布局几何。
///
/// 系统辅助功能显示选项：
/// - **Increase Contrast**：面板不透明、底色更深、边框加粗加亮、次要文字 / 禁用态 / 按钮对比度提高；
/// - **Reduce Transparency**：面板与按钮填充全部改为不透明（不再透出底下画面）。
/// 具体数值集中在 `palette(options:)`（纯函数，有单测），各绘制处一律从这里取色。
enum PanelStyle {
    /// 统一圆角
    static let cornerRadius: CGFloat = 10
    /// 统一底色：white 0.11 @ 0.94（略透出底下画面）
    static let fillColor = NSColor(calibratedWhite: 0.11, alpha: 0.94)
    /// 统一边框：white 0.18
    static let borderColor = NSColor(calibratedWhite: 1, alpha: 0.18)
    static let borderWidth: CGFloat = 1
    /// 轻微淡入时长（遮罩 / 贴图 / 通知出现时 alpha 0 → 1）
    static let fadeInDuration: TimeInterval = 0.12
    /// 小按钮（工具栏图标按钮）的圆角
    static let buttonCornerRadius: CGFloat = 6
    /// 按钮常态 / 悬停底色（悬停比常态明显亮一档）
    static let buttonFillColor = NSColor(calibratedWhite: 1, alpha: 0.15)
    static let buttonHoverFillColor = NSColor(calibratedWhite: 1, alpha: 0.32)
    /// 辅助功能显示选项变化后（AppDelegate 监听系统通知时调用，也供单测观察是否发出）
    static let didChangeNotification = Notification.Name("tShot.accessibilityAppearanceDidChange")

    // MARK: - 系统辅助功能显示选项 → 统一调色板

    /// 影响浮层配色的系统辅助功能选项（纯数据，可注入单测）
    struct DisplayOptions: Equatable {
        var increaseContrast: Bool
        var reduceTransparency: Bool

        static let standard = DisplayOptions(increaseContrast: false, reduceTransparency: false)

        /// 当前系统设置（只在绘制时读取）
        static var current: DisplayOptions {
            DisplayOptions(
                increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            )
        }

        /// 绘制缓存 key（缓存了颜色的视图需要把它拼进键里，设置一变就失效）
        var key: String {
            "\(increaseContrast ? "hc" : "n")-\(reduceTransparency ? "rt" : "op")"
        }
    }

    /// 一组完整的面板配色（全部由 `DisplayOptions` 推导，绘制侧不再自己写脱字面量）
    struct Palette {
        let options: DisplayOptions
        let fillColor: NSColor
        let borderColor: NSColor
        let borderWidth: CGFloat
        /// 顶部高光渐变（Reduce Transparency / Increase Contrast 直接关掉，保持纯色实底）
        let highlightColor: NSColor?
        let buttonFillColor: NSColor
        let buttonHoverFillColor: NSColor
        let disabledFillColor: NSColor
        let primaryFillColor: NSColor
        let primaryHoverFillColor: NSColor
        let textPrimary: NSColor
        let textSecondary: NSColor
        let textMuted: NSColor
        let textDisabled: NSColor
        let trackFillColor: NSColor
        let focusRingColor: NSColor
        let focusRingWidth: CGFloat
    }

    /// 从系统选项算出统一调色板（纯函数）
    static func palette(options: DisplayOptions) -> Palette {
        let highContrast = options.increaseContrast
        let opaque = options.reduceTransparency || highContrast
        let fillWhite: CGFloat = highContrast ? 0.05 : 0.11
        let fillAlpha: CGFloat = opaque ? 1.0 : 0.94
        let borderAlpha: CGFloat = highContrast ? 0.90 : (options.reduceTransparency ? 0.30 : 0.18)
        let borderWidth: CGFloat = highContrast ? 2 : PanelStyle.borderWidth
        let buttonBaseAlpha: CGFloat = highContrast ? 0.26 : (options.reduceTransparency ? 0.20 : 0.15)
        let buttonHoverAlpha: CGFloat = highContrast ? 0.60 : (options.reduceTransparency ? 0.44 : 0.32)
        let disabledFillAlpha: CGFloat = highContrast ? 0.14 : (options.reduceTransparency ? 0.10 : 0.06)
        let secondaryAlpha: CGFloat = highContrast ? 0.95 : (options.reduceTransparency ? 0.72 : 0.62)
        let mutedAlpha: CGFloat = highContrast ? 0.85 : (options.reduceTransparency ? 0.58 : 0.45)
        let disabledAlpha: CGFloat = highContrast ? 0.68 : 0.40
        let trackAlpha: CGFloat = highContrast ? 0.48 : (options.reduceTransparency ? 0.32 : 0.25)
        return Palette(
            options: options,
            fillColor: NSColor(calibratedWhite: fillWhite, alpha: fillAlpha),
            borderColor: NSColor(calibratedWhite: 1, alpha: borderAlpha),
            borderWidth: borderWidth,
            highlightColor: opaque ? nil : NSColor(calibratedWhite: 1, alpha: 0.085),
            buttonFillColor: NSColor(calibratedWhite: 1, alpha: buttonBaseAlpha),
            buttonHoverFillColor: NSColor(calibratedWhite: 1, alpha: buttonHoverAlpha),
            disabledFillColor: NSColor(calibratedWhite: 1, alpha: disabledFillAlpha),
            primaryFillColor: NSColor(calibratedWhite: 1, alpha: 1.0),
            primaryHoverFillColor: NSColor(calibratedWhite: 1, alpha: highContrast ? 0.90 : 0.82),
            textPrimary: NSColor(calibratedWhite: 1, alpha: 1.0),
            textSecondary: NSColor(calibratedWhite: 1, alpha: secondaryAlpha),
            textMuted: NSColor(calibratedWhite: 1, alpha: mutedAlpha),
            textDisabled: NSColor(calibratedWhite: 1, alpha: disabledAlpha),
            trackFillColor: NSColor(calibratedWhite: 1, alpha: trackAlpha),
            focusRingColor: NSColor(calibratedWhite: 1, alpha: 1.0),
            focusRingWidth: highContrast ? 3 : 2
        )
    }

    static func palette(increaseContrast: Bool, reduceTransparency: Bool) -> Palette {
        palette(options: DisplayOptions(increaseContrast: increaseContrast,
                                        reduceTransparency: reduceTransparency))
    }

    /// 当前生效的调色板（绘制入口统一读它）
    static var currentPalette: Palette { palette(options: .current) }

    /// 绘制缓存 key（把颜色相关的系统选项冻进缓存键）
    static var appearanceKey: String { DisplayOptions.current.key }

    /// 系统辅助功能显示选项变化后重画所有窗口（AppDelegate 收到系统通知时调用）
    static func refreshAppearance() {
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
        let windows = NSApplication.shared.windows
        for window in windows {
            refreshViewTree(window.contentView)
        }
    }

    private static func refreshViewTree(_ view: NSView?) {
        guard let view else { return }
        view.needsDisplay = true
        for subview in view.subviews {
            refreshViewTree(subview)
        }
    }

    /// 面板轮廓路径（内缩半个边框宽，边框不会画到外面）
    static func panelPath(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius,
                          borderWidth: CGFloat = PanelStyle.borderWidth) -> NSBezierPath {
        let inset = max(borderWidth, 0) / 2
        return NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset),
                            xRadius: cornerRadius, yRadius: cornerRadius)
    }

    /// 画一块统一面板（底色 + 顶部轻微高光渐变 + 边框；纯矢量绘制，不依赖图片资源）
    static func fillPanel(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius,
                          palette: Palette = PanelStyle.currentPalette) {
        let path = panelPath(in: rect, cornerRadius: cornerRadius, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        path.fill()
        // 顶部 8% 白 → 底部透明的很轻渐变，让深色浮窗有一点“受光面”，不改变整体明度；
        // Reduce Transparency / Increase Contrast 时关掉（保持不透明纯色底）
        if let highlight = palette.highlightColor,
           let gradient = NSGradient(colors: [highlight, NSColor(calibratedWhite: 1, alpha: 0.0)]) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient.draw(from: CGPoint(x: rect.midX, y: rect.maxY),
                          to: CGPoint(x: rect.midX, y: rect.midY),
                          options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
    }

    /// 系统开启「减弱动态效果」时把淡入/淡出时长压成 0（跳过动画）；可注入布尔值便于单测
    static func effectiveDuration(_ duration: TimeInterval,
                                  reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> TimeInterval {
        (reduceMotion || duration <= 0) ? 0 : duration
    }

    /// 无焦点浮窗的轻微淡入：alpha 0 → 1，不阻塞事件循环（窗口立即可收键盘/鼠标事件）
    static func fadeIn(_ window: NSWindow, duration: TimeInterval = PanelStyle.fadeInDuration) {
        let duration = effectiveDuration(duration)
        guard duration > 0 else {
            window.alphaValue = 1
            return
        }
        window.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    /// 淡出（通知消失时用）；`completion` 在动画结束后回调
    static func fadeOut(_ window: NSWindow, duration: TimeInterval = PanelStyle.fadeInDuration,
                        completion: @escaping () -> Void) {
        let duration = effectiveDuration(duration)
        guard duration > 0 else {
            window.alphaValue = 0
            completion()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: completion)
    }
}
