import Cocoa
import QuartzCore

// 选区视图的分层渲染（低内存核心）：
// - 底图（冻结屏预览）直接进 CALayer.contents，不占整屏窗口位图 backing；
// - 暗化蒙层 / 选区边框 / 手柄 / 十字线 / 窗口高亮 / 参考线 / 被动跨屏边框 全部是矢量 CAShapeLayer（WindowServer 直接合成，无位图）；
// - 只有标注、工具栏、色盘、放大镜、角标、toast、速查面板这些「局部内容」画进一块
//   按内容包围盒裁剪的离屏 2x 位图，作为 overlayLayer.contents 叠在最上层；
//   工具栏悬停气泡尺寸随按钮变化，单独走 tooltipLayer，不参与 overlayLayer 的包围盒（避免悬停时工具栏跟着变形）。
// 之前整屏窗口 backing 在 4K Retina 屏上是 32 MB；现在一块屏通常只剩几 MB 的局部叠加位图。
extension SelectionView {
    // MARK: - 图层树

    func setupLayerTree() {
        guard let host = layer else { return }
        if !layerTreeReady {
            baseLayer.contentsGravity = .resize
            baseLayer.masksToBounds = true
            baseLayer.contents = snapshot.previewImage

            dimLayer.fillColor = NSColor(white: 0, alpha: 0.45).cgColor

            windowHighlightLayer.fillColor = nil
            windowHighlightLayer.strokeColor = Self.windowHighlightColor.cgColor
            windowHighlightLayer.lineWidth = 1.5
            windowHighlightLayer.shadowColor = Self.windowHighlightColor.cgColor
            windowHighlightLayer.shadowOpacity = 0.55
            windowHighlightLayer.shadowRadius = 4
            windowHighlightLayer.shadowOffset = .zero

            crosshairLayer.fillColor = nil
            crosshairLayer.strokeColor = Self.crosshairColor.cgColor
            crosshairLayer.lineWidth = 1

            guidesLayer.fillColor = nil
            guidesLayer.strokeColor = Self.snapGuideColor.cgColor
            guidesLayer.lineWidth = 1

            selectionBorderLayer.fillColor = nil
            selectionBorderLayer.strokeColor = NSColor.white.cgColor
            selectionBorderLayer.lineWidth = 1
            // 白边给一点黑色柔影：白底页面上也能清楚看出选区边界
            selectionBorderLayer.shadowColor = NSColor.black.cgColor
            selectionBorderLayer.shadowOpacity = 0.55
            selectionBorderLayer.shadowRadius = 2.5
            selectionBorderLayer.shadowOffset = .zero

            handlesFillLayer.fillColor = NSColor.white.cgColor
            handlesFillLayer.shadowColor = NSColor.black.cgColor
            handlesFillLayer.shadowOpacity = 0.35
            handlesFillLayer.shadowRadius = 1.5
            handlesFillLayer.shadowOffset = .zero
            handlesStrokeLayer.fillColor = nil
            handlesStrokeLayer.strokeColor = NSColor(calibratedWhite: 0, alpha: 0.6).cgColor
            handlesStrokeLayer.lineWidth = 1

            passiveBorderLayer.fillColor = nil
            passiveBorderLayer.strokeColor = NSColor.white.cgColor
            passiveBorderLayer.lineWidth = 1
            passiveBorderLayer.shadowColor = NSColor.black.cgColor
            passiveBorderLayer.shadowOpacity = 0.5
            passiveBorderLayer.shadowRadius = 2
            passiveBorderLayer.shadowOffset = .zero

            overlayLayer.contentsGravity = .resize
            overlayLayer.masksToBounds = true
            overlayLayer.isHidden = true

            tooltipLayer.contentsGravity = .resize
            tooltipLayer.masksToBounds = true
            tooltipLayer.isHidden = true

            for sub in [baseLayer, dimLayer, windowHighlightLayer, crosshairLayer, guidesLayer,
                        selectionBorderLayer, handlesFillLayer, handlesStrokeLayer,
                        passiveBorderLayer, overlayLayer, tooltipLayer] {
                host.addSublayer(sub)
            }
            layerTreeReady = true
        }
        let frame = bounds
        baseLayer.frame = frame
        for shape in [dimLayer, windowHighlightLayer, crosshairLayer, guidesLayer,
                      selectionBorderLayer, handlesFillLayer, handlesStrokeLayer, passiveBorderLayer] {
            shape.frame = frame
        }
        host.contentsScale = window?.backingScaleFactor ?? 2
    }

    private func ensureLayerTree() {
        if !layerTreeReady || baseLayer.superlayer !== layer {
            layerTreeReady = false
            setupLayerTree()
        }
    }

    // MARK: - 同步全部图层

    func syncSelectionLayers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        ensureLayerTree()
        // 关掉隐式动画：叠加层 frame / contents 每次重画都会变，不关的话 CALayer 会做过渡动画，
        // 悬停时整个工具栏会跟着位图包围盒一起飘 / 拉伸
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.contentsScale = window?.backingScaleFactor ?? 2
        let boundsRect = bounds
        let highlight = crossScreenHighlight ?? selection
        let hasHighlight = !highlight.isNull && !highlight.isEmpty
        let passive = isPassiveCrossScreen

        // 1) 底图（降采样预览，1x；CA 直接合成，不分配 4K 窗口 backing）
        baseLayer.contents = snapshot.previewImage

        // 2) 暗化蒙层（偶奇规则：大矩形 + 选区 → 选区保持原亮度）
        let dimPath = CGMutablePath()
        dimPath.addRect(boundsRect)
        if hasHighlight { dimPath.addRect(highlight) }
        dimLayer.path = dimPath
        dimLayer.fillRule = hasHighlight ? .evenOdd : .nonZero

        // 3) 光标跟随装饰（压在选区/标注之下；被动跨屏视图不画）
        if !passive, let frame = highlightedWindow, frame.width > 1, frame.height > 1 {
            windowHighlightLayer.isHidden = false
            windowHighlightLayer.path = CGPath(rect: frame, transform: nil)
        } else {
            windowHighlightLayer.isHidden = true
            windowHighlightLayer.path = nil
        }
        if !passive, !hidesMeasuringChrome, let cursor = cursorPoint {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: boundsRect.minX, y: cursor.y))
            path.addLine(to: CGPoint(x: boundsRect.maxX, y: cursor.y))
            path.move(to: CGPoint(x: cursor.x, y: boundsRect.minY))
            path.addLine(to: CGPoint(x: cursor.x, y: boundsRect.maxY))
            crosshairLayer.isHidden = false
            crosshairLayer.path = path
        } else {
            crosshairLayer.isHidden = true
            crosshairLayer.path = nil
        }

        // 4) 吸附参考线
        if !passive, hasHighlight, snapGuideX != nil || snapGuideY != nil {
            let path = CGMutablePath()
            if let x = snapGuideX {
                path.move(to: CGPoint(x: x, y: boundsRect.minY))
                path.addLine(to: CGPoint(x: x, y: boundsRect.maxY))
            }
            if let y = snapGuideY {
                path.move(to: CGPoint(x: boundsRect.minX, y: y))
                path.addLine(to: CGPoint(x: boundsRect.maxX, y: y))
            }
            guidesLayer.isHidden = false
            guidesLayer.path = path
        } else {
            guidesLayer.isHidden = true
            guidesLayer.path = nil
        }

        // 5) 选区边框 + 八个小手柄（矢量）；被动跨屏只画高亮边框
        if !passive, hasHighlight {
            selectionBorderLayer.isHidden = false
            selectionBorderLayer.path = CGPath(rect: selection, transform: nil)
            let handles = Self.handlesPath(for: selection)
            handlesFillLayer.isHidden = false
            handlesStrokeLayer.isHidden = false
            handlesFillLayer.path = handles
            handlesStrokeLayer.path = handles
            passiveBorderLayer.isHidden = true
            passiveBorderLayer.path = nil
        } else if passive, hasHighlight {
            selectionBorderLayer.isHidden = true
            selectionBorderLayer.path = nil
            handlesFillLayer.isHidden = true
            handlesStrokeLayer.isHidden = true
            handlesFillLayer.path = nil
            handlesStrokeLayer.path = nil
            passiveBorderLayer.isHidden = false
            passiveBorderLayer.path = CGPath(rect: highlight, transform: nil)
        } else {
            selectionBorderLayer.isHidden = true
            selectionBorderLayer.path = nil
            handlesFillLayer.isHidden = true
            handlesStrokeLayer.isHidden = true
            handlesFillLayer.path = nil
            handlesStrokeLayer.path = nil
            passiveBorderLayer.isHidden = true
            passiveBorderLayer.path = nil
        }

        // 6) 局部叠加层：只渲染内容包围盒（标注 / 工具栏 / 色盘 / 放大镜 / 角标 / toast / 速查）
        let scale = window?.backingScaleFactor ?? 2
        if let box = overlayContentBounds(hasHighlight: hasHighlight, passive: passive) {
            if let image = renderOverlay(bounds: box, scale: scale,
                                         hasHighlight: hasHighlight, passive: passive) {
                overlayLayer.isHidden = false
                overlayLayer.frame = box
                overlayLayer.contents = image
            } else {
                overlayLayer.isHidden = true
                overlayLayer.contents = nil
            }
        } else {
            overlayLayer.isHidden = true
            overlayLayer.contents = nil
        }

        // 7) 悬停气泡独立一层：只覆盖气泡自己的 frame，悬停切换时不动上面的工具栏位图
        if hasHighlight, !passive, !isRecordingPicker, let payload = hoverTooltipPayload() {
            let box = payload.frame.insetBy(dx: -2, dy: -2).intersection(bounds)
            if !box.isEmpty, let image = renderBitmap(box: box, scale: scale, draw: drawHoverTooltip) {
                tooltipLayer.isHidden = false
                tooltipLayer.frame = box
                tooltipLayer.contents = image
            } else {
                tooltipLayer.isHidden = true
                tooltipLayer.contents = nil
            }
        } else {
            tooltipLayer.isHidden = true
            tooltipLayer.contents = nil
        }
    }

    // MARK: - 矢量路径

    /// 选区八个小手柄（6pt 方块）的合并路径
    static func handlesPath(for rect: CGRect) -> CGPath {
        let side: CGFloat = 6
        let path = CGMutablePath()
        for point in SelectionGeometry.handlePoints(for: rect) {
            path.addRect(CGRect(x: point.x - side / 2, y: point.y - side / 2,
                                width: side, height: side))
        }
        return path
    }

    // MARK: - 叠加层内容包围盒

    /// 标注在叠加层里占的矩形（含线宽 / 箭头头部 / 直线端点 / 手柄余量）
    func annotationOverlayBounds(_ annotation: Annotation, includeHandles: Bool = false) -> CGRect? {
        var rect = CGRect.null
        switch annotation.shape {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r):
            rect = r
        case .text(let r, _, _):
            rect = r
        case .arrow(let tail, let tip):
            rect = CGRect(x: min(tail.x, tip.x), y: min(tail.y, tip.y),
                          width: abs(tip.x - tail.x), height: abs(tip.y - tail.y))
            if let head = AnnotationGeometry.arrowHeadPoints(from: tail, to: tip,
                                                             lineWidth: annotation.lineWidth) {
                for point in [head.left, head.right] {
                    rect = rect.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
                }
            }
        case .line(let start, let end):
            rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        case .brush(let points), .highlighter(let points):
            guard let first = points.first else { return nil }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in points.dropFirst() {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
            rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case .step(let center, _):
            rect = AnnotationGeometry.stepRect(center: center, lineWidth: annotation.lineWidth)
        }
        guard !rect.isNull else { return nil }
        let pad = max(annotation.lineWidth / 2, 6) + (includeHandles ? 12 : 6)
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    /// 叠加层要渲染的包围盒（nil = 不需要叠加层）
    func overlayContentBounds(hasHighlight: Bool, passive: Bool) -> CGRect? {
        guard !passive else { return nil }
        var union: CGRect?
        func add(_ rect: CGRect?) {
            guard let rect, !rect.isNull, rect.width > 0, rect.height > 0 else { return }
            union = union.map { $0.union(rect) } ?? rect
        }

        if !hasHighlight {
            add(magnifierRender()?.panel)
            add(shortcutToastPayload()?.frame)
            if isShortcutHelpVisible {
                add(ShortcutHelpLayoutBuilder.layout(in: bounds).panel)
            }
        } else {
            if !isRecordingPicker {
                let editingID = textEditing.editingAnnotationID
                let visible = editingID == nil
                    ? annotations
                    : annotations.filter { $0.id != editingID }
                for annotation in visible {
                    add(annotationOverlayBounds(annotation))
                }
                if let draft = drag.draftAnnotation {
                    add(annotationOverlayBounds(draft))
                }
                if let index = selectedAnnotationIndex, annotations[index].id != editingID {
                    add(annotationOverlayBounds(annotations[index], includeHandles: true))
                }
            }
            add(sizeBadgePayload()?.frame)
            add(transformBadgePayload()?.frame)
            if !isRecordingPicker {
                if let layout = toolbarLayout() { add(layout.frame) }
                if let picker = pickerLayout() { add(picker.frame) }
            }
            add(magnifierRender()?.panel)
            // 悬停气泡不进这块包围盒：它单独走 tooltipLayer，否则换一个悬停按钮就会改变
            // 整块位图的 frame 尺寸，工具栏跟着一起被 resize
            add(shortcutToastPayload()?.frame)
            if isShortcutHelpVisible && !isRecordingPicker {
                add(ShortcutHelpLayoutBuilder.layout(in: bounds).panel)
            }
        }
        guard let result = union else { return nil }
        return result.insetBy(dx: -2, dy: -2).intersection(bounds)
    }

    // MARK: - 叠加层离屏渲染（局部 2x 位图）

    func renderOverlay(bounds box: CGRect, scale: CGFloat,
                       hasHighlight: Bool, passive: Bool) -> CGImage? {
        renderBitmap(box: box, scale: scale) {
            if !hasHighlight {
                drawMagnifier()
                drawShortcutToast()
                if isShortcutHelpVisible { drawShortcutHelp() }
                return
            }

            if !isRecordingPicker {
                drawAnnotationsOverlay()
            }
            drawSizeBadge()
            drawTransformBadge()

            if isRecordingPicker {
                drawMagnifier()
                drawShortcutToast()
                return
            }

            if let layout = toolbarLayout() {
                let state = SelectionToolbarRenderState(
                    activeTool: session.activeTool,
                    canUndo: history.canUndo,
                    canRedo: history.canRedo,
                    style: currentStyle(),
                    styleKind: styleKind(),
                    isPickerOpen: session.isPickerOpen,
                    textFontFamily: styleStore.textFontFamily,
                    hoveredItem: hoveredToolbarItem
                )
                SelectionToolbarPainter.drawToolbar(layout, tools: annotationTools, colors: annotationColors, state: state)
            }
            if let layout = pickerLayout() {
                SelectionToolbarPainter.drawPicker(layout, hue: picker.hue, saturation: picker.saturation, value: picker.value)
            }
            drawMagnifier()
            drawShortcutToast()
            if isShortcutHelpVisible { drawShortcutHelp() }
        }
    }

    /// 把局部内容画进一块按 box 裁剪的离屏位图（box 为视图坐标，scale 为 backing scale）
    func renderBitmap(box: CGRect, scale: CGFloat, draw: () -> Void) -> CGImage? {
        let pixelWidth = max(Int((box.width * scale).rounded(.up)), 1)
        let pixelHeight = max(Int((box.height * scale).rounded(.up)), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 标注（已落 + 草稿）与选中标注手柄：走统一画笔，和导出同一份实现
    func drawAnnotationsOverlay() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let mosaic = previewMosaicSource()
        // 正在原位重编辑的文本先不画（下面盖着 NSTextView，免得旧字透出来）
        let editingID = textEditing.editingAnnotationID
        let visible = editingID == nil
            ? annotations
            : annotations.filter { $0.id != editingID }
        AnnotationPainter.draw(visible, mosaic: mosaic, in: context)
        if let draft = drag.draftAnnotation {
            AnnotationPainter.draw(draft, mosaic: mosaic, in: context)
        }
        if let index = selectedAnnotationIndex, annotations[index].id != editingID {
            drawAnnotationHandles(for: annotations[index])
        }
    }
}
