//
//  MaskWindow.swift
//  tShot
//
//  Created by 林嘉斌 on 2026/12/21.
//

import Cocoa

class MaskWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        setFrame(screen.frame, display: true)
        contentView = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
    }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 53 else {
            super.keyDown(with: event)
            return
        }
        // ESC(键码 53)：关掉所有遮罩窗口
        for window in NSApp.windows {
            (window as? MaskWindow)?.close()
        }
    }
}
