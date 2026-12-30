import CoreGraphics
import Foundation

private let tb = TestBed("OCRPanelLayoutTests.swift")

// OCR 结果面板底部按钮条（纯几何）+ 译文浮窗定位（纯几何）单测
func runOCRPanelLayoutTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let m = OCRPanelButtonBar.margin
    let w = OCRPanelButtonBar.buttonWidth
    let gap = OCRPanelButtonBar.buttonGap

    // ============================================================
    // MARK: - 1) 尺寸常量
    // ============================================================

    tb.expectClose(m, 12, "内容区边距 12pt")
    tb.expectClose(w, 84, "按钮宽 84pt")
    tb.expectClose(OCRPanelButtonBar.buttonHeight, 28, "按钮高 28pt")
    tb.expectClose(gap, 8, "按钮间距 8pt")
    tb.expectClose(OCRPanelButtonBar.directionPopUpMinWidth, 120, "方向下拉最小宽 120pt")

    // ============================================================
    // MARK: - 2) 按钮条最小宽度（margin × 2 + 各按钮宽 + 间距）
    // ============================================================

    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: 0), m * 2, "没有按钮时只剩左右边距")
    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: 1), m * 2 + w, "1 个按钮")
    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: 2), m * 2 + w * 2 + gap, "2 个按钮 + 1 个间距")
    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: 3), m * 2 + w * 3 + gap * 2, "3 个按钮 + 2 个间距")
    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: 5),
                   m * 2 + w * 5 + gap * 4, "5 个按钮 + 4 个间距")
    tb.expectClose(OCRPanelButtonBar.minimumWidth(buttonCount: -3), m * 2, "负数按 0 个按钮算")
    // 单调递增：多一个可见按钮就要多一格按钮宽（第一个没有前置间距，之后每个再加一个间距）
    for count in 1...5 {
        let previous = OCRPanelButtonBar.minimumWidth(buttonCount: count - 1)
        let current = OCRPanelButtonBar.minimumWidth(buttonCount: count)
        let expected = count == 1 ? w : w + gap
        tb.expectClose(current - previous, expected, "多一个按钮多 \(expected)pt（第 \(count) 个）")
    }

    // 主面板：「关闭」「复制」「继续框选」常驻，翻译开关 / 精确识别 / 打开链接按需
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false,
                                                           showsRefine: false,
                                                           showsOpenLink: false),
                   m * 2 + w * 3 + gap * 2, "常驻：关闭 + 复制 + 继续框选")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false,
                                                           showsRefine: false,
                                                           showsOpenLink: false,
                                                           showsContinue: false),
                   m * 2 + w * 2 + gap, "showsContinue=false：只剩关闭 + 复制")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true,
                                                           showsRefine: false,
                                                           showsOpenLink: false),
                   m * 2 + w * 4 + gap * 3, "关闭 + 翻译开关 + 继续框选 + 复制")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true,
                                                           showsRefine: true,
                                                           showsOpenLink: false),
                   m * 2 + w * 5 + gap * 4, "再多一个精确识别")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true,
                                                           showsRefine: true,
                                                           showsOpenLink: true),
                   m * 2 + w * 6 + gap * 5, "6 个按钮全显示")
    // 翻译开关出现后按钮条一定变宽（原来能放下 3 个按钮的宽度现在放不下了）
    let threeButtons = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false,
                                                              showsRefine: false,
                                                              showsOpenLink: false)
    let fourButtons = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true,
                                                             showsRefine: false,
                                                             showsOpenLink: false)
    tb.expect(fourButtons > threeButtons, "翻译开关出现后按钮条最小宽度变大")
    tb.expectClose(fourButtons - threeButtons, w + gap, "差值 = 一个按钮宽 + 一个间距")

    // 两段式等精确档时的「取消」按钮：每多一个可见按钮多一格按钮宽 + 一个间距；默认不显示
    let withCancel = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false,
                                                             showsRefine: false,
                                                             showsOpenLink: false,
                                                             showsCancel: true)
    tb.expectClose(withCancel - threeButtons, w + gap, "多一个取消按钮 → 多一个按钮宽 + 一个间距")
    tb.expectClose(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: true,
                                                           showsRefine: true,
                                                           showsOpenLink: true,
                                                           showsCancel: true),
                   m * 2 + w * 7 + gap * 6, "7 个按钮全显示（含取消）")
    tb.expectEqual(OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: false,
                                                           showsRefine: false,
                                                           showsOpenLink: false),
                   threeButtons, "showsCancel 默认 false（旧的调用签名结果不变）")

    // 译文浮窗：「复制」常驻，方向下拉 / 重试按需
    tb.expectClose(OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: false, showsRetry: false),
                   m * 2 + w, "只有一个复制按钮")
    tb.expectClose(OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: true, showsRetry: false),
                   m * 2 + w + gap + OCRPanelButtonBar.directionPopUpMinWidth, "方向下拉 + 复制")
    tb.expectClose(OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: false, showsRetry: true),
                   m * 2 + w * 2 + gap, "重试 + 复制")
    tb.expectClose(OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: true, showsRetry: true),
                   m * 2 + w * 2 + gap * 2 + OCRPanelButtonBar.directionPopUpMinWidth, "方向下拉 + 重试 + 复制")
    tb.expect(OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: true, showsRetry: true)
                > OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: false, showsRetry: false),
              "多出方向下拉与重试后最小宽度变大")

    // ============================================================
    // MARK: - 3) 按钮从右往左排（宽度够就不重叠）
    // ============================================================

    tb.expectEqual(OCRPanelButtonBar.originsFromRight(buttonCount: 0, panelWidth: 400).count, 0, "0 个按钮没有 x")
    tb.expectEqual(OCRPanelButtonBar.originsFromRight(buttonCount: -2, panelWidth: 400).count, 0, "负数按 0 个按钮算")

    let exact = OCRPanelButtonBar.originsFromRight(buttonCount: 3, panelWidth: OCRPanelButtonBar.minimumWidth(buttonCount: 3))
    tb.expectEqual(exact.count, 3, "3 个按钮 3 个 x")
    tb.expectClose(exact[0], 292 - m - w, "最右按钮贴右边距")
    tb.expectClose(exact[2], m, "正好最小宽度时最左按钮贴左边距")
    for index in 1..<exact.count {
        tb.expectClose(exact[index - 1] - exact[index], w + gap,
                       "第 \(index) 与第 \(index + 1) 个按钮之间留一个间距（不重叠）")
    }

    // 窗口比最小宽度宽：照样只留一个间距，多出来的宽度留在左边
    let wide = OCRPanelButtonBar.originsFromRight(buttonCount: 5, panelWidth: 700)
    tb.expectClose(wide[0], 700 - m - w, "宽窗口最右按钮仍贴右边距")
    tb.expect(wide[4] > m, "宽窗口最左按钮不贴左边距（左侧留白）")
    tb.expect(wide[4] >= m, "按钮不越过左边距")
    for index in 1..<wide.count {
        tb.expectClose(wide[index - 1] - wide[index], w + gap, "宽窗口相邻按钮间距不变（不重叠）")
    }

    // 各按钮显隐组合下：最小宽度算出来就一定能放下全部按钮且互不重叠
    let combinations: [(toggle: Bool, refine: Bool, link: Bool)] = [
        (false, false, false), (true, false, false), (true, true, false), (true, true, true),
        (false, true, true), (true, false, true)
    ]
    for combination in combinations {
        var count = 3
        if combination.toggle { count += 1 }
        if combination.refine { count += 1 }
        if combination.link { count += 1 }
        let minimum = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: combination.toggle,
                                                             showsRefine: combination.refine,
                                                             showsOpenLink: combination.link)
        let origins = OCRPanelButtonBar.originsFromRight(buttonCount: count, panelWidth: minimum)
        tb.expectClose(origins[count - 1], m, "组合 \(combination)：最左贴左边距")
        tb.expectClose(origins[0], minimum - m - w, "组合 \(combination)：最右贴右边距")
        for index in 1..<origins.count {
            tb.expect(origins[index - 1] - origins[index] >= w + gap,
                      "组合 \(combination)：相邻按钮不重叠（第 \(index) 个）")
        }
    }

    // ============================================================
    // MARK: - 4) 译文浮窗定位（右侧 → 左侧 → 正下方）
    // ============================================================

    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let main = CGRect(x: 400, y: 300, width: 420, height: 320)
    let size = CGSize(width: 420, height: 320)

    tb.expectClose(OCRTranslationPanelPlacement.gap, 8, "浮窗与主面板间距 8pt")

    // 右侧放得下 → 贴右侧、间距 8、顶部对齐
    let right = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: main, visibleFrame: visible)
    tb.expectClose(right.minX, main.maxX + 8, "右侧定位：x = 主面板右边 + 8")
    tb.expectClose(right.maxY, main.maxY, "右侧定位：顶部对齐")
    tb.expectClose(right.width, size.width, "右侧定位：宽度不变")
    tb.expectClose(right.height, size.height, "右侧定位：高度不变")
    tb.expect(right.minX >= visible.minX && right.maxX <= visible.maxX, "右侧定位：横向不越出屏幕")
    tb.expectClose(OCRTranslationPanelPlacement.origin(size: size, mainPanelFrame: main, visibleFrame: visible).x,
                   right.minX, "origin 与 frame 用的是同一套算法")

    // 边界：右边正好贴到屏幕右沿也算放得下
    let exactRight = CGRect(x: visible.maxX - 8 - size.width - 420, y: 300, width: 420, height: 320)
    let exactRightFrame = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: exactRight, visibleFrame: visible)
    tb.expectClose(exactRightFrame.minX, exactRight.maxX + 8, "正好放得下时仍选右侧")
    tb.expectClose(exactRightFrame.maxX, visible.maxX, "正好放得下时贴住屏幕右沿")

    // 右侧差 1pt 放不下 → 改贴左侧
    let tooWideRight = CGRect(x: exactRight.minX + 1, y: 300, width: 420, height: 320)
    let flippedLeft = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: tooWideRight, visibleFrame: visible)
    tb.expectClose(flippedLeft.maxX, tooWideRight.minX - 8, "右侧差 1pt → 改贴左侧（间距 8）")
    tb.expectClose(flippedLeft.minX, tooWideRight.minX - 8 - size.width, "贴左侧时左沿 = 主面板左沿 - 8 - 浮窗宽")
    tb.expectClose(flippedLeft.maxY, tooWideRight.maxY, "贴左侧时顶部对齐")

    // 两侧都放不下（主面板占满整屏宽）→ 正下方左对齐
    let fullWidth = CGRect(x: 0, y: 400, width: 1440, height: 300)
    let below = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: fullWidth, visibleFrame: visible)
    tb.expectClose(below.minX, fullWidth.minX, "两侧都放不下 → 正下方左对齐")
    tb.expectClose(below.maxY, fullWidth.minY - 8, "正下方间距 8")
    tb.expect(below.maxY <= fullWidth.minY, "正下方不压住主面板")

    // 竖直方向：主面板贴顶、贴底都不跑出屏幕
    let topFlush = CGRect(x: 400, y: 580, width: 420, height: 320)
    let topFrame = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: topFlush, visibleFrame: visible)
    tb.expectClose(topFrame.maxY, visible.maxY, "主面板贴顶 → 顶部对齐不越出屏幕上沿")
    tb.expect(topFrame.minY >= visible.minY, "主面板贴顶 → 不越出屏幕下沿")
    let bottomFlush = CGRect(x: 400, y: 0, width: 420, height: 320)
    let bottomFrame = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: bottomFlush, visibleFrame: visible)
    tb.expectClose(bottomFrame.maxY, bottomFlush.maxY, "主面板贴底 → 顶部对齐（不额外下移）")
    tb.expectClose(bottomFrame.minY, 0, "主面板贴底 → 浮窗底边正好在屏幕下沿")

    // 浮窗比屏幕还大 → 夹到屏幕左下角（不越界）
    let huge = CGSize(width: 2000, height: 2000)
    let clamped = OCRTranslationPanelPlacement.frame(size: huge, mainPanelFrame: main, visibleFrame: visible)
    tb.expectClose(clamped.minX, visible.minX, "浮窗比屏幕宽 → x 夹到屏幕左沿")
    tb.expectClose(clamped.minY, visible.minY, "浮窗比屏幕高 → y 夹到屏幕下沿")

    // 副屏（负坐标屏幕）同样按那一屏的可见区域算：右侧放得下就贴右侧
    let leftScreen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let mainOnLeftScreen = CGRect(x: -1000, y: 300, width: 420, height: 320)
    let onLeftScreen = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: mainOnLeftScreen,
                                                          visibleFrame: leftScreen)
    tb.expectClose(onLeftScreen.minX, mainOnLeftScreen.maxX + 8, "副屏（负坐标）：贴主面板右侧")
    tb.expectClose(onLeftScreen.maxY, mainOnLeftScreen.maxY, "副屏（负坐标）：顶部对齐")
    tb.expect(onLeftScreen.maxX <= leftScreen.maxX, "副屏（负坐标）：不越出该屏右沿")
    // 副屏（负坐标）上贴着该屏右沿时右侧放不下 → 改贴左侧
    let flushOnLeftScreen = CGRect(x: -420, y: 300, width: 420, height: 320)
    let flippedOnLeftScreen = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: flushOnLeftScreen,
                                                                 visibleFrame: leftScreen)
    tb.expectClose(flippedOnLeftScreen.maxX, flushOnLeftScreen.minX - 8, "副屏（负坐标）：贴右沿时改贴左侧")
    tb.expect(flippedOnLeftScreen.minX >= leftScreen.minX, "副屏（负坐标）：贴左侧不越出该屏左沿")
    // 主面板在右侧那块屏上、右边放不下 → 贴它左侧（仍留在那一屏的可见区域内）
    let rightScreen = CGRect(x: 1440, y: 0, width: 1440, height: 900)
    let mainOnRightScreen = CGRect(x: 2200, y: 300, width: 420, height: 320)
    let onRightScreen = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: mainOnRightScreen,
                                                           visibleFrame: rightScreen)
    tb.expectClose(onRightScreen.maxX, mainOnRightScreen.minX - 8, "副屏（正坐标）：右侧放不下改贴左侧")
    tb.expect(onRightScreen.minX >= rightScreen.minX, "副屏（正坐标）：贴左侧不越出该屏左沿")

    // 自定义间距（有调用方要更大间隔时仍然一致）
    let wideGap = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: main,
                                                     visibleFrame: visible, gap: 20)
    tb.expectClose(wideGap.minX, main.maxX + 20, "自定义间距生效")

    if tb.failures == 0 {
        print("✅ OCRPanelLayout \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCRPanelLayout \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
