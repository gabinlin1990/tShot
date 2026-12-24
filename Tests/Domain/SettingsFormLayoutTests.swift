import CoreGraphics

private let tb = TestBed("SettingsFormLayoutTests.swift")

// 设置页自动排版纯逻辑单测：分区高度 / 行槽位 / 页面高度 / 分区槽位；
// 文案换行导致行高变高时，后续行与分区整体下移、不重叠、不溢出。

func runSettingsFormLayoutTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    typealias L = SettingsFormLayout

    // ============================================================
    // MARK: - 1) 分区高度与行槽位
    // ============================================================

    let emptyHeight = L.sectionHeight(rowHeights: [])
    tb.expectEqual(emptyHeight, L.sectionHeaderHeight + L.sectionTopPadding + L.sectionBottomPadding,
                   "空分区高度 = 标题区 + 上下留白")
    tb.expect(L.rowSlots(rowHeights: []).isEmpty, "空分区没有行槽位")

    let heights: [CGFloat] = [24, 56, 18]
    let sectionHeight = L.sectionHeight(rowHeights: heights)
    tb.expectEqual(sectionHeight, L.sectionHeaderHeight + L.sectionTopPadding
                   + heights.reduce(0, +) + L.rowSpacing * 2 + L.sectionBottomPadding,
                   "分区高度 = 标题区 + 上留白 + 三行 + 两段行距 + 下留白")

    let slots = L.rowSlots(rowHeights: heights)
    tb.expectEqual(slots.count, 3, "三行 → 三个槽位")
    tb.expectEqual(slots[0].top, L.sectionHeaderHeight + L.sectionTopPadding, "首行顶边 = 标题区 + 上留白")
    tb.expectEqual(slots[0].height, 24, "首行高度原样")
    tb.expectEqual(slots[1].top, slots[0].bottom + L.rowSpacing, "次行顶边 = 上一行底边 + 行距")
    tb.expectEqual(slots[2].top, slots[1].bottom + L.rowSpacing, "第三行同理")
    tb.expectEqual(sectionHeight - slots[2].bottom, L.sectionBottomPadding, "末行底边到分区底 = 下留白")

    // 不重叠、不超出内容区
    for (index, slot) in slots.enumerated() {
        tb.expect(slot.top >= L.sectionHeaderHeight + L.sectionTopPadding - 0.001,
                  "第 \(index + 1) 行在标题区下方")
        tb.expect(slot.bottom <= sectionHeight - L.sectionBottomPadding + 0.001,
                  "第 \(index + 1) 行不越过分区底边")
        if index > 0 {
            tb.expect(slot.top >= slots[index - 1].bottom + L.rowSpacing - 0.001,
                      "第 \(index + 1) 行与上一行不重叠且保留行距")
        }
    }

    // ============================================================
    // MARK: - 2) 文案换行 → 行高变大 → 后续行整体下移（不再压在一起）
    // ============================================================

    let shortRows: [CGFloat] = [18, 18]
    let wrappedRows: [CGFloat] = [30, 18]      // 首行标签换行成 2 行
    let shortSlots = L.rowSlots(rowHeights: shortRows)
    let wrappedSlots = L.rowSlots(rowHeights: wrappedRows)
    tb.expectEqual(wrappedSlots[0].top, shortSlots[0].top, "首行顶边不因换行改变")
    tb.expectEqual(wrappedSlots[1].top - shortSlots[1].top, 12, "首行长高 12pt → 第二行整体下移 12pt")
    tb.expectEqual(L.sectionHeight(rowHeights: wrappedRows) - L.sectionHeight(rowHeights: shortRows), 12,
                   "分区高度同步增长 12pt")
    tb.expect(wrappedSlots[1].top >= wrappedSlots[0].bottom + L.rowSpacing - 0.001,
              "换行后两行仍不重叠")

    // 单个超长说明（如英文 hint 3-4 行）不会挤到后面的行
    let withLongHint: [CGFloat] = [24, 56, 28]
    let longHintSlots = L.rowSlots(rowHeights: withLongHint)
    tb.expectEqual(longHintSlots[2].top, longHintSlots[1].bottom + L.rowSpacing,
                   "长说明行之后的按钮行紧接其底边（含行距）")
    tb.expect(L.sectionHeight(rowHeights: withLongHint) > L.sectionHeight(rowHeights: [24, 14, 28]),
              "长说明比短说明撑高分区")

    // 更多行只会单调变高
    tb.expect(L.sectionHeight(rowHeights: [24, 24, 24]) > L.sectionHeight(rowHeights: [24, 24]),
              "多一行分区更高")

    // ============================================================
    // MARK: - 3) 页面高度与分区槽位
    // ============================================================

    let pageEmpty = L.pageHeight(sectionHeights: [])
    tb.expectEqual(pageEmpty, L.pageTopMargin + L.pageHeaderHeight + L.pageHeaderGap + L.pageBottomMargin,
                   "没有分区时页面高度 = 上下边距 + 页头 + 页头间距")

    let sectionHeights: [CGFloat] = [80, 200, 60]
    let pageHeight = L.pageHeight(sectionHeights: sectionHeights)
    tb.expectEqual(pageHeight, L.pageTopMargin + L.pageHeaderHeight + L.pageHeaderGap
                   + sectionHeights.reduce(0, +) + L.sectionGap * 2 + L.pageBottomMargin,
                   "页面高度 = 顶边距 + 页头 + 页头间距 + 三分区 + 两段分区间距 + 底边距")

    let sectionSlots = L.sectionSlots(sectionHeights: sectionHeights)
    tb.expectEqual(sectionSlots.count, 3, "三分区 → 三个槽位")
    tb.expectEqual(sectionSlots[0].top, L.pageTopMargin + L.pageHeaderHeight + L.pageHeaderGap,
                   "首分区顶边 = 顶边距 + 页头 + 页头间距")
    tb.expectEqual(sectionSlots[1].top, sectionSlots[0].bottom + L.sectionGap, "次分区顶边 = 上一分区底边 + 分区间距")
    tb.expectEqual(sectionSlots[2].top, sectionSlots[1].bottom + L.sectionGap, "第三分区同理")
    tb.expectEqual(pageHeight - sectionSlots[2].bottom, L.pageBottomMargin, "末分区底边到文档底 = 底边距")

    for (index, slot) in sectionSlots.enumerated() {
        tb.expect(slot.height == sectionHeights[index], "第 \(index + 1) 分区高度原样")
        tb.expect(slot.bottom <= pageHeight - L.pageBottomMargin + 0.001, "第 \(index + 1) 分区不越过文档底边")
        if index > 0 {
            tb.expect(slot.top >= sectionSlots[index - 1].bottom + L.sectionGap - 0.001,
                      "第 \(index + 1) 分区与上一分区不重叠且保留分区间距")
        }
    }

    // 分区内容变高（换行 / 多一行）→ 后面的分区与文档整体下移
    let tallerSections: [CGFloat] = [80, 240, 60]
    let tallerSlots = L.sectionSlots(sectionHeights: tallerSections)
    tb.expectEqual(tallerSlots[2].top - sectionSlots[2].top, 40, "中间分区长高 40pt → 后续分区下移 40pt")
    tb.expectEqual(L.pageHeight(sectionHeights: tallerSections) - pageHeight, 40, "文档高度同步增长 40pt")
    tb.expect(tallerSlots[2].bottom <= L.pageHeight(sectionHeights: tallerSections) - L.pageBottomMargin + 0.001,
              "长高后末分区仍不越过文档底边")

    // 槽位按「文档顶边向下」递增
    tb.expect(sectionSlots[0].top < sectionSlots[1].top && sectionSlots[1].top < sectionSlots[2].top,
              "分区槽位自上而下递增")

    if tb.failures == 0 {
        print("✅ 设置页自动排版 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 设置页自动排版 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
