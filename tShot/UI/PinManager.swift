import Cocoa
import Foundation
import os

private let pinManagerLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "tShot", category: "Pin")

/// 贴图管理（主进程侧客户端）。
///
/// 贴图窗口本体（`PinWindowController`）跑在子进程里（同可执行文件 + `--pin-helper`，见 `PinHelper`）：
/// 每张打开的贴图占一块 ~18.5MB 的窗口 backing surface，放子进程后这块内存算在 helper 头上，
/// 主进程只在 `records` 里留一份镜像（编号 / 尺寸 / 位置 / 不透明度 / 穿透 / windowNumber），
/// 供状态栏「贴图」子菜单与截图 / 长截图把贴图窗口算进画面（`windowNumbers`）。
/// 最后一张贴图关闭 0.3s 后 helper 退出，内存全部释放；helper 没了窗口也没了，镜像一并清空。
final class PinManager {
    static let shared = PinManager()

    /// 主进程侧的镜像记录（保持创建顺序）
    private struct PinRecord {
        let id: Int
        var pixelSize: CGSize
        var pointSize: CGSize
        var frame: CGRect
        var opacity: CGFloat
        var isClickThrough: Bool
        var windowNumber: Int
        /// 是否已经在截图暂存（历史）里：截图 / 暂存来源 = true；剪贴板 / 文件 = false
        var inShelf: Bool
        /// 写给 helper 解码的临时文件（关闭贴图 / helper 退出时删掉）
        var tempFile: URL?
    }

    private var records: [PinRecord] = []
    /// 每张贴图的稳定编号（菜单项靠它指定操作哪一张，删掉别的贴图也不会串号）
    private var nextID = 1
    private var cascadeStep = 0
    /// helper 客户端（第一次贴图时懒启动）
    private var client: PinHelperClient?
    /// 「隐藏全部贴图 / 显示全部贴图」的镜像状态（helper 的 visibility 事件维护）
    private var visibilityState = PinVisibilityState()
    /// 贴图集合 / 隐藏状态 / 穿透状态变了（状态栏「贴图」菜单刷新用）
    var onStateChanged: (() -> Void)?
    /// helper 发回的请求事件（标注 / 识别文字 / 从文件打开 / 保存至暂存库）：由 AppDelegate+Pins 执行
    var onRequest: ((PinHelperMessage) -> Void)?

    /// 贴图临时文件目录：主进程写、helper 读（两者同一个沙盒容器 / 同一个 tmp 目录）
    private static let temporaryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tShotPins", isDirectory: true)

    private init() {
        // 主进程启动时清掉上一轮崩溃 / 退出没删掉的贴图临时文件（此刻还没有活跃贴图）
        Self.cleanTemporaryDirectory()
    }

    // MARK: - 状态

    /// 当前所有贴图窗口的 CGWindowID（helper 的 created 事件回传；窗口还没建好时为空）
    var windowNumbers: [CGWindowID] {
        records.filter { $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) }
    }

    /// 当前贴图数量
    var count: Int { records.count }

    /// 是否处于「隐藏全部贴图」状态（状态栏菜单标题镜像）
    var isAllHidden: Bool { visibilityState.isAllHidden }

    /// 所有贴图的信息（状态栏「贴图」子菜单按这个列表显示），序号从 1 开始
    var summaries: [PinSummary] {
        records.enumerated().map { offset, record in
            PinSummary(
                id: record.id,
                index: offset + 1,
                pointSize: record.pointSize,
                pixelSize: record.pixelSize,
                frame: record.frame,
                isClickThrough: record.isClickThrough,
                opacity: record.opacity
            )
        }
    }

    /// 有贴图正处在鼠标穿透状态（状态栏要提供「取消穿透」恢复入口）
    var hasClickThroughPin: Bool {
        records.contains { $0.isClickThrough }
    }

    // MARK: - 贴图

    /// 把一张图贴到屏幕上（像素已在内存里：主进程压成 PNG 写临时文件，helper 再去解码）。
    /// - Parameters:
    ///   - image: 图像像素
    ///   - pointSize: 100% 时的显示尺寸（点）；<= 0 时按目标屏倍率折算
    ///   - screenRect: 贴在屏幕上的位置（全局屏幕坐标，左下原点）；nil 时居中在当前鼠标所在屏（多张会错开）
    /// - Returns: 分配的贴图编号（几何非法 / 写临时文件失败 → nil）
    @discardableResult
    func pin(image: CGImage, pointSize: CGSize, near screenRect: CGRect? = nil,
             origin: PinOrigin = .capture) -> Int? {
        let pixelSize = CGSize(width: image.width, height: image.height)
        guard let geometry = makeFrame(pixelSize: pixelSize, pointSize: pointSize, near: screenRect) else {
            return nil
        }
        let id = allocateID()
        let tempFile = Self.temporaryDirectory.appendingPathComponent("pin-\(id)-\(UUID().uuidString).png")
        records.append(PinRecord(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame,
                                 opacity: PinOpacity.load(), isClickThrough: false, windowNumber: 0,
                                 inShelf: origin.isInShelf, tempFile: tempFile))
        // PNG 编码 + 写盘放后台：整屏 / 长图编码不阻塞主线程（贴图窗口等文件就绪后才建）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = ScreenshotOutput.pngData(image)
            let wrote = data.map { Self.writeTempFile($0, to: tempFile) } ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                guard wrote else {
                    pinManagerLogger.error("贴图 #\(id) 编码 / 写临时文件失败")
                    self.discardRecord(id: id)
                    return
                }
                // 编码期间这张可能已经被关掉（或 helper 挂了）：临时文件顺手删掉，别再发 create
                guard self.records.contains(where: { $0.id == id }) else {
                    Self.removeTempFile(tempFile)
                    return
                }
                self.sendCreate(id: id, path: tempFile.path)
            }
        }
        logPin(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame)
        return id
    }

    /// 把暂存 / 历史里的成品图贴到屏幕上（直接把文件路径交给 helper 解码，主进程不解整幅）。
    @discardableResult
    func pin(fileURL: URL, pixelSize: CGSize, pointSize: CGSize, near screenRect: CGRect? = nil,
             origin: PinOrigin = .shelf) -> Int? {
        guard let geometry = makeFrame(pixelSize: pixelSize, pointSize: pointSize, near: screenRect) else {
            return nil
        }
        let id = allocateID()
        records.append(PinRecord(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame,
                                 opacity: PinOpacity.load(), isClickThrough: false, windowNumber: 0,
                                 inShelf: origin.isInShelf, tempFile: nil))
        sendCreate(id: id, path: fileURL.path)
        logPin(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame)
        return id
    }

    /// 把一段图像字节（剪贴板 PNG / TIFF）贴到屏幕上：字节同步落到临时文件，解码交给 helper。
    @discardableResult
    func pin(imageData: Data, pixelSize: CGSize, pointSize: CGSize, near screenRect: CGRect? = nil,
             origin: PinOrigin = .clipboard) -> Int? {
        guard let geometry = makeFrame(pixelSize: pixelSize, pointSize: pointSize, near: screenRect) else {
            return nil
        }
        let id = allocateID()
        let tempFile = Self.temporaryDirectory.appendingPathComponent(Self.temporaryFileName(id: id, data: imageData))
        guard Self.writeTempFile(imageData, to: tempFile) else {
            pinManagerLogger.error("贴图 #\(id) 写临时文件失败")
            return nil
        }
        records.append(PinRecord(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame,
                                 opacity: PinOpacity.load(), isClickThrough: false, windowNumber: 0,
                                 inShelf: origin.isInShelf, tempFile: tempFile))
        sendCreate(id: id, path: tempFile.path)
        logPin(id: id, pixelSize: pixelSize, pointSize: geometry.pointSize, frame: geometry.frame)
        return id
    }

    /// 关掉指定的一张贴图（`id` 来自 `summaries`）
    func close(id: Int) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records.remove(at: index)
        if let tempFile = record.tempFile { Self.removeTempFile(tempFile) }
        // helper 关窗后会回 closed 事件；镜像已经先移除，回调里找不到就忽略
        client?.send(PinHelperMessage(command: .close, id: id))
        if records.isEmpty { resetVisibilityState() }
        onStateChanged?()
    }

    /// 关掉所有贴图
    func closeAll() {
        let all = records
        records.removeAll()
        for record in all {
            if let tempFile = record.tempFile { Self.removeTempFile(tempFile) }
        }
        client?.send(PinHelperMessage(command: .closeAll))
        resetVisibilityState()
        onStateChanged?()
    }

    /// 全局隐藏全部贴图（保留窗口状态与位置，显示时恢复）
    func hideAll() {
        guard !records.isEmpty, !visibilityState.isAllHidden else { return }
        client?.send(PinHelperMessage(command: .hideAll))
    }

    /// 全局显示全部贴图
    func showAll() {
        guard !records.isEmpty, visibilityState.isAllHidden else { return }
        client?.send(PinHelperMessage(command: .showAll))
    }

    /// 原地替换某张贴图的内容（从文件打开 / 标注回写）：主进程写临时 PNG，算好新 frame 发给 helper。
    /// 保持窗口中心与当前缩放比；替换后内容已不再对应截图暂存库（inShelf 置 false）。
    func replaceImage(id: Int, imageData: Data, pixelSize: CGSize, pointSize: CGSize) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        let newFrame = PinContentReplacement.frame(oldFrame: record.frame,
                                                   oldBaseSize: record.pointSize,
                                                   newBaseSize: pointSize)
        let tempFile = Self.temporaryDirectory.appendingPathComponent("pin-\(id)-replace-\(UUID().uuidString).png")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let wrote = Self.writeTempFile(imageData, to: tempFile)
            DispatchQueue.main.async {
                guard let self else { return }
                guard wrote else {
                    pinManagerLogger.error("贴图 #\(id) 替换内容写临时文件失败")
                    return
                }
                guard let index = self.index(of: id) else {
                    Self.removeTempFile(tempFile)
                    return
                }
                let oldTemp = self.records[index].tempFile
                self.records[index].pixelSize = pixelSize
                self.records[index].pointSize = pointSize
                self.records[index].frame = newFrame
                self.records[index].tempFile = tempFile
                self.records[index].inShelf = false
                if let oldTemp { Self.removeTempFile(oldTemp) }
                self.client?.send(PinHelperMessage(
                    command: .replaceImage, id: id, path: tempFile.path,
                    pixelWidth: Int(pixelSize.width), pixelHeight: Int(pixelSize.height),
                    pointWidth: Double(pointSize.width), pointHeight: Double(pointSize.height),
                    frame: PinHelperMessage.array(from: newFrame)
                ))
                self.onStateChanged?()
            }
        }
    }

    /// 主进程侧（从文件替换 / 暂存入库后）请求 helper 更新某张贴图的「已入暂存库」标记
    func notifyInShelf(id: Int, inShelf: Bool) {
        guard let record = records.first(where: { $0.id == id }), record.inShelf != inShelf else { return }
        if let index = index(of: id) { records[index].inShelf = inShelf }
        client?.send(PinHelperMessage(command: .setInShelf, id: id, inShelfState: inShelf))
    }

    /// 开启 / 取消某张贴图的鼠标穿透（每张贴图独立记录状态）
    func setClickThrough(_ on: Bool, id: Int) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].isClickThrough = on
        client?.send(PinHelperMessage(command: .setClickThrough, id: id, clickThrough: on))
        onStateChanged?()
    }

    /// 把所有贴图的鼠标穿透都取消（状态栏「取消全部穿透」恢复入口）
    func clearClickThrough() {
        for index in records.indices {
            records[index].isClickThrough = false
        }
        client?.send(PinHelperMessage(command: .clearClickThrough))
        onStateChanged?()
    }

    /// 屏幕配置变化（插拔显示器 / 改分辨率 / 改缩放）：让 helper 把所有贴图重新夹回现有屏幕的可见范围内，
    /// 避免贴图留在已不存在的屏幕坐标上再也看不到 / 拖不回来
    func screenParametersDidChange() {
        guard !records.isEmpty else { return }
        client?.send(PinHelperMessage(command: .clampToScreens))
    }

    /// 退出收尾：卸掉 helper（关掉它的 stdin，读到 EOF 立刻退出）+ 删掉所有临时文件
    func shutdown() {
        let all = records
        records.removeAll()
        for record in all {
            if let tempFile = record.tempFile { Self.removeTempFile(tempFile) }
        }
        client?.stop()
        client = nil
        visibilityState.reset()
        Self.cleanTemporaryDirectory()
    }

    // MARK: - 几何（与拆分前 `pin(image:)` 的算法完全一致）

    /// 算贴图的显示尺寸与初始 frame（`pixelSize` 非法 → nil）
    private func makeFrame(pixelSize: CGSize, pointSize: CGSize,
                           near screenRect: CGRect?) -> (pointSize: CGSize, frame: CGRect)? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        // 目标屏先定出来：倍率跟着它走（以前用 NSScreen.main 会在鼠标所在屏 / 副屏 1x/2x 混用时算错点尺寸）
        let screenForPin = screen(containing: screenRect) ?? NSScreen.main ?? NSScreen.screens.first
        let scale = screenForPin?.backingScaleFactor ?? 2
        var size = pointSize
        if size.width <= 0 || size.height <= 0 {
            size = CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
        }

        // 比屏幕还大就等比缩到可见区域的 80%（作为 100% 基准，点「实际大小」也回到这个能放下的尺寸）
        if let visible = screenForPin?.visibleFrame, visible.width > 0, visible.height > 0 {
            let fit = min(1, visible.width * 0.8 / max(size.width, 1), visible.height * 0.8 / max(size.height, 1))
            if fit < 1 {
                size = CGSize(width: size.width * fit, height: size.height * fit)
            }
        }

        let frame: CGRect
        if let screenRect {
            // 原位贴出：就在刚框选 / 刚截图的位置
            frame = CGRect(origin: screenRect.origin, size: size)
        } else {
            let centered = centerFrame(size: size, screen: screenForPin)
            let offset = CGFloat(cascadeStep % 8) * 20
            cascadeStep += 1
            frame = centered.offsetBy(dx: offset, dy: -offset)
        }
        return (size, frame)
    }

    private func screen(containing rect: CGRect?) -> NSScreen? {
        guard let rect else { return nil }
        let probe = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(probe) }
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
    }

    private func centerFrame(size: CGSize, screen: NSScreen?) -> CGRect {
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(mouse) }
        let visible = (screen ?? mouseScreen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    // MARK: - helper 事件（主线程）

    private func handle(event message: PinHelperMessage) {
        guard let event = message.event else { return }
        switch event {
        case .created:
            guard let id = message.id, let index = index(of: id) else { return }
            if let windowNumber = message.windowNumber {
                records[index].windowNumber = windowNumber
            }
            if let frame = PinHelperMessage.rect(from: message.frame) {
                records[index].frame = frame
            }
            onStateChanged?()
        case .closed:
            guard let id = message.id else { return }
            discardRecord(id: id)
            if records.isEmpty { resetVisibilityState() }
            onStateChanged?()
        case .frame:
            guard let id = message.id, let index = index(of: id),
                  let frame = PinHelperMessage.rect(from: message.frame) else { return }
            records[index].frame = frame
        case .opacity:
            guard let id = message.id, let index = index(of: id) else { return }
            // 用户调了不透明度 → 记住（下一张贴图沿用，与拆分前一致）
            let value = PinOpacity.clamped(CGFloat(message.opacity ?? Double(PinOpacity.maximum)))
            records[index].opacity = value
            PinOpacity.save(value)
        case .clickThrough:
            guard let id = message.id, let index = index(of: id) else { return }
            records[index].isClickThrough = message.clickThrough ?? false
        case .loadFailed:
            guard let id = message.id else { return }
            pinManagerLogger.error("贴图 #\(id) 在 helper 里加载失败")
            discardRecord(id: id)
            if records.isEmpty { resetVisibilityState() }
            onStateChanged?()
        case .shadow:
            PinShadowStore.save(message.shadow ?? true)
        case .border:
            PinBorderStore.save(message.border ?? false)
        case .visibility:
            let hidden = message.hidden ?? false
            if visibilityState.apply(hidden: hidden) {
                onStateChanged?()
            }
        case .requestEdit, .requestOCR, .requestOpenFile, .requestSaveToShelf:
            onRequest?(message)
        case .replaceFailed:
            guard let id = message.id else { return }
            pinManagerLogger.error("贴图 #\(id) 在 helper 里替换内容失败")
        }
    }

    private func resetVisibilityState() {
        visibilityState.reset()
    }

    /// helper 退出（空退出 / 被关掉 / 启动失败）：它的窗口也没了，镜像不能留；
    /// 下次贴图重新拉起一个 helper
    /// 外观设置变化：转给贴图 helper（已开着贴图时即时换深 / 浅）
    func appearanceDidChange() {
        client?.send(PinHelperMessage(command: .appearanceChanged))
    }

    private func handleHelperExit(from exited: PinHelperClient) {
        // 只处理「退出的那个」客户端：万一已经换成新的 helper，别把新镜像一起清掉
        guard client === exited else { return }
        client = nil
        let all = records
        records.removeAll()
        for record in all {
            if let tempFile = record.tempFile { Self.removeTempFile(tempFile) }
        }
        visibilityState.reset()
        if !all.isEmpty {
            pinManagerLogger.info("贴图 helper 退出，清掉 \(all.count) 条镜像记录")
            onStateChanged?()
        }
    }

    // MARK: - 私有

    /// 懒启动 helper 客户端（第一次贴图时才拉起子进程）
    private func ensureClient() -> PinHelperClient {
        if let client { return client }
        let newClient = PinHelperClient()
        newClient.onEvent = { [weak self] message in
            self?.handle(event: message)
        }
        newClient.onExit = { [weak self, weak newClient] in
            guard let exited = newClient else { return }
            self?.handleHelperExit(from: exited)
        }
        client = newClient
        newClient.run()
        return newClient
    }

    private func sendCreate(id: Int, path: String) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        ensureClient().send(PinHelperMessage(
            command: .create,
            id: record.id,
            path: path,
            pixelWidth: Int(record.pixelSize.width),
            pixelHeight: Int(record.pixelSize.height),
            pointWidth: Double(record.pointSize.width),
            pointHeight: Double(record.pointSize.height),
            frame: PinHelperMessage.array(from: record.frame),
            // 新贴图沿用最后一张的不透明度（不写回 UserDefaults，值没变）
            opacity: Double(record.opacity),
            clickThrough: record.isClickThrough,
            inShelf: record.inShelf
        ))
    }

    private func allocateID() -> Int {
        let id = nextID
        nextID += 1
        return id
    }

    private func index(of id: Int) -> Int? {
        records.firstIndex { $0.id == id }
    }

    /// 丢掉一条镜像记录（关窗 / 加载失败 / 写盘失败）并删掉它的临时文件
    private func discardRecord(id: Int) {
        guard let index = index(of: id) else { return }
        let record = records.remove(at: index)
        if let tempFile = record.tempFile { Self.removeTempFile(tempFile) }
    }

    private func logPin(id: Int, pixelSize: CGSize, pointSize: CGSize, frame: CGRect) {
        pinManagerLogger.info("贴图 #\(id)：\(Int(pixelSize.width))×\(Int(pixelSize.height))px → \(Int(pointSize.width))×\(Int(pointSize.height))pt @ (\(Int(frame.minX)), \(Int(frame.minY)))")
    }

    /// 临时文件名：按内容挑扩展名（剪贴板的 TIFF 字节别硬塞成 .png）
    private static func temporaryFileName(id: Int, data: Data) -> String {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        let ext = data.starts(with: pngSignature) ? "png" : "tiff"
        return "pin-\(id)-\(UUID().uuidString).\(ext)"
    }

    /// 写临时文件（目录按需创建）；失败 → false
    private static func writeTempFile(_ data: Data, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            pinManagerLogger.error("写贴图临时文件失败: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func removeTempFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// 清掉贴图临时目录里的残留文件（上一轮崩溃 / 退出没删掉的）。
    /// 只在没有活跃贴图时调用（`ensureClient` 首次拉起 helper 前 / 退出收尾）。
    private static func cleanTemporaryDirectory() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: temporaryDirectory,
                                                           includingPropertiesForKeys: nil) else { return }
        for url in items {
            try? manager.removeItem(at: url)
        }
    }
}
