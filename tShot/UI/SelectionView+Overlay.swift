import Cocoa

// 选区体验打磨（AppKit 侧）：窗口吸附与高亮 / 十字线 / 实时尺寸角标 / 放大镜取色 / 光标形状。
// 纯计算都在 SelectionSnap / ColorMagnifier / SelectionCursor / SelectionOverlayLayout 里（有单测）。
extension SelectionView {
    // MARK: - 候选窗口（吸附来源 + 悬停高亮）

    /// 抓一次屏幕上的候选窗口（遮罩铺好后抓；CGWindowList 只读 frame，不需要额外授权）
    func refreshWindowCandidates() {
        windowFrames = WindowCandidateProvider.candidateFrames(in: self)
        windowCandidatesLoaded = true
    }

    /// 吸附候选 = 窗口边 + 屏幕（视图）四边。候选很少，每次现算即可
    func snapCandidates() -> SelectionSnap.Candidates {
        var rects = windowFrames
        rects.append(bounds)
        return SelectionSnap.Candidates.make(fromRects: rects)
    }

    /// 光标下的候选窗口 → 高亮框。
    /// 只在「没在拖动、且还没定下选区」时高亮：单击窗口 / 拖框一旦定下选区，
    /// 就退出选窗口的吸附预览（否则蓝框会和选区边框叠在一起，看起来还停在吸附态）。
    func updateHighlightedWindow(at point: CGPoint?) {
        guard case .none = mode, selection.isNull, let point else {
            if highlightedWindow != nil { highlightedWindow = nil }
            return
        }
        let frame = WindowCandidateProvider.topmostFrame(at: point, in: windowFrames)
        if frame != highlightedWindow { highlightedWindow = frame }
    }

    // MARK: - 吸附（建框 / 移动 / 拉伸都走这里）

    /// 建框：起点与当前鼠标点都吸附到窗口边 / 屏幕边 / 角
    func snappedCreateRect(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        SelectionSnap.rect(from: anchor, to: point, candidates: snapCandidates())
    }

    /// 移动选区：整块吸附（任一条边贴近候选就对齐）
    func snappedMovedRect(to point: CGPoint, grabOffset: CGPoint) -> CGRect {
        SelectionSnap.moved(rect: selection, to: point, grabOffset: grabOffset,
                            bounds: bounds, candidates: snapCandidates())
    }

    /// 拉伸选区：只吸附被拖动的那些边
    func snappedResizedRect(_ handle: SelectionGeometry.Handle, to point: CGPoint) -> CGRect {
        SelectionSnap.resized(base: resizeBaseRect, handle: handle, to: point,
                              candidates: snapCandidates(), bounds: bounds)
    }

    /// 跨屏拉伸：只吸附被拖动的边，但不夹回本屏（允许选区越过屏幕边缘伸到相邻屏）
    func snappedResizedRectCrossScreen(_ handle: SelectionGeometry.Handle, to point: CGPoint) -> CGRect {
        let snapped = SelectionSnap.snapDraggedPoint(point, handle: handle, candidates: snapCandidates())
        return SelectionGeometry.resized(base: resizeBaseRect, handle: handle, to: snapped)
    }

    /// 记下当前选区贴住的候选边（拖动时画一条淡蓝参考线，明确"吸到了"）
    func updateSnapGuides(for rect: CGRect) {
        let candidates = snapCandidates()
        snapGuideX = [rect.minX, rect.maxX].first { edge in
            candidates.verticals.contains { abs($0 - edge) < 0.5 }
        }
        snapGuideY = [rect.minY, rect.maxY].first { edge in
            candidates.horizontals.contains { abs($0 - edge) < 0.5 }
        }
    }

    func clearSnapGuides() {
        snapGuideX = nil
        snapGuideY = nil
    }

    // MARK: - 光标形状

    /// 鼠标点是否落在工具栏 / 色盘上（那里是按钮：光标给箭头、放大镜不出现、十字线被面板盖住）
    func isOverToolbarOrPicker(_ point: CGPoint) -> Bool {
        guard !isRecordingPicker else { return false }
        if let layout = toolbarLayout(), layout.frame.contains(point) { return true }
        if let picker = pickerLayout(), picker.frame.contains(point) { return true }
        return false
    }

    /// 悬停光标：选区外十字准星 / 选区内抓手 / 手柄对应方向的拉伸 / 工具栏箭头
    func applyHoverCursor(at point: CGPoint) {
        guard textEditor == nil, case .none = mode else { return }
        let shape = SelectionCursor.shape(at: point, selection: selection, annotations: annotations,
                                          selectedAnnotationIndex: selectedAnnotationIndex,
                                          activeTool: session.activeTool,
                                          isOverToolbar: isOverToolbarOrPicker(point))
        SelectionCursor.apply(shape)
    }

    /// 拖动中的光标：拉框 / 画标注 → 十字；移动 → 闭手；手柄 → 对应方向的拉伸
    func applyDraggingCursor(for dragMode: DragMode) {
        switch dragMode {
        case .creating, .drawingAnnotation:
            SelectionCursor.apply(.crosshair)
        case .moving, .movingAnnotation:
            SelectionCursor.apply(.closedHand)
        case .resizing(let handle):
            SelectionCursor.apply(SelectionCursor.shape(for: handle))
        case .resizingAnnotation(let handle):
            SelectionCursor.apply(SelectionCursor.shape(for: handle))
        case .none, .pickerWheel, .pickerValue, .widthSlider:
            break
        }
    }

    // MARK: - 放大镜取色

    /// 放大镜当前要画的东西（nil = 不显示）
    struct MagnifierRender {
        let panel: CGRect
        let lens: CGRect
        let info: CGRect
        let region: CGRect          // 取样像素窗口（截图图像像素坐标）
        let pixelX: Int
        let pixelY: Int
        let sample: ColorMagnifier.Sample
        let infoText: NSAttributedString
        let copied: Bool
    }

    static let magnifierInfoFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    /// 信息行左侧的颜色小方块（含间距）
    private static let magnifierSwatchWidth: CGFloat = 14

    /// 光标下的像素颜色（放大镜与 `c` 键共用）
    func colorSample(atViewPoint point: CGPoint) -> (pixel: (x: Int, y: Int), sample: ColorMagnifier.Sample)? {
        let imageSize = CGSize(width: screenshotCG.width, height: screenshotCG.height)
        let pixel = ColorMagnifier.pixelCoordinate(viewPoint: point, viewSize: bounds.size, imageSize: imageSize)
        guard let sample = ColorMagnifier.sample(from: screenshotCG, pixel: pixel) else { return nil }
        return (pixel: pixel, sample: sample)
    }

    /// 放大镜显示条件：拖动 / 输入文本 / 色盘打开 / 悬停工具栏时都不显示
    func magnifierVisibility() -> ColorMagnifier.Visibility {
        guard let cursor = cursorPoint else { return ColorMagnifier.Visibility(isCursorInside: false) }
        var dragging = false
        if case .none = mode {} else { dragging = true }
        return ColorMagnifier.Visibility(
            isCursorInside: bounds.contains(cursor),
            isDragging: dragging,
            isTextEditing: textEditor != nil,
            isPickerOpen: session.isPickerOpen,
            isOverToolbar: (toolbarLayout()?.frame.contains(cursor) ?? false),
            isOverPicker: pickerLayout()?.frame.contains(cursor) ?? false
        )
    }

    /// 「已复制」提示是否还在闪（复制后 0.9s 内）
    var isCopiedFlashActive: Bool {
        guard let until = magnifierCopiedUntil else { return false }
        return until > Date()
    }

    func magnifierInfoText(pixelX: Int, pixelY: Int, hex: String, copied: Bool) -> NSAttributedString {
        let color: NSColor = copied
            ? NSColor(srgbRed: 0.35, green: 0.92, blue: 0.52, alpha: 1)
            : NSColor(white: 1, alpha: 0.92)
        let text = copied
            ? L10n.t("已复制 \(hex)", "Copied \(hex)")
            : "\(pixelX), \(pixelY)   \(hex)"
        return NSAttributedString(string: text, attributes: [
            .font: SelectionView.magnifierInfoFont,
            .foregroundColor: color
        ])
    }

    func magnifierRender() -> MagnifierRender? {
        guard let cursor = cursorPoint,
              ColorMagnifier.shouldShow(magnifierVisibility()),
              let picked = colorSample(atViewPoint: cursor) else { return nil }

        let hex = picked.sample.hex
        let copied = isCopiedFlashActive
        let plain = magnifierInfoText(pixelX: picked.pixel.x, pixelY: picked.pixel.y, hex: hex, copied: false)
        let flash = magnifierInfoText(pixelX: picked.pixel.x, pixelY: picked.pixel.y, hex: hex, copied: true)
        // 面板宽度按两种文案里较宽的那个算，切换「已复制」时面板不跳
        let infoWidth = max(plain.size().width, flash.size().width) + SelectionView.magnifierSwatchWidth
        let size = ColorMagnifier.panelSize(infoWidth: infoWidth)
        let panel = ColorMagnifier.panelFrame(cursor: cursor, panelSize: size, bounds: bounds)
        let imageSize = CGSize(width: screenshotCG.width, height: screenshotCG.height)
        return MagnifierRender(
            panel: panel,
            lens: ColorMagnifier.lensRect(in: panel),
            info: ColorMagnifier.infoRect(in: panel),
            region: ColorMagnifier.zoomRegion(imageSize: imageSize, center: picked.pixel),
            pixelX: picked.pixel.x,
            pixelY: picked.pixel.y,
            sample: picked.sample,
            infoText: copied ? flash : plain,
            copied: copied
        )
    }

    /// 当前光标位置：优先用追踪到的，没有就现问窗口（`C` 键在第一次鼠标移动之前也能用）
    func currentCursorPoint() -> CGPoint? {
        if let cursorPoint { return cursorPoint }
        guard let window else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point) ? point : nil
    }

    /// 按 `C`：把光标下那个像素的颜色 hex 复制到剪贴板，并让放大镜闪一下。
    /// 返回 false 表示光标下没有可取的颜色（由调用方给轻提示 / beep）。
    @discardableResult
    func copyColorHexUnderCursor() -> Bool {
        guard let cursor = currentCursorPoint(), let picked = colorSample(atViewPoint: cursor) else {
            return false
        }
        let hex = picked.sample.hex
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hex, forType: .string)

        magnifierCopiedUntil = Date().addingTimeInterval(ColorMagnifier.copyFlashDuration)
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + ColorMagnifier.copyFlashDuration) { [weak self] in
            self?.magnifierCopiedUntil = nil
            self?.needsDisplay = true
        }
        announceAccessibility(AccessibilityLabels.colorCopied(hex))
        return true
    }

    // MARK: - 绘制（全部画在遮罩这一层上：光标跟随元素不能让工具栏 hover / tooltip 失效）

    /// 光标所在窗口的候选高亮：蓝色细框 + 轻微外发光
    func drawWindowHighlight() {
        guard let frame = highlightedWindow, frame.width > 1, frame.height > 1 else { return }
        let blue = NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: 1)
        let path = NSBezierPath(rect: frame)
        // 外发光：描边越宽越淡地叠三层（描边居中，一半落在框外就是发光）
        for (width, alpha) in [(CGFloat(8), CGFloat(0.07)), (CGFloat(5), CGFloat(0.11)), (CGFloat(3), CGFloat(0.16))] {
            path.lineWidth = width
            blue.withAlphaComponent(alpha).setStroke()
            path.stroke()
        }
        path.lineWidth = 1.5
        blue.setStroke()
        path.stroke()
    }

    /// 十字线：贯穿全屏的半透明白色细线（画在工具栏 / 色盘之前，被面板盖住，不干扰按钮）
    func drawCrosshair(at point: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setLineWidth(1)
        context.setShouldAntialias(false)
        NSColor(white: 1, alpha: 0.42).setStroke()
        context.move(to: CGPoint(x: bounds.minX, y: point.y))
        context.addLine(to: CGPoint(x: bounds.maxX, y: point.y))
        context.move(to: CGPoint(x: point.x, y: bounds.minY))
        context.addLine(to: CGPoint(x: point.x, y: bounds.maxY))
        context.strokePath()
        context.restoreGState()
    }

    /// 吸附参考线：选区贴住窗口边 / 屏幕边时，把那条候选边用淡蓝细线标出来
    func drawSnapGuides() {
        guard snapGuideX != nil || snapGuideY != nil, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setLineWidth(1)
        NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: 0.7).setStroke()
        if let x = snapGuideX {
            context.move(to: CGPoint(x: x, y: bounds.minY))
            context.addLine(to: CGPoint(x: x, y: bounds.maxY))
        }
        if let y = snapGuideY {
            context.move(to: CGPoint(x: bounds.minX, y: y))
            context.addLine(to: CGPoint(x: bounds.maxX, y: y))
        }
        context.strokePath()
        context.restoreGState()
    }

    /// 实时尺寸角标：深色圆角小标签「W × H」（像素），拖框 / 移动 / 拉伸时实时更新
    func drawSizeBadge() {
        let scale = window?.backingScaleFactor ?? 2
        let sizeText = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let text: String
        if isRecordingPicker {
            let confirm = SelectionShortcuts.displayString(for: .confirm)
            let cancel = SelectionShortcuts.displayString(for: .cancel)
            text = L10n.t("\(sizeText)  ·  \(confirm) 开始录制 · \(cancel) 取消",
                          "\(sizeText)  ·  \(confirm) to record · \(cancel) to cancel")
        } else {
            text = sizeText
        }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ])
        let textSize = attributed.size()
        let avoiding = isRecordingPicker ? nil : toolbarLayout()?.frame
        let frame = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection,
                                                        bounds: bounds, avoiding: avoiding)
        let path = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
        NSColor(white: 0, alpha: 0.74).setFill()
        path.fill()
        attributed.draw(at: CGPoint(x: frame.midX - textSize.width / 2, y: frame.midY - textSize.height / 2))
    }

    /// 放大镜：冻结截图的像素块最近邻放大 + 网格线 + 坐标 / hex 一行
    func drawMagnifier() {
        guard let render = magnifierRender() else { return }

        // 面板：深色底 + 细边（复制成功时描边变绿）
        let panelPath = NSBezierPath(roundedRect: render.panel, xRadius: 7, yRadius: 7)
        NSColor(white: 0.06, alpha: 0.92).setFill()
        panelPath.fill()
        let borderColor = render.copied
            ? NSColor(srgbRed: 0.20, green: 0.85, blue: 0.48, alpha: 1)
            : NSColor(white: 1, alpha: 0.22)
        borderColor.setStroke()
        panelPath.lineWidth = render.copied ? 1.5 : 1
        panelPath.stroke()

        // 镜片：抠出取样像素块，最近邻（.none）放大到一格一像素，再叠网格线与中心像素框
        // （镜片裁成圆角方形，和圆角面板呼应）
        let columns = Int(render.region.width)
        let rows = Int(render.region.height)
        if columns > 0, rows > 0, let crop = screenshotCG.cropping(to: render.region) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: render.lens, xRadius: 4, yRadius: 4).addClip()

            let cropImage = NSImage(cgImage: crop, size: CGSize(width: CGFloat(columns), height: CGFloat(rows)))
            let graphics = NSGraphicsContext.current
            let previousInterpolation = graphics?.imageInterpolation
            graphics?.imageInterpolation = .none
            cropImage.draw(in: render.lens, from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: false, hints: nil)
            graphics?.imageInterpolation = previousInterpolation ?? .default

            let cellWidth = render.lens.width / CGFloat(columns)
            let cellHeight = render.lens.height / CGFloat(rows)
            let grid = NSBezierPath()
            grid.lineWidth = 0.5
            for column in 0...columns {
                let x = render.lens.minX + CGFloat(column) * cellWidth
                grid.move(to: CGPoint(x: x, y: render.lens.minY))
                grid.line(to: CGPoint(x: x, y: render.lens.maxY))
            }
            for row in 0...rows {
                let y = render.lens.minY + CGFloat(row) * cellHeight
                grid.move(to: CGPoint(x: render.lens.minX, y: y))
                grid.line(to: CGPoint(x: render.lens.maxX, y: y))
            }
            NSColor(white: 1, alpha: 0.12).setStroke()
            grid.stroke()

            // 光标下的那个像素：白框圈出来（图像 y 向下 → 视图 y 向上要翻一下）
            let columnOffset = CGFloat(render.pixelX) - render.region.minX
            let rowOffset = CGFloat(render.pixelY) - render.region.minY
            let cell = CGRect(x: render.lens.minX + columnOffset * cellWidth,
                              y: render.lens.maxY - (rowOffset + 1) * cellHeight,
                              width: cellWidth, height: cellHeight)
            let outline = NSBezierPath(rect: cell.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            NSColor(white: 1, alpha: 0.95).setStroke()
            outline.stroke()

            NSGraphicsContext.restoreGraphicsState()
        }

        // 信息行：颜色小方块 + 坐标 / hex（复制成功时换成绿色「已复制 #XXXXXX」）
        let swatchSide: CGFloat = 10
        let swatchRect = CGRect(x: render.info.minX, y: render.info.midY - swatchSide / 2,
                                width: swatchSide, height: swatchSide)
        let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 2, yRadius: 2)
        render.sample.nsColor.setFill()
        swatchPath.fill()
        NSColor(white: 1, alpha: 0.35).setStroke()
        swatchPath.lineWidth = 1
        swatchPath.stroke()

        let textSize = render.infoText.size()
        render.infoText.draw(at: CGPoint(x: render.info.minX + SelectionView.magnifierSwatchWidth,
                                         y: render.info.midY - textSize.height / 2))
    }
}

extension ColorMagnifier.Sample {
    /// 面板里的颜色小方块用
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}
