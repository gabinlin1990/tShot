import Cocoa

/// 浮层面板的统一外观：工具栏 / 色盘 / 长截图预览 / 贴图 / 通知 / 提示 都用同一套。
/// 底色固定中性深色（压在半透明截图之上，深色/浅色系统外观下都读得清），
/// 只统一圆角、底色、边框与淡入时长，不改任何布局几何。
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

    /// 面板轮廓路径（0.5pt 内缩，1pt 边框不会画到外面）
    static func panelPath(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius) -> NSBezierPath {
        NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
    }

    /// 画一块统一面板（底色 + 顶部轻微高光渐变 + 边框；纯矢量绘制，不依赖图片资源）
    static func fillPanel(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius) {
        let path = panelPath(in: rect, cornerRadius: cornerRadius)
        fillColor.setFill()
        path.fill()
        // 顶部 8% 白 → 底部透明的很轻渐变，让深色浮窗有一点“受光面”，不改变整体明度
        if let gradient = NSGradient(colors: [
            NSColor(calibratedWhite: 1, alpha: 0.085),
            NSColor(calibratedWhite: 1, alpha: 0.0)
        ]) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient.draw(from: CGPoint(x: rect.midX, y: rect.maxY),
                          to: CGPoint(x: rect.midX, y: rect.midY),
                          options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        borderColor.setStroke()
        path.lineWidth = borderWidth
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
