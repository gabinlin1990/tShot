import Cocoa
import os

private let colorPickerLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "ColorPicker")

/// 全局取色流程（热键 / 菜单「取色」触发，不进截图选区）：
/// 权限检查（与截图同一套）→ 抓鼠标所在屏冻结画面 → 铺全屏取色遮罩（不写暂存、不弹确认动作）
/// → 鼠标移动实时显示放大镜 + 坐标 + 色值（按当前取色格式）→ 单击复制并退出 / Esc / 右键取消。
///
/// 焦点处理与截图遮罩一致（见 `CaptureFlowController.presentMask`）：
/// 遮罩铺上前把 App 顶到前台（`activate(ignoringOtherApps:)`），遮罩关掉后把焦点还给原来的前台 App。
final class ColorPickerFlowController {
    private var window: ColorPickerOverlayWindow?
    private var view: ColorPickerOverlayView?
    private var isPreparing = false
    /// 进入取色之前的前台 App：退出取色后把焦点还给它
    private var previousApp: NSRunningApplication?

    /// 是否有取色流程在进行（准备 / 遮罩在屏）——截图 / 录屏入口据此互斥
    var isBusy: Bool {
        isPreparing || window?.isVisible == true
    }

    // MARK: - 入口

    /// 开始一次全局取色（热键 / 菜单都走这里）；正在准备或遮罩已在屏时忽略
    func start() {
        guard !isBusy else { return }
        previousApp = NSWorkspace.shared.frontmostApplication

        guard ScreenPermission.isGranted else {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            // 与截图一致：系统授权弹窗只弹一次（用户拒绝过就只给自家提示）
            if ScreenPermission.shouldRequest {
                ScreenPermission.request()
            }
            ScreenPermissionAlert.present()
            return
        }
        ScreenPermission.noteGranted()

        let point = NSEvent.mouseLocation
        guard let screen = screen(containing: point) else {
            NSSound.beep()
            return
        }

        isPreparing = true
        Task { @MainActor in
            defer { self.isPreparing = false }
            do {
                // 贴图窗口算进画面（与选区截图同一口径）
                let image = try await ScreenCapturer.captureFullScreen(
                    screen,
                    includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers),
                    includesOwnWindows: true
                )
                // 生成原始分辨率冻结快照（遮罩底图 1:1 显示）
                guard let snapshot = ScreenSnapshot(image: image) else {
                    throw CaptureError.encodeFailed
                }
                self.present(screen: screen, snapshot: snapshot, cursor: point)
            } catch {
                colorPickerLogger.error("取色抓屏失败: \(error.localizedDescription, privacy: .public)")
                NSSound.beep()
            }
        }
    }

    /// 包含某个全局屏幕坐标（Cocoa 点）的屏幕；不在任何屏上时退回主屏 / 第一块屏
    private func screen(containing point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let index = WindowCapturePicker.screenIndex(containing: point, in: screens.map(\.frame)) {
            return screens[index]
        }
        return NSScreen.main ?? screens.first
    }

    // MARK: - 遮罩

    private func present(screen: NSScreen, snapshot: ScreenSnapshot, cursor: CGPoint) {
        // 与截图遮罩一致：macOS 14 新的 NSApp.activate() 在热键唤起这种后台时机不生效，
        // 只有 activate(ignoringOtherApps:) 能把 App 激活（遮罩窗口才能成为 key window 接到 Esc / 点击）
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }

        let window = ColorPickerOverlayWindow(screen: screen, snapshot: snapshot)
        guard let view = window.contentView as? ColorPickerOverlayView else { return }
        view.configure(format: ColorCopyFormatStore.load(), recentColors: RecentColorStore.load())
        view.onCopy = { [weak self] sample in
            self?.finish(sample: sample)
        }
        view.onCancel = { [weak self] in
            self?.close()
        }

        self.window = window
        self.view = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        PanelStyle.fadeIn(window, duration: PanelStyle.fadeInDuration)
        MaskEscapeMonitor.shared.start { [weak self] in
            self?.close()
        }
        // 初始光标位置（窗口坐标 = 全局屏幕坐标 - 屏幕原点）
        let local = CGPoint(x: cursor.x - screen.frame.minX, y: cursor.y - screen.frame.minY)
        view.updateCursor(local)
    }

    /// 取到颜色（单击像素 / 点中最近取色色块）：按当前格式写剪贴板 → 记进最近取色 → 收遮罩
    private func finish(sample: ColorMagnifier.Sample) {
        let value = ColorCopyFormatStore.load().string(for: sample)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        RecentColorStore.record(sample)
        colorPickerLogger.info("已取色并复制: \(value, privacy: .public)")
        close()
    }

    /// 收遮罩（Esc / 右键 / 复制完成都走这里）：断开回调、释放快照、把焦点还给原 App
    private func close() {
        guard let window else { return }
        MaskEscapeMonitor.shared.stop()
        view?.onCopy = nil
        view?.onCancel = nil
        window.makeFirstResponder(nil)
        window.close()
        window.contentView = nil
        self.window = nil
        self.view = nil
        restorePreviousApp()
    }

    /// 把焦点还给进入取色前的前台 App（macOS 14+ 用 yieldActivation 主动让出激活）
    private func restorePreviousApp() {
        guard let previousApp,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !previousApp.isActive else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: previousApp)
        } else {
            previousApp.activate(options: [])
        }
    }
}
