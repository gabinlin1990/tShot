import Cocoa

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!

    private var maskWindows: [MaskWindow] = []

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
    }

    @objc private func startCapture() {
        maskWindows.removeAll { !$0.isVisible }
        guard maskWindows.isEmpty else { return }

        for (index, screen) in NSScreen.screens.enumerated() {
            let window = MaskWindow(screen: screen)
            if index == 0 {
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
            maskWindows.append(window)
        }
    }
}
