import Foundation
import CoreGraphics

private let tb = TestBed("L10nTooltipTests.swift")

// 本地化（L10n）+ 工具栏悬停说明（SelectionToolbarTooltip）单测

func runL10nTooltipTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 1) 语言解析：system 跟首选语言；显式中文/英文覆盖系统

    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["zh-Hans-CN"]), "zh-Hans", "跟随系统：简体中文 → zh-Hans")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["zh-Hant-TW"]), "zh-Hant", "跟随系统：繁体中文 → zh-Hant")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["zh-HK"]), "zh-Hant", "跟随系统：香港中文 → zh-Hant")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["en-US"]), "en", "跟随系统：英文 → en")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["ja-JP"]), "ja", "跟随系统：日文 → ja")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["ko-KR"]), "ko", "跟随系统：韩文 → ko")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["fr-FR"]), "fr", "跟随系统：法文 → fr")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["de-DE"]), "de", "跟随系统：德文 → de")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["es-ES"]), "es", "跟随系统：西文 → es")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["pt-BR"]), "pt-BR", "跟随系统：葡文 → pt-BR")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["it-IT"]), "it", "跟随系统：意文 → it")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["ru-RU"]), "ru", "跟随系统：俄文 → ru")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: ["ar-SA"]), "en", "跟随系统：其它语种 → 回退 en")
    tb.expectEqual(L10n.resolve(language: .system, preferredLanguages: []), "en", "没有首选语言 → 回退 en")
    tb.expectEqual(L10n.resolve(language: .simplifiedChinese, preferredLanguages: ["en-US"]), "zh-Hans", "显式简体中文（系统英文也中文）")
    tb.expectEqual(L10n.resolve(language: .english, preferredLanguages: ["zh-Hans-CN"]), "en", "显式 English（系统中文也英文）")
    tb.expectEqual(L10n.resolve(language: .traditionalChinese, preferredLanguages: ["en-US"]), "zh-Hant", "显式繁體中文")
    tb.expectEqual(L10n.resolve(language: .japanese, preferredLanguages: ["en-US"]), "ja", "显式日本語")
    tb.expectEqual(L10n.resolve(language: .german, preferredLanguages: ["en-US"]), "de", "显式 Deutsch")
    tb.expectEqual(L10n.resolve(language: .russian, preferredLanguages: ["en-US"]), "ru", "显式 Русский")
    tb.expectEqual(L10n.languageName(for: "ja"), "日本語", "语言原生名称")
    tb.expectEqual(AppLanguage.allCases.count, 12, "界面语言 12 项（跟随系统 + 11 种语言）")
    tb.expect(Set(AppLanguage.allCases.map(\.rawValue)).count == AppLanguage.allCases.count, "界面语言 rawValue 不重复")
    tb.expect(AppLanguage.allCases.allSatisfy { !$0.displayName.isEmpty }, "每个界面语言有选项名")

    // MARK: 2) 取文案

    tb.expectEqual(L10n.t(language: .english, preferredLanguages: [], "中文", "English"), "English", "英文取英文文案")
    tb.expectEqual(L10n.t(language: .simplifiedChinese, preferredLanguages: [], "中文", "English"), "中文", "中文取中文文案")
    tb.expectEqual(L10n.t(language: .system, preferredLanguages: ["zh-Hans-CN"], "中文", "English"), "中文", "跟随中文系统 → 中文")
    tb.expectEqual(L10n.t(language: .system, preferredLanguages: ["en-US"], "中文", "English"), "English", "跟随英文系统 → 英文")
    tb.expectEqual(L10n.format("A %@ B %@", arguments: ["1", "2"]), "A 1 B 2", "顺序占位符替换")
    tb.expectEqual(L10n.format("%2$@ × %1$@", arguments: ["W", "H"]), "H × W", "位置占位符可换序")
    tb.expectEqual(L10n.format("100% %@", arguments: ["ok"]), "100% ok", "字面 % 保留，仅替换 %@")
    tb.expectEqual(L10n.format("%@ %@", arguments: ["only"]), "only %@", "参数不足时多余占位符原样保留")

    // MARK: 3) 工具栏悬停说明（临时切换语言，结束恢复）

    let oldRaw = UserDefaults.standard.string(forKey: L10n.defaultsKey)
    defer {
        if let oldRaw {
            UserDefaults.standard.set(oldRaw, forKey: L10n.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: L10n.defaultsKey)
        }
    }

    L10n.language = .english
    tb.expectEqual(L10n.effectiveLanguage, "en", "切到 English 后生效语言 = en")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .tool(.rectangle)),
                 "Rectangle (1)\nDrag to draw a rectangle", "英文：方框 → 标题 + 键位 + 工具说明")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .tool(.text)),
                 "Text (7)\nClick to type text", "英文：文本 → Text (7) + 说明")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .tool(.rectangle)), "Rectangle (1)",
                 "英文：无障碍简洁标签不带说明")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .color(0)), "Color: Red", "英文：红色 → Color: Red")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .color(99)), "Color: Red", "英文：色点下标越界回退红")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .confirm),
                 "Confirm & Copy to Clipboard (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（复制）")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .save),
                 "Confirm & Save to File… (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（保存）")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .pin),
                 "Confirm & Pin to Screen (↩)\nRuns the action set in Capture → Confirm action",
                 "英文：确认说明跟随确认动作（贴图）")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .save),
                 "Save to File (U)\nSave the selection as a PNG file", "英文：保存单键 U + 说明")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .ocr), "Recognize", "英文：OCR 按钮说明")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .ocr), "(O)", "英文：OCR 按钮说明带键位 O")
    tb.expectContains(SelectionToolbarTooltip.tip(for: .longCapture), "Scrolling capture", "英文：长截图说明")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .text, value: 24), "Font size: 24 (drag)", "英文：文本滑块说明带字号")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .mosaic, value: 12), "Mosaic block size: 12 (drag)", "英文：马赛克滑块说明带格子大小")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .eraser, value: 24), "Eraser size: 24 (drag)", "英文：橡皮擦滑块说明带大小")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .mosaic, redactionStyle: .gaussianBlur, value: 12),
                   "Blur radius: 12 (drag)", "英文：高斯模糊滑块说明带模糊半径")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .rectangle, value: 4), "Line width: 4 (drag)", "英文：线宽滑块说明")

    L10n.language = .simplifiedChinese
    tb.expectEqual(L10n.effectiveLanguage, "zh-Hans", "切到简体中文后生效语言 = zh-Hans")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .tool(.rectangle)),
                 "方框 (1)\n拖拽绘制矩形标注", "中文：方框标题 + 键位 + 说明")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .color(2)), "颜色：绿", "中文：绿色 → 颜色：绿")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .save),
                 "保存为文件 (U)\n把选区保存为 PNG 文件", "中文：保存单键 U + 说明")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .confirm),
                 "确认并复制到剪贴板 (↩)\n按「截图 → 确认动作」设置执行当前动作",
                 "中文：确认说明跟随确认动作（复制）")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .confirm, confirmAction: .save),
                 "确认并保存到文件… (↩)\n按「截图 → 确认动作」设置执行当前动作",
                 "中文：确认说明跟随确认动作（保存）")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .rectangle, value: 4), "线宽：4（拖动调整）", "中文：线宽滑块说明")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .text, value: 24), "字号：24（拖动调整）", "中文：字号滑块说明")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .mosaic, value: 12), "马赛克格子大小：12（拖动调整）", "中文：马赛克滑块说明")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .eraser, value: 24), "橡皮大小：24（拖动调整）", "中文：橡皮擦滑块说明")
    tb.expectEqual(SelectionToolbarTooltip.sliderTip(kind: .mosaic, redactionStyle: .gaussianBlur, value: 12),
                   "模糊半径：12（拖动调整）", "中文：高斯模糊滑块说明")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .mosaicType), "打码类型", "中文：打码类型按钮标签")

    // MARK: 3.5) 错误文案 / 长截图状态也随语言

    L10n.language = .english
    tb.expectEqual(OCRError.invalidImage.errorDescription, "No image to recognize.", "英文：OCR 无图错误")
    tb.expectEqual(RecordingError.emptyRecording.errorDescription, "No frames were recorded", "英文：录屏空结果错误")
    tb.expectEqual(ScreenshotOutput.OutputError.encodeFailed.errorDescription, "Could not encode the screenshot.", "英文：图片编码失败")
    L10n.language = .simplifiedChinese
    tb.expectEqual(OCRError.invalidImage.errorDescription, "没有可识别的图像。", "中文：OCR 无图错误")
    tb.expectEqual(RecordingError.emptyRecording.errorDescription, "没有录到任何画面", "中文：录屏空结果错误")
    tb.expectEqual(ScreenshotOutput.OutputError.encodeFailed.errorDescription, "无法把截图编码成图片。", "中文：图片编码失败")

    // MARK: 3.6) 停止录屏确认框（默认安全项「继续录制」在前，停止按钮下标 1）

    L10n.language = .english
    tb.expectEqual(RecordingStopConfirmation.title, "Stop recording?", "英文：确认框标题")
    tb.expectContains(RecordingStopConfirmation.message, "MP4", "英文：确认框说明提到 mp4")
    tb.expectEqual(RecordingStopConfirmation.keepTitle, "Keep Recording", "英文：继续录制")
    tb.expectEqual(RecordingStopConfirmation.stopTitle, "Stop & Save", "英文：停止并保存")
    tb.expectEqual(RecordingStopConfirmation.stopButtonIndex, 1, "停止按钮是第二个（下标 1，默认 0 是继续）")
    L10n.language = .simplifiedChinese
    tb.expectEqual(RecordingStopConfirmation.title, "结束录制？", "中文：确认框标题")
    tb.expectContains(RecordingStopConfirmation.message, "保存面板", "中文：确认框说明提到保存面板")
    tb.expectEqual(RecordingStopConfirmation.keepTitle, "继续录制", "中文：继续录制")
    tb.expectEqual(RecordingStopConfirmation.stopTitle, "停止并保存", "中文：停止并保存")

    // MARK: 4) 语言选项名（用各自语言自述）

    tb.expectEqual(AppLanguage.simplifiedChinese.displayName, "简体中文", "中文选项名固定")
    tb.expectEqual(AppLanguage.english.displayName, "English", "英文选项名固定")
    tb.expectEqual(AppLanguage.japanese.displayName, "日本語", "日本語选项名固定")
    tb.expectEqual(AppLanguage.traditionalChinese.displayName, "繁體中文", "繁體中文选项名固定")
    tb.expectEqual(AppLanguage.system.displayName, "跟随系统", "中文界面下：跟随系统")
    L10n.language = .english
    tb.expectEqual(AppLanguage.system.displayName, "Follow System", "英文界面下：Follow System")

    // MARK: 5) 新增界面语言译文表（每个语言 1118 条，占位符数量与英文一致）

    for lang in L10nCatalog.languages {
        tb.expectEqual(L10nCatalog.keyCount(for: lang), 1118, "\(lang) 译文条目数完整")
        let sample = L10nCatalog.translation(for: "设置…\u{1F}Settings…", language: lang)
        tb.expect(sample != nil && sample != "Settings…" && !(sample ?? "").isEmpty, "\(lang) 有「设置… / Settings…」译文")
        var allHavePlaceholders = true
        for key in L10nCatalog.keys(for: lang) {
            guard let value = L10nCatalog.translation(for: key, language: lang), !value.isEmpty else {
                allHavePlaceholders = false
                break
            }
            let enPart = key.components(separatedBy: "\u{1F}").last ?? ""
            let enAt = enPart.filter { $0 == "@" }.count
            let valAt = value.filter { $0 == "@" }.count
            if enAt != valAt {
                allHavePlaceholders = false
                break
            }
        }
        tb.expect(allHavePlaceholders, "\(lang) 译文全部非空且占位符数量与英文一致")
    }
    // 快捷键方案（两套内置方案 + 用户方案 / 冲突提示）新增 30 条文案：9 种语言都有译文，且不是回退英文
    let hotKeySchemeKeys = [
        "轻快两键\u{1F}Quick Two-Key",
        "稳妥三键\u{1F}Classic Three-Key",
        "我的快捷键\u{1F}My Shortcuts",
        "键位不合规\u{1F}Invalid shortcut",
        "macOS 系统保留\u{1F}Reserved by macOS",
        "可能被其他 App 占用\u{1F}May be used by another app",
        "切换「%@」前发现 %@ 处冲突\u{1F}Switching to “%@” found %@ conflicts",
        "仍要切换\u{1F}Switch Anyway",
        "去改键\u{1F}Edit Keys",
        "方案切换失败\u{1F}Scheme Switch Failed",
        "仍要保存\u{1F}Save Anyway",
        "存为我的方案\u{1F}Save as My Scheme",
        "存为我的方案…\u{1F}Save as My Scheme…",
        "我的方案\u{1F}My Scheme",
        "方案名称不能为空。\u{1F}Scheme name can't be empty.",
        "重命名方案\u{1F}Rename Scheme",
        "输入新的方案名称：\u{1F}Enter a new name:",
        "重命名\u{1F}Rename",
        "方案名称\u{1F}Scheme name",
        "方案名称不可用\u{1F}Invalid Scheme Name",
        "重命名…\u{1F}Rename…",
        "快捷键方案\u{1F}Shortcut Schemes",
        "方案\u{1F}Scheme",
        "「%@」方案切换失败：%@ 无法注册（%@），已恢复原快捷键。\u{1F}Couldn't switch to “%@”: %@ can't be registered (%@). Previous shortcuts restored.",
        "快捷键 %@ 注册失败（%@），已恢复原快捷键，请换一个组合。\u{1F}Couldn't register %@ (%@). Previous shortcut restored; try another combination.",
        "当前快捷键有 %@ 处冲突，仍要保存为方案？\u{1F}Current shortcuts have %@ conflicts. Save anyway?",
        "给当前这套快捷键起个名字（会和内置方案一起出现在「方案」下拉里）：\u{1F}Name this shortcut set (it will show up next to the built-in schemes):",
        "已有名为「%@」的方案，请换个名字。\u{1F}A scheme named “%@” already exists. Try another name.",
        "删除「%@」？\u{1F}Delete “%@”?",
        "方案删除后不可恢复；当前会切回「轻快两键」。\u{1F}This can't be undone. The active scheme switches back to Quick Two-Key.",
        "「轻快两键」= ⌃ + 字母（默认；截图 / 录屏 / OCR 对齐 iShot 默认键位）；「稳妥三键」= 原来的 ⌥⌘ 组合，更不易和其它 App 撞键。手动改任一键会自动存入「我的快捷键」方案；切换或保存前会先检测冲突（方案内重复 / 系统保留 / 可能被占用）。\u{1F}Quick Two-Key = ⌃ + letter (default; capture, recording and OCR match iShot's defaults). Classic Three-Key = the original ⌥⌘ set, less likely to clash with other apps. Editing any key saves into My Shortcuts automatically; conflicts (duplicates, system-reserved, possibly in use) are checked before switching or saving.",
    ]
    var hotKeySchemeTranslated = true
    for lang in L10nCatalog.languages {
        for key in hotKeySchemeKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                hotKeySchemeTranslated = false
                break
            }
        }
    }
    tb.expect(hotKeySchemeTranslated, "快捷键方案新增文案 9 种语言均有译文")
    // 热键回滚失败提示 2 条：9 种语言都有译文且非英文回退
    let rollbackKeys = [
        "快捷键 %@ 注册失败（%@），原快捷键也未能重新注册，请重启 tShot 或重设该快捷键。\u{1F}Couldn't register %@ (%@), and the previous shortcut couldn't be restored either. Restart tShot or set it again.",
        "另：以下槽位的原快捷键未能恢复：%@。请重设这些快捷键或重启 tShot。\u{1F}Also, the previous shortcuts for these slots couldn't be restored: %@. Set them again or restart tShot.",
    ]
    var rollbackTranslated = true
    for lang in L10nCatalog.languages {
        for key in rollbackKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                rollbackTranslated = false
                break
            }
        }
    }
    tb.expect(rollbackTranslated, "热键回滚失败提示 2 条 9 种语言均有译文")
    // 录屏控制条「未检测到摄像头」新文案：9 种语言都有译文（不是英文回退），中英文直接取文案一致
    let cameraUnavailableKey = "未检测到摄像头\u{1F}No camera detected"
    var cameraUnavailableTranslated = true
    for lang in L10nCatalog.languages {
        guard let value = L10nCatalog.translation(for: cameraUnavailableKey, language: lang),
              !value.isEmpty, value != "No camera detected" else {
            cameraUnavailableTranslated = false
            break
        }
    }
    tb.expect(cameraUnavailableTranslated, "新增文案（未检测到摄像头）9 种语言均有译文")
    tb.expectEqual(L10n.t(language: .simplifiedChinese, preferredLanguages: [], "未检测到摄像头", "No camera detected"),
                   "未检测到摄像头", "中文：未检测到摄像头")
    tb.expectEqual(L10n.t(language: .english, preferredLanguages: [], "未检测到摄像头", "No camera detected"),
                   "No camera detected", "英文：No camera detected")
    // 默认键位说明文案已从旧三键（⌥⌘O / ⌥⌘C）更新为两键（⌃O / ⌃L）：旧 key 不再存在，新 key 9 语言都有
    var hotKeyHintUpdated = true
    for lang in L10nCatalog.languages {
        for key in L10nCatalog.keys(for: lang) where key.contains("默认 ⌥⌘O") || key.contains("⌥⌘O by default")
            || key.contains("默认 ⌥⌘C") || key.contains("⌥⌘C by default") {
            hotKeyHintUpdated = false
        }
        guard let ocrHint = L10nCatalog.translation(
                for: "截图选区后按 %@ 或点工具栏按钮识别；全局 OCR 快捷键（默认 ⌃O）直接框选识别。会顺带识别图中的二维码 / 条形码（结果排在文字前面，链接可一键打开）；结果浮窗可复制。\u{1F}Press %@ or the toolbar button in a selection; the global OCR shortcut (⌃O by default) captures and recognizes in one step. QR codes and barcodes are recognized too (shown before the text; links can be opened in one click). Copy from the result panel.",
                language: lang), !ocrHint.isEmpty else {
            hotKeyHintUpdated = false
            continue
        }
        guard let colorHint = L10nCatalog.translation(
                for: "选区遮罩按 C 复制、放大镜信息行与全局取色（默认 ⌃L）都按这个格式输出：HEX / RGB / HSL。\u{1F}The C shortcut in the capture mask, the magnifier readout and the global color picker (⌃L by default) all copy in this format: HEX / RGB / HSL.",
                language: lang), !colorHint.isEmpty else {
            hotKeyHintUpdated = false
            continue
        }
    }
    tb.expect(hotKeyHintUpdated, "默认键位说明文案已改为 ⌃O / ⌃L 且 9 语言有译文")

    // 录屏覆盖保存「还原原文件失败」文案：9 种语言都有译文（不是回退英文），且保留 2 个 %@ 占位符
    let restoreBackupKey = "还原原文件失败（%@），原文件备份保留在：%@\u{1F}Failed to restore the original file (%@); the original file's backup remains at: %@"
    var allRestoreBackupTranslated = true
    for lang in L10nCatalog.languages {
        guard let value = L10nCatalog.translation(for: restoreBackupKey, language: lang),
              !value.isEmpty, value != "Failed to restore the original file (%@); the original file's backup remains at: %@",
              value.filter({ $0 == "@" }).count == 2 else {
            allRestoreBackupTranslated = false
            break
        }
    }
    tb.expect(allRestoreBackupTranslated, "新增文案（还原原文件失败 / 备份保留路径）9 种语言均有译文且保留 2 个占位符")
    // 字体菜单「更多字体…」新增文案：9 种语言都有译文（不是回退英文）
    var allMoreFontsTranslated = true
    for lang in L10nCatalog.languages {
        guard let value = L10nCatalog.translation(for: "更多字体…\u{1F}More Fonts…", language: lang),
              !value.isEmpty, value != "More Fonts…" else {
            allMoreFontsTranslated = false
            break
        }
    }
    tb.expect(allMoreFontsTranslated, "新增文案（更多字体…）9 种语言均有译文")
    // 退出确认 / 暂存失败提示新增文案：9 种语言都有译文（不是回退英文）
    let quitAndShelfKeys = [
        "录屏进行中，仍要退出？\u{1F}Recording in progress — quit anyway?",
        "仍要退出\u{1F}Quit Anyway",
        "删除失败\u{1F}Delete failed",
        "清空失败\u{1F}Clear failed",
        "暂存索引或相关文件无法删除，请稍后重试。\u{1F}The shelf index or its files couldn't be removed. Try again later."
    ]
    var allQuitAndShelfTranslated = true
    for lang in L10nCatalog.languages {
        for key in quitAndShelfKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                allQuitAndShelfTranslated = false
                break
            }
        }
    }
    tb.expect(allQuitAndShelfTranslated, "新增文案（退出确认 / 暂存删除失败提示）9 种语言均有译文")
    // OCR 翻译开关 / 译文浮窗新增文案：9 种语言都有译文（不是回退英文）
    let translationPanelKeys = [
        "关闭译文浮窗\u{1F}Close the translation panel",
        "在旁边的浮窗里显示译文\u{1F}Show the translation in a floating panel",
        "译文文本\u{1F}Translated text",
        "只读文本，可选中或复制；Tab 切到按钮，Esc 关闭\u{1F}Read-only text, selectable and copyable; Tab moves to the buttons, Esc closes",
        "重试\u{1F}Retry",
        "复制译文\u{1F}Copy translation",
        "复制译文（回车）\u{1F}Copy the translation (Return)"
    ]
    var allTranslationPanelTranslated = true
    for lang in L10nCatalog.languages {
        for key in translationPanelKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                allTranslationPanelTranslated = false
                break
            }
        }
    }
    tb.expect(allTranslationPanelTranslated, "新增文案（翻译开关 / 译文浮窗）9 种语言均有译文")
    // 长截图 helper 子进程（意外退出 / 启动失败）新增文案：9 种语言都有译文（不是回退英文）
    let longCaptureHelperKeys = [
        "长截图拼接进程意外退出，请重试。\u{1F}The long-screenshot stitching process exited unexpectedly. Please try again.",
        "无法启动长截图拼接进程，请重试。\u{1F}Could not start the long-screenshot stitching process. Please try again."
    ]
    var allLongCaptureHelperTranslated = true
    for lang in L10nCatalog.languages {
        for key in longCaptureHelperKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                allLongCaptureHelperTranslated = false
                break
            }
        }
    }
    tb.expect(allLongCaptureHelperTranslated, "新增文案（长截图 helper 意外退出 / 启动失败）9 种语言均有译文")
    // 遮罩常驻操作提示（5 条）/ 长截图预览面板说明（3 条）新增文案：9 种语言都有译文（不是回退英文）
    let hintKeys = [
        "拖拽框选录制区域 · %@ 取消\u{1F}Drag to select recording area · %@ to cancel",
        "点击窗口 / 桌面切换选择 · 松开 Shift 完成 · %@ 取消\u{1F}Click windows / desktop to toggle · Release Shift to finish · %@ to cancel",
        "框选要识别的区域 · 松手自动识别 · %@ 取消\u{1F}Drag over the text to recognize · Release to run OCR · %@ to cancel",
        "%@ 确认 · %@ 快捷键 · %@ 取消\u{1F}%@ to confirm · %@ shortcuts · %@ to cancel",
        "拖拽框选区域 · 单击选窗口 · 按住 Shift 选多窗口 · %@ 快捷键 · %@ 取消\u{1F}Drag to select · Click a window · Hold Shift for multi-window · %@ shortcuts · %@ to cancel",
        "在选区内滚动页面自动拼接；退出请点「取消」或按 Esc；完成 / 贴图 / 保存 / 取消按钮可由 VoiceOver 操作\u{1F}Scroll inside the selection to stitch; click Cancel or press Esc to exit; Done, Pin, Save, and Cancel are available to VoiceOver",
        "在选区内滚动页面即可自动拼接\u{1F}Scroll inside the selection to stitch",
        "退出请点「取消」或按 Esc\u{1F}Click Cancel or press Esc to exit"
    ]
    var allHintKeysTranslated = true
    for lang in L10nCatalog.languages {
        for key in hintKeys {
            guard let value = L10nCatalog.translation(for: key, language: lang),
                  !value.isEmpty, value != key.components(separatedBy: "\u{1F}").last else {
                allHintKeysTranslated = false
                break
            }
        }
    }
    tb.expect(allHintKeysTranslated, "新增文案（遮罩操作提示 5 条 / 长截图面板说明 3 条）9 种语言均有译文")
    // 手动「检查更新…」轻提示文案：9 种语言都有译文（不是回退英文）
    let updateCheckingKey = "正在检查更新…\u{1F}Checking for Updates…"
    var allUpdateCheckingTranslated = true
    for lang in L10nCatalog.languages {
        guard let value = L10nCatalog.translation(for: updateCheckingKey, language: lang),
              !value.isEmpty, value != "Checking for Updates…" else {
            allUpdateCheckingTranslated = false
            break
        }
    }
    tb.expect(allUpdateCheckingTranslated, "新增文案（检查更新轻提示）9 种语言均有译文")
    // 快捷键速查浮层（卡片标题 + 各页面条目）新增 42 条文案：9 种语言都有译文（不是回退英文）
    let shortcutHelpPairs: [(String, String)] = [
        ("选区工具", "Selection tools"), ("选区操作", "Selection actions"), ("遮罩微调", "Nudge & edit"),
        ("移动选区或标注", "Move selection or annotation"), ("大步移动（10 点）", "Move by 10 pt"),
        ("复制选中标注", "Duplicate selected annotation"), ("删除选中标注", "Delete selected annotation"),
        ("数值输入选区", "Edit selection numerically"), ("数值输入", "Numeric input"),
        ("切换字段", "Switch field"), ("应用", "Apply"), ("文字编辑", "Text editing"),
        ("结束编辑并保留文字", "Finish editing and keep text"), ("换行", "New line"),
        ("贴图窗口", "Pinned image"), ("不透明度 ±10%", "Opacity ±10%"), ("移动 1 点", "Move 1 pt"),
        ("移动 10 点", "Move 10 pt"), ("关闭贴图", "Close pinned image"), ("历史截图窗口", "History window"),
        ("移动选择", "Move selection"), ("跳到开头 / 结尾", "Jump to first / last"), ("翻页", "Page up / down"),
        ("预览原图", "Quick Look preview"), ("编辑截图", "Edit screenshot"), ("识别文字", "Recognize text"),
        ("删除选中", "Delete selected"), ("切换焦点", "Move focus"), ("切换控件", "Switch control"),
        ("按下当前控件", "Activate current control"), ("取消录制选区", "Cancel recording selection"),
        ("录屏预览与裁剪", "Recording preview & trim"), ("播放 / 暂停", "Play / pause"),
        ("切换把手或控件", "Switch handle or control"), ("切换裁剪把手", "Switch trim handle"),
        ("微调裁剪边界", "Nudge trim boundary"), ("粗调裁剪边界", "Coarse nudge trim boundary"),
        ("丢弃录屏", "Discard recording"), ("OCR 结果与译文", "OCR & translation"), ("复制全部", "Copy all"),
        ("关闭浮窗", "Close panel"), ("取消取色", "Cancel color picking")
    ]
    var allShortcutHelpTranslated = true
    for lang in L10nCatalog.languages {
        for (zh, en) in shortcutHelpPairs {
            guard let value = L10nCatalog.translation(for: zh + "\u{1F}" + en, language: lang),
                  !value.isEmpty, value != en else {
                allShortcutHelpTranslated = false
                break
            }
        }
    }
    tb.expect(allShortcutHelpTranslated, "新增文案（快捷键速查 42 条）9 种语言均有译文")
    // OCR 二维码 / 条形码可发现性新增 8 条文案：9 种语言都有译文（不是回退英文）
    let qrDiscoverabilityPairs: [(String, String)] = [
        ("二维码", "QR code"), ("条形码", "barcode"), ("二维码 / 条形码", "QR code / barcode"),
        ("识别到%@", "%@ found"), ("识别到%@（%@）", "%@ found (%@)"),
        ("框选文字或二维码 · 松手自动识别 · %@ 取消", "Drag over text or a QR code · Release to run OCR · %@ to cancel"),
        ("识别选区内的文字和二维码 / 条形码", "Recognize text and QR codes / barcodes in the selection"),
        ("截图选区后按 %@ 或点工具栏按钮识别；全局 OCR 快捷键（默认 ⌃O）直接框选识别。会顺带识别图中的二维码 / 条形码（结果排在文字前面，链接可一键打开）；结果浮窗可复制。",
         "Press %@ or the toolbar button in a selection; the global OCR shortcut (⌃O by default) captures and recognizes in one step. QR codes and barcodes are recognized too (shown before the text; links can be opened in one click). Copy from the result panel."),
        ("文字 / 二维码识别…", "Text / QR Recognition…"), ("文字 / 二维码识别", "Text / QR Recognition"),
        ("识别文字 / 二维码", "Recognize text or QR code"), ("文字 / 二维码", "Text / QR"),
        ("正在识别文字 / 二维码…", "Recognizing text / QR codes…"),
        ("复制分辨率", "Copy resolution"),
        ("把选区的像素分辨率复制到剪贴板", "Copy the selection resolution in pixels to the clipboard"),
        ("%@ · %@ 复制", "%@ · %@ to copy"), ("已复制分辨率 %@", "Resolution copied: %@"),
        ("已复制颜色 %@", "Color copied: %@")
    ]
    var allQRDiscoverabilityTranslated = true
    for lang in L10nCatalog.languages {
        for (zh, en) in qrDiscoverabilityPairs {
            guard let value = L10nCatalog.translation(for: zh + "\u{1F}" + en, language: lang),
                  !value.isEmpty, value != en else {
                allQRDiscoverabilityTranslated = false
                break
            }
        }
    }
    tb.expect(allQRDiscoverabilityTranslated, "新增文案（OCR 二维码可发现性 / 入口命名 / 复制分辨率 / 已复制颜色 18 条）9 种语言均有译文")
    tb.expectEqual(L10nCatalog.translation(for: "重试\u{1F}Retry", language: "ja"), "再試行", "日文：重试 → 再試行")
    tb.expectEqual(L10nCatalog.translation(for: "截图\u{1F}Capture", language: "ja"), "キャプチャ", "日文：截图 → キャプチャ")
    tb.expectEqual(L10nCatalog.translation(for: "已保存 %@\u{1F}Saved %@", language: "ru")?.contains("%@"), true, "俄文保留占位符")
    L10n.language = .japanese
    tb.expectEqual(L10n.effectiveLanguage, "ja", "切到日本語后生效语言 = ja")
    let savedJa = L10n.t("已保存 %@", "Saved %@", "foo")
    tb.expect(savedJa.contains("foo") && !savedJa.contains("%@"), "日文带占位符文案会替换参数")
    L10n.language = .russian
    tb.expectEqual(L10n.effectiveLanguage, "ru", "切到Русский后生效语言 = ru")
    tb.expect(L10n.t("截图", "Capture") != "Capture", "俄文界面取译文而不是英文")
    L10n.language = .simplifiedChinese

    // MARK: 新增控件文案（不透明度 / 文本装饰）
    L10n.language = .simplifiedChinese
    tb.expectEqual(SelectionToolbarTooltip.label(for: .opacity), "不透明度", "中文：不透明度按钮标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .opacity),
                   "不透明度（点击选择 100% / 75% / 50% / 25%）", "中文：不透明度悬停说明")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .textBackground), "文本背景", "中文：文本背景标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .textBorder), "文本边框（点击开关）", "中文：文本边框悬停说明")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .lineDash), "线型", "中文：线型按钮标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .arrowHead), "箭头方向（点击切换单向 / 双向）", "中文：箭头方向悬停说明")
    tb.expectEqual(LineDashStyle.dashed.displayName, "虚线", "中文：虚线显示名")
    tb.expectEqual(ArrowHeadStyle.double.displayName, "双向", "中文：双向显示名")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .measureToggle), "标尺", "中文：标尺开关标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .measureToggle),
                   "标尺（点击开关：开启后拉出的线两端带刻度，并实时显示像素长度）", "中文：标尺开关悬停说明")
    tb.expectEqual(MeasureAnnotation.switchTitle, "标尺", "中文：标尺开关标题（开关状态不变字）")
    L10n.language = .english
    tb.expectEqual(SelectionToolbarTooltip.label(for: .textShadow), "Text shadow", "英文：文本阴影标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .textBackground), "Text background (click to toggle)",
                   "英文：文本背景悬停说明")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .lineDash), "Line style", "英文：线型按钮标签")
    tb.expectEqual(LineDashStyle.dotted.displayName, "Dotted", "英文：点线显示名")
    tb.expectEqual(ArrowHeadStyle.single.displayName, "Single", "英文：单向显示名")
    tb.expectEqual(SelectionToolbarTooltip.label(for: .measureToggle), "Ruler", "英文：标尺开关标签")
    tb.expectEqual(SelectionToolbarTooltip.tip(for: .measureToggle),
                   "Ruler (click to toggle: lines get end ticks and a live pixel length label)",
                   "英文：标尺开关悬停说明")
    tb.expectEqual(MeasureAnnotation.switchTitle, "Ruler", "英文：标尺开关标题（开关状态不变字）")
    L10n.language = .simplifiedChinese

    // OCR 结果面板增强（合段 / 标点快捷替换 / 置顶 / 拷贝后关闭 / 连续识别 / 固定区域）新增 22 条文案：9 种语言均有译文
    let ocrPanelOptionPairs: [(String, String)] = [
        ("智能合段", "Smart Merge"),
        ("把被排版折断的行合并成段落；关闭则显示原始逐行文本", "Merge lines broken by layout wrapping into paragraphs; turn off to show the raw line-by-line text"),
        ("窗口置顶", "Keep on Top"),
        ("让识别结果窗口保持浮动层级", "Keep the result window at the floating level"),
        ("拷贝后关闭", "Close After Copy"),
        ("点「复制」或按 ⌘C 后自动关闭结果面板", "Close the result panel after Copy or ⌘C"),
        ("拷贝并关闭", "Copy & Close"),
        ("复制全部内容并关闭面板（回车）", "Copy all text and close the panel (Return)"),
        ("连续识别", "Continuous OCR"),
        ("连续识别（结果追加）：复制或关闭结果后回到选区，继续框选下一块并追加到同一份结果；Esc 退出", "Continuous OCR (append): return to selection after copying or closing to recognize another region and append it; Esc exits"),
        ("固定区域", "Fixed Region"),
        ("固定区域：按 OCR 快捷键直接用上次选区抓屏识别，不再框选；没有记录时先正常选一次", "Fixed region: the OCR shortcut re-captures the last selection directly without dragging; select once first if none was recorded"),
        ("重新识别", "Recapture"),
        ("重新识别固定区域（R）", "Recapture the fixed region (R)"),
        ("重选区域", "Reselect Area"),
        ("回到选区重新框选要识别的区域", "Return to selection to drag a new area to recognize"),
        ("固定区域已失效", "Fixed region unavailable"),
        ("固定区域已失效（屏幕已断开或区域不在屏幕内），请重新框选。", "The fixed region is no longer valid (display disconnected or area off-screen). Please select the area again."),
        ("英文标点", "English Punctuation"),
        ("把结果里的中文全角标点转成英文半角标点并补空格", "Convert Chinese full-width punctuation in the result to English ASCII punctuation with spaces"),
        ("中文标点", "Chinese Punctuation"),
        ("把结果里的英文半角标点转回中文全角标点", "Convert English ASCII punctuation in the result back to Chinese full-width punctuation")
    ]
    // OCR 面板交互收敛新增 9 条文案（继续框选 / 更多选项 / 标点菜单 / 原样 / 重识上次区域）：9 种语言均有译文
    let ocrConvergePairs: [(String, String)] = [
        ("继续框选", "Continue Selection"),
        ("框选下一块区域，识别结果追加到当前文本；Esc 结束连续识别", "Drag another region and append its text to the current document; Esc ends continuous OCR"),
        ("更多选项", "More Options"),
        ("智能合段、拷贝后关闭、标点、重识上次区域、重选区域", "Smart Merge, Close After Copy, punctuation, recapture the last region, reselect area"),
        ("标点", "Punctuation"),
        ("原样", "As-is"),
        ("重识上次区域", "Recapture Last Region"),
        ("重识上次区域（R）", "Recapture Last Region (R)"),
        ("直接用上次框选的区域抓屏识别，不再框选", "Capture and recognize the last selected area directly without selecting again")
    ]
    var allOCRConvergeTranslated = true
    for lang in L10nCatalog.languages {
        for (zh, en) in ocrConvergePairs {
            guard let value = L10nCatalog.translation(for: zh + "\u{1F}" + en, language: lang),
                  !value.isEmpty, value != en else {
                allOCRConvergeTranslated = false
                break
            }
        }
    }
    tb.expect(allOCRConvergeTranslated, "新增文案（OCR 面板交互收敛 9 条）9 种语言均有译文")
    var allOCRPanelOptionsTranslated = true
    for lang in L10nCatalog.languages {
        for (zh, en) in ocrPanelOptionPairs {
            guard let value = L10nCatalog.translation(for: zh + "\u{1F}" + en, language: lang),
                  !value.isEmpty, value != en else {
                allOCRPanelOptionsTranslated = false
                break
            }
        }
    }
    tb.expect(allOCRPanelOptionsTranslated, "新增文案（OCR 结果面板增强 22 条）9 种语言均有译文")
    tb.expectEqual(AccessibilityLabels.ocrOptionMerge(), "智能合段", "中文：智能合段标签")
    tb.expectEqual(AccessibilityLabels.ocrOptionMergeHelp(), "把被排版折断的行合并成段落；关闭则显示原始逐行文本", "中文：智能合段说明")
    tb.expectEqual(AccessibilityLabels.ocrOptionAlwaysOnTop(), "窗口置顶", "中文：窗口置顶标签")
    tb.expectEqual(AccessibilityLabels.ocrOptionCloseAfterCopy(), "拷贝后关闭", "中文：拷贝后关闭标签")
    tb.expectEqual(AccessibilityLabels.ocrCopyAndCloseButton(), "拷贝并关闭", "中文：拷贝并关闭按钮")
    tb.expectEqual(AccessibilityLabels.ocrContinueButton(), "继续框选", "中文：继续框选按钮")
    tb.expectEqual(AccessibilityLabels.ocrContinueButtonHelp(),
                   "框选下一块区域，识别结果追加到当前文本；Esc 结束连续识别", "中文：继续框选说明")
    tb.expectEqual(AccessibilityLabels.ocrMoreOptions(), "更多选项", "中文：更多选项按钮")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationMenu(), "标点", "中文：标点子菜单")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationNone(), "原样", "中文：标点原样项")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationEnglish(), "英文标点", "中文：英文标点菜单项")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationChinese(), "中文标点", "中文：中文标点菜单项")
    tb.expectEqual(AccessibilityLabels.ocrRecaptureMenuItem(), "重识上次区域", "中文：重识上次区域菜单项")
    tb.expectEqual(AccessibilityLabels.ocrRecaptureButton(), "重识上次区域（R）", "中文：重识上次区域（R）")
    tb.expectEqual(AccessibilityLabels.ocrRecaptureButtonHelp(),
                   "直接用上次框选的区域抓屏识别，不再框选", "中文：重识上次区域说明")
    tb.expectEqual(AccessibilityLabels.ocrReselectButton(), "重选区域", "中文：重选区域按钮")
    tb.expectEqual(AccessibilityLabels.ocrFixedRegionLostTitle(), "固定区域已失效", "中文：固定区域失效标题")
    L10n.language = .english
    tb.expectEqual(AccessibilityLabels.ocrOptionMerge(), "Smart Merge", "英文：智能合段标签")
    tb.expectEqual(AccessibilityLabels.ocrCopyAndCloseButton(), "Copy & Close", "英文：拷贝并关闭按钮")
    tb.expectEqual(AccessibilityLabels.ocrContinueButton(), "Continue Selection", "英文：继续框选按钮")
    tb.expectEqual(AccessibilityLabels.ocrMoreOptions(), "More Options", "英文：更多选项按钮")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationMenu(), "Punctuation", "英文：标点子菜单")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationNone(), "As-is", "英文：标点原样项")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationEnglish(), "English Punctuation", "英文：英文标点菜单项")
    tb.expectEqual(AccessibilityLabels.ocrPunctuationChinese(), "Chinese Punctuation", "英文：中文标点菜单项")
    tb.expectEqual(AccessibilityLabels.ocrRecaptureMenuItem(), "Recapture Last Region", "英文：重识上次区域菜单项")
    tb.expectEqual(AccessibilityLabels.ocrRecaptureButton(), "Recapture Last Region (R)", "英文：重识上次区域（R）")
    tb.expectEqual(AccessibilityLabels.ocrReselectButton(), "Reselect Area", "英文：重选区域按钮")
    tb.expectEqual(AccessibilityLabels.ocrFixedRegionLostTitle(), "Fixed region unavailable", "英文：固定区域失效标题")
    L10n.language = .simplifiedChinese

    if tb.failures == 0 {
        print("✅ L10n & Tooltip \(tb.checks) 项断言全部通过")
    } else {
        print("❌ L10n & Tooltip \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
