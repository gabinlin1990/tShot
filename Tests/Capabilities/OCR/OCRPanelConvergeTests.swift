import CoreGraphics
import Foundation

private let tb = TestBed("OCRPanelConvergeTests.swift")

// OCR 结果面板交互收敛（纯逻辑）单测：
// 1) 主操作按钮策略（继续框选可用性 / 复制文案与说明 / 拷贝后关闭 / 图钉开关）
// 2) 连续识别文档参与策略 OCRDocumentPolicy（#86：pin / shelf 永远单次独立，不并入文档）
// 3) 「⋯」溢出菜单模型 OCRPanelOverflowMenu（分组 / 顺序 / 勾选 / 单选互斥 / 动作项）
// 4) 首选项与菜单动作的往返（applying）
func runOCRPanelConvergeTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let previousLanguage = L10n.language
    L10n.language = .simplifiedChinese
    defer { L10n.language = previousLanguage }

    // ============================================================
    // 1) 主操作按钮策略
    // ============================================================

    tb.expectEqual(OCRPanelActionPolicy.continueEnabled(hasResult: true), true,
                   "已有结果 → 继续框选可用")
    tb.expectEqual(OCRPanelActionPolicy.continueEnabled(hasResult: false), false,
                   "没有结果 → 继续框选禁用")

    tb.expectEqual(OCRPanelActionPolicy.copyButtonTitle(closeAfterCopy: false), "复制",
                   "默认复制按钮文案 = 复制")
    tb.expectEqual(OCRPanelActionPolicy.copyButtonTitle(closeAfterCopy: true), "拷贝并关闭",
                   "开启拷贝后关闭 → 文案变「拷贝并关闭」")
    tb.expect(OCRPanelActionPolicy.copyButtonTitle(closeAfterCopy: false)
                != OCRPanelActionPolicy.copyButtonTitle(closeAfterCopy: true),
              "拷贝后关闭开 / 关文案不同")
    tb.expectEqual(OCRPanelActionPolicy.copyButtonHelp(closeAfterCopy: false),
                   "复制全部内容（回车）", "默认复制说明")
    tb.expectEqual(OCRPanelActionPolicy.copyButtonHelp(closeAfterCopy: true),
                   "复制全部内容并关闭面板（回车）", "拷贝后关闭说明")
    tb.expectEqual(OCRPanelActionPolicy.closesAfterCopy(closeAfterCopy: false), false,
                   "拷贝后关闭关 → 复制不关面板")
    tb.expectEqual(OCRPanelActionPolicy.closesAfterCopy(closeAfterCopy: true), true,
                   "拷贝后关闭开 → 复制后关面板")
    tb.expectEqual(OCRPanelActionPolicy.pinToggled(alwaysOnTop: false), false, "图钉关")
    tb.expectEqual(OCRPanelActionPolicy.pinToggled(alwaysOnTop: true), true, "图钉开")

    // ============================================================
    // 2) 连续识别文档参与策略（#86）
    // ============================================================

    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .selection, documentActive: false), false,
                   "选区 OCR：没有活跃文档 → 单次，不追加")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .selection, documentActive: true), true,
                   "选区 OCR：点了继续框选（文档活跃）→ 追加到同一份文档")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .fixedRegion, documentActive: false), false,
                   "重识上次区域：单次模式 → 替换面板")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .fixedRegion, documentActive: true), true,
                   "重识上次区域：文档模式 → 追加一段")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .pin, documentActive: false), false,
                   "贴图识别文字：无文档 → 单次")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .pin, documentActive: true), false,
                   "贴图识别文字：即使有活跃 OCR 文档也强制单次独立（#86）")
    tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: .shelf, documentActive: true), false,
                   "历史窗口识别文字：即使有活跃 OCR 文档也强制单次独立")
    for source in [OCRRecognitionSource.selection, .fixedRegion, .shelf, .pin] {
        tb.expectEqual(OCRDocumentPolicy.appendsToDocument(source: source, documentActive: false), false,
                       "\(source)：没有文档会话时一律单次")
    }

    // ============================================================
    // 3) 「⋯」溢出菜单模型
    // ============================================================

    let defaults = OCRPanelPreferences.default
    let groups = OCRPanelOverflowMenu.groups(preferences: defaults)
    tb.expectEqual(groups.count, 3, "溢出菜单 3 组：开关 / 标点子菜单 / 动作")

    let group0 = groups[0]
    tb.expectEqual(group0.title, nil, "第 1 组是顶层项")
    tb.expectEqual(group0.entries.map(\.action), [.mergeParagraphs, .closeAfterCopy],
                   "第 1 组顺序：智能合段 → 拷贝后关闭")
    tb.expectEqual(group0.entries[0].title, "智能合段", "智能合段文案")
    tb.expectEqual(group0.entries[0].isChecked, true, "默认智能合段打勾")
    tb.expectEqual(group0.entries[1].title, "拷贝后关闭", "拷贝后关闭文案")
    tb.expectEqual(group0.entries[1].isChecked, false, "默认拷贝后关闭未勾")
    tb.expect(group0.entries[0].help?.isEmpty == false, "智能合段带悬停说明")
    tb.expect(group0.entries[1].help?.isEmpty == false, "拷贝后关闭带悬停说明")

    let group1 = groups[1]
    tb.expectEqual(group1.title, "标点", "第 2 组是标点子菜单")
    tb.expectEqual(group1.entries.map(\.action), [.punctuationNone, .punctuationChinese, .punctuationEnglish],
                   "标点子项顺序：原样 → 中文 → 英文")
    tb.expectEqual(group1.entries.map(\.title), ["原样", "中文标点", "英文标点"], "标点子项文案")
    tb.expectEqual(group1.entries.map(\.isChecked), [true, false, false], "默认标点 = 原样（只勾原样）")

    let group2 = groups[2]
    tb.expectEqual(group2.title, nil, "第 3 组是顶层动作项")
    tb.expectEqual(group2.entries.map(\.action), [.recaptureLastRegion, .reselectRegion],
                   "第 3 组顺序：重识上次区域（R） → 重选区域")
    tb.expectEqual(group2.entries[0].title, "重识上次区域（R）", "重识上次区域文案带 R")
    tb.expectEqual(group2.entries[1].title, "重选区域", "重选区域文案")
    tb.expectEqual(group2.entries.map(\.isChecked), [false, false], "动作项不打勾")

    // 各种偏好下的勾选状态
    var chinese = OCRPanelPreferences.default
    chinese.mergeParagraphs = false
    chinese.closeAfterCopy = true
    chinese.punctuationMode = .chinese
    let g = OCRPanelOverflowMenu.groups(preferences: chinese)
    tb.expectEqual(g[0].entries.map(\.isChecked), [false, true], "偏好：合段关 / 拷贝后关闭开")
    tb.expectEqual(g[1].entries.map(\.isChecked), [false, true, false], "偏好：标点 = 中文（只勾中文）")
    var english = OCRPanelPreferences.default
    english.punctuationMode = .english
    tb.expectEqual(OCRPanelOverflowMenu.groups(preferences: english)[1].entries.map(\.isChecked),
                   [false, false, true], "偏好：标点 = 英文（只勾英文）")
    // 标点三项永远互斥：任一模式下恰好一个勾
    for mode in [OCRPunctuationMode.none, .chinese, .english] {
        var prefs = OCRPanelPreferences.default
        prefs.punctuationMode = mode
        let checks = OCRPanelOverflowMenu.groups(preferences: prefs)[1].entries.map(\.isChecked)
        tb.expectEqual(checks.filter { $0 }.count, 1, "标点 \(mode.rawValue)：恰好一项打勾")
    }

    // 菜单项总数（7 个动作，全部出现在菜单里一次）
    let allActions = groups.flatMap { $0.entries.map(\.action) }
    tb.expectEqual(allActions.count, 7, "溢出菜单共 7 项动作")
    tb.expectEqual(Set(allActions).count, OCRPanelOverflowMenu.Action.allCases.count,
                   "每个动作在菜单里恰好出现一次")
    tb.expectEqual(allActions.count, Set(allActions).count, "菜单动作不重复")

    // ============================================================
    // 4) 菜单动作 → 偏好变更（applying）
    // ============================================================

    var prefs = OCRPanelPreferences.default
    prefs = OCRPanelOverflowMenu.applying(.mergeParagraphs, to: prefs)
    tb.expectEqual(prefs.mergeParagraphs, false, "点智能合段：开 → 关")
    prefs = OCRPanelOverflowMenu.applying(.mergeParagraphs, to: prefs)
    tb.expectEqual(prefs.mergeParagraphs, true, "再点智能合段：关 → 开")

    prefs = OCRPanelOverflowMenu.applying(.closeAfterCopy, to: prefs)
    tb.expectEqual(prefs.closeAfterCopy, true, "点拷贝后关闭：关 → 开")
    prefs = OCRPanelOverflowMenu.applying(.closeAfterCopy, to: prefs)
    tb.expectEqual(prefs.closeAfterCopy, false, "再点拷贝后关闭：开 → 关")

    prefs = OCRPanelOverflowMenu.applying(.punctuationChinese, to: prefs)
    tb.expectEqual(prefs.punctuationMode, .chinese, "点中文标点 → chinese")
    prefs = OCRPanelOverflowMenu.applying(.punctuationEnglish, to: prefs)
    tb.expectEqual(prefs.punctuationMode, .english, "点英文标点 → english（单选替换，不叠加）")
    prefs = OCRPanelOverflowMenu.applying(.punctuationChinese, to: prefs)
    tb.expectEqual(prefs.punctuationMode, .chinese, "点中文标点 → 从英文切到中文")
    prefs = OCRPanelOverflowMenu.applying(.punctuationNone, to: prefs)
    tb.expectEqual(prefs.punctuationMode, .none, "点原样 → none")
    prefs = OCRPanelOverflowMenu.applying(.punctuationNone, to: prefs)
    tb.expectEqual(prefs.punctuationMode, .none, "原样再点仍原样（单选不是开关）")

    let beforeAction = prefs
    prefs = OCRPanelOverflowMenu.applying(.recaptureLastRegion, to: prefs)
    prefs = OCRPanelOverflowMenu.applying(.reselectRegion, to: prefs)
    tb.expectEqual(prefs, beforeAction, "动作项（重识 / 重选）不改偏好")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.recaptureLastRegion), true, "重识上次区域是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.reselectRegion), true, "重选区域是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.mergeParagraphs), false, "智能合段不是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.closeAfterCopy), false, "拷贝后关闭不是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.punctuationNone), false, "标点原样不是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.punctuationChinese), false, "标点中文不是动作项")
    tb.expectEqual(OCRPanelOverflowMenu.isActionOnly(.punctuationEnglish), false, "标点英文不是动作项")

    // 英文界面下菜单文案跟着语言切换
    L10n.language = .english
    let enGroups = OCRPanelOverflowMenu.groups(preferences: OCRPanelPreferences.default)
    tb.expectEqual(enGroups[0].entries.map(\.title), ["Smart Merge", "Close After Copy"], "英文：开关文案")
    tb.expectEqual(enGroups[1].title, "Punctuation", "英文：标点子菜单")
    tb.expectEqual(enGroups[1].entries.map(\.title), ["As-is", "Chinese Punctuation", "English Punctuation"],
                   "英文：标点子项")
    tb.expectEqual(enGroups[2].entries.map(\.title), ["Recapture Last Region (R)", "Reselect Area"],
                   "英文：动作项文案")
    L10n.language = previousLanguage

    if tb.failures == 0 {
        print("✅ OCRPanelConverge \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCRPanelConverge \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
