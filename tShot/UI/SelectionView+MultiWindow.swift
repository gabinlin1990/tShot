import Cocoa

// 多窗口截图（iShot 式）的视图侧状态与交互：
// - 按住 Shift 进入点选（点窗口切换选中、点桌面空白处切换壁纸底板）；
// - 松开 Shift 定稿（`selection` = 画布并集 / 整屏，锁住几何，只允许标注）；
// - 选中的窗口各自独立抓完整图后按网格平铺，或按实际遮罩从冻结屏裁剪（见 `MultiWindowCapture` / `MultiWindowCompose` / CaptureFlowController）。

extension SelectionView {
    // MARK: - 坐标换算 / 渲染辅助

    /// 当前多窗口选区在视图里的选中窗口矩形（视图坐标，前 → 后）
    var multiWindowSelectedViewRects: [CGRect] {
        guard let selection = multiWindowSelection, let window else { return [] }
        return selection.windows.map { convert(window.convertFromScreen($0.frame), from: nil) }
    }

    /// 多窗口选区在视图里的画布矩形（视图坐标；没选东西 → nil）
    var multiWindowCanvasViewRect: CGRect? {
        guard let selection = multiWindowSelection, let canvas = selection.canvasRect else { return nil }
        return canvasRectInView(canvas)
    }

    /// 多窗口选区的边框矩形：选中窗口各自描边；选了桌面底板时再描整屏边界（提示整屏入画）
    var multiWindowBorderRects: [CGRect] {
        guard let selection = multiWindowSelection else { return [] }
        var rects = multiWindowSelectedViewRects
        if selection.includesDesktop { rects.append(bounds) }
        return rects
    }

    /// 全局屏幕坐标 → 本视图坐标
    private func canvasRectInView(_ globalRect: CGRect) -> CGRect? {
        guard let window else { return nil }
        return convert(window.convertFromScreen(globalRect), from: nil)
    }

    /// 本视图铺满的那块屏的全局 frame（Cocoa 点）
    private func screenFrameGlobal() -> CGRect {
        guard let window else { return .null }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    private func multiWindowTarget(for candidate: WindowCandidateProvider.WindowCandidate) -> MultiWindowTarget {
        MultiWindowTarget(windowID: candidate.windowID,
                          fullFrame: candidate.fullGlobalFrame,
                          frame: candidate.globalFrame)
    }

    // MARK: - Shift 点选模式

    /// 按住 Shift：进入多窗口点选模式（只有「还没选区」或「已经是多窗口选区」才进；
    /// 普通选框按住 Shift 仍是正方形约束）。
    func beginMultiWindowPicking() {
        guard allowsMultiWindowPicking, !isPassiveCrossScreen, !isRecordingPicker, !autoOCROnRelease,
              !isDocumentEditor, !crossScreenSelectionBlocked else { return }
        guard textEditor == nil, numericEditor == nil, !session.isPickerOpen, !isShortcutHelpVisible else { return }
        guard multiWindowSelection != nil || selection.isNull else { return }
        if case .none = drag.mode {} else { return }
        guard !isMultiWindowPicking else { return }
        isMultiWindowPicking = true
        session.deselectAnnotation()
        clearHoverTooltip()
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        updateHighlightedWindow(at: cursorPoint)
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 松开 Shift：定稿多窗口选区（有效 → `selection` = 画布并集 / 整屏，锁几何、通知控制器预抓窗口图）；
    /// 没选任何窗口 / 桌面 → 清掉状态回到空选区。
    /// 注意：不在这里清标注 / 历史 / 整图变换 —— 只有 `toggleMultiWindow` 真的改了选中集合才清
    /// （避免误按一下 Shift 就把已画标注清空）。
    func endMultiWindowPicking() {
        acceptsMultiWindowPicking = true
        guard isMultiWindowPicking else { return }
        isMultiWindowPicking = false
        let hadMultiSelection = multiWindowSelection != nil
        if let multi = multiWindowSelection, !multi.isEmpty, let canvas = multiWindowCanvasViewRect {
            selection = canvas
            allowsCrossScreenSelection = false
            onSelectionSettled?(true, false)          // 释放其它屏遮罩（与单击选窗定稿同一套）
            onMultiWindowFinalized?(multi)
        } else {
            multiWindowSelection = nil
            selection = .null
            if hadMultiSelection {
                annotations.removeAll()
                history.reset()
                changeStartState = nil
                outputTransform = .identity
                session.deselectAnnotation()
                onMultiWindowSelectionChanged?(nil)
            }
        }
        highlightedWindow = nil
        if let point = cursorPoint {
            updateHighlightedWindow(at: point)
            updateHoverCursor(at: point)
        }
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// Shift 点选中的一次点击：命中窗口 → 切换该窗口选中；没命中（桌面空白）→ 切换壁纸底板。
    func toggleMultiWindow(at point: CGPoint) {
        let screenGlobal = screenFrameGlobal()
        guard SelectionGeometry.isValid(screenGlobal) else { return }
        if !windowCandidatesLoaded { refreshWindowCandidates() }
        var next = multiWindowSelection ?? MultiWindowSelection(screenFrame: screenGlobal)
        if let hit = windowCandidates.first(where: { $0.viewFrame.contains(point) }) {
            let targets = windowCandidates.map { multiWindowTarget(for: $0) }
            next.toggle(windowID: hit.windowID, candidates: targets)
        } else {
            next.toggleDesktop()
        }

        annotations.removeAll()
        history.reset()
        changeStartState = nil
        outputTransform = .identity
        session.deselectAnnotation()
        if next.isEmpty {
            multiWindowSelection = nil
            selection = .null
            onMultiWindowSelectionChanged?(nil)
        } else {
            multiWindowSelection = next
            selection = multiWindowCanvasViewRect ?? .null
            onMultiWindowSelectionChanged?(next)
        }
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// Shift + 拖动：按原行为拉正方形框，放弃多窗口点选（清掉窗口 / 桌面选择）。
    func cancelMultiWindowForRegionDrag() {
        let hadMultiSelection = multiWindowSelection != nil
        isMultiWindowPicking = false
        acceptsMultiWindowPicking = true
        multiWindowSelection = nil
        annotations.removeAll()
        history.reset()
        changeStartState = nil
        outputTransform = .identity
        session.deselectAnnotation()
        if hadMultiSelection { onMultiWindowSelectionChanged?(nil) }
        needsDisplay = true
    }

    // MARK: - 出图方式选择条（独立截图 / 按实际遮罩出图）

    /// 选择条显示时机：多窗口点选进行中（本屏可点选且在光标所在屏）或已有多窗口选区；
    /// 录屏选区 / 被动跨屏 / 全局 OCR 不显示。
    func multiWindowModeControlLayout() -> MultiWindowModeControlLayout? {
        guard !isRecordingPicker, !isPassiveCrossScreen, !autoOCROnRelease else { return nil }
        guard multiWindowSelection != nil || (isMultiWindowPicking && acceptsMultiWindowPicking
                                               && currentCursorPoint() != nil) else { return nil }
        return MultiWindowModeControlLayout.make(in: bounds)
    }

    /// 切换多窗口出图方式（独立截图 ↔ 按实际遮罩出图）
    func setMultiWindowOutputMode(_ mode: MultiWindowOutputMode) {
        guard multiWindowOutputMode != mode else { return }
        multiWindowOutputMode = mode
        needsDisplay = true
        announceAccessibility(L10n.t("多窗口出图方式：%@", "Multi-window output: %@", String(describing: (mode.title))))
    }

    /// 画顶部出图方式选择条（用当前 NSGraphicsContext，由叠加层离屏位图调用）
    func drawMultiWindowModeControl() {
        guard let layout = multiWindowModeControlLayout() else { return }
        let palette = PanelStyle.currentPalette
        let pill = PanelStyle.panelPath(in: layout.frame, cornerRadius: 8, borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        pill.fill()
        palette.borderColor.setStroke()
        pill.lineWidth = palette.borderWidth
        pill.stroke()

        for button in layout.buttons {
            let selected = button.mode == multiWindowOutputMode
            if selected {
                let fill = NSBezierPath(roundedRect: button.rect.insetBy(dx: 0.5, dy: 0.5),
                                        xRadius: 6, yRadius: 6)
                let opaque = palette.options.reduceTransparency || palette.options.increaseContrast
                NSColor(srgbRed: 0.20, green: 0.56, blue: 1.00, alpha: opaque ? 1.0 : 0.95).setFill()
                fill.fill()
                if palette.options.increaseContrast {
                    palette.textOnAccentColor.setStroke()
                    fill.lineWidth = 1
                    fill.stroke()
                }
            }
            let text = NSAttributedString(string: button.mode.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: selected ? .semibold : .regular),
                .foregroundColor: selected ? palette.textOnAccentColor : palette.textSecondary
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: button.rect.midX - size.width / 2,
                                  y: button.rect.midY - size.height / 2))
        }
    }
}
