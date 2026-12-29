import Cocoa
import QuartzCore

// 选区视图的分层渲染（低内存核心，底图按原始分辨率 1:1 显示）：
// - 底图（冻结屏原始像素）直接 `contents = snapshot.surface`（IOSurface）：CA 直接把这块
//   surface 交给 WindowServer 合成，不分配图层 backing、不做 `CA::Render::copy_image` 整屏副本，
//   也不走 `draw(in:)`（CG 往图层 backing 画整屏图会另开整屏 purgeable 缓冲）；
// - 暗化蒙层 / 选区边框 / 手柄 / 十字线 / 窗口高亮 / 参考线 / 被动跨屏边框 全部是矢量 CAShapeLayer（WindowServer 直接合成，无位图）；
// - 只有标注、工具栏、色盘、放大镜、角标、toast、速查面板这些「局部内容」画进离屏 2x 位图：
//   annotationLayer：标注 / 草稿 / 选中手柄（按内容键跳过重画；选区移动、工具栏悬停都不动它）
//   overlayLayer：其余 chrome（工具栏 / 色盘 / 放大镜 / 角标 / toast / 速查；按渲染键跳过未变内容）
//   tooltipLayer：工具栏悬停气泡（单独一层，按内容键跳过重画）
//   每层只画自己的包围盒，避免光标移动 / 悬停时整块叠加层重画，也避免标注包围盒撑大工具栏位图。
// 之前整屏窗口 backing 在 4K Retina 屏上是 32 MB；现在一块屏通常只剩几 MB 的局部叠加位图。

// MARK: - 渲染缓存的键（Equatable：输入不变就跳过重画）

/// 矢量层状态键：按类差量更新，避免每次同步都重建全部 CAShapeLayer.path（带阴影的层重建代价高）
struct SelectionVectorKeys: Equatable {
    struct Dim: Equatable {
        let bounds: CGRect
        /// 保持原亮度的挖洞矩形（普通选区 1 个；多窗口选区是各选中窗口，或多个包整屏）
        let highlights: [CGRect]
    }
    struct Border: Equatable {
        let selection: CGRect
        let activeHighlight: CGRect?
        let passive: Bool
    }
    struct WindowHighlight: Equatable {
        let rect: CGRect?
    }
    struct MultiBorders: Equatable {
        let rects: [CGRect]
    }
    struct Crosshair: Equatable {
        let cursor: CGPoint?
        let bounds: CGRect
    }
    struct Guides: Equatable {
        let x: CGFloat?
        let y: CGFloat?
        let bounds: CGRect
    }
    let dim: Dim
    let border: Border
    let windowHighlight: WindowHighlight
    let multiBorders: MultiBorders
    let crosshair: Crosshair
    let guides: Guides
}

/// 标注层渲染键：标注数组 / 草稿 / 选中 / 正在编辑的文本不变时，不重画标注位图
struct AnnotationLayerRenderKey: Equatable {
    let box: CGRect
    let scale: CGFloat
    let annotations: [Annotation]
    let draft: Annotation?
    let selectedAnnotationIDs: Set<Annotation.ID>
    let editingID: Annotation.ID?
    /// 测量标签贴边翻转 / 夹取的参照区（选区变了标签位置可能跟着翻）
    let measureLabelBounds: CGRect
}

/// 水印层渲染键：水印 / 选区 / 缩放不变时跳过重画水印位图
struct WatermarkLayerRenderKey: Equatable {
    let box: CGRect
    let scale: CGFloat
    let watermark: Watermark?
    let selection: CGRect
    /// 图片水印的资产版本（资产被删 / 换过 → 重新取图）
    let assetStamp: String
}

/// 其余叠加层（chrome）渲染键：清单覆盖所有影响绘制结果的输入
struct ChromeLayerRenderKey: Equatable {
    let box: CGRect
    let scale: CGFloat
    let bounds: CGRect
    let selection: CGRect
    let hasHighlight: Bool
    let recordingPicker: Bool
    let hidesMeasuringChrome: Bool
    let toolbarHiddenByDrag: Bool
    let activeTool: AnnotationTool?
    let selectedAnnotationIDs: Set<Annotation.ID>
    let showsAttributes: Bool
    let styleKind: AnnotationTool
    let style: ToolStyle
    /// 标尺开关当前状态（选中直线跟选中项走，可能与工具默认不同 → 必须进缓存键）
    let isMeasure: Bool
    let textFontFamily: String
    let isPickerOpen: Bool
    /// 水印配置面板是否开着（工具栏水印按钮高亮）
    let isWatermarkPanelOpen: Bool
    let pickerHue: CGFloat
    let pickerSaturation: CGFloat
    let pickerValue: CGFloat
    /// 常用色色块（变了要重画色盘里那一行）
    let pickerRecentColors: [NSColor]
    /// 本工具常用样式胶囊（颜色 + 大小；变了要重画色盘里那一行）
    let pickerStyleCombos: [PickerComboSwatch]
    let hoveredToolbarItem: SelectionToolbarItem?
    let canUndo: Bool
    let canRedo: Bool
    let isShortcutHelpVisible: Bool
    let shortcutToastText: String?
    let operationHintText: String?
    let operationHintFrame: CGRect?
    let sizeBadgeText: String?
    let sizeBadgeFrame: CGRect?
    let transformBadgeText: String?
    let transformBadgeFrame: CGRect?
    let magnifierPanel: CGRect?
    let magnifierPixelX: Int?
    let magnifierPixelY: Int?
    let magnifierSample: ColorMagnifier.Sample?
    let magnifierCopied: Bool?
    let magnifierRegion: CGRect?
    /// 多窗口出图方式选择条：是否显示 + 当前选中方式
    let multiWindowModeControlVisible: Bool
    let multiWindowOutputMode: MultiWindowOutputMode
}

/// 悬停气泡层渲染键
struct TooltipLayerRenderKey: Equatable {
    let text: String
    let frame: CGRect
    let bounds: CGRect
}

extension SelectionView {
    // MARK: - 图层树

    func setupLayerTree() {
        guard let host = layer else { return }
        if !layerTreeReady {
            baseLayer.masksToBounds = true
            baseLayer.isOpaque = true
            baseLayer.contentsGravity = .resize
            // 直接把冻结屏像素所在的 IOSurface 交给图层：CA/WindowServer 直接合成，
            // 不做整屏副本、也不给图层分配 backing（像素只有一份，在快照的 surface 里）。
            baseLayer.contents = snapshot.surface

            dimLayer.fillColor = NSColor(white: 0, alpha: 0.45).cgColor

            windowHighlightLayer.fillColor = nil
            windowHighlightLayer.strokeColor = Self.windowHighlightColor.cgColor
            windowHighlightLayer.lineWidth = 1.5
            windowHighlightLayer.shadowColor = Self.windowHighlightColor.cgColor
            windowHighlightLayer.shadowOpacity = 0.55
            windowHighlightLayer.shadowRadius = 4
            windowHighlightLayer.shadowOffset = .zero

            multiBorderLayer.fillColor = nil
            multiBorderLayer.strokeColor = Self.windowHighlightColor.cgColor
            multiBorderLayer.lineWidth = 1.5
            multiBorderLayer.shadowColor = Self.windowHighlightColor.cgColor
            multiBorderLayer.shadowOpacity = 0.55
            multiBorderLayer.shadowRadius = 4
            multiBorderLayer.shadowOffset = .zero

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

            annotationLayer.contentsGravity = .resize
            annotationLayer.masksToBounds = true
            annotationLayer.isHidden = true

            watermarkLayer.contentsGravity = .resize
            watermarkLayer.masksToBounds = true
            watermarkLayer.isHidden = true

            overlayLayer.contentsGravity = .resize
            overlayLayer.masksToBounds = true
            overlayLayer.isHidden = true

            tooltipLayer.contentsGravity = .resize
            tooltipLayer.masksToBounds = true
            tooltipLayer.isHidden = true

            for sub in [baseLayer, dimLayer, windowHighlightLayer, multiBorderLayer, crosshairLayer, guidesLayer,
                        selectionBorderLayer, handlesFillLayer, handlesStrokeLayer,
                        passiveBorderLayer, annotationLayer, watermarkLayer, overlayLayer, tooltipLayer] {
                host.addSublayer(sub)
            }
            // 图层树重建（换窗口等）后清掉渲染键，保证下一帧重新填充 contents
            vectorLayerKeys = nil
            annotationLayerRenderKey = nil
            watermarkLayerRenderKey = nil
            chromeLayerRenderKey = nil
            tooltipLayerRenderKey = nil
            layerTreeReady = true
        }
        let frame = bounds
        baseLayer.frame = frame
        for shape in [dimLayer, windowHighlightLayer, multiBorderLayer, crosshairLayer, guidesLayer,
                      selectionBorderLayer, handlesFillLayer, handlesStrokeLayer, passiveBorderLayer] {
            shape.frame = frame
        }
        applyContentsScale(window?.backingScaleFactor ?? 2)
    }

    /// 手动建的子图层默认 contentsScale = 1：在 2x 屏上会被按 1x 光栅化再放大（底图 / 矢量手柄 / 边框发虚）。
    /// 所有内容层统一跟窗口 backingScaleFactor 对齐：底图原始像素 1:1 映射、矢量层按 2x 光栅化、叠加位图 1:1 贴回。
    private func applyContentsScale(_ scale: CGFloat) {
        layer?.contentsScale = scale
        for sub in [baseLayer, dimLayer, windowHighlightLayer, multiBorderLayer, crosshairLayer, guidesLayer,
                    selectionBorderLayer, handlesFillLayer, handlesStrokeLayer, passiveBorderLayer,
                    annotationLayer, watermarkLayer, overlayLayer, tooltipLayer] {
            if sub.contentsScale != scale {
                sub.contentsScale = scale
            }
        }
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
        // 窗色域变了（换屏 / 首次渲染时视图还没进窗口）→ 之前画的叠加层位图色域不匹配，
        // 清掉渲染键让下面按新色域重画，否则 CA 又要对旧位图做整幅色域转换复制
        let bitmapSpace = Self.overlayBitmapColorSpace(for: window)
        if overlayBitmapColorSpace != bitmapSpace {
            overlayBitmapColorSpace = bitmapSpace
            annotationLayerRenderKey = nil
            watermarkLayerRenderKey = nil
            chromeLayerRenderKey = nil
            tooltipLayerRenderKey = nil
        }
        let boundsRect = bounds
        let highlight = crossScreenHighlight ?? selection
        let hasHighlight = !highlight.isNull && !highlight.isEmpty
        let passive = isPassiveCrossScreen
        let scale = window?.backingScaleFactor ?? 2
        applyContentsScale(scale)

        // 1) 矢量层（底图按原始分辨率 1:1 显示 / 暗化蒙层 / 光标跟随装饰 / 参考线 / 选区边框与手柄）：按状态键差量更新，
        //    不再每次同步都重建全部 path（带阴影的层重设 path 会重算阴影）
        if vectorLayerKeys == nil {
            baseLayer.contents = snapshot.surface
        }
        let highlightedRect: CGRect? = {
            guard !passive, let frame = highlightedWindow, frame.width > 1, frame.height > 1 else { return nil }
            return frame
        }()
        // 多窗口选区：暗化蒙层挖掉各选中窗口（选了桌面底板 → 挖整屏 = 不暗化）；
        // 普通选区 / 被动跨屏仍是单个矩形
        let multi = passive ? nil : multiWindowSelection
        let dimHighlights: [CGRect] = {
            if let multi {
                return multi.includesDesktop ? [boundsRect] : multiWindowSelectedViewRects
            }
            return hasHighlight ? [highlight] : []
        }()
        // 多窗口选区几何锁定：不画八向手柄 / 不显示普通选区边框，改由 multiBorderLayer 描各选中窗口
        let activeBorderHighlight: CGRect? = (multi == nil && hasHighlight) ? highlight : nil
        let guidesActive = !passive && hasHighlight && !isMultiWindowPicking && (snapGuideX != nil || snapGuideY != nil)
        let crosshairCursor: CGPoint? = (!passive && !hidesMeasuringChrome) ? cursorPoint : nil
        let keys = SelectionVectorKeys(
            dim: .init(bounds: boundsRect, highlights: dimHighlights),
            border: .init(selection: selection, activeHighlight: activeBorderHighlight, passive: passive),
            windowHighlight: .init(rect: highlightedRect),
            multiBorders: .init(rects: multi == nil ? [] : multiWindowBorderRects),
            crosshair: .init(cursor: crosshairCursor, bounds: boundsRect),
            guides: .init(x: guidesActive ? snapGuideX : nil, y: guidesActive ? snapGuideY : nil, bounds: boundsRect)
        )
        let old = vectorLayerKeys
        if old?.dim != keys.dim {
            // 暗化蒙层（偶奇规则：大矩形 + 挖洞矩形 → 洞内保持原亮度）
            let dimPath = CGMutablePath()
            dimPath.addRect(keys.dim.bounds)
            for highlight in keys.dim.highlights { dimPath.addRect(highlight) }
            dimLayer.path = dimPath
            dimLayer.fillRule = keys.dim.highlights.isEmpty ? .nonZero : .evenOdd
        }
        if old?.windowHighlight != keys.windowHighlight {
            if let frame = keys.windowHighlight.rect {
                windowHighlightLayer.isHidden = false
                windowHighlightLayer.path = CGPath(rect: frame, transform: nil)
            } else {
                windowHighlightLayer.isHidden = true
                windowHighlightLayer.path = nil
            }
        }
        if old?.multiBorders != keys.multiBorders {
            if keys.multiBorders.rects.isEmpty {
                multiBorderLayer.isHidden = true
                multiBorderLayer.path = nil
            } else {
                let path = CGMutablePath()
                for rect in keys.multiBorders.rects { path.addRect(rect) }
                multiBorderLayer.isHidden = false
                multiBorderLayer.path = path
            }
        }
        if old?.crosshair != keys.crosshair {
            if let cursor = keys.crosshair.cursor {
                let b = keys.crosshair.bounds
                let path = CGMutablePath()
                path.move(to: CGPoint(x: b.minX, y: cursor.y))
                path.addLine(to: CGPoint(x: b.maxX, y: cursor.y))
                path.move(to: CGPoint(x: cursor.x, y: b.minY))
                path.addLine(to: CGPoint(x: cursor.x, y: b.maxY))
                crosshairLayer.isHidden = false
                crosshairLayer.path = path
            } else {
                crosshairLayer.isHidden = true
                crosshairLayer.path = nil
            }
        }
        if old?.guides != keys.guides {
            if keys.guides.x != nil || keys.guides.y != nil {
                let b = keys.guides.bounds
                let path = CGMutablePath()
                if let x = keys.guides.x {
                    path.move(to: CGPoint(x: x, y: b.minY))
                    path.addLine(to: CGPoint(x: x, y: b.maxY))
                }
                if let y = keys.guides.y {
                    path.move(to: CGPoint(x: b.minX, y: y))
                    path.addLine(to: CGPoint(x: b.maxX, y: y))
                }
                guidesLayer.isHidden = false
                guidesLayer.path = path
            } else {
                guidesLayer.isHidden = true
                guidesLayer.path = nil
            }
        }
        if old?.border != keys.border {
            if !keys.border.passive, keys.border.activeHighlight != nil {
                selectionBorderLayer.isHidden = false
                selectionBorderLayer.path = CGPath(rect: keys.border.selection, transform: nil)
                let handles = Self.handlesPath(for: keys.border.selection)
                handlesFillLayer.isHidden = false
                handlesStrokeLayer.isHidden = false
                handlesFillLayer.path = handles
                handlesStrokeLayer.path = handles
                passiveBorderLayer.isHidden = true
                passiveBorderLayer.path = nil
            } else if keys.border.passive, let highlight = keys.border.activeHighlight {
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
        }
        vectorLayerKeys = keys

        // 2) 标注层：标注 / 草稿 / 选中不变时跳过重画（选区移动、工具栏悬停都不动它）
        syncAnnotationLayer(hasHighlight: hasHighlight, passive: passive, scale: scale)

        // 2.5) 水印层：水印 / 选区不变时跳过重画（水印永远画在标注之上）
        syncWatermarkLayer(hasHighlight: hasHighlight, passive: passive, scale: scale)

        // 3) 其余局部叠加层（工具栏 / 色盘 / 放大镜 / 角标 / toast / 速查）：按渲染键跳过未变内容
        syncChromeLayer(hasHighlight: hasHighlight, passive: passive, scale: scale)

        // 4) 悬停气泡独立一层：只覆盖气泡自己的 frame，悬停切换时不动工具栏位图
        syncTooltipLayer(hasHighlight: hasHighlight, passive: passive, scale: scale)
    }

    // MARK: - 分层叠加（按内容键跳过未变重绘）

    private func syncAnnotationLayer(hasHighlight: Bool, passive: Bool, scale: CGFloat) {
        guard !passive, hasHighlight, let box = annotationContentBounds(), !box.isEmpty else {
            annotationLayer.isHidden = true
            annotationLayer.contents = nil
            annotationLayerRenderKey = nil
            return
        }
        let key = AnnotationLayerRenderKey(
            box: box, scale: scale,
            annotations: annotations,
            draft: drag.draftAnnotation,
            selectedAnnotationIDs: session.selectedAnnotationIDs,
            editingID: textEditing.editingAnnotationID,
            measureLabelBounds: measureLabelBounds
        )
        if annotationLayerRenderKey == key, !annotationLayer.isHidden { return }
        if let image = renderBitmap(box: box, scale: scale, draw: { self.drawAnnotationsOverlay() }) {
            annotationLayer.isHidden = false
            annotationLayer.frame = box
            annotationLayer.contents = image
            annotationLayerRenderKey = key
        } else {
            annotationLayer.isHidden = true
            annotationLayer.contents = nil
            annotationLayerRenderKey = nil
        }
    }

    /// 水印层：覆盖整个选区的一块位图（水印要铺满整幅图，无法像标注那样按内容包围盒裁剪）。
    /// 只在「水印 / 选区 / 缩放 / 资产版本」变化时重画；没有水印（默认）时这一层一直不生成位图。
    private func syncWatermarkLayer(hasHighlight: Bool, passive: Bool, scale: CGFloat) {
        guard !passive, !isRecordingPicker, hasHighlight, let watermark,
              SelectionGeometry.isValid(selection) else {
            watermarkLayer.isHidden = true
            watermarkLayer.contents = nil
            watermarkLayerRenderKey = nil
            return
        }
        let box = selection.insetBy(dx: -1, dy: -1).intersection(bounds)
        guard !box.isEmpty else {
            watermarkLayer.isHidden = true
            watermarkLayer.contents = nil
            watermarkLayerRenderKey = nil
            return
        }
        let key = WatermarkLayerRenderKey(box: box, scale: scale, watermark: watermark,
                                          selection: selection, assetStamp: watermarkAssetStamp())
        if watermarkLayerRenderKey == key, !watermarkLayer.isHidden { return }
        if let image = renderBitmap(box: box, scale: scale, draw: { self.drawWatermarkOverlay() }) {
            watermarkLayer.isHidden = false
            watermarkLayer.frame = box
            watermarkLayer.contents = image
            watermarkLayerRenderKey = key
        } else {
            watermarkLayer.isHidden = true
            watermarkLayer.contents = nil
            watermarkLayerRenderKey = nil
        }
    }

    /// 预览里的水印：和导出共用 `WatermarkPainter`（画布 = 选区，视图坐标 / 点）
    func drawWatermarkOverlay() {
        guard let watermark, let context = NSGraphicsContext.current?.cgContext,
              SelectionGeometry.isValid(selection) else { return }
        WatermarkPainter.draw(watermark,
                              in: context,
                              canvas: selection,
                              images: SelectionView.watermarkImageLoader)
    }

    private func syncChromeLayer(hasHighlight: Bool, passive: Bool, scale: CGFloat) {
        guard !passive, let box = chromeContentBounds(hasHighlight: hasHighlight), !box.isEmpty else {
            overlayLayer.isHidden = true
            overlayLayer.contents = nil
            chromeLayerRenderKey = nil
            return
        }
        let sizeBadge = sizeBadgePayload()
        let transformBadge = transformBadgePayload()
        let magnifier = magnifierRender()
        let operationHint = operationHintPayload()
        let key = ChromeLayerRenderKey(
            box: box, scale: scale, bounds: bounds, selection: selection,
            hasHighlight: hasHighlight, recordingPicker: isRecordingPicker,
            hidesMeasuringChrome: hidesMeasuringChrome,
            toolbarHiddenByDrag: toolbarHiddenByDrag,
            activeTool: session.activeTool,
            selectedAnnotationIDs: session.selectedAnnotationIDs,
            showsAttributes: session.showsAttributes,
            styleKind: styleKind(),
            style: currentStyle(),
            isMeasure: currentMeasureState(),
            textFontFamily: styleStore.textFontFamily,
            isPickerOpen: session.isPickerOpen,
            isWatermarkPanelOpen: watermarkPanel != nil,
            pickerHue: picker.hue,
            pickerSaturation: picker.saturation,
            pickerValue: picker.value,
            pickerRecentColors: session.isPickerOpen ? rankedPickerColors() : [],
            pickerStyleCombos: session.isPickerOpen ? rankedPickerStyleCombos() : [],
            hoveredToolbarItem: hoveredToolbarItem,
            canUndo: history.canUndo,
            canRedo: history.canRedo,
            isShortcutHelpVisible: isShortcutHelpVisible,
            shortcutToastText: shortcutToastText,
            operationHintText: operationHint?.attributed.string,
            operationHintFrame: operationHint?.frame,
            sizeBadgeText: sizeBadge?.attributed.string,
            sizeBadgeFrame: sizeBadge?.frame,
            transformBadgeText: transformBadge?.attributed.string,
            transformBadgeFrame: transformBadge?.frame,
            magnifierPanel: magnifier?.panel,
            magnifierPixelX: magnifier?.pixelX,
            magnifierPixelY: magnifier?.pixelY,
            magnifierSample: magnifier?.sample,
            magnifierCopied: magnifier?.copied,
            magnifierRegion: magnifier?.region,
            multiWindowModeControlVisible: multiWindowModeControlLayout() != nil,
            multiWindowOutputMode: multiWindowOutputMode
        )
        if chromeLayerRenderKey == key, !overlayLayer.isHidden { return }
        if let image = renderChromeBitmap(box: box, scale: scale, hasHighlight: hasHighlight) {
            overlayLayer.isHidden = false
            overlayLayer.frame = box
            overlayLayer.contents = image
            chromeLayerRenderKey = key
        } else {
            overlayLayer.isHidden = true
            overlayLayer.contents = nil
            chromeLayerRenderKey = nil
        }
    }

    private func syncTooltipLayer(hasHighlight: Bool, passive: Bool, scale: CGFloat) {
        guard hasHighlight, !passive, !isRecordingPicker, let payload = hoverTooltipPayload() else {
            tooltipLayer.isHidden = true
            tooltipLayer.contents = nil
            tooltipLayerRenderKey = nil
            return
        }
        let box = payload.frame.insetBy(dx: -2, dy: -2).intersection(bounds)
        guard !box.isEmpty else {
            tooltipLayer.isHidden = true
            tooltipLayer.contents = nil
            tooltipLayerRenderKey = nil
            return
        }
        let key = TooltipLayerRenderKey(text: payload.text.string, frame: payload.frame, bounds: bounds)
        if tooltipLayerRenderKey == key, !tooltipLayer.isHidden { return }
        if let image = renderBitmap(box: box, scale: scale, draw: drawHoverTooltip) {
            tooltipLayer.isHidden = false
            tooltipLayer.frame = box
            tooltipLayer.contents = image
            tooltipLayerRenderKey = key
        } else {
            tooltipLayer.isHidden = true
            tooltipLayer.contents = nil
            tooltipLayerRenderKey = nil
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
        case .rectangle(let r), .ellipse(let r), .redaction(let r, _):
            rect = r
        case .text(let r, _, _):
            rect = r
        case .arrow(let tail, let tip):
            rect = CGRect(x: min(tail.x, tip.x), y: min(tail.y, tip.y),
                          width: abs(tip.x - tail.x), height: abs(tip.y - tail.y))
            for head in AnnotationGeometry.arrowHeads(from: tail, to: tip, lineWidth: annotation.lineWidth,
                                                      style: annotation.lineStyle.arrowHead) {
                for point in [head.left, head.right, head.apex] {
                    rect = rect.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
                }
            }
        case .line(let start, let end):
            rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
            // 测量线的数值标签可能落在线的外侧：包围盒把标签（含刻度 / 手柄余量）一起算进去，
            // 否则叠加层位图会把它裁掉
            if let layout = MeasureAnnotation.labelLayout(for: annotation, pixelScale: measurePixelScale,
                                                         bounds: measureLabelBounds) {
                rect = rect.union(layout.hitRect)
            }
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

    /// 标注层要渲染的包围盒（只算标注 / 草稿 / 选中手柄；nil = 没有标注可画）
    func annotationContentBounds() -> CGRect? {
        guard !isRecordingPicker else { return nil }
        var union: CGRect?
        func add(_ rect: CGRect?) {
            guard let rect, !rect.isNull, rect.width > 0, rect.height > 0 else { return }
            union = union.map { $0.union(rect) } ?? rect
        }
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
        for index in selectedAnnotationIndices where annotations[index].id != editingID {
            add(annotationOverlayBounds(annotations[index], includeHandles: true))
        }
        guard let result = union else { return nil }
        return result.insetBy(dx: -2, dy: -2).intersection(bounds)
    }

    /// chrome 层（工具栏 / 色盘 / 放大镜 / 角标 / toast / 速查）的包围盒（nil = 不需要）
    func chromeContentBounds(hasHighlight: Bool) -> CGRect? {
        var union: CGRect?
        func add(_ rect: CGRect?) {
            guard let rect, !rect.isNull, rect.width > 0, rect.height > 0 else { return }
            union = union.map { $0.union(rect) } ?? rect
        }
        if !hasHighlight {
            add(magnifierRender()?.panel)
            add(shortcutToastPayload()?.frame)
            add(operationHintPayload()?.frame)
            add(multiWindowModeControlLayout()?.frame)
            if isShortcutHelpVisible {
                add(ShortcutHelpLayoutBuilder.layout(in: bounds).panel)
            }
        } else {
            add(sizeBadgePayload()?.frame)
            add(transformBadgePayload()?.frame)
            if !isRecordingPicker {
                if let layout = toolbarLayout() { add(layout.frame) }
                if let picker = pickerLayout() { add(picker.frame) }
            }
            add(multiWindowModeControlLayout()?.frame)
            add(magnifierRender()?.panel)
            add(operationHintPayload()?.frame)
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

    /// chrome 层的绘制（标注在 annotationLayer 里单独画，不在这里）
    func renderChromeBitmap(box: CGRect, scale: CGFloat, hasHighlight: Bool) -> CGImage? {
        renderBitmap(box: box, scale: scale) {
            if !hasHighlight {
                drawOperationHint()
                drawMultiWindowModeControl()
                drawMagnifier()
                drawShortcutToast()
                if isShortcutHelpVisible { drawShortcutHelp() }
                return
            }
            drawOperationHint()
            drawSizeBadge()
            drawTransformBadge()
            drawMultiWindowModeControl()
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
                    redactionStyle: currentRedactionStyle(),
                    isMeasure: currentMeasureState(),
                    isPickerOpen: session.isPickerOpen,
                    isWatermarkPanelOpen: watermarkPanel != nil,
                    textFontFamily: styleStore.textFontFamily,
                    hoveredItem: hoveredToolbarItem
                )
                SelectionToolbarPainter.drawToolbar(layout, tools: annotationTools, colors: annotationColors, state: state)
            }
            if let layout = pickerLayout() {
                SelectionToolbarPainter.drawPicker(layout, hue: picker.hue, saturation: picker.saturation,
                                                   value: picker.value,
                                                   recentColors: rankedPickerColors(),
                                                   styleCombos: rankedPickerStyleCombos(),
                                                   presets: PickerPresetPalette.colors,
                                                   currentColor: currentStyle().color)
            }
            drawMagnifier()
            drawShortcutToast()
            if isShortcutHelpVisible { drawShortcutHelp() }
        }
    }

    /// 离屏叠加层位图该用的色域：跟随视图所在窗口的色域（= CA 合成这块窗口内容时解释图层内容的色域）。
    ///
    /// 为什么不能写死 sRGB（`fe6cff4` 之后的回归）：遮罩窗口的色域现在跟随所在屏的显示器 ICC 色域
    /// （`MaskWindow.colorSpace = screen.colorSpace`）。窗口色域 ≠ 位图色域时，CoreAnimation 在
    /// `Layer::prepare_contents` 里会为色域转换把整幅位图复制一份（`CA::Render::copy_image` →
    /// `CGContextDrawImage`，见 malloc_history）——遮罩里一拖出选区就有 chrome 层位图（工具栏那块
    /// 约 2240×1296@2x），于是 `Malloc Large (empty)` 多 11.6MB、拖选峰值多 ~33MB、Esc 后残留多 ~11MB。
    /// 直接按窗口色域画，CA 拿到的位图与窗口同色域 → 不做转换、零拷贝合成；颜色由 CG 的色彩管理
    /// 从 sRGB 换算到窗口色域，观感与「sRGB 位图 → CA 转换」等价。历史编辑窗口（普通 NSWindow，
    /// 默认色域 = 所在屏色域）也按同一口径走，不受影响。
    /// 取不到窗色域（视图还没进窗口等）、色域不是 RGB、或建不出 8 位 RGBA context 时回退 sRGB。
    static func overlayBitmapColorSpace(for window: NSWindow?) -> CGColorSpace {
        let windowSpace = window?.colorSpace?.cgColorSpace ?? window?.screen?.colorSpace?.cgColorSpace
        if let windowSpace, windowSpace.model == .rgb, windowSpace.numberOfComponents == 3 {
            return windowSpace
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// 按给定色域建一块 8 位预乘 RGBA 离屏位图 context；非常规色域建不出来时回退 sRGB
    static func makeOverlayBitmapContext(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        func make(_ space: CGColorSpace) -> CGContext? {
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        if let ctx = make(colorSpace) { return ctx }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return make(sRGB)
    }

    /// 把局部内容画进一块按 box 裁剪的离屏位图（box 为视图坐标，scale 为 backing scale）
    func renderBitmap(box: CGRect, scale: CGFloat, draw: () -> Void) -> CGImage? {
        let pixelWidth = max(Int((box.width * scale).rounded(.up)), 1)
        let pixelHeight = max(Int((box.height * scale).rounded(.up)), 1)
        let space = Self.overlayBitmapColorSpace(for: window)
        guard let ctx = Self.makeOverlayBitmapContext(width: pixelWidth, height: pixelHeight, colorSpace: space) else {
            return nil
        }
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
        // 画布范围（测量标签贴边翻转 / 夹取用）：与命中判定、导出裁切同一份口径
        let canvas = measureLabelBounds
        // 正在原位重编辑的文本先不画（下面盖着 NSTextView，免得旧字透出来）
        let editingID = textEditing.editingAnnotationID
        let visible = editingID == nil
            ? annotations
            : annotations.filter { $0.id != editingID }
        AnnotationPainter.draw(visible, mosaic: mosaic, bounds: canvas, in: context)
        if let draft = drag.draftAnnotation {
            AnnotationPainter.draw(draft, mosaic: mosaic, bounds: canvas, in: context)
        }
        let selected = selectedAnnotationIndices.filter { annotations[$0].id != editingID }
        if selected.count == 1 {
            drawAnnotationHandles(for: annotations[selected[0]])
        } else if selected.count > 1 {
            for index in selected {
                drawAnnotationSelectionOutline(for: annotations[index])
            }
        }
    }

    // MARK: - 关窗前摘掉图层位图

    /// 关遮罩前把各图层挂的位图内容摘掉（底图 = 整屏冻结图；标注 / 水印 / 叠加层 / 气泡各一块离屏位图）。
    /// 窗口紧接着就关闭（`close()` + `contentView = nil`），不需要再显示；提前置空能让这些 CGImage
    /// 在关窗那一拍就没人引用，不用等 AppKit 拆窗口。渲染键一并清掉，图层树若被复用会重新填充。
    func releaseLayerContents() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseLayer.contents = nil
        annotationLayer.contents = nil
        watermarkLayer.contents = nil
        overlayLayer.contents = nil
        tooltipLayer.contents = nil
        for shape in [dimLayer, windowHighlightLayer, multiBorderLayer, crosshairLayer, guidesLayer,
                      selectionBorderLayer, handlesFillLayer, handlesStrokeLayer, passiveBorderLayer] {
            shape.path = nil
        }
        vectorLayerKeys = nil
        annotationLayerRenderKey = nil
        watermarkLayerRenderKey = nil
        chromeLayerRenderKey = nil
        tooltipLayerRenderKey = nil
        CATransaction.commit()
        // 立即提交给渲染服务器：位图不留在待提交事务里
        CATransaction.flush()
    }
}
