import Cocoa

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var maskWindows: [MaskWindow] = []
    private let hotKeyCenter = HotKeyCenter()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "tShot")
            button.image?.isTemplate = true
            button.toolTip = "tShot"
        }

        let menu = NSMenu()
        let captureItem = NSMenuItem(title: "截图", action: #selector(menuCapture), keyEquivalent: "s")
        captureItem.target = self
        menu.addItem(captureItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 tShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // 全局热键：别的 App 在前台时也能唤起截图（默认 ⌥⌘A）
        hotKeyCenter.onPressed = { [weak self] in
            self?.startCapture()
        }
        hotKeyCenter.register()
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
        guard maskWindows.isEmpty else { return }

        // 把 App 真正顶到前台，遮罩窗口才能成为 key window 接到 ESC / 回车。
        // 注意：macOS 14 新的 NSApp.activate() 在热键唤起这种后台时机不生效（实测 isActive 仍 false），
        // 只有 activate(ignoringOtherApps:) 能把 App 激活（有 deprecation 警告，但实测有效）。
        // 已经在最前时不要重复激活，否则可能对系统玻璃窗口（_NSGlassEffectWindow）调 makeKeyWindow 刷警告。
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        guard ScreenPermission.isGranted else {
            ScreenPermission.request()
            showPermissionAlert()
            return
        }

        for (index, screen) in NSScreen.screens.enumerated() {
            let window = MaskWindow(screen: screen)
            guard let view = window.contentView as? SelectionView else { continue }

            view.onCancel = { [weak self] in
                self?.closeMaskWindows()
            }
            view.onConfirm = { [weak self, weak window, weak view] viewRect in
                guard let self, let window, let view else { return }
                // 视图坐标 → 窗口坐标 → 屏幕（全局）坐标
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                self.closeMaskWindows()
                print("选区（屏幕坐标）: \(screenRect)")
                self.captureSelection(screen: screen, screenRect: screenRect)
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

    // MARK: - 截屏 → 剪贴板

    private func captureSelection(screen: NSScreen, screenRect: CGRect) {
        Task { @MainActor in
            do {
                // 遮罩刚关，等窗口服务器把画面更新掉再抓
                try await Task.sleep(nanoseconds: 90_000_000)
                let image = try await ScreenCapturer.capture(screen: screen, globalRect: screenRect)
                try copyToPasteboard(image)
                print("已复制到剪贴板: \(image.width)×\(image.height)")
            } catch {
                showError(error)
            }
        }
    }

    /// 把截图放进系统剪贴板（PNG + TIFF 两份，粘贴到聊天/文档/预览都认）
    private func copyToPasteboard(_ image: CGImage) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else {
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
