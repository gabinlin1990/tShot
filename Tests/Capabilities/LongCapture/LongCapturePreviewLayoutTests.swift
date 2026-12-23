import CoreGraphics

// 长截图预览面板布局单测：面板位置、预览图绘制矩形、面板内部区域
private var previewLayoutFailures = 0
private var previewLayoutChecks = 0

private func plExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    previewLayoutChecks += 1
    if !condition {
        previewLayoutFailures += 1
        print("  ✗ LongCapturePreviewLayoutTests.swift:\(line)  \(message)")
    }
}

private func plExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String, line: Int = #line) {
    plExpect(abs(actual - expected) < 0.001, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func plExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    plExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runLongCapturePreviewLayoutTests() -> Int {
    previewLayoutFailures = 0
    previewLayoutChecks = 0

    // ============================================================
    // MARK: - 面板位置：优先左侧
    // ============================================================

    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let selection = CGRect(x: 400, y: 200, width: 500, height: 300)
    let left = LongCapturePreviewLayout.panelFrame(selectionScreen: selection, screen: screen)
    plExpectClose(left.width, 264, "面板宽 264（放得下四个按钮）")
    plExpectClose(left.height, 426, "面板高 426（多一行自动滚动开关）")
    plExpectClose(left.maxX, 400 - 12, "面板右边距选区 12（放左侧）")
    plExpectClose(left.minX, 124, "面板左边 x = 400 - 12 - 264")
    plExpectClose(left.midY, selection.midY, "垂直居中对齐选区")

    // ============================================================
    // MARK: - 左边放不下 → 放右侧
    // ============================================================

    let nearLeft = CGRect(x: 100, y: 200, width: 300, height: 300)
    let right = LongCapturePreviewLayout.panelFrame(selectionScreen: nearLeft, screen: screen)
    plExpectClose(right.minX, 100 + 300 + 12, "左边放不下 → 贴选区右侧（间隔 12）")

    // ============================================================
    // MARK: - 两侧都放不下 → 夹进屏幕；垂直方向也夹紧
    // ============================================================

    let huge = CGRect(x: 100, y: 200, width: 1300, height: 300)
    let clamped = LongCapturePreviewLayout.panelFrame(selectionScreen: huge, screen: screen)
    plExpect(clamped.minX >= 10, "夹紧后不出左边界")
    plExpect(clamped.maxX <= 1440 - 10 + 0.001, "夹紧后不出右边界")
    plExpectClose(clamped.maxX, 1440 - 10, "右侧放不下 → 夹到屏幕右边距 10")

    let topSelection = CGRect(x: 600, y: 850, width: 300, height: 40)
    let topPanel = LongCapturePreviewLayout.panelFrame(selectionScreen: topSelection, screen: screen)
    plExpectClose(topPanel.maxY, 900 - 10, "选区贴顶 → 面板夹到屏幕上方距 10")
    plExpect(topPanel.minY >= 10, "面板不出下边界")

    let bottomSelection = CGRect(x: 600, y: 0, width: 300, height: 30)
    let bottomPanel = LongCapturePreviewLayout.panelFrame(selectionScreen: bottomSelection, screen: screen)
    plExpectClose(bottomPanel.minY, 10, "选区贴底 → 面板夹到屏幕下方距 10")

    // 第二块屏（屏幕原点不是 0,0）也按屏幕局部算
    let secondScreen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
    let secondSelection = CGRect(x: 2000, y: 300, width: 600, height: 400)
    let secondPanel = LongCapturePreviewLayout.panelFrame(selectionScreen: secondSelection, screen: secondScreen)
    plExpect(secondPanel.minX >= 1440 + 10, "第二块屏：面板仍在这块屏内")
    plExpect(secondPanel.maxX <= 1440 + 1920 - 10 + 0.001, "第二块屏：不越过右边界")

    // ============================================================
    // MARK: - 预览图绘制矩形（视图坐标，左下原点）
    // ============================================================

    let viewport = CGRect(x: 12, y: 92, width: 216, height: 240)

    // 矮图：宽度铺满、等比缩放、贴顶
    let short = LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 216, height: 100), viewport: viewport)
    plExpectClose(short.minX, viewport.minX, "宽度贴视口左")
    plExpectClose(short.width, viewport.width, "宽度铺满视口")
    plExpectClose(short.height, 100, "1:1 时高度 = 原高")
    plExpectClose(short.maxY, viewport.maxY, "图比视口矮 → 贴顶")

    // 长图：贴底（露出最新拼上的部分）
    let tall = LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 216, height: 1000), viewport: viewport)
    plExpectClose(tall.minY, viewport.minY, "图比视口高 → 贴底")
    plExpectClose(tall.height, 1000, "等比不压缩，超出部分由视口裁剪")

    // 宽度缩放：原图宽 432（视口 216）→ 缩一半
    let half = LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 432, height: 200), viewport: viewport)
    plExpectClose(half.width, 216, "宽度按比例缩放到视口宽")
    plExpectClose(half.height, 100, "高度同比例缩放（200 × 0.5）")
    plExpectClose(half.maxY, viewport.maxY, "缩放后比视口矮 → 贴顶")

    // 刚好一样高 → 贴顶（<= 视口高）
    let exact = LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 216, height: 240), viewport: viewport)
    plExpectClose(exact.minY, viewport.minY, "刚好等高时占满视口")
    plExpectClose(exact.maxY, viewport.maxY, "刚好等高时上下都贴")

    // 非法输入 → 零矩形
    plExpectEqual(LongCapturePreviewLayout.previewDrawRect(canvasSize: .zero, viewport: viewport), .zero, "空画布 → 零矩形")
    plExpectEqual(LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 10, height: 10), viewport: .zero), .zero, "空视口 → 零矩形")
    plExpectEqual(LongCapturePreviewLayout.previewDrawRect(canvasSize: CGSize(width: 0, height: 100), viewport: viewport), .zero, "宽 0 → 零矩形")

    // ============================================================
    // MARK: - 面板内部区域（264 × 426）
    // ============================================================

    let panelBounds = CGRect(origin: .zero, size: LongCapturePreviewLayout.panelSize)
    let rects = LongCapturePreviewLayout.rects(in: panelBounds)

    for (name, rect) in [("标题", rects.title), ("方向", rects.direction), ("预览", rects.preview),
                         ("状态", rects.status), ("警告", rects.warning),
                         ("自动滚动", rects.autoScrollButton),
                         ("完成", rects.finishButton), ("贴图", rects.pinButton),
                         ("保存", rects.saveButton), ("取消", rects.cancelButton)] {
        plExpect(panelBounds.contains(rect), "\(name) 区域在面板内")
        plExpect(rect.width > 0 && rect.height > 0, "\(name) 区域尺寸有效")
    }

    // 从上到下：标题 > 方向 > 预览 > 警告 > 状态 > 自动滚动 > 按钮行
    plExpect(rects.title.minY > rects.direction.maxY, "标题在方向上面")
    plExpect(rects.direction.minY > rects.preview.maxY, "方向在预览上面")
    plExpect(rects.preview.minY > rects.warning.maxY, "预览在警告上面")
    plExpect(rects.warning.minY > rects.status.maxY, "警告在状态上面")
    plExpect(rects.status.minY > rects.autoScrollButton.maxY, "状态在自动滚动开关上面")
    plExpect(rects.autoScrollButton.minY > rects.finishButton.maxY, "自动滚动开关在按钮行上面")

    // 自动滚动开关：按钮行上方整行，和其它按钮风格一致（同高、同内边距、不重叠）
    plExpectClose(rects.autoScrollButton.height, 28, "自动滚动开关和按钮同高 28")
    plExpectClose(rects.autoScrollButton.minX, 12, "自动滚动开关贴左内边距 12")
    plExpectClose(rects.autoScrollButton.maxX, panelBounds.maxX - 12, "自动滚动开关贴右内边距 12")
    plExpectClose(rects.autoScrollButton.width, 240, "自动滚动开关占满面板内容宽")
    plExpect(!rects.autoScrollButton.intersects(rects.finishButton), "自动滚动开关不压住完成按钮")
    plExpect(!rects.autoScrollButton.intersects(rects.preview), "自动滚动开关不压住预览视口")
    plExpect(!rects.autoScrollButton.intersects(rects.status), "自动滚动开关不压住状态行")
    plExpect(!rects.autoScrollButton.intersects(rects.warning), "自动滚动开关不压住警告行")
    // 「停止滚动」四个字在 12pt 下约 48 点，整行 240 点绰绰有余
    plExpect(rects.autoScrollButton.width >= 120, "自动滚动开关够宽（放得下「停止滚动」）")

    // 按钮同一行、从左到右：完成 → 贴图 → 保存 → 取消，间距 6
    plExpectEqual(rects.finishButton.midY, rects.cancelButton.midY, "四个按钮同一行")
    plExpectEqual(rects.pinButton.midY, rects.finishButton.midY, "贴图按钮和完成同高")
    plExpectClose(rects.pinButton.minX, rects.finishButton.maxX + 6, "贴图紧挨完成（间隔 6）")
    plExpectClose(rects.saveButton.minX, rects.pinButton.maxX + 6, "保存紧挨贴图（间隔 6）")
    plExpectClose(rects.cancelButton.minX, rects.saveButton.maxX + 6, "取消紧挨保存（间隔 6）")
    plExpectClose(rects.pinButton.width, 48, "贴图按钮宽 48")
    plExpectClose(rects.saveButton.width, 60, "保存按钮宽 60")
    plExpectClose(rects.cancelButton.width, 52, "取消按钮宽 52")
    plExpectClose(rects.cancelButton.maxX, panelBounds.maxX - 12, "取消贴右内边距 12")
    plExpectClose(rects.finishButton.minX, 12, "完成贴左内边距 12")
    plExpect(rects.finishButton.width >= 60, "完成按钮够宽（至少 60）")

    // 预览视口占主要高度
    plExpectClose(rects.preview.width, 240, "预览视口宽 = 面板宽 - 2×12")
    plExpectClose(rects.preview.height, 240, "预览视口高 240")

    // ============================================================
    // MARK: - 悬浮遮罩几何：边框 / 压暗都在选区外，不侵入采样画面
    // ============================================================

    let overlaySelection = CGRect(x: 400, y: 200, width: 500, height: 300)
    let borderPath = LongCaptureOverlayGeometry.borderPathRect(for: overlaySelection)
    plExpectClose(borderPath.minX, overlaySelection.minX - 2, "边框路径中心线左扩 2")
    plExpectClose(borderPath.maxX, overlaySelection.maxX + 2, "边框路径中心线右扩 2")
    plExpectClose(borderPath.minY, overlaySelection.minY - 2, "边框路径中心线下扩 2")
    plExpectClose(borderPath.maxY, overlaySelection.maxY + 2, "边框路径中心线上扩 2")

    let strokeBounds = LongCaptureOverlayGeometry.borderStrokeBounds(for: overlaySelection)
    plExpectClose(strokeBounds.minX, overlaySelection.minX - 3, "描边外沿左扩 3（线宽 2 的一半 + 中心线 2）")
    plExpectClose(strokeBounds.maxX, overlaySelection.maxX + 3, "描边外沿右扩 3")
    plExpectClose(strokeBounds.minY, overlaySelection.minY - 3, "描边外沿下扩 3")
    plExpectClose(strokeBounds.maxY, overlaySelection.maxY + 3, "描边外沿上扩 3")

    let strokeInner = strokeBounds.insetBy(dx: LongCaptureOverlayGeometry.borderLineWidth,
                                           dy: LongCaptureOverlayGeometry.borderLineWidth)
    plExpect(strokeInner.minX < overlaySelection.minX, "描边内沿在选区左外（不盖住选区像素）")
    plExpect(strokeInner.maxX > overlaySelection.maxX, "描边内沿在选区右外")
    plExpect(strokeInner.minY < overlaySelection.minY, "描边内沿在选区下外")
    plExpect(strokeInner.maxY > overlaySelection.maxY, "描边内沿在选区上外")
    plExpectClose((overlaySelection.minX - strokeInner.minX) * 2, 2, "2x 屏上边框内沿距选区边界 2 px")

    let dimHole = LongCaptureOverlayGeometry.dimHoleRect(for: overlaySelection)
    plExpectEqual(dimHole, strokeInner, "压暗镂空与描边内沿对齐（无缝衔接且不压暗选区）")
    plExpect(dimHole.minX < overlaySelection.minX && dimHole.maxX > overlaySelection.maxX
             && dimHole.minY < overlaySelection.minY && dimHole.maxY > overlaySelection.maxY,
             "压暗镂空完整包住选区（抗锯齿不会渗入选区内部）")

    // 分数坐标选区：外扩后仍然严格包住选区
    let fractional = CGRect(x: 100.5, y: 200.25, width: 300.5, height: 200.5)
    let fractionalHole = LongCaptureOverlayGeometry.dimHoleRect(for: fractional)
    plExpect(fractionalHole.minX < fractional.minX && fractionalHole.maxX > fractional.maxX
             && fractionalHole.minY < fractional.minY && fractionalHole.maxY > fractional.maxY,
             "分数坐标选区：镂空仍严格包住选区")

    // ============================================================
    // MARK: - 自家窗口排除策略（显式窗口号 / PID 列表 / Bundle ID 并集）
    // ============================================================

    let exclusion = OwnWindowExclusion(
        explicitWindowIDs: [101, 102],
        listedWindowIDs: [201],
        ownBundleID: "io.github.gabinlin1990.tshot"
    )
    plExpect(exclusion.excludes(windowID: 101, bundleID: nil),
             "显式窗口号排除（.screenSaver 无边框透明窗即使 owningApplication 为 nil 也排除）")
    plExpect(exclusion.excludes(windowID: 102, bundleID: "com.other.app"),
             "显式窗口号优先于 bundleID 判断")
    plExpect(exclusion.excludes(windowID: 201, bundleID: nil),
             "CGWindowList 按 PID 列出的窗口号排除")
    plExpect(exclusion.excludes(windowID: 301, bundleID: "io.github.gabinlin1990.tshot"),
             "bundleID 兜底排除")
    plExpect(!exclusion.excludes(windowID: 301, bundleID: "com.other.app"),
             "其它 App 窗口不误排除")
    plExpect(!exclusion.excludes(windowID: 999, bundleID: nil),
             "无 bundle 的其它窗口不误排除")
    let emptyExclusion = OwnWindowExclusion(explicitWindowIDs: [], listedWindowIDs: [], ownBundleID: nil)
    plExpect(!emptyExclusion.excludes(windowID: 1, bundleID: nil),
             "空排除配置不误排除")
    plExpect(!emptyExclusion.excludes(windowID: 1, bundleID: "com.other.app"),
             "空排除配置不误排除其它 App")

    // ============================================================
    // MARK: - 结果
    // ============================================================

    if previewLayoutFailures == 0 {
        print("✅ 长截图预览布局 \(previewLayoutChecks) 项断言全部通过")
    } else {
        print("❌ 长截图预览布局 \(previewLayoutFailures)/\(previewLayoutChecks) 项断言失败")
    }
    return previewLayoutFailures
}
