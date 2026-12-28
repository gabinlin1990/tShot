import Cocoa
import ImageIO

// 贴图（把截图钉在屏幕上）：贴图入口 + 状态栏「贴图」子菜单
extension AppDelegate {
    // MARK: - 贴图入口

    /// 贴图热键 / 菜单「贴图最近一张」：把暂存里最新一张截图贴到屏幕上；
    /// 暂存为空时退回剪贴板里的图；都没有就响一声。
    func pinLatestScreenshot() {
        let store = ShelfStore()
        // 暂存：直接把文件路径交给贴图 helper 解码，主进程不再先把整幅解进内存
        if let entry = store.entries().first, let url = store.fileURL(for: entry) {
            PinManager.shared.pin(fileURL: url,
                                 pixelSize: CGSize(width: entry.pixelWidth, height: entry.pixelHeight),
                                 pointSize: entry.pointSize)
            return
        }
        if let payload = clipboardImagePayload() {
            PinManager.shared.pin(imageData: payload.data,
                                 pixelSize: payload.pixelSize,
                                 pointSize: payload.pointSize)
        } else {
            NSSound.beep()
        }
    }

    /// 剪贴板里的图（PNG / TIFF）→ 原始字节 + 像素尺寸 + 显示点尺寸（按 1/2 像素估算）。
    /// 不解码整幅：只有像素尺寸从 ImageIO 元数据里读（`kCGImageSourceShouldCache: false`），
    /// 图片本体交给贴图 helper 子进程解码。
    private func clipboardImagePayload() -> (data: Data, pixelSize: CGSize, pointSize: CGSize)? {
        let pasteboard = NSPasteboard.general
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        for type in [NSPasteboard.PasteboardType.png, NSPasteboard.PasteboardType.tiff] {
            guard let data = pasteboard.data(forType: type), !data.isEmpty,
                  let source = CGImageSourceCreateWithData(data as CFData, options),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0 else { continue }
            let pixelSize = CGSize(width: CGFloat(width), height: CGFloat(height))
            return (data, pixelSize, CGSize(width: pixelSize.width / 2, height: pixelSize.height / 2))
        }
        return nil
    }

    @objc func menuPinLatest() {
        DispatchQueue.main.async { [weak self] in
            self?.pinLatestScreenshot()
        }
    }

    // MARK: - 贴图管理（状态栏「贴图」子菜单）

    /// 重建「贴图」子菜单：没有贴图时把入口整个藏起来；
    /// 有条目时顶部是「全部关闭」/「取消全部穿透」，下面是每张的尺寸与位置（可单独关闭 / 取消穿透）。
    func rebuildPinMenu() {
        pinsMenu.removeAllItems()
        let pins = PinManager.shared.summaries
        pinsItem.isHidden = pins.isEmpty
        guard !pins.isEmpty else { return }

        let closeAll = NSMenuItem(title: L10n.t("全部关闭", "Close All"),
                                  action: #selector(closeAllPins), keyEquivalent: "")
        closeAll.target = self
        pinsMenu.addItem(closeAll)

        // 有贴图被设成鼠标穿透（点不到）时，这里是恢复入口
        if pins.contains(where: { $0.isClickThrough }) {
            let clearAll = NSMenuItem(title: L10n.t("取消全部穿透", "Disable All Click-through"),
                                      action: #selector(clearAllPinClickThrough), keyEquivalent: "")
            clearAll.target = self
            pinsMenu.addItem(clearAll)
        }
        pinsMenu.addItem(.separator())

        for pin in pins {
            let item = NSMenuItem(title: pin.title, action: nil, keyEquivalent: "")
            item.representedObject = pin.id

            let submenu = NSMenu()
            let close = NSMenuItem(title: L10n.t("关闭", "Close"),
                                   action: #selector(closePin(_:)), keyEquivalent: "")
            close.target = self
            close.representedObject = pin.id
            submenu.addItem(close)

            // 每张贴图独立记录穿透状态：开着的显示「取消穿透」，没开的显示「鼠标穿透」
            let through = NSMenuItem(title: pin.isClickThrough
                                        ? L10n.t("取消穿透", "Disable Click-through")
                                        : L10n.t("鼠标穿透（点不到）", "Click-through (unclickable)"),
                                     action: #selector(togglePinClickThrough(_:)), keyEquivalent: "")
            through.target = self
            through.representedObject = pin.id
            through.state = pin.isClickThrough ? .on : .off
            submenu.addItem(through)

            item.submenu = submenu
            pinsMenu.addItem(item)
        }
    }

    @objc func closePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        PinManager.shared.close(id: id)
    }

    @objc func closeAllPins() {
        PinManager.shared.closeAll()
    }

    @objc func togglePinClickThrough(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        // 菜单项当前状态就是贴图的穿透状态：点一下取反
        PinManager.shared.setClickThrough(sender.state != .on, id: id)
    }

    @objc func clearAllPinClickThrough() {
        PinManager.shared.clearClickThrough()
    }
}
