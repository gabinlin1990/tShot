import Cocoa
import CoreGraphics

private let tb = TestBed("AppearanceThemeTests.swift")

// 外观主题（设置 → 通用 → 外观：跟随系统 / 浅色 / 深色）单测：
// - AppearanceMode 三态 / 强制 NSAppearance / 文案
// - 深 / 浅解析（纯函数 + NSAppearance + 无 NSApp 回退 AppleInterfaceStyle）
// - AppearancePreferencesStore 版本化快照持久化 / 损坏回退 / 默认「跟随系统」
// - PanelStyle 深 / 浅两套调色板（普通 / Reduce Transparency / Increase Contrast / 两者同时）：
//   浅色=暖白纸感 + 墨青强调色，深色=冷灰蓝黑 + 墨青强调色（含对比度断言）
// - appearanceKey 把深浅与辅助功能选项都拼进去（8 种组合互不相同）
// - 设置变更通知（同值不发）、9 份译文表新增外观文案
// - 绘制冒烟：fillAccent（渐变 / 实底）与 fillPanel（暖冷底）小位图取像素

private final class AppearanceNotificationCounter {
    var count = 0
}

private func srgbRGBA(_ color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
    let converted = color.usingColorSpace(.sRGB) ?? color
    return (converted.redComponent, converted.greenComponent, converted.blueComponent, converted.alphaComponent)
}

private func relativeLuminance(_ color: NSColor) -> CGFloat {
    func linear(_ channel: CGFloat) -> CGFloat {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    let rgb = srgbRGBA(color)
    return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
}

private func contrastRatio(_ a: NSColor, _ b: NSColor) -> CGFloat {
    let la = relativeLuminance(a), lb = relativeLuminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

private func expectRGB(_ tb: TestBed, _ color: NSColor, _ hex: UInt32, alpha: CGFloat = 1,
                       _ message: String, line: Int = #line) {
    let rgb = srgbRGBA(color)
    tb.expectClose(rgb.r, CGFloat((hex >> 16) & 0xFF) / 255, "\(message) R", tolerance: 0.002, line: line)
    tb.expectClose(rgb.g, CGFloat((hex >> 8) & 0xFF) / 255, "\(message) G", tolerance: 0.002, line: line)
    tb.expectClose(rgb.b, CGFloat(hex & 0xFF) / 255, "\(message) B", tolerance: 0.002, line: line)
    tb.expectClose(rgb.a, alpha, "\(message) A", tolerance: 0.002, line: line)
}

func runAppearanceThemeTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldLanguage = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldLanguage {
            UserDefaults.standard.set(oldLanguage, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    // ============================================================
    // MARK: - 1) AppearanceMode 三态
    // ============================================================

    tb.expectEqual(AppearanceMode.allCases, [.system, .light, .dark], "外观三态：跟随系统 / 浅色 / 深色")
    tb.expectEqual(AppearanceMode.allCases.count, 3, "外观模式 3 项")
    tb.expectEqual(AppearanceMode.system.rawValue, "system", "跟随系统 rawValue")
    tb.expectEqual(AppearanceMode.light.rawValue, "light", "浅色 rawValue")
    tb.expectEqual(AppearanceMode.dark.rawValue, "dark", "深色 rawValue")
    tb.expect(AppearanceMode.system.forcedAppearance == nil, "跟随系统不覆盖 NSApp.appearance")
    tb.expectEqual(AppearanceMode.light.forcedAppearance?.name, NSAppearance.Name.aqua, "浅色 → aqua")
    tb.expectEqual(AppearanceMode.dark.forcedAppearance?.name, NSAppearance.Name.darkAqua, "深色 → darkAqua")

    L10n.language = .simplifiedChinese
    tb.expectEqual(AppearanceMode.system.displayName, "跟随系统", "中文：跟随系统")
    tb.expectEqual(AppearanceMode.light.displayName, "浅色", "中文：浅色")
    tb.expectEqual(AppearanceMode.dark.displayName, "深色", "中文：深色")
    L10n.language = .english
    tb.expectEqual(AppearanceMode.system.displayName, "Follow System", "英文：Follow System")
    tb.expectEqual(AppearanceMode.light.displayName, "Light", "英文：Light")
    tb.expectEqual(AppearanceMode.dark.displayName, "Dark", "英文：Dark")

    // ============================================================
    // MARK: - 2) 深 / 浅解析（纯函数）
    // ============================================================

    tb.expectEqual(AppearanceResolver.isDark(mode: .system, systemIsDark: true), true, "system + 系统深色 → 深")
    tb.expectEqual(AppearanceResolver.isDark(mode: .system, systemIsDark: false), false, "system + 系统浅色 → 浅")
    tb.expectEqual(AppearanceResolver.isDark(mode: .light, systemIsDark: true), false, "强制浅色忽略系统深色")
    tb.expectEqual(AppearanceResolver.isDark(mode: .dark, systemIsDark: false), true, "强制深色忽略系统浅色")
    tb.expectEqual(AppearanceResolver.systemIsDark(interfaceStyle: "Dark"), true, "AppleInterfaceStyle=Dark → 深色")
    tb.expectEqual(AppearanceResolver.systemIsDark(interfaceStyle: "dark"), true, "AppleInterfaceStyle 大小写不敏感")
    tb.expectEqual(AppearanceResolver.systemIsDark(interfaceStyle: "Light"), false, "AppleInterfaceStyle=Light → 浅色")
    tb.expectEqual(AppearanceResolver.systemIsDark(interfaceStyle: nil), false, "无 AppleInterfaceStyle → 浅色")

    let darkAppearance = NSAppearance(named: .darkAqua)
    let lightAppearance = NSAppearance(named: .aqua)
    tb.expect(darkAppearance.map { AppearanceResolver.isDark(appearance: $0) } == true, "darkAqua 解析为深色")
    tb.expect(lightAppearance.map { AppearanceResolver.isDark(appearance: $0) } == false, "aqua 解析为浅色")

    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .system,
                                                      appEffectiveAppearance: darkAppearance,
                                                      interfaceStyle: "Light"), true,
                   "system 优先用 NSApp 的 effectiveAppearance（darkAqua）")
    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .system,
                                                      appEffectiveAppearance: lightAppearance,
                                                      interfaceStyle: "Dark"), false,
                   "system 优先用 NSApp 的 effectiveAppearance（aqua）")
    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .system,
                                                      appEffectiveAppearance: nil,
                                                      interfaceStyle: "Dark"), true,
                   "无 NSApp（如 longcap helper）回退 AppleInterfaceStyle 深色")
    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .system,
                                                      appEffectiveAppearance: nil,
                                                      interfaceStyle: nil), false,
                   "无 NSApp 且无系统设置 → 浅色")
    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .light,
                                                      appEffectiveAppearance: darkAppearance,
                                                      interfaceStyle: "Dark"), false,
                   "强制浅色优先于 NSApp / 系统")
    tb.expectEqual(AppearanceResolver.effectiveIsDark(mode: .dark,
                                                      appEffectiveAppearance: lightAppearance,
                                                      interfaceStyle: "Light"), true,
                   "强制深色优先于 NSApp / 系统")

    // PanelStyle 的默认参数注入版本与纯函数同口径
    tb.expectEqual(PanelStyle.effectiveIsDark(mode: .light,
                                              appEffectiveAppearance: darkAppearance,
                                              interfaceStyle: "Dark"), false,
                   "PanelStyle.effectiveIsDark：强制浅色")
    tb.expectEqual(PanelStyle.effectiveIsDark(mode: .dark,
                                              appEffectiveAppearance: lightAppearance,
                                              interfaceStyle: nil), true,
                   "PanelStyle.effectiveIsDark：强制深色")
    tb.expectEqual(PanelStyle.effectiveIsDark(mode: .system,
                                              appEffectiveAppearance: nil,
                                              interfaceStyle: "Dark"), true,
                   "PanelStyle.effectiveIsDark：无 NSApp 走 AppleInterfaceStyle")

    // ============================================================
    // MARK: - 3) 持久化（版本化快照，默认跟随系统）
    // ============================================================

    let suiteName = "tShot.tests.appearance.\(UUID().uuidString)"
    guard let testDefaults = UserDefaults(suiteName: suiteName) else {
        tb.expect(false, "建立独立 UserDefaults 域失败")
        return tb.failures
    }
    defer { testDefaults.removePersistentDomain(forName: suiteName) }
    let key = "tShot.appearance.tests"

    tb.expectEqual(AppearancePreferences().mode, .system, "AppearancePreferences 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.load(defaults: testDefaults, key: key).mode, .system,
                   "缺失设置 → 默认跟随系统")
    for mode in AppearanceMode.allCases {
        AppearancePreferencesStore.save(AppearancePreferences(mode: mode), defaults: testDefaults, key: key)
        tb.expectEqual(AppearancePreferencesStore.load(defaults: testDefaults, key: key).mode, mode,
                       "保存 / 读回 \(mode.rawValue)")
    }
    AppearancePreferencesStore.clearPersistence(defaults: testDefaults, key: key)
    tb.expectEqual(AppearancePreferencesStore.load(defaults: testDefaults, key: key).mode, .system,
                   "清除持久化 → 回到跟随系统")

    let currentVersion = AppearancePreferencesStore.currentSnapshotVersion
    let versioned = { (version: Int, mode: String) -> Data in
        Data("{\"version\":\(version),\"mode\":\"\(mode)\"}".utf8)
    }
    tb.expectEqual(AppearancePreferencesStore.preferences(from: versioned(currentVersion, "dark")).mode, .dark,
                   "纯解码：dark")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: versioned(currentVersion, "light")).mode, .light,
                   "纯解码：light")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: nil).mode, .system, "空数据 → 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: Data("not json".utf8)).mode, .system,
                   "非 JSON → 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: versioned(currentVersion + 1, "dark")).mode, .system,
                   "未知版本 → 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: versioned(currentVersion, "sepia")).mode, .system,
                   "未知模式 → 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: versioned(currentVersion, "dark") + Data("junk".utf8)).mode,
                   .system, "尾部垃圾字节 → 默认跟随系统")
    tb.expectEqual(AppearancePreferencesStore.preferences(from: Data("{\"version\":\(currentVersion)}".utf8)).mode,
                   .system, "缺 mode 字段 → 默认跟随系统")

    // 运行时设置入口：写持久化 + 仅在值真正变化时发通知
    UserDefaults.standard.removeObject(forKey: AppearancePreferencesStore.persistenceKey)
    defer { UserDefaults.standard.removeObject(forKey: AppearancePreferencesStore.persistenceKey) }
    tb.expectEqual(AppearanceSetting.mode, .system, "运行时设置默认跟随系统")
    let counter = AppearanceNotificationCounter()
    let token = NotificationCenter.default.addObserver(forName: AppearanceSetting.didChangeNotification,
                                                       object: nil, queue: nil) { _ in counter.count += 1 }
    defer { NotificationCenter.default.removeObserver(token) }
    AppearanceSetting.mode = .dark
    tb.expectEqual(AppearanceSetting.mode, .dark, "设置深色写入持久化")
    tb.expectEqual(counter.count, 1, "改成深色发一次通知")
    AppearanceSetting.mode = .dark
    tb.expectEqual(counter.count, 1, "同值重复设置不再发通知")
    AppearanceSetting.mode = .light
    tb.expectEqual(counter.count, 2, "再改浅色发通知")
    tb.expectEqual(AppearanceSetting.mode, .light, "读回浅色")
    AppearanceSetting.mode = .system
    tb.expectEqual(AppearanceSetting.mode, .system, "改回跟随系统")
    tb.expectEqual(counter.count, 3, "改回跟随系统发通知")

    // ============================================================
    // MARK: - 4) PanelStyle 深色一套（冷灰蓝黑底 + 冷白文字 + 墨青强调色）
    // ============================================================

    let dark = PanelStyle.palette(options: .standard, isDark: true)
    tb.expect(dark.isDark, "深色调色板 isDark = true")
    expectRGB(tb, dark.fillColor, 0x171C24, alpha: 0.94, "深色常态底色 #171C24 @ 0.94")
    tb.expect(srgbRGBA(dark.fillColor).b > srgbRGBA(dark.fillColor).r, "深色底色偏冷（蓝 > 红）")
    expectRGB(tb, dark.borderColor, 0xC7D6EC, alpha: 0.20, "深色常态边框冷白蓝 #C7D6EC @ 0.20")
    tb.expectClose(dark.borderWidth, 1, "深色常态边框 1pt")
    tb.expect(dark.highlightColor != nil, "深色常态保留顶部高光")
    tb.expect(dark.shadeColor != nil, "深色常态带底部内阴影（上亮下暗）")
    tb.expect(dark.shadowColor != nil, "深色常态带外柔影")
    tb.expectClose(srgbRGBA(dark.shadowColor ?? .clear).a, 0.48, "深色外柔影 alpha 0.48")
    expectRGB(tb, dark.textPrimary, 0xF0F3F7, "深色主文字冷白 #F0F3F7")
    tb.expectClose(srgbRGBA(dark.textSecondary).a, 0.66, "深色次要文字 0.66")
    tb.expectClose(srgbRGBA(dark.textMuted).a, 0.48, "深色弱文字 0.48")
    tb.expectClose(srgbRGBA(dark.textDisabled).a, 0.38, "深色禁用文字 0.38")
    tb.expectClose(srgbRGBA(dark.buttonFillColor).a, 0.13, "深色按钮底 0.13")
    tb.expectClose(srgbRGBA(dark.buttonHoverFillColor).a, 0.26, "深色按钮悬停 0.26")
    tb.expectClose(srgbRGBA(dark.disabledFillColor).a, 0.05, "深色禁用按钮底 0.05")

    // 主题强调色（墨青：两套深浅同色相）
    expectRGB(tb, PanelStyle.themeAccentColor, 0x0E7A70, "主题强调色（浅色实底）墨青 #0E7A70")
    expectRGB(tb, PanelStyle.themeAccentInkLight, 0x0B6E65, "浅色强调墨色 #0B6E65")
    expectRGB(tb, PanelStyle.themeAccentInkDark, 0x5FDCCC, "深色强调墨色 #5FDCCC")
    expectRGB(tb, dark.accentColor, 0x137F74, "深色强调色实底 #137F74")
    expectRGB(tb, dark.accentHoverColor, 0x1A8E82, "深色强调色悬停 #1A8E82")
    expectRGB(tb, dark.accentGradientTopColor, 0x1F9B8E, "深色强调渐变上端 #1F9B8E")
    expectRGB(tb, dark.accentGradientBottomColor, 0x0F7168, "深色强调渐变下端 #0F7168")
    expectRGB(tb, dark.accentInkColor, 0x5FDCCC, "深色强调墨色 = 薄荷青 #5FDCCC")
    tb.expect(dark.primaryFillColor.isEqual(dark.accentColor), "深色主按钮底 = 强调色（不再是白）")
    tb.expect(dark.activeFillColor.isEqual(dark.accentColor), "深色选中态底 = 强调色")
    expectRGB(tb, dark.textOnPrimary, 0xFFFDF9, "深色主按钮文字 = 暖白 #FFFDF9")
    tb.expect(dark.textOnActive.isEqual(dark.textOnPrimary), "深色选中态文字 = 暖白")
    tb.expect(dark.focusRingColor.isEqual(dark.accentInkColor), "深色焦点环 = 强调墨色")
    tb.expectClose(dark.focusRingWidth, 2, "深色焦点环 2pt")
    tb.expectClose(srgbRGBA(dark.trackFillColor).a, 0.22, "深色轨道底 0.22")
    tb.expectClose(srgbRGBA(dark.hoverOverlayColor).a, 0.05, "深色悬停叠加 alpha 0.05")
    tb.expectClose(srgbRGBA(dark.hoverBorderColor).a, 0.38, "深色悬停描边 alpha 0.38")
    tb.expectClose(srgbRGBA(dark.wellFillColor).a, 0.38, "深色凹槽底 alpha 0.38")
    tb.expectClose(srgbRGBA(dark.outerStrokeColor).a, 0.45, "深色外描边 alpha 0.45")
    expectRGB(tb, dark.textOnAccentColor, 0xFFFDF9, "深色强调色上文字 = 暖白")
    expectRGB(tb, dark.successColor, 0x3ADB83, "深色成功色 #3ADB83")
    tb.expect(contrastRatio(dark.textPrimary, dark.fillColor) >= 7, "深色正文对比度 ≥ 7:1")
    tb.expect(contrastRatio(dark.textOnPrimary, dark.accentColor) >= 4.5, "深色主按钮白字对比度 ≥ 4.5:1")
    tb.expect(contrastRatio(dark.textOnPrimary, dark.accentGradientTopColor) >= 3.2, "深色主按钮渐变上端仍够读")
    tb.expect(contrastRatio(dark.accentInkColor, dark.fillColor) >= 4.5, "深色强调墨色对比度 ≥ 4.5:1")
    let darkDefault = PanelStyle.palette(options: .standard)
    tb.expectEqual(darkDefault.isDark, true, "palette(options:) 默认仍是深色（旧行为不变）")
    tb.expect(darkDefault.fillColor.isEqual(dark.fillColor), "默认调色板 = 深色常态色值")
    let darkLegacy = PanelStyle.palette(increaseContrast: false, reduceTransparency: false)
    tb.expectEqual(darkLegacy.isDark, true, "palette(contrast:transparency:) 默认深色")

    // ============================================================
    // MARK: - 5) PanelStyle 浅色一套（暖白纸感 + 墨青强调色）
    // ============================================================

    let light = PanelStyle.palette(options: .standard, isDark: false)
    tb.expect(!light.isDark, "浅色调色板 isDark = false")
    expectRGB(tb, light.fillColor, 0xFBF8F3, alpha: 0.95, "浅色常态底色暖米白 #FBF8F3 @ 0.95")
    tb.expect(srgbRGBA(light.fillColor).r > srgbRGBA(light.fillColor).b, "浅色底色偏暖（红 > 蓝）")
    tb.expect(light.highlightColor != nil, "浅色常态保留顶部高光")
    tb.expect(light.shadeColor != nil, "浅色常态带底部内阴影（上亮下暗）")
    tb.expect(light.shadowColor != nil, "浅色常态带外柔影")
    tb.expectClose(srgbRGBA(light.shadowColor ?? .clear).a, 0.20, "浅色外柔影 alpha 0.20")
    expectRGB(tb, light.borderColor, 0x4A3B2E, alpha: 0.22, "浅色边框暖棕 #4A3B2E @ 0.22")
    tb.expectClose(light.borderWidth, 1, "浅色常态边框 1pt")
    expectRGB(tb, light.textPrimary, 0x2B2622, "浅色主文字暖深灰 #2B2622")
    tb.expectClose(srgbRGBA(light.textPrimary).a, 1.0, "浅色主文字不透明")
    tb.expectClose(srgbRGBA(light.textSecondary).a, 0.70, "浅色次要文字 0.70")
    tb.expectClose(srgbRGBA(light.textMuted).a, 0.52, "浅色弱文字 0.52")
    tb.expectClose(srgbRGBA(light.textDisabled).a, 0.36, "浅色禁用文字 0.36")
    tb.expectClose(srgbRGBA(light.buttonFillColor).a, 0.08, "浅色按钮底 alpha 0.08")
    tb.expectClose(srgbRGBA(light.buttonHoverFillColor).a, 0.15, "浅色按钮悬停 alpha 0.15")
    tb.expectClose(srgbRGBA(light.disabledFillColor).a, 0.04, "浅色禁用按钮底 alpha 0.04")
    expectRGB(tb, light.accentColor, 0x0E7A70, "浅色强调色实底 = 墨青 #0E7A70")
    expectRGB(tb, light.accentHoverColor, 0x0B675F, "浅色强调色悬停 #0B675F")
    expectRGB(tb, light.accentGradientTopColor, 0x16897E, "浅色强调渐变上端 #16897E")
    expectRGB(tb, light.accentGradientBottomColor, 0x0C6B62, "浅色强调渐变下端 #0C6B62")
    expectRGB(tb, light.accentInkColor, 0x0B6E65, "浅色强调墨色 = 深墨青 #0B6E65")
    tb.expect(light.primaryFillColor.isEqual(light.accentColor), "浅色主按钮底 = 强调色（不再是深墨灰）")
    tb.expect(light.activeFillColor.isEqual(light.accentColor), "浅色选中态底 = 强调色")
    expectRGB(tb, light.textOnPrimary, 0xFFFDF9, "浅色主按钮文字 = 暖白 #FFFDF9")
    tb.expect(light.textOnActive.isEqual(light.textOnPrimary), "浅色选中态文字 = 暖白")
    tb.expectClose(srgbRGBA(light.trackFillColor).a, 0.16, "浅色滑轨底 alpha 0.16")
    tb.expect(light.focusRingColor.isEqual(light.accentInkColor), "浅色焦点环 = 强调墨色")
    tb.expectClose(light.focusRingWidth, 2, "浅色焦点环 2pt")
    tb.expectClose(srgbRGBA(light.hoverOverlayColor).a, 0.05, "浅色悬停叠加 alpha 0.05")
    tb.expectClose(srgbRGBA(light.hoverBorderColor).a, 0.30, "浅色悬停描边 alpha 0.30")
    tb.expectClose(srgbRGBA(light.wellFillColor).a, 0.09, "浅色凹槽底 alpha 0.09")
    tb.expectClose(srgbRGBA(light.outerStrokeColor).a, 0.26, "浅色外描边 alpha 0.26")
    expectRGB(tb, light.textOnAccentColor, 0xFFFDF9, "浅色强调色上文字 = 暖白")
    expectRGB(tb, light.successColor, 0x1E8E4E, "浅色成功色 #1E8E4E")
    // 深色文字层次：次要 > 弱 > 禁用（可读性递减）
    tb.expect(srgbRGBA(light.textSecondary).a > srgbRGBA(light.textMuted).a
              && srgbRGBA(light.textMuted).a > srgbRGBA(light.textDisabled).a,
              "浅色文字层次：次要 > 弱 > 禁用")
    // 对比度：浅色暖白底上的正文 / 次要文字 / 强调墨色 / 主按钮白字都达标
    tb.expect(contrastRatio(light.textPrimary, light.fillColor) >= 10, "浅色正文对比度 ≥ 10:1")
    tb.expect(contrastRatio(light.textSecondary, light.fillColor) >= 4.5, "浅色次要文字对比度 ≥ 4.5:1")
    tb.expect(contrastRatio(light.accentInkColor, light.fillColor) >= 4.5, "浅色强调墨色对比度 ≥ 4.5:1")
    tb.expect(contrastRatio(light.textOnPrimary, light.accentColor) >= 4.5, "浅色主按钮白字对比度 ≥ 4.5:1")
    tb.expect(contrastRatio(light.textOnPrimary, light.accentGradientBottomColor) >= 5, "浅色主按钮渐变下端白字 ≥ 5:1")
    tb.expect(contrastRatio(light.textOnPrimary, light.accentGradientTopColor) >= 3.2, "浅色主按钮渐变上端仍够读")

    // Reduce Transparency（浅色）：不透明 + 去掉顶部高光 / 内阴影，强调色实底
    let lightRT = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: false, reduceTransparency: true),
                                     isDark: false)
    tb.expectClose(srgbRGBA(lightRT.fillColor).a, 1.0, "浅色降低透明度：面板不透明")
    tb.expect(lightRT.highlightColor == nil, "浅色降低透明度：去掉顶部高光")
    tb.expect(lightRT.shadeColor == nil, "浅色降低透明度：去掉底部内阴影")
    expectRGB(tb, lightRT.borderColor, 0x4A3B2E, alpha: 0.36, "浅色降低透明度：边框 0.36")
    tb.expectClose(srgbRGBA(lightRT.buttonFillColor).a, 0.12, "浅色降低透明度：按钮底 0.12")
    tb.expectClose(srgbRGBA(lightRT.buttonHoverFillColor).a, 0.22, "浅色降低透明度：按钮悬停 0.22")
    tb.expectClose(srgbRGBA(lightRT.textSecondary).a, 0.80, "浅色降低透明度：次要文字 0.80")
    tb.expectClose(srgbRGBA(lightRT.textMuted).a, 0.64, "浅色降低透明度：弱文字 0.64")
    tb.expectClose(srgbRGBA(lightRT.wellFillColor).a, 0.26, "浅色降低透明度：凹槽底 0.26")
    tb.expectClose(lightRT.borderWidth, 1, "浅色降低透明度：边框仍 1pt")
    tb.expect(lightRT.shadowColor != nil, "浅色降低透明度：仍留外柔影")
    tb.expect(lightRT.accentColor.isEqual(light.accentColor), "浅色降低透明度：强调色实底不变")

    // Increase Contrast（浅色）：暖白实底 + 2pt 粗边框 + 文字 / 禁用态 / 轨道 / 焦点环增强 + 去装饰
    let lightHC = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: false),
                                     isDark: false)
    expectRGB(tb, lightHC.fillColor, 0xFFFDF9, "浅色增强对比度：暖白实底 #FFFDF9")
    tb.expectClose(srgbRGBA(lightHC.fillColor).a, 1.0, "浅色增强对比度：底不透明")
    tb.expect(lightHC.highlightColor == nil, "浅色增强对比度：无高光渐变")
    tb.expect(lightHC.shadeColor == nil, "浅色增强对比度：无底部内阴影")
    tb.expect(lightHC.shadowColor == nil, "浅色增强对比度：去外柔影装饰")
    expectRGB(tb, lightHC.borderColor, 0x4A3B2E, alpha: 0.85, "浅色增强对比度：边框 0.85")
    tb.expectClose(lightHC.borderWidth, 2, "浅色增强对比度：边框 2pt")
    tb.expectClose(srgbRGBA(lightHC.buttonFillColor).a, 0.18, "浅色增强对比度：按钮底 0.18")
    tb.expectClose(srgbRGBA(lightHC.buttonHoverFillColor).a, 0.34, "浅色增强对比度：按钮悬停 0.34")
    tb.expectClose(srgbRGBA(lightHC.textSecondary).a, 0.96, "浅色增强对比度：次要文字 0.96")
    tb.expectClose(srgbRGBA(lightHC.textMuted).a, 0.88, "浅色增强对比度：弱文字 0.88")
    tb.expectClose(srgbRGBA(lightHC.textDisabled).a, 0.64, "浅色增强对比度：禁用文字 0.64")
    tb.expectClose(srgbRGBA(lightHC.trackFillColor).a, 0.42, "浅色增强对比度：滑轨 0.42")
    tb.expect(lightHC.accentColor.isEqual(light.accentColor), "浅色增强对比度：强调色仍实底墨青")
    tb.expect(lightHC.focusRingColor.isEqual(light.accentInkColor), "浅色增强对比度：焦点环保持强调墨色")
    tb.expectClose(lightHC.focusRingWidth, 3, "浅色增强对比度：焦点环 3pt")
    tb.expect(srgbRGBA(lightHC.textSecondary).a > srgbRGBA(light.textSecondary).a,
              "浅色增强对比度：次要文字对比度高于常态")
    tb.expect(srgbRGBA(lightHC.borderColor).a > srgbRGBA(light.borderColor).a,
              "浅色增强对比度：边框对比度高于常态")

    // 两个选项同时开（浅色）：沿用增强对比度，且保持不透明
    let lightBoth = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: true),
                                       isDark: false)
    tb.expectClose(srgbRGBA(lightBoth.fillColor).a, 1.0, "浅色同时开启：不透明")
    tb.expectClose(lightBoth.borderWidth, 2, "浅色同时开启：边框 2pt")
    tb.expect(lightBoth.highlightColor == nil, "浅色同时开启：无高光")
    tb.expect(lightBoth.shadowColor == nil, "浅色同时开启：无外柔影")

    // 深色 + 辅助功能选项
    let darkHC = PanelStyle.palette(increaseContrast: true, reduceTransparency: false, isDark: true)
    expectRGB(tb, darkHC.fillColor, 0x0C1016, "深色增强对比度：底色更深 #0C1016")
    tb.expectClose(srgbRGBA(darkHC.fillColor).a, 1.0, "深色增强对比度：不透明")
    tb.expectClose(srgbRGBA(darkHC.borderColor).a, 0.88, "深色增强对比度：边框 0.88")
    tb.expectClose(darkHC.borderWidth, 2, "深色增强对比度：边框 2pt")
    tb.expect(darkHC.highlightColor == nil, "深色增强对比度：无高光")
    tb.expect(darkHC.shadeColor == nil, "深色增强对比度：无内阴影")
    tb.expect(darkHC.shadowColor == nil, "深色增强对比度：无外柔影")
    tb.expect(darkHC.primaryFillColor.isEqual(darkHC.accentColor), "深色增强对比度：强调色实底（不渐变）")
    tb.expectClose(darkHC.focusRingWidth, 3, "深色增强对比度：焦点环 3pt")
    let darkRT = PanelStyle.palette(increaseContrast: false, reduceTransparency: true, isDark: true)
    tb.expectClose(srgbRGBA(darkRT.fillColor).a, 1.0, "深色降低透明度：不透明")
    tb.expect(darkRT.highlightColor == nil, "深色降低透明度：无高光")
    tb.expect(darkRT.shadeColor == nil, "深色降低透明度：无内阴影")
    tb.expect(darkRT.shadowColor != nil, "深色降低透明度：仍留外柔影")
    tb.expectClose(srgbRGBA(darkRT.borderColor).a, 0.34, "深色降低透明度：边框 0.34")
    tb.expectClose(srgbRGBA(darkRT.textSecondary).a, 0.78, "深色降低透明度：次要文字 0.78")
    tb.expect(darkRT.accentColor.isEqual(dark.accentColor), "深色降低透明度：强调色实底不变")

    // 旧静态常量与深色一套口径一致
    expectRGB(tb, PanelStyle.fillColor, 0x171C24, alpha: 0.94, "静态 fillColor = 深色底色 #171C24 @ 0.94")
    expectRGB(tb, PanelStyle.borderColor, 0xC7D6EC, alpha: 0.20, "静态 borderColor = 深色边框 0.20")
    tb.expectClose(srgbRGBA(PanelStyle.buttonFillColor).a, 0.13, "静态 buttonFillColor 0.13")
    tb.expectClose(srgbRGBA(PanelStyle.buttonHoverFillColor).a, 0.26, "静态 buttonHoverFillColor 0.26")

    // ============================================================
    // MARK: - 6) appearanceKey：深浅 + 辅助功能选项全拼进缓存键
    // ============================================================

    tb.expectEqual(PanelStyle.appearanceKey(isDark: true, options: .standard), "dark-n-op", "深色默认 key")
    tb.expectEqual(PanelStyle.appearanceKey(isDark: false, options: .standard), "light-n-op", "浅色默认 key")
    tb.expectEqual(PanelStyle.appearanceKey(isDark: true,
                                            options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: false)),
                   "dark-hc-op", "深色增强对比度 key")
    tb.expectEqual(PanelStyle.appearanceKey(isDark: false,
                                            options: PanelStyle.DisplayOptions(increaseContrast: false, reduceTransparency: true)),
                   "light-n-rt", "浅色降低透明度 key")
    tb.expectEqual(PanelStyle.appearanceKey(isDark: false,
                                            options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: true)),
                   "light-hc-rt", "浅色增强对比度+降低透明度 key")
    var keys = Set<String>()
    for isDark in [true, false] {
        for hc in [true, false] {
            for rt in [true, false] {
                keys.insert(PanelStyle.appearanceKey(
                    isDark: isDark,
                    options: PanelStyle.DisplayOptions(increaseContrast: hc, reduceTransparency: rt)))
            }
        }
    }
    tb.expectEqual(keys.count, 8, "深浅 × 增强对比度 × 降低透明度 共 8 个互不相同的 key")
    tb.expectEqual(PanelStyle.appearanceKey,
                   PanelStyle.appearanceKey(isDark: PanelStyle.currentIsDark, options: .current),
                   "当前 appearanceKey 与生效深浅 / 当前辅助功能选项同口径")
    tb.expectEqual(PanelStyle.currentPalette.isDark, PanelStyle.currentIsDark,
                   "currentPalette 的深浅与 currentIsDark 一致")

    // ============================================================
    // MARK: - 7) 新增外观文案在 9 份译文表里都有译文（非空、非英文回退）
    // ============================================================

    let appearanceKeys = [
        "外观\u{1F}Appearance",
        "浅色\u{1F}Light",
        "深色\u{1F}Dark",
        "浮层面板（工具栏 / 色盘 / 长截图预览 / 贴图 / 通知等）按这里选择的外观显示；「跟随系统」随 macOS 深浅色自动切换。\u{1F}Floating panels (toolbar, color picker, long-screenshot preview, pins, notifications, etc.) use this appearance. \"Follow System\" tracks the macOS light or dark mode automatically."
    ]
    for lang in L10nCatalog.languages {
        var ok = true
        for key in appearanceKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty,
                  value != key.components(separatedBy: "\u{1F}").last else {
                ok = false
                break
            }
        }
        tb.expect(ok, "\(lang) 外观新增文案 4 条译文完整")
    }

    // ============================================================
    // MARK: - 8) 绘制冒烟：fillAccent（渐变 / 实底）与 fillPanel（暖冷底）取像素
    // ============================================================

    func renderCanvas(_ size: CGSize, background: NSColor, draw: () -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        background.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
    func pixelRGB(_ rep: NSBitmapImageRep, x: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return (-1, -1, -1) }
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    // fillAccent：Reduce Transparency 实底 = accentColor；常态上亮下深（渐变）
    let accentRect = CGRect(x: 10, y: 10, width: 80, height: 28)
    if let rep = renderCanvas(CGSize(width: 100, height: 48), background: .black, draw: {
        PanelStyle.fillAccent(in: accentRect, cornerRadius: 6, palette: lightRT)
    }) {
        let center = pixelRGB(rep, x: 50, y: 24)
        let accent = srgbRGBA(lightRT.accentColor)
        tb.expectClose(center.r, accent.r, "RT 强调胶囊实底 R = accentColor", tolerance: 0.02)
        tb.expectClose(center.g, accent.g, "RT 强调胶囊实底 G = accentColor", tolerance: 0.02)
        tb.expectClose(center.b, accent.b, "RT 强调胶囊实底 B = accentColor", tolerance: 0.02)
    } else {
        tb.expect(false, "建位图 context 失败（RT fillAccent）")
    }
    if let rep = renderCanvas(CGSize(width: 100, height: 48), background: .black, draw: {
        PanelStyle.fillAccent(in: accentRect, cornerRadius: 6, palette: light)
    }) {
        let top = pixelRGB(rep, x: 50, y: 12)
        let bottom = pixelRGB(rep, x: 50, y: 35)
        tb.expect(top.g > bottom.g, "常态强调胶囊上端比下端亮（轻微竖向渐变）")
        tb.expect(top.g != bottom.g, "常态强调胶囊确实用了渐变（不是实底）")
        let center = pixelRGB(rep, x: 50, y: 24)
        let accent = srgbRGBA(light.accentColor)
        tb.expect(abs(center.r - accent.r) > 0.004 || abs(center.g - accent.g) > 0.004,
                  "常态强调胶囊中心色不同于纯实底 accentColor")
    } else {
        tb.expect(false, "建位图 context 失败（常态 fillAccent）")
    }
    if let rep = renderCanvas(CGSize(width: 100, height: 48), background: .black, draw: {
        PanelStyle.fillAccent(in: accentRect, cornerRadius: 6, palette: lightHC)
    }) {
        let center = pixelRGB(rep, x: 50, y: 24)
        let accent = srgbRGBA(lightHC.accentColor)
        tb.expectClose(center.g, accent.g, "HC 强调胶囊实底（无渐变）", tolerance: 0.02)
    }
    // fillPanel：深色底偏冷、浅色底偏暖（都压在白底上）
    let panelRect = CGRect(x: 10, y: 10, width: 80, height: 44)
    if let rep = renderCanvas(CGSize(width: 100, height: 64), background: .white, draw: {
        PanelStyle.fillPanel(in: panelRect, palette: light, shadow: false)
    }) {
        let center = pixelRGB(rep, x: 50, y: 32)
        tb.expect(center.r > center.b + 0.02, "浅色面板压在白底上仍呈暖米白（R > B）")
        tb.expect(center.r > 0.85 && center.g > 0.85, "浅色面板是高明度暖白")
    }
    if let rep = renderCanvas(CGSize(width: 100, height: 64), background: .white, draw: {
        PanelStyle.fillPanel(in: panelRect, palette: dark, shadow: false)
    }) {
        let center = pixelRGB(rep, x: 50, y: 32)
        tb.expect(center.b > center.r, "深色面板是冷调深底（B > R）")
        tb.expect(center.r < 0.25, "深色面板仍是深色底")
    }
    if let rep = renderCanvas(CGSize(width: 100, height: 64), background: .white, draw: {
        PanelStyle.fillPanel(in: panelRect, palette: lightHC, shadow: false)
    }) {
        let center = pixelRGB(rep, x: 50, y: 32)
        let fill = srgbRGBA(lightHC.fillColor)
        tb.expectClose(center.r, fill.r, "HC 浅色面板 = 不透明暖白实底（无渐变）", tolerance: 0.02)
    }
    // fillAccent 暂停态：hover 层叠加后仍不透明、colors 合理
    if let rep = renderCanvas(CGSize(width: 100, height: 48), background: .black, draw: {
        PanelStyle.fillAccent(in: accentRect, cornerRadius: 6, palette: dark, hovered: true)
    }) {
        let center = pixelRGB(rep, x: 50, y: 24)
        let accent = srgbRGBA(dark.accentColor)
        tb.expect(center.b > center.r && center.g > 0.30, "深色悬停强调胶囊仍为青绿色")
        tb.expect(center.g > accent.g - 0.02, "深色悬停不比常态暗")
    }

    if tb.failures == 0 {
        print("✅ 外观主题 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 外观主题 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
