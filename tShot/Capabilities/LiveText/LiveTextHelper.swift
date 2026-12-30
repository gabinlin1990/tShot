import Cocoa
import CoreGraphics
import Darwin
import Foundation
import VisionKit

/// 截图选字子进程（系统 Live Text）。
///
/// 背景：#85 实测 VisionKit 的 `ImageAnalysisOverlayView` + `ImageAnalyzer` 会把约 10–14 MB 的
/// 识别缓存留在进程里（`analysis = nil` + 移出视图也不回落），只能等进程退出回收。
/// 所以选区遮罩里点「选字」后，主进程把**选区紧致裁剪图**交到这里，由本 helper 开一个无边框面板
/// 显示裁剪图并挂系统 Live Text 覆盖层：拖选、高亮、跨行选字、⌘C 复制全部交给系统；
/// 用户复制（0.3s 后自动退） / 按 Esc / 点选区外 / 空闲 30s 后进程退出，VisionKit 的整块内存随之还给系统。
///
/// 入口：`main.swift` 顶部（`NSApplication` 之前）看到 `--livetext-helper <requestPath>` +
/// `TSHOT_LIVETEXT_HELPER=1` → 校验请求 → 起一个 accessory 的 `NSApplication` 显示选字面板。
/// 事件：stdout 按 JSON Lines 回报 analyzing / ready / copied / closed / failed（`LiveTextHelperEvent`）。
/// 生命周期兜底：stdin 读到 EOF（主进程退出 / 主动关管道）立刻退出，绝不留孤儿进程。
enum LiveTextHelper {
    static let flag = LiveTextHelperProtocol.flag
    static let envKey = LiveTextHelperProtocol.envKey

    /// 是否应作为选字 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        LiveTextHelperProtocol.shouldRun(arguments: arguments, environment: environment)
    }

    /// 子进程入口：校验请求 → 起 accessory NSApplication 显示选字面板（不返回）
    @MainActor
    static func runAsHelperAndExit(arguments: [String] = CommandLine.arguments) -> Never {
        guard let flagIndex = arguments.firstIndex(of: flag), flagIndex + 1 < arguments.count else {
            FileHandle.standardError.write(Data("missing request path\n".utf8))
            exit(2)
        }
        do {
            guard ProcessInfo.processInfo.environment[envKey] == "1",
                  isTrustedHelperContext() else {
                throw LiveTextRequestFiles.Failure.permissions
            }
            let request = try LiveTextRequestFiles.readValidatedRequest(atPath: arguments[flagIndex + 1])
            guard let image = LiveTextRequestFiles.loadImage(from: request) else {
                throw LiveTextRequestFiles.Failure.invalidFile
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let controller = LiveTextHelperController(request: request, image: image)
            withExtendedLifetime(controller) {
                controller.start()
                app.run()
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("livetext-helper: \(error)\n".utf8))
            exit(2)
        }
    }

    /// 取进程可执行文件路径（proc_pidpath）
    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// 纵深防御：环境标记 + 父进程可执行文件 = 自身（与 `OCRHelper.isTrustedHelperContext` 同口径）
    static func isTrustedHelperContext(environment: [String: String] = ProcessInfo.processInfo.environment,
                                       parentPID: pid_t = getppid()) -> Bool {
        guard environment[envKey] == "1" else { return false }
        guard let parentPath = executablePath(of: parentPID),
              let ownPath = executablePath(of: getpid()) else { return false }
        return LiveTextHelperProtocol.isTrustedParent(parentPath: parentPath, ownPath: ownPath)
    }
}

/// 本地键盘监听闭包里跨 `MainActor.assumeIsolated` 返回值用的 Sendable 盒（NSEvent 在 AppKit 里非 Sendable）
private final class LiveTextEventBox: @unchecked Sendable {
    let event: NSEvent?
    init(_ event: NSEvent?) { self.event = event }
}

/// 无边框、可成为 key 的面板（选字要接鼠标拖选与 ⌘C）
final class LiveTextPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 提示条（底部小胶囊）：画圆角深色底 + 居中白字，显示「正在识别文字… / 拖选文字 · ⌘C 复制 · Esc 退出 / 已复制 …」
@MainActor
final class LiveTextHintView: NSView {
    var text: String = "" {
        didSet {
            if oldValue != text {
                needsDisplay = true
                setAccessibilityLabel(text)
            }
        }
    }

    static let font = NSFont.systemFont(ofSize: LiveTextPanelLayout.hintFontSize, weight: .medium)

    static func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
    }

    /// 提示胶囊尺寸（文字宽高 + 内边距）
    static func size(for text: String) -> CGSize {
        let measured = attributed(text).size()
        return CGSize(width: ceil(max(measured.width, 1)) + LiveTextPanelLayout.hintPadding.width * 2,
                      height: ceil(max(measured.height, 1)) + LiveTextPanelLayout.hintPadding.height * 2)
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(calibratedWhite: 0.08, alpha: 0.9).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.16).setStroke()
        path.lineWidth = 1
        path.stroke()
        let attributed = Self.attributed(text)
        let size = attributed.size()
        attributed.draw(at: CGPoint(x: (bounds.width - size.width) / 2,
                                    y: (bounds.height - size.height) / 2))
    }
}

/// 选字面板控制器（只在 helper 进程里跑）：面板 + 提示条 + Live Text 覆盖层 + 键盘 / 菜单 / 超时。
@MainActor
final class LiveTextHelperController: NSObject, NSApplicationDelegate, NSWindowDelegate,
                                      ImageAnalysisOverlayViewDelegate {
    private let request: LiveTextHelperRequest
    private let image: CGImage
    private var state = LiveTextSessionState()

    private var panel: LiveTextPanelWindow?
    private var hintPanel: NSPanel?
    private var hintView: LiveTextHintView?
    private var imageView: NSImageView?
    private var overlay: ImageAnalysisOverlayView?
    private var analysisTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var idleWork: DispatchWorkItem?
    private var autoExitWork: DispatchWorkItem?
    private var stdinSource: DispatchSourceRead?
    /// 面板真正成为过 key 之后，失去 key（点了别的 App / 桌面）才算「点了选区外」，避免启动瞬间误退
    private var didBecomeKey = false
    private var didExit = false

    init(request: LiveTextHelperRequest, image: CGImage) {
        self.request = request
        self.image = image
        super.init()
    }

    /// 启动：接管 app 生命周期，注册 stdin EOF 兜底
    func start() {
        NSApp.delegate = self
        installStdinWatch()
    }

    // MARK: - stdin EOF 兜底（主进程没了 → 立刻退出）

    private func installStdinWatch() {
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO,
                                                   queue: DispatchQueue(label: "tShot.LiveTextHelper.stdin"))
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 64)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count == 0 || (count < 0 && errno != EINTR) {
                // EOF：主进程已经退出 / 主动关了管道，不能留孤儿进程
                exit(0)
            }
            // 主进程不需要发命令；读到任何字节都忽略
        }
        source.resume()
        stdinSource = source
    }

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        presentPanel()
        startAnalysis()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 最小主菜单：只放 Edit → Copy（⌘C）。#85 实测：系统 Live Text 的 ⌘C 依赖菜单项走响应链；
    /// 这里另外还在本地键盘监听里直接读 `overlay.selectedText` 写剪贴板（更可控，见 handleKeyDown）。
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "tShot", action: nil, keyEquivalent: "")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: L10n.t("编辑", "Edit"))
        edit.addItem(withTitle: L10n.t("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    // MARK: - 面板

    private func presentPanel() {
        let screenFrame = request.screenFrameValue ?? NSScreen.main?.frame ?? .zero
        let selection = request.screenRectValue ?? screenFrame
        guard let windowFrame = LiveTextPanelLayout.windowFrame(selectionScreen: selection) else {
            shutdown(reason: .escape)
            return
        }
        let window = LiveTextPanelWindow(contentRect: windowFrame, styleMask: [.borderless],
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.delegate = self

        let content = NSView(frame: CGRect(origin: .zero, size: windowFrame.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        content.layer?.cornerRadius = 2
        content.layer?.masksToBounds = true
        let imageFrame = LiveTextPanelLayout.imageFrame(windowSize: windowFrame.size)
        let imageView = NSImageView(frame: imageFrame)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.autoresizingMask = [.width, .height]
        imageView.image = NSImage(cgImage: image, size: imageFrame.size)
        imageView.setAccessibilityElement(false)
        content.addSubview(imageView)

        let overlay = ImageAnalysisOverlayView(frame: imageFrame)
        overlay.autoresizingMask = [.width, .height]
        overlay.trackingImageView = imageView
        // #85：必须显式打开 textSelection（默认 none 完全没反应）；隐藏系统补充界面（-5.5MB 且没有按钮）
        overlay.preferredInteractionTypes = [.textSelection]
        overlay.isSupplementaryInterfaceHidden = true
        overlay.delegate = self
        overlay.setAccessibilityElement(false)
        content.addSubview(overlay)

        window.contentView = content
        self.panel = window
        self.imageView = imageView
        self.overlay = overlay

        // 提示条浮窗（不吃鼠标，点它视同点外面）
        let hintText = hintText(for: state.hint)
        let hintSize = LiveTextHintView.size(for: hintText)
        let hintFrame = LiveTextPanelLayout.hintFrame(selectionScreen: selection,
                                                      screenFrame: screenFrame, hintSize: hintSize)
        let hintPanel = NSPanel(contentRect: hintFrame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        hintPanel.isReleasedWhenClosed = false
        hintPanel.backgroundColor = .clear
        hintPanel.isOpaque = false
        hintPanel.hasShadow = false
        hintPanel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        hintPanel.ignoresMouseEvents = true
        hintPanel.hidesOnDeactivate = false
        hintPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let hintView = LiveTextHintView(frame: CGRect(origin: .zero, size: hintSize))
        hintView.text = hintText
        hintPanel.contentView = hintView
        self.hintPanel = hintPanel
        self.hintView = hintView

        // 键盘监听（本地）：Esc 退出、⌘C 复制选中文字（不依赖主菜单响应链）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // assumeIsolated 的返回值要求 Sendable，而 NSEvent 在 AppKit 里是 @_nonSendable(_assumed)：
            // 用 @unchecked Sendable 盒把返回的 NSEvent? 带出来（本地事件监听本就在主线程回调）
            let box = MainActor.assumeIsolated { LiveTextEventBox(self.handleKeyDown(event)) }
            return box.event
        }

        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKey()
        hintPanel.orderFrontRegardless()
        // 启动瞬间偶尔激活抖动（#85 遇到 window.isKeyWindow 瞬时 false）：补一拍再抢一次 key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.didExit, let panel = self.panel, !panel.isKeyWindow else { return }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - 分析与状态机

    private func startAnalysis() {
        notify(.analyzing())
        apply(actions: [.updateHint(state.hint)])
        guard ImageAnalyzer.isSupported else {
            finishAnalysis(with: nil, failureMessage: L10n.t("当前系统不支持 Live Text", "Live Text isn't supported on this system"))
            return
        }
        let analyzer = ImageAnalyzer()
        let configuration = ImageAnalyzer.Configuration([.text])
        let image = self.image
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            let analysis: ImageAnalysis?
            let failure: String?
            do {
                analysis = try await analyzer.analyze(image, orientation: .up, configuration: configuration)
                failure = nil
            } catch {
                analysis = nil
                failure = error.localizedDescription
            }
            await MainActor.run { [weak self] in
                self?.finishAnalysis(with: analysis, failureMessage: failure)
            }
        }
    }

    private func finishAnalysis(with analysis: ImageAnalysis?, failureMessage: String?) {
        guard !didExit else { return }
        if let analysis {
            overlay?.analysis = analysis
            overlay?.setContentsRectNeedsUpdate()
            let hasText = analysis.hasResults(for: .text)
            apply(actions: state.analysisFinished(hasText: hasText))
            notify(.ready())
        } else {
            let message = failureMessage ?? L10n.t("识别失败", "Recognition failed")
            apply(actions: state.analysisFailed(message))
            notify(.failed(message))
        }
        scheduleIdleTimeout()
    }

    private func scheduleIdleTimeout() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.didExit else { return }
            self.apply(actions: self.state.idleTimeoutFired())
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + LiveTextSessionState.idleTimeout, execute: work)
    }

    /// 状态机吐出的动作 → 界面 / 剪贴板 / 退出
    private func apply(actions: [LiveTextAction]) {
        for action in actions {
            switch action {
            case .updateHint(let hint):
                updateHint(hint)
            case .copySelectionToPasteboard:
                copySelectionToPasteboard()
            case .beep:
                NSSound.beep()
            case .scheduleAutoExit:
                idleWork?.cancel()
                autoExitWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.didExit else { return }
                    self.apply(actions: self.state.autoExitFired())
                }
                autoExitWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + LiveTextSessionState.autoExitDelay, execute: work)
            case .exit(let reason):
                shutdown(reason: reason)
            }
        }
    }

    private func copySelectionToPasteboard() {
        guard let overlay else { return }
        let text = overlay.selectedText
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        notify(.copied())
    }

    private func updateHint(_ hint: LiveTextHint) {
        guard let hintView, let hintPanel else { return }
        let text = hintText(for: hint)
        hintView.text = text
        let size = LiveTextHintView.size(for: text)
        let screenFrame = request.screenFrameValue ?? NSScreen.main?.frame ?? .zero
        let selection = request.screenRectValue ?? screenFrame
        let frame = LiveTextPanelLayout.hintFrame(selectionScreen: selection,
                                                  screenFrame: screenFrame, hintSize: size)
        hintView.frame = CGRect(origin: .zero, size: size)
        hintPanel.setFrame(frame, display: true)
    }

    private func hintText(for hint: LiveTextHint) -> String {
        switch hint {
        case .analyzing:
            return L10n.t("正在识别文字…", "Recognizing text…")
        case .ready:
            return L10n.t("拖选文字 · ⌘C 复制 · Esc 退出", "Drag to select text · ⌘C to copy · Esc to quit")
        case .selected:
            return L10n.t("已选中 · ⌘C 复制 · Esc 退出", "Selected · ⌘C to copy · Esc to quit")
        case .noText:
            return L10n.t("没有识别到文字 · Esc 退出", "No text found · Esc to quit")
        case .copied:
            return L10n.t("已复制", "Copied")
        case .failed(let message):
            return L10n.t("识别失败：%@ · Esc 退出", "Recognition failed: %@ · Esc to quit", message)
        }
    }

    // MARK: - 输入

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard !didExit else { return nil }
        if event.keyCode == 53 {   // Esc
            apply(actions: state.escape())
            return nil
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 8, flags == .command {   // ⌘C
            apply(actions: state.copyRequested())
            return nil
        }
        // 选字面板不需要其它按键：吞掉，免得系统响铃
        return nil
    }

    // MARK: - ImageAnalysisOverlayViewDelegate

    func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) {
        guard !didExit else { return }
        let hasSelection = overlayView.hasActiveTextSelection
        if hasSelection != state.hasSelection {
            idleWork?.cancel()
            apply(actions: state.selectionChanged(hasSelection: hasSelection))
            scheduleIdleTimeout()
        }
    }

    /// 右键菜单裁剪（#85：`shouldShowMenuForEvent` 不生效，只能在这里返回**新建**菜单 + 新建菜单项）
    func overlayView(_ overlayView: ImageAnalysisOverlayView, updatedMenuFor menu: NSMenu,
                     for event: NSEvent, at point: CGPoint) -> NSMenu {
        guard let kept = LiveTextMenuFilter.keptTitles(menu.items.map(\.title)) else { return menu }
        let trimmed = NSMenu(title: menu.title)
        for item in menu.items where kept.contains(item.title) {
            let copy = NSMenuItem(title: item.title, action: item.action, keyEquivalent: item.keyEquivalent)
            if LiveTextMenuFilter.isTextCopyItem(title: item.title) {
                // 「复制文字」走自己的复制流程：写剪贴板 + 反馈「已复制」+ 0.3s 自动退出
                copy.target = self
                copy.action = #selector(menuCopyText(_:))
            } else {
                copy.target = item.target
            }
            trimmed.addItem(copy)
        }
        return trimmed
    }

    @objc private func menuCopyText(_ sender: Any?) {
        guard !didExit else { return }
        apply(actions: state.copyRequested())
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        didBecomeKey = true
    }

    func windowDidResignKey(_ notification: Notification) {
        guard didBecomeKey, !didExit, (notification.object as? NSWindow) === panel else { return }
        apply(actions: state.clickOutside())
    }

    // MARK: - 退出

    private func shutdown(reason: LiveTextExitReason) {
        guard !didExit else { return }
        didExit = true
        idleWork?.cancel()
        autoExitWork?.cancel()
        analysisTask?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        notify(.closed(reasonName(reason)))
        exit(0)
    }

    private func reasonName(_ reason: LiveTextExitReason) -> String {
        switch reason {
        case .escape: return "escape"
        case .clickOutside: return "clickOutside"
        case .copied: return "copied"
        case .idleTimeout: return "idleTimeout"
        }
    }

    private func notify(_ event: LiveTextHelperEvent) {
        FileHandle.standardOutput.write(LiveTextHelperWire.encode(event))
    }
}
