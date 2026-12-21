import Cocoa

// 标注草稿/编辑、字体菜单、文本原位编辑
extension SelectionView {
    // MARK: - 字体 / 马赛克类型 / 文本编辑

    /// 弹系统字体家族菜单：选中后改文本标注（或文本工具）的字体
    func showFontMenu(from rect: CGRect) {
        session.didPickPreset()
        let menu = NSMenu()
        let current = styleStore.textFontFamily
        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            let item = NSMenuItem(title: family, action: #selector(selectFontFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = family
            item.state = (family == current) ? .on : .off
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
        let item = NSMenuItem(title: "马赛克", action: #selector(selectMosaicTypeFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.state = .on
        menu.addItem(item)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: self)
    }

    @objc private func selectMosaicTypeFromMenu(_ sender: NSMenuItem) {
        needsDisplay = true
    }

    /// 在 rect 处放一个覆盖式文字编辑框开始编辑（NSTextView，支持中文输入法）
    func beginTextEditing(in rect: CGRect) {
        beginTextEditing(in: rect, initialText: "", existing: nil)
    }

    /// 重新编辑已有文本标注（双击触发）：用它的框 / 字体 / 字号 / 颜色，预填原文
    func beginTextEditing(existing annotation: Annotation) {
        guard case .text(let rect, let text, _) = annotation.shape else { return }
        beginTextEditing(in: rect, initialText: text, existing: annotation)
    }

    private func beginTextEditing(in rect: CGRect, initialText: String, existing: Annotation?) {
        endTextEditing(commit: false)

        // 已有标注用自己的字体 / 字号 / 颜色；新建文本用文本工具的当前属性
        let family: String
        let size: CGFloat
        let color: NSColor
        if let existing, case .text(_, _, let existingFamily) = existing.shape {
            family = existingFamily
            size = existing.lineWidth
            color = existing.color
        } else {
            let textStyle = style(for: .text)
            family = styleStore.textFontFamily
            size = textStyle.lineWidth
            color = textStyle.color
        }

        let editor = TextEditorView(frame: rect)
        editor.owner = self
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainerInset = NSSize(width: 2, height: 2)
        editor.textContainer?.lineFragmentPadding = 2
        editor.textContainer?.widthTracksTextView = true
        editor.font = TextBoxRenderer.font(family: family, size: size)
        editor.textColor = color
        editor.insertionPointColor = color
        editor.drawsBackground = true
        editor.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.88)
        editor.string = initialText
        editor.setSelectedRange(NSRange(location: (initialText as NSString).length, length: 0))   // 光标放末尾
        addSubview(editor)
        textEditor = editor
        textEditorRect = rect
        editingTextAnnotationID = existing?.id
        window?.makeFirstResponder(editor)
    }

    /// 结束文字编辑：
    /// - 新建文本：commit=true 且非空 → 落成新标注（记历史）；空文本丢弃
    /// - 双击重编辑已有文本：commit=true → 更新文字（改成空白 → 删掉这个标注）
    func endTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        let rect = textEditorRect
        let text = editor.string
        let editingID = editingTextAnnotationID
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
                } else if case .text(_, _, let family) = annotations[index].shape {
                    annotations[index].shape = .text(rect: rect, text: text, fontFamily: family)
                }
            }
            if !isBlank { syncStyleFromSelectedAnnotation() }
            return
        }

        // 情况 B：新建文本标注
        guard !isBlank else { return }
        let textStyle = style(for: .text)
        let annotation = Annotation(
            shape: .text(rect: rect, text: text, fontFamily: styleStore.textFontFamily),
            color: textStyle.color,
            lineWidth: textStyle.lineWidth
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
        if event.keyCode == 53 {          // Esc
            owner?.finishTextEditingFromEditor()
            return
        }
        super.keyDown(with: event)
    }
}
