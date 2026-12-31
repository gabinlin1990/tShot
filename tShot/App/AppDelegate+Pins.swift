import Cocoa
import ImageIO
import UniformTypeIdentifiers

// 贴图（把截图钉在屏幕上）：贴图入口 + 状态栏「贴图」子菜单 + helper 请求执行（标注 / 识别文字 / 从文件打开 / 存暂存库）
extension AppDelegate {
    /// 接线贴图 helper 的请求与状态变化（applicationDidFinishLaunching 里调一次）
    func setupPinRequests() {
        PinManager.shared.onRequest = { [weak self] message in
            self?.handlePinRequest(message)
        }
        PinManager.shared.onStateChanged = { [weak self] in
            self?.rebuildPinMenu()
        }
    }

    // MARK: - 贴图 helper 请求（helper 菜单 / 快捷键触发，主进程执行）

    private func handlePinRequest(_ message: PinHelperMessage) {
        guard let event = message.event else { return }
        switch event {
        case .requestOpenFile:
            handlePinOpenFileRequest(id: message.id, optionHeld: message.optionHeld ?? false)
        case .requestEdit:
            handlePinEditRequest(message)
        case .requestOCR:
            handlePinOCRRequest(message)
        case .requestSaveToShelf:
            handlePinSaveToShelfRequest(message)
        default:
            break
        }
    }

    /// 「从文件打开… / 从文件新建贴图…」：弹 NSOpenPanel 选图片。
    /// 默认替换当前钉图内容（窗口原地，保持中心与缩放比，按新图比例更新大小/位置）；
    /// 按住 Option = 用这张图新开一张钉图（来源记 `.file`，不在暂存库）。
    private func handlePinOpenFileRequest(id: Int?, optionHeld: Bool) {
        guard let id else { return }
        let panel = NSOpenPanel()
        panel.title = optionHeld ? L10n.t("从文件新建贴图", "New Pin from File")
                                 : L10n.t("从文件打开", "Open from File")
        panel.prompt = L10n.t("打开", "Open")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // security-scoped 守卫：start 返回 false（非沙盒下这是常态）不阻断，照样按路径读
        let access = ScopedResourceAccess(url: url)
        defer { access.end() }
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let pixelSize = Self.imagePixelSize(of: data) else {
            NSSound.beep()
            return
        }
        let screen = pinScreen(forPinID: id)
        let scale = screen?.backingScaleFactor ?? 2
        let pointSize = PinContentReplacement.baseSize(pixelSize: pixelSize, screenScale: scale)
        if optionHeld {
            PinManager.shared.pin(imageData: data, pixelSize: pixelSize, pointSize: pointSize, origin: .file)
        } else {
            PinManager.shared.replaceImage(id: id, imageData: data, pixelSize: pixelSize, pointSize: pointSize)
        }
    }

    /// 「标注（空格）」：把当前钉图交给现有标注编辑器；确认后结果写回这张钉图（位置不动、更新图/窗口），Esc 不改图
    private func handlePinEditRequest(_ message: PinHelperMessage) {
        guard let id = message.id, let path = message.path,
              let image = Self.decodeImage(atPath: path) else {
            if let path = message.path { Self.removePinTempFile(path) }
            NSSound.beep()
            return
        }
        let pointSize = CGSize(width: message.pointWidth ?? 0, height: message.pointHeight ?? 0)
        Self.removePinTempFile(path)
        MainActor.assumeIsolated {
            _ = DocumentEditFlowController.shared.openEditorForPin(image: image, pointSize: pointSize) { resultImage, resultPointSize in
                let pixelSize = CGSize(width: resultImage.width, height: resultImage.height)
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let data = ScreenshotOutput.pngData(resultImage) else { return }
                    DispatchQueue.main.async {
                        PinManager.shared.replaceImage(id: id, imageData: data,
                                                       pixelSize: pixelSize, pointSize: resultPointSize)
                    }
                }
            }
        }
    }

    /// 「识别文字」：对当前钉图图像复用现有 OCR 结果窗口流程（两段式 fast → accurate，经 ui-helper 弹面板）
    private func handlePinOCRRequest(_ message: PinHelperMessage) {
        guard let path = message.path, let image = Self.decodeImage(atPath: path) else {
            if let path = message.path { Self.removePinTempFile(path) }
            NSSound.beep()
            return
        }
        let frame = PinHelperMessage.rect(from: message.frame)
        let screen = frame.flatMap { rect in
            NSScreen.screens.first { $0.frame.intersects(rect) }
        } ?? NSScreen.main
        MainActor.assumeIsolated {
            OCRSelectionService.shared.recognize(
                croppedImage: image,
                screenRect: frame,
                screen: screen,
                source: .pin,
                onSuccess: { Self.removePinTempFile(path) },
                onError: { text in
                    Self.removePinTempFile(path)
                    UIHelperClient.shared.send(UIHelperMessage(command: .ocrError, message: text))
                })
        }
        // 兜底清理：上一轮识别还在进行时 recognize 直接 return、回调不会来
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { Self.removePinTempFile(path) }
    }

    /// 「保存至暂存库」：非截图来源（剪贴板 / 文件）的钉图把当前图像入截图暂存 / 历史
    private func handlePinSaveToShelfRequest(_ message: PinHelperMessage) {
        guard let id = message.id, let path = message.path else { return }
        let pixelWidth = message.pixelWidth ?? 0
        let pixelHeight = message.pixelHeight ?? 0
        let pointSize = CGSize(width: message.pointWidth ?? 0, height: message.pointHeight ?? 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            let saved: ShelfEntry? = data.flatMap {
                ShelfStore().add(pngData: $0, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                 pointSize: pointSize)
            }
            Self.removePinTempFile(path)
            DispatchQueue.main.async {
                if saved != nil {
                    PinManager.shared.notifyInShelf(id: id, inShelf: true)
                } else {
                    NSSound.beep()
                }
            }
        }
    }

    private func pinScreen(forPinID id: Int) -> NSScreen? {
        guard let frame = PinManager.shared.summaries.first(where: { $0.id == id })?.frame else {
            return NSScreen.main
        }
        let probe = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(probe) }
            ?? NSScreen.screens.first { $0.frame.intersects(frame) }
            ?? NSScreen.main
    }

    private static func decodeImage(atPath path: String) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }

    private static func imagePixelSize(of data: Data) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func removePinTempFile(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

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
                                  action: #selector(closeAllPins), keyEquivalent: "w")
        closeAll.keyEquivalentModifierMask = [.command, .shift]
        closeAll.target = self
        DestructiveUI.styleMenuItem(closeAll)
        pinsMenu.addItem(closeAll)

        // 隐藏 / 显示全部贴图（与右键「全部贴图 ▸」、⌃H 共用同一逻辑）
        let hideAll = NSMenuItem(title: PinMenuModel.hideAllTitle(isAllHidden: PinManager.shared.isAllHidden),
                                 action: #selector(toggleHideAllPins), keyEquivalent: "h")
        hideAll.keyEquivalentModifierMask = [.control]
        hideAll.target = self
        pinsMenu.addItem(hideAll)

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

    @objc func toggleHideAllPins() {
        if PinManager.shared.isAllHidden {
            PinManager.shared.showAll()
        } else {
            PinManager.shared.hideAll()
        }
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
