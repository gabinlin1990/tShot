import Cocoa

private let tb = TestBed("ThumbnailNotificationTests.swift")

// 视觉统一 + 缩略通知布局单测：ThumbnailNotificationLayout（贴右上角 / 顺序排布不重叠 / 内容分区）、
// PanelStyle（圆角 10 / 底色冷灰蓝 #171C24 @ 0.94 / 边框冷白蓝 0.20 / 淡入 0.10~0.15s）

func runThumbnailNotificationTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = ThumbnailNotificationLayout.size

    // ============================================================
    // MARK: - 1) 容量（放得下几条）
    // ============================================================

    tb.expectEqual(ThumbnailNotificationLayout.capacity(visibleFrame: visible),
                  ThumbnailNotificationLayout.maxVisible, "1440×900 屏能放满 maxVisible 条")
    tb.expectEqual(ThumbnailNotificationLayout.capacity(
        visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 60)), 0, "屏太矮（放不下一条）→ 容量 0")
    tb.expectEqual(ThumbnailNotificationLayout.capacity(visibleFrame: .zero), 0, "空可见区域 → 容量 0")
    tb.expect(ThumbnailNotificationLayout.capacity(
        visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 200)) >= 1, "中等屏幕至少放 1 条")

    // ============================================================
    // MARK: - 2) 单条位置：贴右上角（可见区域内）
    // ============================================================

    let first = ThumbnailNotificationLayout.frame(index: 0, visibleFrame: visible)
    tb.expectEqual(first.size, size, "尺寸 = 通知尺寸")
    tb.expectClose(first.maxY, visible.maxY - ThumbnailNotificationLayout.margin, "第一张贴可见区域顶部内边距处")
    tb.expectClose(first.maxX, visible.maxX - ThumbnailNotificationLayout.margin, "贴右边内边距")

    // ============================================================
    // MARK: - 3) 多条：顺序向下排、互不重叠、都在可见区域内
    // ============================================================

    let frames = ThumbnailNotificationLayout.frames(count: 3, visibleFrame: visible)
    tb.expectEqual(frames.count, 3, "3 条 → 3 个 frame")
    for (index, frame) in frames.enumerated() {
        tb.expect(visible.contains(frame), "第 \(index) 条完整落在可见区域内")
        tb.expectClose(frame.minX, first.minX, "第 \(index) 条与第一张左对齐（同一竖列）")
    }
    for index in 1..<frames.count {
        let previous = frames[index - 1]
        let current = frames[index]
        tb.expectClose(previous.minY - current.maxY, ThumbnailNotificationLayout.gap,
                      "第 \(index) 条与上一条间距 = gap")
        tb.expect(!previous.intersects(current), "第 \(index) 条与上一条不重叠")
        tb.expect(current.maxY < previous.maxY, "越往后越靠下")
    }
    // 两两都不重叠
    for i in 0..<frames.count {
        for j in (i + 1)..<frames.count {
            tb.expect(!frames[i].intersects(frames[j]), "第 \(i) 与第 \(j) 条不重叠")
        }
    }

    // 超过容量：只给放得下的数量（不越出屏幕）
    let many = ThumbnailNotificationLayout.frames(count: 99, visibleFrame: visible)
    tb.expectEqual(many.count, ThumbnailNotificationLayout.maxVisible, "99 条 → 最多 maxVisible 条")
    tb.expect(many.allSatisfy { visible.contains($0) }, "截断后每条都在可见区域内")

    // 0 条 / 负数 → 空
    tb.expectEqual(ThumbnailNotificationLayout.frames(count: 0, visibleFrame: visible).count, 0, "0 条 → 空")
    tb.expectEqual(ThumbnailNotificationLayout.frames(count: -3, visibleFrame: visible).count, 0, "负数 → 空")

    // index 越界 → 夹到「放得下」的最后一个位置（不会掉出屏幕）
    let lastIndex = ThumbnailNotificationLayout.capacity(visibleFrame: visible) - 1
    let clamped = ThumbnailNotificationLayout.frame(index: 99, visibleFrame: visible)
    let lastFrame = ThumbnailNotificationLayout.frame(index: lastIndex, visibleFrame: visible)
    tb.expectEqual(clamped, lastFrame, "index 越界 → 夹到最后一个放得下的位置")
    tb.expectEqual(ThumbnailNotificationLayout.frame(index: -5, visibleFrame: visible), first, "负 index → 夹到第一张")

    // 小屏（只放得下 1 条）时，第 2 条也不会掉出屏幕
    let smallVisible = CGRect(x: 100, y: 50, width: 600, height: 110)
    let smallFrame = ThumbnailNotificationLayout.frame(index: 1, visibleFrame: smallVisible)
    tb.expect(smallVisible.contains(smallFrame), "小屏上第 2 条仍夹在可见区域内")

    // ============================================================
    // MARK: - 4) 内容分区（缩略图 / 标题 / 细节）
    // ============================================================

    let bounds = CGRect(origin: .zero, size: size)
    let thumb = ThumbnailNotificationLayout.thumbnailRect(in: bounds)
    let text = ThumbnailNotificationLayout.textRect(in: bounds)
    let title = ThumbnailNotificationLayout.titleRect(in: bounds)
    let detail = ThumbnailNotificationLayout.detailRect(in: bounds)

    tb.expect(bounds.contains(thumb), "缩略图在面板内")
    tb.expect(bounds.contains(text), "文字区在面板内")
    tb.expect(thumb.width > 0 && thumb.height > 0, "缩略图有尺寸")
    tb.expect(!thumb.intersects(text), "缩略图与文字区不重叠（缩略图在左）")
    tb.expectClose(thumb.minY + thumb.height / 2, bounds.midY, "缩略图垂直居中")
    tb.expect(bounds.contains(title) && bounds.contains(detail), "标题 / 细节都在面板内")
    tb.expect(!title.intersects(detail), "标题与细节不重叠")
    tb.expect(title.maxY > detail.maxY, "标题在细节上方")
    tb.expectClose(text.maxX - title.maxX, 0, "标题贴文字区左侧")
    tb.expectClose(title.width, text.width, "标题占满文字区宽度")
    tb.expectClose(detail.width, text.width, "细节占满文字区宽度")
    tb.expect(title.height > 0 && detail.height > 0, "标题 / 细节都有高度")

    // 面板很小的极端情况：宽度为 0 的退化输入不产生负尺寸
    let tiny = ThumbnailNotificationLayout.textRect(in: CGRect(x: 0, y: 0, width: 20, height: 20))
    tb.expect(tiny.width >= 0 && tiny.height >= 0, "极窄面板 → 不产生负尺寸")

    // 「编辑」按钮布局：文字区右下角、不压缩略图 / 标题；显示时细节文案区让出按钮宽度
    let editButton = ThumbnailNotificationLayout.editButtonRect(in: bounds)
    let detailReserved = ThumbnailNotificationLayout.detailTextRect(in: bounds, reservesEditButton: true)
    let detailFull = ThumbnailNotificationLayout.detailTextRect(in: bounds, reservesEditButton: false)
    tb.expect(text.contains(editButton), "编辑按钮在文字区内")
    tb.expect(detail.contains(editButton), "编辑按钮落在细节行区域")
    tb.expect(!editButton.intersects(thumb), "编辑按钮不与缩略图重叠")
    tb.expect(!editButton.intersects(title), "编辑按钮不与标题重叠")
    tb.expectEqual(detailFull, detail, "不显示编辑按钮时细节区不变")
    tb.expect(!detailReserved.intersects(editButton), "显示编辑按钮时细节文案区不与按钮重叠")
    tb.expectClose(editButton.minX - detailReserved.maxX, ThumbnailNotificationLayout.editButtonGap,
                   "细节文案区与编辑按钮间距 = gap")
    tb.expect(detailReserved.width > 0, "细节文案区仍保留可读宽度")
    let narrow = CGRect(x: 0, y: 0, width: 90, height: 40)
    let narrowButton = ThumbnailNotificationLayout.editButtonRect(in: narrow)
    tb.expect(narrowButton.width >= 0 && narrowButton.height >= 0, "极窄通知的编辑按钮不出现负尺寸")

    // ============================================================
    // MARK: - 5) PanelStyle：统一圆角 / 底色 / 边框 / 淡入时长
    // ============================================================

    tb.expectClose(PanelStyle.cornerRadius, 10, "统一圆角 10")
    tb.expectClose(PanelStyle.borderWidth, 1, "统一边框 1pt")

    let fill = PanelStyle.fillColor.usingColorSpace(.sRGB) ?? PanelStyle.fillColor
    tb.expectClose(fill.alphaComponent, 0.94, "面板底色透明度 0.94")
    tb.expectClose(fill.redComponent, 0x17 / 255.0, "面板底色偏冷 #171C24 R", tolerance: 0.002)
    tb.expectClose(fill.greenComponent, 0x1C / 255.0, "面板底色偏冷 #171C24 G", tolerance: 0.002)
    tb.expectClose(fill.blueComponent, 0x24 / 255.0, "面板底色偏冷 #171C24 B", tolerance: 0.002)
    tb.expect(fill.blueComponent > fill.redComponent, "面板底色是冷调（蓝 > 红）")

    let border = PanelStyle.borderColor.usingColorSpace(.sRGB) ?? PanelStyle.borderColor
    tb.expectClose(border.alphaComponent, 0.20, "边框 alpha 0.20")
    tb.expect(border.blueComponent >= border.redComponent, "边框是冷白色系")

    tb.expect(PanelStyle.fadeInDuration >= 0.10 && PanelStyle.fadeInDuration <= 0.15,
             "淡入时长 0.10~0.15s（实际 \(PanelStyle.fadeInDuration)）")
    tb.expectClose(PanelStyle.effectiveDuration(0.12, reduceMotion: true), 0,
                  "减弱动态效果开启 → 淡入淡出时长压成 0（跳过动画）")
    tb.expectClose(PanelStyle.effectiveDuration(0.12, reduceMotion: false), 0.12,
                  "未开启减弱动态效果 → 保留原淡入淡出时长")
    tb.expectClose(PanelStyle.effectiveDuration(0, reduceMotion: false), 0,
                  "传入 0 时长仍为 0")
    tb.expect(PanelStyle.buttonHoverFillColor.alphaComponent > PanelStyle.buttonFillColor.alphaComponent,
             "悬停底色比常态更亮")

    // 面板路径：0.5pt 内缩（1pt 边框不会画出界）
    let path = PanelStyle.panelPath(in: bounds)
    tb.expectClose(path.bounds.minX, 0.5, "面板路径左内缩 0.5")
    tb.expectClose(path.bounds.minY, 0.5, "面板路径下内缩 0.5")
    tb.expectClose(path.bounds.width, size.width - 1, "面板路径宽度 = 面板宽 - 1")
    tb.expectClose(path.bounds.height, size.height - 1, "面板路径高度 = 面板高 - 1")
    // 自定义圆角（贴图外描边用 +1）
    let outer = PanelStyle.panelPath(in: bounds, cornerRadius: PanelStyle.cornerRadius + 1)
    tb.expectEqual(outer.bounds, path.bounds, "圆角不同不影响内缩")

    // ============================================================
    // MARK: - 6) dismiss 收尾状态机（淡出回调 / 超时兜底只收尾一次）
    // ============================================================

    var state = ThumbnailDismissState()
    tb.expectEqual(state.phase, .presented, "初始 phase = presented")
    tb.expect(!state.isDismissing, "初始未开始 dismiss")
    tb.expect(state.beginDismiss(), "第一次 dismiss → 启动淡出")
    tb.expectEqual(state.phase, .dismissing, "dismiss 后 phase = dismissing")
    tb.expect(state.isDismissing, "dismiss 后标记为正在收起")
    tb.expect(!state.beginDismiss(), "重复 dismiss → 不再启动（幂等）")

    // 正常路径：淡出回调先到，收尾一次；随后兜底定时器再跑也被忽略
    tb.expect(state.complete(), "淡出回调 → 第一次收尾生效")
    tb.expect(state.isFinished, "收尾后 phase = finished")
    tb.expect(!state.complete(), "兜底定时器后到 → 不重复收尾")
    tb.expect(!state.beginDismiss(), "已收尾后 dismiss 调用被忽略")

    // 兜底路径（锁屏下动画回调不执行）：兜底先收尾；迟到的动画回调不能再收尾一次
    var stalled = ThumbnailDismissState()
    tb.expect(stalled.beginDismiss(), "开始 dismiss")
    tb.expect(stalled.complete(), "兜底超时强制收尾")
    tb.expect(!stalled.complete(), "迟到的动画回调不再收尾")

    // 窗口本来就不可见：直接收尾；之后重复收尾被忽略
    var invisible = ThumbnailDismissState()
    tb.expect(invisible.beginDismiss(), "不可见窗口开始 dismiss")
    tb.expect(invisible.complete(), "不可见窗口直接收尾")
    tb.expect(!invisible.complete(), "重复收尾被忽略")

    // 兜底延时：留足余量（0.3~0.5s），且大于正常淡出时长（不会抢在淡出动画前收窗）
    tb.expect(ThumbnailDismissState.fallbackDelay >= 0.3 && ThumbnailDismissState.fallbackDelay <= 0.5,
              "兜底延时 0.3~0.5s（实际 \(ThumbnailDismissState.fallbackDelay)）")
    tb.expect(ThumbnailDismissState.fallbackDelay > PanelStyle.fadeInDuration,
              "兜底延时大于淡出时长")

    if tb.failures == 0 {
        print("✅ 缩略通知布局与面板样式 \(tb.checks) 项断言全部通过")
    } else {
        print("❌ 缩略通知布局与面板样式 \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
