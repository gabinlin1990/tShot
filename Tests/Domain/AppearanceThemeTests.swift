import Cocoa
import CoreGraphics

private let tb = TestBed("AppearanceThemeTests.swift")

// 外观主题（设置 → 通用 → 外观：跟随系统 / 浅色 / 深色）单测：
// - AppearanceMode 三态 / 强制 NSAppearance / 文案
// - 深 / 浅解析（纯函数 + NSAppearance + 无 NSApp 回退 AppleInterfaceStyle）
// - AppearancePreferencesStore 版本化快照持久化 / 损坏回退 / 默认「跟随系统」
// - PanelStyle 浅色调色板（普通 / Reduce Transparency / Increase Contrast / 两者同时）
//   与深色一套（数值不变）
// - appearanceKey 把深浅与辅助功能选项都拼进去（8 种组合互不相同）
// - 设置变更通知（同值不发）、9 份译文表新增外观文案

private final class AppearanceNotificationCounter {
    var count = 0
}

private func appearanceGray(_ color: NSColor) -> (white: CGFloat, alpha: CGFloat) {
    let converted = color.usingColorSpace(.genericGray) ?? color
    return (converted.whiteComponent, converted.alphaComponent)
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
    // MARK: - 4) PanelStyle 深色一套（数值不变 + 新增语义字段）
    // ============================================================

    let dark = PanelStyle.palette(options: .standard, isDark: true)
    tb.expect(dark.isDark, "深色调色板 isDark = true")
    tb.expectClose(appearanceGray(dark.fillColor).white, 0.11, "深色常态底色 white 0.11")
    tb.expectClose(appearanceGray(dark.fillColor).alpha, 0.94, "深色常态底色 alpha 0.94")
    tb.expectClose(appearanceGray(dark.borderColor).alpha, 0.18, "深色常态边框 0.18")
    tb.expectClose(dark.borderWidth, 1, "深色常态边框 1pt")
    tb.expect(dark.highlightColor != nil, "深色常态保留顶部高光")
    tb.expectClose(appearanceGray(dark.textPrimary).white, 1.0, "深色主文字 white 1.0")
    tb.expectClose(appearanceGray(dark.textSecondary).alpha, 0.62, "深色次要文字 0.62")
    tb.expectClose(appearanceGray(dark.textOnPrimary).white, 0.0, "深色主按钮文字 = 黑")
    tb.expectClose(appearanceGray(dark.primaryFillColor).white, 1.0, "深色主按钮底色 = 白")
    tb.expectClose(appearanceGray(dark.activeFillColor).white, 1.0, "深色反色高亮底 = 白")
    tb.expectClose(appearanceGray(dark.textOnActive).white, 0.0, "深色反色高亮文字 = 黑")
    tb.expectClose(appearanceGray(dark.hoverOverlayColor).alpha, 0.05, "深色悬停叠加 alpha 0.05")
    tb.expectClose(appearanceGray(dark.hoverBorderColor).alpha, 0.35, "深色悬停描边 alpha 0.35")
    tb.expectClose(appearanceGray(dark.wellFillColor).alpha, 0.35, "深色凹槽底 alpha 0.35")
    tb.expectClose(appearanceGray(dark.outerStrokeColor).alpha, 0.35, "深色外描边 alpha 0.35")
    tb.expectClose(appearanceGray(dark.textOnAccentColor).white, 1.0, "深色强调色上文字 = 白")
    tb.expect((dark.successColor.usingColorSpace(.sRGB)?.redComponent ?? -1) < 0.30, "深色成功色偏绿")
    let darkDefault = PanelStyle.palette(options: .standard)
    tb.expectEqual(darkDefault.isDark, true, "palette(options:) 默认仍是深色（旧行为不变）")
    tb.expectClose(appearanceGray(darkDefault.fillColor).white, 0.11, "默认调色板底色 0.11")
    let darkLegacy = PanelStyle.palette(increaseContrast: false, reduceTransparency: false)
    tb.expectEqual(darkLegacy.isDark, true, "palette(contrast:transparency:) 默认深色")

    // ============================================================
    // MARK: - 5) PanelStyle 浅色一套
    // ============================================================

    let light = PanelStyle.palette(options: .standard, isDark: false)
    let lightFill = appearanceGray(light.fillColor)
    tb.expect(!light.isDark, "浅色调色板 isDark = false")
    tb.expectClose(lightFill.white, 0.96, "浅色常态底色 white 0.96（半透明白/浅灰）")
    tb.expectClose(lightFill.alpha, 0.94, "浅色常态底色 alpha 0.94（略透）")
    tb.expect(light.highlightColor != nil, "浅色常态保留顶部高光")
    let lightBorder = appearanceGray(light.borderColor)
    tb.expectClose(lightBorder.white, 0.0, "浅色边框 = 黑")
    tb.expectClose(lightBorder.alpha, 0.16, "浅色常态边框 alpha 0.16")
    tb.expectClose(light.borderWidth, 1, "浅色常态边框 1pt")
    tb.expectClose(appearanceGray(light.textPrimary).white, 0.0, "浅色主文字 = 黑")
    tb.expectClose(appearanceGray(light.textPrimary).alpha, 1.0, "浅色主文字不透明")
    tb.expectClose(appearanceGray(light.textSecondary).alpha, 0.68, "浅色次要文字 0.68")
    tb.expectClose(appearanceGray(light.textMuted).alpha, 0.48, "浅色弱文字 0.48")
    tb.expectClose(appearanceGray(light.textDisabled).alpha, 0.36, "浅色禁用文字 0.36")
    tb.expectClose(appearanceGray(light.buttonFillColor).alpha, 0.07, "浅色按钮底 alpha 0.07")
    tb.expectClose(appearanceGray(light.buttonHoverFillColor).alpha, 0.14, "浅色按钮悬停 alpha 0.14")
    tb.expectClose(appearanceGray(light.disabledFillColor).alpha, 0.04, "浅色禁用按钮底 alpha 0.04")
    tb.expectClose(appearanceGray(light.primaryFillColor).white, 0.12, "浅色主按钮底 = 深墨 0.12")
    tb.expectClose(appearanceGray(light.primaryFillColor).alpha, 1.0, "浅色主按钮底不透明")
    tb.expectClose(appearanceGray(light.primaryHoverFillColor).white, 0.24, "浅色主按钮悬停 0.24")
    tb.expectClose(appearanceGray(light.textOnPrimary).white, 1.0, "浅色主按钮文字 = 白")
    tb.expectClose(appearanceGray(light.activeFillColor).white, 0.12, "浅色反色高亮底 = 深墨 0.12")
    tb.expectClose(appearanceGray(light.textOnActive).white, 1.0, "浅色反色高亮文字 = 白")
    tb.expectClose(appearanceGray(light.trackFillColor).alpha, 0.16, "浅色滑轨底 alpha 0.16")
    tb.expectClose(appearanceGray(light.focusRingColor).white, 0.0, "浅色焦点环 = 黑")
    tb.expectClose(light.focusRingWidth, 2, "浅色焦点环 2pt")
    tb.expectClose(appearanceGray(light.hoverOverlayColor).alpha, 0.05, "浅色悬停叠加 alpha 0.05")
    tb.expectClose(appearanceGray(light.hoverBorderColor).alpha, 0.25, "浅色悬停描边 alpha 0.25")
    tb.expectClose(appearanceGray(light.wellFillColor).alpha, 0.12, "浅色凹槽底 alpha 0.12")
    tb.expectClose(appearanceGray(light.outerStrokeColor).alpha, 0.22, "浅色外描边 alpha 0.22")
    tb.expectClose(appearanceGray(light.textOnAccentColor).white, 1.0, "浅色强调色上文字 = 白")
    tb.expectClose(light.successColor.usingColorSpace(.sRGB)?.greenComponent ?? -1, 0.60, "浅色成功色更深")
    // 深色文字层次：次要 > 弱 > 禁用（可读性递减）
    tb.expect(appearanceGray(light.textSecondary).alpha > appearanceGray(light.textMuted).alpha
              && appearanceGray(light.textMuted).alpha > appearanceGray(light.textDisabled).alpha,
              "浅色文字层次：次要 > 弱 > 禁用")

    // Reduce Transparency（浅色）：不透明 + 去掉顶部高光
    let lightRT = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: false, reduceTransparency: true),
                                     isDark: false)
    tb.expectClose(appearanceGray(lightRT.fillColor).alpha, 1.0, "浅色降低透明度：面板不透明")
    tb.expect(lightRT.highlightColor == nil, "浅色降低透明度：去掉顶部高光")
    tb.expectClose(appearanceGray(lightRT.borderColor).alpha, 0.30, "浅色降低透明度：边框 0.30")
    tb.expectClose(appearanceGray(lightRT.buttonFillColor).alpha, 0.10, "浅色降低透明度：按钮底 0.10")
    tb.expectClose(appearanceGray(lightRT.buttonHoverFillColor).alpha, 0.20, "浅色降低透明度：按钮悬停 0.20")
    tb.expectClose(appearanceGray(lightRT.textSecondary).alpha, 0.78, "浅色降低透明度：次要文字 0.78")
    tb.expectClose(appearanceGray(lightRT.textMuted).alpha, 0.62, "浅色降低透明度：弱文字 0.62")
    tb.expectClose(appearanceGray(lightRT.wellFillColor).alpha, 0.28, "浅色降低透明度：凹槽底 0.28")
    tb.expectClose(lightRT.borderWidth, 1, "浅色降低透明度：边框仍 1pt")

    // Increase Contrast（浅色）：纯白实底 + 2pt 粗边框 + 文字 / 禁用态 / 轨道 / 焦点环增强
    let lightHC = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: false),
                                     isDark: false)
    tb.expectClose(appearanceGray(lightHC.fillColor).white, 1.0, "浅色增强对比度：纯白底")
    tb.expectClose(appearanceGray(lightHC.fillColor).alpha, 1.0, "浅色增强对比度：底不透明")
    tb.expect(lightHC.highlightColor == nil, "浅色增强对比度：无高光渐变")
    tb.expectClose(appearanceGray(lightHC.borderColor).alpha, 0.80, "浅色增强对比度：边框 0.80")
    tb.expectClose(lightHC.borderWidth, 2, "浅色增强对比度：边框 2pt")
    tb.expectClose(appearanceGray(lightHC.buttonFillColor).alpha, 0.18, "浅色增强对比度：按钮底 0.18")
    tb.expectClose(appearanceGray(lightHC.buttonHoverFillColor).alpha, 0.32, "浅色增强对比度：按钮悬停 0.32")
    tb.expectClose(appearanceGray(lightHC.textSecondary).alpha, 0.95, "浅色增强对比度：次要文字 0.95")
    tb.expectClose(appearanceGray(lightHC.textMuted).alpha, 0.88, "浅色增强对比度：弱文字 0.88")
    tb.expectClose(appearanceGray(lightHC.textDisabled).alpha, 0.62, "浅色增强对比度：禁用文字 0.62")
    tb.expectClose(appearanceGray(lightHC.trackFillColor).alpha, 0.40, "浅色增强对比度：滑轨 0.40")
    tb.expectClose(appearanceGray(lightHC.primaryFillColor).white, 0.0, "浅色增强对比度：主按钮底纯黑")
    tb.expectClose(appearanceGray(lightHC.activeFillColor).white, 0.0, "浅色增强对比度：高亮底纯黑")
    tb.expectClose(lightHC.focusRingWidth, 3, "浅色增强对比度：焦点环 3pt")
    tb.expect(appearanceGray(lightHC.textSecondary).alpha > appearanceGray(light.textSecondary).alpha,
              "浅色增强对比度：次要文字对比度高于常态")
    tb.expect(appearanceGray(lightHC.borderColor).alpha > appearanceGray(light.borderColor).alpha,
              "浅色增强对比度：边框对比度高于常态")

    // 两个选项同时开（浅色）：沿用增强对比度，且保持不透明
    let lightBoth = PanelStyle.palette(options: PanelStyle.DisplayOptions(increaseContrast: true, reduceTransparency: true),
                                       isDark: false)
    tb.expectClose(appearanceGray(lightBoth.fillColor).alpha, 1.0, "浅色同时开启：不透明")
    tb.expectClose(lightBoth.borderWidth, 2, "浅色同时开启：边框 2pt")
    tb.expect(lightBoth.highlightColor == nil, "浅色同时开启：无高光")

    // 深色 + 辅助功能选项（数值不变）
    let darkHC = PanelStyle.palette(increaseContrast: true, reduceTransparency: false, isDark: true)
    tb.expectClose(appearanceGray(darkHC.fillColor).white, 0.05, "深色增强对比度：底色 0.05")
    tb.expectClose(appearanceGray(darkHC.fillColor).alpha, 1.0, "深色增强对比度：不透明")
    tb.expectClose(darkHC.borderWidth, 2, "深色增强对比度：边框 2pt")
    let darkRT = PanelStyle.palette(increaseContrast: false, reduceTransparency: true, isDark: true)
    tb.expectClose(appearanceGray(darkRT.fillColor).alpha, 1.0, "深色降低透明度：不透明")
    tb.expect(darkRT.highlightColor == nil, "深色降低透明度：无高光")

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

    if tb.failures == 0 {
        print("✅ 外观主题 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 外观主题 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
