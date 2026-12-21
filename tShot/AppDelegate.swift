import Cocoa
import UniformTypeIdentifiers

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var maskWindows: [MaskWindow] = []
    private let hotKeyCenter = HotKeyCenter(config: HotKeyConfig.load())
    private var captureItem: NSMenuItem!
    private var settingsController: SettingsWindowController?
    private var isPreparing = false
    private var isSaving = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "tShot")
            button.image?.isTemplate = true
            button.toolTip = "tShot"
        }

        let menu = NSMenu()
        let captureItem = NSMenuItem(title: "截图", action: #selector(menuCapture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)
        self.captureItem = captureItem

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 tShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // 全局热键：别的 App 在前台时也能唤起截图（默认 ⌥⌘A，可在设置里改）
        hotKeyCenter.onPressed = { [weak self] in
            self?.startCapture()
        }
        hotKeyCenter.register()
        updateCaptureMenuShortcut()
    }

    // MARK: - 设置 / 快捷键

    /// 菜单里「截图」右侧显示的快捷键 = 当前生效的全局热键
    private func updateCaptureMenuShortcut() {
        let config = hotKeyCenter.config
        captureItem.keyEquivalent = config.menuKeyEquivalent
        captureItem.keyEquivalentModifierMask = config.menuModifierFlags
    }

    @objc private func openSettings() {
        if settingsController == nil {
            let controller = SettingsWindowController(
                currentConfig: { [weak self] in self?.hotKeyCenter.config ?? .defaultValue },
                onRecordingStateChange: { [weak self] recording in
                    guard let self else { return }
                    if recording {
                        self.hotKeyCenter.suspend()      // 录制时停用旧热键，避免按到旧组合直接弹遮罩
                    } else {
                        self.hotKeyCenter.register()     // 录完 / 取消后按当前配置恢复
                    }
                },
                onConfigChange: { [weak self] config in
                    self?.applyHotKey(config)
                }
            )
            settingsController = controller
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }

    /// 应用新快捷键：重新注册全局热键、持久化、刷新菜单展示
    private func applyHotKey(_ config: HotKeyConfig) {
        hotKeyCenter.update(config)
        config.save()
        updateCaptureMenuShortcut()
    }

    /// 状态栏菜单点「截图」：等这一轮 runloop 把菜单/提示气泡完全收掉后再开始，
    /// 否则紧接着的 activate 会让 AppKit 对系统玻璃窗口（_NSGlassEffectWindow）调 makeKeyWindow 刷警告
    @objc private func menuCapture() {
        DispatchQueue.main.async { [weak self] in
            self?.startCapture()
        }
    }

    @objc private func startCapture() {
        maskWindows.removeAll { !$0.isVisible }
        guard maskWindows.isEmpty, !isPreparing, !isSaving else { return }

        guard ScreenPermission.isGranted else {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            ScreenPermission.request()
            showPermissionAlert()
            return
        }

        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 1. 先把每块屏截成一张"冻结画面"（此时还没弹遮罩，画面就是用户正看到的样子）
                var frozen: [(screen: NSScreen, image: CGImage)] = []
                for screen in NSScreen.screens {
                    let image = try await ScreenCapturer.captureFullScreen(screen)
                    frozen.append((screen, image))
                }
                // 2. 再用这张图铺遮罩
                self.presentMask(frozen: frozen)
            } catch {
                self.showError(error)
            }
        }
    }

    /// 用冻结的截图铺遮罩：窗口不透明，画的就是刚才截到的图，底下没有真实窗口可点
    private func presentMask(frozen: [(screen: NSScreen, image: CGImage)]) {
        // 把 App 真正顶到前台，遮罩窗口才能成为 key window 接到 ESC / 回车。
        // 注意：macOS 14 新的 NSApp.activate() 在热键唤起这种后台时机不生效（实测 isActive 仍 false），
        // 只有 activate(ignoringOtherApps:) 能把 App 激活。
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        for (index, item) in frozen.enumerated() {
            let window = MaskWindow(screen: item.screen, screenshot: item.image)
            guard let view = window.contentView as? SelectionView else { continue }

            view.onCancel = { [weak self] in
                self?.closeMaskWindows()
            }
            view.onConfirm = { [weak self, weak window, weak view] viewRect, annotations in
                guard let self, let window, let view else { return }
                // 视图坐标 → 窗口坐标 → 屏幕（全局）坐标
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                self.closeMaskWindows()
                do {
                    let image = try self.composeFinalImage(screen: item.screen, fullImage: item.image,
                                                           screenRect: screenRect, viewRect: viewRect,
                                                           annotations: annotations)
                    try self.copyToPasteboard(image)
                    print("已复制到剪贴板: \(image.width)×\(image.height)（标注 \(annotations.count) 个）")
                } catch {
                    self.showError(error)
                }
            }
            view.onSave = { [weak self, weak window, weak view] viewRect, annotations in
                guard let self, let window, let view else { return }
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                do {
                    let image = try self.composeFinalImage(screen: item.screen, fullImage: item.image,
                                                           screenRect: screenRect, viewRect: viewRect,
                                                           annotations: annotations)
                    self.promptSave(image)
                } catch {
                    self.showError(error)
                }
            }

            if index == 0 {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
            } else {
                window.orderFrontRegardless()
            }
            maskWindows.append(window)
        }
    }

    private func closeMaskWindows() {
        for window in maskWindows {
            window.close()
        }
        maskWindows.removeAll()
    }

    /// 冻结整屏图 → 裁选区 → 把标注合成进去，得到最终截图
    private func composeFinalImage(screen: NSScreen, fullImage: CGImage, screenRect: CGRect,
                                   viewRect: CGRect, annotations: [Annotation]) throws -> CGImage {
        let cropped = try ScreenCapturer.crop(fullImage, screen: screen, globalRect: screenRect)
        return AnnotationRenderer.render(on: cropped, selection: viewRect, annotations: annotations)
    }

    /// 弹系统保存面板（NSSavePanel）选位置和文件名；取消则恢复遮罩继续编辑
    private func promptSave(_ image: CGImage) {
        guard let png = pngData(image) else {
            showError(SaveError.encodeFailed)
            return
        }

        isSaving = true
        defer { isSaving = false }

        // 遮罩是 screenSaver 层级，会盖住系统面板 → 先隐藏，取消后再恢复
        for window in maskWindows {
            window.orderOut(nil)
        }

        let panel = NSSavePanel()
        panel.title = "保存截图"
        panel.prompt = "保存"
        panel.nameFieldStringValue = defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try png.write(to: url, options: .atomic)
                closeMaskWindows()
                print("已保存到: \(url.path)（\(image.width)×\(image.height)）")
            } catch {
                closeMaskWindows()
                showError(SaveError.writeFailed(error.localizedDescription))
            }
        } else {
            // 取消：把遮罩原样恢复，继续编辑
            restoreMaskWindows()
        }
    }

    /// 保存面板取消后把遮罩重新显示，并把键盘焦点还给遮罩
    private func restoreMaskWindows() {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        for (index, window) in maskWindows.enumerated() {
            if index == 0 {
                window.makeKeyAndOrderFront(nil)
                if let view = window.contentView {
                    window.makeFirstResponder(view)
                }
            } else {
                window.orderFrontRegardless()
            }
        }
    }

    private func defaultSaveName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "tShot \(formatter.string(from: Date())).png"
    }

    private func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// 把截图放进系统剪贴板（PNG + TIFF 两份，粘贴到聊天/文档/预览都认）
    private func copyToPasteboard(_ image: CGImage) throws {
        guard let png = pngData(image) else {
            throw CaptureError.encodeFailed
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)

        let nsImage = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        if let tiff = nsImage.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    // MARK: - 提示

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要“屏幕录制”权限"
        alert.informativeText = """
            tShot 需要屏幕录制权限才能截取屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，然后重新打开 tShot。
            """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "截屏失败"
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}

enum SaveError: LocalizedError {
    case encodeFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .encodeFailed:
            return "无法把截图编码成 PNG。"
        case .writeFailed(let message):
            return "保存文件失败：\(message)"
        }
    }
}
