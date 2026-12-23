import CoreGraphics
import Foundation

// 选区数值精确输入（纯逻辑）单测：字段解析、像素↔点换算、夹取、回车应用与非法输入还原
private var numericFailures = 0
private var numericChecks = 0

private func nExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    numericChecks += 1
    if !condition {
        numericFailures += 1
        print("  ✗ SelectionNumericEditTests.swift:\(line)  \(message)")
    }
}

private func nExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    nExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func nExpectRect(_ actual: CGRect, _ expected: CGRect, _ message: String, line: Int = #line) {
    let same = abs(actual.minX - expected.minX) < 0.0001 && abs(actual.minY - expected.minY) < 0.0001
        && abs(actual.width - expected.width) < 0.0001 && abs(actual.height - expected.height) < 0.0001
    nExpect(same, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runSelectionNumericEditTests() -> Int {
    numericFailures = 0
    numericChecks = 0

    // 1440×900 的 2x 屏（2880×1800 像素）
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

    // MARK: 1) 解析：只认非负整数

    nExpectEqual(SelectionNumericEdit.parse("800") ?? -1, 800, "普通整数")
    nExpectEqual(SelectionNumericEdit.parse(" 600 ") ?? -1, 600, "首尾空白忽略")
    nExpectEqual(SelectionNumericEdit.parse("0") ?? -1, 0, "0 合法")
    nExpectEqual(SelectionNumericEdit.parse("１２３") ?? -1, 123, "全角数字转半角")
    nExpect(SelectionNumericEdit.parse("") == nil, "空串非法")
    nExpect(SelectionNumericEdit.parse("   ") == nil, "只有空白非法")
    nExpect(SelectionNumericEdit.parse("-5") == nil, "负数非法")
    nExpect(SelectionNumericEdit.parse("1.5") == nil, "小数非法")
    nExpect(SelectionNumericEdit.parse("12px") == nil, "带单位非法")
    nExpect(SelectionNumericEdit.parse("abc") == nil, "字母非法")
    nExpect(SelectionNumericEdit.parse("100000") == nil, "超过 maxPixels 非法")
    nExpectEqual(SelectionNumericEdit.parse(String(SelectionNumericEdit.maxPixels)) ?? -1,
                 SelectionNumericEdit.maxPixels, "正好等于 maxPixels 合法")

    // MARK: 2) Tab 键判定

    nExpect(SelectionNumericEdit.isOpenEditorKey(charactersIgnoringModifiers: "\t", hasModifiers: false),
            "无修饰 Tab → 打开数值编辑")
    nExpect(!SelectionNumericEdit.isOpenEditorKey(charactersIgnoringModifiers: "\t", hasModifiers: true),
            "带修饰的 Tab 不抢（让位给自定义快捷键）")
    nExpect(!SelectionNumericEdit.isOpenEditorKey(charactersIgnoringModifiers: "1", hasModifiers: false),
            "普通按键不打开")
    nExpect(!SelectionNumericEdit.isOpenEditorKey(charactersIgnoringModifiers: nil, hasModifiers: false),
            "取不到字符不打开")

    // MARK: 2.5) 面板内编辑键：Esc 取消 / 回车应用

    nExpectEqual(SelectionNumericEdit.editKey(charactersIgnoringModifiers: "\u{1b}"), .cancel, "Esc → 取消")
    nExpectEqual(SelectionNumericEdit.editKey(charactersIgnoringModifiers: "\r"), .apply, "回车 → 应用")
    nExpectEqual(SelectionNumericEdit.editKey(charactersIgnoringModifiers: "\u{3}"), .apply, "小键盘回车 → 应用")
    nExpect(SelectionNumericEdit.editKey(charactersIgnoringModifiers: "1") == nil, "数字键不算编辑键")
    nExpect(SelectionNumericEdit.editKey(charactersIgnoringModifiers: nil) == nil, "取不到字符不算编辑键")

    // MARK: 3) 最小边长（像素）

    nExpectEqual(SelectionNumericEdit.minPixels(scale: 1), 4, "1x 屏最小 4px（= minSide 点）")
    nExpectEqual(SelectionNumericEdit.minPixels(scale: 2), 8, "2x 屏最小 8px（= minSide 4 点）")
    nExpectEqual(SelectionNumericEdit.minPixels(scale: 0.5), 4, "scale < 1 也至少 4px")

    // MARK: 4) 选区 → 字段值（像素；X / Y 以屏幕左上角为原点）

    let selection = CGRect(x: 300, y: 400, width: 200, height: 150)   // 300..500, 400..550
    let values = SelectionNumericEdit.values(for: selection, in: bounds, scale: 2)
    nExpectEqual(values.width, 400, "宽 200 点 → 400px")
    nExpectEqual(values.height, 300, "高 150 点 → 300px")
    nExpectEqual(values.x, 600, "X = minX 300 点 → 600px")
    nExpectEqual(values.y, 700, "Y = 屏幕顶到选区顶边：(900 - 550) 点 → 700px")
    nExpectEqual(values.texts, ["400", "300", "600", "700"], "文本框顺序 = 宽 高 X Y")
    nExpectEqual(values[.width], 400, "按字段取值：宽")
    nExpectEqual(values[.height], 300, "按字段取值：高")
    nExpectEqual(values[.x], 600, "按字段取值：X")
    nExpectEqual(values[.y], 700, "按字段取值：Y")
    nExpectEqual(SelectionNumericEdit.Field.allCases.map(\.rawValue), [0, 1, 2, 3], "字段顺序固定")

    let topEdge = CGRect(x: 0, y: 800, width: 100, height: 100)        // 贴屏幕顶边
    nExpectEqual(SelectionNumericEdit.values(for: topEdge, in: bounds, scale: 2).y, 0, "贴顶边 → Y = 0")
    let bottomEdge = CGRect(x: 0, y: 0, width: 100, height: 50)
    nExpectEqual(SelectionNumericEdit.values(for: bottomEdge, in: bounds, scale: 2).y, 1700,
                 "贴底边 → Y = (900 - 50) * 2 = 1700px")
    nExpectEqual(SelectionNumericEdit.values(for: selection, in: bounds, scale: 1).width, 200, "1x 屏宽 = 200px")

    // MARK: 5) 字段值 → 选区（夹取 / 最小 / 换算）

    nExpectRect(SelectionNumericEdit.rect(from: values, in: bounds, scale: 2), selection,
                "字段值还原回原选区（往返无损）")
    nExpectEqual(SelectionNumericEdit.rect(from: values, in: bounds, scale: 1),
                 CGRect(x: 600, y: 0, width: 400, height: 300),
                 "同一组像素在 1x 屏上点数翻倍（Y 越界被夹到屏幕底边）")
    nExpectRect(SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 9, height: 11, x: 10, y: 20),
                                          in: bounds, scale: 2),
                CGRect(x: 5, y: 900 - 10 - 5.5, width: 4.5, height: 5.5),
                "奇像素在 2x 屏上换算成半点（不丢亚像素精度）")

    // 最小 4px（同时不低于选区有效下限）
    let tiny = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 0, height: 1, x: 0, y: 0),
                                         in: bounds, scale: 2)
    nExpectEqual(tiny.width, 4, "宽 0px → 夹到最小 8px = 4 点")
    nExpectEqual(tiny.height, 4, "高 1px → 夹到最小 8px = 4 点")
    nExpect(SelectionGeometry.isValid(tiny), "夹完的选区仍然有效（不会被判成太小清空）")
    let tiny1x = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 0, height: 0, x: 0, y: 0),
                                           in: bounds, scale: 1)
    nExpectEqual(tiny1x.width, 4, "1x 屏最小 4px = 4 点")

    // 超过屏幕的宽高
    let hugeSize = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 99_999, height: 99_999,
                                                                              x: 0, y: 0),
                                            in: bounds, scale: 2)
    nExpectEqual(hugeSize.width, 1440, "超宽 → 夹到屏幕宽（点）")
    nExpectEqual(hugeSize.height, 900, "超高 → 夹到屏幕高（点）")
    nExpectEqual(hugeSize.minX, 0, "夹完后仍贴左边")
    nExpectEqual(hugeSize.maxY, 900, "夹完后仍贴顶边")

    // 位置越界 → 夹在屏幕内
    let farRight = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 100, height: 100,
                                                                              x: 99_999, y: 0),
                                            in: bounds, scale: 2)
    nExpectEqual(farRight.maxX, 1440, "X 超右 → 选区右边贴屏幕右边")
    nExpectEqual(farRight.width, 50, "夹取不改宽度（100px = 50 点）")
    nExpectEqual(farRight.maxY, 900, "Y = 0 → 贴屏幕顶边")
    let farBottom = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 100, height: 100,
                                                                               x: 0, y: 99_999),
                                             in: bounds, scale: 2)
    nExpectEqual(farBottom.minY, 0, "Y 超下 → 选区底边贴屏幕底边")
    nExpectEqual(farBottom.maxY, 50, "夹取不改高度（100px = 50 点）")
    let negativeX = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 100, height: 100,
                                                                               x: -50, y: -50),
                                             in: bounds, scale: 2)
    nExpectEqual(negativeX.minX, 0, "负 X → 夹到 0")
    nExpectEqual(negativeX.maxY, 900, "负 Y → 顶边贴屏幕顶")

    let moved = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 400, height: 300,
                                                                            x: 200, y: 100),
                                         in: bounds, scale: 2)
    nExpectRect(moved, CGRect(x: 100, y: 900 - 50 - 150, width: 200, height: 150),
                "改位置：X 200px → 左边 100 点，Y 100px → 顶边距顶 50 点")

    // 非零 bounds 原点（多屏 / 非零起点也按屏幕左上角换算）
    let offsetBounds = CGRect(x: 100, y: 50, width: 800, height: 600)
    let offsetRect = SelectionNumericEdit.rect(from: SelectionNumericEdit.Values(width: 200, height: 100,
                                                                                x: 20, y: 40),
                                              in: offsetBounds, scale: 1)
    nExpectRect(offsetRect, CGRect(x: 120, y: 50 + 600 - 40 - 100, width: 200, height: 100),
                "非零原点 bounds：X/Y 仍相对屏幕左上角")
    let offsetValues = SelectionNumericEdit.values(for: offsetRect, in: offsetBounds, scale: 1)
    nExpectEqual(offsetValues.x, 20, "非零原点：回读 X")
    nExpectEqual(offsetValues.y, 40, "非零原点：回读 Y")

    // MARK: 6) 文本 → 选区（回车应用 / 非法输入还原）

    nExpectEqual(SelectionNumericEdit.apply(texts: ["400", "300", "600", "700"], in: bounds, scale: 2),
                 .applied(selection), "合法文本 → 应用到原选区")
    nExpectEqual(SelectionNumericEdit.apply(texts: ["400", "abc", "600", "700"], in: bounds, scale: 2),
                 .invalid(field: .height), "高非法 → 指出字段 = 高（不改选区）")
    nExpectEqual(SelectionNumericEdit.apply(texts: ["400", "300", "-1", "700"], in: bounds, scale: 2),
                 .invalid(field: .x), "X 非法 → 指出字段 = X")
    nExpectEqual(SelectionNumericEdit.apply(texts: [], in: bounds, scale: 2),
                 .invalid(field: .width), "字段数量不对 → 非法")
    let clampedApply = SelectionNumericEdit.apply(texts: ["99999", "99999", "99999", "99999"], in: bounds, scale: 2)
    nExpectEqual(clampedApply, .applied(CGRect(x: 0, y: 0, width: 1440, height: 900)),
                 "合法但越界 → 夹成整屏")

    // 应用结果一定有效、且不越出屏幕
    for texts in [["0", "0", "0", "0"], ["10", "10", "1000", "1000"], ["400", "300", "0", "0"]] {
        guard case .applied(let rect) = SelectionNumericEdit.apply(texts: texts, in: bounds, scale: 2) else {
            nExpect(false, "合法文本应能应用：\(texts)")
            continue
        }
        nExpect(SelectionGeometry.isValid(rect), "应用后的选区有效：\(texts)")
        nExpect(bounds.contains(rect), "应用后的选区不越出屏幕：\(texts) → \(rect)")
    }

    // MARK: 7) 字段标签 / 提示

    nExpectEqual(SelectionNumericEdit.Field.width.label, L10n.t("宽", "W"), "宽字段标签随语言")
    nExpectEqual(SelectionNumericEdit.Field.height.label, L10n.t("高", "H"), "高字段标签随语言")
    nExpect(!SelectionNumericEdit.hint.isEmpty, "使用提示非空")

    if numericFailures == 0 {
        print("✅ SelectionNumericEdit \(numericChecks) 项断言全部通过")
    } else {
        print("❌ SelectionNumericEdit \(numericFailures)/\(numericChecks) 项断言失败")
    }
    return numericFailures
}
