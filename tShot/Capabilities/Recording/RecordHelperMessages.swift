import CoreGraphics
import Foundation

/// 录屏 helper 的入口约定（纯逻辑，可单测；`RecordHelper` 与主进程客户端共用同一份常量）。
enum RecordHelperProtocol {
    /// 隐藏子进程入口参数
    static let flag = "--record-helper"
    /// 子进程环境标记：只有主进程用 `Process` 拉起时才会带上，
    /// 防用户手动从命令行敲 `tShot --record-helper` 误触
    static let envKey = "TSHOT_RECORD_HELPER"

    /// 是否应作为录屏 helper 子进程启动（`main.swift` 在创建 NSApplication 之前调用）
    static func shouldRun(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains(flag) && environment[envKey] == "1"
    }
}

/// 录屏 helper 的 IPC 消息（主进程 ↔ 子进程共用，纯 Codable）。
///
/// 录屏主体（`ScreenRecorder`：SCStream + AVAssetWriter + 音频混合 + 摄像头）跑在 helper 子进程里
/// （见 `RecordHelper`），主进程只保留控制条 / 状态栏 / 录后预览：
/// - 主进程 → 子进程：`command`（start / stop / cancel / pause / resume / overlay / shutdown）
/// - 子进程 → 主进程：`event`（startResult / stopResult / cancelDone / streamFailure / audioLevel）
///
/// 同一条消息里只填 `command` 或 `event` 之一，其余字段按需填（JSON Lines 线协议）。
struct RecordHelperMessage: Codable, Equatable {
    enum Command: String, Codable {
        case start, stop, cancel, pause, resume, overlay, shutdown
    }

    enum Event: String, Codable {
        case startResult, stopResult, cancelDone, streamFailure, audioLevel
    }

    var command: Command? = nil
    var event: Event? = nil
    /// 请求编号（start / stop / cancel 的命令与对应回应事件配对）
    var id: Int? = nil

    // MARK: start 命令
    /// 录制区域（屏幕 / 选区 / scale）
    var region: RecordingRegion? = nil
    /// 输出文件路径（主进程在临时目录预分配；helper 直接写这个文件）
    var outputPath: String? = nil
    /// 录制参数（帧率 / 光标 / 系统声音 / 麦克风 / 清晰度 / 标注 / 按键 / 摄像头…）
    var options: RecordingOptions? = nil
    /// 输出格式（mp4 / hevc / gif / heics）
    var format: VideoFormat? = nil
    /// GIF / HEIC 动图采样率（非动图格式忽略）
    var gifSampleRate: Int? = nil

    // MARK: start / overlay 命令：主进程侧的叠加内容
    /// 实时标注（坐标是选区局部点、y 向上）
    var annotations: [Annotation]? = nil
    /// 键盘按键条目（时间为主进程时钟；同一台机器）
    var keystrokes: [KeystrokeEntry]? = nil

    // MARK: startResult / stopResult
    var ok: Bool? = nil
    var error: RecordHelperErrorPayload? = nil
    /// stop 成功时的录制结果
    var result: RecordingResult? = nil
    /// 最近一次 start 麦克风没能启用的原因（录制裁剪继续，不带麦克风）
    var microphoneFailure: String? = nil
    /// 最近一次 start 摄像头没能启用的原因（录制继续，不带画中画）
    var cameraFailure: String? = nil

    // MARK: streamFailure 事件
    /// 抓屏流异常结束原因（系统收流 / 停流失败）
    var streamFailure: String? = nil

    // MARK: audioLevel 事件
    /// 输入音量峰值（0...1）
    var audioLevel: Float? = nil
}

/// JSON Lines 线协议：一条消息一行（UTF-8 JSON + `\n`），两边共用同一套编解码。
enum RecordHelperWire {
    /// 编码成一行（JSON + `\n`）；编码失败时退化成空行（对端解码得到 nil，直接丢掉）
    static func encode(_ message: RecordHelperMessage) -> Data {
        var out = (try? JSONEncoder().encode(message)) ?? Data()
        out.append(0x0A)
        return out
    }

    /// 解码一行（空行 / 坏 JSON → nil）
    static func decode(line: Data) -> RecordHelperMessage? {
        guard !line.isEmpty else { return nil }
        return try? JSONDecoder().decode(RecordHelperMessage.self, from: line)
    }
}

/// 按字节流切行的增量解析器：管道读到的数据任意切分（半行、多行、一行拆两次），
/// `append` 喂进去，`nextMessage` 每次吐出一条完整消息。
struct RecordHelperLineBuffer {
    private var buffer = Data()

    /// 喂进一段新读到的字节
    mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// 取出下一条完整消息；还没凑够一行 / 这一行解不出来（直接丢掉）→ nil
    mutating func nextMessage() -> RecordHelperMessage? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let message = RecordHelperWire.decode(line: line) {
                return message
            }
        }
        return nil
    }
}

/// 跨进程传 `RecordingError` 的纯数据形态（JSON 友好；错误文案由主进程按当前界面语言重新生成）。
struct RecordHelperErrorPayload: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case cancelled
        case alreadyRecording
        case notRecording
        case invalidRegion
        case displayUnavailable
        case streamFailed
        case writerFailed
        case emptyRecording
        case microphoneUnavailable
        case microphoneFailed
        case cameraUnavailable
        case cameraFailed
        case trimFailed
        case helperUnavailable
        /// helper 抛了非 `RecordingError` 的其它错误（message 里带本地化描述）
        case unknown
    }

    var kind: Kind
    var message: String? = nil
    /// `.displayUnavailable` 的 displayID
    var displayID: UInt32? = nil

    init(kind: Kind, message: String? = nil, displayID: UInt32? = nil) {
        self.kind = kind
        self.message = message
        self.displayID = displayID
    }

    /// 把 helper 侧抛出的错误编码成载荷（cancelled 单独成 kind；其它非 RecordingError 归 unknown）
    init(error: Error) {
        if error is RecordingCancelledError {
            self.init(kind: .cancelled)
            return
        }
        guard let recording = error as? RecordingError else {
            let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.init(kind: .unknown, message: description)
            return
        }
        switch recording {
        case .alreadyRecording:
            self.init(kind: .alreadyRecording)
        case .notRecording:
            self.init(kind: .notRecording)
        case .invalidRegion:
            self.init(kind: .invalidRegion)
        case .displayUnavailable(let displayID):
            self.init(kind: .displayUnavailable, displayID: UInt32(displayID))
        case .streamFailed(let message):
            self.init(kind: .streamFailed, message: message)
        case .writerFailed(let message):
            self.init(kind: .writerFailed, message: message)
        case .emptyRecording:
            self.init(kind: .emptyRecording)
        case .microphoneUnavailable:
            self.init(kind: .microphoneUnavailable)
        case .microphoneFailed(let message):
            self.init(kind: .microphoneFailed, message: message)
        case .cameraUnavailable:
            self.init(kind: .cameraUnavailable)
        case .cameraFailed(let message):
            self.init(kind: .cameraFailed, message: message)
        case .trimFailed(let message):
            self.init(kind: .trimFailed, message: message)
        case .helperUnavailable(let message):
            self.init(kind: .helperUnavailable, message: message)
        }
    }

    /// 还原成主进程侧错误：cancelled → `RecordingCancelledError`（`ScreenRecorder.isCancellation` 认）；
    /// unknown / helperUnavailable → `RecordingError.helperUnavailable`
    func toError() -> Error {
        switch kind {
        case .cancelled:
            return RecordingCancelledError()
        case .alreadyRecording:
            return RecordingError.alreadyRecording
        case .notRecording:
            return RecordingError.notRecording
        case .invalidRegion:
            return RecordingError.invalidRegion
        case .displayUnavailable:
            return RecordingError.displayUnavailable(CGDirectDisplayID(displayID ?? 0))
        case .streamFailed:
            return RecordingError.streamFailed(message ?? "")
        case .writerFailed:
            return RecordingError.writerFailed(message ?? "")
        case .emptyRecording:
            return RecordingError.emptyRecording
        case .microphoneUnavailable:
            return RecordingError.microphoneUnavailable
        case .microphoneFailed:
            return RecordingError.microphoneFailed(message ?? "")
        case .cameraUnavailable:
            return RecordingError.cameraUnavailable
        case .cameraFailed:
            return RecordingError.cameraFailed(message ?? "")
        case .trimFailed:
            return RecordingError.trimFailed(message ?? "")
        case .helperUnavailable, .unknown:
            return RecordingError.helperUnavailable(message ?? "")
        }
    }
}

/// helper 意外退出时，会话状态机给出的收尾决定。
struct RecordHelperExitResolution: Equatable {
    /// 没回应的 start / stop 请求都以它失败（cancel 只恢复、不报错）
    var error: RecordHelperErrorPayload
    /// 是否要按「录制中抓屏流异常」通知上层（只有录制中丢进程才通知）
    var notifyStreamFailure: Bool
}

/// 主进程侧录屏 helper 会话状态机（纯逻辑，可单测）。
/// 镜像 `ScreenRecorder` 的生命周期（idle → starting → recording → stopping → idle），
/// 记下还在等 helper 回应的请求（id → 类型），helper 意外退出时据此决定怎么收尾。
struct RecordHelperSessionState: Equatable {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case stopping
    }

    enum RequestKind: Equatable {
        case start
        case stop
        case cancel
    }

    private(set) var phase: Phase = .idle
    private(set) var isPaused = false
    /// 抓屏流异常结束原因（同 `ScreenRecorder.streamFailureDescription`）
    private(set) var streamFailure: String?
    /// 最近一次 start 的麦克风降级原因（同 `ScreenRecorder.microphoneStartFailureDescription`）
    private(set) var microphoneFailure: String?
    /// 最近一次 start 的摄像头降级原因（同 `ScreenRecorder.cameraStartFailureDescription`）
    private(set) var cameraFailure: String?
    /// 还没回应的请求（id → 类型）
    private(set) var pending: [Int: RequestKind] = [:]
    private var nextID = 1

    var isRecording: Bool { phase == .recording }
    /// 是否还有没回应的请求（helper 关停 / 收尾要看）
    var hasPendingRequests: Bool { !pending.isEmpty }

    // MARK: - 主进程动作（返回请求 id；nil = 按原 ScreenRecorder 语义不需要 / 不允许发）

    /// 开始录制：保留计书记账，清掉上一次的失败记录
    mutating func beginStart() -> Int {
        let id = allocateID()
        pending[id] = .start
        phase = .starting
        isPaused = false
        streamFailure = nil
        microphoneFailure = nil
        cameraFailure = nil
        return id
    }

    /// 停止录制：没在录 / 没在启动时和原 `ScreenRecorder.stop()` 一样直接报 notRecording（不发请求）
    mutating func beginStop() -> Int? {
        guard phase == .starting || phase == .recording else { return nil }
        let id = allocateID()
        pending[id] = .stop
        phase = .stopping
        isPaused = false
        return id
    }

    /// 取消录制：没在录 / 没在启动时什么都不用做（幂等）
    mutating func beginCancel() -> Int? {
        guard phase == .starting || phase == .recording || phase == .stopping else { return nil }
        let id = allocateID()
        pending[id] = .cancel
        phase = .stopping
        isPaused = false
        return id
    }

    /// 暂停：只在录制中生效（返回是否真的要发 pause 命令）
    mutating func requestPause() -> Bool {
        guard phase == .recording, !isPaused else { return false }
        isPaused = true
        return true
    }

    /// 继续：只在录制中且已暂停时生效
    mutating func requestResume() -> Bool {
        guard phase == .recording, isPaused else { return false }
        isPaused = false
        return true
    }

    // MARK: - helper 回应（id 对不上就忽略）

    /// start 回应：成功 → recording（期间已被 stop/cancel 打断就保持 stopping 等那条回应）；
    /// 失败 → 没有别的 start/stop 在等就回 idle
    @discardableResult
    mutating func completeStart(id: Int, ok: Bool, error: RecordHelperErrorPayload?,
                                microphoneFailure: String?, cameraFailure: String?) -> Bool {
        guard pending[id] == .start else { return false }
        pending.removeValue(forKey: id)
        if ok {
            self.microphoneFailure = microphoneFailure
            self.cameraFailure = cameraFailure
            if phase == .starting { phase = .recording }
        } else {
            if let error, error.kind == .streamFailed, streamFailure == nil {
                streamFailure = error.message
            }
            settleAfterTerminal()
        }
        return true
    }

    /// stop 回应：收尾完成；`streamFailed` 记进 `streamFailure`（文件已截断，上层要报错）
    @discardableResult
    mutating func completeStop(id: Int, ok: Bool, error: RecordHelperErrorPayload?) -> Bool {
        guard pending[id] == .stop else { return false }
        pending.removeValue(forKey: id)
        if !ok, let error, error.kind == .streamFailed, streamFailure == nil {
            streamFailure = error.message
        }
        isPaused = false
        settleAfterTerminal()
        return true
    }

    /// cancel 回应：恢复即可（取消不算失败）
    @discardableResult
    mutating func completeCancel(id: Int) -> Bool {
        guard pending[id] == .cancel else { return false }
        pending.removeValue(forKey: id)
        isPaused = false
        settleAfterTerminal()
        return true
    }

    /// helper 上报抓屏流异常结束；返回是否该触发 `onStreamFailure`（同 ScreenRecorder：只在录制中回调）
    mutating func streamFailureReported(_ message: String) -> Bool {
        if streamFailure == nil { streamFailure = message }
        return phase == .recording
    }

    /// helper 进程意外退出（不是我们主动关的）：清空在途请求并给出收尾决定
    mutating func helperExited(reason: String) -> RecordHelperExitResolution {
        let wasRecording = phase == .recording
        pending.removeAll()
        phase = .idle
        isPaused = false
        return RecordHelperExitResolution(
            error: RecordHelperErrorPayload(kind: .helperUnavailable, message: reason),
            notifyStreamFailure: wasRecording
        )
    }

    // MARK: - 私有

    private mutating func allocateID() -> Int {
        let id = nextID
        nextID += 1
        return id
    }

    /// 还有 start / stop 没回就还在收尾；都没了才回 idle
    private mutating func settleAfterTerminal() {
        if pending.values.contains(where: { $0 == .start || $0 == .stop }) { return }
        phase = .idle
        isPaused = false
    }
}
