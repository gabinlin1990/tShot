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
        fullScreenItem.title = L10n.t("全屏截图", "Capture Full Screen")
        windowItem.title = L10n.t("窗口截图", "Capture Window")
        colorPickerItem.title = L10n.t("取色", "Color Picker")
        delayItem.title = L10n.t("延时截图", "Capture Delay")
        rebuildDelayMenu()
        repeatLastItem.title = L10n.t("重复上次选区", "Repeat Last Selection")
        recordingItem.title = L10n.t("录制屏幕…", "Record Screen…")
        fullScreenRecordingItem.title = L10n.t("全屏录屏", "Full Screen Recording")
        windowRecordingItem.title = L10n.t("窗口录屏", "Window Recording")
        pauseRecordingItem.title = recordingFlow.isRecordingPaused
            ? L10n.t("继续录制", "Resume Recording")
            : L10n.t("暂停录制", "Pause Recording")
        ocrItem.title = L10n.t("文字 / 二维码识别…", "Text / QR Recognition…")
        ocrRecaptureItem.title = AccessibilityLabels.ocrRecaptureMenuItem()
        ocrRecaptureItem.toolTip = AccessibilityLabels.ocrRecaptureButtonHelp()
        pinItem.title = L10n.t("贴图最近一张", "Pin Latest Screenshot")
        historyItem.title = L10n.t("历史截图…", "Screenshot History…")
        recentItem.title = L10n.t("最近截图", "Recent Screenshots")
        pinsItem.title = L10n.t("贴图", "Pinned Images")
        settingsItem.title = L10n.t("设置…", "Settings…")
        guideItem.title = L10n.t("显示引导", "Show Guide")
#if !TSHOT_STORE
        updateItem.title = L10n.t("检查更新…", "Check for Updates…")
#endif
        quitItem.title = L10n.t("退出 tShot", "Quit tShot")
        mainMenuQuitItem?.title = L10n.t("退出 tShot", "Quit tShot")
        // 启动 / 切换语言只重建文字与子菜单，不生成缩略图：启动时给每条暂存解 72px 缩略图会把整张 PNG
        // 解一遍（4K 图每次约 4MB 临时大块），释放后页仍留在 malloc 里，真机 10 条暂存会让 idle 多 7–8MB。
        // 缩略图等「最近截图」子菜单真正展开时（menuNeedsUpdate）再按需生成并进小图缓存。
        rebuildRecentMenu(includeThumbnails: false)
        rebuildPinMenu()
    }

    // MARK: - 菜单里显示的快捷键

    /// 菜单里「截图」右侧显示的快捷键 = 当前生效的全局热键
    func updateCaptureMenuShortcut() {
        let config = hotKeyCenter.config
        captureItem.keyEquivalent = config.menuKeyEquivalent
        captureItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateFullScreenMenuShortcut() {
        let config = fullScreenHotKeyCenter.config
        fullScreenItem.keyEquivalent = config.menuKeyEquivalent
        fullScreenItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateWindowMenuShortcut() {
        let config = windowHotKeyCenter.config
        windowItem.keyEquivalent = config.menuKeyEquivalent
        windowItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateRecordingMenuShortcut() {
        let config = recordingHotKeyCenter.config
        recordingItem.keyEquivalent = config.menuKeyEquivalent
        recordingItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateFullScreenRecordingMenuShortcut() {
        let config = fullScreenRecordingHotKeyCenter.config
        fullScreenRecordingItem.keyEquivalent = config.menuKeyEquivalent
        fullScreenRecordingItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    func updateWindowRecordingMenuShortcut() {
        let config = windowRecordingHotKeyCenter.config
        windowRecordingItem.keyEquivalent = config.menuKeyEquivalent
        windowRecordingItem.keyEquivalentModifierMask = config.menuModifierFlags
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

    func updateColorPickerMenuShortcut() {
        let config = colorPickerHotKeyCenter.config
        colorPickerItem.keyEquivalent = config.menuKeyEquivalent
        colorPickerItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    // MARK: - 历史截图窗口

#if !TSHOT_STORE
    // MARK: - 检查更新（AppUpdater 包：GitHub + Gitee 多源 appcast.json）

    @objc func menuCheckForUpdates() {
        DispatchQueue.main.async { [weak self] in
            _ = self
            UpdateSupport.checkForUpdates()
        }
    }
#endif

    @objc func menuHistory() {
        DispatchQueue.main.async { [weak self] in
            self?.openHistoryWindow()
        }
    }

    func openHistoryWindow() {
        // 历史窗跑在按需拉起的 ui-helper 子进程里（主进程不付 AppKit 首窗缓存）
        UIHelperClient.shared.openHistory()
    }

    // MARK: - 菜单子项刷新

    /// 「最近截图」/「贴图」子菜单每次打开时重建；主菜单打开时刷新「贴图」入口的显示与隐藏
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu {
            // 子菜单展开时才解码缩略图（`cachedThumbnail` 会复用已生成的小图，同一条目只解一次）
            rebuildRecentMenu(includeThumbnails: true)
        } else if menu === pinsMenu {
            rebuildPinMenu()
        } else if menu === statusMenu {
            rebuildDelayMenu()
            repeatLastItem.isEnabled = LastCaptureSelectionStore.load() != nil
            rebuildPinMenu()
        }
    }

    /// 重建「延时截图」子菜单（当前选项打勾）
    func rebuildDelayMenu() {
        delayMenu.removeAllItems()
        let current = CaptureDelay.load()
        for option in CaptureDelay.allCases {
            let item = NSMenuItem(title: option.menuTitle,
                                  action: #selector(menuSetCaptureDelay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = (option == current) ? .on : .off
            delayMenu.addItem(item)
        }
    }

    // MARK: - 最近截图（截图暂存）

    /// - Parameter includeThumbnails: 是否给条目解 72px 缩略图。启动 / 语言切换传 `false`（菜单没展开时没人看得到图，
    ///   解 PNG 的代价不该在启动付）；「最近截图」子菜单展开（`menuNeedsUpdate`）时传 `true`，结果进 `ShelfThumbnailCache`
    ///   小图缓存（约十几 KB/条），再次展开不重复解码。
    func rebuildRecentMenu(includeThumbnails: Bool = false) {
        recentMenu.removeAllItems()
        let store = ShelfStore()
        let entries = store.entries()
        if entries.isEmpty {
            let empty = NSMenuItem(title: L10n.t("暂无截图", "No screenshots yet"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
            appendHistoryItemToRecentMenu()
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"

        for entry in entries {
            let title = "\(formatter.string(from: entry.createdAt)) · \(entry.pixelWidth)×\(entry.pixelHeight)"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = entry.id
            if includeThumbnails, let thumb = store.cachedThumbnail(for: entry, maxPixel: 72) {
                let ratio = min(1, 36 / CGFloat(max(thumb.width, thumb.height, 1)))
                item.image = NSImage(cgImage: thumb,
                                     size: CGSize(width: CGFloat(thumb.width) * ratio,
                                                  height: CGFloat(thumb.height) * ratio))
            }

            let submenu = NSMenu()
            if store.canEditDocument(id: entry.id) {
                let edit = NSMenuItem(title: L10n.t("编辑…", "Edit…"), action: #selector(shelfEdit(_:)), keyEquivalent: "")
                edit.target = self
                edit.representedObject = entry.id
                submenu.addItem(edit)
                submenu.addItem(.separator())
            }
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
            DestructiveUI.styleMenuItem(delete)
            submenu.addItem(delete)

            item.submenu = submenu
            recentMenu.addItem(item)
        }
        recentMenu.addItem(.separator())
        let clear = NSMenuItem(title: L10n.t("清空暂存", "Clear All"), action: #selector(shelfClear), keyEquivalent: "")
        clear.target = self
        DestructiveUI.styleMenuItem(clear)
        recentMenu.addItem(clear)
        appendHistoryItemToRecentMenu()
    }

    /// 「历史截图…」收进「最近截图」子菜单底部（紧跟「清空暂存」），状态栏主菜单少一项
    private func appendHistoryItemToRecentMenu() {
        recentMenu.addItem(.separator())
        recentMenu.addItem(historyItem)
    }

    /// 重新编辑一条历史截图（打开文档编辑器）
    @objc func shelfEdit(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let store = ShelfStore()
        guard store.canEditDocument(id: id),
              let entry = store.entries().first(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        _ = DocumentEditFlowController.shared.openEditor(for: entry)
    }

    @objc func shelfPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let store = ShelfStore()
        // 直接把暂存文件路径交给贴图 helper 解码，主进程不再先把整幅解进内存
        guard let entry = store.entries().first(where: { $0.id == id }),
              let url = store.fileURL(for: entry) else { return }
        PinManager.shared.pin(fileURL: url,
                             pixelSize: CGSize(width: entry.pixelWidth, height: entry.pixelHeight),
                             pointSize: entry.pointSize)
    }

    @objc func shelfCopy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard let image = ShelfStore().image(id: id) else {
            showShelfError(title: L10n.t("复制失败", "Copy failed"),
                           message: L10n.t("暂存文件已被清理或无法读取。", "The shelved file was removed or can't be read."))
            return
        }
        Task { @MainActor [weak self] in
            do {
                _ = try await ScreenshotOutput.copyToPasteboardAsync(image)
            } catch {
                self?.showShelfError(title: L10n.t("复制失败", "Copy failed"), error: error)
            }
        }
    }

    @objc func shelfSave(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard let image = ShelfStore().image(id: id) else {
            showShelfError(title: L10n.t("保存失败", "Save failed"),
                           message: L10n.t("暂存文件已被清理或无法读取。", "The shelved file was removed or can't be read."))
            return
        }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName(
            template: OutputPreferencesStore.load().fileNameTemplate
        )
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let output = ExportDecorator.decorate(image, preferences: OutputPreferencesStore.load())
                try ScreenshotOutput.writePNG(output, to: url)
            } catch {
                showShelfError(title: L10n.t("保存失败", "Save failed"), error: error)
            }
        }
    }

    @objc func shelfDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard ShelfStore().remove(id: id) else {
            showShelfError(title: L10n.t("删除失败", "Delete failed"),
                           message: L10n.t("暂存索引或相关文件无法删除，请稍后重试。",
                                           "The shelf index or its files couldn't be removed. Try again later."))
            return
        }
    }

    @objc func shelfClear() {
        let store = ShelfStore()
        let count = store.entries().count
        guard count > 0 else {
            NSSound.beep()
            return
        }
        // 批量删除暂存不可恢复：先确认（取消是默认 / 回车 / Esc，危险项红色）
        guard AlertPresentation.runDestructiveConfirmation(DestructiveConfirmations.clearShelf(count: count)) else {
            return
        }
        guard store.clear() else {
            showShelfError(title: L10n.t("清空失败", "Clear failed"),
                           message: L10n.t("暂存索引或相关文件无法删除，请稍后重试。",
                                           "The shelf index or its files couldn't be removed. Try again later."))
            return
        }
    }

    /// 暂存操作失败提示（保存 / 复制 / 删除 / 清空）：不再用 `try?` 静默吞掉错误
    func showShelfError(title: String, message: String? = nil, error: Error? = nil) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        if let message {
            alert.informativeText = message
        } else if let error {
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        alert.runModal()
    }
}
