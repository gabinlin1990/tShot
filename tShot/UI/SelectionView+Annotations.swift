import Cocoa

// 标注草稿/编辑、字体菜单、文本原位编辑
extension SelectionView {
    // MARK: - 字体 / 打码类型 / 文本编辑

    /// 弹系统字体家族菜单：按系统语言显示本地化家族名（中文系统下如「苹方-简」「宋体-简」）；
    /// 选中后改文本标注（或文本工具）的字体（存内部家族名，渲染按家族名取字体）
    func showFontMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = styleStore.textFontFamily
        let families = NSFontManager.shared.availableFontFamilies
            .map { (family: $0, display: TextBoxRenderer.localizedFamilyName($0)) }
            .sorted { $0.display.localizedCaseInsensitiveCompare($1.display) == .orderedAscending }
        for entry in families {
            let item = NSMenuItem(title: entry.display, action: #selector(selectFontFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.family
            item.state = (entry.family == current) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectFontFromMenu(_ sender: NSMenuItem) {
        guard let family = sender.representedObject as? String else { return }
        applyFontFamily(family)
    }

    /// 换字体：选中文本标注时改所有选中的文本；同时成为文本工具的当前字体
    func applyFontFamily(_ family: String) {
        performEdit {
            for index in selectedAnnotationIndices {
                if case .text(let rect, let text, _) = annotations[index].shape {
                    annotations[index].shape = .text(rect: rect, text: text, fontFamily: family)
                }
            }
            styleStore.setTextFontFamily(family)
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 打码类型菜单：马赛克 / 高斯模糊 / 纯色色块（当前选中的打勾）
    func showMosaicTypeMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = currentRedactionStyle()
        for (index, style) in RedactionStyle.allCases.enumerated() {
            let item = NSMenuItem(title: style.displayName,
                                  action: #selector(selectMosaicTypeFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = (style == current) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectMosaicTypeFromMenu(_ sender: NSMenuItem) {
        let styles = RedactionStyle.allCases
        guard styles.indices.contains(sender.tag) else { return }
        applyRedactionStyle(styles[sender.tag])
    }

    /// 换打码样式：选中打码标注时立即改所有选中的打码（可撤销），同时成为打码工具的当前样式并持久化
    func applyRedactionStyle(_ style: RedactionStyle) {
        performEdit {
            for index in selectedAnnotationIndices {
                if case .redaction(let rect, _) = annotations[index].shape {
                    annotations[index].shape = .redaction(rect: rect, style: style)
                }
            }
            styleStore.setRedactionStyle(style)
        }
        scheduleStyleSave()
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 不透明度菜单：100% / 75% / 50% / 25%（当前档打勾；选后改选中标注 / 文本工具默认并进撤销）
    func showOpacityMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = Annotation.clampedOpacity(currentStyle().opacity)
        for (index, preset) in Annotation.opacityPresets.enumerated() {
            let item = NSMenuItem(title: "\(Annotation.opacityPercent(preset))%",
                                  action: #selector(selectOpacityFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = abs(current - preset) < 0.005 ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectOpacityFromMenu(_ sender: NSMenuItem) {
        let presets = Annotation.opacityPresets
        guard presets.indices.contains(sender.tag) else { return }
        performEdit {
            applyOpacity(presets[sender.tag])
        }
        scheduleStyleSave()
        needsDisplay = true
        postAccessibilityLayoutChanged()
    }

    /// 线型菜单：实线 / 虚线 / 点线（当前档打勾；选后改选中箭头·直线 / 当前工具默认并进撤销）
    func showLineDashMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = currentStyle().lineStyle.dash
        for (index, dash) in LineDashStyle.allCases.enumerated() {
            let item = NSMenuItem(title: dash.displayName,
                                  action: #selector(selectLineDashFromMenu(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = (dash == current) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectLineDashFromMenu(_ sender: NSMenuItem) {
        let options = LineDashStyle.allCases
        guard options.indices.contains(sender.tag) else { return }
        applyLineDash(options[sender.tag])
        postAccessibilityLayoutChanged()
    }

    /// 文本工具点一下：在点击处（作为左上角）放一个覆盖式编辑框开始输入（iShot 式）
    func beginTextEditing(in rect: CGRect) {
        beginTextEditing(in: rect, initialText: "", existing: nil)
    }

    /// 重新编辑已有文本标注（双击触发）：用它的字体 / 字号 / 颜色，预填原文
    func beginTextEditing(existing annotation: Annotation) {
        guard case .text(let rect, let text, let family) = annotation.shape else { return }
        beginTextEditing(in: rect, initialText: text, existing: annotation, familyOverride: family)
    }

    private func beginTextEditing(in rect: CGRect, initialText: String,
                                  existing: Annotation?, familyOverride: String? = nil) {
        endTextEditing(commit: false)

        // 已有标注用自己的字体/字号/颜色；新建文本用文本工具的当前属性
        // 属性解析 + 自动尺寸框 + 锚点都在 TextEditingState.begin（纯逻辑，有单测）
        let state = TextEditingState.begin(rect: rect,
                                           initialText: initialText,
                                           existing: existing,
                                           familyOverride: familyOverride,
                                           textFontFamily: styleStore.textFontFamily,
                                           textToolStyle: style(for: .text))
        let family = state.fontFamily
        let size = state.fontSize
        let color = state.color
        let opacity = Annotation.clampedOpacity(state.opacity)
        let decoration = state.textDecoration
        let contrast = TextBoxRenderer.contrastColor(for: color)
        let editorTextColor = (decoration.background ? contrast : color).withAlphaComponent(opacity)

        let editor = TextEditorView(frame: state.rect)
        editor.owner = self
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        // 自动尺寸：横向/纵向都可扩，容器不按视图宽度换行（只认显式回车）
        editor.isHorizontallyResizable = true
        editor.isVerticallyResizable = true
        editor.maxSize = NSSize(width: 10_000, height: 10_000)
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: 10_000, height: 10_000)
        editor.textContainer?.lineFragmentPadding = TextBoxRenderer.padding
        editor.textContainerInset = NSSize(width: 0, height: TextBoxRenderer.padding)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping          // 不自动换行
        paragraph.lineSpacing = TextBoxRenderer.lineSpacing
        editor.defaultParagraphStyle = paragraph
        editor.font = TextBoxRenderer.font(family: family, size: size)
        editor.textColor = editorTextColor
        editor.insertionPointColor = editorTextColor
        editor.typingAttributes = [.font: TextBoxRenderer.font(family: family, size: size),
                                   .foregroundColor: editorTextColor,
                                   .paragraphStyle: paragraph]
        // 按文本装饰预览：背景实色 + 反差字；边框 / 阴影在图层上近似；未开边框也保留淡边作编辑提示
        editor.drawsBackground = decoration.background
        editor.backgroundColor = decoration.background ? color.withAlphaComponent(opacity) : .clear
        editor.wantsLayer = true
        editor.layer?.borderWidth = decoration.border ? 1.5 : 1
        editor.layer?.borderColor = (decoration.border
            ? (decoration.background ? contrast.withAlphaComponent(0.45) : color)
            : color.withAlphaComponent(0.35)).cgColor
        editor.layer?.cornerRadius = decoration.background ? 4 : 2
        editor.layer?.shadowColor = NSColor.black.cgColor
        editor.layer?.shadowOpacity = decoration.shadow ? 0.55 : 0
        editor.layer?.shadowRadius = 3
        editor.layer?.shadowOffset = CGSize(width: 0, height: -2)
        // 用和最终渲染同一份 attributed（字体/颜色/行距一致），保证所见即所得
        editor.textStorage?.setAttributedString(
            TextBoxRenderer.attributed(text: initialText, family: family, size: size, color: editorTextColor)
        )
        editor.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))   // 光标放末尾
        addSubview(editor)
        textEditor = editor
        textEditing = state
        window?.makeFirstResponder(editor)
    }

    /// 编辑中内容变化（NSTextView 回调）：按「不换行，只按显式换行分行」重算框 —— 文字多长就多宽、回车换行就向下长
    func textEditorDidChange() {
        guard let editor = textEditor else { return }
        editor.frame = textEditing.fitRect(toText: editor.string)
        needsDisplay = true
    }

    /// 最终文本量出来的框夹回选区内：右边/下边超出就往左/往上推
    func clampedTextRect(_ rect: CGRect) -> CGRect {
        TextEditingState.clamped(rect, within: selection)
    }

    /// 结束文字编辑：
    /// - 新建文本：commit=true 且非空 → 落成文本标注（记历史）；空文本丢弃
    /// - 双击重编辑已有文本：commit=true → 更新文字（改成空白 → 删掉这个标注）
    /// 框 = 按最终文字量出来的自动尺寸（不自动换行），最终夹在选区内
    func endTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        let editingID = textEditing.editingAnnotationID
        let text = editor.string
        let rect = clampedTextRect(textEditing.rect)
        let family = textEditing.fontFamily
        let size = textEditing.fontSize
        let color = textEditing.color
        editor.removeFromSuperview()
        textEditor = nil
        textEditing.endEditing()
        window?.makeFirstResponder(self)
        needsDisplay = true

        guard commit else { return }
        let isBlank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // 情况 A：重新编辑已有文本标注
        if let editingID, let index = annotations.firstIndex(where: { $0.id == editingID }) {
            performEdit {
                if isBlank {
                    annotations.remove(at: index)
                    session.removeFromSelection(id: editingID)
                } else if case .text(_, _, let oldFamily) = annotations[index].shape {
                    annotations[index].shape = .text(rect: rect, text: text, fontFamily: oldFamily)
                }
            }
            if !isBlank { syncStyleFromSelectedAnnotation() }
            return
        }

        // 情况 B：新建文本标注
        guard !isBlank else { return }
        let annotation = Annotation(
            shape: .text(rect: rect, text: text, fontFamily: family),
            color: color,
            lineWidth: size,
            opacity: textEditing.opacity,
            textDecoration: textEditing.textDecoration
        )
        performEdit {
            annotations.append(annotation)
            session.didAddAnnotation(id: annotation.id)
            syncStyleFromSelectedAnnotation()
        }
        recordStyleUsage(annotation)
    }

    /// 文字编辑框按 Esc：收下文字结束编辑（不是取消整个截图）
    fileprivate func finishTextEditingFromEditor() {
        endTextEditing(commit: true)
    }
}

/// 覆盖在选区上的文字编辑框：Esc = 结束编辑并保留文字
private final class TextEditorView: NSTextView {
    weak var owner: SelectionView?

    override func keyDown(with event: NSEvent) {
        if SelectionShortcuts.matches(.cancel, event: event) {   // Esc：收下文字结束编辑
            owner?.finishTextEditingFromEditor()
            return
        }
        super.keyDown(with: event)
    }

    /// 输入 / 粘贴 / 删除 / 回车换行都会走这里：让 owner 按新内容重算自动尺寸
    override func didChangeText() {
        super.didChangeText()
        owner?.textEditorDidChange()
    }
}
