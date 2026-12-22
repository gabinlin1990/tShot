import Cocoa

// 视觉统一 + 缩略通知布局单测：ThumbnailNotificationLayout（贴右上角 / 顺序排布不重叠 / 内容分区）、
// PanelStyle（圆角 10 / 底色 white 0.10~0.12 @ 0.94 / 边框 white 0.18 / 淡入 0.10~0.15s）
private var tnFailures = 0
private var tnChecks = 0

private func tnExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    tnChecks += 1
    if !condition {
        tnFailures += 1
        print("  ✗ ThumbnailNotificationTests.swift:\(line)  \(message)")
    }
}

private func tnExpectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    tnExpect(actual == expected, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

private func tnExpectClose(_ actual: CGFloat, _ expected: CGFloat, _ message: String, line: Int = #line) {
    tnExpect(abs(actual - expected) < 0.0001, "\(message) 期望 \(expected)，实际 \(actual)", line: line)
}

func runThumbnailNotificationTests() -> Int {
    tnFailures = 0
    tnChecks = 0

    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = ThumbnailNotificationLayout.size

    // ============================================================
    // MARK: - 1) 容量（放得下几条）
    // ============================================================

    tnExpectEqual(ThumbnailNotificationLayout.capacity(visibleFrame: visible),
                  ThumbnailNotificationLayout.maxVisible, "1440×900 屏能放满 maxVisible 条")
    tnExpectEqual(ThumbnailNotificationLayout.capacity(
        visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 60)), 0, "屏太矮（放不下一条）→ 容量 0")
    tnExpectEqual(ThumbnailNotificationLayout.capacity(visibleFrame: .zero), 0, "空可见区域 → 容量 0")
    tnExpect(ThumbnailNotificationLayout.capacity(
        visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 200)) >= 1, "中等屏幕至少放 1 条")

    // ============================================================
    // MARK: - 2) 单条位置：贴右上角（可见区域内）
    // ============================================================

    let first = ThumbnailNotificationLayout.frame(index: 0, visibleFrame: visible)
    tnExpectEqual(first.size, size, "尺寸 = 通知尺寸")
    tnExpectClose(first.maxY, visible.maxY - ThumbnailNotificationLayout.margin, "第一张贴可见区域顶部内边距处")
    tnExpectClose(first.maxX, visible.maxX - ThumbnailNotificationLayout.margin, "贴右边内边距")

    // ============================================================
    // MARK: - 3) 多条：顺序向下排、互不重叠、都在可见区域内
    // ============================================================

    let frames = ThumbnailNotificationLayout.frames(count: 3, visibleFrame: visible)
    tnExpectEqual(frames.count, 3, "3 条 → 3 个 frame")
    for (index, frame) in frames.enumerated() {
        tnExpect(visible.contains(frame), "第 \(index) 条完整落在可见区域内")
        tnExpectClose(frame.minX, first.minX, "第 \(index) 条与第一张左对齐（同一竖列）")
    }
    for index in 1..<frames.count {
        let previous = frames[index - 1]
        let current = frames[index]
        tnExpectClose(previous.minY - current.maxY, ThumbnailNotificationLayout.gap,
                      "第 \(index) 条与上一条间距 = gap")
        tnExpect(!previous.intersects(current), "第 \(index) 条与上一条不重叠")
        tnExpect(current.maxY < previous.maxY, "越往后越靠下")
    }
    // 两两都不重叠
    for i in 0..<frames.count {
        for j in (i + 1)..<frames.count {
            tnExpect(!frames[i].intersects(frames[j]), "第 \(i) 与第 \(j) 条不重叠")
        }
    }

    // 超过容量：只给放得下的数量（不越出屏幕）
    let many = ThumbnailNotificationLayout.frames(count: 99, visibleFrame: visible)
    tnExpectEqual(many.count, ThumbnailNotificationLayout.maxVisible, "99 条 → 最多 maxVisible 条")
    tnExpect(many.allSatisfy { visible.contains($0) }, "截断后每条都在可见区域内")

    // 0 条 / 负数 → 空
    tnExpectEqual(ThumbnailNotificationLayout.frames(count: 0, visibleFrame: visible).count, 0, "0 条 → 空")
    tnExpectEqual(ThumbnailNotificationLayout.frames(count: -3, visibleFrame: visible).count, 0, "负数 → 空")

    // index 越界 → 夹到「放得下」的最后一个位置（不会掉出屏幕）
    let lastIndex = ThumbnailNotificationLayout.capacity(visibleFrame: visible) - 1
    let clamped = ThumbnailNotificationLayout.frame(index: 99, visibleFrame: visible)
    let lastFrame = ThumbnailNotificationLayout.frame(index: lastIndex, visibleFrame: visible)
    tnExpectEqual(clamped, lastFrame, "index 越界 → 夹到最后一个放得下的位置")
    tnExpectEqual(ThumbnailNotificationLayout.frame(index: -5, visibleFrame: visible), first, "负 index → 夹到第一张")

    // 小屏（只放得下 1 条）时，第 2 条也不会掉出屏幕
    let smallVisible = CGRect(x: 100, y: 50, width: 600, height: 110)
    let smallFrame = ThumbnailNotificationLayout.frame(index: 1, visibleFrame: smallVisible)
    tnExpect(smallVisible.contains(smallFrame), "小屏上第 2 条仍夹在可见区域内")

    // ============================================================
    // MARK: - 4) 内容分区（缩略图 / 标题 / 细节）
    // ============================================================

    let bounds = CGRect(origin: .zero, size: size)
    let thumb = ThumbnailNotificationLayout.thumbnailRect(in: bounds)
    let text = ThumbnailNotificationLayout.textRect(in: bounds)
    let title = ThumbnailNotificationLayout.titleRect(in: bounds)
    let detail = ThumbnailNotificationLayout.detailRect(in: bounds)

    tnExpect(bounds.contains(thumb), "缩略图在面板内")
    tnExpect(bounds.contains(text), "文字区在面板内")
    tnExpect(thumb.width > 0 && thumb.height > 0, "缩略图有尺寸")
    tnExpect(!thumb.intersects(text), "缩略图与文字区不重叠（缩略图在左）")
    tnExpectClose(thumb.minY + thumb.height / 2, bounds.midY, "缩略图垂直居中")
    tnExpect(bounds.contains(title) && bounds.contains(detail), "标题 / 细节都在面板内")
    tnExpect(!title.intersects(detail), "标题与细节不重叠")
    tnExpect(title.maxY > detail.maxY, "标题在细节上方")
    tnExpectClose(text.maxX - title.maxX, 0, "标题贴文字区左侧")
    tnExpectClose(title.width, text.width, "标题占满文字区宽度")
    tnExpectClose(detail.width, text.width, "细节占满文字区宽度")
    tnExpect(title.height > 0 && detail.height > 0, "标题 / 细节都有高度")

    // 面板很小的极端情况：宽度为 0 的退化输入不产生负尺寸
    let tiny = ThumbnailNotificationLayout.textRect(in: CGRect(x: 0, y: 0, width: 20, height: 20))
    tnExpect(tiny.width >= 0 && tiny.height >= 0, "极窄面板 → 不产生负尺寸")

    // ============================================================
    // MARK: - 5) PanelStyle：统一圆角 / 底色 / 边框 / 淡入时长
    // ============================================================

    tnExpectClose(PanelStyle.cornerRadius, 10, "统一圆角 10")
    tnExpectClose(PanelStyle.borderWidth, 1, "统一边框 1pt")

    let fill = PanelStyle.fillColor.usingColorSpace(.genericGray) ?? PanelStyle.fillColor
    tnExpectClose(fill.alphaComponent, 0.94, "面板底色透明度 0.94")
    tnExpect(fill.whiteComponent >= 0.10 - 0.0001 && fill.whiteComponent <= 0.12 + 0.0001,
             "面板底色 white 在 0.10~0.12（实际 \(fill.whiteComponent)）")

    let border = PanelStyle.borderColor.usingColorSpace(.genericGray) ?? PanelStyle.borderColor
    tnExpectClose(border.alphaComponent, 0.18, "边框 white 0.18")
    tnExpectClose(border.whiteComponent, 1, "边框是白色系")

    tnExpect(PanelStyle.fadeInDuration >= 0.10 && PanelStyle.fadeInDuration <= 0.15,
             "淡入时长 0.10~0.15s（实际 \(PanelStyle.fadeInDuration)）")
    tnExpectClose(PanelStyle.effectiveDuration(0.12, reduceMotion: true), 0,
                  "减弱动态效果开启 → 淡入淡出时长压成 0（跳过动画）")
    tnExpectClose(PanelStyle.effectiveDuration(0.12, reduceMotion: false), 0.12,
                  "未开启减弱动态效果 → 保留原淡入淡出时长")
    tnExpectClose(PanelStyle.effectiveDuration(0, reduceMotion: false), 0,
                  "传入 0 时长仍为 0")
    tnExpect(PanelStyle.buttonHoverFillColor.alphaComponent > PanelStyle.buttonFillColor.alphaComponent,
             "悬停底色比常态更亮")

    // 面板路径：0.5pt 内缩（1pt 边框不会画出界）
    let path = PanelStyle.panelPath(in: bounds)
    tnExpectClose(path.bounds.minX, 0.5, "面板路径左内缩 0.5")
    tnExpectClose(path.bounds.minY, 0.5, "面板路径下内缩 0.5")
    tnExpectClose(path.bounds.width, size.width - 1, "面板路径宽度 = 面板宽 - 1")
    tnExpectClose(path.bounds.height, size.height - 1, "面板路径高度 = 面板高 - 1")
    // 自定义圆角（贴图外描边用 +1）
    let outer = PanelStyle.panelPath(in: bounds, cornerRadius: PanelStyle.cornerRadius + 1)
    tnExpectEqual(outer.bounds, path.bounds, "圆角不同不影响内缩")

    if tnFailures == 0 {
        print("✅ 缩略通知布局与面板样式 \(tnChecks) 项断言全部通过")
    } else {
        print("❌ 缩略通知布局与面板样式 \(tnFailures)/\(tnChecks) 项断言失败")
    }
    return tnFailures
}
