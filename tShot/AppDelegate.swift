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
        let captureItem = NSMenuItem(title: "截图", action: #selector(startCapture), keyEquivalent: "s")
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

    @objc private func startCapture() {
        maskWindows.removeAll { !$0.isVisible }
        guard maskWindows.isEmpty else { return }

        // 把 App 顶到最前，遮罩窗口一出现就拿到键盘焦点（热键从别的 App 唤起时尤其需要）
        NSApp.activate()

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
                self.captureAndDebugSave(screen: screen)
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

    // MARK: - 截屏（本课先抓整屏存桌面看效果，第 8 课再裁剪）

    private func captureAndDebugSave(screen: NSScreen) {
        Task { @MainActor in
            do {
                // 遮罩刚关，等窗口服务器把画面更新掉再抓
                try await Task.sleep(nanoseconds: 90_000_000)
                let image = try await ScreenCapturer.captureScreen(screen)
                saveDebugPNG(image)
            } catch {
                showError(error)
            }
        }
    }

    private func saveDebugPNG(_ image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/tShot-debug.png")
        do {
            try data.write(to: url)
            print("已保存整屏截图: \(url.path)  (\(image.width)×\(image.height))")
        } catch {
            print("写文件失败: \(error)")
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
