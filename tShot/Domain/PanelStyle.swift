import Cocoa

/// 浮层面板的统一外观：工具栏 / 色盘 / 长截图预览 / 贴图 / 通知 / 提示 都用同一套。
/// 深 / 浅两套配色（设置 → 通用 → 外观：跟随系统 / 浅色 / 深色），只统一圆角、底色、边框与淡入时长，
/// 不改任何布局几何。默认「跟随系统」：按生效的深浅解析成对应一套。
///
/// 两套配色（「轻量调教」：纯矢量常量，不引位图 / 毛玻璃 / 新框架）：
/// - **浅色**：暖白纸感基调 —— 暖米白半透底（#FBF8F3 @ 0.95）+ 1px 暖灰描边 + 顶部暖白高光 +
///   底部极淡内阴影 + 暖深灰墨字（#2B2622），控件底色带一点暖棕；
/// - **深色**：冷灰蓝黑底色（#171C24 @ 0.94）+ 冷白蓝描边 / 顶部高光 + 冷白文字（#F0F3F7）；
/// - **主题强调色**（两套共用「墨青」色相）：浅色深墨青 #0E7A70，深色更亮的青绿 #14857A，
///   用于主按钮 / 选中胶囊（轻微竖向渐变）/ 开关轨道 / 滑块活动段 / 焦点环 / 进度；
///   浅色实底 #0E7A70（白字对比度 5.2:1）、深色实底 #137F74（白字 4.8:1）；
///   面板底色上的「强调墨色」（焦点环 / 选中圈 / 链接）浅色 #0B6E65、深色薄荷青 #5FDCCC。
///
/// 系统辅助功能显示选项（两套配色下都生效）：
/// - **Increase Contrast**：面板不透明、底色对比更强、边框加粗、次要文字 / 禁用态 / 按钮对比度提高，
///   去掉阴影 / 渐变 / 高光等装饰（实底、强调色不再渐变）；
/// - **Reduce Transparency**：面板与按钮填充全部改为不透明（不再透出底下画面），强调色改实底。
/// 具体数值集中在 `palette(options:isDark:)`（纯函数，有单测），各绘制处一律从这里取色。
enum PanelStyle {
    /// 统一圆角
    static let cornerRadius: CGFloat = 10
    /// 统一底色（深色一套，旧静态常量口径）：冷灰蓝黑 #171C24 @ 0.94
    static let fillColor = NSColor(srgbRed: 0x17 / 255.0, green: 0x1C / 255.0, blue: 0x24 / 255.0, alpha: 0.94)
    /// 统一边框（深色一套）：冷白蓝 0.20
    static let borderColor = NSColor(srgbRed: 0xC7 / 255.0, green: 0xD6 / 255.0, blue: 0xEC / 255.0, alpha: 0.20)
    static let borderWidth: CGFloat = 1
    /// 轻微淡入时长（遮罩 / 贴图 / 通知出现时 alpha 0 → 1）
    static let fadeInDuration: TimeInterval = 0.12
    /// 小按钮（工具栏图标按钮）的圆角
    static let buttonCornerRadius: CGFloat = 6
    /// 按钮常态 / 悬停底色（深色一套；悬停比常态明显亮一档）
    static let buttonFillColor = NSColor(srgbRed: 0xCC / 255.0, green: 0xDE / 255.0, blue: 0xFF / 255.0, alpha: 0.13)
    static let buttonHoverFillColor = NSColor(srgbRed: 0xCC / 255.0, green: 0xDE / 255.0, blue: 0xFF / 255.0, alpha: 0.26)
    /// 辅助功能显示选项变化后（AppDelegate 监听系统通知时调用，也供单测观察是否发出）
    static let didChangeNotification = Notification.Name("tShot.accessibilityAppearanceDidChange")

    // MARK: - 主题强调色（墨青：两套深浅共用色相，明度各调一档）

    /// 浅色面板的强调色实底（主按钮 / 选中胶囊 / 开关轨道）：墨青 #0E7A70
    static let themeAccentColor = srgb(0x0E7A70)
    /// 浅色面板上的强调墨色（焦点环 / 选中圈 / 进度 / 滑块活动段）：深墨青 #0B6E65
    static let themeAccentInkLight = srgb(0x0B6E65)
    /// 深色面板上的强调墨色（焦点环 / 选中圈 / 进度 / 滑块活动段）：薄荷青 #5FDCCC
    static let themeAccentInkDark = srgb(0x5FDCCC)

    /// sRGB 十六进制常量（带 alpha，默认不透明）
    private static func srgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha)
    }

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

    /// 一组完整的面板配色（全部由 `DisplayOptions` + 深/浅推导，绘制侧不再自己写脱字面量）
    struct Palette {
        let options: DisplayOptions
        /// 这一套是深色（true）还是浅色（false）
        let isDark: Bool
        let fillColor: NSColor
        let borderColor: NSColor
        let borderWidth: CGFloat
        /// 顶部高光渐变（Reduce Transparency / Increase Contrast 直接关掉，保持纯色实底）
        let highlightColor: NSColor?
        /// 底部极淡内阴影（模拟「上亮下暗」的受光浮起感；Reduce Transparency / Increase Contrast 关掉）
        let shadeColor: NSColor?
        /// 面板外柔和投影色（纯矢量偏移描边模拟，不建离屏层；Increase Contrast 关掉装饰）
        let shadowColor: NSColor?
        let buttonFillColor: NSColor
        let buttonHoverFillColor: NSColor
        let disabledFillColor: NSColor
        /// 主题强调色实底（主按钮 / 选中胶囊底色；浅色墨青、深色更亮一档）
        let accentColor: NSColor
        /// 强调色悬停（主按钮悬停）
        let accentHoverColor: NSColor
        /// 强调色竖向轻微渐变的上端 / 下端（HC / RT 下不用渐变，改实底 accentColor）
        let accentGradientTopColor: NSColor
        let accentGradientBottomColor: NSColor
        /// 面板底色上的「强调墨色」：焦点环 / 选中圈 / 链接 / 进度 / 滑块活动段（浅色=深墨青，深色=薄荷青）
        let accentInkColor: NSColor
        /// 主按钮 / 确认按钮底色（= 强调色；旧语义「深色=白底、浅色=深墨底」已改为主题强调色）
        let primaryFillColor: NSColor
        let primaryHoverFillColor: NSColor
        /// 主按钮上的文字 / 图标色（与 primaryFillColor 成对：强调色上的暖白）
        let textOnPrimary: NSColor
        /// 选中态高亮底（选中工具 / 打开的水印 / 文本装饰开启 / 开关轨道 / 快捷键速查键帽）
        let activeFillColor: NSColor
        /// 选中态高亮底上的文字 / 图标色
        let textOnActive: NSColor
        let textPrimary: NSColor
        let textSecondary: NSColor
        let textMuted: NSColor
        let textDisabled: NSColor
        let trackFillColor: NSColor
        let focusRingColor: NSColor
        let focusRingWidth: CGFloat
        /// 整块面板悬停提亮 / 提暗的叠加色（通知卡片）与悬停描边色（录制标注按钮）
        let hoverOverlayColor: NSColor
        let hoverBorderColor: NSColor
        /// 凹槽 / 预览视口 / 缩略图底衬
        let wellFillColor: NSColor
        /// 贴图外描边（让白底截图在浅色页面上也有边界）
        let outerStrokeColor: NSColor
        /// 强调色 / 彩色强调按钮上的文字（固定暖白）
        let textOnAccentColor: NSColor
        /// 成功 / 已复制提示色（放大镜等）
        let successColor: NSColor
        /// 危险 / 破坏性操作（删除、清空、丢弃、重置等）的强调色：文字 / 图标 / 描边
        let dangerColor: NSColor
        /// 危险按钮常态底色（危险色半透填充）
        let dangerFillColor: NSColor
        /// 危险按钮悬停底色（比常态浓一档，明显反馈）
        let dangerHoverFillColor: NSColor
        /// 危险按钮按下底色（再浓一档）
        let dangerPressedFillColor: NSColor
        /// 危险按钮描边（常态 / 悬停 / 增强对比度加粗）
        let dangerBorderColor: NSColor
    }

    /// 从系统选项 + 深/浅算出统一调色板（纯函数；`isDark` 默认 true 保持旧行为）
    static func palette(options: DisplayOptions, isDark: Bool = true) -> Palette {
        isDark ? darkPalette(options: options) : lightPalette(options: options)
    }

    /// 深色一套：冷灰蓝黑底 + 冷白蓝描边 / 文字 + 墨青强调色（KC 下更亮一档的薄荷青）
    private static func darkPalette(options: DisplayOptions) -> Palette {
        let highContrast = options.increaseContrast
        let opaque = options.reduceTransparency || highContrast
        let fillColor = highContrast ? srgb(0x0C1016) : srgb(0x171C24)
        let fillAlpha: CGFloat = opaque ? 1.0 : 0.94
        let borderAlpha: CGFloat = highContrast ? 0.88 : (options.reduceTransparency ? 0.34 : 0.20)
        let borderWidth: CGFloat = highContrast ? 2 : PanelStyle.borderWidth
        let coolWhite = srgb(0xCCDEFF)
        let buttonBaseAlpha: CGFloat = highContrast ? 0.28 : (options.reduceTransparency ? 0.18 : 0.13)
        let buttonHoverAlpha: CGFloat = highContrast ? 0.58 : (options.reduceTransparency ? 0.36 : 0.26)
        let disabledFillAlpha: CGFloat = highContrast ? 0.14 : (options.reduceTransparency ? 0.08 : 0.05)
        let textPrimary = srgb(0xF0F3F7)
        let secondaryAlpha: CGFloat = highContrast ? 0.96 : (options.reduceTransparency ? 0.78 : 0.66)
        let mutedAlpha: CGFloat = highContrast ? 0.86 : (options.reduceTransparency ? 0.60 : 0.48)
        let disabledAlpha: CGFloat = highContrast ? 0.66 : (options.reduceTransparency ? 0.44 : 0.38)
        let trackAlpha: CGFloat = highContrast ? 0.48 : (options.reduceTransparency ? 0.30 : 0.22)
        let accent = srgb(0x137F74)
        let onAccent = srgb(0xFFFDF9)
        // 危险色（深色一套）：亮红字 #FF8A80（对 #171C24 对比度 7.5:1）、红色半透底（悬停 / 按下逐档加浓）
        let dangerTint = srgb(0xFF5A52)
        let dangerFillAlpha: CGFloat = highContrast ? 0.20 : (options.reduceTransparency ? 0.16 : 0.14)
        let dangerHoverAlpha: CGFloat = highContrast ? 0.26 : (options.reduceTransparency ? 0.24 : 0.22)
        let dangerPressedAlpha: CGFloat = 0.30
        return Palette(
            options: options,
            isDark: true,
            fillColor: fillColor.withAlphaComponent(fillAlpha),
            borderColor: srgb(0xC7D6EC, borderAlpha),
            borderWidth: borderWidth,
            highlightColor: opaque ? nil : srgb(0xCFE0FF, 0.11),
            shadeColor: opaque ? nil : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.20),
            shadowColor: highContrast ? nil : NSColor(srgbRed: 0, green: 0, blue: 0,
                                                       alpha: options.reduceTransparency ? 0.55 : 0.48),
            buttonFillColor: coolWhite.withAlphaComponent(buttonBaseAlpha),
            buttonHoverFillColor: coolWhite.withAlphaComponent(buttonHoverAlpha),
            disabledFillColor: coolWhite.withAlphaComponent(disabledFillAlpha),
            accentColor: accent,
            accentHoverColor: srgb(0x1A8E82),
            accentGradientTopColor: srgb(0x1F9B8E),
            accentGradientBottomColor: srgb(0x0F7168),
            accentInkColor: themeAccentInkDark,
            primaryFillColor: accent,
            primaryHoverFillColor: srgb(0x1A8E82),
            textOnPrimary: onAccent,
            activeFillColor: accent,
            textOnActive: onAccent,
            textPrimary: textPrimary,
            textSecondary: textPrimary.withAlphaComponent(secondaryAlpha),
            textMuted: textPrimary.withAlphaComponent(mutedAlpha),
            textDisabled: textPrimary.withAlphaComponent(disabledAlpha),
            trackFillColor: coolWhite.withAlphaComponent(trackAlpha),
            focusRingColor: themeAccentInkDark,
            focusRingWidth: highContrast ? 3 : 2,
            hoverOverlayColor: coolWhite.withAlphaComponent(options.reduceTransparency ? 0.10 : 0.05),
            hoverBorderColor: coolWhite.withAlphaComponent(highContrast ? 0.90 : 0.38),
            wellFillColor: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: options.reduceTransparency ? 0.55 : 0.38),
            outerStrokeColor: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: highContrast ? 0.65 : 0.45),
            textOnAccentColor: onAccent,
            successColor: srgb(0x3ADB83),
            dangerColor: srgb(0xFF8A80),
            dangerFillColor: dangerTint.withAlphaComponent(dangerFillAlpha),
            dangerHoverFillColor: dangerTint.withAlphaComponent(dangerHoverAlpha),
            dangerPressedFillColor: dangerTint.withAlphaComponent(dangerPressedAlpha),
            dangerBorderColor: srgb(0xFF8A80, highContrast ? 0.95 : 0.55)
        )
    }

    /// 浅色一套：暖白纸感基调 —— 暖米白半透面板 + 暖棕描边 / 高光 / 内阴影 + 暖深灰墨字 + 墨青强调色。
    /// 面板保留 0.95 不透明度，压在任意截图（含纯白 / 纯黑页面）上都靠边框与暖深灰文字读得清；
    /// Reduce Transparency / Increase Contrast 下改为完全不透明、实底。
    private static func lightPalette(options: DisplayOptions) -> Palette {
        let highContrast = options.increaseContrast
        let opaque = options.reduceTransparency || highContrast
        let fillColor = highContrast ? srgb(0xFFFDF9) : srgb(0xFBF8F3)
        let fillAlpha: CGFloat = opaque ? 1.0 : 0.95
        let borderAlpha: CGFloat = highContrast ? 0.85 : (options.reduceTransparency ? 0.36 : 0.22)
        let borderWidth: CGFloat = highContrast ? 2 : PanelStyle.borderWidth
        let warmUmber = srgb(0x4A3B2E)
        let buttonBaseAlpha: CGFloat = highContrast ? 0.18 : (options.reduceTransparency ? 0.12 : 0.08)
        let buttonHoverAlpha: CGFloat = highContrast ? 0.34 : (options.reduceTransparency ? 0.22 : 0.15)
        let disabledFillAlpha: CGFloat = highContrast ? 0.10 : (options.reduceTransparency ? 0.06 : 0.04)
        let ink = highContrast ? srgb(0x1E1814) : srgb(0x2B2622)
        let secondaryAlpha: CGFloat = highContrast ? 0.96 : (options.reduceTransparency ? 0.80 : 0.70)
        let mutedAlpha: CGFloat = highContrast ? 0.88 : (options.reduceTransparency ? 0.64 : 0.52)
        let disabledAlpha: CGFloat = highContrast ? 0.64 : (options.reduceTransparency ? 0.44 : 0.36)
        let trackAlpha: CGFloat = highContrast ? 0.42 : (options.reduceTransparency ? 0.24 : 0.16)
        let accent = srgb(0x0E7A70)
        let onAccent = srgb(0xFFFDF9)
        // 危险色（浅色一套）：深红字 #9B1C15（对暖白底 7.7:1）、红色半透底（悬停 / 按下逐档加浓）
        let dangerTint = srgb(0xC62828)
        let dangerFillAlpha: CGFloat = highContrast ? 0.18 : (options.reduceTransparency ? 0.12 : 0.10)
        let dangerHoverAlpha: CGFloat = highContrast ? 0.24 : (options.reduceTransparency ? 0.20 : 0.18)
        let dangerPressedAlpha: CGFloat = highContrast ? 0.30 : (options.reduceTransparency ? 0.28 : 0.26)
        return Palette(
            options: options,
            isDark: false,
            fillColor: fillColor.withAlphaComponent(fillAlpha),
            borderColor: warmUmber.withAlphaComponent(borderAlpha),
            borderWidth: borderWidth,
            highlightColor: opaque ? nil : srgb(0xFFFFFF, 0.55),
            shadeColor: opaque ? nil : warmUmber.withAlphaComponent(0.06),
            shadowColor: highContrast ? nil : srgb(0x3A2A1C, options.reduceTransparency ? 0.26 : 0.20),
            buttonFillColor: warmUmber.withAlphaComponent(buttonBaseAlpha),
            buttonHoverFillColor: warmUmber.withAlphaComponent(buttonHoverAlpha),
            disabledFillColor: warmUmber.withAlphaComponent(disabledFillAlpha),
            accentColor: accent,
            accentHoverColor: srgb(0x0B675F),
            accentGradientTopColor: srgb(0x16897E),
            accentGradientBottomColor: srgb(0x0C6B62),
            accentInkColor: themeAccentInkLight,
            primaryFillColor: accent,
            primaryHoverFillColor: srgb(0x0B675F),
            textOnPrimary: onAccent,
            activeFillColor: accent,
            textOnActive: onAccent,
            textPrimary: ink,
            textSecondary: ink.withAlphaComponent(secondaryAlpha),
            textMuted: ink.withAlphaComponent(mutedAlpha),
            textDisabled: ink.withAlphaComponent(disabledAlpha),
            trackFillColor: warmUmber.withAlphaComponent(trackAlpha),
            focusRingColor: themeAccentInkLight,
            focusRingWidth: highContrast ? 3 : 2,
            hoverOverlayColor: warmUmber.withAlphaComponent(options.reduceTransparency ? 0.10 : 0.05),
            hoverBorderColor: ink.withAlphaComponent(highContrast ? 0.75 : 0.30),
            wellFillColor: ink.withAlphaComponent(options.reduceTransparency ? 0.26 : (highContrast ? 0.16 : 0.09)),
            outerStrokeColor: ink.withAlphaComponent(highContrast ? 0.65 : 0.26),
            textOnAccentColor: onAccent,
            successColor: srgb(0x1E8E4E),
            dangerColor: srgb(0x9B1C15),
            dangerFillColor: dangerTint.withAlphaComponent(dangerFillAlpha),
            dangerHoverFillColor: dangerTint.withAlphaComponent(dangerHoverAlpha),
            dangerPressedFillColor: dangerTint.withAlphaComponent(dangerPressedAlpha),
            dangerBorderColor: srgb(0x9B1C15, highContrast ? 0.95 : 0.50)
        )
    }

    static func palette(increaseContrast: Bool, reduceTransparency: Bool, isDark: Bool = true) -> Palette {
        palette(options: DisplayOptions(increaseContrast: increaseContrast,
                                        reduceTransparency: reduceTransparency), isDark: isDark)
    }

    /// 当前生效是否深色（纯解析；默认参数读当前设置与系统外观，单测可注入）
    static func effectiveIsDark(mode: AppearanceMode = AppearanceSetting.mode,
                                appEffectiveAppearance: NSAppearance? = NSApp?.effectiveAppearance,
                                interfaceStyle: String? = UserDefaults.standard.string(forKey: "AppleInterfaceStyle")) -> Bool {
        AppearanceResolver.effectiveIsDark(mode: mode,
                                           appEffectiveAppearance: appEffectiveAppearance,
                                           interfaceStyle: interfaceStyle)
    }

    /// 当前生效是否深色（绘制 / 判断统一读它；无 NSApp 的 helper 也能算出来）
    static var currentIsDark: Bool { effectiveIsDark() }

    /// 当前生效的调色板（绘制入口统一读它）
    static var currentPalette: Palette { palette(options: .current, isDark: currentIsDark) }

    /// 绘制缓存 key（把生效的深/浅与颜色相关的系统选项一起冻进缓存键）
    static func appearanceKey(isDark: Bool, options: DisplayOptions) -> String {
        "\(isDark ? "dark" : "light")-\(options.key)"
    }

    static var appearanceKey: String { appearanceKey(isDark: currentIsDark, options: .current) }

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

    /// 危险 / 破坏性按钮的统一绘制（自定义绘制的工具栏按钮用）：危险色半透底 + 细描边，
    /// 悬停 / 按下逐档加浓（红底更明显），增强对比度下描边更粗更实；不抢主按钮的强调色实底。
    static func fillDangerButton(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.buttonCornerRadius,
                                 palette: Palette, hovered: Bool = false, pressed: Bool = false) {
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        let fill = pressed ? palette.dangerPressedFillColor
            : (hovered ? palette.dangerHoverFillColor : palette.dangerFillColor)
        fill.setFill()
        path.fill()
        palette.dangerBorderColor.setStroke()
        path.lineWidth = palette.options.increaseContrast ? 1.5 : 1
        path.stroke()
    }

    /// 菜单项 / 标准按钮 attributedTitle 用的危险色（随当前外观 / 增强对比度解析成动态颜色）。
    /// 菜单由系统在任意外观下绘制，不能在建菜单项那一刻把颜色冻死。
    static var destructiveInkColor: NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return palette(options: .current, isDark: isDark).dangerColor
        }
    }

    /// 面板外柔和投影（纯矢量：两层偏移描边，由外向内逐渐加浓；不建离屏层 / 位图）。
    /// `palette.shadowColor == nil`（Increase Contrast）时什么都不画。
    /// 离屏 chrome 位图只比面板大 2pt（`renderChromeBitmap` 的包围盒 inset -2），两层外扩都控制在 2pt 内。
    static func drawSoftShadow(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius,
                               palette: Palette = PanelStyle.currentPalette) {
        guard let shadow = palette.shadowColor else { return }
        let layers: [(expand: CGFloat, drop: CGFloat, alphaScale: CGFloat)] = [
            (1.30, 1.35, 0.34),
            (0.55, 0.75, 0.58)
        ]
        for layer in layers {
            let shadowRect = rect.insetBy(dx: -layer.expand, dy: -layer.expand)
                .offsetBy(dx: 0, dy: -layer.drop)
            let path = panelPath(in: shadowRect, cornerRadius: cornerRadius + layer.expand,
                                 borderWidth: 1)
            shadow.withAlphaComponent(shadow.alphaComponent * layer.alphaScale).setStroke()
            path.lineWidth = 1.0
            path.stroke()
        }
    }

    /// 画一块统一面板（外柔影 + 底色 + 底部内阴影 + 顶部高光渐变 + 边框；纯矢量绘制，不依赖图片资源）
    /// - Parameter shadow: 是否先画外柔影（默认 true；调用处绘图上下文比面板大时有意义，等于面板大小时
    ///   柔影落在裁切区外，无副作用）
    static func fillPanel(in rect: CGRect, cornerRadius: CGFloat = PanelStyle.cornerRadius,
                          palette: Palette = PanelStyle.currentPalette, shadow: Bool = true) {
        if shadow {
            drawSoftShadow(in: rect, cornerRadius: cornerRadius, palette: palette)
        }
        let path = panelPath(in: rect, cornerRadius: cornerRadius, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        path.fill()
        // 底部内阴影：压暗下沿一点点，配顶部高光形成「纸片浮起」的受光面（纯渐变，无位图）
        if let shade = palette.shadeColor,
           let shadeGradient = NSGradient(colors: [NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0), shade]) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            shadeGradient.draw(from: CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.10),
                               to: CGPoint(x: rect.midX, y: rect.minY),
                               options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        // 顶部很轻的高光渐变（约上 1/2 面板：高光 → 透明），让浮窗有一点“受光面”，不改变整体明度；
        // Reduce Transparency / Increase Contrast 时关掉（保持不透明纯色底）
        if let highlight = palette.highlightColor,
           let gradient = NSGradient(colors: [highlight, NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)]) {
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

    /// 强调色胶囊（主按钮 / 选中工具 / 打开的开关 / 激活的装饰开关）：
    /// 常态用上亮下深的一点点竖向渐变 + 顶部暖白内高光细线；悬停再叠一层悬停色；
    /// Reduce Transparency / Increase Contrast 去装饰，直接画实底强调色（HC 再勾一圈内高光边）。
    static func fillAccent(in rect: CGRect, cornerRadius: CGFloat,
                           palette: Palette, hovered: Bool = false) {
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        let opaque = palette.options.reduceTransparency || palette.options.increaseContrast
        if opaque {
            palette.accentColor.setFill()
            path.fill()
            if palette.options.increaseContrast {
                // 高对比：把按钮轮廓再勾一圈细边，边缘更清楚（不再加渐变 / 光晕）
                let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75),
                                       xRadius: max(cornerRadius - 0.75, 0),
                                       yRadius: max(cornerRadius - 0.75, 0))
                rim.lineWidth = 1.2
                palette.textOnAccentColor.withAlphaComponent(0.85).setStroke()
                rim.stroke()
            }
            return
        }
        if let gradient = NSGradient(colors: [palette.accentGradientTopColor, palette.accentGradientBottomColor]) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient.draw(from: CGPoint(x: rect.midX, y: rect.maxY),
                          to: CGPoint(x: rect.midX, y: rect.minY),
                          options: [])
            if hovered {
                palette.accentHoverColor.withAlphaComponent(0.42).setFill()
                path.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        } else {
            (hovered ? palette.accentHoverColor : palette.accentColor).setFill()
            path.fill()
        }
        // 顶部内高光细线（只勾轮廓里侧，不改变按钮外径）
        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75),
                               xRadius: max(cornerRadius - 0.75, 0), yRadius: max(cornerRadius - 0.75, 0))
        rim.lineWidth = 0.8
        palette.textOnAccentColor.withAlphaComponent(0.22).setStroke()
        rim.stroke()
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
