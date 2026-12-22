import Cocoa

/// 把「选区裁剪 → OCR 识别 → 结果浮窗 / 错误文案」串起来的胶水层。
/// 只在主线程调用；不直接 import Vision（引擎藏在 `OCRService.live` 里）。
@MainActor
final class OCRSelectionService {
    /// App 里用的那一份：记住「正在识别」状态和结果浮窗的强引用
    static let shared = OCRSelectionService()

    private var isRunning = false
    /// 结果浮窗的强引用（AppKit 不会替你持有 controller，浮窗关掉才放手）
    private var panelController: OCRResultPanelController?

    private init() {}

    /// 识别选区内的文字：
    /// - 识别期间在选区上方显示「正在识别文字…」转圈提示（`screenRect` 是选区的全局屏幕坐标）
    /// - 识别到文字 → 收提示、弹结果浮窗（只读可复制），关窗后键盘还给原来的截图遮罩
    /// - 没识别到文字 / 出图失败 / 引擎报错 → 收提示、`onError` 拿文案（主线程回调）
    /// - 上一次还在识别中 → 这次直接忽略（避免连按 O 叠多次识别）
    func recognize(fullImage: CGImage,
                   viewSize: CGSize,
                   selection: CGRect,
                   screenRect: CGRect? = nil,
                   screen: NSScreen? = nil,
                   onSuccess: (() -> Void)? = nil,
                   onError: @escaping (String) -> Void) {
        guard !isRunning else { return }
        let cropped = OCRCrop.crop(from: fullImage, viewSize: viewSize, selection: selection)
        recognize(croppedImage: cropped, screenRect: screenRect, screen: screen,
                  onSuccess: onSuccess, onError: onError)
    }

    /// 直接识别已裁剪好的选区图（低内存快照按选区解码后传入，不必把整屏原图解码进内存）
    func recognize(croppedImage: CGImage?,
                   screenRect: CGRect? = nil,
                   screen: NSScreen? = nil,
                   onSuccess: (() -> Void)? = nil,
                   onError: @escaping (String) -> Void) {
        guard !isRunning else { return }
        guard let cropped = croppedImage else {
            onError(L10n.t("选区里没有可识别的画面（选区太小或超出屏幕）。", "The selection has nothing recognizable (too small or off-screen)."))
            return
        }

        isRunning = true
        let options = OCROptionsStore.options()
        OCRProgressHUD.shared.show(selectionScreen: screenRect)
        Task { @MainActor in
            defer { self.isRunning = false }
            do {
                let text = try await OCRService.live.recognizeText(in: cropped, options: options).text
                OCRProgressHUD.shared.hide()
                if text.isEmpty {
                    onError(L10n.t("没有识别到文字", "No text recognized"))
                } else {
                    self.present(text: text, level: options.level, screen: screen)
                    onSuccess?()
                }
            } catch {
                OCRProgressHUD.shared.hide()
                onError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: - 浮窗

    private func present(text: String, level: OCRRecognitionLevel, screen: NSScreen?) {
        // 记住遮罩窗口：浮窗关掉后要把键盘焦点还给它（Esc / 回车 / 再按 O 才能继续用）
        let maskWindow = NSApp.keyWindow
        let controller = OCRResultPanelController(text: text, screen: screen ?? maskWindow?.screen ?? NSScreen.main, level: level)
        controller.onClose = { [weak self, weak maskWindow] in
            Self.restoreKeyWindow(maskWindow)
            self?.panelController = nil
        }
        panelController = controller
        controller.present()
    }

    /// 把键盘焦点还给截图遮罩（内容视图 = SelectionView）
    private static func restoreKeyWindow(_ window: NSWindow?) {
        guard let window, window.isVisible else { return }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        if let view = window.contentView {
            window.makeFirstResponder(view)
        }
    }
}
