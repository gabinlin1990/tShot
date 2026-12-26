import Darwin
import Foundation

/// 自动滚动闭环调参用的本地遥测（仅调试用）。
///
/// 开启方式：环境变量 `TSHOT_AUTOSCROLL_TRACE=1`（值按 `AutoScrollFeature.parseBool` 口径解析）。
/// 可选 `TSHOT_AUTOSCROLL_TRACE_PATH=/path/to.jsonl` 指定落盘文件；沙箱下只能写容器内路径，
/// 所以默认写容器临时目录的 `autoscroll-trace-<pid>.jsonl`（文件名带 pid + O_EXCL + 0600 创建，
/// 避免固定路径被其他进程抢先 / 符号链接劫持；第一次写盘时把完整路径打到系统日志：
/// `log stream --predicate 'eventMessage CONTAINS "AutoScrollTrace"'`）。
///
/// 每条一行 JSON：`ev` 事件名 + `t`（墙钟 epoch 毫秒）+ `mono`（开机秒×1000，防墙钟跳变）+ `seq`。
/// 测试页面用同一台机器的墙钟时间戳记 `scrollY`，两边合起来就能量
/// 「发了多少行 ↔ 画布实际长高多少像素 ↔ 反馈同步晚了几拍」。
///
/// 不设环境变量时完全不建文件、不做任何 IO。
/// Release 构建：进程环境读取在 `#if DEBUG` 内被编译剔除，`shared` 恒为关闭（不建文件、不做 IO），
/// 调试开关不再受 `launchctl setenv` 等外部环境控制；纯解析函数保留给测试。
final class AutoScrollTrace {
    static let shared = AutoScrollTrace()
    static let environmentKey = "TSHOT_AUTOSCROLL_TRACE"
    static let pathEnvironmentKey = "TSHOT_AUTOSCROLL_TRACE_PATH"
    /// 单个 trace 文件写入上限（8 MB）：超过后停止追加并关闭文件，避免自定义 / 默认路径无限增长
    static let maxTraceBytes = 8 * 1024 * 1024

    private let enabled: Bool
    private let filePath: String?
    /// 自定义路径由用户显式指定，每次启动截断重建；默认路径带 pid 且 O_EXCL 独占创建
    private let isCustomPath: Bool
    private let queue = DispatchQueue(label: "tShot.autoscroll.trace", qos: .utility)
    private var handle: FileHandle?
    private var seq = 0
    private var didLogPath = false
    private var bytesWritten = 0
    private var didReachSizeLimit = false

    /// 纯函数：按显式传入的环境变量解析是否开启（测试用；不读进程环境）
    static func traceEnabled(environment: [String: String]) -> Bool {
        AutoScrollFeature.parseBool(environment[environmentKey] ?? "")
    }

    /// 纯函数：按显式传入的环境变量解析落盘路径（测试用；不读进程环境）
    static func traceFilePath(environment: [String: String],
                              pid: Int32 = getpid(),
                              temporaryDirectory: String = NSTemporaryDirectory()) -> (path: String, isCustom: Bool) {
        if let custom = environment[pathEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return (custom, true)
        }
        return (temporaryDirectory + "autoscroll-trace-\(pid).jsonl", false)
    }

    private init() {
#if DEBUG
        let env = ProcessInfo.processInfo.environment
        enabled = Self.traceEnabled(environment: env)
        let resolved = Self.traceFilePath(environment: env)
        filePath = resolved.path
        isCustomPath = resolved.isCustom
#else
        // Release：不读取 ProcessInfo.environment（调试入口被编译剔除），遥测恒关闭
        enabled = false
        filePath = nil
        isCustomPath = false
#endif
    }

    /// 当前是否开着遥测（调用方可以先判断，省掉组字典的开销）
    var isEnabled: Bool { enabled }

    /// 追加一条事件。字段值只放 JSON 可编码类型（Int / Double / Bool / String）。
    func emit(_ event: String, _ fields: [String: Any] = [:]) {
        guard enabled else { return }
        var row = fields
        row["ev"] = event
        row["t"] = Date().timeIntervalSince1970 * 1000
        row["mono"] = ProcessInfo.processInfo.systemUptime * 1000
        queue.async { [self] in
            seq += 1
            row["seq"] = seq
            guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
                  var line = String(data: data, encoding: .utf8) else { return }
            line += "\n"
            append(Data(line.utf8))
        }
    }

    /// 只在 trace 队列上调用：首次写入时建文件（每次启动一条新日志）
    private func append(_ data: Data) {
        guard !didReachSizeLimit else { return }
        if handle == nil {
            guard let filePath else { return }
            // 默认路径：O_EXCL 独占创建 + 0600（不跟随已存在符号链接，也不覆盖其他进程文件）；
            // 自定义路径：按用户显式选择截断重建，同样收口为 0600，并拒绝符号链接（O_NOFOLLOW），
            // 加 O_NONBLOCK 避免指向 FIFO 时卡住，打开后用 fstat 只接受普通文件。
            let flags = isCustomPath
                ? (O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_NONBLOCK)
                : (O_WRONLY | O_CREAT | O_EXCL)
            let fd = open(filePath, flags, mode_t(S_IRUSR | S_IWUSR))
            guard fd >= 0 else { return }
            _ = fchmod(fd, mode_t(S_IRUSR | S_IWUSR))
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                return
            }
            bytesWritten = Int(info.st_size)
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        if !didLogPath {
            didLogPath = true
            NSLog("tShot AutoScrollTrace → %@", filePath ?? "")
        }
        guard let handle else { return }
        guard data.count <= Self.maxTraceBytes - bytesWritten else {
            didReachSizeLimit = true
            try? handle.close()
            self.handle = nil
            return
        }
        do {
            try handle.write(contentsOf: data)
            bytesWritten += data.count
        } catch {
            // 写入失败（磁盘满 / 卷拔出等）：停止继续写，避免每帧重复报错
            didReachSizeLimit = true
            try? handle.close()
            self.handle = nil
        }
    }
}
