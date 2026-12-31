import Cocoa
import CoreGraphics

private let tb = TestBed("DestructiveStyleTests.swift")

// 破坏性操作（删除 / 清空 / 丢弃 / 重置等）统一样式单测：
// - PanelStyle 危险色 token：深 / 浅两套 + 增强对比度 / 降低透明度 8 种组合的对比度、逐档加浓
// - fillDangerButton 小位图绘制冒烟（常态 / 悬停红底更深）
// - DestructiveConfirmation 按钮角色与顺序（取消在前默认、危险项在后 destructve）+ 文案（数量 / 不可逆）
// - DestructiveUI：标准按钮 / 菜单项危险色 attributedTitle（红字、不改文案、可恢复普通样式）
// - PinMenuModel：普通「关闭」不标危险、批量「全部关闭」标危险
// - 9 份 L10nCatalog 新文案齐全、占位符一致

private func dsRGBA(_ color: NSColor) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
    let converted = color.usingColorSpace(.sRGB) ?? color
    return (converted.redComponent, converted.greenComponent, converted.blueComponent, converted.alphaComponent)
}

private func dsComposite(_ fg: NSColor, over bg: NSColor) -> NSColor {
    let f = dsRGBA(fg), b = dsRGBA(bg)
    let a = f.a
    return NSColor(srgbRed: f.r * a + b.r * (1 - a),
                   green: f.g * a + b.g * (1 - a),
                   blue: f.b * a + b.b * (1 - a),
                   alpha: 1)
}

private func dsLuminance(_ color: NSColor) -> CGFloat {
    func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let rgb = dsRGBA(color)
    return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
}

private func dsContrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
    let la = dsLuminance(a), lb = dsLuminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

private func dsExpectRGB(_ color: NSColor, _ hex: UInt32, _ message: String, line: Int = #line) {
    let rgb = dsRGBA(color)
    tb.expectClose(rgb.r, CGFloat((hex >> 16) & 0xFF) / 255, "\(message) R", tolerance: 0.002, line: line)
    tb.expectClose(rgb.g, CGFloat((hex >> 8) & 0xFF) / 255, "\(message) G", tolerance: 0.002, line: line)
    tb.expectClose(rgb.b, CGFloat(hex & 0xFF) / 255, "\(message) B", tolerance: 0.002, line: line)
}

private func dsIsReddish(_ color: NSColor) -> Bool {
    let rgb = dsRGBA(color)
    return rgb.r > rgb.g + 0.12 && rgb.r > rgb.b + 0.12
}

func runDestructiveStyleTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let oldLanguage = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldLanguage {
            UserDefaults.standard.set(oldLanguage, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
        L10n.language = .system
    }

    // ============================================================
    // MARK: 1) 危险色 token（深浅两套 + 辅助功能选项）
    // ============================================================

    let dark = PanelStyle.palette(options: .standard, isDark: true)
    let light = PanelStyle.palette(options: .standard, isDark: false)
    dsExpectRGB(dark.dangerColor, 0xFF8A80, "深色危险字 #FF8A80")
    dsExpectRGB(light.dangerColor, 0x9B1C15, "浅色危险字 #9B1C15")
    tb.expect(dark.dangerFillColor.alphaComponent < dark.dangerHoverFillColor.alphaComponent,
              "深色危险底：悬停比常态浓")
    tb.expect(dark.dangerHoverFillColor.alphaComponent < dark.dangerPressedFillColor.alphaComponent,
              "深色危险底：按下比悬停浓")
    tb.expect(light.dangerFillColor.alphaComponent < light.dangerHoverFillColor.alphaComponent,
              "浅色危险底：悬停比常态浓")
    tb.expect(light.dangerHoverFillColor.alphaComponent < light.dangerPressedFillColor.alphaComponent,
              "浅色危险底：按下比悬停浓")
    tb.expect(!dark.dangerColor.isEqual(dark.accentColor) && !light.dangerColor.isEqual(light.accentColor),
              "危险色不是主题强调色（红 vs 墨青）")
    tb.expect(dsIsReddish(dark.dangerColor) && dsIsReddish(light.dangerColor), "危险色两套都呈红色系")

    // 8 种组合：危险字对面板底、常态 / 悬停 / 按下危险底（叠在面板底上）都 ≥ 4.5:1
    var comboCount = 0
    for isDark in [true, false] {
        for hc in [false, true] {
            for rt in [false, true] {
                comboCount += 1
                let p = PanelStyle.palette(
                    options: PanelStyle.DisplayOptions(increaseContrast: hc, reduceTransparency: rt),
                    isDark: isDark
                )
                let name = "\(isDark ? "深" : "浅")/\(hc ? "HC" : "常态")/\(rt ? "RT" : "透明")"
                tb.expect(dsContrast(p.dangerColor, p.fillColor) >= 4.5,
                          "\(name) 危险字对面板底 ≥ 4.5:1")
                tb.expect(dsContrast(p.dangerColor, dsComposite(p.dangerFillColor, over: p.fillColor)) >= 4.5,
                          "\(name) 危险字对常态危险底 ≥ 4.5:1")
                tb.expect(dsContrast(p.dangerColor, dsComposite(p.dangerHoverFillColor, over: p.fillColor)) >= 4.5,
                          "\(name) 危险字对悬停危险底 ≥ 4.5:1")
                tb.expect(dsContrast(p.dangerColor, dsComposite(p.dangerPressedFillColor, over: p.fillColor)) >= 4.5,
                          "\(name) 危险字对按下危险底 ≥ 4.5:1")
                tb.expect(p.dangerFillColor.alphaComponent < p.dangerHoverFillColor.alphaComponent
                          && p.dangerHoverFillColor.alphaComponent < p.dangerPressedFillColor.alphaComponent,
                          "\(name) 危险底常态 < 悬停 < 按下")
            }
        }
    }
    tb.expectEqual(comboCount, 8, "深浅 × HC × RT = 8 种调色板组合")

    let darkHC = PanelStyle.palette(increaseContrast: true, reduceTransparency: false, isDark: true)
    let lightHC = PanelStyle.palette(increaseContrast: true, reduceTransparency: false, isDark: false)
    tb.expect(darkHC.dangerFillColor.alphaComponent > dark.dangerFillColor.alphaComponent,
              "深色 HC 危险底比常态更实")
    tb.expect(lightHC.dangerFillColor.alphaComponent > light.dangerFillColor.alphaComponent,
              "浅色 HC 危险底比常态更实")
    tb.expect(darkHC.dangerBorderColor.alphaComponent > dark.dangerBorderColor.alphaComponent,
              "深色 HC 危险描边更实")
    tb.expect(lightHC.dangerBorderColor.alphaComponent > light.dangerBorderColor.alphaComponent,
              "浅色 HC 危险描边更实")

    // fillDangerButton 绘制冒烟：常态 / 悬停红底都染红，悬停更深
    func renderDanger(_ palette: PanelStyle.Palette, hovered: Bool, pressed: Bool) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 36,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = CGSize(width: 80, height: 36)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        palette.fillColor.setFill()
        NSBezierPath(rect: CGRect(x: 0, y: 0, width: 80, height: 36)).fill()
        PanelStyle.fillDangerButton(in: CGRect(x: 8, y: 4, width: 64, height: 28), cornerRadius: 6,
                                     palette: palette, hovered: hovered, pressed: pressed)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
    func centerRGB(_ rep: NSBitmapImageRep) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let c = rep.colorAt(x: 40, y: 18)?.usingColorSpace(.sRGB) else { return (-1, -1, -1) }
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }
    if let normal = renderDanger(light, hovered: false, pressed: false),
       let hover = renderDanger(light, hovered: true, pressed: false),
       let pressed = renderDanger(light, hovered: false, pressed: true) {
        let n = centerRGB(normal), h = centerRGB(hover), p = centerRGB(pressed)
        tb.expect(n.r > n.g + 0.03 && n.r > n.b + 0.03, "浅色危险按钮常态红底可见")
        tb.expect(h.r > n.r || h.g < n.g, "浅色危险按钮悬停比常态更红")
        tb.expect(p.r > h.r || p.g < h.g, "浅色危险按钮按下比悬停更红")
    } else {
        tb.expect(false, "建位图 context 失败（fillDangerButton）")
    }
    if let normal = renderDanger(dark, hovered: false, pressed: false),
       let hover = renderDanger(dark, hovered: true, pressed: false) {
        let n = centerRGB(normal), h = centerRGB(hover)
        tb.expect(n.r > n.b, "深色危险按钮常态红底可见")
        tb.expect(h.r > n.r || h.g < n.g, "深色危险按钮悬停比常态更红")
    } else {
        tb.expect(false, "建位图 context 失败（fillDangerButton dark）")
    }

    // ============================================================
    // MARK: 2) 确认框配置：取消在前默认、危险项在后 destructive
    // ============================================================

    L10n.language = .simplifiedChinese
    // 文案随当前语言生成：用闭包在切换语言后再构造，避免把中文串留进英文检查
    // 测试对象名也随语言切换，英文检查才能确认确认框文案本身无中文残留
    func dsWatermarkName() -> String { L10n.language == .english ? "Company Logo" : "公司 Logo" }
    func dsSchemeName() -> String { L10n.language == .english ? "My Work" : "我的工作" }
    let confirmationBuilders: [(name: String, build: () -> DestructiveConfirmation)] = [
        ("清空暂存", { DestructiveConfirmations.clearShelf(count: 7) }),
        ("清空录屏标注", { DestructiveConfirmations.clearRecordingAnnotations() }),
        ("恢复默认工具样式", { DestructiveConfirmations.resetToolStyles() }),
        ("全部恢复默认快捷键", { DestructiveConfirmations.resetAllSelectionShortcuts() }),
        ("删除水印库条目", { DestructiveConfirmations.deleteWatermark(name: dsWatermarkName()) }),
        ("删除快捷键方案", { DestructiveConfirmations.deleteHotKeyScheme(name: dsSchemeName()) })
    ]
    for item in confirmationBuilders {
        let spec = item.build()
        tb.expectEqual(spec.buttons.count, 2, "\(item.name)：确认框两个按钮")
        tb.expectEqual(spec.buttons.first?.role, .cancel, "\(item.name)：第一个按钮是取消（安全项）")
        tb.expectEqual(spec.buttons.last?.role, .destructive, "\(item.name)：最后一个按钮是危险项")
        tb.expectEqual(spec.defaultButtonIndex, 0, "\(item.name)：默认按钮 = 取消")
        tb.expectEqual(spec.destructiveButtonIndex, 1, "\(item.name)：危险按钮索引 = 1")
        tb.expect(spec.confirmsWithDestructiveRole, "\(item.name)：危险按钮走系统 destructive 角色（红）")
        tb.expectEqual(spec.buttons[spec.defaultButtonIndex].role, .cancel, "\(item.name)：默认按钮角色是取消")
        tb.expectEqual(spec.buttons[spec.destructiveButtonIndex].role, .destructive,
                      "\(item.name)：索引 1 角色是危险")
        tb.expect(!spec.title.isEmpty && !spec.message.isEmpty, "\(item.name)：标题与说明非空")
        tb.expect(!spec.cancelTitle.isEmpty && !spec.confirmTitle.isEmpty, "\(item.name)：按钮文案非空")
        tb.expect(spec.confirmTitle != spec.cancelTitle, "\(item.name)：危险按钮与取消文案不同")
    }

    let clearShelf = DestructiveConfirmations.clearShelf(count: 7)
    tb.expect(clearShelf.title.contains("清空"), "清空暂存标题点明清空")
    tb.expect(clearShelf.message.contains("7"), "清空暂存说明带数量 7")
    tb.expect(clearShelf.message.contains("无法撤销") || clearShelf.message.contains("不可撤销"),
              "清空暂存说明点明不可逆")
    tb.expectEqual(DestructiveConfirmations.clearShelf(count: 0).message.contains("0"), true,
                   "清空暂存数量 0 也写入说明")
    tb.expect(clearShelf.confirmTitle.contains("清空"), "确认按钮文案点明清空")

    let clearAnnotations = DestructiveConfirmations.clearRecordingAnnotations()
    tb.expect(clearAnnotations.title.contains("标注") && clearAnnotations.message.contains("标注"),
              "清空标注标题与说明点明标注")
    tb.expect(clearAnnotations.message.contains("无法撤销") || clearAnnotations.message.contains("不可撤销"),
              "清空标注说明点明不可逆")
    tb.expectEqual(clearAnnotations.confirmTitle, "清空", "清空标注确认按钮文案 = 清空")

    let resetStyles = DestructiveConfirmations.resetToolStyles()
    tb.expect(resetStyles.title.contains("工具样式") && resetStyles.message.contains("无法撤销"),
              "恢复默认工具样式确认：标题点明对象、说明点明不可逆")
    let resetShortcuts = DestructiveConfirmations.resetAllSelectionShortcuts()
    tb.expect(resetShortcuts.title.contains("快捷键") && resetShortcuts.message.contains("无法撤销"),
              "全部恢复默认快捷键确认：标题点明对象、说明点明不可逆")
    let deleteWatermark = DestructiveConfirmations.deleteWatermark(name: "公司 Logo")
    tb.expect(deleteWatermark.message.contains("公司 Logo"), "删除水印确认带条目名")
    tb.expect(deleteWatermark.title.contains("水印"), "删除水印标题点明水印库条目")
    let deleteScheme = DestructiveConfirmations.deleteHotKeyScheme(name: "我的工作")
    tb.expect(deleteScheme.title.contains("我的工作"), "删除方案确认标题带方案名")
    tb.expect(deleteScheme.message.contains("不可恢复"), "删除方案说明点明不可恢复")

    L10n.language = .english
    let enClearShelf = DestructiveConfirmations.clearShelf(count: 3)
    tb.expect(enClearShelf.message.contains("3"), "英文清空暂存说明带数量")
    tb.expect(enClearShelf.message.lowercased().contains("can't be undone")
              || enClearShelf.message.lowercased().contains("cannot be undone"),
              "英文清空暂存说明点明不可逆")
    tb.expectEqual(enClearShelf.buttons.first?.title, "Cancel", "英文取消按钮")
    tb.expectEqual(enClearShelf.buttons.last?.title, "Clear All", "英文清空确认按钮")
    for item in confirmationBuilders {
        let spec = item.build()
        let all = [spec.title, spec.message, spec.cancelTitle, spec.confirmTitle].joined(separator: " ")
        let hasCJK = all.unicodeScalars.contains { scalar in
            scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
        }
        tb.expect(!hasCJK, "英文 \(item.name) 确认框文案无中文残留")
        tb.expect(spec.buttons.first?.role == .cancel && spec.buttons.last?.role == .destructive,
                  "英文 \(item.name) 按钮角色不变")
    }

    // ============================================================
    // MARK: 3) DestructiveUI：按钮 / 菜单项危险样式
    // ============================================================

    let dangerTitle = DestructiveUI.attributedTitle("删除", font: NSFont.systemFont(ofSize: 13),
                                                     color: light.dangerColor)
    tb.expectEqual(dangerTitle.string, "删除", "危险 attributedTitle 保留文案")
    let attrColor = dangerTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    tb.expect(attrColor != nil && dsIsReddish(attrColor!), "危险 attributedTitle 前景色是红色系")

    L10n.language = .simplifiedChinese
    let button = NSButton(title: "删除条目", target: nil, action: nil)
    DestructiveUI.styleButton(button, destructive: true, title: "删除条目")
    tb.expectEqual(button.attributedTitle.string, "删除条目", "NSButton 危险标题文案不变")
    if let color = button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor {
        tb.expect(dsIsReddish(color), "NSButton 危险样式文字为红色系（动态颜色按当前外观解析）")
    } else {
        tb.expect(false, "NSButton 危险样式缺少前景色 attribute")
    }
    tb.expect(dsIsReddish(button.contentTintColor ?? .clear), "NSButton contentTintColor 也是危险红")
    // 标题更换（如「恢复默认工具样式」→「已恢复默认」）仍保持危险样式
    DestructiveUI.styleButton(button, destructive: true, title: "已恢复默认")
    tb.expectEqual(button.attributedTitle.string, "已恢复默认", "NSButton 换文案后仍是危险标题")
    // 取消危险样式恢复普通按钮
    DestructiveUI.styleButton(button, destructive: false, title: "普通按钮")
    tb.expectEqual(button.title, "普通按钮", "恢复普通样式后 title 正确")
    tb.expect(button.contentTintColor == nil, "恢复普通样式后 contentTintColor 清空")

    let menuItem = NSMenuItem(title: "清空暂存", action: nil, keyEquivalent: "")
    DestructiveUI.styleMenuItem(menuItem)
    tb.expectEqual(menuItem.attributedTitle?.string, "清空暂存", "菜单项危险样式保留文案")
    if let color = menuItem.attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor {
        tb.expect(dsIsReddish(color), "菜单项危险样式文字为红色系")
    } else {
        tb.expect(false, "菜单项危险样式缺少前景色 attribute")
    }
    let normalItem = NSMenuItem(title: "复制", action: nil, keyEquivalent: "")
    DestructiveUI.styleMenuItem(normalItem, destructive: false)
    tb.expect(normalItem.attributedTitle == nil, "普通菜单项不套危险 attributedTitle")
    DestructiveUI.styleMenuItem(menuItem, destructive: false)
    tb.expect(menuItem.attributedTitle == nil, "取消危险样式后清理 attributedTitle")

    // ============================================================
    // MARK: 4) 贴图菜单：普通关闭不标危险、批量全部关闭标危险
    // ============================================================

    L10n.language = .simplifiedChinese
    let ctx = PinMenuContext(shadowOn: true, isClickThrough: false, opacity: 1.0,
                             textSelectionOn: false, inShelf: true, optionHeld: false, isAllHidden: false)
    let pinMenu = PinMenuModel.rightClickMenu(context: ctx)
    func findAction(_ items: [PinMenuItem], _ action: PinMenuAction) -> PinMenuItem? {
        for item in items {
            if case .action(let a) = item.kind, a == action { return item }
            if let nested = findAction(item.submenu, action) { return nested }
        }
        return nil
    }
    tb.expectEqual(findAction(pinMenu, .close)?.isDestructive, false, "贴图「关闭（⌘W）」是普通关闭，不标危险")
    tb.expectEqual(findAction(pinMenu, .closeAll)?.isDestructive, true, "贴图「全部关闭」是批量破坏性动作，标危险")
    tb.expectEqual(findAction(pinMenu, .toggleHideAll)?.isDestructive, false, "隐藏全部贴图可恢复，不标危险")
    tb.expectEqual(findAction(pinMenu, .clickThrough)?.isDestructive, false, "鼠标穿透不标危险")
    tb.expect(pinMenu.filter { $0.isDestructive }.isEmpty, "右键菜单顶层不把普通项标危险")
    let allSub = pinMenu.last?.submenu ?? []
    tb.expectEqual(allSub.filter { $0.isDestructive }.map(\.title), ["全部关闭（⇧⌘W）"],
                   "「全部贴图」子菜单只把全部关闭标危险")

    // ============================================================
    // MARK: 5) 9 种语言新文案齐全 / 占位符数量一致
    // ============================================================

    let newKeys = [
        "清空全部暂存截图？\u{1F}Clear all shelved screenshots?",
        "将永久删除暂存里的 %@ 张截图及其编辑文档，且无法撤销。\u{1F}This permanently deletes %@ shelved screenshots and their edit documents, and can't be undone.",
        "清空全部\u{1F}Clear All",
        "清空全部标注？\u{1F}Clear all annotations?",
        "这次录屏里已画的标注会全部删除，且无法撤销。\u{1F}All annotations drawn in this recording will be removed, and can't be undone.",
        "恢复默认工具样式？\u{1F}Reset tool styles?",
        "每种工具记住的颜色、大小、打码样式等自定义设置都会被清除，且无法撤销。\u{1F}Custom colors, sizes, redaction styles and other per-tool settings will be cleared, and can't be undone.",
        "全部恢复默认快捷键？\u{1F}Reset all tool-area shortcuts?",
        "工具区的全部自定义快捷键都会被清除并恢复为默认，且无法撤销。\u{1F}All custom tool-area shortcuts will be cleared and restored to defaults, and can't be undone."
    ]
    for lang in L10nCatalog.languages {
        var allPresent = true
        var placeholderOK = true
        var notEnglishFallback = true
        for key in newKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang), !value.isEmpty else {
                allPresent = false
                break
            }
            let sourcePlaceholders = key.components(separatedBy: "\u{1F}").last?.filter { $0 == "@" }.count ?? 0
            let valuePlaceholders = value.filter { $0 == "@" }.count
            if sourcePlaceholders != valuePlaceholders { placeholderOK = false }
            if value == key.components(separatedBy: "\u{1F}").last { notEnglishFallback = false }
        }
        tb.expect(allPresent, "\(lang) 9 条破坏性操作确认文案都有译文")
        tb.expect(placeholderOK, "\(lang) 新文案占位符数量与英文一致")
        tb.expect(notEnglishFallback, "\(lang) 新文案不是英文回退")
    }
    tb.expectEqual(L10nCatalog.keyCount(for: "ja"), 1118, "译文条目数 1102 → 1118（破坏性操作确认 9 条 + 录屏无摄像头降级提示 3 条 + 热键回滚失败提示 2 条 + 录屏控制条「未检测到摄像头」1 条 + 按键显示权限提示改文案 + 轻提示 1 条）")

    if tb.failures == 0 {
        print("✅ 破坏性操作样式 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 破坏性操作样式 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
