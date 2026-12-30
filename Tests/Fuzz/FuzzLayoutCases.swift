import Foundation
import CoreGraphics

// 布局 / 几何计算（纯几何）的随机 fuzz。
// 契约：结果有限（不 NaN / 不溢出）、尺寸非负、该夹进 bounds 的都夹进去、该不重叠的都不重叠。

enum FuzzLayoutCases {
    static let all: [FuzzCase] = [selectionOverlay, ocrPanel, previewPanel, settingsForm]

    // MARK: - 遮罩挂件（尺寸角标 / 数值面板 / 变换角标 / 提示条 / 气泡）

    /// 统一的「夹在 bounds 内」判定：左 / 下一定夹住；右 / 上在自身放得下时也必须夹住
    private static func expectClamped(_ rect: CGRect, bounds: CGRect, edge: CGFloat, label: String, report: FuzzReporter) {
        report.expect(isFinite(rect), "\(label) 结果非有限：\(rect)（bounds=\(bounds)）")
        report.expect(rect.width > 0 && rect.height > 0, "\(label) 宽高非正：\(rect)（bounds=\(bounds)）")
        report.expect(rect.minX >= bounds.minX + edge - 1e-6,
                      "\(label) 左边越界：\(rect)（bounds=\(bounds) edge=\(edge)）")
        report.expect(rect.minY >= bounds.minY + edge - 1e-6,
                      "\(label) 下边越界：\(rect)（bounds=\(bounds) edge=\(edge)）")
        if rect.width <= bounds.width - edge * 2 + 1e-9 {
            report.expect(rect.maxX <= bounds.maxX - edge + 1e-6,
                          "\(label) 右边越界：\(rect)（bounds=\(bounds) edge=\(edge)）")
        }
        if rect.height <= bounds.height - edge * 2 + 1e-9 {
            report.expect(rect.maxY <= bounds.maxY - edge + 1e-6,
                          "\(label) 上边越界：\(rect)（bounds=\(bounds) edge=\(edge)）")
        }
    }

    private static let selectionOverlay = FuzzCase(
        name: "layout.selectionOverlay",
        summary: "SelectionOverlayLayout / 悬停气泡：角标与提示条夹在屏幕内、不压住选区与按钮"
    ) { rng, report in
        let bounds = rng.cleanBounds(200, 4000)
        let textSize = CGSize(width: rng.cleanSide(0, 600), height: rng.cleanSide(0, 120))
        // 选区：可能完全在屏内，也可能贴边 / 超出屏幕
        let selection: CGRect
        if rng.chance(0.7) {
            let width = CGFloat(rng.double(1...Double(bounds.width)))
            let height = CGFloat(rng.double(1...Double(bounds.height)))
            selection = CGRect(x: bounds.minX + CGFloat(rng.double(0...max(0, Double(bounds.width - width)))),
                               y: bounds.minY + CGFloat(rng.double(0...max(0, Double(bounds.height - height)))),
                               width: width, height: height)
        } else {
            selection = CGRect(x: bounds.minX + rng.cleanCoordinate(-500, 500),
                               y: bounds.minY + rng.cleanCoordinate(-500, 500),
                               width: CGFloat(rng.double(0...Double(bounds.width * 2))),
                               height: CGFloat(rng.double(0...Double(bounds.height * 2))))
        }
        let avoiding: CGRect? = rng.chance(0.5) ? nil : CGRect(x: bounds.midX - 100, y: bounds.minY + 8,
                                                              width: 200, height: 60)

        // 尺寸角标
        let badge = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection,
                                                          bounds: bounds, avoiding: avoiding)
        expectClamped(badge, bounds: bounds, edge: SelectionOverlayLayout.badgeEdge, label: "尺寸角标", report: report)

        // 数值输入面板
        let panelSize = CGSize(width: CGFloat(rng.double(50...400)), height: CGFloat(rng.double(20...80)))
        let panel = SelectionOverlayLayout.numericPanelFrame(size: panelSize, selection: selection,
                                                             bounds: bounds, avoiding: avoiding)
        expectClamped(panel, bounds: bounds, edge: SelectionOverlayLayout.badgeEdge, label: "数值面板", report: report)

        // 变换角标
        let transformBadge = SelectionOverlayLayout.transformBadgeFrame(textSize: textSize,
                                                                        selection: selection, bounds: bounds)
        expectClamped(transformBadge, bounds: bounds, edge: SelectionOverlayLayout.badgeEdge,
                      label: "变换角标", report: report)

        // 常驻操作提示 / 顶部轻提示
        let hint = SelectionOverlayLayout.operationHintFrame(textSize: textSize, bounds: bounds)
        expectClamped(hint, bounds: bounds, edge: SelectionOverlayLayout.badgeEdge, label: "操作提示", report: report)
        let toast = SelectionOverlayLayout.toastFrame(textSize: textSize, bounds: bounds)
        expectClamped(toast, bounds: bounds, edge: SelectionOverlayLayout.badgeEdge, label: "轻提示", report: report)

        // 悬停气泡：贴着按钮上方，放不下翻下方
        let anchor = CGRect(x: bounds.minX + CGFloat(rng.double(0...Double(bounds.width))),
                            y: bounds.minY + CGFloat(rng.double(0...Double(bounds.height))),
                            width: CGFloat(rng.double(10...200)), height: CGFloat(rng.double(10...60)))
        let bubble = SelectionToolbarHoverLayout.bubbleFrame(textSize: textSize, anchor: anchor, bounds: bounds)
        expectClamped(bubble, bounds: bounds, edge: SelectionToolbarHoverLayout.edge, label: "悬停气泡", report: report)

        // 上方放得下时必须贴上方，且不压住按钮
        let above = anchor.maxY + SelectionToolbarHoverLayout.gap
        if above + bubble.height <= bounds.maxY - SelectionToolbarHoverLayout.edge {
            report.expect(abs(bubble.minY - above) < 1e-6,
                          "上方放得下时应贴上方：\(bubble)（anchor=\(anchor) 期望 minY=\(above)）")
            report.expect(!bubble.intersects(anchor), "悬停气泡压住了按钮：\(bubble) / \(anchor)")
        }

        // 选区完全在屏内、且「下方或上方」至少有一侧放得下角标时，角标不许压住选区
        // （没有 avoiding 干扰时，代码会直接取第一个放得下的候选位置）
        let selectionInside = bounds.contains(selection)
        if selectionInside && avoiding == nil {
            let badgeBelow = selection.minY - SelectionOverlayLayout.badgeGap
                - SelectionOverlayLayout.badgeHeight >= bounds.minY + SelectionOverlayLayout.badgeEdge
            let badgeAbove = selection.maxY + SelectionOverlayLayout.badgeGap
                + SelectionOverlayLayout.badgeHeight <= bounds.maxY - SelectionOverlayLayout.badgeEdge
            if badgeBelow || badgeAbove {
                report.expect(!badge.intersects(selection),
                              "尺寸角标压住了选区：\(badge) / selection=\(selection) bounds=\(bounds)")
            }
            let panelBelow = selection.minY - SelectionOverlayLayout.badgeGap
                - panelSize.height >= bounds.minY + SelectionOverlayLayout.badgeEdge
            let panelAbove = selection.maxY + SelectionOverlayLayout.badgeGap
                + panelSize.height <= bounds.maxY - SelectionOverlayLayout.badgeEdge
            if panelBelow || panelAbove {
                report.expect(!panel.intersects(selection),
                              "数值面板压住了选区：\(panel) / selection=\(selection) bounds=\(bounds)")
            }
        }
    }

    // MARK: - OCR 面板按钮条与译文浮窗定位

    private static let ocrPanel = FuzzCase(
        name: "layout.ocrPanel",
        summary: "OCRPanelButtonBar / OCRTranslationPanelPlacement：最小宽度单调、按钮不重叠、浮窗夹在屏幕内"
    ) { rng, report in
        // ---- 最小宽度公式 ----
        let buttonCount = rng.int(-3...8)
        let minimum = OCRPanelButtonBar.minimumWidth(buttonCount: buttonCount)
        if buttonCount <= 0 {
            report.expect(minimum == OCRPanelButtonBar.margin * 2, "0 个按钮也应保留左右边距：\(minimum)")
        } else {
            let expected = OCRPanelButtonBar.margin * 2
                + CGFloat(buttonCount) * OCRPanelButtonBar.buttonWidth
                + CGFloat(buttonCount - 1) * OCRPanelButtonBar.buttonGap
            report.expect(abs(minimum - expected) < 1e-9,
                          "\(buttonCount) 个按钮的最小宽度算错：\(minimum) vs \(expected)")
            report.expect(minimum > OCRPanelButtonBar.minimumWidth(buttonCount: buttonCount - 1),
                          "按钮数增加时最小宽度必须单调递增：\(buttonCount)")
        }

        // ---- 主面板 / 译文浮窗的最小宽度随开关单调递增 ----
        let toggle = rng.bool(), refine = rng.bool(), openLink = rng.bool()
        let mainWidth = OCRPanelButtonBar.mainPanelMinimumWidth(showsTranslateToggle: toggle,
                                                               showsRefine: refine, showsOpenLink: openLink)
        let baseCount = 3 + (toggle ? 1 : 0) + (refine ? 1 : 0) + (openLink ? 1 : 0)
        report.expect(abs(mainWidth - OCRPanelButtonBar.minimumWidth(buttonCount: baseCount)) < 1e-9,
                      "主面板最小宽度应与可见按钮数一致：\(mainWidth) / \(baseCount) 个按钮")
        report.expect(mainWidth >= OCRPanelButtonBar.minimumWidth(buttonCount: 3),
                      "主面板至少放得下三个常驻按钮：\(mainWidth)")

        let popUp = rng.bool(), retry = rng.bool()
        let translationWidth = OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: popUp,
                                                                             showsRetry: retry)
        report.expect(translationWidth >= OCRPanelButtonBar.margin * 2 + OCRPanelButtonBar.buttonWidth,
                      "译文浮窗至少放得下「复制」按钮：\(translationWidth)")
        if popUp {
            report.expect(translationWidth > OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: false,
                                                                                           showsRetry: retry),
                          "多一个方向下拉必须更宽：\(translationWidth)")
        }
        if retry {
            report.expect(translationWidth > OCRPanelButtonBar.translationPanelMinimumWidth(showsDirectionPopUp: popUp,
                                                                                           showsRetry: false),
                          "多一个「重试」必须更宽：\(translationWidth)")
        }

        // ---- 从右往左的按钮 x 坐标 ----
        let origins = OCRPanelButtonBar.originsFromRight(buttonCount: buttonCount, panelWidth: minimum)
        report.expect(origins.count == max(buttonCount, 0), "按钮数变了：\(origins.count)")
        for index in 1..<max(origins.count, 1) {
            report.expect(origins[index - 1] - origins[index] >= OCRPanelButtonBar.buttonWidth - 1e-9,
                          "相邻按钮重叠或贴在一起：\(origins[index - 1]) / \(origins[index])")
        }
        if buttonCount > 0 {
            report.expect(abs(origins[0] + OCRPanelButtonBar.buttonWidth
                                  - (minimum - OCRPanelButtonBar.margin)) < 1e-9,
                          "最右按钮应贴右边距：\(origins[0])（panelWidth=\(minimum)）")
            let leftmost = origins[origins.count - 1]
            report.expect(leftmost >= OCRPanelButtonBar.margin - 1e-9,
                          "正好最小宽度时最左按钮应贴左边距：\(leftmost)（panelWidth=\(minimum)）")
        }

        // ---- 译文浮窗定位 ----
        let visible = rng.cleanBounds(400, 3000)
        // 主面板与浮窗都必须比可见区域小，否则「夹进屏幕内」的前提不成立
        let mainPanelSize = CGSize(width: CGFloat(rng.double(80...min(Double(visible.width), 900))),
                                   height: CGFloat(rng.double(80...min(Double(visible.height), 900))))
        let mainPanel = CGRect(x: visible.minX + CGFloat(rng.double(0...max(0, Double(visible.width - mainPanelSize.width)))),
                               y: visible.minY + CGFloat(rng.double(0...max(0, Double(visible.height - mainPanelSize.height)))),
                               width: mainPanelSize.width, height: mainPanelSize.height)
        let size = CGSize(width: CGFloat(rng.double(40...min(Double(visible.width), 900))),
                          height: CGFloat(rng.double(40...min(Double(visible.height), 900))))
        let gap = CGFloat(rng.double(0...20))
        let placed = OCRTranslationPanelPlacement.frame(size: size, mainPanelFrame: mainPanel,
                                                        visibleFrame: visible, gap: gap)

        report.expect(isFinite(placed), "译文浮窗非有限：\(placed)（visible=\(visible) main=\(mainPanel)）")
        report.expect(placed.size == size, "译文浮窗尺寸被改了：\(placed.size) vs \(size)")
        report.expect(placed.minX >= visible.minX - 1e-6 && placed.maxX <= visible.maxX + 1e-6
                          && placed.minY >= visible.minY - 1e-6 && placed.maxY <= visible.maxY + 1e-6,
                      "译文浮窗越出可见范围：\(placed)（visible=\(visible) main=\(mainPanel) size=\(size)）")

        // 优先贴右侧；右侧放不下贴左侧；两侧都不行放正下方
        let rightX = mainPanel.maxX + gap
        let leftX = mainPanel.minX - gap - size.width
        let rightFits = rightX + size.width <= visible.maxX
        let leftFits = leftX >= visible.minX
        if rightFits {
            report.expect(abs(placed.minX - rightX) < 1e-6,
                          "右侧放得下应贴右侧：\(placed)（main=\(mainPanel) size=\(size) gap=\(gap)）")
        } else {
            if leftFits {
                report.expect(abs(placed.minX - leftX) < 1e-6,
                              "右侧放不下应贴左侧：\(placed)（main=\(mainPanel) size=\(size) gap=\(gap)）")
            } else {
                // 屏幕够高时才可能真的落在主面板下方；不够高就只要求夹在屏幕内
                if mainPanel.minY - gap - size.height >= visible.minY {
                    report.expect(placed.maxY <= mainPanel.minY + 1e-6,
                                  "两侧都放不下应放在主面板下方：\(placed)（main=\(mainPanel) size=\(size)）")
                }
            }
        }
        // 贴在主面板左 / 右侧时，竖直方向与主面板顶部对齐（除非顶到屏幕上沿）；
        // 两侧都放不下走「正下方」分支时，竖直位置自然不同，不适用这条
        if rightFits || leftFits, mainPanel.maxY - size.height >= visible.minY {
            report.expect(placed.maxY <= mainPanel.maxY + 1e-6,
                          "译文浮窗顶端不该高于主面板：\(placed) / \(mainPanel)")
            report.expect(abs(placed.maxY - mainPanel.maxY) < 1e-6,
                          "译文浮窗应与主面板顶部对齐：\(placed) / main=\(mainPanel) size=\(size) visible=\(visible) gap=\(gap)")
        }
    }

    // MARK: - 长截图预览面板 / 悬浮遮罩几何

    private static let previewPanel = FuzzCase(
        name: "layout.previewPanel",
        summary: "LongCapturePreviewLayout / 遮罩几何：面板夹在屏幕内、预览等比不变形、边框不压选区"
    ) { rng, report in
        let screen = rng.cleanBounds(400, 3000)
        let selectionScreen = CGRect(x: screen.minX + rng.cleanCoordinate(0, 600),
                                     y: screen.minY + rng.cleanCoordinate(0, 600),
                                     width: CGFloat(rng.double(50...max(60, Double(screen.width)))),
                                     height: CGFloat(rng.double(50...max(60, Double(screen.height)))))

        // 面板定位：屏幕放得下时必须整个在屏幕内
        let panel = LongCapturePreviewLayout.panelFrame(selectionScreen: selectionScreen, screen: screen)
        report.expect(isFinite(panel), "预览面板非有限：\(panel)")
        report.expect(panel.size == LongCapturePreviewLayout.panelSize,
                      "预览面板尺寸应固定：\(panel.size) vs \(LongCapturePreviewLayout.panelSize)")
        let edge = LongCapturePreviewLayout.edge
        if screen.width >= LongCapturePreviewLayout.panelSize.width + edge * 2
            && screen.height >= LongCapturePreviewLayout.panelSize.height + edge * 2 {
            report.expect(panel.minX >= screen.minX + edge - 1e-6 && panel.maxX <= screen.maxX - edge + 1e-6
                              && panel.minY >= screen.minY + edge - 1e-6 && panel.maxY <= screen.maxY - edge + 1e-6,
                          "预览面板越出屏幕：\(panel)（screen=\(screen)）")
        }

        // 预览图等比缩放、贴顶 / 贴底分支与画布长宽比一致
        let canvasSize = rng.cleanSize(1, 5000)
        let viewport = rng.cleanBounds(50, 600)
        let draw = LongCapturePreviewLayout.previewDrawRect(canvasSize: canvasSize, viewport: viewport)
        report.expect(isFinite(draw), "预览绘制矩形非有限：\(draw)")
        report.expect(abs(draw.width - viewport.width) < 1e-6, "预览应铺满视口宽度：\(draw) / \(viewport)")
        report.expect(draw.minX == viewport.minX, "预览左边应与视口对齐：\(draw) / \(viewport)")
        let expectedHeight = viewport.width * canvasSize.height / canvasSize.width
        report.expect(abs(draw.height - expectedHeight) < max(1e-6, expectedHeight * 1e-9),
                      "预览高度应按比例缩放：\(draw.height) vs \(expectedHeight)")
        if draw.height <= viewport.height {
            report.expect(abs(draw.maxY - viewport.maxY) < 1e-6, "图比视口矮时应贴顶：\(draw) / \(viewport)")
        } else {
            report.expect(abs(draw.minY - viewport.minY) < 1e-6, "图比视口高时应贴底：\(draw) / \(viewport)")
        }

        // 遮罩几何：压暗镂空与边框都必须严格在选区之外
        let selection = rng.rect()
        guard isFinite(selection) else { return }
        let hole = LongCaptureOverlayGeometry.dimHoleRect(for: selection)
        let border = LongCaptureOverlayGeometry.borderStrokeBounds(for: selection)
        report.expect(hole.minX <= selection.minX - LongCaptureOverlayGeometry.dimHoleInset + 1e-9
                          && hole.maxX >= selection.maxX + LongCaptureOverlayGeometry.dimHoleInset - 1e-9
                          && hole.minY <= selection.minY - LongCaptureOverlayGeometry.dimHoleInset + 1e-9
                          && hole.maxY >= selection.maxY + LongCaptureOverlayGeometry.dimHoleInset - 1e-9,
                      "压暗镂空没有完整包住选区：\(hole) / \(selection)")
        report.expect(border.minX < selection.minX && border.maxX > selection.maxX
                          && border.minY < selection.minY && border.maxY > selection.maxY,
                      "边框没有严格包在选区外侧：\(border) / \(selection)")

        // 面板内部区域：按钮互不重叠且从左到右排好，提示 / 状态 / 警告依次往上
        let rects = LongCapturePreviewLayout.rects(in: CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize))
        let buttons = [rects.finishButton, rects.pinButton, rects.saveButton, rects.cancelButton]
        for button in buttons {
            report.expect(isFinite(button) && button.width > 0 && button.height > 0,
                          "预览面板按钮矩形非法：\(button)")
            report.expect(button.minX >= 0 && button.maxX <= LongCapturePreviewLayout.panelSize.width + 1e-6
                              && button.minY >= 0 && button.maxY <= LongCapturePreviewLayout.panelSize.height + 1e-6,
                          "预览面板按钮越出面板：\(button)")
        }
        for index in 1..<buttons.count {
            report.expect(buttons[index].minX >= buttons[index - 1].maxX - 1e-6,
                          "预览面板按钮重叠：\(buttons[index - 1]) / \(buttons[index])")
        }
        let stacking = [rects.hint, rects.status, rects.warning]
        for index in 1..<stacking.count {
            report.expect(stacking[index].minY >= stacking[index - 1].maxY - 1e-6,
                          "预览面板文字区重叠：\(stacking[index - 1]) / \(stacking[index])")
        }
        report.expect(rects.hint.minY >= buttons[0].maxY - 1e-6, "常驻提示应排在按钮行上方：\(rects.hint)")
    }

    // MARK: - 设置页自动排版

    private static let settingsForm = FuzzCase(
        name: "layout.settingsForm",
        summary: "SettingsFormLayout：行槽位递增不重叠、分区高度 = 各行之和、页面高度收得住"
    ) { rng, report in
        let rowHeights = (0..<rng.int(0...8)).map { _ in CGFloat(rng.double(10...200)) }
        let spacing = CGFloat(rng.double(0...30))
        let slots = SettingsFormLayout.rowSlots(rowHeights: rowHeights, rowSpacing: spacing)
        let sectionHeight = SettingsFormLayout.sectionHeight(rowHeights: rowHeights, rowSpacing: spacing)

        report.expect(slots.count == rowHeights.count, "行槽位数量不对：\(slots.count) vs \(rowHeights.count)")
        report.expect(isFinite(sectionHeight) && sectionHeight > 0, "分区高度非法：\(sectionHeight)")
        for index in slots.indices {
            report.expect(abs(slots[index].height - rowHeights[index]) < 1e-9, "行高被改了：\(slots[index])")
            report.expect(slots[index].top >= SettingsFormLayout.sectionHeaderHeight + SettingsFormLayout.sectionTopPadding - 1e-9,
                          "首行顶边被顶到标题区里：\(slots[index])")
            if index > 0 {
                report.expect(slots[index].top >= slots[index - 1].bottom + spacing - 1e-9,
                              "相邻行重叠或行距不足：\(slots[index - 1]) / \(slots[index])")
            }
        }
        if let last = slots.last {
            report.expect(last.bottom <= sectionHeight - SettingsFormLayout.sectionBottomPadding + 1e-6,
                          "最后一行超出分区高度：\(last) / \(sectionHeight)")
        }

        // 分区 → 页面
        let sectionHeights = (0..<rng.int(0...6)).map { _ in
            CGFloat(rng.double(40...600))
        }
        let gap = CGFloat(rng.double(0...40))
        let sectionSlots = SettingsFormLayout.sectionSlots(sectionHeights: sectionHeights, sectionGap: gap)
        let pageHeight = SettingsFormLayout.pageHeight(sectionHeights: sectionHeights, sectionGap: gap)
        report.expect(sectionSlots.count == sectionHeights.count, "分区槽位数量不对")
        report.expect(isFinite(pageHeight) && pageHeight > 0, "页面高度非法：\(pageHeight)")
        for index in sectionSlots.indices {
            report.expect(sectionSlots[index].top >= SettingsFormLayout.pageTopMargin
                              + SettingsFormLayout.pageHeaderHeight + SettingsFormLayout.pageHeaderGap - 1e-9,
                          "首个分区被顶进页头：\(sectionSlots[index])")
            if index > 0 {
                report.expect(sectionSlots[index].top >= sectionSlots[index - 1].bottom + gap - 1e-9,
                              "相邻分区重叠：\(sectionSlots[index - 1]) / \(sectionSlots[index])")
            }
        }
        if let last = sectionSlots.last {
            report.expect(last.bottom <= pageHeight - SettingsFormLayout.pageBottomMargin + 1e-6,
                          "最后一个分区超出页面高度：\(last) / \(pageHeight)")
        }
    }
}
