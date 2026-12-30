import Cocoa
import Darwin
import Foundation
import ImageIO
import os

private let pinHelperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "PinHelper")

/// 贴图子进程隔离。
///
/// 背景：每张打开的贴图都占一块窗口 backing surface（CA 的 IOSurface，实测 ~18.5MB），
/// 只要贴图开着就一直占着主进程的内存。所以贴图窗口整体搬到子进程里渲染：
/// 同一个可执行文件 + 隐藏参数 `--pin-helper`（照 `OCRHelper` 的做法），
/// 贴图开着时内存算在 helper 头上；最后一张关闭 0.3s 后 helper 退出，内存全部还给系统。
///
/// 主进程：`PinManager` 只保留镜像状态（编号 / 尺寸 / 位置 / 不透明度 / 穿透 / windowNumber），
/// 用 JSON Lines（`PinHelperWire`）给 helper 发命令；helper 回事件同步镜像。
/// 子进程：`main.swift` 顶部（`NSApplication` 之前）看到 `--pin-helper` + `TSHOT_PIN_HELPER=1`
/// 直接跑本文件起自己的 `NSApplication` 事件循环；`PinWindowController` 原样运行
/// （拖拽 / 缩放 / 滚轮 / 右键菜单 / 复制 / 保存 / 不透明度 / 鼠标穿透 / 无障碍全不变）。
enum PinHelper {
    /// 隐藏子进程入口参数
    static let flag = PinHelperProtocol.flag
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --pin-helper` 误触（那会开出一个抢不到也关不掉的空窗口进程）
    static let envKey = PinHelperProtocol.envKey

    /// 是否应作为贴图 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        PinHelperProtocol.shouldRun(arguments: arguments, environment: environment)
    }

    /// 子进程入口：起一个只跑贴图窗口的 NSApplication（不返回）
    static func runAsHelperAndExit() -> Never {
        let app = NSApplication.shared
        // 不留 Dock 图标 / 菜单栏，只当窗口宿主
        app.setActivationPolicy(.accessory)
        AppearanceSync.start()
        let server = PinHelperServer()
        // 强引用保活到 app.run() 返回（ARC 可能提前放掉只用过一次的局部变量）
        withExtendedLifetime(server) {
            app.run()
        }
        exit(0)
    }
}

/// helper 侧服务端：收主进程命令（stdin）→ 建 / 关贴图窗口 → 回事件（stdout）。
final class PinHelperServer {
    /// 活着的贴图（id → 窗口控制器）
    private var pins: [Int: PinWindowController] = [:]
    /// 位置 / 尺寸变化监听（id → observer token），窗口关闭时移除
    private var frameObservers: [Int: [NSObjectProtocol]] = [:]
    /// 合并节流的 frame 事件（每个窗口 0.15s 回一次最终位置）
    private var frameWorkItems: [Int: DispatchWorkItem] = [:]
    /// 空退出延时（最后一张贴图关掉后 0.3s 再退，给「同一批里紧接着又来 create」留窗口）
    private var emptyExitWork: DispatchWorkItem?
    /// 命令闸门：挡掉重复 / 已一致的全局隐藏、显示命令与未知 id 的替换，防主进程 ↔ helper 来回回环
    private var commandGate = PinCommandGate()

    private let output = FileHandle.standardOutput
    /// 串行写 stdout（命令处理在主线程、frame 事件在延时回调里，统一排队写整行）
    private let writeQueue = DispatchQueue(label: "tShot.PinHelper.write")
    /// 串行读 stdin（增量切行的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.PinHelper.read")
    private var lineBuffer = PinHelperLineBuffer()
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readSource: DispatchSourceRead?

    /// 空退出宽限：最后一张关闭后等这么久再退出
    static let emptyExitDelay: TimeInterval = 0.3
    /// 窗口位置 / 尺寸变化的合并节流间隔
    static let frameThrottle: TimeInterval = 0.15

    init() {
        startReadingStdin()
    }

    // MARK: - stdin（主进程命令）

    /// 从 stdin 读命令；**读到 EOF（主进程退出 / 主动关管道）直接 exit(0)**，绝不留孤儿进程
    private func startReadingStdin() {
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: readQueue)
        source.setEventHandler { [weak self] in
            guard let self else { exit(0) }
            let count = self.readBuffer.withUnsafeMutableBytes { raw in
                read(STDIN_FILENO, raw.baseAddress, raw.count)
            }
            if count > 0 {
                self.consume(Data(self.readBuffer[0..<count]))
            } else if count == 0 {
                // EOF：主进程没了，贴图窗口也没人管了
                pinHelperLogger.info("stdin EOF，helper 退出")
                exit(0)
            } else if errno != EINTR {
                pinHelperLogger.error("读 stdin 失败（errno \(errno)），helper 退出")
                exit(0)
            }
        }
        source.resume()
        readSource = source
    }

    /// 切行 + 回主线程按顺序处理（在 `readQueue` 上跑）
    private func consume(_ data: Data) {
        lineBuffer.append(data)
        var messages: [PinHelperMessage] = []
        while let message = lineBuffer.nextMessage() {
            messages.append(message)
        }
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            for message in messages {
                self?.handle(message)
            }
        }
    }

    // MARK: - stdout（往主进程回事件）

    private func send(_ message: PinHelperMessage) {
        let data = PinHelperWire.encode(message)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.output.write(contentsOf: data)
            } catch {
                // 主进程已经不读了（正在退出）：没有清理要做的，等它的 stdin 关掉我们自然退出
                pinHelperLogger.error("写 stdout 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - 命令处理（全部主线程）

    private func handle(_ message: PinHelperMessage) {
        guard let command = message.command else {
            pinHelperLogger.error("收到没有 command 的消息，忽略")
            return
        }
        switch command {
        case .create: handleCreate(message)
        case .close: handleClose(message)
        case .closeAll: handleCloseAll()
        case .setClickThrough: handleSetClickThrough(message)
        case .clearClickThrough: handleClearClickThrough()
        case .clampToScreens: handleClampToScreens()
        case .appearanceChanged: AppearanceSync.applyAndRedraw()
        case .hideAll: handleSetAllHidden(true)
        case .showAll: handleSetAllHidden(false)
        case .replaceImage: handleReplaceImage(message)
        case .setInShelf: handleSetInShelf(message)
        }
    }

    // MARK: - 全局隐藏 / 显示、替换内容、入库状态

    private func handleSetAllHidden(_ hidden: Bool) {
        guard commandGate.shouldApply(message(command: hidden ? .hideAll : .showAll)) else { return }
        commandGate.noteAppliedVisibility(hidden)
        applyAllHidden(hidden)
        send(PinHelperMessage(event: .visibility, hidden: hidden))
    }

    private func message(command: PinHelperMessage.Command) -> PinHelperMessage {
        PinHelperMessage(command: command)
    }

    /// helper 自己（右键菜单 / 快捷键）切换隐藏状态：记账 + 应用 + 通知主进程镜像
    private func toggleAllHiddenLocally() {
        let target = !commandGate.visibility.isAllHidden
        commandGate.noteLocalVisibility(hidden: target)
        applyAllHidden(target)
        send(PinHelperMessage(event: .visibility, hidden: target))
    }

    private func applyAllHidden(_ hidden: Bool) {
        for controller in pins.values {
            controller.setAllHidden(hidden)
        }
    }

    /// helper 自己（右键菜单快捷键）全部关闭：逐个关窗 → onClose 回 closed 事件清主进程镜像
    private func closeAllLocally() {
        for controller in Array(pins.values) {
            controller.close()
        }
        scheduleEmptyExitIfNeeded()
    }

    private func handleReplaceImage(_ message: PinHelperMessage) {
        guard commandGate.shouldApply(message) else { return }
        guard let id = message.id, let controller = pins[id] else { return }
        guard let path = message.path, !path.isEmpty else {
            send(PinHelperMessage(event: .replaceFailed, id: id))
            return
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            pinHelperLogger.error("贴图 #\(id) 替换内容解码失败")
            send(PinHelperMessage(event: .replaceFailed, id: id))
            return
        }
        let pointSize = CGSize(width: message.pointWidth ?? 0, height: message.pointHeight ?? 0)
        let frame = PinHelperMessage.rect(from: message.frame) ?? controller.frame
        controller.replaceImage(image, baseSize: pointSize, frame: frame)
        // 内容被替换（从文件打开 / 标注回写）后不再对应截图暂存库里的旧条目 → 右键重新给出「保存至暂存库」
        controller.setInShelf(false)
        pinHelperLogger.info("贴图 #\(id) 内容已替换：\(image.width)×\(image.height)px")
    }

    private func handleSetInShelf(_ message: PinHelperMessage) {
        guard commandGate.shouldApply(message) else { return }
        guard let id = message.id, let controller = pins[id] else { return }
        controller.setInShelf(message.inShelfState ?? true)
    }

    private func handleCreate(_ message: PinHelperMessage) {
        let id = message.id ?? 0
        // 又有新贴图了：取消「空退出」延时（同一批里连贴几张不会被退出打断）
        cancelEmptyExit()

        guard let path = message.path, !path.isEmpty else {
            pinHelperLogger.error("create 缺少图片路径（id \(id)）")
            send(PinHelperMessage(event: .loadFailed, id: id))
            scheduleEmptyExitIfNeeded()
            return
        }
        // 与 `ShelfStore.image(for:)` 同口径的懒解码：不把解码结果留进 source 的 purgeable 缓存
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            pinHelperLogger.error("贴图 #\(id) 解码失败: \(path, privacy: .private)")
            send(PinHelperMessage(event: .loadFailed, id: id))
            scheduleEmptyExitIfNeeded()
            return
        }

        var pointSize = CGSize(width: message.pointWidth ?? 0, height: message.pointHeight ?? 0)
        if pointSize.width <= 0 || pointSize.height <= 0 {
            // 主进程没给点尺寸：按 1/2 像素兜底（与历史口径一致）
            pointSize = CGSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        }
        let frame = PinHelperMessage.rect(from: message.frame)
            ?? CGRect(origin: .zero, size: pointSize)

        // 同 id 的旧窗口（重发 create）：先摘干净再建，避免同一个 id 上挂两个窗口
        if let existing = pins[id] {
            teardown(id: id)
            existing.onClose = nil
            existing.close()
        }

        let controller = PinWindowController(image: image, pointSize: pointSize, frame: frame,
                                            inShelf: message.inShelf ?? true)
        controller.id = id
        commandGate.register(id: id)
        controller.setOpacity(PinOpacity.clamped(CGFloat(message.opacity ?? 1)), remember: false)
        if message.clickThrough == true {
            controller.setClickThrough(true)
        }
        // 全部隐藏状态下又贴了一张新图：取消隐藏，保证新贴图能看见（并同步主进程镜像）
        if commandGate.revealOnCreate() {
            applyAllHidden(false)
            send(PinHelperMessage(event: .visibility, hidden: false))
        }
        controller.onClose = { [weak self] in
            guard let self else { return }
            self.teardown(id: id)
            self.send(PinHelperMessage(event: .closed, id: id))
            self.scheduleEmptyExitIfNeeded()
        }
        // 用户调了不透明度（右键菜单 / `[` `]`）→ 回传，主进程记住并同步镜像
        controller.onOpacityChanged = { [weak self] value in
            self?.send(PinHelperMessage(event: .opacity, id: id, opacity: Double(value)))
        }
        // 鼠标穿透变了（右键菜单开关 / 主进程命令）→ 回传，主进程同步镜像
        controller.onClickThroughChanged = { [weak self] on in
            self?.send(PinHelperMessage(event: .clickThrough, id: id, clickThrough: on))
        }
        controller.onShadowChanged = { [weak self] on in
            self?.send(PinHelperMessage(event: .shadow, id: id, shadow: on))
        }
        controller.onBorderChanged = { [weak self] on in
            self?.send(PinHelperMessage(event: .border, id: id, border: on))
        }
        // 右键菜单 / 快捷键请求：helper 把当前图写成临时 PNG，主进程去执行（标注 / OCR / 打开文件 / 保存到暂存）
        controller.onRequestEdit = { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard let path = Self.writeTempPNG(image: controller.image, prefix: "edit-\(id)") else { return }
            self.send(PinHelperMessage(event: .requestEdit, id: id, path: path,
                                       pixelWidth: controller.image.width,
                                       pixelHeight: controller.image.height,
                                       pointWidth: Double(controller.baseSize.width),
                                       pointHeight: Double(controller.baseSize.height),
                                       frame: PinHelperMessage.array(from: controller.frame)))
        }
        controller.onRequestOCR = { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard let path = Self.writeTempPNG(image: controller.image, prefix: "ocr-\(id)") else { return }
            self.send(PinHelperMessage(event: .requestOCR, id: id, path: path,
                                       pixelWidth: controller.image.width,
                                       pixelHeight: controller.image.height,
                                       frame: PinHelperMessage.array(from: controller.frame)))
        }
        controller.onRequestOpenFile = { [weak self] optionHeld in
            self?.send(PinHelperMessage(event: .requestOpenFile, id: id, optionHeld: optionHeld))
        }
        controller.onRequestSaveToShelf = { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard let path = Self.writeTempPNG(image: controller.image, prefix: "shelf-\(id)") else { return }
            self.send(PinHelperMessage(event: .requestSaveToShelf, id: id, path: path,
                                       pixelWidth: controller.image.width,
                                       pixelHeight: controller.image.height,
                                       pointWidth: Double(controller.baseSize.width),
                                       pointHeight: Double(controller.baseSize.height)))
        }
        controller.onRequestCloseAll = { [weak self] in
            self?.closeAllLocally()
        }
        controller.onRequestToggleHideAll = { [weak self] in
            self?.toggleAllHiddenLocally()
        }

        pins[id] = controller
        observeFrameChanges(of: controller, id: id)
        controller.present()
        send(PinHelperMessage(event: .created,
                              id: id,
                              frame: PinHelperMessage.array(from: controller.frame),
                              windowNumber: controller.window?.windowNumber ?? 0))
        pinHelperLogger.info("贴图 #\(id) 已贴出：\(image.width)×\(image.height)px → \(Int(pointSize.width))×\(Int(pointSize.height))pt")
    }

    private func handleClose(_ message: PinHelperMessage) {
        guard let id = message.id, let controller = pins[id] else { return }
        // 关窗后 PinWindowController 走 `onClose`（异步）→ 回 closed 事件 + 排空退出
        controller.close()
    }

    private func handleCloseAll() {
        for controller in Array(pins.values) {
            controller.close()
        }
        // 本来就没有贴图（比如都已被用户关掉）：照样走空退出，不留一个空 helper
        scheduleEmptyExitIfNeeded()
    }

    private func handleSetClickThrough(_ message: PinHelperMessage) {
        guard let id = message.id, let controller = pins[id] else { return }
        controller.setClickThrough(message.clickThrough ?? false)
    }

    private func handleClearClickThrough() {
        for controller in pins.values where controller.isClickThrough {
            controller.setClickThrough(false)
        }
    }

    private func handleClampToScreens() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        for controller in pins.values {
            controller.clampToVisibleScreens(screens)
        }
    }

    // MARK: - 位置 / 尺寸变化（合并节流后回 frame 事件）

    private func observeFrameChanges(of controller: PinWindowController, id: Int) {
        guard let window = controller.window else { return }
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.scheduleFrameEvent(id: id)
            }
            tokens.append(token)
        }
        frameObservers[id] = tokens
    }

    /// 拖动 / 缩放会连着来一串通知：每个窗口每 0.15s 只回一次「最后停在哪儿」
    private func scheduleFrameEvent(id: Int) {
        frameWorkItems[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let controller = self.pins[id] else { return }
            self.frameWorkItems[id] = nil
            self.send(PinHelperMessage(event: .frame,
                                       id: id,
                                       frame: PinHelperMessage.array(from: controller.frame)))
        }
        frameWorkItems[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameThrottle, execute: work)
    }

    /// 摘掉一张贴图的监听与记录（窗口关闭 / 重发 create 时调）
    private func teardown(id: Int) {
        commandGate.unregister(id: id)
        if let tokens = frameObservers.removeValue(forKey: id) {
            for token in tokens {
                NotificationCenter.default.removeObserver(token)
            }
        }
        frameWorkItems.removeValue(forKey: id)?.cancel()
        pins.removeValue(forKey: id)
    }

    // MARK: - 空退出（最后一张关掉后 0.3s 退，内存全还给系统）

    private func scheduleEmptyExitIfNeeded() {
        guard pins.isEmpty else { return }
        cancelEmptyExit()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.emptyExitWork = nil
            guard self.pins.isEmpty else { return }
            pinHelperLogger.info("贴图全部关闭，helper 退出")
            exit(0)
        }
        emptyExitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.emptyExitDelay, execute: work)
    }

    private func cancelEmptyExit() {
        emptyExitWork?.cancel()
        emptyExitWork = nil
    }
}


extension PinHelperServer {
    /// 贴图临时文件目录：主进程写、helper 读（两者同一个沙盒容器 / 同一个 tmp 目录）
    private static var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tShotPins", isDirectory: true)
    }

    /// 把当前贴图图像编码成 PNG 临时文件（请求主进程标注 / OCR / 存暂存库用）。
    /// 主进程消费完会删掉；这里只负责写。
    static func writeTempPNG(image: CGImage, prefix: String) -> String? {
        guard let data = ScreenshotOutput.pngData(image) else { return nil }
        let dir = temporaryDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(prefix)-\(UUID().uuidString).png")
            try data.write(to: url, options: .atomic)
            return url.path
        } catch {
            pinHelperLogger.error("写贴图临时 PNG 失败: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
