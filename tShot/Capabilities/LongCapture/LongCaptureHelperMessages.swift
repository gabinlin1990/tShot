import CoreGraphics
import Darwin
import Foundation

/// 长截图 helper 的入口约定（纯逻辑，可单测；`LongCaptureHelper` 与主进程客户端共用同一份常量）。
enum LongCaptureHelperProtocol {
    /// 隐藏子进程入口参数
    static let flag = "--longcapture-helper"
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上
    static let envKey = "TSHOT_LONGCAPTURE_HELPER"

    /// 是否应作为长截图 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }

    /// 预览缩略图文件（双槽交替：`preview-0.rgba` / `preview-1.rgba`，按版本号奇偶轮换）。
    /// helper 每次写用「临时文件 + rename」原子替换；主进程按事件里的版本号读，写下一版不会撕到上一版。
    static func previewFileName(version: Int) -> String {
        let parity = ((version % 2) + 2) % 2
        return "preview-\(parity).rgba"
    }

    /// 成品导出文件（PNG）：主进程发 `export(requestID:path:)` 时指定的路径必须落在私有工作目录内
    static func exportFileName(requestID: Int) -> String {
        "export-\(requestID).png"
    }

    /// `export` 命令给的路径是否严格落在工作目录里（防被指向任意路径；纯字符串校验，不做磁盘访问）
    static func isPathInsideWorkDirectory(_ path: String, workDirectory: String) -> Bool {
        guard !path.isEmpty, !workDirectory.isEmpty, path.hasPrefix("/"), workDirectory.hasPrefix("/") else { return false }
        // 用标准化的前缀比较：不能含 `..` 往回走，也不能只是前缀相同的兄弟目录
        let dir = URL(fileURLWithPath: workDirectory).standardizedFileURL.path
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        guard target != dir else { return false }
        return target.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/")
    }
}

/// 滚动方向在 IPC 上的稳定字符串（与 `ScrollDirection` 一一对应）
enum LongCaptureHelperDirection: String, Codable, CaseIterable {
    case down, up, right, left

    init(_ direction: ScrollDirection) {
        switch direction {
        case .down: self = .down
        case .up: self = .up
        case .right: self = .right
        case .left: self = .left
        }
    }

    var scrollDirection: ScrollDirection {
        switch self {
        case .down: return .down
        case .up: return .up
        case .right: return .right
        case .left: return .left
        }
    }
}

/// 长截图 helper 的 IPC 消息（主进程 ↔ 子进程共用，纯 Codable）。
///
/// 架构：抓帧（SCStream / 轮询 `SCScreenshotManager`）、配准、`CanvasBuffer` 画布、预览缩略图生成都在
/// helper 子进程里（`LongCaptureEngine`）；主进程只保留选区边框遮罩 + 预览面板 + 滚轮监听 + 导出流程
/// （剪贴板 / 贴图 / 保存面板）。
///
/// - 主进程 → 子进程：`command`
///   - `start`：会话配置（屏幕 / 选区 / 自家窗口号 / 预览尺寸 / StitchConfig / 私有工作目录）
///   - `hintDirection`：滚轮事件判出来的方向提示（只影响候选顺序，不锁方向）
///   - `pause`：暂停（保存面板打开期间）；`clearingPreview` 决定顺手放掉预览缩略图
///   - `resume`：恢复（主进程已等浮窗重新上屏）
///   - `export`：把当前画布导出成 PNG 到工作目录里的 `path`（给剪贴板 / 贴图 / 保存用）
///   - `stop`：结束会话（停流、放缓冲）
/// - 子进程 → 主进程：`event`
///   - `canvas`：画布 / 预览有更新（或抓帧出错）——只回小字段 + 预览缩略图文件路径，绝不回传整幅画布
///   - `fatal`：会话无法开始 / 遇到不可恢复错误（`message` 是给用户看的文案）
///   - `exported` / `exportFailed`：`export` 的回包（按 `requestID` 配对）
///
/// 同一条消息里只填 `command` 或 `event` 之一，其余字段按需填。
struct LongCaptureHelperMessage: Codable, Equatable {
    enum Command: String, Codable {
        case start, hintDirection, pause, resume, export, stop
    }

    enum Event: String, Codable {
        case canvas, fatal, exported, exportFailed
    }

    var command: Command? = nil
    var event: Event? = nil

    // MARK: start 配置

    /// 要抓的那块屏的 `CGDirectDisplayID`（helper 按它找自己的 `NSScreen`）
    var displayID: UInt32? = nil
    /// 选区 = `[x, y, w, h]`（Cocoa 全局坐标，点）
    var selectionRect: [Double]? = nil
    /// 照常入画的自家贴图窗口号（按窗口号白名单）
    var includingWindowNumbers: [Int]? = nil
    /// 必须排除的自家浮窗号（选区边框遮罩 + 预览面板）
    var excludingWindowNumbers: [Int]? = nil
    /// 是否走流式抓帧（`LongCaptureStreamFeature.isEnabled()`；不可用时 helper 自己回退轮询）
    var streamEnabled: Bool? = nil
    /// 预览缩略图输出宽度（像素）
    var previewPixelWidth: Int? = nil
    /// 预览视口高宽比
    var previewViewportAspect: Double? = nil
    /// 拼接参数
    var config: StitchConfig? = nil
    /// 私有工作目录（0700；预览文件与导出成品都写在这里）
    var workDirectory: String? = nil

    // MARK: hintDirection / canvas

    /// 滚轮提示方向 / 画布已锁定的方向
    var direction: LongCaptureHelperDirection? = nil
    /// pause：是否顺手放掉预览缩略图（保存面板可能开很久）
    var clearingPreview: Bool? = nil

    // MARK: export / exported / exportFailed

    /// 一次导出请求的编号（主进程生成、递增；helper 原样回传）
    var requestID: Int? = nil
    /// export：导出目标路径（必须在 `workDirectory` 内）；exported：实际写入路径
    var path: String? = nil

    // MARK: canvas 事件

    /// 画布版本号（每拼进一帧 +1；抓帧出错的事件沿用当前版本号）
    var version: Int? = nil
    /// 当前画布像素尺寸
    var pixelWidth: Int? = nil
    var pixelHeight: Int? = nil
    /// 预览缩略图文件（helper 工作目录里的原始 RGBA8 小图；nil = 还没有预览）
    var previewPath: String? = nil
    var previewWidth: Int? = nil
    var previewHeight: Int? = nil
    /// 已达最大长度上限
    var isAtLimit: Bool? = nil
    /// 连续拼不上的帧数
    var consecutiveFailures: Int? = nil
    /// 对齐全靠兜底 / 出现歧义（提示对齐风险）
    var hasAlignmentRisk: Bool? = nil
    /// 抓帧错误文案（nil = 没有错误；成功拼入新内容时清掉）
    var captureError: String? = nil

    // MARK: fatal / exportFailed

    /// 给用户看的错误文案
    var message: String? = nil

    /// `[x, y, w, h]` → `CGRect`（个数不对 / 含非有限值 → nil）
    static func rect(from array: [Double]?) -> CGRect? {
        guard let array, array.count == 4, array.allSatisfy({ $0.isFinite }) else { return nil }
        return CGRect(x: array[0], y: array[1], width: array[2], height: array[3])
    }

    /// `CGRect` → `[x, y, w, h]`
    static func array(from rect: CGRect) -> [Double] {
        [Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)]
    }
}

/// JSON Lines 线协议：一条消息一行（UTF-8 JSON + `\n`），两边共用同一套编解码。
enum LongCaptureHelperWire {
    /// 编码成一行（JSON + `\n`）；编码失败时退化成空行（对端解码得到 nil，直接丢掉）
    static func encode(_ message: LongCaptureHelperMessage) -> Data {
        var out = (try? JSONEncoder().encode(message)) ?? Data()
        out.append(0x0A)
        return out
    }

    /// 解码一行（空行 / 坏 JSON → nil）
    static func decode(line: Data) -> LongCaptureHelperMessage? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(LongCaptureHelperMessage.self, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到的数据任意切分（半行、多行、一行拆两次），
/// `append` 喂进去，`nextMessage` 每次吐出一条完整消息。
struct LongCaptureHelperLineBuffer {
    private var buffer = Data()

    /// 喂进一段新读到的字节
    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// 取出下一条完整消息；还没凑够一行 / 这一行解不出来（直接丢掉）→ nil
    mutating func nextMessage() -> LongCaptureHelperMessage? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let message = LongCaptureHelperWire.decode(line: line) {
                return message
            }
        }
        return nil
    }
}

// MARK: - 主进程侧纯逻辑：导出请求表 + 生命周期

/// 主进程侧的导出请求追踪（纯逻辑）：给每次 `export` 发唯一 requestID、回包按 id 配对；
/// helper 退出时把所有未完成请求一次性收走（调用方据此把所有等待中的 continuation 以失败结束）。
struct LongCaptureHelperExportTable: Equatable {
    private(set) var nextID = 1
    private(set) var pending: Set<Int> = []

    var pendingCount: Int { pending.count }
    var isEmpty: Bool { pending.isEmpty }

    /// 登记一次新的导出请求，返回它的 requestID
    mutating func makeRequest() -> Int {
        let id = nextID
        nextID += 1
        pending.insert(id)
        return id
    }

    /// 回包到达（exported / exportFailed）：还在等待 → 返回 true（调用方 resume 对应 continuation）
    mutating func resolve(_ requestID: Int) -> Bool {
        pending.remove(requestID) != nil
    }

    /// helper 退出时收走所有未完成请求（按 id 升序，便于测试与排查）
    mutating func failAll() -> [Int] {
        let all = pending.sorted()
        pending.removeAll()
        return all
    }
}

/// 主进程侧的 helper 生命周期判定（纯逻辑）：
/// 区分「正常收尾（完成 / 贴图 / 保存成功 / 取消 / 主动报错收尾）」与「helper 意外退出」——
/// 意外退出只能触发一次错误收尾；正常收尾之后再收到退出事件（哪怕顺序颠倒）都不再弹错。
struct LongCaptureHelperLifecycle: Equatable {
    /// 会话已正常收尾
    private(set) var isFinished = false
    /// 已经按「意外退出」处理过一次
    private(set) var didReportUnexpectedExit = false

    /// 正常收尾（幂等）：之后的 helper 退出不再算意外
    mutating func markFinished() {
        isFinished = true
    }

    /// helper 进程退出事件；返回 true = 需要当作意外退出报错并收尾（只返回一次 true）
    mutating func helperDidExit() -> Bool {
        guard !isFinished, !didReportUnexpectedExit else { return false }
        didReportUnexpectedExit = true
        return true
    }
}

// MARK: - 主进程 → helper 的命令写端

/// 主进程 → helper 的有序命令写端（裸 POSIX fd，不经过 `NSFileHandle`）。
///
/// 解决的是「`finish()` 里刚 `send(stop)` 就 `stop()` 关管道」的竞态：`NSFileHandle` 的写是
/// 异步排在队列上的，紧接着在别的线程上 `close()` 之后，排队的写命中已关句柄会直接抛
/// `NSFileHandleOperationException`（Swift 的 `try` 拦不住 ObjC 异常）→ SIGABRT。
///
/// 这里把「写」和「关」都排进同一条串行队列，严格按调用顺序执行：`send(stop)` 一定先写完、
/// `close()` 才关管道；关掉之后再来的 `send` 直接丢弃；对端已经退出（EPIPE / 坏 fd）也只
/// 是写失败丢弃（写端置了 `F_SETNOSIGPIPE`，不会触发 SIGPIPE），绝不抛异常。
final class LongCaptureHelperWriteChannel: @unchecked Sendable {
    private let queue: DispatchQueue
    /// 写端 fd；只在 `queue` 上读写，`-1` = 已关闭
    private var fd: Int32

    /// - Parameter fd: 归本对象所有的写端 fd（调用方不要再 close）
    init(fd: Int32, queue: DispatchQueue = DispatchQueue(label: "tShot.LongCaptureHelperClient.write")) {
        self.fd = fd
        self.queue = queue
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    /// 已关闭（关闭后 `send` 一律丢弃）。会等队列里排在前面的写 / 关跑完；不要在 `queue` 上调用
    var isClosed: Bool { queue.sync { fd < 0 } }

    /// 排一条消息（FIFO）；已关闭之后来的直接丢弃
    func send(_ data: Data) {
        queue.async { [self] in
            guard fd >= 0 else { return }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base + offset, raw.count - offset)
                    if written > 0 {
                        offset += written
                    } else if written < 0, errno == EINTR {
                        continue
                    } else {
                        // helper 已经没了（EPIPE）或 fd 坏了：这条丢掉即可，后面的写也只会失败
                        return
                    }
                }
            }
        }
    }

    /// 排一次关闭（幂等）：之前排队的 `send` 都写完之后才关 fd，之后 `send` 丢弃
    func close() {
        queue.async { [self] in
            guard fd >= 0 else { return }
            Darwin.close(fd)
            fd = -1
        }
    }

    deinit {
        // 队列里排着的闭包强引用 self，走到 deinit 时已没有排队的写；兜底关掉没关过的 fd
        if fd >= 0 { Darwin.close(fd) }
    }
}

// MARK: - StitchConfig 走线

extension StitchConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case sampleStep, probeLines, maxMeanDiff, lineTolerance, badLineRatioLimit
        case minOverlap, maxLength, fixedBandLines, trailingFixedBandLines, maxCrossAxisShiftPx
    }

    /// 宽容解码：缺字段 / 类型不对的字段回退默认值（与主进程默认 `StitchConfig()` 一致）；
    /// 负数 / 零这类明显非法的数值也回退默认，不让一个坏字段把整条长截图卡死。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = StitchConfig()
        func positiveInt(_ key: CodingKeys, _ fallback: Int) -> Int {
            guard let value = try? container.decodeIfPresent(Int.self, forKey: key), value > 0 else { return fallback }
            return value
        }
        func nonNegativeInt(_ key: CodingKeys, _ fallback: Int) -> Int {
            guard let value = try? container.decodeIfPresent(Int.self, forKey: key), value >= 0 else { return fallback }
            return value
        }
        func nonNegativeDouble(_ key: CodingKeys, _ fallback: Double) -> Double {
            guard let value = try? container.decodeIfPresent(Double.self, forKey: key),
                  value.isFinite, value >= 0 else { return fallback }
            return value
        }
        self.init(
            sampleStep: positiveInt(.sampleStep, defaults.sampleStep),
            probeLines: positiveInt(.probeLines, defaults.probeLines),
            maxMeanDiff: nonNegativeDouble(.maxMeanDiff, defaults.maxMeanDiff),
            lineTolerance: nonNegativeDouble(.lineTolerance, defaults.lineTolerance),
            badLineRatioLimit: nonNegativeDouble(.badLineRatioLimit, defaults.badLineRatioLimit),
            minOverlap: nonNegativeInt(.minOverlap, defaults.minOverlap),
            maxLength: positiveInt(.maxLength, defaults.maxLength),
            fixedBandLines: nonNegativeInt(.fixedBandLines, defaults.fixedBandLines),
            trailingFixedBandLines: nonNegativeInt(.trailingFixedBandLines, defaults.trailingFixedBandLines),
            maxCrossAxisShiftPx: nonNegativeInt(.maxCrossAxisShiftPx, defaults.maxCrossAxisShiftPx)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sampleStep, forKey: .sampleStep)
        try container.encode(probeLines, forKey: .probeLines)
        try container.encode(maxMeanDiff, forKey: .maxMeanDiff)
        try container.encode(lineTolerance, forKey: .lineTolerance)
        try container.encode(badLineRatioLimit, forKey: .badLineRatioLimit)
        try container.encode(minOverlap, forKey: .minOverlap)
        try container.encode(maxLength, forKey: .maxLength)
        try container.encode(fixedBandLines, forKey: .fixedBandLines)
        try container.encode(trailingFixedBandLines, forKey: .trailingFixedBandLines)
        try container.encode(maxCrossAxisShiftPx, forKey: .maxCrossAxisShiftPx)
    }
}
