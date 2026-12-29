import Cocoa
import Darwin
import Foundation
import os

private let longCaptureHelperLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "LongCaptureHelper")

/// 长截图抓帧 / 配准 / 拼接的子进程隔离。
///
/// 背景：长截图会话期间 SCStream 的采样缓冲池、mmap 帧缓冲、`CanvasBuffer` 画布、重配准的中间缓冲
/// 全都在主进程里 —— 打开峰值 +~85MB、取消后还留 +~24MB。把这块整体搬到子进程里：
/// 同一个可执行文件 + 隐藏参数 `--longcapture-helper`（照 `OCRHelper` / `PinHelper` 的做法），
/// 主进程只留选区边框遮罩、预览面板、滚轮监听与导出（剪贴板 / 贴图 / 保存面板）。
///
/// 主进程：`LongCaptureController` + `LongCaptureHelperClient`（JSON Lines，`LongCaptureHelperWire`）：
/// - 下发：`start`（屏幕 / 选区 / 窗口号 / 预览尺寸 / StitchConfig / 私有工作目录）、`hintDirection`、
///   `pause` / `resume`、`export`（导出成品 PNG 到工作目录）、`stop`；
/// - 只收：`canvas`（小字段 + 预览缩略图文件路径，**不回传整幅画布**）、`fatal`、`exported` / `exportFailed`。
/// 子进程：`main.swift` 顶部（`NSApplication` 之前）看到 `--longcapture-helper` + `TSHOT_LONGCAPTURE_HELPER=1`
/// 直接跑本文件；`LongCaptureHelperServer` 收 stdin 命令驱动 `LongCaptureEngine`（抓帧 + 配准 + 画布全在里面）。
/// 生命周期：主进程结束时 stdin 关掉（EOF）→ helper 立刻 `exit(0)`，绝不留孤儿进程；
/// helper 意外退出 → 主进程 `onExit` 收尾：在等的导出请求全部失败、弹明确错误、关浮窗（`onFinish`）。
enum LongCaptureHelper {
    static let flag = LongCaptureHelperProtocol.flag
    static let envKey = LongCaptureHelperProtocol.envKey

    /// 是否应作为长截图 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        LongCaptureHelperProtocol.shouldRun(arguments: arguments, environment: environment)
    }

    /// 子进程入口：**不初始化 `NSApplication.shared`**（helper 不开窗、不接界面事件，只需要主队列 +
    /// `NSScreen` 屏幕信息），直接用 `dispatchMain()` 跑主队列，stdin 命令驱动 `LongCaptureEngine`（不返回）。
    ///
    /// 为什么能去掉：`NSApplication.shared` 启动要 55–90ms，而 helper 只用 `NSScreen.screens`
    /// 取 displayID / frame / backingScaleFactor；bench 实测不建 NSApplication 也能用（也不会隐式建 NSApp），
    /// 首次约 40–50ms、之后命中缓存 ~0.02ms —— `LongCaptureHelperServer.init` 里先预热，正好和主进程
    /// 等浮窗上屏的空档重叠（见 `~/alma/scratch/rt-anomaly-lcbench/REPORT.md`）。
    static func runAsHelperAndExit() -> Never {
        // 强引用保活到进程退出（dispatchMain 不返回；ARC 可能提前放掉只用过一次的局部变量）
        helperServer = LongCaptureHelperServer()
        dispatchMain()
    }

    /// `runAsHelperAndExit` 里创建的 server（生命周期 = 整个 helper 进程）
    private static var helperServer: LongCaptureHelperServer?
}

/// helper 侧服务端：收主进程命令（stdin）→ 驱动 `LongCaptureEngine` → 回事件（stdout）。
final class LongCaptureHelperServer {
    private var engine: LongCaptureEngine?
    private var workDirectory: URL?
    /// start 之前到的滚轮方向提示（用户手快在 helper 起来之前就滚了）：起引擎后补喂一次
    private var pendingDirectionHint: LongCaptureHelperDirection?

    private let output = FileHandle.standardOutput
    /// 串行写 stdout（画布事件在 workQueue、导出回包在 Task、fatal 在主线程：统一排队写整行）
    private let writeQueue = DispatchQueue(label: "tShot.LongCaptureHelper.write")
    /// 串行读 stdin（增量切行的缓冲区只在这条队列上动）
    private let readQueue = DispatchQueue(label: "tShot.LongCaptureHelper.read")
    private var lineBuffer = LongCaptureHelperLineBuffer()
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var readSource: DispatchSourceRead?

    init() {
        // 预热屏幕查询：主进程拉起 helper 后还要等选区遮罩 / 预览面板真正上屏（CGWindowList 同步）
        // 才发 `start`，这段空档里先把首次 `NSScreen.screens`（连 WindowServer，约 40–50ms）在主队列做掉；
        // 等 `start` 到达时 `handleStart` 现查拿到的已是缓存（~0.02ms）。不缓存结果本身：
        // 选择口径仍是「现查 `NSScreen.screens` 按 displayID 找第一块匹配」，避免屏幕配置变化后过期。
        DispatchQueue.main.async {
            _ = NSScreen.screens
        }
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
                // EOF：主进程没了，长截图会话也没人管了
                longCaptureHelperLogger.info("stdin EOF，长截图 helper 退出")
                exit(0)
            } else if errno != EINTR {
                longCaptureHelperLogger.error("读 stdin 失败（errno \(errno)），长截图 helper 退出")
                exit(0)
            }
        }
        source.resume()
        readSource = source
    }

    /// 切行 + 回主线程按顺序处理（在 `readQueue` 上跑）
    private func consume(_ data: Data) {
        lineBuffer.append(data)
        var messages: [LongCaptureHelperMessage] = []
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

    private func send(_ message: LongCaptureHelperMessage) {
        let data = LongCaptureHelperWire.encode(message)
        writeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.output.write(contentsOf: data)
            } catch {
                // 主进程已经不读了（正在退出）：没有清理要做的，等它的 stdin 关掉我们自然退出
                longCaptureHelperLogger.error("写 stdout 失败: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func sendFatal(_ message: String) {
        send(LongCaptureHelperMessage(event: .fatal, message: message))
    }

    // MARK: - 命令处理（全部主线程）

    private func handle(_ message: LongCaptureHelperMessage) {
        guard let command = message.command else {
            longCaptureHelperLogger.error("收到没有 command 的消息，忽略")
            return
        }
        switch command {
        case .start: handleStart(message)
        case .hintDirection: handleHintDirection(message)
        case .pause: engine?.pause(clearingPreview: message.clearingPreview ?? true)
        case .resume: engine?.resume()
        case .export: handleExport(message)
        case .stop: handleStop()
        }
    }

    private func handleStart(_ message: LongCaptureHelperMessage) {
        let invalid = L10n.t("无法启动长截图拼接进程，请重试。",
                             "Could not start the long-screenshot stitching process. Please try again.")
        guard engine == nil else {
            sendFatal(invalid)
            return
        }
        guard let displayID = message.displayID,
              let selection = LongCaptureHelperMessage.rect(from: message.selectionRect),
              selection.width > 0, selection.height > 0,
              let workDirectoryPath = message.workDirectory, workDirectoryPath.hasPrefix("/"),
              let previewPixelWidth = message.previewPixelWidth, previewPixelWidth > 0,
              let previewViewportAspect = message.previewViewportAspect,
              previewViewportAspect.isFinite, previewViewportAspect > 0 else {
            longCaptureHelperLogger.error("start 命令缺少必要字段，拒绝启动")
            sendFatal(invalid)
            return
        }
        // 纯逻辑选屏（`LongCaptureScreenLookup`，单测覆盖）：保持 `NSScreen.screens` 顺序取第一块
        // displayID 完全相等的屏；缺 displayID 的屏不参与匹配（与旧 `first(where:)` 同口径）
        let screens = NSScreen.screens
        guard let screen = LongCaptureScreenLookup.screen(in: screens, displayID: displayID,
                                                          displayIDOf: { $0.displayID }) else {
            longCaptureHelperLogger.error("start 找不到 displayID \(displayID) 对应的屏幕")
            sendFatal(invalid)
            return
        }
        let directory = URL(fileURLWithPath: workDirectoryPath, isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                longCaptureHelperLogger.error("创建工作目录失败: \(error.localizedDescription, privacy: .public)")
                sendFatal(invalid)
                return
            }
        }
        let including = Set((message.includingWindowNumbers ?? []).map { CGWindowID($0) })
        let excluding = Set((message.excludingWindowNumbers ?? []).map { CGWindowID($0) })
        let newEngine = LongCaptureEngine(configuration: LongCaptureEngine.Configuration(
            screen: screen,
            selectionScreenRect: selection,
            includingOwnWindowNumbers: including,
            excludingOwnWindowNumbers: excluding,
            streamEnabled: message.streamEnabled ?? true,
            previewPixelWidth: previewPixelWidth,
            previewViewportAspect: CGFloat(previewViewportAspect),
            config: message.config ?? StitchConfig()
        ))
        newEngine.onSnapshot = { [weak self] snapshot in
            self?.emitCanvas(snapshot)
        }
        engine = newEngine
        workDirectory = directory
        longCaptureHelperLogger.info("长截图 helper 启动：display \(displayID)，选区 \(Int(selection.width))×\(Int(selection.height))pt")
        newEngine.start()
        if let hint = pendingDirectionHint {
            pendingDirectionHint = nil
            newEngine.hintDirection(hint.scrollDirection)
        }
    }

    private func handleHintDirection(_ message: LongCaptureHelperMessage) {
        guard let direction = message.direction else { return }
        guard let engine else {
            pendingDirectionHint = direction
            return
        }
        engine.hintDirection(direction.scrollDirection)
    }

    /// 导出：把当前画布编码成 PNG 写到主进程指定的私有工作目录路径。
    /// PNG 编码（长图可能几十 MB）在 helper 里做，主进程只读回成品文件。
    private func handleExport(_ message: LongCaptureHelperMessage) {
        guard let requestID = message.requestID else { return }
        guard let path = message.path,
              let directory = workDirectory,
              LongCaptureHelperProtocol.isPathInsideWorkDirectory(path, workDirectory: directory.path) else {
            send(LongCaptureHelperMessage(event: .exportFailed, requestID: requestID))
            return
        }
        guard let engine else {
            send(LongCaptureHelperMessage(event: .exportFailed, requestID: requestID))
            return
        }
        let url = URL(fileURLWithPath: path)
        Task { [weak self] in
            guard let image = await engine.exportCanvasImage() else {
                self?.send(LongCaptureHelperMessage(event: .exportFailed, requestID: requestID))
                return
            }
            do {
                try ScreenshotOutput.write(image, to: url, format: .png, quality: .high)
                self?.send(LongCaptureHelperMessage(event: .exported, requestID: requestID, path: path,
                                                    pixelWidth: image.width, pixelHeight: image.height))
            } catch {
                longCaptureHelperLogger.error("导出长图失败: \(error.localizedDescription, privacy: .public)")
                self?.send(LongCaptureHelperMessage(event: .exportFailed, requestID: requestID,
                                                    message: error.localizedDescription))
            }
        }
    }

    private func handleStop() {
        engine?.stop()
        engine = nil
        // 主进程发完 stop 就会关 stdin（EOF 立即 exit）；这里再兜一个延时退出，防止对端忘了关管道
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            exit(0)
        }
    }

    // MARK: - 画布事件（只回小字段 + 预览缩略图文件，不回整幅画布）

    /// 在引擎 `workQueue` 上回调（串行）：把缩略预览（RGBA8 小图）原子写到工作目录里的双槽文件，
    /// 再把小字段 + 文件路径发回主进程。
    private func emitCanvas(_ snapshot: LongCaptureEngine.Snapshot) {
        var previewPath: String?
        var previewWidth: Int?
        var previewHeight: Int?
        if let preview = snapshot.preview,
           let directory = workDirectory,
           let buffer = PixelBuffer(cgImage: preview) {
            let url = directory.appendingPathComponent(
                LongCaptureHelperProtocol.previewFileName(version: snapshot.version)
            )
            let data = buffer.pixels.withUnsafeBufferPointer { Data(buffer: $0) }
            // 原子写（同目录临时文件 + rename）：主进程按版本号读的时候不会读到写了一半的图
            if (try? data.write(to: url, options: .atomic)) != nil {
                previewPath = url.path
                previewWidth = buffer.width
                previewHeight = buffer.height
            }
        }
        send(LongCaptureHelperMessage(
            event: .canvas,
            direction: snapshot.direction.map { LongCaptureHelperDirection($0) },
            version: snapshot.version,
            pixelWidth: snapshot.pixelWidth,
            pixelHeight: snapshot.pixelHeight,
            previewPath: previewPath,
            previewWidth: previewWidth,
            previewHeight: previewHeight,
            isAtLimit: snapshot.isAtLimit,
            consecutiveFailures: snapshot.consecutiveFailures,
            hasAlignmentRisk: snapshot.hasAlignmentRisk,
            captureError: snapshot.captureError
        ))
    }
}
