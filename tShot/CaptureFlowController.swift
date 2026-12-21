import Cocoa
import UniformTypeIdentifiers
import os

private let captureLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Capture")

/// 一次截图的完整流程编排：
/// 入口守卫 → 权限检查 → 逐屏冻结截图 → 铺不透明遮罩（SelectionView）→
/// 确认（写剪贴板）/ 保存（NSSavePanel → PNG）/ 取消 / 保存取消后恢复遮罩。
/// AppDelegate 只负责状态栏菜单与热键接线，触发时调 `start()`。
final class CaptureFlowController {
    private var maskWindows: [MaskWindow] = []
    private var isPreparing = false
    private var isSaving = false
    /// 正在进行的「长截图」模式（nil = 不在长截图里）
    private var longCapture: LongCaptureController?

    /// 是否有截图相关流程在进行（遮罩在屏 / 准备 / 保存 / 长截图进行中）——录屏入口据此互斥
    var isBusy: Bool {
        maskWindows.contains { $0.isVisible } || isPreparing || isSaving || longCapture != nil
    }
    /// 打开遮罩之前的前台 App：进入长截图、遮罩退场后要把焦点还给它
    private var previousApp: NSRunningApplication?

    /// 开始一次截图（热键 / 菜单都走这里）；已有遮罩在屏上、或正在准备/保存时忽略
    func start() {
        maskWindows.removeAll { !$0.isVisible }
        guard maskWindows.isEmpty, !isPreparing, !isSaving, longCapture == nil else { return }
        previousApp = NSWorkspace.shared.frontmostApplication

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
                    // 贴图窗口算进画面：二次截图能把贴在屏幕上的图一起框进去
                    let image = try await ScreenCapturer.captureFullScreen(
                        screen,
                        includingOwnWindowNumbers: Set(PinManager.shared.windowNumbers)
                    )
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
                    try ScreenshotOutput.copyToPasteboard(image)
                    captureLogger.info("已复制到剪贴板: \(image.width)×\(image.height)（标注 \(annotations.count) 个）")
                    self.addToShelf(image: image, pointSize: screenRect.size)
                } catch {
                    self.showError(error)
                }
            }
            view.onPin = { [weak self, weak window, weak view] viewRect, annotations in
                guard let self, let window, let view else { return }
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                self.closeMaskWindows()
                do {
                    let image = try self.composeFinalImage(screen: item.screen, fullImage: item.image,
                                                           screenRect: screenRect, viewRect: viewRect,
                                                           annotations: annotations)
                    PinManager.shared.pin(image: image, pointSize: screenRect.size, near: screenRect)
                    captureLogger.info("已贴图: \(image.width)×\(image.height)（标注 \(annotations.count) 个）")
                } catch {
                    self.showError(error)
                }
            }
            view.onLongCapture = { [weak self, weak view] viewRect in
                guard let self, let view else { return }
                // 视图坐标 → 窗口坐标 → 屏幕（全局）坐标；交给长截图模式
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                self.beginLongCapture(screen: item.screen, screenRect: screenRect)
            }
            view.onSave = { [weak self, weak window, weak view] viewRect, annotations in
                guard let self, let window, let view else { return }
                let windowRect = view.convert(viewRect, to: nil)
                let screenRect = window.convertToScreen(windowRect)
                do {
                    let image = try self.composeFinalImage(screen: item.screen, fullImage: item.image,
                                                           screenRect: screenRect, viewRect: viewRect,
                                                           annotations: annotations)
                    self.promptSave(image, pointSize: screenRect.size)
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

    /// 从遮罩切到长截图模式：遮罩退场 → 还焦点给原 App → 选区滚动监测 + 左侧预览 + 实时拼接
    private func beginLongCapture(screen: NSScreen, screenRect: CGRect) {
        guard longCapture == nil else { return }
        closeMaskWindows()

        let controller = LongCaptureController(
            screen: screen,
            selectionScreenRect: screenRect,
            previousApp: previousApp
        )
        controller.onFinish = { [weak self] in
            self?.longCapture = nil
        }
        longCapture = controller
        controller.start()
    }

    private func closeMaskWindows() {
        for window in maskWindows {
            window.close()
        }
        maskWindows.removeAll()
    }

    /// 让当前还开着的截图遮罩立即恢复默认工具样式（设置窗口点「恢复默认工具样式」时调用）
    func resetToolStyles() {
        for window in maskWindows {
            (window.contentView as? SelectionView)?.resetStyleToDefault()
        }
    }

    /// 冻结整屏图 → 裁选区 → 把标注合成进去，得到最终截图
    private func composeFinalImage(screen: NSScreen, fullImage: CGImage, screenRect: CGRect,
                                   viewRect: CGRect, annotations: [Annotation]) throws -> CGImage {
        let cropped = try ScreenCapturer.crop(fullImage, screen: screen, globalRect: screenRect)
        return AnnotationRenderer.render(on: cropped, selection: viewRect, annotations: annotations)
    }

    /// 截图成功（复制 / 保存）后顺手存入「截图暂存」（最近 N 张，存满丢最旧）
    private func addToShelf(image: CGImage, pointSize: CGSize) {
        if ShelfStore().add(image: image, pointSize: pointSize) != nil {
            captureLogger.info("已存入截图暂存（最多 \(ShelfStore.loadMaxCount()) 张）")
        }
    }

    /// 弹系统保存面板（NSSavePanel）选位置和文件名；取消则恢复遮罩继续编辑
    private func promptSave(_ image: CGImage, pointSize: CGSize) {
        isSaving = true
        defer { isSaving = false }

        // 遮罩是 screenSaver 层级，会盖住系统面板 → 先隐藏，取消后再恢复
        for window in maskWindows {
            window.orderOut(nil)
        }

        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.prompt = L10n.t("保存", "Save")
        panel.nameFieldStringValue = ScreenshotOutput.defaultSaveName()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ScreenshotOutput.writePNG(image, to: url)
                closeMaskWindows()
                captureLogger.info("已保存到: \(url.path, privacy: .public)（\(image.width)×\(image.height)）")
                addToShelf(image: image, pointSize: pointSize)
            } catch {
                closeMaskWindows()
                showError(error)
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

    // MARK: - 提示

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.t("需要“屏幕录制”权限", "Screen Recording permission needed")
        alert.informativeText = L10n.t("""
            tShot 需要屏幕录制权限才能截取屏幕画面。

            请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 tShot，然后重新打开 tShot。
            """, """
            tShot needs Screen Recording permission to capture the screen.

            Please enable tShot in System Settings → Privacy & Security → Screen Recording, then reopen tShot.
            """)
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenPermission.openSettings()
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.t("截屏失败", "Capture failed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.runModal()
    }
}
