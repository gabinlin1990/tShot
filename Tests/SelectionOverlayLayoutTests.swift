import CoreGraphics

// 尺寸角标布局单测：默认贴选区下方居中、边缘翻转、避开工具栏、绝不越界
private var badgeFailures = 0
private var badgeChecks = 0

private func bExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    badgeChecks += 1
    if !condition {
        badgeFailures += 1
        print("  ✗ SelectionOverlayLayoutTests.swift:\(line)  \(message)")
    }
}

private func bExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    bExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runSelectionOverlayLayoutTests() -> Int {
    badgeFailures = 0
    badgeChecks = 0

    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let selection = CGRect(x: 300, y: 400, width: 400, height: 200)     // 300..700, 400..600
    let textSize = CGSize(width: 80, height: 13)

    // MARK: 1) 默认：选区下方居中

    let below = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection, bounds: bounds)
    bExpectEqual(below.width, 80 + SelectionOverlayLayout.badgePaddingH * 2, "宽度 = 文字宽 + 左右内边距")
    bExpectEqual(below.height, SelectionOverlayLayout.badgeHeight, "高度固定")
    bExpectEqual(below.midX, selection.midX, "水平居中于选区")
    bExpect(below.maxY <= selection.minY, "贴在选区下方，不压住选区")

    // MARK: 2) 贴近屏幕下边 → 翻到选区上方

    let lowSelection = CGRect(x: 300, y: 4, width: 400, height: 200)
    let flipped = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: lowSelection, bounds: bounds)
    bExpectEqual(flipped.minY, lowSelection.maxY + SelectionOverlayLayout.badgeGap, "下方放不下 → 放到选区上方")
    bExpect(flipped.minY >= bounds.minY, "翻转后不越出下边界")

    // MARK: 3) 避开工具栏

    let toolbar = CGRect(x: 300, y: 300, width: 400, height: 90)        // 正好占住选区下方的位置
    let avoided = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection,
                                                       bounds: bounds, avoiding: toolbar)
    bExpect(!avoided.intersects(toolbar), "会盖住工具栏 → 换到不打架的另一侧")
    bExpectEqual(avoided.minX, below.minX, "只是上下换位，水平位置不变")

    // MARK: 4) 贴边夹取

    let leftEdge = CGRect(x: 2, y: 400, width: 30, height: 100)
    let clampedLeft = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: leftEdge, bounds: bounds)
    bExpect(clampedLeft.minX >= bounds.minX + SelectionOverlayLayout.badgeEdge, "选区贴左边 → 角标夹回屏幕内")
    let rightEdge = CGRect(x: 1430, y: 400, width: 8, height: 100)
    let clampedRight = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: rightEdge, bounds: bounds)
    bExpect(clampedRight.maxX <= bounds.maxX - SelectionOverlayLayout.badgeEdge + 0.001, "选区贴右边 → 角标夹回屏幕内")
    let topEdge = CGRect(x: 300, y: 890, width: 400, height: 10)
    let clampedTop = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: topEdge, bounds: bounds)
    bExpect(clampedTop.maxY <= bounds.maxY, "选区贴顶边 → 角标不越出上边界")

    if badgeFailures == 0 {
        print("✅ SelectionOverlayLayout \(badgeChecks) 项断言全部通过")
    } else {
        print("❌ SelectionOverlayLayout \(badgeFailures)/\(badgeChecks) 项断言失败")
    }
    return badgeFailures
}
