import Cocoa

// 标注草稿/编辑、字体菜单、文本原位编辑
extension SelectionView {
    // MARK: - 字体 / 马赛克类型 / 文本编辑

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

    /// 换字体：选中文本标注时改它；同时成为文本工具的当前字体
    func applyFontFamily(_ family: String) {
        performEdit {
            if let index = selectedAnnotationIndex,
               case .text(let rect, let text, _) = annotations[index].shape {
                annotations[index].shape = .text(rect: rect, text: text, fontFamily: family)
            }
            styleStore.setTextFontFamily(family)
        }
        scheduleStyleSave()
        needsDisplay = true
    }

    /// 模糊类型菜单：目前只有「马赛克」（勾选态）
    func showMosaicTypeMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let item = NSMenuItem(title: L10n.t("马赛克", "Mosaic"), action: #selector(selectMosaicTypeFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.state = .on
        menu.addItem(item)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectMosaicTypeFromMenu(_ sender: NSMenuItem) {
        needsDisplay = true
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
        let family: String
        let size: CGFloat
        let color: NSColor
        if let existing {
            family = familyOverride ?? styleStore.textFontFamily
            size = existing.lineWidth
            color = existing.color
        } else {
            let textStyle = style(for: .text)
            family = styleStore.textFontFamily
            size = textStyle.lineWidth
            color = textStyle.color
        }

        // 固定左上角锚点：文字变长向右扩、换行向下扩（不自动换行）
        let anchor = CGPoint(x: rect.minX, y: rect.maxY)
        let fitted = TextBoxRenderer.boundingRect(originTopLeft: anchor, text: initialText, family: family, size: size)
        textEditorTopLeft = anchor
        textEditorFontFamily = family
        textEditorFontSize = size
        textEditorColor = color

        let editor = TextEditorView(frame: fitted)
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
        editor.textColor = color
        editor.insertionPointColor = color
        editor.typingAttributes = [.font: TextBoxRenderer.font(family: family, size: size),
                                   .foregroundColor: color,
                                   .paragraphStyle: paragraph]
        // 不做背景色；输入时只显示同色细边框，落成标注后只画文字
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.wantsLayer = true
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = color.cgColor
        editor.layer?.cornerRadius = 2
        // 用和最终渲染同一份 attributed（字体/颜色/行距一致），保证所见即所得
        editor.textStorage?.setAttributedString(
            TextBoxRenderer.attributed(text: initialText, family: family, size: size, color: color)
        )
        editor.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))   // 光标放末尾
        addSubview(editor)
        textEditor = editor
        textEditorRect = fitted
        editingTextAnnotationID = existing?.id
        window?.makeFirstResponder(editor)
    }

    /// 编辑中内容变化（NSTextView 回调）：按「不换行，只按显式换行分行」重算框 —— 文字多长就多宽、回车换行就向下长
    func textEditorDidChange() {
        guard let editor = textEditor else { return }
        let rect = TextBoxRenderer.boundingRect(originTopLeft: textEditorTopLeft,
                                                text: editor.string,
                                                family: textEditorFontFamily,
                                                size: textEditorFontSize)
        editor.frame = rect
        textEditorRect = rect
        needsDisplay = true
    }

    /// 最终文本量出来的框夹回选区内：右边/下边超出就往左/往上推
    func clampedTextRect(_ rect: CGRect) -> CGRect {
        guard !selection.isNull else { return rect }
        var r = rect
        if r.maxX > selection.maxX { r.origin.x = max(selection.minX, selection.maxX - r.width) }
        if r.minY < selection.minY { r.origin.y = selection.minY }
        if r.maxY > selection.maxY { r.origin.y = selection.maxY - r.height }
        return r
    }

    /// 结束文字编辑：
    /// - 新建文本：commit=true 且非空 → 落成文本标注（记历史）；空文本丢弃
    /// - 双击重编辑已有文本：commit=true → 更新文字（改成空白 → 删掉这个标注）
    /// 框 = 按最终文字量出来的自动尺寸（不自动换行），最终夹在选区内
    func endTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        let editingID = editingTextAnnotationID
        let text = editor.string
        let rect = clampedTextRect(textEditorRect)
        let family = textEditorFontFamily
        let size = textEditorFontSize
        let color = textEditorColor
        editor.removeFromSuperview()
        textEditor = nil
        textEditorRect = .null
        editingTextAnnotationID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true

        guard commit else { return }
        let isBlank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // 情况 A：重新编辑已有文本标注
        if let editingID, let index = annotations.firstIndex(where: { $0.id == editingID }) {
            performEdit {
                if isBlank {
                    annotations.remove(at: index)
                    if session.selectedAnnotationID == editingID {
                        session.setSelectedAnnotation(nil)
                    }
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
            lineWidth: size
        )
        performEdit {
            annotations.append(annotation)
            session.didAddAnnotation(id: annotation.id)
            syncStyleFromSelectedAnnotation()
        }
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
