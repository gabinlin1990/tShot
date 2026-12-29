import Cocoa

private let tb = TestBed("FontCatalogTests.swift")

// 字体选择按需 / 精简：常用字体表、当前字体补齐、完整列表不进菜单（只有子菜单展开时才枚举）

func runFontCatalogTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // MARK: 1) 常用字体表

    tb.expect(FontCatalog.commonFamilies.count >= 10 && FontCatalog.commonFamilies.count <= 30,
              "常用字体数量在 10–30 之间")
    tb.expectEqual(Set(FontCatalog.commonFamilies).count, FontCatalog.commonFamilies.count,
                   "常用字体不重复")
    tb.expect(FontCatalog.commonFamilies.contains("PingFang SC"), "常用字体含苹方-简")
    tb.expect(FontCatalog.commonFamilies.contains("PingFang TC"), "常用字体含苹方-繁")
    tb.expect(FontCatalog.commonFamilies.contains("Helvetica Neue"), "常用字体含 Helvetica Neue")

    // MARK: 2) 当前字体补齐规则（纯逻辑，注入 availability）

    let always: (String) -> Bool = { _ in true }
    let withCustom = FontCatalog.orderedCommonFamilies(including: "Zapfino", available: always)
    tb.expectEqual(withCustom.first, "Zapfino", "当前字体不在常用表 → 补在最前")
    tb.expectEqual(withCustom.count, FontCatalog.commonFamilies.count + 1, "补一条后数量 +1")
    tb.expectEqual(Array(withCustom.dropFirst()), FontCatalog.commonFamilies, "补完后其余顺序不变")
    let withExisting = FontCatalog.orderedCommonFamilies(including: "PingFang SC", available: always)
    tb.expectEqual(withExisting, FontCatalog.commonFamilies, "当前字体已在常用表 → 不重复不挪位")
    let withUnavailable = FontCatalog.orderedCommonFamilies(including: "Zapfino", available: { $0 != "Zapfino" })
    tb.expect(!withUnavailable.contains("Zapfino"), "当前字体系统没有 → 不补")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: nil, available: always),
                   FontCatalog.commonFamilies, "没有当前字体 → 原样常用表")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: "", available: always),
                   FontCatalog.commonFamilies, "空当前字体 → 原样常用表")
    tb.expectEqual(FontCatalog.orderedCommonFamilies(including: "Zapfino",
                                                     available: { $0 == "Zapfino" || $0 == "Menlo" }),
                   ["Zapfino", "Menlo"], "系统没有的常用家族被过滤掉")

    // MARK: 3) 菜单只铺常用字体 +「更多字体…」子菜单；子菜单展开前不枚举全量

    let menu = NSMenu()
    FontCatalog.populateMenu(menu, currentFamily: "PingFang SC",
                             target: nil, action: #selector(NSApplication.terminate(_:)))
    let commonEntries = FontCatalog.commonEntries(including: "PingFang SC")
    tb.expectEqual(menu.items.count, commonEntries.count + 2, "常用项 + 分隔线 + 更多字体… = 常用数 + 2")
    tb.expectEqual(menu.items.last?.title, L10n.t("更多字体…", "More Fonts…"), "最后一项是「更多字体…」")
    tb.expect(menu.items.last?.submenu != nil, "「更多字体…」带子菜单")
    tb.expect(menu.items.last?.representedObject is FontCatalogSubmenuDelegate,
              "子菜单填充器由菜单项持有（NSMenu.delegate 是弱引用）")
    tb.expectEqual(menu.items.last?.submenu?.items.count ?? -1, 0,
                   "「更多字体…」子菜单展开前是空的（没提前枚举全量字体）")
    let checkedFamilies = menu.items.compactMap { item -> String? in
        item.state == .on ? item.representedObject as? String : nil
    }
    tb.expect(checkedFamilies == ["PingFang SC"], "当前字体打勾且只勾一个")
    tb.expect(menu.items.contains { $0.isSeparatorItem }, "常用字体与「更多字体…」之间有分隔线")

    // 展开「更多字体…」子菜单才枚举全量字体：排除顶部已列出的常用项、不重复、只填一次
    if let submenu = menu.items.last?.submenu,
       let delegate = menu.items.last?.representedObject as? FontCatalogSubmenuDelegate {
        delegate.menuNeedsUpdate(submenu)
        let fullFamilies = submenu.items.compactMap { $0.representedObject as? String }
        let shownFamilies = Set(FontCatalog.commonEntries(including: "PingFang SC").map(\.family))
        tb.expect(!fullFamilies.isEmpty, "展开「更多字体…」后填入完整字体列表")
        tb.expect(fullFamilies.allSatisfy { !shownFamilies.contains($0) },
                  "完整列表已排除顶部常用字体")
        tb.expectEqual(Set(fullFamilies).count, fullFamilies.count, "完整列表不重复")
        let countAfterFirstUpdate = submenu.items.count
        delegate.menuNeedsUpdate(submenu)
        tb.expectEqual(submenu.items.count, countAfterFirstUpdate, "重复 menuNeedsUpdate 不重复追加")
    } else {
        tb.expect(false, "「更多字体…」子菜单或其填充器缺失")
    }

    if tb.failures == 0 {
        print("✅ 字体目录 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 字体目录 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
