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
        endTextEditing(commit: false)
        let textStyle = style(for: .text)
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
        editor.font = TextBoxRenderer.font(family: styleStore.textFontFamily, size: textStyle.lineWidth)
        editor.textColor = textStyle.color
        editor.insertionPointColor = textStyle.color
        editor.drawsBackground = true
        editor.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.88)
        editor.string = ""
        addSubview(editor)
        textEditor = editor
        textEditorRect = rect
        window?.makeFirstResponder(editor)
    }

    /// 结束文字编辑：commit=true 时非空文字落成文本标注（记历史），空文本丢弃
    func endTextEditing(commit: Bool) {
        guard let editor = textEditor else { return }
        let rect = textEditorRect
        let text = editor.string
        editor.removeFromSuperview()
        textEditor = nil
        textEditorRect = .null
        window?.makeFirstResponder(self)
        needsDisplay = true

        guard commit, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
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
