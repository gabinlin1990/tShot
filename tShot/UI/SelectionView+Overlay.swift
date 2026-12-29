import Cocoa

/// 带排版文本与 frame 的叠加层 payload（统一缓存形态）
struct BadgePayload {
    let attributed: NSAttributedString
    let frame: CGRect
}

/// 底部常驻操作提示的渲染载荷：整条 attributed（`.string` = 纯文本，画布缓存键 / 无障碍用）+ 面板 frame +
/// 分段（普通文字 / 键帽；键帽单独画圆角块）。整条宽度超屏时 `runs` 为空，退化回整条截断文字。
struct OperationHintPayload {
    struct Run {
        let attributed: NSAttributedString
        let rect: CGRect
        let isKey: Bool
    }
    let attributed: NSAttributedString
    let frame: CGRect
    let runs: [Run]
}

/// 放大镜渲染缓存键：这些输入不变时 `magnifierRender()` 结果不变（一次同步里包围盒 / 绘制只算一次）
struct MagnifierRenderCacheKey: Equatable {
    let cursorPoint: CGPoint?
    let bounds: CGRect
    let isDragging: Bool
    let isTextEditing: Bool
    let isPickerOpen: Bool
    let toolbarFrame: CGRect?
    let pickerFrame: CGRect?
    let isSelectionSettled: Bool
    let copiedFlashActive: Bool
    /// 生效深浅 + 辅助功能显示选项（换外观后信息行配色要重算）
    let appearance: String
}

struct SizeBadgeCacheKey: Equatable {
    let selection: CGRect
    let bounds: CGRect
    let scale: CGFloat
    let recordingPicker: Bool
    let hidesMeasuringChrome: Bool
    let toolbarFrame: CGRect?
    /// 拖框越出本屏时的跨屏提示（随设置 / 是否越屏变化）
    let crossScreenHint: String?
    /// 选区定下来后是否显示常驻分辨率角标（速查浮层 / 文字 / 数值编辑打开时让位）
    let showsResolutionBadge: Bool
    /// 复制分辨率的当前快捷键显示串（改键后角标上的提示跟着变）
    let copyResolutionShortcut: String?
    /// 生效深浅 + 辅助功能显示选项（换外观后文字配色要重算）
    let appearance: String
}

struct TransformBadgeCacheKey: Equatable {
    let selection: CGRect
    let bounds: CGRect
    let outputTransform: OutputTransform
    let recordingPicker: Bool
    let passive: Bool
    /// 生效深浅 + 辅助功能显示选项（换外观后文字配色要重算）
    let appearance: String
}

// 选区体验打磨（AppKit 侧）：窗口吸附与高亮 / 十字线 / 实时尺寸角标 / 放大镜取色 / 光标形状。
// 纯计算都在 SelectionSnap / ColorMagnifier / SelectionCursor / SelectionOverlayLayout 里（有单测）。
extension SelectionView {
    // MARK: - 候选窗口（吸附来源 + 悬停高亮）

    /// 遮罩上屏后**延后一拍**抓候选窗口（吸附 + 悬停高亮来源）：不在 `presentMask` 同步链里调
    /// `CGWindowListCopyWindowInfo`（首次冷调 ~20ms 会推迟遮罩出现），`DispatchQueue.main.async`
    /// 排到遮罩上屏之后的下一拍再查；只排一次（已排期 / 已加载不重复排）
    func scheduleWindowCandidatesLoad() {
        if isDocumentEditor {
            refreshWindowCandidates()   // 文档编辑窗口：立刻标记已加载（空候选），不查窗口列表
            return
        }
        guard let token = windowCandidatesLoad.schedule() else { return }
        enqueueWindowCandidatesLoad(token: token)
    }

    /// 参数变了（录屏选区切换 `isRecordingPicker` → 候选是否含自家窗口）时重新排期一次：
    /// 作废之前排期中的回调，仍然延后到下一拍抓（不退回同步查询）
    func scheduleWindowCandidatesReload() {
        if isDocumentEditor {
            refreshWindowCandidates()
            return
        }
        let token = windowCandidatesLoad.reschedule()
        enqueueWindowCandidatesLoad(token: token)
    }

    private func enqueueWindowCandidatesLoad(token: Int) {
        DispatchQueue.main.async { [weak self] in
            // 回调真正开查前先确认票号仍有效：遮罩已关 / 已被同步兜底或重排顶替 → 直接丢弃，不白查
            guard let self, self.windowCandidatesLoad.accepts(token) else { return }
            self.performWindowCandidatesLoad(token: token)
        }
    }

    /// 立即同步抓一次候选窗口（鼠标事件比延迟回调先到时的兜底；也会作废排期中的延迟回调）
    func refreshWindowCandidates() {
        // 历史编辑窗口不是全屏遮罩：不抓桌面窗口候选（不吸附 / 不高亮），只保留画布边界吸附
        if isDocumentEditor {
            windowCandidatesLoad.markLoaded()
            windowCandidates = []
            windowFrames = []
            return
        }
        // 已经加载过（结果缓存）就不重复查
        guard let token = windowCandidatesLoad.beginImmediate() else { return }
        performWindowCandidatesLoad(token: token)
    }

    /// 关遮罩 / 视图离窗：作废还没跑的回调（迟到的结果直接丢弃）
    func cancelWindowCandidatesLoad() {
        windowCandidatesLoad.cancel()
    }

    /// 真正读窗口列表并写缓存：读取失败 / 无候选时为空数组，同样标记已加载（失败降级，不反复重试）
    private func performWindowCandidatesLoad(token: Int) {
        // 截图遮罩：自家普通窗口（设置 / 历史等）也在冻结画面里，吸附候选要包含它们；
        // 录屏选区：冻结图排除自家窗口（避免把控制条等录进去），候选也排除。
        let candidates = WindowCandidateProvider.candidateWindows(in: self, includeOwnWindows: !isRecordingPicker)
        // 票号已过期（被取消 / 被顶替）：丢弃这次结果，不覆盖更新的值
        guard windowCandidatesLoad.complete(token) else { return }
        windowCandidates = candidates
        windowFrames = candidates.map(\.viewFrame)
    }

    /// 吸附候选 = 窗口边 + 屏幕（视图）四边。候选很少，每次现算即可
    func snapCandidates() -> SelectionSnap.Candidates {
        var rects = windowFrames
        rects.append(bounds)
        return SelectionSnap.Candidates.make(fromRects: rects)
    }

    /// 光标下的候选窗口 → 高亮框。
    /// 只在「没在拖动、且还没定下选区（或正在 Shift 多窗口点选）」时高亮：
    /// 单击窗口 / 拖框一旦定下选区，就退出选窗口的吸附预览
    /// （否则蓝框会和选区边框叠在一起，看起来还停在吸附态）。
    func updateHighlightedWindow(at point: CGPoint?) {
        let canHighlight = selection.isNull || isMultiWindowPicking
        guard case .none = drag.mode, canHighlight, let point else {
            if highlightedWindow != nil { highlightedWindow = nil }
            return
        }
        let frame = WindowCandidateProvider.topmostFrame(at: point, in: windowFrames)
        if frame != highlightedWindow { highlightedWindow = frame }
    }

    // MARK: - 吸附（建框 / 移动 / 拉伸都走这里）

    /// 建框：当前鼠标点吸附到窗口边 / 屏幕边 / 角；起点保持按下位置（不被边缘拽走）
    /// `centered` = 按住 Control：以起点为圆心向两侧等量扩展（可和 `constrainSquare` 叠加）
    func snappedCreateRect(from anchor: CGPoint, to point: CGPoint, snapping: Bool = true,
                           constrainSquare: Bool = false, centered: Bool = false) -> CGRect {
        SelectionSnap.rect(from: anchor, to: point, candidates: snapping ? snapCandidates() : .empty,
                           constrainSquare: constrainSquare, centered: centered)
    }

    /// 移动选区：整块吸附（任一条边贴近候选就对齐）
    func snappedMovedRect(to point: CGPoint, grabOffset: CGPoint, snapping: Bool = true) -> CGRect {
        SelectionSnap.moved(rect: selection, to: point, grabOffset: grabOffset,
                            bounds: bounds, candidates: snapping ? snapCandidates() : .empty)
    }

    /// 拉伸选区：只吸附被拖动的那些边；`proportional`（按住 Shift）锁宽高比
    func snappedResizedRect(_ handle: SelectionGeometry.Handle, to point: CGPoint, snapping: Bool = true,
                            proportional: Bool = false) -> CGRect {
        SelectionSnap.resized(base: drag.resizeBaseRect, handle: handle, to: point,
                              candidates: snapping ? snapCandidates() : .empty, bounds: bounds,
                              proportional: proportional)
    }

    /// 跨屏拉伸：只吸附被拖动的边，但不夹回本屏（允许选区越过屏幕边缘伸到相邻屏）；
    /// `proportional`（按住 Shift）同样锁宽高比
    func snappedResizedRectCrossScreen(_ handle: SelectionGeometry.Handle, to point: CGPoint,
                                       snapping: Bool = true, proportional: Bool = false) -> CGRect {
        let snapped = SelectionSnap.snapDraggedPoint(point, handle: handle,
                                                     candidates: snapping ? snapCandidates() : .empty,
                                                     base: drag.resizeBaseRect)
        return SelectionGeometry.resized(base: drag.resizeBaseRect, handle: handle, to: snapped,
                                         proportional: proportional)
    }

    /// 记下当前选区贴住的候选边（拖动时画一条淡蓝参考线，明确"吸到了"）。
    /// 边要同时满足坐标贴住 + 垂向跨度与选区有交叠，被遮挡窗口 / 远处窗口的边不会亮参考线。
    func updateSnapGuides(for rect: CGRect, snapping: Bool = true) {
        guard snapping else { clearSnapGuides(); return }
        let candidates = snapCandidates()
        let ySpan = rect.minY...rect.maxY
        let xSpan = rect.minX...rect.maxX
        snapGuideX = [rect.minX, rect.maxX].first { edge in
            candidates.verticals.contains { abs($0.coordinate - edge) < 0.5 && $0.covers(ySpan, tolerance: 0.5) }
        }
        snapGuideY = [rect.minY, rect.maxY].first { edge in
            candidates.horizontals.contains { abs($0.coordinate - edge) < 0.5 && $0.covers(xSpan, tolerance: 0.5) }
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
        guard textEditor == nil, numericEditor == nil, case .none = drag.mode else { return }
        // 多窗口出图方式选择条：按钮上给箭头
        if let layout = multiWindowModeControlLayout(), layout.frame.contains(point) {
            SelectionCursor.apply(.arrow)
            return
        }
        // Shift 多窗口点选：只做点选，给箭头（不给十字 / 抓手）
        if isMultiWindowPicking {
            SelectionCursor.apply(.arrow)
            return
        }
        let shape = SelectionCursor.shape(at: point, selection: selection, annotations: annotations,
                                          selectedAnnotationIndex: selectedAnnotationIndex,
                                          activeTool: session.activeTool,
                                          isOverToolbar: isOverToolbarOrPicker(point),
                                          locksSelectionGeometry: multiWindowSelection != nil,
                                          measure: measureHitContext())
        SelectionCursor.apply(shape)
    }

    /// 拖动中的光标：拉框 / 画标注 → 十字；移动 → 闭手；手柄 → 对应方向的拉伸
    func applyDraggingCursor(for dragMode: SelectionDragState.Mode) {
        switch dragMode {
        case .creating, .drawingAnnotation, .erasing:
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
        let pixel = ColorMagnifier.pixelCoordinate(viewPoint: point, viewSize: bounds.size,
                                                   imageSize: snapshot.pixelSize)
        guard let sample = snapshot.sample(atPixel: pixel) else { return nil }
        return (pixel: pixel, sample: sample)
    }

    /// 放大镜显示条件：拖动 / 输入文本 / 色盘打开 / 悬停工具栏时都不显示
    func magnifierVisibility() -> ColorMagnifier.Visibility {
        guard let cursor = cursorPoint else { return ColorMagnifier.Visibility(isCursorInside: false) }
        let dragging = drag.mode != .none
        return ColorMagnifier.Visibility(
            isCursorInside: bounds.contains(cursor),
            isDragging: dragging,
            isTextEditing: textEditor != nil || numericEditor != nil,
            isPickerOpen: session.isPickerOpen,
            isOverToolbar: (toolbarLayout()?.frame.contains(cursor) ?? false),
            isOverPicker: pickerLayout()?.frame.contains(cursor) ?? false,
            isSelectionSettled: hidesMeasuringChrome
        )
    }

    /// 「已复制」提示是否还在闪（复制后 0.9s 内）
    var isCopiedFlashActive: Bool {
        guard let until = magnifierCopiedUntil else { return false }
        return until > Date()
    }

    func magnifierInfoText(pixelX: Int, pixelY: Int, colorText: String, copied: Bool) -> NSAttributedString {
        let palette = PanelStyle.currentPalette
        let color: NSColor = copied
            ? (palette.isDark ? NSColor(srgbRed: 0.35, green: 0.92, blue: 0.52, alpha: 1)
                              : NSColor(srgbRed: 0.08, green: 0.52, blue: 0.24, alpha: 1))
            : palette.textPrimary.withAlphaComponent(0.92)
        let text = copied
            ? L10n.t("已复制 %@", "Copied %@", String(describing: (colorText)))
            : "\(pixelX), \(pixelY)   \(colorText)"
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: SelectionView.magnifierInfoFont,
            .foregroundColor: color
        ])
        // 取色时给个操作提示：按「复制颜色」快捷键把当前像素色值拷到剪贴板（录制选区时该键被屏蔽，不提示）
        if !copied && !isRecordingPicker {
            let key = SelectionShortcuts.displayString(for: .copyColor)
            result.append(NSAttributedString(string: "   " + L10n.t("按 %@ 复制", "Press %@ to copy", String(describing: (key))),
                                             attributes: [
                .font: SelectionView.magnifierInfoFont,
                .foregroundColor: palette.isDark ? NSColor(white: 1, alpha: 0.55)
                                                 : NSColor(calibratedWhite: 0, alpha: 0.60)
            ]))
        }
        return result
    }

    func magnifierRender() -> MagnifierRender? {
        let key = MagnifierRenderCacheKey(
            cursorPoint: cursorPoint,
            bounds: bounds,
            isDragging: drag.mode != .none,
            isTextEditing: textEditor != nil || numericEditor != nil,
            isPickerOpen: session.isPickerOpen,
            toolbarFrame: toolbarLayout()?.frame,
            pickerFrame: pickerLayout()?.frame,
            isSelectionSettled: hidesMeasuringChrome,
            copiedFlashActive: isCopiedFlashActive,
            appearance: PanelStyle.appearanceKey
        )
        if let cachedKey = magnifierCacheKey, cachedKey == key {
            return magnifierCacheValue
        }
        let render = computeMagnifierRender()
        magnifierCacheKey = key
        magnifierCacheValue = render
        return render
    }

    private func computeMagnifierRender() -> MagnifierRender? {
        guard let cursor = cursorPoint,
              ColorMagnifier.shouldShow(magnifierVisibility()),
              let picked = colorSample(atViewPoint: cursor) else { return nil }

        let colorText = copyFormat.string(for: picked.sample)
        let copied = isCopiedFlashActive
        let plain = magnifierInfoText(pixelX: picked.pixel.x, pixelY: picked.pixel.y, colorText: colorText, copied: false)
        let flash = magnifierInfoText(pixelX: picked.pixel.x, pixelY: picked.pixel.y, colorText: colorText, copied: true)
        // 面板宽度按两种文案里较宽的那个算，切换「已复制」时面板不跳
        let infoWidth = max(plain.size().width, flash.size().width) + SelectionView.magnifierSwatchWidth
        let size = ColorMagnifier.panelSize(infoWidth: infoWidth)
        let panel = ColorMagnifier.panelFrame(cursor: cursor, panelSize: size, bounds: bounds)
        return MagnifierRender(
            panel: panel,
            lens: ColorMagnifier.lensRect(in: panel),
            info: ColorMagnifier.infoRect(in: panel),
            region: ColorMagnifier.zoomRegion(imageSize: snapshot.pixelSize, center: picked.pixel),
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

    /// 按 `C`：把光标下那个像素的颜色按当前取色格式（HEX / RGB / HSL）复制到剪贴板，
    /// 记进最近取色历史，并让放大镜闪一下。
    /// 返回 false 表示光标下没有可取的颜色（由调用方给轻提示 / beep）。
    @discardableResult
    func copyColorUnderCursor() -> Bool {
        guard let cursor = currentCursorPoint(), let picked = colorSample(atViewPoint: cursor) else {
            return false
        }
        let colorText = copyFormat.string(for: picked.sample)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(colorText, forType: .string)
        RecentColorStore.record(picked.sample)

        magnifierCopiedUntil = Date().addingTimeInterval(ColorMagnifier.copyFlashDuration)
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + ColorMagnifier.copyFlashDuration) { [weak self] in
            self?.magnifierCopiedUntil = nil
            self?.needsDisplay = true
        }
        announceAccessibility(AccessibilityLabels.colorCopied(colorText))
        return true
    }

    // MARK: - 绘制（矢量装饰走 CALayer；这里只剩离屏叠加层里的小部件）

    /// 光标所在窗口的候选高亮：蓝色细框 + 轻微外发光（矢量层，见 SelectionView+Layers）
    static let windowHighlightColor = NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: 1)

    /// 十字线 / 吸附参考线颜色（矢量层用）
    static let crosshairColor = NSColor(white: 1, alpha: 0.42)
    static let snapGuideColor = NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: 0.7)

    /// 尺寸角标的文案与位置（绘制与叠加层包围盒共用，避免两处口径漂移）
    func sizeBadgePayload() -> (attributed: NSAttributedString, frame: CGRect)? {
        let badgeVisible = showsResolutionBadge
        let key = SizeBadgeCacheKey(
            selection: selection,
            bounds: bounds,
            scale: window?.backingScaleFactor ?? 2,
            recordingPicker: isRecordingPicker,
            hidesMeasuringChrome: hidesMeasuringChrome,
            toolbarFrame: toolbarLayout()?.frame,
            crossScreenHint: sizeBadgeCrossScreenHint(),
            showsResolutionBadge: badgeVisible,
            copyResolutionShortcut: badgeVisible ? SelectionShortcuts.displayString(for: .copyResolution) : nil,
            appearance: PanelStyle.appearanceKey
        )
        if let cachedKey = sizeBadgeCacheKey, cachedKey == key {
            return sizeBadgeCacheValue.map { ($0.attributed, $0.frame) }
        }
        let payload = computeSizeBadgePayload()
        sizeBadgeCacheKey = key
        sizeBadgeCacheValue = payload
        return payload.map { ($0.attributed, $0.frame) }
    }

    /// 拖框越过本屏边缘时的跨屏提示（仅普通截图选区；录屏 / 全局 OCR 不显示）：
    /// 设置开 → 松手自动保留；设置关 → 松手时按住 ⌘ 临时保留。
    func sizeBadgeCrossScreenHint() -> String? {
        guard !isRecordingPicker, !autoOCROnRelease, SelectionGeometry.isValid(selection) else { return nil }
        let slop: CGFloat = 0.5
        let crosses = selection.minX < bounds.minX - slop || selection.maxX > bounds.maxX + slop
            || selection.minY < bounds.minY - slop || selection.maxY > bounds.maxY + slop
        guard crosses else { return nil }
        if OutputPreferencesStore.load().crossScreenCaptureEnabled {
            return L10n.t(" · 松手保留跨屏（可到另一块屏再选一个区域）",
                          " · Keeps other screens on release (drag another region on another display)")
        }
        return L10n.t(" · 按住 ⌘ 松手保留跨屏",
                      " · Hold ⌘ while releasing to keep other screens")
    }

    /// 选区定下来后常驻显示的「分辨率角标」（可点 / 快捷键复制）是否显示：
    /// 录制选区、被动跨屏、历史编辑窗口、多窗口点选、全局 OCR 自动识别、速查浮层 / 文字 / 数值编辑期间不显示。
    var showsResolutionBadge: Bool {
        guard !isRecordingPicker, !isPassiveCrossScreen, !isDocumentEditor, !autoOCROnRelease else { return false }
        guard !isMultiWindowPicking, multiWindowSelection == nil else { return false }
        guard !isShortcutHelpVisible, textEditor == nil, numericEditor == nil else { return false }
        return hidesMeasuringChrome
    }

    private func computeSizeBadgePayload() -> BadgePayload? {
        guard SelectionGeometry.isValid(selection) else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        let sizeText = SelectionResolution.text(width: selection.width, height: selection.height, scale: scale) ?? "0 × 0"
        var text: String
        if isRecordingPicker {
            let confirm = SelectionShortcuts.displayString(for: .confirm)
            let cancel = SelectionShortcuts.displayString(for: .cancel)
            text = L10n.t("%@ · %@ 开始录制 · %@ 取消", "%@ · %@ to record · %@ to cancel", String(describing: (sizeText)), String(describing: (confirm)), String(describing: (cancel)))
        } else if showsResolutionBadge {
            // 选区定下来：常驻分辨率角标「1920 × 1080 · ⇧⌘C 复制」（点角标或按快捷键复制）
            let shortcut = SelectionShortcuts.displayString(for: .copyResolution)
            text = L10n.t("%@ · %@ 复制", "%@ · %@ to copy", String(describing: (sizeText)), String(describing: (shortcut)))
        } else {
            // 拖框 / 移动 / 拉伸时实时的尺寸角标；其余情形（定下来但不显示分辨率角标）不显示
            guard !hidesMeasuringChrome else { return nil }
            text = sizeText + (sizeBadgeCrossScreenHint() ?? "")
        }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: PanelStyle.currentPalette.textPrimary
        ])
        let textSize = attributed.size()
        let avoiding = isRecordingPicker ? nil : toolbarLayout()?.frame
        let frame = SelectionOverlayLayout.sizeBadgeFrame(textSize: textSize, selection: selection,
                                                        bounds: bounds, avoiding: avoiding)
        return BadgePayload(attributed: attributed, frame: frame)
    }

    /// 当前选区像素分辨率文本（与尺寸角标同口径：「1920 × 1080」）；无效选区 → nil
    func selectionResolutionText() -> String? {
        guard SelectionGeometry.isValid(selection) else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        return SelectionResolution.text(width: selection.width, height: selection.height, scale: scale)
    }

    /// 复制选区分辨率到剪贴板（快捷键「复制分辨率」/ 点分辨率角标共用）：写剪贴板 + 顶部轻提示 + VoiceOver 播报
    @discardableResult
    func copySelectionResolution() -> Bool {
        guard let text = selectionResolutionText() else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showShortcutToast(L10n.t("已复制分辨率 %@", "Resolution copied: %@", String(describing: (text))))
        return true
    }

    /// 实时尺寸角标：深色圆角小标签「W × H」（像素），拖框 / 移动 / 拉伸时实时更新；
    /// 选区定下来后常驻显示「W × H · 快捷键 复制」的分辨率角标
    func drawSizeBadge() {
        guard let payload = sizeBadgePayload() else { return }
        let palette = PanelStyle.currentPalette
        let frame = payload.frame
        let textSize = payload.attributed.size()
        let path = PanelStyle.panelPath(in: frame, cornerRadius: 6, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        path.fill()
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
        payload.attributed.draw(at: CGPoint(x: frame.midX - textSize.width / 2,
                                            y: frame.midY - textSize.height / 2))
    }

    // MARK: - 整图变换状态角标（旋转 / 翻转）

    /// 变换角标的文案与位置（绘制与叠加层包围盒共用，避免两处口径漂移）。
    /// 没有变换 / 录制选区 / 被动跨屏高亮视图都不显示。
    func transformBadgePayload() -> (attributed: NSAttributedString, frame: CGRect)? {
        let key = TransformBadgeCacheKey(
            selection: selection,
            bounds: bounds,
            outputTransform: outputTransform,
            recordingPicker: isRecordingPicker,
            passive: isPassiveCrossScreen,
            appearance: PanelStyle.appearanceKey
        )
        if let cachedKey = transformBadgeCacheKey, cachedKey == key {
            return transformBadgeCacheValue.map { ($0.attributed, $0.frame) }
        }
        let payload = computeTransformBadgePayload()
        transformBadgeCacheKey = key
        transformBadgeCacheValue = payload
        return payload.map { ($0.attributed, $0.frame) }
    }

    private func computeTransformBadgePayload() -> BadgePayload? {
        guard !isRecordingPicker, !isPassiveCrossScreen,
              SelectionGeometry.isValid(selection),
              let text = outputTransform.badgeText else { return nil }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: PanelStyle.currentPalette.textOnAccentColor
        ])
        let frame = SelectionOverlayLayout.transformBadgeFrame(textSize: attributed.size(),
                                                              selection: selection, bounds: bounds)
        return BadgePayload(attributed: attributed, frame: frame)
    }

    /// 变换角标：蓝底小胶囊贴在选区左上角内侧，提示「导出会旋转 / 翻转」
    func drawTransformBadge() {
        guard let payload = transformBadgePayload() else { return }
        let palette = PanelStyle.currentPalette
        let frame = payload.frame
        let textSize = payload.attributed.size()
        let opaque = palette.options.reduceTransparency || palette.options.increaseContrast
        let path = PanelStyle.panelPath(in: frame, cornerRadius: 6, borderWidth: palette.borderWidth)
        NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: opaque ? 1.0 : 0.94).setFill()
        path.fill()
        NSColor(white: 1, alpha: palette.options.increaseContrast ? 0.95 : 0.26).setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
        payload.attributed.draw(at: CGPoint(x: frame.midX - textSize.width / 2,
                                            y: frame.midY - textSize.height / 2))
    }

    /// 放大镜：冻结截图的像素块最近邻放大 + 网格线 + 坐标 / hex 一行
    /// 放大镜：冻结截图的像素块最近邻放大 + 网格线 + 坐标 / 色值（按当前取色格式）一行
    func drawMagnifier() {
        guard let render = magnifierRender() else { return }

        // 面板：统一面板配色（复制成功时描边变绿；Increase Contrast 加深边框）
        let palette = PanelStyle.currentPalette
        let panelPath = PanelStyle.panelPath(in: render.panel, cornerRadius: 7, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        panelPath.fill()
        let borderColor = render.copied
            ? palette.successColor
            : palette.borderColor
        borderColor.setStroke()
        panelPath.lineWidth = max(render.copied ? 1.5 : 1, palette.borderWidth)
        panelPath.stroke()

        // 镜片：抠出取样像素块，最近邻（.none）放大到一格一像素，再叠网格线与中心像素框
        // （镜片裁成圆角方形，和圆角面板呼应）
        let columns = Int(render.region.width)
        let rows = Int(render.region.height)
        if columns > 0, rows > 0, let crop = snapshot.croppedImage(pixelRect: render.region) {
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

        // 信息行：颜色小方块 + 坐标 / 色值（复制成功时换成绿色「已复制 <色值>」）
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
