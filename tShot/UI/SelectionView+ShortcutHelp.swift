import Cocoa

struct ToastCacheKey: Equatable {
    let text: String?
    let bounds: CGRect
    let appearance: String
}

struct TooltipPayloadCacheKey: Equatable {
    let content: SelectionTooltipState.Content?
    let bounds: CGRect
    let appearance: String
}

// 快捷键反馈（AppKit 侧）：不可用轻提示 toast、速查浮层、VoiceOver 播报入口。
// 纯几何 / 文案分别在 `SelectionOverlayLayout` / `AccessibilityLabels` / `SelectionShortcuts` 里（有单测）。
extension SelectionView {
    // MARK: - 速查浮层开关

    /// 打开或关闭快捷键速查浮层（`?` / 点击任意处 / Esc）
    func toggleShortcutHelp() {
        if isShortcutHelpVisible {
            hideShortcutHelp()
        } else {
            showShortcutHelp()
        }
    }

    func showShortcutHelp() {
        guard !isShortcutHelpVisible else { return }
        isShortcutHelpVisible = true
        clearHoverTooltip()
        needsDisplay = true
        announceAccessibility(AccessibilityLabels.shortcutHelpOpened())
    }

    func hideShortcutHelp() {
        guard isShortcutHelpVisible else { return }
        isShortcutHelpVisible = false
        needsDisplay = true
    }

    // MARK: - 不可用轻提示

    /// 顶部小胶囊提示（同时发 VoiceOver announcement，1.4s 自动消失）
    func showShortcutToast(_ text: String, announce: Bool = true) {
        shortcutToastText = text
        needsDisplay = true
        shortcutToastWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.shortcutToastText = nil
            self.shortcutToastWorkItem = nil
            self.needsDisplay = true
        }
        shortcutToastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
        if announce {
            announceAccessibility(text, priority: .medium)
        }
    }

    /// 快捷键被屏蔽 / 选区无效等：beep + 轻提示 + 播报，不再静默失败
    func showShortcutFeedback(_ reason: SelectionShortcuts.BlockReason) {
        NSSound.beep()
        showShortcutToast(AccessibilityLabels.shortcutBlockReason(reason))
    }

    // MARK: - 常驻操作提示（底部悬浮小胶囊：文字 + 键帽）

    /// 当前状态下要不要显示操作提示、给出哪几段（普通文字 / 键名键帽）：
    /// 文档编辑器 / 被动跨屏遮罩不显示；速查浮层、文字 / 数值编辑期间让位；
    /// 录制选区框好后尺寸角标已带「↩ 开始录制 · ESC 取消」，不再重复。
    func operationHintSegments() -> [SelectionShortcuts.OperationHintSegment]? {
        guard !isDocumentEditor, !isPassiveCrossScreen else { return nil }
        guard !isShortcutHelpVisible, textEditor == nil, numericEditor == nil else { return nil }
        let hasValidSelection = SelectionGeometry.isValid(selection)
        if isRecordingPicker, hasValidSelection { return nil }
        return SelectionShortcuts.operationHintSegments(
            isRecordingPicker: isRecordingPicker,
            autoOCR: autoOCROnRelease,
            isMultiWindowPicking: isMultiWindowPicking,
            hasValidSelection: hasValidSelection
        )
    }

    /// 常驻操作提示纯文本（缓存键 / 无障碍 / 测试用）
    func operationHintText() -> String? {
        operationHintSegments().map { segments in
            segments.map { segment in
                switch segment {
                case .text(let text), .key(let text): return text
                }
            }
            .joined()
        }
    }

    /// 常驻操作提示的排版与位置（绘制与叠加层包围盒共用）
    func operationHintPayload() -> OperationHintPayload? {
        let text = operationHintText()
        let key = ToastCacheKey(text: text, bounds: bounds, appearance: PanelStyle.appearanceKey)
        if let cachedKey = operationHintCacheKey, cachedKey == key {
            return operationHintCacheValue
        }
        let payload = computeOperationHintPayload()
        operationHintCacheKey = key
        operationHintCacheValue = payload
        return payload
    }

    private func computeOperationHintPayload() -> OperationHintPayload? {
        guard let segments = operationHintSegments(), !segments.isEmpty else { return nil }
        let palette = PanelStyle.currentPalette
        let textFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let keyFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        let combined = NSMutableAttributedString()
        var measured: [(attributed: NSAttributedString, width: CGFloat, isKey: Bool)] = []
        for segment in segments {
            switch segment {
            case .text(let text):
                let attributed = NSAttributedString(string: text, attributes: [
                    .font: textFont,
                    .foregroundColor: palette.textPrimary,
                    .paragraphStyle: paragraph
                ])
                combined.append(attributed)
                measured.append((attributed, ceil(attributed.size().width), false))
            case .key(let text):
                let attributed = NSAttributedString(string: text, attributes: [
                    .font: keyFont,
                    .foregroundColor: palette.textPrimary
                ])
                combined.append(NSAttributedString(string: text, attributes: [
                    .font: textFont,
                    .foregroundColor: palette.textPrimary,
                    .paragraphStyle: paragraph
                ]))
                let keyWidth = ceil(attributed.size().width) + SelectionOverlayLayout.operationHintKeyPaddingH * 2
                measured.append((attributed, keyWidth, true))
            }
        }
        let contentWidth = measured.reduce(0) { $0 + $1.width }
        let contentHeight = ceil(max(textFont.ascender - textFont.descender,
                                     keyFont.ascender - keyFont.descender))
            + SelectionOverlayLayout.operationHintKeyPaddingV * 2
        let frame = SelectionOverlayLayout.operationHintFrame(
            textSize: CGSize(width: contentWidth, height: contentHeight), bounds: bounds)
        let maxContentWidth = max(frame.width - SelectionOverlayLayout.operationHintPaddingH * 2, 0)
        guard contentWidth <= maxContentWidth else {
            // 超宽（小屏）：退化回整条截断文字，保证不越界
            return OperationHintPayload(attributed: combined, frame: frame, runs: [])
        }
        let keyHeight = ceil(keyFont.ascender - keyFont.descender) + SelectionOverlayLayout.operationHintKeyPaddingV * 2
        var runs: [OperationHintPayload.Run] = []
        var x = frame.minX + (frame.width - contentWidth) / 2
        for item in measured {
            let height = item.isKey ? keyHeight : ceil(item.attributed.size().height)
            let rect = CGRect(x: x, y: frame.midY - height / 2, width: item.width, height: height)
            runs.append(OperationHintPayload.Run(attributed: item.attributed, rect: rect, isKey: item.isKey))
            x += item.width
        }
        return OperationHintPayload(attributed: combined, frame: frame, runs: runs)
    }

    /// 底部居中画常驻操作提示：统一面板底 + 圆角，键名画成小圆角键帽（比纯文字更显眼）
    func drawOperationHint() {
        guard let payload = operationHintPayload() else { return }
        let palette = PanelStyle.currentPalette
        let frame = payload.frame
        PanelStyle.fillPanel(in: frame, cornerRadius: frame.height / 2)
        guard !payload.runs.isEmpty else {
            // 超宽退化：整条截断文字
            let size = payload.attributed.size()
            let availableWidth = max(frame.width - SelectionOverlayLayout.operationHintPaddingH * 2, 0)
            let textRect = CGRect(x: frame.minX + SelectionOverlayLayout.operationHintPaddingH,
                                  y: frame.midY - size.height / 2,
                                  width: availableWidth,
                                  height: size.height)
            payload.attributed.draw(with: textRect,
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return
        }
        for run in payload.runs {
            let size = run.attributed.size()
            if run.isKey {
                let radius = SelectionOverlayLayout.operationHintKeyCornerRadius
                let keyPath = NSBezierPath(roundedRect: run.rect, xRadius: radius, yRadius: radius)
                palette.buttonFillColor.setFill()
                keyPath.fill()
                palette.textSecondary.withAlphaComponent(0.55).setStroke()
                keyPath.lineWidth = 1
                keyPath.stroke()
                run.attributed.draw(at: CGPoint(x: run.rect.midX - size.width / 2,
                                                y: run.rect.midY - size.height / 2))
            } else {
                run.attributed.draw(at: CGPoint(x: run.rect.minX,
                                                y: run.rect.midY - size.height / 2))
            }
        }
    }

    // MARK: - 绘制（遮罩自绘，层级最上）

    /// 工具栏悬停气泡的排版结果（绘制与叠加层包围盒共用）
    func hoverTooltipPayload() -> (text: NSAttributedString, frame: CGRect)? {
        let key = TooltipPayloadCacheKey(content: tooltip.shown, bounds: bounds, appearance: PanelStyle.appearanceKey)
        if let cachedKey = tooltipPayloadCacheKey, cachedKey == key {
            return tooltipPayloadCacheValue.map { ($0.attributed, $0.frame) }
        }
        let payload = computeHoverTooltipPayload()
        tooltipPayloadCacheKey = key
        tooltipPayloadCacheValue = payload
        return payload.map { ($0.attributed, $0.frame) }
    }

    private func computeHoverTooltipPayload() -> BadgePayload? {
        guard let content = tooltip.shown, !content.text.isEmpty else { return nil }
        let text = content.text
        let anchor = content.anchor
        let palette = PanelStyle.currentPalette
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let composed = NSMutableAttributedString()
        composed.append(NSAttributedString(string: String(lines[0]), attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: palette.textPrimary,
            .paragraphStyle: paragraph
        ]))
        if lines.count > 1 {
            composed.append(NSAttributedString(string: "\n" + String(lines[1]), attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: palette.textSecondary,
                .paragraphStyle: paragraph
            ]))
        }
        let measured = composed.boundingRect(
            with: CGSize(width: SelectionToolbarHoverLayout.maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textSize = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        let frame = SelectionToolbarHoverLayout.bubbleFrame(textSize: textSize, anchor: anchor, bounds: bounds)
        return BadgePayload(attributed: composed, frame: frame)
    }

    /// 工具栏按钮 / 滑块悬停说明：标题（当前快捷键）+ 本地化工具说明，画在遮罩最上层
    func drawHoverTooltip() {
        guard let payload = hoverTooltipPayload() else { return }
        let palette = PanelStyle.currentPalette
        let frame = payload.frame
        let path = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
        palette.fillColor.setFill()
        path.fill()
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
        let textRect = CGRect(
            x: frame.minX + SelectionToolbarHoverLayout.paddingH,
            y: frame.minY + SelectionToolbarHoverLayout.paddingV,
            width: max(frame.width - SelectionToolbarHoverLayout.paddingH * 2, 0),
            height: max(frame.height - SelectionToolbarHoverLayout.paddingV * 2, 0)
        )
        payload.text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    /// 不可用轻提示的文案与位置（绘制与叠加层包围盒共用）
    func shortcutToastPayload() -> (attributed: NSAttributedString, frame: CGRect)? {
        let key = ToastCacheKey(text: shortcutToastText, bounds: bounds, appearance: PanelStyle.appearanceKey)
        if let cachedKey = toastCacheKey, cachedKey == key {
            return toastCacheValue.map { ($0.attributed, $0.frame) }
        }
        let payload = computeShortcutToastPayload()
        toastCacheKey = key
        toastCacheValue = payload
        return payload.map { ($0.attributed, $0.frame) }
    }

    private func computeShortcutToastPayload() -> BadgePayload? {
        guard let text = shortcutToastText, !text.isEmpty else { return nil }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: PanelStyle.currentPalette.textPrimary
        ])
        let textSize = attributed.size()
        let frame = SelectionOverlayLayout.toastFrame(textSize: textSize, bounds: bounds)
        return BadgePayload(attributed: attributed, frame: frame)
    }

    func drawShortcutToast() {
        guard let payload = shortcutToastPayload() else { return }
        let palette = PanelStyle.currentPalette
        let frame = payload.frame
        let textSize = payload.attributed.size()
        let path = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
        palette.fillColor.setFill()
        path.fill()
        palette.borderColor.setStroke()
        path.lineWidth = palette.borderWidth
        path.stroke()
        payload.attributed.draw(at: CGPoint(x: frame.midX - textSize.width / 2,
                                            y: frame.midY - textSize.height / 2))
    }

    func drawShortcutHelp() {
        let layout = ShortcutHelpLayoutBuilder.layout(in: bounds)
        let palette = PanelStyle.currentPalette

        // 面板：统一面板配色（Increase Contrast / Reduce Transparency 自动适配）
        let panelPath = PanelStyle.panelPath(in: layout.panel, cornerRadius: 16,
                                             borderWidth: palette.borderWidth)
        palette.fillColor.setFill()
        panelPath.fill()
        palette.borderColor.setStroke()
        panelPath.lineWidth = palette.borderWidth
        panelPath.stroke()

        drawCentered(SelectionShortcuts.title(for: .help), in: layout.titleRect,
                     font: ShortcutHelpLayoutBuilder.helpTitleFont, color: palette.textPrimary)

        let keyTextColor = TextBoxRenderer.contrastColor(for: palette.activeFillColor)
        for card in layout.cards {
            // 卡片底：比面板略亮一档的圆角块 + 细描边
            let cardPath = NSBezierPath(roundedRect: card.frame, xRadius: 10, yRadius: 10)
            palette.buttonFillColor.setFill()
            cardPath.fill()
            palette.borderColor.setStroke()
            cardPath.lineWidth = 1
            cardPath.stroke()

            // 卡片标题：SF Symbol 图标 + 标题
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [palette.textSecondary]))
            if let icon = NSImage(systemSymbolName: card.card.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig) {
                icon.draw(in: card.iconRect)
            }
            drawLeftAligned(card.card.title, in: card.titleRect,
                            font: ShortcutHelpLayoutBuilder.cardTitleFont, color: palette.textPrimary)

            for item in card.items {
                // 键帽：白底圆角小块 + 深色等宽键名
                let keyPath = NSBezierPath(roundedRect: item.keyRect, xRadius: 5, yRadius: 5)
                palette.activeFillColor.setFill()
                keyPath.fill()
                let key = NSAttributedString(string: item.entry.keys, attributes: [
                    .font: ShortcutHelpLayoutBuilder.keyFont,
                    .foregroundColor: keyTextColor
                ])
                let keySize = key.size()
                key.draw(at: CGPoint(x: item.keyRect.midX - keySize.width / 2,
                                     y: item.keyRect.midY - keySize.height / 2))
                drawLeftAligned(item.entry.title, in: item.titleRect,
                                font: ShortcutHelpLayoutBuilder.entryFont, color: palette.textPrimary)
            }
        }

        let cancel = SelectionShortcuts.displayString(for: .cancel)
        let help = SelectionShortcuts.displayString(for: .help)
        let footer = L10n.t("按 %@ 或 %@ 关闭 · 点击任意处关闭", "%@ or %@ to close · Click anywhere to close", String(describing: (cancel)), String(describing: (help)))
        drawCentered(footer, in: layout.footerRect,
                     font: ShortcutHelpLayoutBuilder.helpFooterFont,
                     color: palette.textMuted)
    }

    private func drawCentered(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private func drawLeftAligned(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
        let size = attributed.size()
        let drawRect = CGRect(x: rect.minX, y: rect.midY - size.height / 2,
                              width: rect.width, height: min(size.height, rect.height))
        attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
