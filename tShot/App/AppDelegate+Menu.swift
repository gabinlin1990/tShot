import Cocoa
import UniformTypeIdentifiers

// 状态栏菜单：文案（中/英）、快捷键显示、最近截图（暂存）子菜单
extension AppDelegate {
    // MARK: - 菜单文案（中/英）

    @objc func languageDidChange() {
        localizeMenu()
    }

    func localizeMenu() {
        captureItem.title = L10n.t("截图", "Capture")
        recordingItem.title = L10n.t("录制屏幕…", "Record Screen…")
        pauseRecordingItem.title = recordingFlow.isRecordingPaused
            ? L10n.t("继续录制", "Resume Recording")
            : L10n.t("暂停录制", "Pause Recording")
        ocrItem.title = L10n.t("文字识别…", "OCR…")
        pinItem.title = L10n.t("贴图最近一张", "Pin Latest Screenshot")
        historyItem.title = L10n.t("历史截图…", "Screenshot History…")
        recentItem.title = L10n.t("最近截图", "Recent Screenshots")
        pinsItem.title = L10n.t("贴图", "Pinned Images")
        settingsItem.title = L10n.t("设置…", "Settings…")
        guideItem.title = L10n.t("显示引导", "Show Guide")
        diagnosticsItem.title = L10n.t("拷贝诊断信息", "Copy Diagnostics")
        updateItem.title = L10n.t("检查更新…", "Check for Updates…")
        quitItem.title = L10n.t("退出 tShot", "Quit tShot")
        mainMenuQuitItem?.title = L10n.t("退出 tShot", "Quit tShot")
        rebuildRecentMenu()
        rebuildPinMenu()
        historyController?.refreshForLanguage()
    }

    // MARK: - 菜单里显示的快捷键

    /// 菜单里「截图」右侧显示的快捷键 = 当前生效的全局热键
    func updateCaptureMenuShortcut() {
        let config = hotKeyCenter.config
        captureItem.keyEquivalent = config.menuKeyEquivalent
        captureItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateRecordingMenuShortcut() {
        let config = recordingHotKeyCenter.config
        recordingItem.keyEquivalent = config.menuKeyEquivalent
        recordingItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updatePinMenuShortcut() {
        let config = pinHotKeyCenter.config
        pinItem.keyEquivalent = config.menuKeyEquivalent
        pinItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateHistoryMenuShortcut() {
        let config = historyHotKeyCenter.config
        historyItem.keyEquivalent = config.menuKeyEquivalent
        historyItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateOCRMenuShortcut() {
        let config = ocrHotKeyCenter.config
        ocrItem.keyEquivalent = config.menuKeyEquivalent
        ocrItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    // MARK: - 历史截图窗口

    // MARK: - 检查更新（自建更新器：GitHub Releases appcast.json）

    @objc func menuCheckForUpdates() {
        DispatchQueue.main.async { [weak self] in
            _ = self
            UpdateController.shared.check(force: true)
        }
    }

    @objc func menuHistory() {
        DispatchQueue.main.async { [weak self] in
            self?.openHistoryWindow()
        }
    }

    func openHistoryWindow() {
        if historyController == nil {
            historyController = HistoryWindowController()
        }
        historyController?.present()
    }

    // MARK: - 菜单子项刷新

    /// 「最近截图」/「贴图」子菜单每次打开时重建；主菜单打开时刷新「贴图」入口的显示与隐藏
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu {
            rebuildRecentMenu()
        } else if menu === pinsMenu {
            rebuildPinMenu()
        } else if menu === statusMenu {
            rebuildPinMenu()
        }
    }

    // MARK: - 最近截图（截图暂存）

    func rebuildRecentMenu() {
        recentMenu.removeAllItems()
        let store = ShelfStore()
        let entries = store.entries()
        if entries.isEmpty {
            let empty = NSMenuItem(title: L10n.t("暂无截图", "No screenshots yet"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"

        for entry in entries {
            let title = "\(formatter.string(from: entry.createdAt)) · \(entry.pixelWidth)×\(entry.pixelHeight)"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = entry.id
            if let image = store.image(for: entry) {
                item.image = thumbnail(from: image)
            }

            let submenu = NSMenu()
            let pin = NSMenuItem(title: L10n.t("贴到屏幕", "Pin to Screen"), action: #selector(shelfPin(_:)), keyEquivalent: "")
            pin.target = self
            pin.representedObject = entry.id
            submenu.addItem(pin)

            let copy = NSMenuItem(title: L10n.t("复制", "Copy"), action: #selector(shelfCopy(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = entry.id
            submenu.addItem(copy)

            let save = NSMenuItem(title: L10n.t("保存为…", "Save As…"), action: #selector(shelfSave(_:)), keyEquivalent: "")
            save.target = self
            save.representedObject = entry.id
            submenu.addItem(save)

            submenu.addItem(.separator())
            let delete = NSMenuItem(title: L10n.t("删除", "Delete"), action: #selector(shelfDelete(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = entry.id
            submenu.addItem(delete)

            item.submenu = submenu
            recentMenu.addItem(item)
        }
        recentMenu.addItem(.separator())
        let clear = NSMenuItem(title: L10n.t("清空暂存", "Clear All"), action: #selector(shelfClear), keyEquivalent: "")
        clear.target = self
        recentMenu.addItem(clear)
    }

    /// 菜单缩略图（最长边 36pt）
    private func thumbnail(from image: CGImage, maxSide: CGFloat = 36) -> NSImage {
        let ratio = min(1, maxSide / CGFloat(max(image.width, 1)), maxSide / CGFloat(max(image.height, 1)))
        return NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) * ratio, height: CGFloat(image.height) * ratio))
    }

    @objc func shelfPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let store = ShelfStore()
        guard let entry = store.entries().first(where: { $0.id == id }),
              let image = store.image(for: entry) else { return }
        PinManager.shared.pin(image: image, pointSize: entry.pointSize)
    }

    @objc func shelfCopy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let image = ShelfStore().image(id: id) else { return }
        _ = try? ScreenshotOutput.copyToPasteboard(image)
    }

    @objc func shelfSave(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let image = ShelfStore().image(id: id) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            try? ScreenshotOutput.writePNG(image, to: url)
        }
    }

    @objc func shelfDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ShelfStore().remove(id: id)
    }

    @objc func shelfClear() {
        ShelfStore().clear()
    }
}
